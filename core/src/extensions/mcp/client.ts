/**
 * One connection to one MCP server, over `@earendil-works/pi-mcp`. The protocol, both transports and their shutdown are
 * the library's; here are Vision's choices about them: what a program inherits, what is listed, how lists are followed
 * when they change, and how a failure is put into a sentence.
 */
import { delimiter, dirname } from "node:path";
import { pathToFileURL } from "node:url";
import {
	McpAbortError,
	McpAuthRequiredError,
	McpClient,
	McpConnectionClosedError,
	McpError,
	McpHttpError,
	McpInitializeRejectedError,
	McpSessionExpiredError,
	McpTimeoutError,
	STATELESS_PROTOCOL_VERSION,
	StdioTransport,
	StreamableHttpTransport,
	type AuthProvider,
	type CallToolResult,
	type ContentBlock,
	type McpFetch,
	type McpProtocolMode,
	type McpTransport,
	type ReadResourceResult,
	type Resource,
	type ResourceTemplate,
	type Tool,
} from "@earendil-works/pi-mcp";

/** How long a server has to answer: while starting or listing, and while running a tool. */
const START = 30_000;
export const RUN = 120_000;
/** The most of any one list a server may give. */
const MOST = 500;

export interface Prompt {
	name: string;
	title?: string;
	description?: string;
	arguments?: { name: string; description?: string; required?: boolean }[];
}

export interface PromptMessage {
	role: "user" | "assistant";
	content: ContentBlock;
}

export interface Listing {
	tools: Tool[];
	resources: Resource[];
	templates: ResourceTemplate[];
	prompts: Prompt[];
	/** The server offers resources, even if it lists none now. */
	offersResources: boolean;
}

export type Where =
	| { command: string; args: string[]; env: Record<string, string>; cwd?: string }
	| { url: string; headers: Record<string, string>; auth?: AuthProvider };

export interface Events {
	/** One of the lists is not what it was. */
	changed(): void;
	/** The connection is over, and Vision did not end it. */
	ended(why: string): void;
}

/** What a server program inherits: enough to run, and none of what else this process happens to carry. */
export const INHERITED = ["HOME", "USER", "LOGNAME", "SHELL", "TERM", "TMPDIR", "LANG", "PATH"];

function environment(extra: Record<string, string>): Record<string, string> {
	const env: Record<string, string> = {};
	for (const name of INHERITED) if (process.env[name]) env[name] = process.env[name] as string;
	// An app opened from Finder has a bare PATH, so the usual places for node, npx and uvx are added.
	env.PATH = [...(env.PATH?.split(delimiter) ?? []), dirname(process.execPath), "/opt/homebrew/bin", "/usr/local/bin"].join(delimiter);
	return { ...env, ...extra };
}

/** A redirect would carry a token somewhere the file does not name. */
const noRedirect: McpFetch = (input, init) => fetch(input, { ...init, redirect: "error" });

export function transportFor(where: Where): () => McpTransport {
	if ("command" in where) {
		return () =>
			new StdioTransport({ command: where.command, args: where.args, env: environment(where.env), inheritEnv: false, ...(where.cwd ? { cwd: where.cwd } : {}) });
	}
	return () => new StreamableHttpTransport({ url: where.url, headers: where.headers, fetch: noRedirect, ...(where.auth ? { authProvider: where.auth } : {}) });
}

export interface Options {
	/** A program's working folder, given to it as its one root. */
	root?: string;
	protocol?: McpProtocolMode;
	/** For a tool call, in milliseconds. */
	timeout?: number;
}

export class Connection {
	listing: Listing = { tools: [], resources: [], templates: [], prompts: [], offersResources: false };
	private closing = false;
	private over = false;
	/** The lists being read again, and those that changed meanwhile. */
	private reading = new Set<Kind>();
	private again = new Set<Kind>();

	private constructor(
		private readonly client: McpClient,
		private readonly transport: McpTransport,
		private readonly options: Options,
		private readonly events: Events,
	) {}

	/** Starts or reaches a server, shakes hands and reads its lists. */
	static async open(transport: () => McpTransport, options: Options, events: Events): Promise<Connection> {
		try {
			return await Connection.attempt(transport(), options, events);
		} catch (error) {
			// Some programs that speak only the newest revision exit when asked the old way: a new process may work.
			if (!(error instanceof McpInitializeRejectedError) || options.protocol) throw error;
			try {
				return await Connection.attempt(transport(), { ...options, protocol: STATELESS_PROTOCOL_VERSION }, events);
			} catch {
				throw error;
			}
		}
	}

	private static async attempt(transport: McpTransport, options: Options, events: Events): Promise<Connection> {
		const client = new McpClient({
			name: "vision",
			version: "1",
			requestTimeoutMs: START,
			...(options.protocol ? { protocol: options.protocol } : {}),
			...(options.root ? { roots: [{ uri: pathToFileURL(options.root).href }], capabilities: { roots: {} } } : {}),
		});
		const connection = new Connection(client, transport, options, events);
		// Before connecting, so a change the server announces at once is not missed.
		for (const kind of KINDS) client.onNotification(`notifications/${kind}/list_changed`, () => void connection.reread(kind));
		client.onError((error) => {
			// The stream a server sends its notifications on is gone for good: connect afresh.
			if (error.message.includes("could not be reopened")) connection.end("The server stopped answering.");
		});
		client.onClose(() => connection.end(connection.stopped()));
		try {
			await client.connect(transport);
			for (const kind of KINDS) await connection.list(kind);
			await connection.listen();
		} catch (error) {
			const said = connection.complaint();
			await connection.close();
			if (said && error instanceof McpConnectionClosedError) throw new Error(`The server stopped. It said: ${said}`);
			throw error;
		}
		return connection;
	}

	/** The last line a program wrote to its error output: usually why it stopped. */
	private complaint(): string {
		if (!(this.transport instanceof StdioTransport)) return "";
		return this.transport.stderr.trim().split("\n").at(-1)?.slice(0, 300) ?? "";
	}

	private stopped(): string {
		const said = this.complaint();
		return `The server stopped.${said ? ` It said: ${said}` : ""}`;
	}

	private end(why: string): void {
		if (this.closing || this.over) return;
		this.over = true;
		this.events.ended(why);
	}

	private async list(kind: Kind): Promise<void> {
		const offered = this.client.serverCapabilities?.[kind];
		if (!offered) return;
		if (kind === "tools") {
			this.listing.tools = (await this.client.listTools()).filter((tool) => typeof tool.name === "string" && tool.name).slice(0, MOST);
		} else if (kind === "resources") {
			this.listing.offersResources = true;
			this.listing.resources = (await orNothing(this.client.listResources())).slice(0, MOST);
			this.listing.templates = (await orNothing(this.client.listResourceTemplates())).slice(0, MOST);
		} else this.listing.prompts = (await orNothing(this.prompts())).slice(0, MOST);
	}

	/** The library has no call of its own for prompts, so the pages are followed here. */
	private async prompts(): Promise<Prompt[]> {
		const all: Prompt[] = [];
		let cursor: string | undefined;
		for (let page = 0; page < 20; page += 1) {
			const found = await this.client.request<{ prompts?: Prompt[]; nextCursor?: string }>("prompts/list", cursor ? { cursor } : {});
			all.push(...(found.prompts ?? []).filter((prompt) => typeof prompt?.name === "string" && prompt.name));
			cursor = found.nextCursor;
			if (!cursor) break;
		}
		return all;
	}

	private async reread(kind: Kind): Promise<void> {
		if (this.reading.has(kind)) {
			this.again.add(kind);
			return;
		}
		this.reading.add(kind);
		try {
			do {
				this.again.delete(kind);
				await this.list(kind);
			} while (this.again.has(kind));
			if (!this.closing) this.events.changed();
		} catch {
			// The old list stays; a server that is gone says so by closing.
		} finally {
			this.reading.delete(kind);
		}
	}

	/** On the newest revision a server sends changes only over a stream that is asked for. */
	private async listen(): Promise<void> {
		if (this.client.protocolVersion !== STATELESS_PROTOCOL_VERSION) return;
		const capabilities = this.client.serverCapabilities ?? {};
		const filter = {
			...(capabilities.tools?.listChanged ? { toolsListChanged: true } : {}),
			...(capabilities.resources?.listChanged ? { resourcesListChanged: true } : {}),
			...(capabilities.prompts?.listChanged ? { promptsListChanged: true } : {}),
		};
		if (Object.keys(filter).length === 0) return;
		const subscription = await this.client.listen(filter);
		subscription.closed.then(
			() => this.end("The server ended the stream of changes."),
			() => this.end("The server stopped answering."),
		);
	}

	call(name: string, args: Record<string, unknown>, signal?: AbortSignal): Promise<CallToolResult> {
		// Asking for progress keeps a long call that reports it from timing out.
		return this.client.callTool(name, args, { ...(signal ? { signal } : {}), timeoutMs: this.options.timeout ?? RUN, onProgress: () => undefined });
	}

	read(uri: string, signal?: AbortSignal): Promise<ReadResourceResult> {
		return this.client.readResource(uri, { ...(signal ? { signal } : {}), timeoutMs: this.options.timeout ?? RUN });
	}

	async prompt(name: string, args: Record<string, string>, signal?: AbortSignal): Promise<PromptMessage[]> {
		const found = await this.client.request<{ messages?: PromptMessage[] }>("prompts/get", { name, arguments: args }, { ...(signal ? { signal } : {}), timeoutMs: START });
		return found.messages ?? [];
	}

	/** Ends it: a program's input is closed, then it and what it started are stopped. */
	async close(): Promise<void> {
		this.closing = true;
		await this.client.close().catch(() => undefined);
	}
}

const KINDS = ["tools", "resources", "prompts"] as const;
type Kind = (typeof KINDS)[number];

/** A server may declare a capability and not answer one of its lists. That costs the list, not the connection. */
async function orNothing<T>(list: Promise<T[]>): Promise<T[]> {
	try {
		return await list;
	} catch (error) {
		if (error instanceof McpError) return [];
		throw error;
	}
}

/** Why something did not work, as a sentence the app can show. */
export function explain(error: unknown, command?: string): string {
	if (error instanceof McpAuthRequiredError || (error instanceof McpHttpError && error.status === 403)) return "The server did not accept the token.";
	if (error instanceof McpSessionExpiredError) return "The server ended the session.";
	if (error instanceof McpHttpError) return `The server answered ${error.status}.`;
	if (error instanceof McpTimeoutError) return "The server did not answer in time.";
	if (error instanceof McpAbortError) return "It was stopped.";
	if (error instanceof McpConnectionClosedError) return "The server stopped.";
	if (error instanceof McpError) return `The server said: ${error.message}`;
	if (error instanceof Error && (error as NodeJS.ErrnoException).code === "ENOENT" && command) return `There is no program called “${command}”, or its folder is missing.`;
	// `fetch` reports a network failure as a TypeError.
	if (error instanceof TypeError) return "Couldn't reach the server. Check the address and your connection.";
	return error instanceof Error ? error.message : String(error);
}

/** Trying again cannot help: what is wrong is in the entry, the program or the token. */
export function permanent(error: unknown): boolean {
	return error instanceof McpAuthRequiredError || (error instanceof McpHttpError && error.status === 403) || (error as NodeJS.ErrnoException)?.code === "ENOENT";
}
