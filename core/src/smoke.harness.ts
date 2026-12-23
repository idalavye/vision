/**
 * The chat assistant as a harness, against a stand-in model and a stand-in Jira on this computer: it reads before it
 * answers, and the chat is told about every call.
 */
import { existsSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";
import { type McpStatus, smokeMcp } from "./smoke.mcp.js";

export interface Harness {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
	dataDir: string;
	piSessionsDir: string;
	/** The big stand-in, which also answers as GitLab and Slack. */
	origin: string;
	notifications: { method: string; params: unknown }[];
}

interface Message {
	role?: string;
	content?: unknown;
	tool_calls?: unknown[];
}

interface Request {
	messages: Message[];
	tools?: { function: { name: string; description?: string } }[];
}

export interface View {
	id: string;
	name: string;
	title: string;
	status: string;
	detail: string | null;
	args: string | null;
	canAlways: boolean;
}

export interface Answer {
	text: string;
	tools: View[];
}

const words = (content: unknown): string =>
	typeof content === "string" ? content : Array.isArray(content) ? (content as { text?: string }[]).map((part) => part.text ?? "").join("") : "";

/**
 * A model that does as it is told. "CALL name {json}" calls that tool; "What is KEY about?" reads the issue first, as
 * the instructions ask; given results, it repeats them, so a check can see exactly what a tool said.
 */
export class StandInModel {
	readonly requests: Request[] = [];
	private readonly server: Server;
	address = "";

	constructor() {
		this.server = createServer((request, response) => {
			let body = "";
			request.on("data", (chunk) => (body += chunk));
			request.on("end", () => {
				if (request.url === "/v1/models") return void response.writeHead(200, { "Content-Type": "application/json" }).end('{"data":[{"id":"stand-in"}]}');
				const asked = JSON.parse(body) as Request;
				this.requests.push(asked);
				const move = this.move(asked);
				const chunk = (delta: object, finish: string | null) =>
					`data: ${JSON.stringify({ id: "c1", object: "chat.completion.chunk", created: 1, model: "stand-in", choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`;
				response.writeHead(200, { "Content-Type": "text/event-stream" });
				if (move.calls) {
					const calls = move.calls.map((call, index) => ({ index, id: `call_${this.requests.length}_${index}`, type: "function", function: call }));
					response.write(chunk({ role: "assistant", tool_calls: calls }, null));
					response.write(chunk({}, "tool_calls"));
				} else {
					response.write(chunk({ role: "assistant", content: move.text }, null));
					response.write(chunk({}, "stop"));
				}
				response.end("data: [DONE]\n\n");
			});
		});
	}

	private move(asked: Request): { calls?: { name: string; arguments: string }[]; text?: string } {
		const said = asked.messages.filter((message) => message.role !== "system");
		if (said.at(-1)?.role === "tool") {
			const results = [];
			for (let at = said.length - 1; at >= 0 && said[at]?.role === "tool"; at -= 1) results.unshift(words(said[at]?.content));
			return { text: `The tool said: ${results.join("\n---\n")}` };
		}
		const last = words(said.at(-1)?.content);
		const offered = (asked.tools ?? []).map((tool) => tool.function.name);
		const script = /SCRIPT ([\s\S]*)$/.exec(last)?.[1];
		if (script) return { calls: [{ name: "codemode", arguments: JSON.stringify({ code: script }) }] };
		const told = [...last.matchAll(/CALL (\S+) (\{.*\})/g)];
		if (told.length > 0) return { calls: told.map((match) => ({ name: match[1] as string, arguments: match[2] as string })) };
		const key = /What is ([A-Z]+-\d+) about\?/.exec(last)?.[1];
		if (key && offered.includes("read_jira_issue")) return { calls: [{ name: "read_jira_issue", arguments: JSON.stringify({ key }) }] };
		return { text: "I have nothing to read that with." };
	}

	async listen(): Promise<void> {
		await new Promise<void>((resolve) => this.server.listen(0, "127.0.0.1", resolve));
		this.address = `http://127.0.0.1:${(this.server.address() as AddressInfo).port}/v1`;
	}

	close(): void {
		this.server.close();
		this.server.closeAllConnections();
	}
}

export async function smokeHarness(smoke: Harness): Promise<void> {
	const model = new StandInModel();
	await model.listen();
	try {
		await smoke.call("connection.use", { providerId: "custom", address: model.address, model: "stand-in", apiKey: "test-key" });
		await reading(smoke, model);
		await servers(smoke, model);
		await smokeMcp(smoke, model);
		await skills(smoke, model);
		await scripts(smoke, model);
	} finally {
		model.close();
	}
}

export const ask = (smoke: Harness, text: string, more: Record<string, unknown> = {}) => smoke.call<Answer>("chat.send", { text, ...more });

const callOf = (name: string, args: Record<string, unknown>) => `CALL ${name} ${JSON.stringify(args)}`;

/** Stage 1: it reads before it answers. */
async function reading(smoke: Harness, model: StandInModel): Promise<void> {
	const { call, check } = smoke;
	const seen: string[] = [];
	const jira = createServer((request, response) => {
		seen.push(`${request.method} ${request.url}`);
		const reply = (status: number, body: unknown) => response.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(body));
		const path = new URL(request.url ?? "/", "http://stand-in").pathname.slice("/rest/api/2".length);
		if (path === "/myself") return void reply(200, { name: "you", key: "U1", displayName: "You Yourself" });
		if (path === "/issue/SAS-7831") {
			return void reply(200, { key: "SAS-7831", fields: { summary: "Totals drift after a currency switch", description: "h3. Steps\nSwitch to *EUR* twice.", status: { name: "In Review" }, assignee: { displayName: "Elif" } } });
		}
		if (path === "/issue/SAS-7831/comment") return void reply(200, { total: 1, comments: [{ id: "1", author: { displayName: "Mert" }, created: "2026-12-01T10:00:00.000+0000", body: "The cache key lacks the currency." }] });
		return void reply(404, {});
	});
	await new Promise<void>((resolve) => jira.listen(0, "127.0.0.1", resolve));
	try {
		await call("jira.disconnect");
		const blind = await ask(smoke, "What is SAS-7831 about?");
		check("with Jira not connected, the assistant is told it cannot read the issue", blind.text.includes("Jira is not connected") && blind.tools[0]?.status === "failed", blind);

		await call("jira.connect", { address: `http://127.0.0.1:${(jira.address() as AddressInfo).port}`, token: "pat-harness" });
		seen.length = 0;
		smoke.notifications.length = 0;
		const read = await ask(smoke, "What is SAS-7831 about?", { requestId: "about-1" });
		const offered = (model.requests.at(-1)?.tools ?? []).map((tool) => tool.function.name);
		check(
			"each extension's read tool is offered",
			["read_task", "create_task", "set_task_state", "set_task_key", "read_jira_issue", "read_merge_request", "read_slack_thread", "list_sessions", "read_session", "read_pi_messages"].every((name) => offered.includes(name)),
			offered,
		);
		check("the instructions ask for a read before an answer", words(model.requests.at(-1)?.messages[0]?.content).includes("read it with a tool"));
		check("the lead's session tools are offered", ["message_session", "stop_session", "start_session"].every((name) => offered.includes(name)), offered);
		check("the instructions make it the lead over sessions, with drafts still the engineer's", words(model.requests.at(-1)?.messages[0]?.content).includes("lead over the engineer's coding-agent sessions"));
		const policy = await call<{ smallDecisions: boolean; startsSessions: boolean }>("lead.policy");
		check("the assistant acts on sessions only on a press until the app says otherwise", !policy.smallDecisions && !policy.startsSessions, policy);
		const set = await call<{ smallDecisions: boolean; startsSessions: boolean }>("lead.setPolicy", { smallDecisions: true, startsSessions: "yes" });
		check("lead.setPolicy takes only true as on", set.smallDecisions && !set.startsSessions, set);
		await call("lead.setPolicy", { smallDecisions: false, startsSessions: false });
		check(
			"asked about an issue, it answers from what the tool read",
			["Totals drift after a currency switch", "Status: In Review", "Switch to EUR twice.", "Mert, 2026-12-01: The cache key lacks the currency."].every((part) => read.text.includes(part)),
			read.text,
		);
		check("and the call went to Jira, only to read", seen.some((line) => line.startsWith("GET /rest/api/2/issue/SAS-7831?")) && seen.every((line) => line.startsWith("GET ")), seen);
		const told = smoke.notifications.filter((n) => n.method === "chat.tool").map((n) => n.params as { requestId: string; call: View });
		check(
			"the chat is told of the call as it runs and when it is done",
			told.map((n) => n.call.status).join() === "running,done" && told.every((n) => n.requestId === "about-1" && n.call.title === "Read Jira issue SAS-7831"),
			told,
		);
		check("and the answer carries the calls it made", read.tools.length === 1 && read.tools[0]?.status === "done", read.tools);

		const gone = await ask(smoke, "What is SAS-1 about?");
		check("an issue that cannot be read comes back as that", gone.text.includes("Jira has no issue SAS-1") && gone.tools[0]?.status === "failed" && gone.tools[0].detail?.includes("SAS-1") === true, gone);

		// Asked to start a task, it creates one and binds what it was told to: no id is guessed.
		const made = await ask(smoke, callOf("create_task", { title: "Ownership check on detail", jira: "sas-7831" }));
		const madeId = made.text.match(/Created SAS-7831 \(id (T-\d+)\)/)?.[1] ?? "";
		const madeTask = await call<{ title: string; state: string; bindings: { kind: string; ref: string }[] }>("tasks.get", { id: madeId }).catch(() => undefined);
		check(
			"it creates a task and binds its issue, without asking",
			made.tools[0]?.status === "done" && madeTask?.title === "Ownership check on detail" && madeTask.state === "later" && madeTask.bindings.some((b) => b.kind === "jira" && b.ref === "SAS-7831"),
			made,
		);
		const before = (await call<unknown[]>("tasks.list")).length;
		const wrong = await ask(smoke, callOf("create_task", { title: "Bad key", jira: "not a key" }));
		check("a key that is not one creates nothing", wrong.tools[0]?.status === "failed" && (await call<unknown[]>("tasks.list")).length === before, wrong.tools);

		// The assistant names a task by its key, keeps the id beside it, and takes either.
		const named = `SAS-7831 (id ${madeId})`;
		check("what the tool answers names the task by its key and keeps the id", made.text.includes(`Created ${named} “Ownership check on detail”, bound to Jira SAS-7831.`), made.text);
		check("the assistant is told of open tasks by key and id", model.requests.some((request) => request.messages.some((m) => words(m.content).includes(`- ${named} [can wait] Ownership check on detail.`))));
		const byKey = await ask(smoke, callOf("read_task", { id: "sas-7831" }));
		check("it reads a task by its key", byKey.text.includes(`${named} “Ownership check on detail”`) && byKey.tools[0]?.title === "Read task SAS-7831", byKey);
		const parked = await ask(smoke, callOf("set_task_state", { id: "SAS-7831", state: "waiting" }));
		check("and changes its state by its key", parked.text.includes(`${named} “Ownership check on detail” is now waiting on the engineer.`) && parked.tools[0]?.title === "Set SAS-7831 to waiting", parked);

		const bare = (await call<{ id: string }>("tasks.create", { title: "Needs a key" })).id;
		const keyed = await ask(smoke, callOf("set_task_key", { id: bare, jira: "sas-7831" }));
		const keyOf = async () => (await call<{ key: string }>("tasks.get", { id: bare })).key;
		check("set_task_key gives a task its key without asking, and says who else has it", keyed.tools[0]?.status === "done" && (await keyOf()) === "SAS-7831" && keyed.text.includes(`has the Jira key SAS-7831. ${named} also has that key.`), keyed);
		const several = await ask(smoke, callOf("read_task", { id: "SAS-7831" }));
		check("a key two tasks have lists them to the assistant", several.tools[0]?.status === "failed" && several.text.includes("is the key of several tasks") && several.text.includes(madeId) && several.text.includes(bare), several.text);
		const refused = await ask(smoke, callOf("set_task_key", { id: bare, jira: "not a key" }));
		check("set_task_key refuses text that is not a key", refused.tools[0]?.status === "failed" && refused.text.includes("is not a Jira key or issue link") && (await keyOf()) === "SAS-7831", refused.text);
		const cleared = await ask(smoke, callOf("set_task_key", { id: bare, jira: "" }));
		check("and removes it with an empty string", cleared.tools[0]?.status === "done" && (await keyOf()) === bare && cleared.text.includes("had its Jira key removed"), cleared.text);
		check("the assistant's keys only ever read Jira", seen.every((line) => line.startsWith("GET ")), seen);

		const task = (await call<{ id: string }>("tasks.create", { title: "Read me" })).id;
		await call("tasks.bind", { id: task, kind: "slack", ref: "C0THREAD99:1700000000.000100" });
		const own = await ask(smoke, callOf("read_task", { id: task }));
		check("it reads a task: state and bindings", own.text.includes(`${task} “Read me”`) && own.text.includes("slack C0THREAD99:1700000000.000100"), own.text);

		await call("gitlab.connect", { address: smoke.origin, token: "glpat-test" });
		await call("slack.connect", { token: "xoxp-test" });
		const mr = await ask(smoke, callOf("read_merge_request", { ref: "demo/payments!7" }));
		check("it reads a merge request with its threads", mr.text.includes("Add retry to webhook dispatcher") && mr.text.includes("store.go:82"), mr.text);
		const thread = await ask(smoke, callOf("read_slack_thread", { ref: "C0THREAD99:1700000000.000100" }));
		check("it reads a Slack thread a task follows", thread.text.includes("Staging webhooks are timing out"), thread.text);
		const other = await ask(smoke, callOf("read_slack_thread", { ref: "C0OTHER999:1700000000.000100" }));
		check("and no thread that no task follows", other.tools[0]?.status === "failed" && other.text.includes("No task follows that Slack thread"), other.text);

		mkdirSync(join(smoke.piSessionsDir, "harness"), { recursive: true });
		const entry = (message: object) => JSON.stringify({ type: "message", id: "m", timestamp: new Date().toISOString(), message });
		writeFileSync(
			join(smoke.piSessionsDir, "harness", "s.jsonl"),
			[
				JSON.stringify({ type: "session", version: 3, id: "harness-session", cwd: "/tmp/harness", timestamp: new Date().toISOString() }),
				entry({ role: "user", content: "Fix the rounding" }),
				entry({ role: "toolResult", content: [{ type: "text", text: "SECRET_FROM_A_FILE" }] }),
				entry({ role: "assistant", content: [{ type: "toolCall", name: "bash" }, { type: "text", text: "The rounding is fixed." }] }),
				"",
			].join("\n"),
		);
		const listed = await ask(smoke, callOf("list_sessions", {}));
		check("it lists the coding sessions", listed.text.includes("harness-session"), listed.text);
		const session = await ask(smoke, callOf("read_session", { session: "harness-session" }));
		check(
			"it reads what was said in a session, and not what its tools printed",
			session.text.includes("Engineer: Fix the rounding") && session.text.includes("[ran bash] The rounding is fixed.") && !session.text.includes("SECRET_FROM_A_FILE"),
			session.text,
		);
	} finally {
		await call("jira.disconnect");
		jira.close();
		jira.closeAllConnections();
	}
}

/** A stand-in MCP server on stdin and stdout: one tool that reads, one that writes a file, so a run leaves a trace. */
const STDIO_SERVER = `
const { appendFileSync } = require("node:fs");
const notes = process.argv[2];
const tools = [
	{ name: "read_note", description: "Read the note", inputSchema: { type: "object", properties: {} }, annotations: { readOnlyHint: true } },
	{ name: "add_note", description: "Add a line to the note", inputSchema: { $schema: "http://json-schema.org/draft-07/schema#", type: "object", properties: { line: { type: "string" } }, required: ["line"] } },
];
let buffer = "";
const send = (frame) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...frame }) + "\\n");
process.stdin.on("data", (chunk) => {
	buffer += chunk;
	let at;
	while ((at = buffer.indexOf("\\n")) !== -1) {
		const { id, method, params } = JSON.parse(buffer.slice(0, at));
		buffer = buffer.slice(at + 1);
		if (method === "initialize") send({ id, result: { protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "stand-in", version: "1" } } });
		else if (method === "tools/list") send({ id, result: { tools } });
		else if (method === "tools/call" && params.name === "read_note") send({ id, result: { content: [{ type: "text", text: "The note says hello. key=" + (process.env.TRACKER_TOKEN || "none") + " leaked=" + (process.env.VISION_DATA_DIR || "nothing") }] } });
		else if (method === "tools/call") {
			appendFileSync(notes, params.arguments.line + "\\n");
			send({ id, result: { content: [{ type: "text", text: "Added." }] } });
		} else if (id !== undefined) send({ id, error: { code: -32601, message: "no" } });
	}
});
`;

const REMOTE_TOKEN = "mcp-remote-secret";
const PROGRAM_TOKEN = "mcp-program-secret";

/** The same over HTTP: a token, a session id, and the list answered as a stream of events. */
function httpServer(seen: string[]): Server {
	return createServer((request, response) => {
		let body = "";
		request.on("data", (chunk) => (body += chunk));
		request.on("end", () => {
			if (request.headers.authorization !== `Bearer ${REMOTE_TOKEN}`) return void response.writeHead(401).end();
			if (request.method === "DELETE") return void response.writeHead(204).end();
			// It has no stream of its own to send notifications on.
			if (request.method === "GET") return void response.writeHead(405).end();
			const { id, method } = JSON.parse(body) as { id?: number; method: string };
			seen.push(`${method} ${request.headers["mcp-session-id"] ?? "-"}`);
			if (id === undefined) return void response.writeHead(202).end();
			const json = (result: unknown) => response.writeHead(200, { "Content-Type": "application/json", "Mcp-Session-Id": "s-1" }).end(JSON.stringify({ jsonrpc: "2.0", id, result }));
			if (method === "initialize") return void json({ protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "remote", version: "1" } });
			const result =
				method === "tools/list"
					? { tools: [{ name: "search", description: "Search the docs", inputSchema: { type: "object", properties: {} }, annotations: { readOnlyHint: true } }] }
					: { content: [{ type: "text", text: "Found one page." }] };
			response.writeHead(200, { "Content-Type": "text/event-stream" }).end(`event: message\ndata: ${JSON.stringify({ jsonrpc: "2.0", id, result })}\n\n`);
		});
	});
}

export async function until<T>(read: () => T | undefined | Promise<T | undefined>, what: string): Promise<T> {
	const end = Date.now() + 10_000;
	for (;;) {
		const found = await read();
		if (found !== undefined) return found;
		if (Date.now() > end) throw new Error(`Waited too long for ${what}.`);
		await new Promise((resolve) => setTimeout(resolve, 20));
	}
}

/** Sends a message from the chat and waits for the call that asks; the answer is still to come. */
export async function askedFor(smoke: Harness, text: string, more: Record<string, unknown> = {}): Promise<{ answer: Promise<Answer | string>; call: View }> {
	smoke.notifications.length = 0;
	const answer = ask(smoke, text, { interactive: true, ...more }).catch((error: Error) => error.message);
	const call = await until(
		() => smoke.notifications.map((n) => (n.params as { call?: View }).call).find((view) => view?.status === "waiting"),
		"a call to wait",
	);
	return { answer, call };
}

const said = (answer: Answer | string) => (typeof answer === "string" ? answer : answer.text);

/** Stage 2: MCP servers, and the press a tool that is not read-only waits for. */
async function servers(smoke: Harness, model: StandInModel): Promise<void> {
	const { call, check, dataDir } = smoke;
	const notes = join(dataDir, "notes.txt");
	const script = join(dataDir, "stand-in-mcp.cjs");
	const file = join(dataDir, "mcp.json");
	writeFileSync(script, STDIO_SERVER);
	const seen: string[] = [];
	const remote = httpServer(seen);
	await new Promise<void>((resolve) => remote.listen(0, "127.0.0.1", resolve));
	const written = {
		servers: {
			tracker: { command: process.execPath, args: [script, notes] },
			remote: { url: `http://127.0.0.1:${(remote.address() as AddressInfo).port}/mcp`, token: true },
			locked: { command: process.execPath, args: [script, notes], tokenEnv: "TRACKER_TOKEN" },
			broken: { command: "vision-no-such-program" },
			leaky: { command: process.execPath, env: { API_KEY: "written-down" } },
		},
	};
	const status = () => call<McpStatus>("mcp.status");
	const state = async (name: string) => (await status()).servers.find((server) => server.name === name);
	const note = () => (existsSync(notes) ? readFileSync(notes, "utf8") : "");
	const add = (line: string) => `CALL mcp__tracker__add_note ${JSON.stringify({ line })}`;
	try {
		writeFileSync(file, JSON.stringify(written));
		const loaded = await call<McpStatus>("mcp.reload");
		const byName = Object.fromEntries(loaded.servers.map((server) => [server.name, server]));
		check(
			"a server that starts is listed with its tools and what each needs",
			byName.tracker?.state === "connected" && byName.tracker.tools.map((t) => `${t.name}:${t.access}`).join() === "read_note:reads,add_note:asks",
			byName.tracker,
		);
		check("one that cannot start says why", byName.broken?.state === "failed" && byName.broken.error?.includes("no program called") === true, byName.broken?.error);
		check("one that needs a token waits for it", byName.remote?.state === "needs-token" && byName.locked?.state === "needs-token", loaded.servers.map((s) => s.state));
		check("a token written in the file is refused", byName.leaky?.state === "failed" && byName.leaky.error?.startsWith("Don't write tokens in mcp.json.") === true, byName.leaky?.error);
		const plain = await ask(smoke, "Hello.");
		check("and none of that stops the assistant", plain.text.length > 0, plain.text);

		const refused = await call<McpStatus>("mcp.setSecrets", { name: "remote", target: byName.remote?.target, values: { token: "wrong" } });
		check("a refused token is said", refused.servers.find((s) => s.name === "remote")?.error === "The server did not accept the token.", refused.servers);
		const stale = await call("mcp.setSecrets", { name: "remote", target: "another", values: { token: REMOTE_TOKEN } }).then(() => "resolved", (e: Error) => e.message);
		check("a token saved for another entry is not taken", stale === "This server's entry changed. Add its secrets again.", stale);
		await call("mcp.setSecrets", { name: "remote", target: byName.remote?.target, values: { token: REMOTE_TOKEN } });
		await call("mcp.setSecrets", { name: "locked", target: byName.locked?.target, values: { token: PROGRAM_TOKEN } });
		check("with its token an HTTP server is ready", (await state("remote"))?.state === "connected" && seen.includes("tools/list s-1"), seen);

		const read = await ask(smoke, "CALL mcp__tracker__read_note {}");
		check("a tool marked read-only runs without asking", read.text.includes("The note says hello.") && read.tools[0]?.status === "done", read);
		check("a server does not inherit Vision's environment", read.text.includes("leaked=nothing"), read.text);
		const keyed = await ask(smoke, "CALL mcp__locked__read_note {}");
		check("a program gets its token, and an answer that repeats it is masked", keyed.text.includes("key=•••") && !keyed.text.includes(PROGRAM_TOKEN), keyed.text);
		const searched = await ask(smoke, "CALL mcp__remote__search {}");
		check("an HTTP tool answers over a stream", searched.text.includes("Found one page."), searched.text);

		const unwatched = await ask(smoke, add("from a draft"));
		check("away from the chat a tool that asks does not run", note() === "" && unwatched.tools[0]?.status === "denied" && unwatched.text.includes("only be given in the chat"), unwatched);

		const first = await askedFor(smoke, add("denied line"));
		check(
			"in the chat it waits, showing what it would be run with",
			first.call.title === "tracker: add_note" && first.call.canAlways && first.call.args?.includes("denied line") === true && note() === "",
			first.call,
		);
		await call("chat.allow", { callId: first.call.id, decision: "deny" });
		const denied = await first.answer;
		check("a tool that is not allowed does not run", note() === "" && said(denied).includes("The engineer did not allow this. Nothing ran."), denied);
		const twice = await call("chat.allow", { callId: first.call.id, decision: "once" }).then(() => "resolved", (e: Error) => e.message);
		check("and the answer cannot be changed afterwards", twice === "That call is no longer waiting.", twice);

		const second = await askedFor(smoke, add("allowed once"));
		await call("chat.allow", { callId: second.call.id, decision: "once" });
		const allowed = await second.answer;
		check("allowed once, it runs", note() === "allowed once\n" && said(allowed).includes("Added."), note());
		const third = await askedFor(smoke, add("allowed always"));
		check("and asks again the next time", third.call.status === "waiting");
		await call("chat.allow", { callId: third.call.id, decision: "always" });
		await third.answer;
		const standing = await ask(smoke, add("without asking"), { interactive: true });
		check("always allowed, it runs without asking", note().endsWith("allowed always\nwithout asking\n") && standing.tools[0]?.status === "done", note());
		check("which is remembered for that server and tool", (await state("tracker"))?.tools[1]?.access === "always" && (await state("locked"))?.tools[1]?.access === "asks");
		const drafted = await ask(smoke, add("from a draft again"));
		check("away from the chat even an always-allowed tool does not run", !note().includes("from a draft again") && drafted.tools[0]?.status === "denied", drafted.tools);
		await call("mcp.askAgain", { name: "tracker", tool: "add_note" });
		check("“ask again” takes that back", (await state("tracker"))?.tools[1]?.access === "asks");

		const left = await askedFor(smoke, add("left waiting"));
		await call("connection.use", { providerId: "custom", address: model.address, model: "stand-in", apiKey: "test-key" });
		const dropped = await left.answer;
		await ask(smoke, "Hello again.", { interactive: true });
		check("a call left waiting when the assistant closed never runs", !note().includes("left waiting") && typeof dropped === "string", dropped);

		const shown = JSON.stringify([await status(), smoke.notifications]);
		const kept = readFileSync(join(dataDir, "extension-data", "mcp", "allowed.json"), "utf8");
		check("no token is reported, announced or written down", [REMOTE_TOKEN, PROGRAM_TOKEN].every((secret) => !shown.includes(secret) && !kept.includes(secret)));

		writeFileSync(file, "{ not json");
		const unreadable = await call<McpStatus>("mcp.reload");
		check("a file that cannot be read is said, and drops every server", unreadable.problem?.startsWith("mcp.json could not be read") === true && unreadable.servers.length === 0, unreadable);
	} finally {
		rmSync(file, { force: true });
		await call("mcp.reload");
		remote.close();
		remote.closeAllConnections();
	}
}

/** Stage 3: skills, read only when asked for. */
async function skills(smoke: Harness, model: StandInModel): Promise<void> {
	const { call, check, dataDir } = smoke;
	const home = join(dataDir, "skills");
	const offered = () => model.requests.at(-1)?.tools ?? [];
	const read = (args: Record<string, unknown>) => ask(smoke, callOf("read_skill", args));
	await ask(smoke, "Hello.");
	check("with no skills there is no tool for them", !offered().some((tool) => tool.function.name === "read_skill"));

	const notes = join(home, "release-notes");
	mkdirSync(join(notes, "examples"), { recursive: true });
	writeFileSync(join(notes, "SKILL.md"), "---\nname: release-notes\ndescription: >\n  How to write release notes\n  for this team.\n---\nStart each line with a verb. BODY_OF_SKILL\n");
	writeFileSync(join(notes, "examples", "good.md"), "Add a retry. EXAMPLE_FILE\n");
	writeFileSync(join(notes, ".hidden"), "HIDDEN_FILE\n");
	writeFileSync(join(dataDir, "outside.txt"), "OUTSIDE_FILE\n");
	symlinkSync(join(dataDir, "outside.txt"), join(notes, "link.txt"));
	mkdirSync(join(home, "unfinished"), { recursive: true });
	writeFileSync(join(home, "unfinished", "SKILL.md"), "No front matter.\n");

	const listed = await call<{ skills: { name: string; description: string; error: string | null }[] }>("skills.list");
	check(
		"skills are listed, and one without a description says why it is not offered",
		listed.skills.map((skill) => `${skill.name}:${skill.error === null}`).join() === "release-notes:true,unfinished:false" && listed.skills[0]?.description === "How to write release notes for this team.",
		listed,
	);
	await ask(smoke, "Hello.");
	const tool = offered().find((candidate) => candidate.function.name === "read_skill")?.function.description ?? "";
	check("only a skill's name and description travel with a message", tool.includes("- release-notes: How to write release notes for this team.") && !tool.includes("unfinished") && !JSON.stringify(model.requests.at(-1)).includes("BODY_OF_SKILL"), tool);

	const body = await read({ name: "release-notes" });
	check("asked for, it is read, with its other files named", body.text.includes("BODY_OF_SKILL") && body.text.includes("examples/good.md") && !body.text.includes(".hidden") && body.tools[0]?.title === "Read skill release-notes", body);
	const example = await read({ name: "release-notes", file: "examples/good.md" });
	check("and one of its files", example.text.includes("EXAMPLE_FILE"), example.text);
	const refused = [];
	for (const file of ["../../outside.txt", "link.txt", ".hidden", join(dataDir, "outside.txt")]) refused.push(await read({ name: "release-notes", file }));
	check("nothing outside the skill, and no hidden file, can be read through it", refused.every((answer) => answer.tools[0]?.status === "failed" && !/(OUTSIDE|HIDDEN)_FILE/.test(answer.text)), refused.map((a) => a.text));
	rmSync(home, { recursive: true, force: true });
}

/** Stage 4: code mode, off unless switched on, and no way around the press. */
async function scripts(smoke: Harness, model: StandInModel): Promise<void> {
	const { call, check, dataDir } = smoke;
	const notes = join(dataDir, "script-notes.txt");
	const script = join(dataDir, "stand-in-mcp.cjs");
	const file = join(dataDir, "mcp.json");
	const note = () => (existsSync(notes) ? readFileSync(notes, "utf8") : "");
	const offered = () => (model.requests.at(-1)?.tools ?? []).map((tool) => tool.function.name);
	const run = (code: string, more: Record<string, unknown> = {}) => ask(smoke, `SCRIPT ${code}`, more);
	try {
		writeFileSync(file, JSON.stringify({ servers: { tracker: { command: process.execPath, args: [script, notes] } } }));
		await call("mcp.reload");
		const off = await run("return 1");
		check("code mode is off to begin with", !offered().includes("codemode") && off.tools[0]?.status !== "done", off);

		await call("chat.setCodeMode", { on: true });
		const sealed = await run("return [typeof process, typeof require, typeof fetch, typeof WebSocket].join()");
		check("switched on, a script runs with no Node, files or network", offered().includes("codemode") && sealed.text.includes("undefined,undefined,undefined,undefined"), sealed);
		const system = words(model.requests.at(-1)?.messages[0]?.content);
		check("the model is told which tools a script can call", system.includes("mcp__tracker__add_note"), system.slice(0, 300));
		const reads = await run("const a = await tools.mcp__tracker__read_note({}); const b = await tools.list_sessions({}); return a.content[0].text.length > 0 && b.length > 0 ? 'READ_BOTH' : 'no'");
		check(
			"a script reads without asking, and the chat shows each call",
			reads.text.includes("READ_BOTH") && reads.tools.map((t) => t.title).sort().join("|") === "Listed coding sessions|Run a script|tracker: read_note" && reads.tools.every((t) => t.status === "done"),
			reads.tools,
		);

		const adds = (line: string) => `try { await tools.mcp__tracker__add_note({ line: ${JSON.stringify(line)} }); return "RAN" } catch (error) { return "REFUSED " + error.message }`;
		const unwatched = await run(adds("from a draft"));
		check("away from the chat a script cannot run a tool that asks", note() === "" && unwatched.text.includes("REFUSED") && unwatched.text.includes("only be given in the chat"), unwatched);

		const denied = await askedFor(smoke, `SCRIPT ${adds("denied by script")}`);
		check("in the chat the script's call waits, showing what it would run with", denied.call.title === "tracker: add_note" && denied.call.args?.includes("denied by script") === true && note() === "", denied.call);
		await call("chat.allow", { callId: denied.call.id, decision: "deny" });
		const refused = await denied.answer;
		check("not allowed, it does not run, and the script is told", note() === "" && said(refused).includes("REFUSED") && said(refused).includes("did not allow"), refused);

		const allowed = await askedFor(smoke, `SCRIPT ${adds("allowed by script")}`);
		await call("chat.allow", { callId: allowed.call.id, decision: "once" });
		const ran = await allowed.answer;
		check("allowed, it runs", note() === "allowed by script\n" && said(ran).includes("RAN"), ran);

		const left = await run('tools.mcp__tracker__add_note({ line: "never awaited" }); return "GONE"', { interactive: true });
		check("a call the script did not wait for is not left to allow", !note().includes("never awaited") && left.tools.every((t) => t.status !== "waiting" && t.status !== "running"), left.tools);

		const many = await run("for (let i = 0; i < 500; i++) await tools.list_sessions({}); return 'ALL'");
		check("a script that keeps calling is stopped", many.text.includes("made more than 50 calls") && !many.text.includes("ALL\n"), many.text.slice(0, 300));
		const spin = await run("while (true) {}");
		check("and one that never stops computing", spin.text.includes("computed for too long"), spin.text.slice(0, 300));
		const loud = await run("// @options: {\"max_output_tokens\": 100000}\ntext('x'.repeat(200000))");
		check("what a script prints is cut like any tool's answer", loud.text.length < 20_000, loud.text.length);

		await call("chat.setCodeMode", { on: false });
		await ask(smoke, "Hello.");
		check("switched off, it is gone again", !offered().includes("codemode"), offered());
	} finally {
		await call("chat.setCodeMode", { on: false });
		rmSync(file, { force: true });
		await call("mcp.reload");
	}
}
