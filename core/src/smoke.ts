/** Starts the core against a throwaway data folder and walks the RPC surface. Exits non-zero on the first surprise. */
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const dataDir = mkdtempSync(join(tmpdir(), "vision-smoke-"));
// A stand-in for the AI services, on this computer: an OpenAI-compatible model list and streamed chat completion, and
// Anthropic's model list and streamed Messages API. It starts first so the core can be pointed at it.
let sawKey = "";
let sawModel = "";
const gitlabDemo: { pipeline: string; notes: { id: number; body: string; system: boolean; type: string | null; author: { id: number; name: string } }[]; thread: Record<string, unknown>[]; approved: boolean } = { approved: false, thread: [], pipeline: "running", notes: [{ id: 10, body: "Opened for review.", system: false, type: null as string | null, author: { id: 7, name: "You Yourself" } }] };
Object.assign(gitlabDemo, {
	thread: [
		{ id: 20, body: "The TTL is hard-coded here.", system: false, type: "DiffNote", resolvable: true, resolved: false, author: { id: 7, name: "You Yourself" }, created_at: "2026-12-02T10:00:00Z", position: { new_path: "store.go", old_path: "store.go", new_line: 82, old_line: null } },
		{ id: 21, body: "Moved it into config. Another look?", system: false, type: "DiffNote", resolvable: true, resolved: false, author: { id: 9, name: "Elif" }, created_at: "2026-12-02T10:04:00Z" },
	],
});
const slackDemo = {
	thread: [{ ts: "1700000000.000100", user: "U0SELIN", text: "Staging webhooks are timing out again." }],
	channel: [] as { ts: string; user: string; text: string }[],
};
let sawAnthropicKey = "";
let sawAnthropicBody: Record<string, unknown> = {};
const fake = createServer((request, response) => {
	const reply = (status: number, body: unknown) => response.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(body));
	const url = new URL(request.url ?? "/", "http://stand-in");

	// GitLab's REST API: who the token is, one merge request, its notes.
	if (url.pathname.startsWith("/api/v4/")) {
		const token = request.headers["private-token"];
		if (token !== "glpat-test" && token !== "glpat-write") return void reply(401, { message: "401 Unauthorized" });
		// Only the write token may change anything, as GitLab does for a read_api token.
		if (request.method !== "GET" && token !== "glpat-write") return void reply(403, { error: "insufficient_scope" });
		const path = (request.url ?? "").slice("/api/v4".length).split("?")[0];
		if (path === "/user") return void reply(200, { id: 7, username: "you", name: "You Yourself" });
		if (path === "/projects/demo%2Fpayments/merge_requests/7") {
			return void reply(200, { iid: 7, title: "Add retry to webhook dispatcher", state: "opened", head_pipeline: { status: gitlabDemo.pipeline } });
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/notes") return void reply(200, [...gitlabDemo.notes].reverse());
		if (path === "/projects/demo%2Fpayments/merge_requests/7/diffs") {
			return void reply(200, [{ old_path: "store.go", new_path: "store.go", diff: "@@ -81,4 +81,4 @@\n func Put() error {\n-\treturn set(30)\n+\treturn set(cfg.TTL)\n }\n" }]);
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/approvals") return void reply(200, { approved_by: gitlabDemo.approved ? [{ user: { id: 7 } }] : [] });
		if (path === "/projects/demo%2Fpayments/merge_requests/7/approve" || path === "/projects/demo%2Fpayments/merge_requests/7/unapprove") {
			gitlabDemo.approved = path.endsWith("/approve");
			return void reply(201, {});
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/discussions" && request.method === "GET") {
			return void reply(200, [
				{ id: "d1", individual_note: false, notes: gitlabDemo.thread },
				{ id: "d2", individual_note: true, notes: [{ id: 30, body: "added 1 commit", system: true, author: { id: 9, name: "Elif" } }] },
			]);
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/discussions/d1/notes" && request.method === "POST") {
			let body = "";
			request.on("data", (chunk) => (body += chunk));
			request.on("end", () => {
				const note = { id: 22, body: (JSON.parse(body) as { body: string }).body, system: false, type: "DiffNote", resolvable: true, resolved: false, author: { id: 7, name: "You Yourself" }, created_at: "2026-12-02T10:05:00Z" };
				gitlabDemo.thread.push(note);
				reply(201, note);
			});
			return;
		}
		return void reply(404, { message: "404 Not Found" });
	}

	// Slack's Web API: every answer is 200 with an `ok` flag.
	if (url.pathname.startsWith("/slack/")) {
		if (request.headers.authorization !== "Bearer xoxp-test") return void reply(200, { ok: false, error: "invalid_auth" });
		const method = url.pathname.slice("/slack/".length);
		const oldest = Number(url.searchParams.get("oldest") ?? 0);
		if (method === "auth.test") return void reply(200, { ok: true, team: "Demo", user: "you", user_id: "U0SELF" });
		if (method === "users.info") return void reply(200, { ok: true, user: { real_name: "Selin" } });
		if (method === "conversations.info") return void reply(200, { ok: true, channel: { name: "payments-eng" } });
		if (method === "conversations.list") return void reply(200, { ok: true, channels: [{ id: "C0CHANNEL1", name: "incidents" }], response_metadata: { next_cursor: "" } });
		if (method === "conversations.replies") return void reply(200, { ok: true, messages: slackDemo.thread.filter((m) => Number(m.ts) >= oldest) });
		if (method === "conversations.history") return void reply(200, { ok: true, messages: slackDemo.channel.filter((m) => Number(m.ts) > oldest).reverse() });
		return void reply(200, { ok: false, error: "unknown_method" });
	}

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
	env: { ...process.env, VISION_DATA_DIR: dataDir, VISION_HOOKS_PORT: "0", VISION_ANTHROPIC_URL: origin, VISION_SLACK_URL: `${origin}/slack`, VISION_GITLAB_POLL_MS: "3600000", VISION_SLACK_POLL_MS: "3600000" },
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

	// GitLab, against the stand-in: connect, bind a merge request from its link, and only what is new becomes an event.
	const demo = await call<T>("tasks.create", { title: "Demo integrations" });
	const badLab = await call<{ ok: boolean; sentence: string }>("gitlab.test", { address: origin, token: "glpat-wrong" });
	check("GitLab reports a refused token", !badLab.ok, badLab.sentence);
	const lab = await call<{ connected: boolean; user: string }>("gitlab.connect", { address: origin, token: "glpat-test" });
	check("gitlab.connect says who the token is", lab.connected && lab.user === "you", lab.user);
	const mr = await call<{ ref: string; label: string }>("gitlab.resolve", { text: `${origin}/demo/payments/-/merge_requests/7` });
	check("a merge request's link resolves to its ref", mr.ref === "demo/payments!7" && mr.label === "open · pipeline running", `${mr.ref} (${mr.label})`);
	await call("tasks.bind", { id: demo.id, kind: "gitlab", ref: mr.ref, label: mr.label });
	await call("tasks.setState", { id: demo.id, state: "later" });
	const firstLook = await call<{ checked: number; delivered: number }>("gitlab.poll");
	check("the first look replays nothing", firstLook.checked === 1 && firstLook.delivered === 0, firstLook);
	gitlabDemo.notes.push({ id: 11, body: "Does the retry cover a 502 from the provider?", system: false, type: "DiffNote", author: { id: 9, name: "Elif" } });
	gitlabDemo.pipeline = "failed";
	const secondLook = await call<{ delivered: number }>("gitlab.poll");
	const afterLab = await call<{ state: string; last: string; flow: { kind: string; who: string }[]; bindings: { kind: string; label: string }[] }>("tasks.get", { id: demo.id });
	check("a review comment and a failed pipeline arrive", secondLook.delivered === 2 && afterLab.flow.some((e) => e.kind === "Review comment" && e.who === "Elif") && afterLab.flow.some((e) => e.kind === "Pipeline"), afterLab.last);
	check("they wake the task and refresh the binding's label", afterLab.state === "waiting" && afterLab.bindings.some((b) => b.kind === "gitlab" && b.label === "open · pipeline failed"));

	// Reviewing: the merge request's threads in order, a draft kept beside one, and a reply that only a write token may send.
	interface Review {
		approved: boolean;
		threads: { id: string; status: string; file: string | null; line: number | null; hunk: { sign: string; text: string }[]; notes: { who: string }[]; draft: { text: string; by: string } | null }[];
	}
	const review = await call<Review>("gitlab.threads", { ref: mr.ref });
	const first = review.threads[0];
	check("a merge request's threads come with their lines", review.threads.length === 1 && first?.file === "store.go" && first.line === 82 && first.hunk.some((l) => l.sign === "+" && l.text.includes("cfg.TTL")), `${first?.file}:${first?.line}`);
	check("the lines stop where the file does", first?.hunk.length === 4 && first.hunk[3]?.text === "}", first?.hunk.length);
	check("a thread someone else answered last needs your reply", first?.status === "needs-reply" && first.notes.map((n) => n.who).join(",") === "You,Elif", first?.status);
	await call("gitlab.saveDraft", { ref: mr.ref, discussion: "d1", text: "Looks good, resolving.", by: "vision" });
	const drafted = await call<Review>("gitlab.threads", { ref: mr.ref });
	check("a draft is kept beside its thread and nothing is sent", drafted.threads[0]?.status === "draft" && drafted.threads[0].draft?.by === "vision" && gitlabDemo.thread.length === 2);
	const refusedWrite = await call("gitlab.reply", { ref: mr.ref, discussion: "d1", text: "Looks good, resolving." }).then(
		() => "resolved",
		(error: Error) => error.message,
	);
	check("a read-only token cannot send, and says what would", refusedWrite.startsWith("This token can only read."), refusedWrite);
	await call("gitlab.connect", { address: origin, token: "glpat-write" });
	const sent = await call<Review>("gitlab.reply", { ref: mr.ref, discussion: "d1", text: "Looks good, resolving." });
	check("with a write token the reply is sent and the draft is gone", gitlabDemo.thread.length === 3 && sent.threads[0]?.status === "replied" && sent.threads[0].draft === null);
	const approvedNow = await call<Review>("gitlab.approve", { ref: mr.ref });
	const revoked = await call<Review>("gitlab.unapprove", { ref: mr.ref });
	check("approving shows as approved, and can be revoked", !sent.approved && approvedNow.approved && !revoked.approved);

	// GitLab's webhook, posted to the real listener in the shapes GitLab documents for a project webhook.
	{
		interface Hook {
			on: boolean;
			url: string;
			token: string;
			lastEventAt: string | null;
		}
		const unset = await call<Hook>("gitlab.webhook");
		check("instant updates start off, with a secret ready", !unset.on && unset.url.endsWith("/hooks/gitlab/events") && unset.token.length >= 32 && unset.lastEventAt === null, unset.url);
		const secretFile = join(dataDir, "extension-data", "gitlab", "webhook-token");
		check("the secret is in a file only you can read", (statSync(secretFile).mode & 0o777) === 0o600);
		await call("gitlab.setWebhook", { on: true });
		const project = { id: 5, path_with_namespace: "demo/payments" };
		const noteHook = (id: number, iid = 7) => ({ object_kind: "note", event_type: "note", project, object_attributes: { id, note: "from the payload", noteable_type: "MergeRequest", system: false, action: "create" }, merge_request: { iid } });
		const send = async (token: string | null, body: unknown) =>
			(await fetch(unset.url, { method: "POST", headers: { "Content-Type": "application/json", "X-Gitlab-Event": "Note Hook", ...(token === null ? {} : { "X-Gitlab-Token": token }) }, body: typeof body === "string" ? body : JSON.stringify(body) })).status;
		const flow = async () => (await call<{ flow: { kind: string; text: string }[] }>("tasks.get", { id: demo.id })).flow;
		const times = async (text: string) => (await flow()).filter((e) => e.text.includes(text)).length;
		const settle = () => new Promise((resolve) => setTimeout(resolve, 400));
		const arrives = async (text: string) => {
			for (let tries = 0; tries < 50 && (await times(text)) === 0; tries++) await new Promise((resolve) => setTimeout(resolve, 100));
			return times(text);
		};
		const comment = (id: number, body: string) => gitlabDemo.notes.push({ id, body, system: false, type: null, author: { id: 9, name: "Elif" } });

		comment(12, "Instant: is the backoff capped?");
		const accepted = await send(unset.token, noteHook(12));
		check("a note webhook with the token reaches the bound task", accepted === 200 && (await arrives("backoff capped")) === 1);
		check("what the payload says is not what gets written", (await times("from the payload")) === 0);
		await settle();
		const again = await call<{ checked: number; delivered: number }>("gitlab.poll");
		check("the poll does not repeat what the webhook brought", again.checked === 1 && again.delivered === 0 && (await times("backoff capped")) === 1, again);

		comment(13, "Instant: one more thing.");
		const written = (await flow()).length;
		const refused = [await send("nope", noteHook(13)), await send(null, noteHook(13)), await send("nope", "not json")];
		await settle();
		check("a wrong or missing token answers 401 and writes nothing", refused.every((status) => status === 401) && (await flow()).length === written, refused);
		const recent = JSON.stringify(await call("events.recent", { limit: 1 }));
		const stranger = await send(unset.token, noteHook(13, 99));
		await settle();
		check("a merge request no task binds answers 200 and writes nothing", stranger === 200 && JSON.stringify(await call("events.recent", { limit: 1 })) === recent && (await flow()).length === written);

		await call("gitlab.poll");
		await send(unset.token, noteHook(13));
		await settle();
		check("nor does the webhook repeat what the poll brought", (await times("one more thing")) === 1);

		gitlabDemo.pipeline = "success";
		await send(unset.token, { object_kind: "pipeline", project, object_attributes: { id: 31, iid: 3, status: "success" }, merge_request: null });
		check("a branch pipeline's webhook brings the verdict at once", (await arrives("Passed on !7.")) === 1);

		gitlabDemo.notes.push({ id: 15, body: "approved this merge request", system: true, type: null, author: { id: 9, name: "Elif" } });
		await send(unset.token, { object_kind: "merge_request", event_type: "merge_request", project, object_attributes: { iid: 7, action: "approved", state: "opened" } });
		check("a merge request webhook brings an approval at once", (await arrives("approved this merge request on !7.")) === 1);

		const state = await call<{ webhook: { on: boolean; lastEventAt: string | null } }>("gitlab.status");
		const line = (await call<{ id: string; detail: string }[]>("sources.list")).find((s) => s.id === "gitlab")?.detail ?? "";
		check("status and Watching say it is listening", state.webhook.on && state.webhook.lastEventAt !== null && line.includes("Listens for GitLab's webhook"), line);
		check("neither shows the secret", !JSON.stringify([state, line, await flow()]).includes(unset.token));

		const rotated = await call<Hook>("gitlab.rotateWebhookSecret");
		check("a new secret replaces the old one", rotated.token !== unset.token && (await send(unset.token, noteHook(13))) === 401 && (await send(rotated.token, noteHook(13))) === 200 && readFileSync(secretFile, "utf8") === rotated.token);

		await settle();
		await call("gitlab.setWebhook", { on: false });
		comment(16, "Instant: switched off.");
		const ignored = await send(rotated.token, noteHook(16));
		await settle();
		check("switched off, a webhook is answered and ignored", ignored === 200 && (await times("switched off")) === 0);
		await call("gitlab.poll");
		check("and the poll still brings it", (await times("switched off")) === 1);
	}

	// Slack, against the stand-in: a thread followed always, a channel followed when related.
	const badSlack = await call<{ ok: boolean; sentence: string }>("slack.test", { token: "xoxp-wrong" });
	check("Slack reports a refused token", !badSlack.ok, badSlack.sentence);
	const team = await call<{ connected: boolean; team: string }>("slack.connect", { token: "xoxp-test" });
	check("slack.connect says which workspace", team.connected && team.team === "Demo", team.team);
	const thread = await call<{ ref: string; label: string }>("slack.resolve", { text: "https://demo.slack.com/archives/C0THREAD1/p1700000000000100" });
	check("a message's link resolves to its thread", thread.ref === "C0THREAD1:1700000000.000100" && thread.label === "#payments-eng thread, always", `${thread.ref} (${thread.label})`);
	const channel = await call<{ ref: string; label: string }>("slack.resolve", { text: "#incidents" });
	check("a channel resolves by name", channel.ref === "#incidents" && channel.label === "channel, when related", channel.ref);
	await call("tasks.bind", { id: demo.id, kind: "slack", ref: thread.ref, label: thread.label });
	await call("tasks.bind", { id: demo.id, kind: "slack", ref: channel.ref, label: channel.label });
	const quiet = await call<{ checked: number; delivered: number }>("slack.poll");
	// The sample tasks follow channels the stand-in does not have; those are reported, and do not stop the rest.
	check("following Slack replays nothing", quiet.checked === 2 && quiet.delivered === 0, quiet);
	const soon = (offset: number) => (Date.now() / 1000 + offset).toFixed(6);
	slackDemo.thread.push({ ts: "1700000001.000200", user: "U0SELIN", text: "<@U0SELF> can you confirm it is safe to revert?" });
	slackDemo.channel.push({ ts: soon(5), user: "U0SELIN", text: "Anyone up for lunch?" }, { ts: soon(6), user: "U0SELIN", text: "Same timeouts as the failed job on !7." });
	const heard = await call<{ delivered: number }>("slack.poll");
	const afterSlack = await call<{ flow: { who: string; text: string; note: string | null }[] }>("tasks.get", { id: demo.id });
	const inThread = afterSlack.flow.find((e) => e.note === "In a thread you follow.");
	const related = afterSlack.flow.find((e) => e.note === "Matched to this task: mentions !7.");
	check("the thread's reply arrives, with the mention readable", heard.delivered === 2 && inThread?.who === "Selin · #payments-eng" && inThread.text.includes("@you"), inThread?.text);
	check("the channel delivers only the related message", related?.who === "Selin · #incidents" && !afterSlack.flow.some((e) => e.text.includes("lunch")), related?.text);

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
		check("the assistant is given the open tasks", JSON.stringify(sawAnthropicBody.messages).includes(`${demo.id} [waiting on them] Demo integrations`));
		check("the request names the model and streams", sawAnthropicBody.model === "claude-opus-5-5" && sawAnthropicBody.stream === true, JSON.stringify(shape));
	} finally {
		fake.close();
	}
} finally {
	child.stdin.end();
	await new Promise((resolve) => child.on("exit", resolve));
	rmSync(dataDir, { recursive: true, force: true });
}
