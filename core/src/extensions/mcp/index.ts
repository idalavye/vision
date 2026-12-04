/**
 * MCP servers you add yourself, in `<data folder>/mcp.json` (see config.ts for its shape) or under Settings.
 *
 * A server's tools are offered to the chat assistant, and so are two tools that read its resources. A tool the server
 * marks read-only runs without asking; every other waits for the engineer, who may allow it once or always. Prompts are
 * offered to the engineer, for the message box.
 *
 * Secrets and sign-ins are the app's to keep: it hands them over with `mcp.setSecrets` and `mcp.setOAuth`, and takes a
 * renewed sign-in back with `mcp.takeCredentials`. They live only in memory here.
 */
import { existsSync } from "node:fs";
import { join } from "node:path";
import { createMcpResultSchema, createMcpToolName, mcpNamespace, mcpServerSummary, McpSessionExpiredError, normalizeMcpInputSchema, type Tool } from "@earendil-works/pi-mcp";
import { createMcpAuthProvider, McpOAuthAuthorizationRequiredError, type OAuthChallenge } from "@earendil-works/pi-mcp/oauth";
import type { AssistantTool, VisionAPI } from "../../api.js";
import { arg, clip, loadJson, message, param, saveJson, takes } from "../shared.js";
import { OAuthStore, signIn } from "./auth.js";
import { Connection, explain, permanent, transportFor } from "./client.js";
import { describe, editable, edited, type Edit, type Entry, oauthSettings, readEntries, resolved, signsIn, slots, targetOf, writeEntry, wrong } from "./config.js";
import { masked, Outputs, promptText, READ_OUTPUT, READ_RESOURCE, resourceAnswer, textAnswer, toolAnswer } from "./content.js";

type State = "connecting" | "connected" | "needs-token" | "needs-sign-in" | "failed" | "disabled";

/** The first wait before trying a server again; each one after is twice as long. */
const RETRY = Number(process.env.VISION_MCP_RETRY_MS) || 1_000;
const RETRIES = 6;
/** A connection that lasted this long was a good one: the next failure starts the count again. */
const STEADY = RETRY * 30;

const SIGN_IN_FIRST = "Sign in to this server under Settings → MCP servers.";

interface Server {
	name: string;
	entry: Entry;
	/** The entry as written, to tell whether a reload changed it. */
	written: string;
	target: string;
	/** Why the entry cannot be used. */
	invalid: string | undefined;
	state: State;
	error: string | null;
	retrying: boolean;
	/** In memory only. Never logged, stored or reported. */
	secrets: Map<string, string>;
	oauth: OAuthStore;
	challenge?: OAuthChallenge;
	signingIn?: AbortController;
	connection?: Connection;
	/** Which attempt to connect is current, so a slow old one is dropped. */
	attempt: number;
	retries: number;
	timer?: NodeJS.Timeout;
	connectedAt?: number;
}

export default function mcp(vision: VisionAPI): void {
	const file = join(vision.home, "mcp.json");
	const allowedFile = join(vision.dataDir, "allowed.json");
	const offFile = join(vision.dataDir, "disabled-tools.json");
	const allowed = loadJson<Record<string, { target: string; tools: string[] }>>(allowedFile, {});
	const off = loadJson<Record<string, string[]>>(offFile, {});
	const outputs = new Outputs(join(vision.dataDir, "output"));
	let servers: Server[] = [];
	let problem: string | null = null;
	let stopping = false;

	const changed = () => vision.notify("mcp.changed", {});
	/** Everything about a server that must never be shown. */
	const secretsOf = (server: Server) => [...server.secrets.values(), ...server.oauth.secrets()].filter((secret) => secret.length >= 4);
	/** A server's own words, with the secrets it was given taken out. */
	const safe = (server: Server, text: string) => masked(text, secretsOf(server));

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

	const isOff = (server: Server, tool: string) => off[server.name]?.includes(tool) === true;

	const missing = (server: Server) => slots(server.entry).filter((slot) => !server.secrets.has(slot));

	/** Ends what is running or waiting for a server. */
	async function drop(server: Server): Promise<void> {
		server.attempt += 1;
		clearTimeout(server.timer);
		server.retrying = false;
		const { connection } = server;
		delete server.connection;
		delete server.connectedAt;
		await connection?.close();
	}

	function settle(server: Server, state: State, error: string | null = null): void {
		server.state = state;
		server.error = error === null ? null : clip(safe(server, error), 400);
		if (server.error) vision.log(`server ${server.name}: ${server.error}`);
		changed();
	}

	/** Says what went wrong and, unless trying again cannot help, tries again after a growing wait. */
	function fail(server: Server, why: string, again: boolean): void {
		if (server.connectedAt && Date.now() - server.connectedAt > STEADY) server.retries = 0;
		void drop(server);
		if (!again || stopping) return settle(server, "failed", why);
		if (server.retries >= RETRIES) return settle(server, "failed", `${why} Press Reconnect to try again.`);
		const wait = RETRY * 2 ** server.retries;
		server.retries += 1;
		settle(server, "failed", why);
		server.retrying = true;
		server.timer = setTimeout(() => void start(server), wait);
		server.timer.unref();
	}

	/** Never throws: a server that cannot start only says so. */
	async function start(server: Server): Promise<void> {
		await drop(server);
		const attempt = server.attempt;
		const current = () => attempt === server.attempt && servers.includes(server);
		if (server.invalid) return settle(server, "failed", server.invalid);
		if (server.entry.enabled === false) return settle(server, "disabled");
		if (missing(server).length > 0) return settle(server, "needs-token");
		settle(server, "connecting");
		const { entry } = server;
		try {
			const where = resolved(entry, server.secrets);
			const auth =
				"url" in where && signsIn(entry)
					? createMcpAuthProvider({
							serverUrl: where.url as string,
							store: server.oauth,
							clientName: "Vision",
							settings: () => oauthSettings(entry, server.secrets),
							onChallenge: (challenge) => {
								server.challenge = challenge;
							},
						})
					: undefined;
			const connection = await Connection.open(
				transportFor({ ...where, ...(auth ? { auth } : {}) } as Parameters<typeof transportFor>[0]),
				{
					...("cwd" in where && where.cwd ? { root: where.cwd } : {}),
					...(entry.protocol === "2026-07-28" ? { protocol: entry.protocol } : {}),
					...(entry.timeout ? { timeout: entry.timeout * 1000 } : {}),
				},
				{
					changed: () => {
						if (current()) changed();
					},
					ended: (why) => {
						if (current() && server.connection) fail(server, why, true);
					},
				},
			);
			if (!current()) return void connection.close();
			server.connection = connection;
			server.connectedAt = Date.now();
			settle(server, "connected");
		} catch (error) {
			if (!current()) return;
			if (error instanceof McpOAuthAuthorizationRequiredError) return settle(server, "needs-sign-in");
			fail(server, explain(error, entry.command), !permanent(error));
		}
	}

	/** Starts a server the engineer asked for: the count of failures begins again. */
	function connect(server: Server): Promise<void> {
		server.retries = 0;
		return start(server);
	}

	/**
	 * Reads the file again. With `all`, every server is started afresh; otherwise only those whose entry changed. Secrets
	 * and sign-ins stay with a server whose command or address is the same.
	 */
	async function load(all: boolean): Promise<void> {
		let entries: [string, Entry][] = [];
		problem = null;
		if (existsSync(file)) {
			try {
				entries = readEntries(file);
			} catch (error) {
				problem = message(error);
			}
		}
		const before = new Map(servers.map((server) => [server.name, server]));
		const namespaces = new Set<string>();
		const starting: Server[] = [];
		servers = entries.map(([name, entry]) => {
			const written = JSON.stringify(entry);
			const old = before.get(name);
			if (old && !all && old.written === written) {
				namespaces.add(mcpNamespace(name));
				return old;
			}
			const target = targetOf(entry);
			const kept = old && old.target === target ? old : undefined;
			const taken = namespaces.has(mcpNamespace(name));
			namespaces.add(mcpNamespace(name));
			const server: Server = {
				name,
				entry,
				written,
				target,
				invalid: wrong(name, entry) ?? (taken ? "Another server's name differs only in dashes and underscores. Rename one." : undefined),
				state: "connecting",
				error: null,
				retrying: false,
				secrets: kept?.secrets ?? new Map(),
				oauth: kept?.oauth ?? new OAuthStore(() => vision.notify("mcp.credentials", {})),
				attempt: 0,
				retries: 0,
			};
			starting.push(server);
			return server;
		});
		const dropped = [...before.values()].filter((server) => !servers.includes(server));
		for (const server of dropped) server.signingIn?.abort();
		await Promise.all(dropped.map(drop));
		changed();
		await Promise.all(starting.map(start));
	}

	/** A connected server, or a sentence for the model saying why not. */
	function connected(name: string): Server & { connection: Connection } {
		const server = servers.find((candidate) => candidate.name === name);
		if (!server) throw new Error(`There is no MCP server called ${name}.`);
		if (server.state === "needs-sign-in") throw new Error(`The ${name} server needs you to sign in. ${SIGN_IN_FIRST}`);
		if (!server.connection) throw new Error(`The ${name} server is not running.${server.error ? ` ${server.error}` : ""}`);
		return server as Server & { connection: Connection };
	}

	/** Asks a server for something, and keeps its state true to what happened. */
	async function ask<T>(name: string, request: (connection: Connection) => Promise<T>, retried = false): Promise<T> {
		const server = connected(name);
		try {
			return await request(server.connection);
		} catch (error) {
			if (error instanceof McpOAuthAuthorizationRequiredError) {
				await drop(server);
				settle(server, "needs-sign-in");
				throw new Error(`The ${name} server needs you to sign in again. ${SIGN_IN_FIRST}`);
			}
			// The server turned the request away without running it, so a new session may send it again.
			if (error instanceof McpSessionExpiredError && !retried) {
				await connect(server);
				return ask(name, request, true);
			}
			const why = safe(server, explain(error));
			if (error instanceof TypeError) fail(server, why, true);
			throw new Error(why);
		}
	}

	/** The names the assistant knows each connected server's tools by. */
	function named(): { server: Server; tool: Tool; name: string }[] {
		const taken = new Set<string>();
		return servers.flatMap((server) =>
			(server.connection?.listing.tools ?? []).map((tool) => {
				const name = createMcpToolName(server.name, tool.name, (candidate) => taken.has(candidate));
				taken.add(name);
				return { server, tool, name };
			}),
		);
	}

	function serverTools(): AssistantTool[] {
		return named()
			.filter(({ server, tool }) => !isOff(server, tool.name))
			.map(({ server, tool, name }): AssistantTool => {
				const summary = safe(server, mcpServerSummary(server.entry.description, undefined));
				return {
					name,
					description: clip(`From the ${server.name} server. ${safe(server, tool.description ?? "")}`, 1_000),
					parameters: normalizeMcpInputSchema(withoutDialect(tool.inputSchema ?? {})),
					readOnly: tool.annotations?.readOnlyHint === true,
					title: () => `${server.name}: ${tool.name}`,
					namespace: { name: mcpNamespace(server.name), description: clip(summary || `Tools of the ${server.name} MCP server.`, 200) },
					structuredSchema: createMcpResultSchema(undefined),
					always: { allowed: () => isAllowed(server, tool.name), remember: () => allow(server, tool.name, true) },
					run: async (args, signal) => {
						const result = await ask(server.name, (connection) => connection.call(tool.name, args, signal));
						return toolAnswer(server.name, result, secretsOf(server), outputs);
					},
				};
			});
	}

	/** The servers that offer resources, or the one named. */
	function holding(name: string): Server[] {
		if (name) return [connected(name)];
		return servers.filter((server) => server.connection?.listing.offersResources);
	}

	function listResources(name: string): string {
		const found = holding(name).map((server) => {
			const { resources, templates } = server.connection!.listing;
			const line = (uri: string, item: { name: string; mimeType?: string; description?: string }) =>
				`- ${uri} “${item.name}”${item.mimeType ? ` (${item.mimeType})` : ""}${item.description ? `: ${clip(item.description, 200)}` : ""}`;
			return safe(
				server,
				[
					`Server ${server.name}:`,
					...(resources.length === 0 ? ["- no resources listed"] : resources.map((resource) => line(resource.uri, resource))),
					...(templates.length === 0 ? [] : ["Templates (fill the {parts} in, then read the address):", ...templates.map((template) => line(template.uriTemplate, template))]),
				].join("\n"),
			);
		});
		return found.join("\n\n") || "No connected server offers resources.";
	}

	function sharedTools(): AssistantTool[] {
		const tools: AssistantTool[] = [];
		const holders = servers.filter((server) => server.connection?.listing.offersResources).map((server) => server.name);
		if (holders.length > 0) {
			tools.push(
				{
					name: "list_mcp_resources",
					description: `List the resources and resource templates of MCP servers (${holders.join(", ")}). Give a server to list only its own.`,
					parameters: { type: "object", properties: { server: { type: "string" } }, additionalProperties: false },
					readOnly: true,
					title: (args) => (arg(args, "server") ? `${arg(args, "server")}: list resources` : "List MCP resources"),
					run: async (args) => ({ content: await textAnswer(listResources(arg(args, "server")), outputs) }),
				},
				{
					name: READ_RESOURCE,
					description: "Read one resource of an MCP server, by its address (uri) as listed, or as filled in from a template.",
					parameters: takes({ server: "The server's name.", uri: "The resource's address." }),
					readOnly: true,
					title: (args) => `${arg(args, "server")}: read ${clip(arg(args, "uri"), 80)}`,
					run: async (args, signal) => {
						const name = arg(args, "server");
						const result = await ask(name, (connection) => connection.read(arg(args, "uri"), signal));
						return { content: await resourceAnswer(name, result.contents ?? [], secretsOf(connected(name)), outputs) };
					},
				},
			);
		}
		if (!outputs.empty || servers.some((server) => server.connection)) {
			tools.push({
				name: READ_OUTPUT,
				description: "Read a part of a long answer an MCP server gave, from the file the answer names. offset and limit count characters.",
				parameters: {
					type: "object",
					properties: { file: { type: "string" }, offset: { type: "integer" }, limit: { type: "integer" } },
					required: ["file"],
					additionalProperties: false,
				},
				readOnly: true,
				title: () => "Read a saved MCP answer",
				run: (args) => outputs.read(arg(args, "file"), Number(args.offset ?? 0), Number(args.limit ?? 0)),
			});
		}
		return tools;
	}

	vision.registerTools(() => [...serverTools(), ...sharedTools()]);

	function view(server: Server) {
		const listing = server.connection?.listing;
		const hide = (text: string) => clip(safe(server, text), 200);
		return {
			name: server.name,
			kind: server.entry.url ? "address" : "program",
			runs: describe(server.entry),
			target: server.target,
			state: server.state,
			error: server.error,
			retrying: server.retrying,
			enabled: server.entry.enabled !== false,
			secrets: slots(server.entry).map((slot) => ({ slot, set: server.secrets.has(slot) })),
			signsIn: !server.invalid && signsIn(server.entry),
			signedIn: server.oauth.signedIn,
			signingIn: server.signingIn !== undefined,
			tools: (listing?.tools ?? []).map((tool) => ({
				name: tool.name,
				description: hide(tool.description ?? ""),
				access: tool.annotations?.readOnlyHint === true ? "reads" : isAllowed(server, tool.name) ? "always" : "asks",
				enabled: !isOff(server, tool.name),
			})),
			resources: (listing?.resources.length ?? 0) + (listing?.templates.length ?? 0),
			prompts: (listing?.prompts ?? []).map((prompt) => ({
				name: prompt.name,
				description: hide(prompt.description ?? prompt.title ?? ""),
				arguments: (prompt.arguments ?? []).map((argument) => ({ name: argument.name, required: argument.required === true })),
			})),
		};
	}

	const status = () => ({ file, problem, servers: servers.map(view) });

	const server = (p: Record<string, unknown>) => {
		const found = servers.find((candidate) => candidate.name === param(p, "name"));
		if (!found) throw new Error("mcp.json has no such server.");
		return found;
	};
	/** The app says which command or address it saved a secret for, so an edited entry does not receive it. */
	const same = (p: Record<string, unknown>) => {
		const found = server(p);
		if (param(p, "target") !== found.target) throw new Error("This server's entry changed. Add its secrets again.");
		return found;
	};

	vision.registerMethod("mcp.status", status);
	vision.registerMethod("mcp.reload", async () => {
		await load(true);
		return status();
	});
	vision.registerMethod("mcp.reconnect", async (p) => {
		await connect(server(p));
		return status();
	});
	vision.registerMethod("mcp.setSecrets", async (p) => {
		const found = same(p);
		const values = typeof p.values === "object" && p.values !== null ? (p.values as Record<string, unknown>) : {};
		for (const slot of slots(found.entry)) {
			const value = values[slot];
			if (typeof value !== "string") continue;
			if (value.trim()) found.secrets.set(slot, value.trim());
			else found.secrets.delete(slot);
		}
		await connect(found);
		return status();
	});
	vision.registerMethod("mcp.setOAuth", async (p) => {
		const found = same(p);
		try {
			found.oauth.restore(param(p, "state"));
		} catch {
			throw new Error("That saved sign-in could not be read. Sign in again.");
		}
		await connect(found);
		return status();
	});
	// Only the app can ask: no extension and no tool reaches the app's channel.
	vision.registerMethod("mcp.takeCredentials", () => ({
		credentials: servers
			.filter((candidate) => candidate.oauth.unsaved)
			.map((candidate) => {
				candidate.oauth.unsaved = false;
				return { name: candidate.name, target: candidate.target, state: candidate.oauth.saved() };
			}),
	}));
	vision.registerMethod("mcp.signIn", async (p) => {
		const found = server(p);
		if (found.invalid || !signsIn(found.entry)) throw new Error("This server does not sign in this way.");
		found.signingIn?.abort();
		const stop = new AbortController();
		found.signingIn = stop;
		const over = () => {
			if (found.signingIn === stop) delete found.signingIn;
		};
		try {
			const flow = await signIn({
				serverUrl: found.entry.url as string,
				store: found.oauth,
				settings: oauthSettings(found.entry, found.secrets),
				...(found.challenge ? { challenge: found.challenge } : {}),
				signal: stop.signal,
			});
			void flow.finished.then(
				() => {
					over();
					if (!stop.signal.aborted && servers.includes(found)) void connect(found);
				},
				(error) => {
					over();
					if (!stop.signal.aborted && servers.includes(found)) settle(found, "needs-sign-in", `Signing in did not work: ${message(error)}`);
				},
			);
			changed();
			return { url: flow.url };
		} catch (error) {
			over();
			throw new Error(`Signing in did not work: ${clip(safe(found, explain(error)), 300)}`);
		}
	});
	vision.registerMethod("mcp.cancelSignIn", (p) => {
		const found = server(p);
		found.signingIn?.abort();
		delete found.signingIn;
		changed();
		return status();
	});
	vision.registerMethod("mcp.signOut", async (p) => {
		const found = server(p);
		found.signingIn?.abort();
		delete found.signingIn;
		found.oauth.forget();
		await connect(found);
		return status();
	});
	vision.registerMethod("mcp.askAgain", (p) => {
		allow(server(p), param(p, "tool"), false);
		return status();
	});
	vision.registerMethod("mcp.setEnabled", async (p) => {
		const found = server(p);
		const { enabled: _, ...entry } = found.entry;
		writeEntry(file, found.name, found.name, p.enabled === true ? entry : { ...entry, enabled: false });
		await load(false);
		return status();
	});
	vision.registerMethod("mcp.setToolEnabled", (p) => {
		const found = server(p);
		const tool = param(p, "tool");
		off[found.name] = [...(off[found.name] ?? []).filter((name) => name !== tool), ...(p.enabled === true ? [] : [tool])];
		saveJson(offFile, off);
		changed();
		return status();
	});
	vision.registerMethod("mcp.entry", (p) => ({ name: server(p).name, ...editable(server(p).entry) }));
	vision.registerMethod("mcp.save", async (p) => {
		const previous = param(p, "previous");
		const name = param(p, "name");
		const old = servers.find((candidate) => candidate.name === previous);
		if (previous && !old) throw new Error("mcp.json has no such server.");
		if (name !== previous && servers.some((candidate) => candidate.name === name)) throw new Error(`There is already a server called ${name}.`);
		const entry = edited(old?.entry, (p.entry ?? {}) as Partial<Edit>);
		const why = wrong(name, entry);
		if (why) throw new Error(why);
		writeEntry(file, previous || name, name, entry);
		await load(false);
		return status();
	});
	vision.registerMethod("mcp.remove", async (p) => {
		const { name } = server(p);
		writeEntry(file, name, name, null);
		delete allowed[name];
		delete off[name];
		saveJson(allowedFile, allowed);
		saveJson(offFile, off);
		await load(false);
		return status();
	});
	// A prompt is only fetched, and shown in the message box: nothing is sent until the engineer sends it.
	vision.registerMethod("mcp.prompt", async (p) => {
		const name = param(p, "name");
		const values = typeof p.arguments === "object" && p.arguments !== null ? (p.arguments as Record<string, unknown>) : {};
		const args = Object.fromEntries(Object.entries(values).filter((pair): pair is [string, string] => typeof pair[1] === "string"));
		const messages = await ask(name, (connection) => connection.prompt(param(p, "prompt"), args));
		return { text: await promptText(name, messages, secretsOf(connected(name)), outputs) };
	});
	vision.on("shutdown", async () => {
		stopping = true;
		for (const candidate of servers) candidate.signingIn?.abort();
		await Promise.all(servers.map(drop));
	});

	// Not awaited: the core does not wait for anyone's server to come up. With no file there is nothing to say.
	if (existsSync(file)) void load(true);
}

/** `$schema` names a dialect some model services refuse. */
function withoutDialect(schema: Record<string, unknown>): Record<string, unknown> {
	const { $schema: _, ...rest } = schema;
	return rest.type === undefined || rest.type === "object" ? rest : {};
}
