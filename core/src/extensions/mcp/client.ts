/**
 * As much of the Model Context Protocol as Vision uses: start a server, list its tools, call one. Pi Durable has no MCP
 * client. Two transports: a program on this Mac that talks on stdin and stdout, and an HTTP address.
 */
import { type ChildProcess, spawn } from "node:child_process";
import { delimiter, dirname } from "node:path";

const VERSION = "2025-06-18";
/** How long a server has to answer: while starting, and while running a tool. */
const START = 30_000;
const RUN = 120_000;

export interface McpTool {
	name: string;
	description?: string;
	inputSchema?: Record<string, unknown>;
	annotations?: { readOnlyHint?: boolean };
}

export interface McpResult {
	content?: { type: string; text?: string; uri?: string; resource?: { uri?: string; text?: string } }[];
	structuredContent?: unknown;
	isError?: boolean;
}

interface Frame {
	id?: number | string;
	method?: string;
	result?: unknown;
	error?: { message?: string };
}

export type Where =
	| { command: string; args: string[]; env: Record<string, string>; cwd?: string }
	| { url: string; token?: string };

interface Transport {
	request(method: string, params: unknown, timeout: number, signal?: AbortSignal): Promise<unknown>;
	notify(method: string, params?: unknown): Promise<void>;
	close(): void;
}

/** What the server program inherits: enough to run, and none of what else this process happens to carry. */
function environment(extra: Record<string, string>): NodeJS.ProcessEnv {
	const env: NodeJS.ProcessEnv = {};
	for (const name of ["HOME", "USER", "LOGNAME", "SHELL", "TERM", "TMPDIR", "LANG", "PATH"]) if (process.env[name]) env[name] = process.env[name];
	// An app opened from Finder has a bare PATH, so the usual places for node, npx and uvx are added.
	env.PATH = [...(env.PATH?.split(delimiter) ?? []), dirname(process.execPath), "/opt/homebrew/bin", "/usr/local/bin"].join(delimiter);
	return { ...env, ...extra };
}

function answered(frame: Frame): unknown {
	if (frame.error) throw new Error(`The server said: ${frame.error.message ?? "something went wrong"}`);
	return frame.result;
}

class Stdio implements Transport {
	private readonly child: ChildProcess;
	private readonly pending = new Map<number, { resolve(frame: Frame): void; reject(error: Error): void }>();
	private next = 1;
	private buffer = "";
	private complaint = "";
	private over: Error | undefined;

	constructor(
		where: Extract<Where, { command: string }>,
		private readonly heard: (method: string) => void,
		ended: (why: string) => void,
	) {
		this.child = spawn(where.command, where.args, { env: environment(where.env), ...(where.cwd ? { cwd: where.cwd } : {}), stdio: ["pipe", "pipe", "pipe"] });
		const end = (why: string) => {
			if (this.over) return;
			this.over = new Error(why);
			for (const waiting of this.pending.values()) waiting.reject(this.over);
			this.pending.clear();
			ended(why);
		};
		this.child.on("error", (error: NodeJS.ErrnoException) =>
			end(error.code === "ENOENT" ? `There is no program called “${where.command}”, or its folder is missing.` : `It could not start: ${error.message}`),
		);
		this.child.on("close", (code) => end(`The server stopped${code === null ? "" : ` with code ${code}`}.${this.complaint ? ` It said: ${this.complaint}` : ""}`));
		this.child.stdin?.on("error", () => undefined);
		this.child.stderr?.setEncoding("utf8").on("data", (chunk: string) => {
			// Only the last line is kept, to say why it stopped.
			this.complaint = chunk.trim().split("\n").at(-1)?.slice(0, 300) || this.complaint;
		});
		this.child.stdout?.setEncoding("utf8").on("data", (chunk: string) => {
			this.buffer += chunk;
			let newline = this.buffer.indexOf("\n");
			while (newline !== -1) {
				this.read(this.buffer.slice(0, newline));
				this.buffer = this.buffer.slice(newline + 1);
				newline = this.buffer.indexOf("\n");
			}
		});
	}

	private read(line: string): void {
		let frame: Frame;
		try {
			frame = JSON.parse(line) as Frame;
		} catch {
			return;
		}
		if (frame.method) {
			// The server asking something of us. Vision offers nothing but an answer to a ping.
			if (frame.id !== undefined) {
				this.write({ id: frame.id, ...(frame.method === "ping" ? { result: {} } : { error: { code: -32601, message: "Not supported" } }) });
			} else this.heard(frame.method);
			return;
		}
		if (typeof frame.id !== "number") return;
		this.pending.get(frame.id)?.resolve(frame);
		this.pending.delete(frame.id);
	}

	private write(frame: object): void {
		this.child.stdin?.write(`${JSON.stringify({ jsonrpc: "2.0", ...frame })}\n`);
	}

	request(method: string, params: unknown, timeout: number, signal?: AbortSignal): Promise<unknown> {
		if (this.over) return Promise.reject(this.over);
		const id = this.next++;
		return new Promise<Frame>((resolve, reject) => {
			const give = (why: string) => {
				this.pending.delete(id);
				this.write({ method: "notifications/cancelled", params: { requestId: id } });
				reject(new Error(why));
			};
			const timer = setTimeout(() => give("The server did not answer in time."), timeout);
			const abort = () => give("It was stopped.");
			signal?.addEventListener("abort", abort, { once: true });
			const done = () => {
				clearTimeout(timer);
				signal?.removeEventListener("abort", abort);
			};
			this.pending.set(id, {
				resolve: (frame) => (done(), resolve(frame)),
				reject: (error) => (done(), reject(error)),
			});
			this.write({ id, method, params });
		}).then(answered);
	}

	async notify(method: string, params?: unknown): Promise<void> {
		this.write({ method, params });
	}

	close(): void {
		this.over ??= new Error("Closed.");
		this.child.stdin?.end();
		this.child.kill();
	}
}

class Http implements Transport {
	private next = 1;
	private session: string | undefined;

	constructor(private readonly where: Extract<Where, { url: string }>) {}

	private async post(frame: object, timeout: number, signal?: AbortSignal): Promise<Response> {
		let response: Response;
		try {
			response = await fetch(this.where.url, {
				method: "POST",
				headers: {
					"Content-Type": "application/json",
					Accept: "application/json, text/event-stream",
					"MCP-Protocol-Version": VERSION,
					...(this.where.token ? { Authorization: `Bearer ${this.where.token}` } : {}),
					...(this.session ? { "Mcp-Session-Id": this.session } : {}),
				},
				body: JSON.stringify({ jsonrpc: "2.0", ...frame }),
				// A redirect would carry the token somewhere the file does not name.
				redirect: "error",
				signal: AbortSignal.any([AbortSignal.timeout(timeout), ...(signal ? [signal] : [])]),
			});
		} catch {
			throw new Error("Couldn't reach the server. Check the address and your connection.");
		}
		if (response.status === 401 || response.status === 403) throw new Error("The server did not accept the token.");
		if (response.status === 404 && this.session) throw new Error("The server ended the session. Press Reload in Settings.");
		if (!response.ok) throw new Error(`The server answered ${response.status}.`);
		this.session = response.headers.get("mcp-session-id") ?? this.session;
		return response;
	}

	async request(method: string, params: unknown, timeout: number, signal?: AbortSignal): Promise<unknown> {
		const id = this.next++;
		const response = await this.post({ id, method, params }, timeout, signal);
		if (!response.headers.get("content-type")?.includes("text/event-stream")) return answered((await response.json()) as Frame);
		// A stream of events; the one with our id is the answer.
		const reader = (response.body as ReadableStream<Uint8Array>).pipeThrough(new TextDecoderStream() as never).getReader();
		let buffer = "";
		try {
			for (;;) {
				const { value, done } = await reader.read();
				buffer += done ? "\n\n" : (value as unknown as string).replace(/\r/g, "");
				let end = buffer.indexOf("\n\n");
				while (end !== -1) {
					const data = buffer
						.slice(0, end)
						.split("\n")
						.filter((line) => line.startsWith("data:"))
						.map((line) => line.slice(5).trimStart())
						.join("\n");
					buffer = buffer.slice(end + 2);
					end = buffer.indexOf("\n\n");
					if (!data) continue;
					const frame = JSON.parse(data) as Frame;
					if (frame.id === id && !frame.method) return answered(frame);
				}
				if (done) throw new Error("The server closed without answering.");
			}
		} finally {
			void reader.cancel().catch(() => undefined);
		}
	}

	async notify(method: string, params?: unknown): Promise<void> {
		const response = await this.post({ method, params }, START);
		await response.body?.cancel();
	}

	close(): void {
		if (!this.session) return;
		const headers = { "Mcp-Session-Id": this.session, ...(this.where.token ? { Authorization: `Bearer ${this.where.token}` } : {}) };
		this.session = undefined;
		void fetch(this.where.url, { method: "DELETE", headers, redirect: "error", signal: AbortSignal.timeout(2_000) }).catch(() => undefined);
	}
}

export class McpClient {
	private constructor(private readonly transport: Transport) {}

	/** Starts or reaches a server and shakes hands. `changed` and `ended` are only ever heard from a program. */
	static async connect(where: Where, events: { changed(): void; ended(why: string): void }): Promise<McpClient> {
		const transport =
			"command" in where
				? new Stdio(where, (method) => method === "notifications/tools/list_changed" && events.changed(), events.ended)
				: new Http(where);
		try {
			await transport.request("initialize", { protocolVersion: VERSION, capabilities: {}, clientInfo: { name: "vision", version: "1" } }, START);
			await transport.notify("notifications/initialized");
		} catch (error) {
			transport.close();
			throw error;
		}
		return new McpClient(transport);
	}

	async tools(): Promise<McpTool[]> {
		const all: McpTool[] = [];
		let cursor: string | undefined;
		for (let page = 0; page < 20; page += 1) {
			const found = (await this.transport.request("tools/list", cursor ? { cursor } : {}, START)) as { tools?: McpTool[]; nextCursor?: string };
			all.push(...(found.tools ?? []));
			cursor = found.nextCursor;
			if (!cursor) break;
		}
		return all.filter((tool) => typeof tool.name === "string" && tool.name);
	}

	async run(name: string, args: Record<string, unknown>, signal?: AbortSignal): Promise<McpResult> {
		return (await this.transport.request("tools/call", { name, arguments: args }, RUN, signal)) as McpResult;
	}

	close(): void {
		this.transport.close();
	}
}

/** A tool's answer as text. Pictures and sounds are named, not carried. */
export function asText(result: McpResult): string {
	const parts = (result.content ?? []).map((part) =>
		part.type === "text" ? (part.text ?? "") : part.type === "resource" ? (part.resource?.text ?? `[${part.resource?.uri ?? "a resource"}]`) : part.type === "resource_link" ? `[${part.uri ?? "a link"}]` : `[${part.type}]`,
	);
	const text = parts.join("\n").trim();
	if (text) return text;
	return result.structuredContent === undefined ? "(it answered with nothing)" : JSON.stringify(result.structuredContent);
}
