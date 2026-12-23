/** Starts the core against a throwaway data folder and walks the RPC surface. Exits non-zero on the first surprise. */
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { fileURLToPath } from "node:url";
import { Store } from "./kernel/store.js";
import { smokeDelegation } from "./smoke.delegation.js";
import { smokeHarness } from "./smoke.harness.js";
import { smokeImages } from "./smoke.images.js";
import { smokeModels } from "./smoke.models.js";
import { smokeJira } from "./smoke.jira.js";
import { smokeKeys } from "./smoke.keys.js";
import { smokePi } from "./smoke.pi.js";
import { smokeRun } from "./smoke.run.js";

const here = dirname(fileURLToPath(import.meta.url));
const dataDir = mkdtempSync(join(tmpdir(), "vision-smoke-"));
// pi's folders, stand-ins too: nothing here reads your sessions or writes into ~/.pi.
const piAgentDir = join(dataDir, "pi-agent");
const piSessionsDir = join(dataDir, "pi-sessions");
mkdirSync(piAgentDir);
mkdirSync(piSessionsDir);
// A stand-in for the AI services, on this computer: an OpenAI-compatible model list and streamed chat completion, and
// Anthropic's model list and streamed Messages API. It starts first so the core can be pointed at it.
let sawKey = "";
let sawModel = "";
const you = { id: 7, name: "You Yourself" };
const elif = { id: 9, name: "Elif" };
interface DemoNote {
	id: number;
	body: string;
	system: boolean;
	type?: string | null;
	author: { id: number; name: string };
	[more: string]: unknown;
}
const thread: DemoNote[] = [
	{ id: 20, body: "The TTL is hard-coded here.", system: false, type: "DiffNote", resolvable: true, resolved: false, author: you, created_at: "2026-12-02T10:00:00Z", position: { new_path: "store.go", old_path: "store.go", new_line: 82, old_line: null } },
	{ id: 21, body: "Moved it into config. Another look?", system: false, type: "DiffNote", resolvable: true, resolved: false, author: elif, created_at: "2026-12-02T10:04:00Z" },
];
const gitlabDemo = {
	pipeline: "running",
	state: "opened",
	approved: false,
	awards: [] as { note: number; name: string }[],
	awardPosts: 0,
	thread,
	discussions: [
		// A full page of old system notes, so everything after them is only found by reading the next page.
		...Array.from({ length: 100 }, (_, n) => ({ id: `old${n}`, individual_note: true, notes: [{ id: n + 100, body: "changed the description", system: true, author: elif }] as DemoNote[] })),
		{ id: "d1", individual_note: false, notes: thread },
		{ id: "d2", individual_note: true, notes: [{ id: 205, body: "added 1 commit", system: true, author: elif }] as DemoNote[] },
	],
};
const slackDemo = {
	thread: [{ ts: "1700000000.000100", user: "U0SELIN", text: "Staging webhooks are timing out again." }],
	channel: [] as { ts: string; user: string; text: string }[],
};
/** The merge requests that suggestions are made from: listed and searched across projects, as GitLab does. */
interface DemoRequest {
	iid: number;
	title: string;
	description?: string;
	source_branch?: string;
	state?: string;
	/** Still open, but no longer on any page of the lists. */
	unlisted?: boolean;
}
const suggestDemo = { requests: [] as DemoRequest[], listed: 0, broken: "" };
/** Every request the GitLab and Slack stand-ins got, as "METHOD /path". */
const serviceRequests: string[] = [];
const demoRequest = (mr: DemoRequest) => ({
	iid: mr.iid,
	title: mr.title,
	description: mr.description ?? "",
	source_branch: mr.source_branch ?? `branch-${mr.iid}`,
	state: mr.state ?? "opened",
	created_at: new Date(Date.UTC(2026, 11, 1, mr.iid)).toISOString(),
	references: { full: `demo/shop!${mr.iid}` },
});

/** `GET /merge_requests` and the merge requests it lists. `search` is a substring match, as GitLab's basic search is. */
function suggestRoute(path: string, query: URLSearchParams, reply: (status: number, body: unknown) => unknown): boolean {
	if (path === "/merge_requests") {
		suggestDemo.listed += 1;
		const search = query.get("search")?.toLowerCase();
		if (search && search === suggestDemo.broken.toLowerCase()) return reply(500, { message: "500" }), true;
		const found = suggestDemo.requests
			.filter((mr) => !mr.unlisted && query.get("scope") === "all")
			.map(demoRequest)
			.filter((mr) => mr.state === query.get("state") && (!search || `${mr.title}\n${mr.description}`.toLowerCase().includes(search)));
		return reply(200, found), true;
	}
	const one = /^\/projects\/demo%2Fshop\/merge_requests\/(\d+)(\/discussions)?$/i.exec(path);
	if (!one) return false;
	const mr = suggestDemo.requests.find((request) => request.iid === Number(one[1]));
	if (!mr) return reply(404, { message: "404 Not Found" }), true;
	return reply(200, one[2] ? [] : demoRequest(mr)), true;
}

let sawAnthropicKey = "";
let sawAnthropicBody: Record<string, unknown> = {};
let sawTools: string[] = [];
/**
 * What a stand-in model does with a request: asked to close or reopen a task it calls the tool it was offered, and
 * given the tool's result it repeats it, so a check can read what the tool said.
 */
function modelMove(body: { messages?: { role?: string; content?: unknown }[] }): { call?: { id: string; state: string }; said?: string } {
	// A request may end in a message that only carries settings; what was said is the one before it.
	const last = body.messages?.filter((message) => message.role !== "system").at(-1);
	const text = JSON.stringify(last?.content ?? "");
	const results = Array.isArray(last?.content) ? (last.content as { type?: string; content?: unknown }[]).filter((part) => part.type === "tool_result") : [];
	if (last?.role === "tool" || results.length > 0) {
		const said = last?.role === "tool" ? last.content : results[0]?.content;
		const words = typeof said === "string" ? said : ((said as { text?: string }[] | undefined) ?? []).map((part) => part.text ?? "").join("");
		return { said: `The tool said: ${words}` };
	}
	const asked = /(Close|Reopen) (T-\d+)/.exec(text);
	return asked ? { call: { id: asked[2] as string, state: asked[1] === "Close" ? "done" : "waiting" } } : {};
}
const fake = createServer((request, response) => {
	const reply = (status: number, body: unknown) => response.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(body));
	const url = new URL(request.url ?? "/", "http://stand-in");
	if (url.pathname.startsWith("/api/v4/") || url.pathname.startsWith("/slack/")) serviceRequests.push(`${request.method} ${url.pathname}`);

	// GitLab's REST API: who the token is, one merge request, its notes.
	if (url.pathname.startsWith("/api/v4/")) {
		const token = request.headers["private-token"];
		if (token !== "glpat-test" && token !== "glpat-write") return void reply(401, { message: "401 Unauthorized" });
		// Only the write token may change anything, as GitLab does for a read_api token.
		if (request.method !== "GET" && token !== "glpat-write") return void reply(403, { error: "insufficient_scope" });
		const path = (request.url ?? "").slice("/api/v4".length).split("?")[0];
		if (path === "/user") return void reply(200, { id: 7, username: "you", name: "You Yourself" });
		if (suggestRoute(path ?? "", url.searchParams, reply)) return;
		if (path === "/projects/demo%2Fpayments/merge_requests/7") {
			return void reply(200, { iid: 7, title: "Add retry to webhook dispatcher", state: gitlabDemo.state, head_pipeline: { status: gitlabDemo.pipeline }, web_url: `${origin}/demo/payments/-/merge_requests/7` });
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/diffs") {
			return void reply(200, [{ old_path: "store.go", new_path: "store.go", diff: "@@ -81,4 +81,4 @@\n func Put() error {\n-\treturn set(30)\n+\treturn set(cfg.TTL)\n }\n" }]);
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/approvals") return void reply(200, { approved_by: gitlabDemo.approved ? [{ user: { id: 7 } }] : [] });
		if (path === "/projects/demo%2Fpayments/merge_requests/7/approve" || path === "/projects/demo%2Fpayments/merge_requests/7/unapprove") {
			gitlabDemo.approved = path.endsWith("/approve");
			return void reply(201, {});
		}
		const award = /^\/projects\/demo%2Fpayments\/merge_requests\/7\/notes\/(\d+)\/award_emoji$/.exec(path ?? "");
		if (award) {
			const note = Number(award[1]);
			const given = gitlabDemo.awards.filter((one) => one.note === note);
			if (request.method === "GET") return void reply(200, given.map((one) => ({ name: one.name, user: you })));
			let body = "";
			request.on("data", (chunk) => (body += chunk));
			request.on("end", () => {
				const { name } = JSON.parse(body) as { name: string };
				gitlabDemo.awardPosts += 1;
				// GitLab refuses the same reaction twice, with a 404.
				if (given.some((one) => one.name === name)) return void reply(404, { message: "404 Award Emoji Name has already been taken Not Found" });
				gitlabDemo.awards.push({ note, name });
				reply(201, { name, user: you });
			});
			return;
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/discussions" && request.method === "GET") {
			const size = Number(url.searchParams.get("per_page") ?? 20);
			const from = (Number(url.searchParams.get("page") ?? 1) - 1) * size;
			return void reply(200, gitlabDemo.discussions.slice(from, from + size));
		}
		if (path === "/projects/demo%2Fpayments/merge_requests/7/discussions/d1/notes" && request.method === "POST") {
			let body = "";
			request.on("data", (chunk) => (body += chunk));
			request.on("end", () => {
				const note = { id: 220, body: (JSON.parse(body) as { body: string }).body, system: false, type: "DiffNote", resolvable: true, resolved: false, author: you, created_at: "2026-12-02T10:05:00Z" };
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
		if (method === "auth.test") return void reply(200, { ok: true, team: "Demo", user: "you", user_id: "U0SELF", url: "https://demo.slack.com/" });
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
				sawTools = ((sawAnthropicBody.tools as { name: string }[] | undefined) ?? []).map((tool) => tool.name);
				const move = modelMove(sawAnthropicBody);
				if (move.call) {
					response.write(event("content_block_start", { index: 0, content_block: { type: "tool_use", id: `toolu_${Date.now()}`, name: "set_task_state", input: {} } }));
					response.write(event("content_block_delta", { index: 0, delta: { type: "input_json_delta", partial_json: JSON.stringify(move.call) } }));
					response.write(event("content_block_stop", { index: 0 }));
					response.write(event("message_delta", { delta: { stop_reason: "tool_use", stop_sequence: null }, usage: { output_tokens: 9 } }));
					response.end(event("message_stop", {}));
					return;
				}
				if (move.said) {
					response.write(event("content_block_start", { index: 0, content_block: { type: "text", text: "" } }));
					response.write(event("content_block_delta", { index: 0, delta: { type: "text_delta", text: move.said } }));
					response.write(event("content_block_stop", { index: 0 }));
					response.write(event("message_delta", { delta: { stop_reason: "end_turn", stop_sequence: null }, usage: { output_tokens: 9 } }));
					response.end(event("message_stop", {}));
					return;
				}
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
			const asked = JSON.parse(body) as { model?: string; tools?: { function?: { name?: string } }[]; messages?: { role?: string; content?: unknown }[] };
			sawModel = asked.model ?? "";
			sawTools = (asked.tools ?? []).map((tool) => tool.function?.name ?? "");
			if (sawModel === "team-broken") {
				response.writeHead(500, { "Content-Type": "application/json" }).end(JSON.stringify({ error: { message: "The gateway fell over." } }));
				return;
			}
			response.writeHead(200, { "Content-Type": "text/event-stream" });
			const chunk = (delta: object, finish: string | null) =>
				`data: ${JSON.stringify({ id: "c1", object: "chat.completion.chunk", created: 1, model: sawModel, choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`;
			const move = modelMove(asked);
			if (move.call) {
				response.write(chunk({ role: "assistant", tool_calls: [{ index: 0, id: `call_${Date.now()}`, type: "function", function: { name: "set_task_state", arguments: JSON.stringify(move.call) } }] }, null));
				response.write(chunk({}, "tool_calls"));
				response.end("data: [DONE]\n\n");
				return;
			}
			if (move.said) {
				response.write(chunk({ role: "assistant", content: move.said }, null));
				response.write(chunk({}, "stop"));
				response.end("data: [DONE]\n\n");
				return;
			}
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
	`export default function (vision: any) {
	// A timer nobody clears: the core must still exit when the app closes its stdin.
	setInterval(() => {}, 60_000);
	let seen = 0;
	const deleted: unknown[] = [];
	vision.on("task.deleted", (gone: { id: string }) => { deleted.push({ ...gone, found: vision.tasks.get(gone.id) !== undefined }); });
	vision.registerMethod("echo.deleted", () => deleted);
	// Everything an extension can do to a task, asked of one that is not there.
	vision.registerMethod("echo.poke", ({ id }: { id: string }) => ({
		canDelete: "delete" in vision.tasks,
		answers: [
			vision.tasks.get(id),
			vision.tasks.setState(id, "waiting"),
			vision.tasks.bind(id, { kind: "github", ref: "owner/gone", label: "" }),
			vision.tasks.unbind(id, "github", "owner/gone"),
			vision.tasks.addEvent(id, { kind: "Late", who: "Echo", text: "Too late." }, { wake: true }),
			vision.tasks.suggest(id, { kind: "github", ref: "owner/gone", reason: "Late" }),
			vision.tasks.withdrawSuggestion(id, "github", "owner/gone"),
			vision.asks.open(id, { key: "late", text: "Too late" }),
			vision.asks.settle(id, "late"),
		].filter((answer: unknown) => answer !== undefined).length,
	}));
	vision.on("task.event", () => { seen += 1; });
	vision.registerMethod("echo.seen", () => ({ id: vision.id, seen }));
	vision.registerSource({ id: "echo", label: "Echo", status: () => ({ on: true, detail: "A test source" }) });
}
`,
);
writeFileSync(join(dataDir, "extensions", "broken.js"), "export default function () { throw new Error('It broke on purpose.'); }\n");
// Pieces: no agent is started, and git reads none of your settings.
const pieces = { VISION_PIECE_RUNNER: "stand-in", VISION_PIECES_POLL_MS: "50", VISION_SHELL_ENV: "off", GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1" };
const child = spawn(process.execPath, [join(here, "main.js")], {
	env: { ...process.env, ...pieces, VISION_PI_AGENT_DIR: piAgentDir, VISION_PI_SESSIONS_DIR: piSessionsDir, VISION_PI_LINK: "", VISION_DATA_DIR: dataDir, VISION_HOOKS_PORT: "0", VISION_ANTHROPIC_URL: origin, VISION_SLACK_URL: `${origin}/slack`, VISION_GITLAB_POLL_MS: "3600000", VISION_SLACK_POLL_MS: "3600000", VISION_JIRA_POLL_MS: "3600000", VISION_MCP_RETRY_MS: "60" },
	stdio: ["pipe", "pipe", "inherit"],
});

const pending = new Map<number, (message: { result?: unknown; error?: { message: string } }) => void>();
const notifications: { method: string; params: unknown }[] = [];
let buffer = "";
child.stdout.setEncoding("utf8");
child.stdout.on("data", (chunk: string) => {
	buffer += chunk;
	let newline = buffer.indexOf("\n");
	while (newline !== -1) {
		const message = JSON.parse(buffer.slice(0, newline)) as { id?: number; method?: string; params?: unknown; result?: unknown; error?: { message: string } };
		buffer = buffer.slice(newline + 1);
		if (typeof message.id === "number") pending.get(message.id)?.(message);
		else if (message.method) notifications.push({ method: message.method, params: message.params });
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

interface Asked {
	id: string;
	state: string;
	waitingBy: string | null;
	asks: { id: number; key: string; text: string; source: string; detail: { ref?: string; discussion?: string; excerpt?: string } | null; openedAt: string }[];
}

/** Asks: what a task waits on you for, against the same stand-ins. */
async function checkAsks(mergeRequest: string, thread: string, channel: string): Promise<void> {
	const get = (id: string) => call<Asked>("tasks.get", { id });
	const note = (id: number, author: { id: number; name: string }, body: string) =>
		gitlabDemo.thread.push({ id, body, system: false, type: "DiffNote", resolvable: true, resolved: false, author, created_at: `2026-12-02T11:0${id - 40}:00Z` });
	const elif = { id: 9, name: "Elif" };
	const me = { id: 7, name: "You Yourself" };
	const pipeline = async (status: string) => {
		gitlabDemo.pipeline = status;
		await call("gitlab.poll");
	};

	// The checks before this one left other people's threads open and the merge request merged: start from a quiet one.
	gitlabDemo.discussions = gitlabDemo.discussions.filter((discussion) => !["d3", "d4", "d5"].includes(discussion.id) && !discussion.id.startsWith("hook"));
	gitlabDemo.state = "opened";
	gitlabDemo.pipeline = "running";
	const { id } = await call<Asked>("tasks.create", { title: "Asks" });
	await call("tasks.bind", { id, kind: "gitlab", ref: mergeRequest });
	await call("gitlab.poll");
	check("a thread you spoke in last asks nothing", (await get(id)).asks.length === 0 && (await get(id)).state === "later");

	note(41, elif, "Can the default be shorter?");
	await call("gitlab.poll");
	const asked = await get(id);
	const first = asked.asks[0];
	check(
		"someone else's comment opens an ask and wakes the task",
		asked.state === "waiting" && asked.waitingBy === "asks" && asked.asks.length === 1 && first?.text === "Reply to Elif on `store.go:82`" && first.detail?.discussion === "d1" && first.detail.excerpt === "Can the default be shorter?" && first.openedAt === "2026-12-02T11:01:00.000Z",
		asked.asks,
	);
	await call("gitlab.poll");
	check("polling again does not repeat an ask", (await get(id)).asks.map((a) => a.id).join() === String(first?.id));

	note(42, me, "Yes, done.");
	await call("gitlab.poll");
	const replied = await get(id);
	check("your reply settles it and the task can wait again", replied.asks.length === 0 && replied.state === "later", replied.state);

	await call("tasks.setState", { id, state: "waiting" });
	note(43, elif, "One more thing.");
	await call("gitlab.poll");
	note(44, me, "Fixed.");
	await call("gitlab.poll");
	const kept = await get(id);
	check("a task you moved to waiting stays when its asks settle", kept.asks.length === 0 && kept.state === "waiting" && kept.waitingBy === "you", kept);
	await call("tasks.setState", { id, state: "later" });

	await pipeline("failed");
	const failed = await get(id);
	check("a failed pipeline asks", failed.state === "waiting" && failed.asks.length === 1 && failed.asks[0]?.text === "Pipeline failed on !7" && failed.asks[0].detail?.ref === mergeRequest, failed.asks);
	await pipeline("success");
	const passed = await get(id);
	check("and a passing one settles it", passed.asks.length === 0 && passed.state === "later", passed.state);

	await pipeline("failed");
	const again = (await get(id)).asks[0];
	await call("tasks.settleAsk", { id, ask: again?.id });
	await call("gitlab.poll");
	const dismissed = await get(id);
	check("settling by hand works, and polling does not bring it back", again !== undefined && dismissed.asks.length === 0 && dismissed.state === "later", dismissed.asks);

	note(45, elif, "And this?");
	await call("gitlab.poll");
	await call("tasks.settleAsk", { id, ask: (await get(id)).asks[0]?.id });
	note(46, elif, "Ping.");
	await call("gitlab.poll");
	check("a newer note asks again after you dismissed the thread", (await get(id)).asks[0]?.detail?.excerpt === "Ping.");

	await call("tasks.setState", { id, state: "done" });
	await call("gitlab.poll");
	const finished = await get(id);
	check("a finished task asks nothing and stays finished", finished.asks.length === 0 && finished.state === "done", finished);

	await call("tasks.setState", { id, state: "later" });
	note(47, elif, "Reopening this.");
	await call("gitlab.poll");
	await call("tasks.unbind", { id, kind: "gitlab", ref: mergeRequest });
	const unbound = await get(id);
	check("unbinding settles what was asked about it", unbound.asks.length === 0 && unbound.state === "later", unbound);

	await checkSetAside(mergeRequest);

	// Slack: the followed thread and channel from the checks above, now on a task of their own.
	const talk = (await call<Asked>("tasks.create", { title: "Asks in Slack T-99" })).id;
	await call("tasks.bind", { id: talk, kind: "slack", ref: thread });
	await call("tasks.bind", { id: talk, kind: "slack", ref: channel });
	slackDemo.thread.push({ ts: "1700000002.000300", user: "U0SELIN", text: "Still timing out." });
	await call("slack.poll");
	await call("slack.poll");
	const heard = await get(talk);
	check("a followed thread asks for an answer, once", heard.state === "waiting" && heard.asks.length === 1 && heard.asks[0]?.text === "Answer Selin in #payments-eng", heard.asks);
	slackDemo.thread.push({ ts: "1700000003.000400", user: "U0SELF", text: "Looking now." });
	await call("slack.poll");
	check("posting in the thread settles it", (await get(talk)).asks.length === 0 && (await get(talk)).state === "later");

	slackDemo.channel.push({ ts: (Date.now() / 1000 + 20).toFixed(6), user: "U0SELIN", text: `Is ${talk} on this?` });
	await call("slack.poll");
	const matched = await get(talk);
	check("a related channel message asks", matched.asks.length === 1 && matched.asks[0]?.text === "Read Selin’s message in #incidents", matched.asks);
	await call("tasks.settleAsk", { id: talk, ask: matched.asks[0]?.id });
	check("and is settled by hand", (await get(talk)).asks.length === 0 && (await get(talk)).state === "later");

	// Extensions that open no asks: `wake` still works, as a "Look at" ask.
	await call("tasks.addEvent", { id: talk, kind: "Reply", source: "github", who: "Elif", text: "Merged.", wake: true });
	const generic = await get(talk);
	check("a woken event with no ask becomes one to look at", generic.state === "waiting" && generic.asks[0]?.text === "Look at: Reply: Merged." && generic.asks[0].source === "github", generic.asks);
	await call("tasks.settleAsk", { id: talk, ask: generic.asks[0]?.id });
	check("settling it lets the task wait", (await get(talk)).state === "later");
	const unknown = await call("tasks.settleAsk", { id: talk, ask: 999999 }).then(
		() => "resolved",
		(error: Error) => error.message,
	);
	check("an unknown ask is an error", unknown === `No ask 999999 on ${talk}`, unknown);
}

/** "No reply needed" on a thread: it stops counting until someone else says something new. */
async function checkSetAside(mergeRequest: string): Promise<void> {
	interface Threads {
		threads: { id: string; status: string }[];
	}
	const elif = { id: 9, name: "Elif" };
	const say = (id: number, body: string) =>
		gitlabDemo.thread.push({ id, body, system: false, type: "DiffNote", resolvable: true, resolved: false, author: elif, created_at: "2026-12-02T12:00:00Z" });
	const status = (review: Threads) => review.threads.find((one) => one.id === "d1")?.status;
	// Only the thread's asks are looked at here: no failed pipeline beside them.
	const { pipeline } = gitlabDemo;
	const length = gitlabDemo.thread.length;
	gitlabDemo.pipeline = "success";
	const { id } = await call<Asked>("tasks.create", { title: "Set aside" });
	const get = () => call<Asked>("tasks.get", { id });
	await call("tasks.bind", { id, kind: "gitlab", ref: mergeRequest });
	say(400, "FYI, nothing to do.");
	await call("gitlab.poll");
	const waiting = await get();
	const at = { ref: mergeRequest, discussion: "d1", note: 400 };

	// A read-only token is enough: nothing is written.
	await call("gitlab.connect", { address: origin, token: "glpat-test" });
	const posts = gitlabDemo.awardPosts;
	const aside = await call<Threads>("gitlab.setAside", at);
	const quiet = await get();
	check(
		"no reply needed settles the ask and sends nothing",
		waiting.asks.length === 1 && status(aside) === "set-aside" && quiet.asks.length === 0 && quiet.state === "later" && gitlabDemo.awardPosts === posts && gitlabDemo.thread.at(-1)?.id === 400,
		{ status: status(aside), asks: quiet.asks, state: quiet.state },
	);
	await call("gitlab.poll");
	const polled = await call<Threads>("gitlab.threads", { ref: mergeRequest });
	const saved = JSON.parse(readFileSync(join(dataDir, "extension-data", "gitlab", "state.json"), "utf8")) as { aside?: Record<string, Record<string, number>> };
	check("it holds over a poll and is on disk for a restart", status(polled) === "set-aside" && (await get()).asks.length === 0 && saved.aside?.[mergeRequest.toLowerCase()]?.d1 === 400, saved.aside);

	const back = await call<Threads>("gitlab.setAside", { ref: mergeRequest, discussion: "d1", aside: false });
	check("needs a reply after all brings the ask back", status(back) === "needs-reply" && (await get()).asks.length === 1 && (await get()).state === "waiting");

	await call("gitlab.setAside", at);
	say(401, "Actually, one question.");
	await call("gitlab.poll");
	const again = await get();
	check("a new comment from someone else needs a reply again", status(await call<Threads>("gitlab.threads", { ref: mergeRequest })) === "needs-reply" && again.asks[0]?.detail?.excerpt === "Actually, one question." && again.state === "waiting", again.asks);

	// The app showed note 400; 401 had arrived since.
	const stale = await call<Threads>("gitlab.setAside", at);
	check("a comment you have not seen is not set aside with the rest", status(stale) === "needs-reply" && (await get()).asks.length === 1);

	const react = { ...at, note: 401 };
	const refused = await call("gitlab.thumbsUp", react).then(
		() => "resolved",
		(error: Error) => error.message,
	);
	check("a read-only token cannot react, and the thread still waits", refused.startsWith("This token can only read.") && gitlabDemo.awards.length === 0 && (await get()).asks.length === 1, refused);
	await call("gitlab.connect", { address: origin, token: "glpat-write" });
	const before = gitlabDemo.awardPosts;
	const thumbed = await call<Threads>("gitlab.thumbsUp", react);
	await call("gitlab.poll");
	check(
		"a thumbs up is sent once, to the newest note, and sets the thread aside",
		gitlabDemo.awardPosts === before + 1 && JSON.stringify(gitlabDemo.awards) === JSON.stringify([{ note: 401, name: "thumbsup" }]) && status(thumbed) === "set-aside" && (await get()).asks.length === 0,
		gitlabDemo.awards,
	);
	check("one already given counts as sent", status(await call<Threads>("gitlab.thumbsUp", react)) === "set-aside" && gitlabDemo.awards.length === 1);
	// Leave the stand-in and the kept marks as the checks after this one expect them.
	await call("gitlab.setAside", { ref: mergeRequest, discussion: "d1", aside: false });
	await call("tasks.unbind", { id, kind: "gitlab", ref: mergeRequest });
	gitlabDemo.thread.length = length;
	gitlabDemo.pipeline = pipeline;
}

/** A database from before asks existed opens, keeps its tasks and gains the tables. */
function checkOldDatabase(): void {
	const file = join(dataDir, "old-asks.sqlite");
	const old = new DatabaseSync(file);
	old.exec(`
		CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
		CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, state TEXT NOT NULL CHECK (state IN ('waiting', 'later', 'done')), last TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
		CREATE TABLE bindings (task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE, kind TEXT NOT NULL, ref TEXT NOT NULL, label TEXT NOT NULL DEFAULT '', PRIMARY KEY (task_id, kind, ref));
		CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE, kind TEXT NOT NULL, source TEXT NOT NULL, who TEXT NOT NULL, text TEXT NOT NULL, note TEXT, at TEXT NOT NULL);
		INSERT INTO tasks VALUES ('T-1', 'From before', 'waiting', '', '2026-11-01T00:00:00.000Z', '2026-11-01T00:00:00.000Z');
		INSERT INTO bindings VALUES ('T-1', 'jira', 'PAY-1', 'In Review');
	`);
	old.close();
	const store = new Store(file);
	const task = store.getTask("T-1");
	store.asks.open("T-1", "test", { key: "k", text: "Do it", source: "test" });
	store.asks.settle("T-1", "test", "k", "extension");
	const after = store.getTask("T-1");
	const unlinked = after?.bindings[0];
	const page = "https://example.com/browse/PAY-1";
	store.bind("T-1", { kind: "jira", ref: "PAY-1", label: "In Review", url: page });
	const kept = store.bind("T-1", { kind: "jira", ref: "PAY-1", label: "Done" })?.bindings[0];
	store.close();
	check(
		"an old binding loads without a page, gains one, and keeps it when only its label changes",
		unlinked?.label === "In Review" && !("url" in unlinked) && kept?.label === "Done" && kept.url === page,
		[unlinked, kept],
	);
	check("an old database opens, and a task whose reason is unknown stays put", task?.asks.length === 0 && task.waitingBy === null && after?.state === "waiting", after);
}

/** A second core on the same folder opens nothing: it says why, and the first one goes on working. */
async function checkLock(): Promise<void> {
	const second = spawn(process.execPath, [join(here, "main.js")], { env: { ...process.env, VISION_DATA_DIR: dataDir, VISION_HOOKS_PORT: "0" }, stdio: ["pipe", "pipe", "ignore"] });
	const answer = await new Promise<{ error?: { message: string } }>((resolve) => {
		let text = "";
		second.stdout.setEncoding("utf8");
		second.stdout.on("data", (chunk: string) => {
			text += chunk;
			if (text.includes("\n")) resolve(JSON.parse(text.slice(0, text.indexOf("\n"))));
		});
		second.once("exit", () => resolve({}));
		second.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tasks.list", params: {} })}\n`);
	});
	check("a second core on the same data says another Vision is open", answer.error?.message.startsWith("Another Vision is already open") === true, answer);
	const gone = new Promise<number | null>((resolve) => second.once("exit", resolve));
	second.stdin.end();
	check("and leaves when its app does", (await gone) === 0);
	const still = await call<unknown[]>("tasks.list");
	check("the first core goes on working", Array.isArray(still) && still.length > 0);

	// A core that was killed leaves its socket file behind. The next core takes the folder all the same.
	const folder = mkdtempSync(join(tmpdir(), "vision-smoke-lock-"));
	const core = () => spawn(process.execPath, [join(here, "main.js")], { env: { ...process.env, VISION_DATA_DIR: folder, VISION_HOOKS_PORT: "0" }, stdio: ["pipe", "pipe", "ignore"] });
	const lists = (child: ReturnType<typeof core>) =>
		new Promise<{ result?: unknown; error?: unknown }>((resolve) => {
			let text = "";
			child.stdout.setEncoding("utf8");
			child.stdout.on("data", (chunk: string) => {
				text += chunk;
				if (text.includes("\n")) resolve(JSON.parse(text.slice(0, text.indexOf("\n"))));
			});
			child.once("exit", () => resolve({}));
			child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tasks.list", params: {} })}\n`);
		});
	const killed = core();
	await lists(killed);
	const dead = new Promise((resolve) => killed.once("exit", resolve));
	killed.kill("SIGKILL");
	await dead;
	const left = statSync(join(folder, "core.lock"), { throwIfNoEntry: false }) !== undefined;
	const next = core();
	const served = await lists(next);
	check("a lock left by a core that died is replaced", left && Array.isArray(served.result), { left, served });
	const ended = new Promise((resolve) => next.once("exit", resolve));
	next.stdin.end();
	await ended;
	rmSync(folder, { recursive: true, force: true });
}

/** Deleting a task: everything kept for it goes, and nothing that comes in afterwards brings any of it back. */
async function checkDelete(): Promise<void> {
	// A Jira of this check's own, with one issue only the doomed task binds.
	let status = "In Progress";
	const issuesAsked: string[] = [];
	const jira = createServer((request, response) => {
		const path = (request.url ?? "").split("?")[0] ?? "";
		const reply = (code: number, body: unknown) => response.writeHead(code, { "Content-Type": "application/json" }).end(JSON.stringify(body));
		if (path === "/rest/api/2/myself") return void reply(200, { name: "you", key: "you", displayName: "You Yourself" });
		const asked = /^\/rest\/api\/2\/issue\/([^/]+)(\/comment)?$/.exec(path);
		if (asked) issuesAsked.push(asked[1] as string);
		if (asked?.[1] !== "PAY-9000") return void reply(404, {});
		if (asked[2]) return void reply(200, { comments: [] });
		reply(200, { key: "PAY-9000", fields: { summary: "Doomed", status: { name: status, statusCategory: { key: "indeterminate" } } } });
	});
	await new Promise<void>((resolve) => jira.listen(0, "127.0.0.1", resolve));

	/** A call whose error code is of interest. */
	const answer = (method: string, params: Record<string, unknown>) =>
		new Promise<{ result?: unknown; error?: { message: string; code?: number } }>((resolve) => {
			const id = nextId++;
			pending.set(id, resolve);
			child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
		});
	let told = "";
	const listen = (chunk: string) => {
		told += chunk;
	};

	interface Doomed {
		id: string;
		bindings: { kind: string; ref: string }[];
		flow: { id: number }[];
		asks: unknown[];
		suggestions: { id: number }[];
		unread: number;
	}
	/** The rows each table of the database holds for a task. A table this does not know how to count fails it. */
	const rows = (taskId: string, eventIds: number[]): Record<string, number> => {
		const db = new DatabaseSync(join(dataDir, "vision.sqlite"), { readOnly: true });
		const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> 'meta'").all() as unknown as { name: string }[];
		const counts: Record<string, number> = {};
		for (const { name } of tables) {
			const columns = (db.prepare(`PRAGMA table_info(${name})`).all() as unknown as { name: string }[]).map((column) => column.name);
			const where = name === "tasks" ? "id = ?" : columns.includes("task_id") ? "task_id = ?" : name === "wakes" ? "event_id IN (SELECT value FROM json_each(?))" : undefined;
			counts[name] = where ? (db.prepare(`SELECT COUNT(*) AS n FROM ${name} WHERE ${where}`).get(name === "wakes" ? JSON.stringify(eventIds) : taskId) as { n: number }).n : -1;
		}
		db.close();
		return counts;
	};

	try {
		const thread = "C0GONE001:1700000000.000100";
		suggestDemo.requests = [
			{ iid: 90, title: "Doomed change" },
			{ iid: 91, title: "PAY-9000 follow-up" },
			{ iid: 92, title: "PAY-9000 another" },
		];
		await call("gitlab.connect", { address: origin, token: "glpat-test" });
		await call("jira.connect", { address: `http://127.0.0.1:${(jira.address() as { port: number }).port}`, token: "pat-test" });
		await call("slack.connect", { token: "xoxp-test" });

		const { id } = await call<Doomed>("tasks.create", { title: "Doomed" });
		for (const [kind, ref] of [["jira", "PAY-9000"], ["gitlab", "demo/shop!90"], ["slack", thread], ["github", "owner/doomed"]]) {
			await call("tasks.bind", { id, kind, ref });
		}
		await call("gitlab.poll");
		await call("jira.poll");
		await call("slack.poll");
		const hooked = await call<{ url: string; token: string }>("webhooks.info");
		const send = (body: Record<string, unknown>) =>
			fetch(hooked.url, { method: "POST", headers: { Authorization: `Bearer ${hooked.token}` }, body: JSON.stringify(body) }).then(async (response) => ({
				status: response.status,
				body: (await response.json()) as { delivered?: string[] },
			}));
		await send({ kind: "github", ref: "owner/doomed", event: "Push", who: "Elif", text: "New commits." });
		const offered = (await call<Doomed>("tasks.get", { id })).suggestions[0];
		await call("tasks.dismissSuggestion", { id, suggestion: offered?.id });

		const before = await call<Doomed>("tasks.get", { id });
		const eventIds = before.flow.map((event) => event.id);
		const held = rows(id, eventIds);
		const recent = () => call<{ taskId: string }[]>("events.recent", { limit: 100_000 });
		const unread = () => call<{ taskId: string }[]>("events.unread");
		check(
			"a task to delete has bindings, events, an ask, a suggestion and unread events, and rows in every table",
			before.bindings.length === 4 && before.flow.length > 1 && before.asks.length > 0 && before.suggestions.length > 0 && before.unread > 0 && (await unread()).some((e) => e.taskId === id) && Object.values(held).every((n) => n > 0),
			held,
		);

		const followed = async () => ({
			gitlab: (await call<{ followed: number }>("gitlab.status")).followed,
			jira: (await call<{ followed: number }>("jira.status")).followed,
			slack: (await call<{ followed: number }>("slack.status")).followed,
		});
		const followedBefore = await followed();

		// Something new on each, and a read of all three still running when the task goes.
		(suggestDemo.requests[0] as DemoRequest).state = "merged";
		status = "In Review";
		slackDemo.thread.push({ ts: "1700000900.000100", user: "U0SELIN", text: "Still failing here." });
		child.stdout.on("data", listen);
		type Read = { problems: string[] };
		const reading = ["gitlab.poll", "jira.poll", "slack.poll"].map((method) => call<Read>(method));
		const deleted = await answer("tasks.delete", { id });
		const during = (await Promise.all(reading)).flatMap((read) => read.problems);
		child.stdout.off("data", listen);

		check("tasks.delete deletes it and tells the app", JSON.stringify(deleted.result) === JSON.stringify({ id }) && told.includes(JSON.stringify({ jsonrpc: "2.0", method: "tasks.changed", params: { id } })), deleted);
		check("a read that was under way when it went does not fail on it", !during.some((problem) => /!90|PAY-9000|C0GONE001|No task/.test(problem)), during);
		const gone = await answer("tasks.get", { id });
		check("it is gone from tasks.list and tasks.get answers -32004", !(await call<Doomed[]>("tasks.list")).some((task) => task.id === id) && gone.error?.code === -32004, gone.error);
		check("events.recent and events.unread carry none of its events", !(await recent()).some((e) => e.taskId === id) && !(await unread()).some((e) => e.taskId === id));
		const left = rows(id, eventIds);
		check("no row for it is left in any table", Object.values(left).every((n) => n === 0), left);

		const heard = (await call<{ id: string; bindings: { ref: string }[]; found: boolean }[]>("echo.deleted")).find((entry) => entry.id === id);
		check("extensions hear task.deleted, with what it bound, after it is gone", heard?.found === false && heard.bindings.map((b) => b.ref).includes("owner/doomed"), heard);
		const poked = await call<{ canDelete: boolean; answers: number }>("echo.poke", { id });
		check("an extension asking about a task that is gone gets nothing, and has no way to delete one", poked.answers === 0 && !poked.canDelete, poked);

		const late = await send({ kind: "github", ref: "owner/doomed", event: "Push", who: "Elif", text: "More commits." });
		const direct = await send({ task: id, text: "Straight to it." });
		check("what arrives for it later goes to nobody", late.status === 200 && late.body.delivered?.length === 0 && direct.status === 404, { late, direct });

		issuesAsked.length = 0;
		const after = [await call<Read>("gitlab.poll"), await call<Read>("jira.poll"), await call<Read>("slack.poll")].flatMap((read) => read.problems);
		const followedAfter = await followed();
		check(
			"GitLab, Jira and Slack stop following what only it bound",
			followedAfter.gitlab === followedBefore.gitlab - 1 && followedAfter.jira === followedBefore.jira - 1 && followedAfter.slack === followedBefore.slack - 1 && !issuesAsked.includes("PAY-9000"),
			{ before: followedBefore, after: followedAfter },
		);
		check(
			"a poll afterwards neither fails on it nor brings it back",
			!after.some((problem) => /!90|PAY-9000|C0GONE001|No task/.test(problem)) && Object.values(rows(id, eventIds)).every((n) => n === 0) && !(await call<Doomed[]>("tasks.list")).some((task) => task.id === id),
			after,
		);

		const next = await call<Doomed>("tasks.create", { title: "After the doomed one" });
		check("its number is not issued again", Number(next.id.slice(2)) === Number(id.slice(2)) + 1, `${id}, then ${next.id}`);
		const twice = await answer("tasks.delete", { id });
		const never = await answer("tasks.delete", { id: "T-999999" });
		check("deleting an unknown id is refused with -32004", twice.error?.code === -32004 && never.error?.code === -32004 && never.error.message === "No task T-999999", never.error);
		await call("tasks.delete", { id: next.id });
		await call("gitlab.disconnect");
		await call("jira.disconnect");
	} finally {
		jira.close();
	}
}

interface Offered {
	id: string;
	state: string;
	bindings: { kind: string; ref: string; label: string }[];
	flow: { kind: string }[];
	suggestions: { id: number; kind: string; ref: string; title: string | null; reason: string }[];
}

/** Suggestions: open merge requests for a task's Jira key, against the stand-in. */
async function checkSuggestions(): Promise<void> {
	const get = (id: string) => call<Offered>("tasks.get", { id });
	const offered = async (id: string) => (await get(id)).suggestions.map((s) => Number(s.ref.split("!")[1])).join();
	/** Waits, without asking for a poll, for what a binding or a connection sets off. */
	const soon = async (id: string, expected: string) => {
		for (let n = 0; n < 200 && (await offered(id)) !== expected; n += 1) await new Promise((resolve) => setTimeout(resolve, 25));
		return offered(id);
	};
	const task = async (...bindings: [kind: string, ref: string][]) => {
		const { id } = await call<Offered>("tasks.create", { title: "Suggestions" });
		for (const [kind, ref] of bindings) await call("tasks.bind", { id, kind, ref });
		return id;
	};
	const poll = () => call("gitlab.poll");
	const pick = async (method: string, id: string, iid: number) => {
		const suggestion = (await get(id)).suggestions.find((s) => s.ref === `demo/shop!${iid}`);
		return call<Offered>(method, { id, suggestion: suggestion?.id });
	};

	await call("gitlab.disconnect");
	await poll();
	suggestDemo.requests = [
		{ iid: 1, title: "PAY-4100 Cap the backoff" },
		{ iid: 2, title: "Retry budget", description: "Part of pay-4100." },
		{ iid: 3, title: "Jitter", source_branch: "feature/PAY-4100_jitter" },
		{ iid: 4, title: "PAY-4100 first attempt", state: "merged" },
		{ iid: 5, title: "PAY-41000 Another issue", source_branch: "PAY-41000-other" },
	];
	suggestDemo.listed = 0;
	const first = await task(["jira", "PAY-4100"]);
	await poll();
	check("with GitLab not connected nothing is looked for and nothing fails", (await offered(first)) === "" && suggestDemo.listed === 0, suggestDemo.listed);

	await call("gitlab.connect", { address: origin, token: "glpat-test" });
	const connected = await soon(first, "3,2,1");
	check("connecting offers the open merge requests that carry the key: title, description or branch, newest first", connected === "3,2,1", connected);
	const shown = await get(first);
	const summary = (await call<Offered[]>("tasks.list")).find((entry) => entry.id === first);
	check(
		"a suggestion says why, and is neither a binding nor an event",
		shown.suggestions.every((s) => s.kind === "gitlab" && s.reason === "Mentions PAY-4100") && shown.suggestions[2]?.title === "PAY-4100 Cap the backoff" && shown.bindings.length === 1 && shown.flow.length === 1 && shown.state === "later" && summary?.suggestions.length === 3,
		shown.suggestions,
	);

	const second = await task(["jira", "pay-4100"]);
	const bound = await soon(second, "3,2,1");
	check("binding an issue offers them at once, whatever its case", bound === "3,2,1", bound);

	const accepted = await pick("tasks.acceptSuggestion", first, 1);
	check("accepting binds it and takes the suggestion away", accepted.bindings.some((b) => b.kind === "gitlab" && b.ref === "demo/shop!1" && b.label.startsWith("open")) && (await offered(first)) === "3,2", accepted.bindings);
	await pick("tasks.dismissSuggestion", first, 2);
	await poll();
	await poll();
	check("dismissed stays dismissed across polls, accepted stays bound", (await offered(first)) === "3" && (await get(first)).bindings.length === 2, await offered(first));
	const gone = await call("tasks.acceptSuggestion", { id: first, suggestion: 999999 }).then(
		() => "resolved",
		(error: Error) => error.message,
	);
	check("an unknown suggestion is an error", gone === `No suggestion 999999 on ${first}`, gone);

	const third = await task(["gitlab", "Demo/Shop!2"], ["gitlab", `${origin}/demo/shop/-/merge_requests/3`], ["jira", "PAY-4100"]);
	await poll();
	check("a merge request already bound, by its ref or its link, is not suggested", (await offered(third)) === "1", await offered(third));

	suggestDemo.requests.push({ iid: 6, title: "pay-4100: follow-up" });
	await poll();
	check("a merge request opened later is offered on the next poll", (await offered(first)) === "6,3", await offered(first));

	(suggestDemo.requests[2] as DemoRequest).unlisted = true;
	await poll();
	check("one that drops out of the lists but is still open stays offered", (await offered(first)) === "6,3", await offered(first));
	(suggestDemo.requests[2] as DemoRequest).state = "merged";
	await poll();
	check("a merged one is withdrawn", (await offered(first)) === "6", await offered(first));

	suggestDemo.requests.push({ iid: 7, title: "PAY-4200 Refund retries" });
	suggestDemo.broken = "PAY-4100";
	const other = await task(["jira", "PAY-4200"]);
	await poll();
	const status = (await call<{ id: string; detail: string }[]>("sources.list")).find((source) => source.id === "gitlab");
	check("a search that fails costs neither the others nor what is already offered", (await offered(other)) === "7" && (await offered(first)) === "6" && status?.detail.includes("Suggestions: GitLab answered 500.") === true, status?.detail);
	suggestDemo.broken = "";

	for (let iid = 11; iid <= 17; iid += 1) suggestDemo.requests.push({ iid, title: `PAY-4300 step ${iid}` });
	const many = await task(["jira", "PAY-4300"]);
	const capped = await soon(many, "17,16,15,14,13");
	await pick("tasks.dismissSuggestion", many, 17);
	await poll();
	check("a task is offered five at most, the newest, and a dismissed one makes room", capped === "17,16,15,14,13" && (await offered(many)) === "16,15,14,13,12", await offered(many));

	await call("tasks.unbind", { id: many, kind: "jira", ref: "PAY-4300" });
	check("removing the issue removes what it led to", (await offered(many)) === "", await offered(many));
	await call("tasks.setState", { id: other, state: "done" });
	await poll();
	check("a finished task is offered nothing", (await offered(other)) === "", await offered(other));

	await call("tasks.unbind", { id: first, kind: "gitlab", ref: "demo/shop!1" });
	await call("tasks.unbind", { id: third, kind: "gitlab", ref: "Demo/Shop!2" });
	await call("tasks.unbind", { id: third, kind: "gitlab", ref: `${origin}/demo/shop/-/merge_requests/3` });
	await call("gitlab.disconnect");

	// A database from before suggestions existed.
	const file = join(dataDir, "old-suggestions.sqlite");
	const old = new DatabaseSync(file);
	old.exec(`CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, state TEXT NOT NULL, last TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
		INSERT INTO tasks VALUES ('T-1', 'Old', 'later', '', '2026-01-01', '2026-01-01');`);
	old.close();
	const store = new Store(file);
	store.suggestions.suggest("T-1", "test", { kind: "github", ref: "a/b", reason: "Because" });
	const kept = store.getTask("T-1")?.suggestions;
	store.close();
	check("an old database opens and gains suggestions", kept?.length === 1 && kept[0]?.ref === "a/b", kept);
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

	// Unread: only what comes from outside counts, until the task's flow is seen.
	type Summary = { id: string; unread: number };
	const unreadOf = async (id: string) => (await call<Summary[]>("tasks.list")).find((t) => t.id === id)?.unread;
	check("sample history starts read", (await unreadOf("T-1")) === 0 && (await unreadOf("T-6")) === 0);
	const news = await call<Summary>("tasks.create", { title: "Unread marks" });
	check("a new task has nothing unread", news.unread === 0, news.unread);
	await call("tasks.addEvent", { id: news.id, kind: "Comment", source: "gitlab", who: "Elif", text: "Does the retry cover a 502?", wake: true });
	check("an outside event makes the unread count 1", (await unreadOf(news.id)) === 1);
	await call("tasks.addEvent", { id: news.id, kind: "Note", source: "you", who: "You", text: "Looking." });
	await call("tasks.addEvent", { id: news.id, kind: "Answer", source: "vision", who: "Vision", text: "It does." });
	await call("tasks.addEvent", { id: news.id, kind: "Comment", source: "gitlab", who: "You", text: "It does." });
	await call("tasks.addEvent", { id: news.id, kind: "Message", source: "slack", who: "You · #payments-eng", text: "Fixed." });
	check("your own and the assistant's events do not count", (await unreadOf(news.id)) === 1, await unreadOf(news.id));
	const waiting = await call<{ id: number; taskId: string; who: string; wakes: boolean }[]>("events.unread");
	const fromElif = waiting.find((e) => e.taskId === news.id);
	check("events.unread lists it, as one that needs you", waiting.filter((e) => e.taskId === news.id).length === 1 && fromElif?.who === "Elif" && fromElif.wakes);
	check("events.unread after its id is empty", (await call<unknown[]>("events.unread", { after: fromElif?.id ?? 0 })).length === 0);
	const stream = await call<{ taskId: string; who: string; unread: boolean }[]>("events.recent", { limit: 5 });
	check("events.recent says which are unread", stream.filter((e) => e.unread).map((e) => e.who).join(",") === "Elif", stream.map((e) => e.unread));
	const early = await call<Summary>("tasks.markSeen", { id: news.id, upTo: (fromElif?.id ?? 1) - 1 });
	check("markSeen up to an earlier event leaves it unread", early.unread === 1, early.unread);
	const read = await call<Summary>("tasks.markSeen", { id: news.id });
	check("tasks.markSeen clears it", read.unread === 0 && (await unreadOf(news.id)) === 0);
	await call("tasks.addEvent", { id: news.id, kind: "Pipeline", source: "gitlab", who: "Pipeline", text: "Passed.", wake: false });
	const quietOne = (await call<{ taskId: string; wakes: boolean }[]>("events.unread")).find((e) => e.taskId === news.id);
	check("a quiet event is unread without needing you", (await unreadOf(news.id)) === 1 && quietOne?.wakes === false);
	await call("tasks.setState", { id: news.id, state: "done" });

	// GitLab, against the stand-in: connect, bind a merge request from its link, and only what is new becomes an event.
	const demo = await call<T>("tasks.create", { title: "Demo integrations" });
	const badLab = await call<{ ok: boolean; sentence: string }>("gitlab.test", { address: origin, token: "glpat-wrong" });
	check("GitLab reports a refused token", !badLab.ok, badLab.sentence);
	const lab = await call<{ connected: boolean; user: string }>("gitlab.connect", { address: origin, token: "glpat-test" });
	check("gitlab.connect says who the token is", lab.connected && lab.user === "you", lab.user);
	const mr = await call<{ ref: string; label: string }>("gitlab.resolve", { text: `${origin}/demo/payments/-/merge_requests/7` });
	check("a merge request's link resolves to its ref", mr.ref === "demo/payments!7" && mr.label === "open · pipeline running", `${mr.ref} (${mr.label})`);
	type Linked = { bindings: { kind: string; ref: string; label: string; url?: string }[] };
	const pages = async () => Object.fromEntries((await call<Linked>("tasks.get", { id: demo.id })).bindings.map((b) => [b.ref, b.url]));
	const mergeRequestPage = `${origin}/demo/payments/-/merge_requests/7`;
	const askedBefore = serviceRequests.length;
	await call("tasks.bind", { id: demo.id, kind: "gitlab", ref: mr.ref, label: mr.label });
	await call("tasks.bind", { id: demo.id, kind: "session", ref: "PAY-1", label: "pi" });
	const linkedLab = await pages();
	check(
		"a bound merge request carries its page, as GitLab gave it, at once; a session has none",
		linkedLab[mr.ref] === mergeRequestPage && linkedLab["PAY-1"] === undefined && !serviceRequests.slice(askedBefore).some((line) => line.includes("/projects/")),
		[linkedLab, serviceRequests.slice(askedBefore)],
	);
	await call("tasks.bind", { id: demo.id, kind: "gitlab", ref: mr.ref, label: "relabelled" });
	check("binding it again keeps the page", (await pages())[mr.ref] === mergeRequestPage);
	await call("tasks.unbind", { id: demo.id, kind: "session", ref: "PAY-1" });
	await call("tasks.setState", { id: demo.id, state: "later" });
	const firstLook = await call<{ checked: number; delivered: number }>("gitlab.poll");
	check("the first look replays nothing", firstLook.checked === 1 && firstLook.delivered === 0, firstLook);
	gitlabDemo.discussions.push({
		id: "d3",
		individual_note: false,
		notes: [{ id: 210, body: "Does the retry cover a 502 from the provider?", system: false, type: "DiffNote", author: elif, position: { new_path: "retry.go", old_path: "retry.go", new_line: 14, old_line: null } }],
	});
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
	check("a merge request's threads come with their lines", review.threads.length === 2 && first?.file === "store.go" && first.line === 82 && first.hunk.some((l) => l.sign === "+" && l.text.includes("cfg.TTL")), `${first?.file}:${first?.line}`);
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

	// What a comment's event says about its thread.
	interface Flow {
		state: string;
		flow: { kind: string; who: string; text: string; note: string | null; detail: { ref: string; project: string; discussion: string; place: string; answers?: { who: string; excerpt: string } } | null }[];
	}
	const mineSent = (await call<Flow>("tasks.get", { id: demo.id })).flow.find((e) => e.text === "“Looks good, resolving.”");
	check("your sent reply is a Reply to the note before it", mineSent?.kind === "Reply" && mineSent.who === "You" && mineSent.detail?.answers?.who === "Elif", mineSent?.detail);
	await call("tasks.setState", { id: demo.id, state: "later" });
	gitlabDemo.thread.push({ id: 230, body: "Thanks, one nit left.", system: false, type: "DiffNote", author: elif });
	gitlabDemo.discussions.push({ id: "d4", individual_note: true, notes: [{ id: 231, body: "Can this ship today?", system: false, type: null, author: elif }] });
	const talk = await call<{ delivered: number }>("gitlab.poll");
	const heardLab = await call<Flow>("tasks.get", { id: demo.id });
	const answer = heardLab.flow.find((e) => e.text === "“Thanks, one nit left.”");
	check(
		"a reply carries the note it answers, its discussion and its place",
		answer?.kind === "Reply" && answer.detail?.ref === mr.ref && answer.detail.discussion === "d1" && answer.detail.place === "store.go:82" && answer.detail.answers?.who === "You" && answer.detail.answers.excerpt === "Looks good, resolving." && answer.note === "On !7 Add retry to webhook dispatcher",
		answer?.detail,
	);
	const opening = heardLab.flow.find((e) => e.text.includes("502"));
	const general = heardLab.flow.find((e) => e.text === "“Can this ship today?”");
	check("a first note says where it is and claims to answer nothing", opening?.kind === "Review comment" && opening.detail?.place === "retry.go:14" && opening.detail.discussion === "d3" && !("answers" in opening.detail), opening?.detail);
	check("a comment on the merge request as a whole is General", general?.kind === "Comment" && general.detail?.place === "General" && !general.detail.answers && talk.delivered === 2 && heardLab.state === "waiting", general?.detail);
	await call("tasks.setState", { id: demo.id, state: "later" });
	gitlabDemo.thread.push({ id: 240, body: "Fixed the nit.", system: false, type: "DiffNote", author: you });
	const own = await call<{ delivered: number }>("gitlab.poll");
	check("your own reply does not wake the task", own.delivered === 1 && (await call<Flow>("tasks.get", { id: demo.id })).state === "later");
	check("an event without detail says so", heardLab.flow.some((e) => e.kind === "Created" && e.detail === null));
	gitlabDemo.discussions.push({ id: "d5", individual_note: true, notes: [{ id: 250, body: "approved this merge request", system: true, author: elif }] });
	gitlabDemo.state = "merged";
	await call("gitlab.poll");
	const fromLab = (await call<Flow>("tasks.get", { id: demo.id })).flow.filter((e) => e.kind !== "Created");
	const kinds = [...new Set(fromLab.map((e) => e.kind))];
	check(
		"every GitLab event's detail carries the project path",
		["Review comment", "Reply", "Comment", "Pipeline", "Approval", "Merged"].every((kind) => kinds.includes(kind)) && fromLab.every((e) => e.detail?.project === "demo/payments" && e.detail.ref === mr.ref),
		kinds.join(", "),
	);

	// A database from before events had a detail column.
	const oldFile = join(dataDir, "old.sqlite");
	const old = new DatabaseSync(oldFile);
	old.exec(`CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, state TEXT NOT NULL, last TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
		CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL, kind TEXT NOT NULL, source TEXT NOT NULL, who TEXT NOT NULL, text TEXT NOT NULL, note TEXT, at TEXT NOT NULL);
		INSERT INTO tasks VALUES ('T-1', 'Old', 'later', '', '2026-01-01', '2026-01-01');
		INSERT INTO events (task_id, kind, source, who, text, at) VALUES ('T-1', 'Comment', 'gitlab', 'Elif', 'Before.', '2026-01-01');`);
	old.close();
	new Store(oldFile).close();
	const reopened = new Store(oldFile);
	reopened.addEvent("T-1", { kind: "Reply", source: "gitlab", who: "Elif", text: "After.", detail: { discussion: "d1" } });
	const kept = reopened.getTask("T-1")?.flow;
	check("an old database without the detail column still opens", kept?.[0]?.text === "Before." && kept[0].detail === null && kept[1]?.detail?.discussion === "d1", kept?.length);
	reopened.close();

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
		const arrives = async (text: string, from = 0) => {
			for (let tries = 0; tries < 50 && (await times(text)) <= from; tries++) await new Promise((resolve) => setTimeout(resolve, 100));
			return times(text);
		};
		// Each comment is a discussion of its own, with a note id above every one the checks before this used.
		const comment = (id: number, body: string) => gitlabDemo.discussions.push({ id: `hook${id}`, individual_note: true, notes: [{ id: 300 + id, body, system: false, type: null, author: elif }] });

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

		const approvals = await times("approved this merge request on !7.");
		gitlabDemo.discussions.push({ id: "hook15", individual_note: true, notes: [{ id: 315, body: "approved this merge request", system: true, author: elif }] });
		await send(unset.token, { object_kind: "merge_request", event_type: "merge_request", project, object_attributes: { iid: 7, action: "approved", state: "opened" } });
		check("a merge request webhook brings an approval at once", (await arrives("approved this merge request on !7.", approvals)) === approvals + 1);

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
	const askedSlack = serviceRequests.length;
	await call("tasks.bind", { id: demo.id, kind: "slack", ref: thread.ref, label: thread.label });
	await call("tasks.bind", { id: demo.id, kind: "slack", ref: channel.ref, label: channel.label });
	const linkedSlack = await pages();
	check(
		"a followed thread and channel carry their pages in the workspace, at once and without asking Slack",
		linkedSlack[thread.ref] === "https://demo.slack.com/archives/C0THREAD1/p1700000000000100" && linkedSlack[channel.ref] === "https://demo.slack.com/archives/C0CHANNEL1" && serviceRequests.length === askedSlack,
		linkedSlack,
	);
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

	check(
		"linking sent nothing: Slack was only read, and GitLab changed only by the buttons pressed above",
		serviceRequests.every((line) => line.startsWith("GET ") || /^(POST|PUT) \/api\/v4\/.*\/(notes|approve|unapprove)$/.test(line)),
		serviceRequests.filter((line) => !line.startsWith("GET ")),
	);
	await checkAsks(mr.ref, thread.ref, channel.ref);
	checkOldDatabase();
	await checkSuggestions();
	await smokePi({ call, check, dataDir, agentDir: piAgentDir });
	await smokeRun({ call, check, dataDir, piSessionsDir });
	await smokeJira({ call, check, dataDir });
	await smokeKeys({ call, check });
	await smokeDelegation({ call, check, dataDir });
	await checkDelete();
	await checkLock();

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

		// Asked to close a task, the assistant closes it with its tool instead of only saying so.
		const closing = await call<{ id: string }>("tasks.create", { title: "Close me from chat" });
		const closed = await call<{ text: string }>("chat.send", { text: `Close ${closing.id} for me` });
		const afterClose = await call<{ state: string }>("tasks.get", { id: closing.id });
		check("the assistant is offered the tool that changes a task's state", sawTools.includes("set_task_state"), sawTools);
		check("asked to close a task, the assistant closes it", afterClose.state === "done" && closed.text.includes(`${closing.id} “Close me from chat” is now done.`), `${afterClose.state}: ${closed.text}`);
		const missing = await call<{ text: string }>("chat.send", { text: "Close T-999 for me" });
		check("a task that is not there comes back as that, not as done", missing.text.includes("No task T-999"), missing.text);

		await call("connection.use", { providerId: "custom", address, model: "team-broken", apiKey: "test-key" });
		const failed = await call("chat.send", { text: "Still there?" }).then(
			() => "resolved",
			(error: Error) => error.message,
		);
		check("a failing service is reported in words", failed !== "resolved" && failed.length > 0, failed);

		// A custom or local service saved without a key is asked all the same, with no Authorization header.
		for (const [providerId, at, model] of [["custom", address, "team-fast"], ["local", origin, "team-large"]] as const) {
			await call("connection.use", { providerId, address: at, model });
			sawKey = "not asked";
			const unkeyedAnswer = await call<{ text: string }>("chat.send", { text: "What needs me?" }).then(
				(answered) => answered.text,
				(error: Error) => error.message,
			);
			check(`a ${providerId} service without a key answers`, unkeyedAnswer === "Three tasks are waiting." && sawModel === model, `${sawModel}: ${unkeyedAnswer}`);
			check(`and the ${providerId} request carries no Authorization header`, sawKey === "", sawKey);
		}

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
		const reopened = await call<{ text: string }>("chat.send", { text: `Reopen ${closing.id} for me` });
		const afterReopen = await call<{ state: string }>("tasks.get", { id: closing.id });
		check("through Anthropic the same tool puts it back", sawTools.includes("set_task_state") && afterReopen.state === "waiting" && reopened.text.includes("is now waiting on the engineer."), `${afterReopen.state}: ${reopened.text}`);
		await smokeImages({ call, check, anthropicBody: () => sawAnthropicBody });
		await smokeHarness({ call, check, dataDir, piSessionsDir, origin, notifications });
		await smokeModels({ call, check });
	} finally {
		fake.close();
	}
} finally {
	child.stdin.end();
	await new Promise((resolve) => child.on("exit", resolve));

	// The marks are in the store, so they outlive the core.
	const reopened = new Store(join(dataDir, "vision.sqlite"));
	check("unread survives reopening the store", reopened.listTasks().some((t) => t.title === "Unread marks" && t.unread === 1) && reopened.getTask("T-1")?.unread === 0);
	reopened.close();
	// A store from before marks were kept: its tasks start read.
	const older = new DatabaseSync(join(dataDir, "vision.sqlite"));
	older.exec("DROP TABLE seen");
	older.close();
	const upgraded = new Store(join(dataDir, "vision.sqlite"));
	check("tasks from before the marks start read", upgraded.listTasks().every((t) => t.unread === 0));
	upgraded.close();
	rmSync(dataDir, { recursive: true, force: true });
}
