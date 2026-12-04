/**
 * The chat assistant as a harness, against a stand-in model and a stand-in Jira on this computer: it reads before it
 * answers, and the chat is told about every call.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";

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
			["read_task", "set_task_state", "read_jira_issue", "read_merge_request", "read_slack_thread", "list_sessions", "read_session", "read_pi_messages"].every((name) => offered.includes(name)),
			offered,
		);
		check("the instructions ask for a read before an answer", words(model.requests.at(-1)?.messages[0]?.content).includes("read it with a tool"));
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
