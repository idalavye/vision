/** Starts the core against a throwaway data folder and walks the RPC surface. Exits non-zero on the first surprise. */
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const dataDir = mkdtempSync(join(tmpdir(), "vision-smoke-"));
// A stand-in for the AI services, on this computer: an OpenAI-compatible model list and streamed chat completion, and
// Anthropic's model list and streamed Messages API. It starts first so the core can be pointed at it.
let sawKey = "";
let sawModel = "";
let sawAnthropicKey = "";
let sawAnthropicBody: Record<string, unknown> = {};
const fake = createServer((request, response) => {
	const anthropicKey = request.headers["x-api-key"];
	if (typeof anthropicKey === "string") {
		sawAnthropicKey = anthropicKey;
		if (anthropicKey !== "sk-ant-test") {
			response.writeHead(401, { "Content-Type": "application/json" }).end(JSON.stringify({ type: "error", error: { type: "authentication_error", message: "invalid x-api-key" } }));
			return;
		}
		if (request.method === "GET" && request.url?.startsWith("/v1/models")) {
			const model = (id: string) => ({ type: "model", id, display_name: id, created_at: "2026-01-01T00:00:00Z" });
			response
				.writeHead(200, { "Content-Type": "application/json" })
				.end(JSON.stringify({ data: [model("claude-fable-5-2"), model("claude-opus-5-5"), model("claude-haiku-5-5")], has_more: false, first_id: "claude-fable-5-2", last_id: "claude-haiku-5-5" }));
			return;
		}
		if (request.method === "POST" && request.url?.startsWith("/v1/messages")) {
			let body = "";
			request.on("data", (chunk) => (body += chunk));
			request.on("end", () => {
				sawAnthropicBody = JSON.parse(body) as Record<string, unknown>;
				const event = (type: string, data: object) => `event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`;
				response.writeHead(200, { "Content-Type": "text/event-stream" });
				response.write(event("message_start", { message: { id: "msg_1", type: "message", role: "assistant", model: sawAnthropicBody.model, content: [], stop_reason: null, stop_sequence: null, usage: { input_tokens: 12, output_tokens: 1 } } }));
				response.write(event("content_block_start", { index: 0, content_block: { type: "text", text: "" } }));
				response.write(event("content_block_delta", { index: 0, delta: { type: "text_delta", text: "Claude here: " } }));
				response.write(event("content_block_delta", { index: 0, delta: { type: "text_delta", text: "three tasks wait." } }));
				response.write(event("content_block_stop", { index: 0 }));
				response.write(event("message_delta", { delta: { stop_reason: "end_turn", stop_sequence: null }, usage: { output_tokens: 9 } }));
				response.end(event("message_stop", {}));
			});
			return;
		}
	}
	sawKey = request.headers.authorization ?? "";
	if (request.url === "/v1/models") {
		if (sawKey !== "Bearer test-key") {
			response.writeHead(401).end();
			return;
		}
		response.writeHead(200, { "Content-Type": "application/json" }).end(JSON.stringify({ data: [{ id: "team-large" }, { id: "team-fast" }] }));
		return;
	}
	if (request.url === "/v1/chat/completions" && request.method === "POST") {
		let body = "";
		request.on("data", (chunk) => (body += chunk));
		request.on("end", () => {
			sawModel = (JSON.parse(body) as { model?: string }).model ?? "";
			if (sawModel === "team-broken") {
				response.writeHead(500, { "Content-Type": "application/json" }).end(JSON.stringify({ error: { message: "The gateway fell over." } }));
				return;
			}
			response.writeHead(200, { "Content-Type": "text/event-stream" });
			const chunk = (delta: object, finish: string | null) =>
				`data: ${JSON.stringify({ id: "c1", object: "chat.completion.chunk", created: 1, model: sawModel, choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`;
			response.write(chunk({ role: "assistant", content: "Three tasks " }, null));
			response.write(chunk({ content: "are waiting." }, null));
			response.write(chunk({}, "stop"));
			response.end("data: [DONE]\n\n");
		});
		return;
	}
	response.writeHead(404).end();
});
await new Promise<void>((resolve) => fake.listen(0, "127.0.0.1", resolve));
const origin = `http://127.0.0.1:${(fake.address() as { port: number }).port}`;

// A user's extension, in TypeScript, dropped into the data folder: Node strips the types as it loads it.
mkdirSync(join(dataDir, "extensions"));
writeFileSync(
	join(dataDir, "extensions", "echo.ts"),
	`export default function (vision: { id: string; on: Function; registerMethod: Function; registerSource: Function }) {
	let seen = 0;
	vision.on("task.event", () => { seen += 1; });
	vision.registerMethod("echo.seen", () => ({ id: vision.id, seen }));
	vision.registerSource({ id: "echo", label: "Echo", status: () => ({ on: true, detail: "A test source" }) });
}
`,
);
writeFileSync(join(dataDir, "extensions", "broken.js"), "export default function () { throw new Error('It broke on purpose.'); }\n");
const child = spawn(process.execPath, [join(here, "main.js")], {
	env: { ...process.env, VISION_DATA_DIR: dataDir, VISION_HOOKS_PORT: "0", VISION_ANTHROPIC_URL: origin },
	stdio: ["pipe", "pipe", "inherit"],
});

const pending = new Map<number, (message: { result?: unknown; error?: { message: string } }) => void>();
let buffer = "";
child.stdout.setEncoding("utf8");
child.stdout.on("data", (chunk: string) => {
	buffer += chunk;
	let newline = buffer.indexOf("\n");
	while (newline !== -1) {
		const message = JSON.parse(buffer.slice(0, newline)) as { id?: number; result?: unknown; error?: { message: string } };
		buffer = buffer.slice(newline + 1);
		if (typeof message.id === "number") pending.get(message.id)?.(message);
		newline = buffer.indexOf("\n");
	}
});

let nextId = 1;
function call<T>(method: string, params: Record<string, unknown> = {}): Promise<T> {
	const id = nextId++;
	return new Promise((resolve, reject) => {
		pending.set(id, (message) => (message.error ? reject(new Error(message.error.message)) : resolve(message.result as T)));
		child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
	});
}

function check(label: string, ok: boolean, detail: unknown = ""): void {
	console.log(`${ok ? "ok  " : "FAIL"} ${label}${detail === "" ? "" : ` — ${typeof detail === "string" ? detail : JSON.stringify(detail)}`}`);
	if (!ok) process.exitCode = 1;
}

interface T {
	id: string;
	state: string;
	last: string;
	bindings: unknown[];
	flow?: unknown[];
}

try {
	const ping = await call<{ ok: boolean }>("ping");
	check("ping", ping.ok);

	const seeded = await call<T[]>("dev.seed");
	check("dev.seed makes 6 tasks", seeded.length === 6, seeded.map((t) => t.id).join(" "));
	check("ids are unique", new Set(seeded.map((t) => t.id)).size === 6);

	const created = await call<T>("tasks.create", { title: "Add backoff to notifications consumer" });
	check("tasks.create issues the next id", created.id === "T-7", created.id);

	const bound = await call<T>("tasks.bind", { id: created.id, kind: "gitlab", ref: "!489", label: "blocked until it merges" });
	check("tasks.bind", bound.bindings.length === 1);

	const woken = await call<T>("tasks.addEvent", { id: created.id, kind: "Reply", source: "gitlab", who: "Elif", text: "Merged.", wake: true });
	check("an interrupting event wakes the task", woken.state === "waiting" && woken.last === "Reply: Merged.", woken.state);

	const done = await call<T>("tasks.setState", { id: created.id, state: "done" });
	check("tasks.setState", done.state === "done");

	const recent = await call<{ taskId: string }[]>("events.recent", { limit: 3 });
	check("events.recent is newest first", recent[0]?.taskId === created.id, recent.length);

	const sessions = await call<{ tool: string; name: string | null; state: string; taskId: string | null }[]>("sessions.list");
	check("sessions.list reads pi sessions", Array.isArray(sessions), `${sessions.length} found`);

	const missing = await call("tasks.get", { id: "T-999" }).then(
		() => "resolved",
		(error: Error) => error.message,
	);
	check("an unknown task is an error", missing === "No task T-999", missing);

	const chat = await call("chat.send", { text: "hi" }).then(
		() => "resolved",
		(error: Error) => error.message,
	);
	check("chat without a connection says where to add one", chat.startsWith("No AI connection yet"), chat);

	const extensions = await call<{ id: string; error: string | null }[]>("extensions.list");
	const loaded = extensions.filter((e) => !e.error).map((e) => e.id);
	check("built-in and user extensions load", ["sessions", "assistant", "webhooks", "echo"].every((id) => loaded.includes(id)), loaded.join(" "));
	check("a broken extension is reported, not fatal", extensions.find((e) => e.id === "broken")?.error === "It broke on purpose.");

	const sources = await call<{ id: string; on: boolean; detail: string }[]>("sources.list");
	check("extensions bring the Watching sources", sources.some((s) => s.id === "echo") && sources.some((s) => s.id === "webhooks"), sources.map((s) => s.id).join(" "));

	const hook = await call<{ url: string; token: string }>("webhooks.info");
	const post = (token: string, body: unknown) =>
		fetch(hook.url, { method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" }, body: JSON.stringify(body) });
	check("a webhook without the token is refused", (await post("nope", { task: created.id, text: "x" })).status === 401);
	const delivered = (await (await post(hook.token, { kind: "gitlab", ref: "!489", event: "Pipeline", who: "GitLab", text: "Pipeline passed." })).json()) as { delivered: string[] };
	check("a webhook reaches every task that binds the thing", delivered.delivered.includes(created.id) && delivered.delivered.length === 2, delivered.delivered.join(" "));
	const after = await call<T>("tasks.get", { id: created.id });
	check("and wakes the task", after.state === "waiting" && after.last === "Pipeline: Pipeline passed.", after.last);
	const echo = await call<{ id: string; seen: number }>("echo.seen");
	check("the user extension heard the event", echo.id === "echo" && echo.seen >= 1, echo.seen);

	const address = `${origin}/v1`;
	try {
		const plain = await call<{ ok: boolean; sentence?: string }>("connection.check", { providerId: "custom", address: "http://gateway.example.com/v1" });
		check("a custom address needs https off this computer", !plain.ok, plain.sentence);

		const refused = await call<{ result: string; sentence: string }>("connection.test", { providerId: "custom", address, apiKey: "wrong" });
		check("Test reports a refused key", refused.result === "refused", refused.sentence);

		const works = await call<{ result: string; sentence: string; models: string[] }>("connection.test", { providerId: "custom", address, apiKey: "test-key" });
		check("Test lists the models", works.result === "works" && works.models.length === 2, works.sentence);

		const used = await call<{ model: string }>("connection.use", { providerId: "custom", address: `${address}/chat/completions`, model: "team-large", apiKey: "test-key" });
		check("connection.use accepts a full chat URL", used.model === "custom/team-large", used.model);

		const answer = await call<{ text: string }>("chat.send", { text: "What needs me?" });
		check("chat answers through Pi Durable", answer.text === "Three tasks are waiting.", answer.text);
		check("the key went out as a Bearer token", sawKey === "Bearer test-key");
		check("the chosen model was requested", sawModel === "team-large", sawModel);

		await call("connection.use", { providerId: "custom", address, model: "team-broken", apiKey: "test-key" });
		const failed = await call("chat.send", { text: "Still there?" }).then(
			() => "resolved",
			(error: Error) => error.message,
		);
		check("a failing service is reported in words", failed !== "resolved" && failed.length > 0, failed);

		// Anthropic, with an API key.
		const keyless = await call<{ result: string; sentence: string }>("connection.test", { providerId: "anthropic" });
		check("Anthropic needs a key to test", keyless.result === "no-key", keyless.sentence);
		const badKey = await call<{ result: string; sentence: string }>("connection.test", { providerId: "anthropic", apiKey: "sk-ant-wrong" });
		check("Anthropic reports a refused key", badKey.result === "refused", badKey.sentence);
		const claude = await call<{ result: string; sentence: string; models: string[]; suggested?: string }>("connection.test", { providerId: "anthropic", apiKey: "sk-ant-test" });
		check("Anthropic lists its models and suggests one", claude.result === "works" && claude.models.length === 3 && claude.suggested === "claude-opus-5-5", `${claude.sentence} ${claude.suggested}`);
		const unkeyed = await call("connection.use", { providerId: "anthropic", model: "claude-opus-5-5" }).then(
			() => "resolved",
			(error: Error) => error.message,
		);
		check("Anthropic cannot be used without a key", unkeyed === "Add your Anthropic API key.", unkeyed);
		const usedClaude = await call<{ model: string }>("connection.use", { providerId: "anthropic", model: "claude-opus-5-5", apiKey: "sk-ant-test" });
		check("connection.use switches to Anthropic", usedClaude.model === "anthropic/claude-opus-5-5", usedClaude.model);
		const fromClaude = await call<{ text: string }>("chat.send", { text: "What needs me?" });
		check("chat answers through Anthropic's Messages API", fromClaude.text === "Claude here: three tasks wait.", fromClaude.text);
		check("the key went out as x-api-key", sawAnthropicKey === "sk-ant-test");
		const { messages: _messages, system: _system, ...shape } = sawAnthropicBody;
		check("the request names the model and streams", sawAnthropicBody.model === "claude-opus-5-5" && sawAnthropicBody.stream === true, JSON.stringify(shape));
	} finally {
		fake.close();
	}
} finally {
	child.stdin.end();
	await new Promise((resolve) => child.on("exit", resolve));
	rmSync(dataDir, { recursive: true, force: true });
}
