/**
 * `<data folder>/mcp.json`. Two shapes are read: the `mcpServers` one other MCP clients share, and Vision's earlier
 * `servers` one. Both take the same entries, and a file may have either or both.
 *
 *     { "mcpServers": {
 *         "tracker": { "command": "npx", "args": ["-y", "some-server"], "env": { "API_KEY": "${TRACKER_KEY}" } },
 *         "docs": { "url": "https://example.com/mcp" }
 *     } }
 *
 * No secret is written there. `${NAME}` in `env`, `headers` or `oauth.clientSecret` stands for a value the app keeps in
 * the Keychain; so do the older `tokenEnv` (a program) and `token: true` (an address).
 */
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { validateMcpServerConfig } from "@earendil-works/pi-mcp";
import type { McpOAuthSettings } from "@earendil-works/pi-mcp/oauth";
import { message, saveJson, serviceAddress } from "../shared.js";
import { INHERITED } from "./client.js";

export interface Entry {
	command?: string;
	args?: string[];
	env?: Record<string, string>;
	cwd?: string;
	url?: string;
	headers?: Record<string, string>;
	oauth?: Record<string, unknown>;
	type?: string;
	enabled?: boolean;
	description?: string;
	/** Seconds one tool call may take. */
	timeout?: number;
	protocol?: "auto" | "2026-07-28";
	tokenEnv?: string;
	token?: boolean;
}

/** The slot of the one secret `tokenEnv` or `token` asks for. */
export const TOKEN = "token";

const NAME = /^[A-Za-z0-9_-]{1,64}$/;
const SECRET = /token|secret|passw|api[-_]?key|credential|authorization|cookie/i;
const REFERENCE = /\$\{([A-Za-z_][A-Za-z0-9_]*)\}/g;
const KEYS = ["servers", "mcpServers"] as const;
type Key = (typeof KEYS)[number];

const record = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);

type Document = Record<string, unknown>;

function document(file: string): Document {
	if (!existsSync(file)) return {};
	const parsed = JSON.parse(readFileSync(file, "utf8")) as unknown;
	if (!record(parsed) || !KEYS.some((key) => record(parsed[key]))) throw new Error("It needs an “mcpServers” object.");
	return parsed;
}

/** The entries, by name, in the order written. Throws a sentence when the file cannot be read. */
export function readEntries(file: string): [string, Entry][] {
	let parsed: Document;
	try {
		parsed = document(file);
	} catch (error) {
		throw new Error(`mcp.json could not be read: ${message(error)}`);
	}
	const found = new Map<string, Entry>();
	for (const key of KEYS) {
		const section = parsed[key];
		if (record(section)) for (const [name, entry] of Object.entries(section)) found.set(name, (record(entry) ? entry : {}) as Entry);
	}
	return [...found];
}

/**
 * Replaces the entry called `previous` (or adds one) with `entry` under `name`, or removes it when `entry` is null.
 * Everything else in the file stays.
 */
export function writeEntry(file: string, previous: string, name: string, entry: Entry | null): void {
	let parsed: Document;
	try {
		parsed = document(file);
	} catch (error) {
		throw new Error(`mcp.json could not be read: ${message(error)} Fix the file first.`);
	}
	const holder = KEYS.find((key) => record(parsed[key]) && previous in (parsed[key] as Document));
	const key: Key = holder ?? KEYS.findLast((candidate) => record(parsed[candidate])) ?? "mcpServers";
	for (const candidate of KEYS) {
		const section = parsed[candidate];
		if (!record(section)) continue;
		if (candidate !== key) {
			delete section[previous];
			delete section[name];
		}
	}
	const section = (record(parsed[key]) ? parsed[key] : {}) as Document;
	// Rebuilt, so a renamed server keeps its place.
	const next: Document = {};
	for (const [existing, value] of Object.entries(section)) {
		if (existing === previous) {
			if (entry) next[name] = entry;
		} else if (existing !== name) next[existing] = value;
	}
	if (entry && !(name in next)) next[name] = entry;
	parsed[key] = next;
	saveJson(file, parsed);
}

const inherited = (name: string) => INHERITED.includes(name);

/** The Keychain values an entry asks for. */
export function slots(entry: Entry): string[] {
	const found = new Set<string>();
	if (entry.url ? entry.token : entry.tokenEnv) found.add(TOKEN);
	const secret = entry.oauth?.clientSecret;
	for (const text of [...Object.values(entry.env ?? {}), ...Object.values(entry.headers ?? {}), ...(typeof secret === "string" ? [secret] : [])]) {
		if (typeof text !== "string") continue;
		for (const [, name] of text.matchAll(REFERENCE)) if (!inherited(name as string)) found.add(name as string);
	}
	return [...found];
}

/** `${NAME}` replaced: a few of your own environment variables, and for the rest what the Keychain holds. */
export function filled(text: string, secrets: ReadonlyMap<string, string>): string {
	return text.replace(REFERENCE, (whole, name: string) => (inherited(name) ? (process.env[name] ?? "") : (secrets.get(name) ?? whole)));
}

const filledAll = (values: Record<string, string>, secrets: ReadonlyMap<string, string>) =>
	Object.fromEntries(Object.entries(values).map(([name, value]) => [name, filled(value, secrets)]));

const home = (path: string) => path.replace(/^~(?=\/|$)/, homedir());

/** What to run or reach, with the secrets filled in. */
export function resolved(entry: Entry, secrets: ReadonlyMap<string, string>) {
	const token = secrets.get(TOKEN);
	if (entry.url) {
		const headers = filledAll(entry.headers ?? {}, secrets);
		if (entry.token && token) headers.Authorization = `Bearer ${token}`;
		return { url: entry.url, headers };
	}
	return {
		command: home(entry.command as string),
		args: entry.args ?? [],
		env: { ...filledAll(entry.env ?? {}, secrets), ...(entry.tokenEnv && token ? { [entry.tokenEnv]: token } : {}) },
		...(entry.cwd ? { cwd: home(entry.cwd) } : {}),
	};
}

/**
 * Whether signing in with OAuth is a way in: an address that asks for it by name, or one that carries no credential of
 * its own.
 */
export function signsIn(entry: Entry): boolean {
	if (!entry.url) return false;
	return Boolean(entry.oauth) || (slots(entry).length === 0 && !Object.keys(entry.headers ?? {}).some((name) => name.toLowerCase() === "authorization"));
}

export function oauthSettings(entry: Entry, secrets: ReadonlyMap<string, string>): McpOAuthSettings {
	const written = (entry.oauth ?? {}) as Record<string, string | number | undefined>;
	const { authServerMetadataUrl, clientSecret, ...rest } = written;
	return {
		...rest,
		...(clientSecret ? { clientSecret: filled(String(clientSecret), secrets) } : {}),
		...(authServerMetadataUrl ? { authServerMetadataUrl: new URL(String(authServerMetadataUrl)) } : {}),
	} as McpOAuthSettings;
}

/** One line saying what would be run or reached. */
export const describe = (entry: Entry) => (entry.url ? String(entry.url) : [entry.command, ...(Array.isArray(entry.args) ? entry.args : [])].join(" "));

/**
 * What a saved secret, a sign-in and a standing "always allow" belong to. A changed command or address loses them. The
 * first six parts are as they were before headers and OAuth, so nothing saved then is lost.
 */
export function targetOf(entry: Entry): string {
	const parts: unknown[] = [entry.url ?? null, entry.command ?? null, entry.args ?? [], entry.env ?? {}, entry.cwd ?? null, entry.tokenEnv ?? null];
	if (entry.headers || entry.oauth) parts.push(entry.headers ?? {}, entry.oauth ?? {});
	return createHash("sha256").update(JSON.stringify(parts)).digest("hex").slice(0, 16);
}

/** A value written where a secret would be, rather than a `${NAME}` that stands for one. */
const literal = (name: string, value: string) => (SECRET.test(name) || /^\s*(bearer|basic)\s/i.test(value)) && !new RegExp(REFERENCE.source).test(value);

const REFUSED = "Don't write tokens in mcp.json. Write ${NAME} where the value goes, then add the value in Settings.";

/** Why an entry cannot be used, or nothing. */
export function wrong(name: string, entry: Entry): string | undefined {
	if (!NAME.test(name)) return "A server's name is letters, digits, dashes and underscores, at most 64.";
	if (Boolean(entry.command) === Boolean(entry.url) && entry.type !== "sse") return "It needs either a “command” or a “url”.";
	const checked = validateMcpServerConfig(name, entry);
	if (checked.kind === "invalid") {
		const why = checked.error.replace(/^server "[^"]*":?\s*/, "");
		return `${why.charAt(0).toUpperCase()}${why.slice(1)}.`;
	}
	const written = [...Object.entries(entry.env ?? {}), ...Object.entries(entry.headers ?? {})];
	const secret = entry.oauth?.clientSecret;
	if (written.some(([key, value]) => literal(key, value)) || (typeof secret === "string" && literal("clientSecret", secret))) return REFUSED;
	if (entry.tokenEnv !== undefined && typeof entry.tokenEnv !== "string") return "“tokenEnv” names a variable.";
	if (entry.url) {
		try {
			serviceAddress(entry.url, "");
			const url = new URL(entry.url);
			if (url.username || url.password || [...url.searchParams.keys()].some((key) => SECRET.test(key))) {
				return "Don't write tokens in the address. Set “token”: true and add it in Settings.";
			}
		} catch (error) {
			return message(error);
		}
	}
	return undefined;
}

/** The fields Settings edits. */
export interface Edit {
	kind: "program" | "address";
	command: string;
	args: string[];
	env: Record<string, string>;
	cwd: string;
	url: string;
	headers: Record<string, string>;
	token: boolean;
	tokenEnv: string;
}

/** An entry as Settings shows it. A secret someone wrote into the file is not handed back. */
export function editable(entry: Entry): Edit {
	const hidden = (values: unknown) =>
		record(values) ? Object.fromEntries(Object.entries(values).map(([key, value]) => [key, literal(key, String(value)) ? "" : String(value)])) : {};
	return {
		kind: entry.url ? "address" : "program",
		command: entry.command ?? "",
		args: Array.isArray(entry.args) ? entry.args.map(String) : [],
		env: hidden(entry.env),
		cwd: entry.cwd ?? "",
		url: entry.url ?? "",
		headers: hidden(entry.headers),
		token: entry.token === true,
		tokenEnv: entry.tokenEnv ?? "",
	};
}

/** `previous` with what Settings changed. What Settings does not show (timeouts, OAuth settings) stays. */
export function edited(previous: Entry | undefined, edit: Partial<Edit>): Entry {
	const next: Entry = { ...previous };
	for (const key of ["command", "args", "env", "cwd", "url", "headers", "token", "tokenEnv", "type"] as const) delete next[key];
	const some = (values: unknown): values is Record<string, string> => record(values) && Object.keys(values).length > 0;
	if (edit.kind === "address") {
		next.url = String(edit.url ?? "").trim();
		if (some(edit.headers)) next.headers = edit.headers;
		if (edit.token) next.token = true;
	} else {
		delete next.oauth;
		next.command = String(edit.command ?? "").trim();
		if (Array.isArray(edit.args) && edit.args.length > 0) next.args = edit.args.map(String);
		if (some(edit.env)) next.env = edit.env;
		if (edit.cwd?.trim()) next.cwd = edit.cwd.trim();
		if (edit.tokenEnv?.trim()) next.tokenEnv = edit.tokenEnv.trim();
	}
	return next;
}
