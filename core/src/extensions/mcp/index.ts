/**
 * MCP servers you add yourself, in `<data folder>/mcp.json`:
 *
 *     { "servers": {
 *         "tracker": { "command": "npx", "args": ["-y", "some-server"], "env": { "REGION": "eu" }, "tokenEnv": "TRACKER_TOKEN" },
 *         "docs": { "url": "https://example.com/mcp", "token": true }
 *     } }
 *
 * No token is written there. `tokenEnv` (a program) or `token` (an address) says one is needed; the app keeps it in the
 * Keychain and hands it over with `mcp.setToken`, and it lives only in memory here.
 *
 * A server's tools are offered to the chat assistant. One the server marks read-only runs without asking; every other
 * waits for the engineer, who may allow it once or always.
 */
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { AssistantTool, VisionAPI } from "../../api.js";
import { clip, loadJson, message, param, saveJson, serviceAddress } from "../shared.js";
import { asText, McpClient, type McpTool, type Where } from "./client.js";

interface Definition {
	command?: string;
	args?: string[];
	env?: Record<string, string>;
	cwd?: string;
	url?: string;
	tokenEnv?: string;
	token?: boolean;
	headers?: unknown;
}

type State = "starting" | "ready" | "needs-token" | "error";

interface Server {
	name: string;
	definition: Definition;
	/** What a saved token and a standing "always allow" belong to. A changed command or address loses both. */
	target: string;
	state: State;
	error: string | null;
	tools: McpTool[];
	client?: McpClient;
	/** In memory only. Never logged, stored or reported. */
	token?: string;
	/** Which attempt to connect is current, so a slow old one is dropped. */
	attempt: number;
}

const NAME = /^[a-z][a-z0-9-]{0,23}$/;
const SECRET = /token|secret|passw|api_?key|credential|authorization/i;

const needsToken = (definition: Definition) => Boolean(definition.url ? definition.token : definition.tokenEnv);

/** One line saying what would be run or reached. */
const describe = (d: Definition) => (d.url ? d.url : [d.command, ...(d.args ?? [])].join(" "));

const targetOf = (d: Definition) => createHash("sha256").update(JSON.stringify([d.url ?? null, d.command ?? null, d.args ?? [], d.env ?? {}, d.cwd ?? null, d.tokenEnv ?? null])).digest("hex").slice(0, 16);

/** Why a definition cannot be used, or nothing. */
function wrong(definition: Definition): string | undefined {
	if (!definition || typeof definition !== "object") return "It needs a “command” or a “url”.";
	if (Boolean(definition.command) === Boolean(definition.url)) return "It needs either a “command” or a “url”.";
	if (definition.headers !== undefined || Object.keys(definition.env ?? {}).some((name) => SECRET.test(name))) {
		return "Don't write tokens in mcp.json. Name a program's variable in “tokenEnv”, or set “token”: true for an address, and add the token in Settings.";
	}
	if (definition.args !== undefined && !(Array.isArray(definition.args) && definition.args.every((a) => typeof a === "string"))) return "“args” must be a list of words.";
	if (definition.url) {
		try {
			serviceAddress(definition.url, "");
			const url = new URL(definition.url);
			if (url.username || url.password || [...url.searchParams.keys()].some((key) => SECRET.test(key))) return "Don't write tokens in the address. Set “token”: true and add it in Settings.";
		} catch (error) {
			return message(error);
		}
	}
	return undefined;
}

export default function mcp(vision: VisionAPI): void {
	const file = join(vision.home, "mcp.json");
	const allowedFile = join(vision.dataDir, "allowed.json");
	const allowed = loadJson<Record<string, { target: string; tools: string[] }>>(allowedFile, {});
	let servers: Server[] = [];
	let problem: string | null = null;

	const changed = () => vision.notify("mcp.changed", {});
	/** A server's own words, with the token it was given taken out. */
	const safe = (server: Server, text: string) => (server.token ? text.split(server.token).join("•••") : text);

	function isAllowed(server: Server, tool: string): boolean {
		const entry = allowed[server.name];
		return entry?.target === server.target && entry.tools.includes(tool);
	}

	function allow(server: Server, tool: string, yes: boolean): void {
		const kept = allowed[server.name]?.target === server.target ? (allowed[server.name]?.tools ?? []) : [];
		allowed[server.name] = { target: server.target, tools: [...kept.filter((name) => name !== tool), ...(yes ? [tool] : [])] };
		saveJson(allowedFile, allowed);
		changed();
	}

	function drop(server: Server): void {
		server.attempt += 1;
		server.client?.close();
		delete server.client;
		server.tools = [];
	}

	function fail(server: Server, why: string): void {
		drop(server);
		server.state = "error";
		server.error = clip(safe(server, why), 400);
		vision.log(`server ${server.name}: ${server.error}`);
		changed();
	}

	/** Never throws and is never waited for by anything that matters: a server that cannot start only says so. */
	async function start(server: Server): Promise<void> {
		drop(server);
		const attempt = server.attempt;
		const d = server.definition;
		server.error = null;
		if (needsToken(d) && !server.token) {
			server.state = "needs-token";
			return changed();
		}
		server.state = "starting";
		changed();
		const where: Where = d.url
			? { url: d.url, ...(server.token ? { token: server.token } : {}) }
			: {
					command: (d.command as string).replace(/^~(?=\/)/, homedir()),
					args: d.args ?? [],
					env: { ...d.env, ...(d.tokenEnv && server.token ? { [d.tokenEnv]: server.token } : {}) },
					...(d.cwd ? { cwd: d.cwd.replace(/^~(?=\/|$)/, homedir()) } : {}),
				};
		const current = () => attempt === server.attempt;
		try {
			const client = await McpClient.connect(where, {
				changed: () => {
					if (!current()) return;
					void server.client?.tools().then((tools) => {
						if (current()) server.tools = tools;
						changed();
					}, () => undefined);
				},
				ended: (why) => {
					if (current() && server.client) fail(server, why);
				},
			});
			if (!current()) return client.close();
			server.client = client;
			const tools = await client.tools();
			if (!current()) return;
			server.tools = tools;
			server.state = "ready";
			changed();
		} catch (error) {
			if (current()) fail(server, message(error));
		}
	}

	/** Reads the file again and starts what it names. A token already given stays with an unchanged server. */
	function load(): Promise<unknown> {
		const before = new Map(servers.map((server) => [server.name, server]));
		for (const server of servers) drop(server);
		servers = [];
		problem = null;
		let defined: Record<string, Definition> = {};
		if (existsSync(file)) {
			try {
				const parsed = JSON.parse(readFileSync(file, "utf8")) as { servers?: unknown };
				if (!parsed.servers || typeof parsed.servers !== "object") throw new Error("It needs a “servers” object.");
				defined = parsed.servers as Record<string, Definition>;
			} catch (error) {
				problem = `mcp.json could not be read: ${message(error)}`;
			}
		}
		for (const [name, definition] of Object.entries(defined)) {
			const target = targetOf(definition ?? {});
			const server: Server = { name, definition, target, state: "starting", error: null, tools: [], attempt: 0 };
			const kept = before.get(name);
			if (kept?.token && kept.target === target) server.token = kept.token;
			servers.push(server);
		}
		changed();
		return Promise.all(
			servers.map((server) => {
				const why = NAME.test(server.name) ? wrong(server.definition) : "A server's name is lower-case letters, digits and dashes, at most 24.";
				if (!why) return start(server);
				server.state = "error";
				server.error = why;
				return undefined;
			}),
		);
	}

	const toolName = (server: Server, tool: McpTool) => `${server.name}__${tool.name}`.replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 64);

	vision.registerTools(() =>
		servers
			.filter((server) => server.state === "ready")
			.flatMap((server) =>
				server.tools.map((tool): AssistantTool => {
					const readOnly = tool.annotations?.readOnlyHint === true;
					const { $schema: _, ...schema } = tool.inputSchema ?? {};
					return {
						name: toolName(server, tool),
						description: clip(`From the ${server.name} server. ${tool.description ?? ""}`, 1_000),
						parameters: schema.type === "object" ? schema : { type: "object", properties: {} },
						readOnly,
						title: () => `${server.name}: ${tool.name}`,
						always: { allowed: () => isAllowed(server, tool.name), remember: () => allow(server, tool.name, true) },
						run: async (args, signal) => {
							if (!server.client) throw new Error(`The ${server.name} server is not running.`);
							try {
								const result = await server.client.run(tool.name, args, signal);
								return { text: safe(server, asText(result)), isError: result.isError === true };
							} catch (error) {
								throw new Error(safe(server, message(error)));
							}
						},
					};
				}),
			),
	);

	const status = () => ({
		file,
		problem,
		servers: servers.map((server) => ({
			name: server.name,
			kind: server.definition?.url ? "address" : "program",
			runs: server.definition ? describe(server.definition) : "",
			target: server.target,
			needsToken: Boolean(server.definition && needsToken(server.definition)),
			state: server.state,
			error: server.error,
			tools: server.tools.map((tool) => ({
				name: tool.name,
				description: clip(tool.description ?? "", 200),
				access: tool.annotations?.readOnlyHint === true ? "reads" : isAllowed(server, tool.name) ? "always" : "asks",
			})),
		})),
	});

	const named = (p: Record<string, unknown>) => {
		const server = servers.find((candidate) => candidate.name === param(p, "name"));
		if (!server) throw new Error("mcp.json has no such server.");
		return server;
	};

	vision.registerMethod("mcp.status", status);
	vision.registerMethod("mcp.reload", async () => {
		await load();
		return status();
	});
	vision.registerMethod("mcp.setToken", async (p) => {
		const server = named(p);
		// The app says which server it saved the token for, so an edited file does not receive it.
		if (param(p, "target") !== server.target) throw new Error("This server's entry changed. Add its token again.");
		const token = param(p, "token");
		if (token) server.token = token;
		else delete server.token;
		if (!wrong(server.definition)) await start(server);
		return status();
	});
	vision.registerMethod("mcp.askAgain", (p) => {
		allow(named(p), param(p, "tool"), false);
		return status();
	});
	vision.on("shutdown", () => {
		for (const server of servers) drop(server);
	});

	// Not awaited: the core does not wait for anyone's server to come up. With no file there is nothing to say.
	if (existsSync(file)) void load();
}
