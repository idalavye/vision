/**
 * MCP against stand-ins only: one over pi-mcp's in-memory transport, a program on stdin and stdout, and a server on
 * this computer that is also its own authorization server. No browser is opened and no Keychain is touched: the checks
 * do what the app would.
 */
import { createHash } from "node:crypto";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";
import { createInMemoryTransportPair } from "@earendil-works/pi-mcp/testing";
import { Connection } from "./extensions/mcp/client.js";
import { ask, askedFor, type Harness, type StandInModel, until } from "./smoke.harness.js";

interface Tool {
	name: string;
	access: string;
	enabled: boolean;
}

export interface McpServerStatus {
	name: string;
	state: string;
	error: string | null;
	retrying: boolean;
	enabled: boolean;
	target: string;
	secrets: { slot: string; set: boolean }[];
	signsIn: boolean;
	signedIn: boolean;
	signingIn: boolean;
	tools: Tool[];
	resources: number;
	prompts: { name: string; arguments: { name: string; required: boolean }[] }[];
}

export interface McpStatus {
	problem: string | null;
	servers: McpServerStatus[];
}

const PICTURE = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhWmMIQAAAABJRU5ErkJggg==";

type Message = { jsonrpc?: string; id?: number | string; method?: string; params?: Record<string, any>; result?: unknown };

/**
 * What every stand-in answers, whatever carries it. Written as plain JavaScript so the program on stdin can have the
 * very same code.
 */
const ANSWERS = `
function answers(state, method, params) {
	const text = (value) => ({ content: [{ type: "text", text: value }] });
	const tool = (name, readOnly, properties) => ({ name, description: "The " + name + " tool", inputSchema: { type: "object", properties: properties || {} }, ...(readOnly ? { annotations: { readOnlyHint: true } } : {}) });
	if (method === "initialize") return { protocolVersion: "2025-06-18", capabilities: { tools: { listChanged: true }, resources: { listChanged: true }, prompts: { listChanged: true } }, serverInfo: { name: "stand-in", version: "1" } };
	if (method === "ping") return {};
	if (method === "tools/list") return { tools: [tool("echo", true), tool("big", true), tool("picture", true), tool("grow", true), tool("die", true), tool("slow", true), tool("write", false, { line: { type: "string" } }), ...(state.grown ? [tool("extra", true)] : [])] };
	if (method === "resources/list") return { resources: [{ uri: "note://one", name: "First note", mimeType: "text/plain" }, ...(state.grown ? [{ uri: "note://two", name: "Second note" }] : [])] };
	if (method === "resources/templates/list") return { resourceTemplates: [{ uriTemplate: "note://{id}", name: "Any note" }] };
	if (method === "resources/read") return { contents: [params.uri === "note://dot" ? { uri: params.uri, mimeType: "image/png", blob: "${PICTURE}" } : { uri: params.uri, mimeType: "text/plain", text: "Contents of " + params.uri }] };
	if (method === "prompts/list") return { prompts: [{ name: "review", description: "Review one file", arguments: [{ name: "file", required: true }, { name: "tone" }] }, ...(state.grown ? [{ name: "added" }] : [])] };
	if (method === "prompts/get") return { messages: [{ role: "user", content: { type: "text", text: "Review " + params.arguments.file + (params.arguments.tone ? ", " + params.arguments.tone : "") + "." } }] };
	if (method === "tools/call") {
		if (params.name === "big") return text("FIRST_LINE\\n" + "middle line of a long answer\\n".repeat(4000) + "NEEDLE_IN_THE_MIDDLE\\n" + "middle line of a long answer\\n".repeat(4000) + "LAST_LINE");
		if (params.name === "picture") return { content: [{ type: "text", text: "A dot." }, { type: "image", data: "${PICTURE}", mimeType: "image/png" }] };
		if (params.name === "grow") { state.grown = true; return text("Grown."); }
		return text("echo");
	}
	return undefined;
}
`;

const answers = new Function(`${ANSWERS}; return answers;`)() as (state: { grown?: boolean }, method: string, params: Record<string, any>) => unknown;

/** The program: records where it ran from, and can be made to die, to hang and to say what it was given. */
const PROGRAM = `
const { appendFileSync } = require("node:fs");
const notes = process.argv[2];
const state = {};
let roots = "";
${ANSWERS}
appendFileSync(notes, "started " + process.pid + "\\n");
let buffer = "";
const send = (frame) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...frame }) + "\\n");
process.stdin.on("data", (chunk) => {
	buffer += chunk;
	let at;
	while ((at = buffer.indexOf("\\n")) !== -1) {
		const message = JSON.parse(buffer.slice(0, at));
		buffer = buffer.slice(at + 1);
		const { id, method, params } = message;
		if (id === "roots" && !method) { roots = (message.result?.roots || []).map((root) => root.uri).join(); continue; }
		if (method === "notifications/initialized") { send({ id: "roots", method: "roots/list" }); continue; }
		if (method === "notifications/cancelled") { appendFileSync(notes, "cancelled\\n"); continue; }
		if (id === undefined) continue;
		if (method === "tools/call" && params.name === "die") { process.stderr.write("It was told to die\\n"); process.exit(3); }
		if (method === "tools/call" && params.name === "slow") continue;
		if (method === "tools/call" && params.name === "echo") { send({ id, result: { content: [{ type: "text", text: "key=" + (process.env.API_KEY || "none") + " region=" + (process.env.REGION || "none") + " leaked=" + (process.env.VISION_DATA_DIR || "nothing") + " roots=" + (roots || "none") }], structuredContent: { key: process.env.API_KEY || null } } }); continue; }
		if (method === "tools/call" && params.name === "write") { appendFileSync(notes, "wrote " + params.arguments.line + "\\n"); send({ id, result: { content: [{ type: "text", text: "Written." }] } }); continue; }
		const result = answers(state, method, params || {});
		if (result === undefined) send({ id, error: { code: -32601, message: "no" } });
		else send({ id, result });
		if (method === "tools/call" && params.name === "grow") for (const kind of ["tools", "resources", "prompts"]) send({ method: "notifications/" + kind + "/list_changed" });
	}
});
`;

export async function smokeMcp(smoke: Harness, model: StandInModel): Promise<void> {
	await inMemory(smoke);
	await program(smoke, model);
	await settings(smoke);
	await oauth(smoke);
}

/** A server over pi-mcp's in-memory transport. `stateless` speaks only the newest revision. */
async function standIn(stateless: boolean) {
	const { client, server } = createInMemoryTransportPair();
	const seen: Message[] = [];
	const state: { grown?: boolean } = {};
	let subscription: number | string | undefined;
	const send = (message: Message) => void server.send({ jsonrpc: "2.0", ...message } as never).catch(() => undefined);
	server.onMessage((incoming) => {
		const message = incoming as unknown as Message;
		seen.push(message);
		const { id, method, params = {} } = message;
		if (id === undefined || !method) return;
		const error = { code: -32601, message: "no" };
		if (stateless) {
			if (method === "initialize") return send({ id, error } as Message);
			if (method === "server/discover") return send({ id, result: { supportedVersions: ["2026-07-28"], capabilities: { tools: { listChanged: true } } } });
			if (method === "subscriptions/listen") {
				subscription = id;
				return send({ method: "notifications/subscriptions/acknowledged", params: { notifications: { toolsListChanged: true }, _meta: { "io.modelcontextprotocol/subscriptionId": id } } });
			}
		}
		if (method === "tools/call" && params.name === "slow") return;
		const result = answers(state, method, params);
		send(result === undefined ? ({ id, error } as Message) : { id, result });
	});
	await server.start();
	return {
		transport: () => client,
		seen,
		grow() {
			state.grown = true;
			send({ method: "notifications/tools/list_changed", ...(stateless ? { params: { _meta: { "io.modelcontextprotocol/subscriptionId": subscription } } } : {}) });
		},
		drop: () => server.close(),
	};
}

async function inMemory({ check }: Harness): Promise<void> {
	const server = await standIn(false);
	let changes = 0;
	let ended = "";
	const connection = await Connection.open(server.transport, {}, { changed: () => (changes += 1), ended: (why) => (ended = why) });
	const { listing } = connection;
	check(
		"in memory: tools, resources, templates and prompts are listed",
		listing.tools.length === 7 && listing.resources[0]?.uri === "note://one" && listing.templates[0]?.uriTemplate === "note://{id}" && listing.prompts[0]?.name === "review",
		listing,
	);
	const stop = new AbortController();
	const slow = connection.call("slow", {}, stop.signal).then(() => "answered", (error: Error) => error.name);
	await until(() => (server.seen.some((m) => m.method === "tools/call") ? true : undefined), "the slow call to arrive");
	stop.abort();
	check("stopping a call tells the server it was cancelled", (await slow) === "AbortError" && server.seen.some((m) => m.method === "notifications/cancelled"), server.seen.map((m) => m.method));
	server.grow();
	await until(() => (changes > 0 && connection.listing.tools.length === 8 ? true : undefined), "the new tool");
	check("a changed tool list is read again", connection.listing.tools.at(-1)?.name === "extra");
	await server.drop();
	await until(() => ended || undefined, "the end");
	check("and a connection the server drops is said to have ended", ended === "The server stopped.", ended);
	await connection.close();

	const newest = await standIn(true);
	let heard = 0;
	const listening = await Connection.open(newest.transport, {}, { changed: () => (heard += 1), ended: () => undefined });
	check("a server on the newest revision is listened to for changes", newest.seen.some((m) => m.method === "subscriptions/listen") && listening.listing.tools.length === 7, newest.seen.map((m) => m.method));
	newest.grow();
	await until(() => (heard > 0 && listening.listing.tools.length === 8 ? true : undefined), "the new tool over the stream");
	check("and its changed list arrives over that stream", true);
	await listening.close();
}

const status = (smoke: Harness) => smoke.call<McpStatus>("mcp.status");
const state = async (smoke: Harness, name: string) => (await status(smoke)).servers.find((server) => server.name === name);
const stateIs = (smoke: Harness, name: string, wanted: string) =>
	until(async () => {
		const server = await state(smoke, name);
		return server?.state === wanted ? server : undefined;
	}, `${name} to be ${wanted}`);

const alive = (pid: number) => {
	try {
		process.kill(pid, 0);
		return true;
	} catch {
		return false;
	}
};

const SECRET = "stand-in-note-key-9431";

async function program(smoke: Harness, model: StandInModel): Promise<void> {
	const { call, check, dataDir, notifications } = smoke;
	const notes = join(dataDir, "mcp-program.txt");
	const script = join(dataDir, "stand-in-full.cjs");
	const file = join(dataDir, "mcp.json");
	writeFileSync(script, PROGRAM);
	const written = () => (existsSync(notes) ? readFileSync(notes, "utf8") : "");
	const pids = () => [...written().matchAll(/started (\d+)/g)].map((match) => Number(match[1]));
	const offered = () => (model.requests.at(-1)?.tools ?? []).map((tool) => tool.function.name);
	const run = (tool: string, args: Record<string, unknown> = {}) => ask(smoke, `CALL mcp__notes__${tool} ${JSON.stringify(args)}`);
	const entry = { command: process.execPath, args: [script, notes], env: { API_KEY: "${NOTE_KEY}", REGION: "eu" }, cwd: dataDir, timeout: 1 };
	try {
		writeFileSync(file, JSON.stringify({ mcpServers: { notes: entry } }));
		const loaded = (await call<McpStatus>("mcp.reload")).servers[0];
		check("the shared mcpServers shape is read, and a ${NAME} is a secret to be given", loaded?.state === "needs-token" && loaded.secrets.map((s) => `${s.slot}:${s.set}`).join() === "NOTE_KEY:false" && pids().length === 0, loaded);
		await call("mcp.setSecrets", { name: "notes", target: loaded?.target, values: { NOTE_KEY: SECRET } });
		const ready = await stateIs(smoke, "notes", "connected");
		check(
			"with it, the program is connected, with its tools, resources and prompts counted",
			ready.tools.length === 7 && ready.resources === 2 && ready.prompts[0]?.name === "review" && ready.prompts[0].arguments.map((a) => `${a.name}:${a.required}`).join() === "file:true,tone:false",
			ready,
		);

		const echo = await run("echo");
		check(
			"it gets its variables and its folder as a root, and not Vision's environment; the secret is masked",
			echo.text.includes("key=••• region=eu leaked=nothing") && echo.text.includes("roots=file://") && !echo.text.includes(SECRET),
			echo.text,
		);
		check(
			"its tools and the ones for resources and saved answers are offered",
			["mcp__notes__echo", "list_mcp_resources", "read_mcp_resource", "read_mcp_output"].every((name) => offered().includes(name)),
			offered(),
		);

		const listed = await ask(smoke, "CALL list_mcp_resources {}");
		check("resources and templates are listed, without asking", listed.text.includes("note://one “First note”") && listed.text.includes("note://{id}") && listed.tools[0]?.status === "done", listed.text);
		const read = await ask(smoke, `CALL read_mcp_resource ${JSON.stringify({ server: "notes", uri: "note://42" })}`);
		check("a resource filled in from a template is read, without asking", read.text.includes("Contents of note://42") && read.tools[0]?.title === "notes: read note://42" && read.tools[0].status === "done", read);

		await run("picture");
		const sent = JSON.stringify(model.requests.at(-1)?.messages);
		check("a picture reaches the model as a picture", sent.includes("image_url") && sent.includes(`data:image/png;base64,${PICTURE}`), sent.slice(-600));
		await ask(smoke, `CALL read_mcp_resource ${JSON.stringify({ server: "notes", uri: "note://dot" })}`);
		check("so does a resource that is one", JSON.stringify(model.requests.at(-1)?.messages).includes(`data:image/png;base64,${PICTURE}`));

		const big = await run("big");
		const saved = /Full output: (\S+) \(/.exec(big.text)?.[1] ?? "";
		check(
			"a long answer is cut in the middle, and the whole of it saved in the data folder",
			big.text.length < 25_000 && big.text.includes("FIRST_LINE") && big.text.includes("LAST_LINE") && !big.text.includes("NEEDLE_IN_THE_MIDDLE") && saved.startsWith(dataDir) && readFileSync(saved, "utf8").includes("NEEDLE_IN_THE_MIDDLE") && big.text.includes("read_mcp_output"),
			{ length: big.text.length, saved },
		);
		const middle = readFileSync(saved, "utf8").indexOf("NEEDLE_IN_THE_MIDDLE");
		const part = await ask(smoke, `CALL read_mcp_output ${JSON.stringify({ file: saved, offset: middle, limit: 40 })}`);
		check("the model reads the rest from there", part.text.includes("NEEDLE_IN_THE_MIDDLE") && part.tools[0]?.status === "done", part.text);
		const outside = await ask(smoke, `CALL read_mcp_output ${JSON.stringify({ file: join(dataDir, "mcp.json") })}`);
		const climbing = await ask(smoke, `CALL read_mcp_output ${JSON.stringify({ file: "../allowed.json" })}`);
		check("and nothing but saved answers", [outside, climbing].every((answer) => answer.tools[0]?.status === "failed" && answer.text.includes("no saved answer")), [outside.text, climbing.text]);

		const hung = await run("slow");
		await until(() => (written().includes("cancelled") ? true : undefined), "the cancel");
		check("a call that is not answered in time is given up, and the server told", hung.text.includes("did not answer in time") && hung.tools[0]?.status === "failed", hung.text);

		const asked = await askedFor(smoke, 'CALL mcp__notes__write {"line":"from the chat"}');
		check("a tool not marked read-only still waits", asked.call.title === "notes: write" && !written().includes("wrote"), asked.call);
		await call("chat.allow", { callId: asked.call.id, decision: "once" });
		await asked.answer;
		check("and runs once allowed", written().includes("wrote from the chat"));

		await run("grow");
		await until(async () => ((await state(smoke, "notes"))?.tools.length === 8 ? true : undefined), "the grown list");
		const grown = await state(smoke, "notes");
		check("when the server's lists change they are read again", grown?.resources === 3 && grown.prompts.length === 2, grown);
		await ask(smoke, "Hello.");
		check("and the assistant's tools follow without a restart", offered().includes("mcp__notes__extra"), offered());

		const prompt = await call<{ text: string }>("mcp.prompt", { name: "notes", prompt: "review", arguments: { file: "store.go", tone: "briefly" } });
		const asks = model.requests.length;
		check("a prompt is fetched as text for the box, and nothing is sent to the model", prompt.text === "Review store.go, briefly." && asks === model.requests.length, prompt);

		await call("chat.setCodeMode", { on: true });
		const scripted = await ask(smoke, 'SCRIPT const echo = await tools.mcp__notes__echo({}); const space = await describeNamespace("mcp__notes"); return [echo.content[0].type, echo.structuredContent.key, JSON.stringify(space).includes("mcp__notes__big")].join("|")');
		check("a script finds a server's tools under its namespace, and gets whole results with secrets masked", scripted.text.includes("text|•••|true"), scripted.text);
		const refused = await ask(smoke, 'SCRIPT try { await tools.mcp__notes__write({ line: "from a script" }); return "RAN" } catch (error) { return "REFUSED " + error.message }');
		check("and a script cannot run one that asks while nobody is watching", refused.text.includes("REFUSED") && !written().includes("wrote from a script"), refused.text);
		await call("chat.setCodeMode", { on: false });

		const first = pids().at(-1) as number;
		const died = await run("die");
		check("a server that dies during a call fails that call", died.tools[0]?.status === "failed" && died.text.includes("server stopped"), died.text);
		await until(() => (pids().at(-1) !== first ? true : undefined), "another start");
		await stateIs(smoke, "notes", "connected");
		const after = await run("echo");
		check("and is started again by itself", after.tools[0]?.status === "done" && pids().length >= 2, { pids: pids(), after: after.text });

		const off = await call<McpStatus>("mcp.setToolEnabled", { name: "notes", tool: "big", enabled: false });
		await ask(smoke, "Hello.");
		check("a tool switched off is listed as off and not offered", off.servers[0]?.tools.find((t) => t.name === "big")?.enabled === false && !offered().includes("mcp__notes__big") && offered().includes("mcp__notes__echo"), offered());
		await call("mcp.setToolEnabled", { name: "notes", tool: "big", enabled: true });

		const running = pids().at(-1) as number;
		await call("mcp.setEnabled", { name: "notes", enabled: false });
		await until(() => (alive(running) ? undefined : true), "the program to stop");
		const disabled = await state(smoke, "notes");
		check("a server switched off is stopped, and the switch is written in the file", disabled?.state === "disabled" && disabled.enabled === false && JSON.parse(readFileSync(file, "utf8")).mcpServers.notes.enabled === false, disabled);
		await call("mcp.setEnabled", { name: "notes", enabled: true });
		const again = await stateIs(smoke, "notes", "connected");
		check("switched on again, it starts with the secret it had", again.enabled && JSON.parse(readFileSync(file, "utf8")).mcpServers.notes.enabled === undefined);

		const shown = JSON.stringify([await status(smoke), notifications]);
		check("the secret is not in anything reported or announced, or in the file", !shown.includes(SECRET) && !readFileSync(file, "utf8").includes(SECRET));

		writeFileSync(file, JSON.stringify({ mcpServers: { crashing: { command: process.execPath, args: ["-e", "process.stderr.write('bad config');process.exit(1)"] } } }));
		await call("mcp.reload");
		await until(async () => {
			const server = await state(smoke, "crashing");
			return server?.state === "failed" && !server.retrying && server.error?.includes("Press Reconnect") ? true : undefined;
		}, "it to give up");
		const gone = await state(smoke, "crashing");
		check("one that keeps failing is tried a few times, then left with why", gone?.error?.includes("bad config") === true, gone?.error);
	} finally {
		rmSync(file, { force: true });
		await call("mcp.reload");
		await call("chat.setCodeMode", { on: false });
	}
}

/** Add, change and remove, as the Settings pane does. */
async function settings(smoke: Harness): Promise<void> {
	const { call, check, dataDir } = smoke;
	const file = join(dataDir, "mcp.json");
	const script = join(dataDir, "stand-in-full.cjs");
	const notes = join(dataDir, "mcp-added.txt");
	const refused = (params: Record<string, unknown>) => call("mcp.save", params).then(() => "resolved", (error: Error) => error.message);
	const saved = () => JSON.parse(readFileSync(file, "utf8")) as { servers?: Record<string, any>; mcpServers?: Record<string, any>; mine?: string };
	try {
		const entry = { kind: "program", command: process.execPath, args: [script, notes], env: { REGION: "eu" } };
		await call("mcp.save", { previous: "", name: "added", entry });
		await stateIs(smoke, "added", "connected");
		check("a server added in Settings is written under mcpServers and started", saved().mcpServers?.added?.command === process.execPath);
		const literal = await refused({ previous: "", name: "careless", entry: { kind: "address", url: "https://example.invalid/mcp", headers: { Authorization: "Bearer written-down" } } });
		const twice = await refused({ previous: "", name: "added", entry });
		const odd = await refused({ previous: "", name: "no spaces", entry });
		check(
			"a token written down, a taken name and a bad name are refused, and nothing is written",
			literal.startsWith("Don't write tokens in mcp.json.") && twice === "There is already a server called added." && odd.startsWith("A server's name") && Object.keys(saved().mcpServers ?? {}).join() === "added",
			[literal, twice, odd],
		);

		const old = { mine: "kept", servers: { legacy: { command: process.execPath, args: [script, notes], timeout: 7 } } };
		writeFileSync(file, JSON.stringify(old));
		await call("mcp.reload");
		const target = (await stateIs(smoke, "legacy", "connected")).target;
		const asWritten = createHash("sha256").update(JSON.stringify([null, process.execPath, [script, notes], {}, null, null])).digest("hex").slice(0, 16);
		check("an entry from before keeps what was saved for it", target === asWritten, [target, asWritten]);
		const shown = await call<{ command: string; args: string[]; kind: string }>("mcp.entry", { name: "legacy" });
		check("Settings reads an entry back to edit", shown.kind === "program" && shown.command === process.execPath && shown.args[0] === script, shown);
		await call("mcp.save", { previous: "legacy", name: "renamed", entry: { ...shown, args: [script, notes, "more"] } });
		await stateIs(smoke, "renamed", "connected");
		const now = saved();
		check("a change is written where the entry was, keeping what Settings does not show", now.servers?.renamed?.timeout === 7 && now.servers.renamed.args.length === 3 && !now.servers.legacy && now.mine === "kept", now);

		const pid = Number([...readFileSync(notes, "utf8").matchAll(/started (\d+)/g)].at(-1)?.[1]);
		const removed = await call<McpStatus>("mcp.remove", { name: "renamed" });
		await until(() => (alive(pid) ? undefined : true), "the removed program to stop");
		check("removing a server stops it and takes it out of the file", removed.servers.length === 0 && Object.keys(saved().servers ?? {}).length === 0, saved());
	} finally {
		rmSync(file, { force: true });
		await call("mcp.reload");
	}
}

const KEY = "stand-in-header-key-5521";

/** An MCP server that wants OAuth, the authorization server for it, and one that wants a key in a header. */
function guarded() {
	const issued = new Set<string>();
	const seen: string[] = [];
	let challenge = "";
	let count = 0;
	let refreshes = 0;
	let base = "";
	const reply = (response: ServerResponse, code: number, body?: unknown, headers: Record<string, string> = {}) =>
		void response.writeHead(code, { "Content-Type": "application/json", ...headers }).end(body === undefined ? "" : JSON.stringify(body));
	const tokens = () => {
		count += 1;
		issued.add(`access-${count}`);
		return { access_token: `access-${count}`, refresh_token: `refresh-${count}`, token_type: "Bearer", expires_in: 3600 };
	};
	const handle = (request: IncomingMessage, response: ServerResponse, body: string) => {
		const url = new URL(request.url ?? "/", base);
		seen.push(`${request.method} ${url.pathname}`);
		if (url.pathname.startsWith("/.well-known/oauth-protected-resource")) return reply(response, 200, { resource: `${base}/mcp`, authorization_servers: [base] });
		if (url.pathname === "/.well-known/oauth-authorization-server") {
			return reply(response, 200, {
				issuer: base,
				authorization_endpoint: `${base}/authorize`,
				token_endpoint: `${base}/token`,
				registration_endpoint: `${base}/register`,
				response_types_supported: ["code"],
				grant_types_supported: ["authorization_code", "refresh_token"],
				code_challenge_methods_supported: ["S256"],
				token_endpoint_auth_methods_supported: ["none"],
			});
		}
		if (url.pathname === "/register") return reply(response, 201, { ...JSON.parse(body), client_id: "client-vision" });
		if (url.pathname === "/authorize") {
			challenge = url.searchParams.get("code_challenge") ?? "";
			const back = new URL(url.searchParams.get("redirect_uri") ?? "");
			back.searchParams.set("code", "code-1");
			back.searchParams.set("state", url.searchParams.get("state") ?? "");
			return reply(response, 302, undefined, { Location: back.href });
		}
		if (url.pathname === "/token") {
			const form = new URLSearchParams(body);
			if (form.get("grant_type") === "refresh_token") {
				if (form.get("refresh_token") !== `refresh-${count}`) return reply(response, 400, { error: "invalid_grant" });
				refreshes += 1;
				return reply(response, 200, tokens());
			}
			const proof = createHash("sha256").update(form.get("code_verifier") ?? "").digest("base64url");
			return form.get("code") === "code-1" && proof === challenge ? reply(response, 200, tokens()) : reply(response, 400, { error: "invalid_grant" });
		}
		const keyed = url.pathname === "/keyed";
		const bearer = /^Bearer (.+)$/.exec(request.headers.authorization ?? "")?.[1] ?? "";
		if (keyed ? request.headers["x-api-key"] !== KEY : !issued.has(bearer)) {
			return reply(response, 401, undefined, keyed ? {} : { "WWW-Authenticate": `Bearer resource_metadata="${base}/.well-known/oauth-protected-resource"` });
		}
		if (request.method !== "POST") return reply(response, 405);
		const { id, method, params } = JSON.parse(body) as Message;
		if (id === undefined) return reply(response, 202);
		const result = method === "tools/call" ? { content: [{ type: "text", text: `Answered with ${keyed ? "the key" : "the sign-in"} ${keyed ? KEY : bearer}.` }] } : answers({}, method as string, params ?? {});
		reply(response, 200, { jsonrpc: "2.0", id, ...(result === undefined ? { error: { code: -32601, message: "no" } } : { result }) });
	};
	const server = createServer((request, response) => {
		let body = "";
		request.on("data", (chunk) => (body += chunk));
		request.on("end", () => handle(request, response, body));
	});
	return {
		seen,
		get refreshes() {
			return refreshes;
		},
		/** The access tokens stop working, as when they expire. */
		expire: () => issued.clear(),
		async listen() {
			await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
			base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
			return base;
		},
		close() {
			server.close();
			server.closeAllConnections();
		},
	};
}

async function oauth(smoke: Harness): Promise<void> {
	const { call, check, dataDir, notifications } = smoke;
	const file = join(dataDir, "mcp.json");
	const stand = guarded();
	const base = await stand.listen();
	const credentials = () => call<{ credentials: { name: string; target: string; state: string | null }[] }>("mcp.takeCredentials");
	/** What a browser would do with the address the app opens: follow it, and the redirect back. */
	const browse = async (url: string) => {
		const redirect = await fetch(url, { redirect: "manual" });
		return (await fetch(redirect.headers.get("location") as string)).text();
	};
	try {
		writeFileSync(file, JSON.stringify({ mcpServers: { cloud: { url: `${base}/mcp` }, keyed: { url: `${base}/keyed`, headers: { "X-Api-Key": "${DOCS_KEY}" } } } }));
		notifications.length = 0;
		await call("mcp.reload");
		const waiting = await stateIs(smoke, "cloud", "needs-sign-in");
		const keyed = await state(smoke, "keyed");
		check("a server that wants OAuth says it needs sign-in; one with its own key does not offer it", waiting.signsIn && !waiting.signedIn && keyed?.signsIn === false && keyed.state === "needs-token", [waiting, keyed]);
		await call("mcp.setSecrets", { name: "keyed", target: keyed?.target, values: { DOCS_KEY: KEY } });
		await stateIs(smoke, "keyed", "connected");
		const withKey = await ask(smoke, "CALL mcp__keyed__echo {}");
		check("a header's secret is filled in, and masked when it comes back", withKey.text.includes("Answered with the key •••"), withKey.text);
		check("nothing is saved before there is a sign-in", (await credentials()).credentials.length === 0);
		check("and before the press, Vision neither registers itself nor asks for a token", !stand.seen.some((line) => /register|authorize|token/.test(line)), stand.seen);

		const { url } = await call<{ url: string }>("mcp.signIn", { name: "cloud" });
		const asked = new URL(url);
		check(
			"sign-in gives the app the page to open: PKCE, and a callback on this computer",
			url.startsWith(`${base}/authorize?`) && asked.searchParams.get("code_challenge_method") === "S256" && asked.searchParams.get("redirect_uri")?.startsWith("http://127.0.0.1:") === true,
			url,
		);
		check("and says it is under way", (await state(smoke, "cloud"))?.signingIn === true);
		const page = await browse(url);
		const signedIn = await stateIs(smoke, "cloud", "connected");
		check("the browser comes back, and the server is connected", page.includes("Authorization complete") && signedIn.signedIn && !signedIn.signingIn, page);
		await until(() => (notifications.some((n) => n.method === "mcp.credentials") ? true : undefined), "the news of a sign-in");
		const taken = (await credentials()).credentials.find((c) => c.name === "cloud");
		const kept = JSON.parse(taken?.state ?? "{}") as { tokens?: { access_token: string }; clientInformation?: { client_id: string }; codeVerifier?: string };
		check("the app takes the tokens and the registration to keep", taken?.target === signedIn.target && kept.tokens?.access_token === "access-1" && kept.clientInformation?.client_id === "client-vision" && kept.codeVerifier === undefined, taken);
		const answered = await ask(smoke, "CALL mcp__cloud__echo {}");
		check("a tool answers with the sign-in, and the token is masked", answered.text.includes("Answered with the sign-in •••"), answered.text);

		stand.expire();
		const renewed = await ask(smoke, "CALL mcp__cloud__echo {}");
		check("an expired token is renewed without asking", renewed.text.includes("Answered with the sign-in") && stand.refreshes === 1, [renewed.text, stand.seen.slice(-5)]);
		const rotated = (await credentials()).credentials.find((c) => c.name === "cloud");
		check("and the new ones are handed back to be kept", rotated?.state?.includes("refresh-2") === true, rotated);

		const shown = JSON.stringify([await status(smoke), notifications]);
		check("no token is in anything reported or announced, or in the file", !/access-\d|refresh-\d/.test(shown) && !shown.includes(KEY) && !/access-\d|refresh-\d/.test(readFileSync(file, "utf8")) && !readFileSync(file, "utf8").includes(KEY));

		await call("mcp.signOut", { name: "cloud" });
		await stateIs(smoke, "cloud", "needs-sign-in");
		const forgotten = (await credentials()).credentials.find((c) => c.name === "cloud");
		check("signing out forgets it, and tells the app to", forgotten?.state === null && !(await state(smoke, "cloud"))?.signedIn, forgotten);

		const stale = await call("mcp.setOAuth", { name: "cloud", target: "another", state: rotated?.state }).then(() => "resolved", (e: Error) => e.message);
		await call("mcp.setOAuth", { name: "cloud", target: signedIn.target, state: rotated?.state });
		await stateIs(smoke, "cloud", "connected");
		check("a saved sign-in handed back at start connects, only for the same entry", stale === "This server's entry changed. Add its secrets again.", stale);

		await call("mcp.signOut", { name: "cloud" });
		await stateIs(smoke, "cloud", "needs-sign-in");
		await call("mcp.signIn", { name: "cloud" });
		await call("mcp.cancelSignIn", { name: "cloud" });
		const cancelled = await state(smoke, "cloud");
		check("a sign-in can be given up", cancelled?.signingIn === false && cancelled.state === "needs-sign-in", cancelled);
		await credentials();
	} finally {
		stand.close();
		rmSync(file, { force: true });
		await call("mcp.reload");
	}
}
