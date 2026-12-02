/**
 * The AI connection: Anthropic with an API key, or an OpenAI-compatible service reached at an address the user gives.
 * The rules, requests and sentences follow Puddle's "Anthropic", "Custom endpoint" and "Local server" providers.
 */
import Anthropic from "@anthropic-ai/sdk";

export type ProviderId = "anthropic" | "custom" | "local";

/** Anthropic's API. The override exists for tests, which point it at a stand-in on this computer. */
export const ANTHROPIC_ORIGIN = process.env.VISION_ANTHROPIC_URL ?? "https://api.anthropic.com";

export interface ProviderDef {
	id: ProviderId;
	name: string;
	hint: string;
	/** Used when the address is left empty. */
	defaultAddress?: string;
	keyOptional: boolean;
	needsKey: boolean;
	urlRule: "https-or-loopback" | "loopback-http" | "fixed";
	/** Where to create a key, and what one looks like. */
	keyUrl?: string;
	keyPlaceholder?: string;
	/** Picked when the model list loads and nothing is chosen yet. */
	defaultModel?: string;
}

export const PROVIDERS: Record<ProviderId, ProviderDef> = {
	anthropic: {
		id: "anthropic",
		name: "Anthropic",
		hint: "Claude models with your API key.",
		keyOptional: false,
		needsKey: true,
		urlRule: "fixed",
		keyUrl: "https://console.anthropic.com/settings/keys",
		keyPlaceholder: "sk-ant-…",
		defaultModel: "claude-opus-5-5",
	},
	custom: {
		id: "custom",
		name: "Custom endpoint",
		hint: "Any OpenAI-compatible address, such as a company gateway.",
		keyOptional: true,
		needsKey: false,
		urlRule: "https-or-loopback",
	},
	local: {
		id: "local",
		name: "Local server",
		hint: "Ollama or LM Studio on this computer.",
		defaultAddress: "http://localhost:11434",
		keyOptional: true,
		needsKey: false,
		urlRule: "loopback-http",
	},
};

const LOOPBACK = new Set(["127.0.0.1", "localhost", "[::1]", "::1"]);

export type AddressCheck = { ok: true; baseUrl: string } | { ok: false; sentence: string };

/**
 * Validates an address and turns it into the base URL requests are built on: the service's `/v1` root. A custom
 * address may be that root or a full `/chat/completions` URL; a local one may be given with or without `/v1`.
 */
export function checkAddress(providerId: ProviderId, address: string): AddressCheck {
	const def = PROVIDERS[providerId];
	if (def.urlRule === "fixed") return { ok: true, baseUrl: ANTHROPIC_ORIGIN };
	const typed = address.trim() || def.defaultAddress || "";
	if (!typed) return { ok: false, sentence: "Add the endpoint address." };
	let url: URL;
	try {
		url = new URL(typed);
	} catch {
		return { ok: false, sentence: providerId === "local" ? "Use an address on this computer, like http://localhost:11434." : "Use an https:// address, or http:// for this computer only." };
	}
	const loopback = LOOPBACK.has(url.hostname);
	if (def.urlRule === "loopback-http") {
		if (!loopback || (url.protocol !== "http:" && url.protocol !== "https:")) {
			return { ok: false, sentence: "Use an address on this computer, like http://localhost:11434." };
		}
		const root = typed.replace(/\/+$/, "").replace(/\/v1$/, "");
		return { ok: true, baseUrl: `${root}/v1` };
	}
	if (!(url.protocol === "https:" || (url.protocol === "http:" && loopback))) {
		return { ok: false, sentence: "Use an https:// address, or http:// for this computer only." };
	}
	return { ok: true, baseUrl: typed.replace(/\/+$/, "").replace(/\/chat\/completions$/, "") };
}

export type ModelList =
	| { ok: true; models: string[] }
	| { ok: false; reason: "no-key" | "rejected" | "offline" | "error" | "unsupported"; sentence?: string };

/** Anthropic's own model list, through its SDK: every page, newest first. */
async function listAnthropicModels(apiKey: string | undefined): Promise<ModelList> {
	if (!apiKey?.trim()) return { ok: false, reason: "no-key" };
	const client = new Anthropic({ apiKey: apiKey.trim(), baseURL: ANTHROPIC_ORIGIN, maxRetries: 0, timeout: 15_000 });
	try {
		const models: string[] = [];
		for await (const model of client.models.list({ limit: 1000 })) models.push(model.id);
		return { ok: true, models: [...new Set(models)] };
	} catch (error) {
		if (error instanceof Anthropic.AuthenticationError || error instanceof Anthropic.PermissionDeniedError) return { ok: false, reason: "rejected" };
		if (error instanceof Anthropic.APIConnectionError) return { ok: false, reason: "offline" };
		return { ok: false, reason: "error" };
	}
}

/** The service's model list. OpenAI-compatible: `GET <baseUrl>/models`, with the key as a Bearer token only when there is one. */
export async function listModels(providerId: ProviderId, address: string, apiKey: string | undefined): Promise<ModelList> {
	if (providerId === "anthropic") return listAnthropicModels(apiKey);
	const checked = checkAddress(providerId, address);
	if (!checked.ok) return { ok: false, reason: "unsupported", sentence: checked.sentence };
	const headers: Record<string, string> = { Accept: "application/json" };
	if (apiKey?.trim()) headers.Authorization = `Bearer ${apiKey.trim()}`;
	let response: Response;
	try {
		response = await fetch(`${checked.baseUrl}/models`, { headers, signal: AbortSignal.timeout(15_000) });
	} catch {
		return { ok: false, reason: "offline" };
	}
	if (response.status === 401 || response.status === 403) return { ok: false, reason: "rejected" };
	if (!response.ok) return { ok: false, reason: "error" };
	try {
		const body = (await response.json()) as { data?: { id?: unknown }[] };
		if (!Array.isArray(body.data)) return { ok: false, reason: "error" };
		const ids = body.data.map((entry) => entry.id).filter((id): id is string => typeof id === "string" && id.length > 0);
		return { ok: true, models: [...new Set(ids.map((id) => id.replace(/^models\//, "")))] };
	} catch {
		return { ok: false, reason: "error" };
	}
}

export interface TestView {
	result: "works" | "no-key" | "refused" | "blocked" | "unreachable" | "no-models" | "error";
	count?: number;
	sentence: string;
	models: string[];
	/** The model to pick when none is chosen yet. */
	suggested?: string;
}

/** The Test button: the model list request, reported as one sentence. */
export async function testConnection(providerId: ProviderId, address: string, apiKey: string | undefined): Promise<TestView> {
	const name = PROVIDERS[providerId].name;
	const local = providerId === "local";
	const list = await listModels(providerId, address, apiKey);
	if (list.ok) {
		const count = list.models.length;
		if (count === 0) return { result: "no-models", sentence: `Reached ${name}, but it listed no models.`, models: [] };
		const preferred = PROVIDERS[providerId].defaultModel;
		const suggested = preferred && list.models.includes(preferred) ? preferred : list.models[0];
		return {
			result: "works",
			count,
			sentence: `${local ? "Connected." : "Works."} ${count} model${count === 1 ? "" : "s"} found.`,
			models: list.models,
			...(suggested ? { suggested } : {}),
		};
	}
	if (list.reason === "no-key") return { result: "no-key", sentence: "Add a key to test it.", models: [] };
	if (list.reason === "unsupported") return { result: "error", sentence: list.sentence ?? `Couldn't test ${name} just now.`, models: [] };
	if (list.reason === "rejected") {
		return local
			? { result: "blocked", sentence: "Your local server refused Vision. Check its access settings.", models: [] }
			: { result: "refused", sentence: `${name} didn't accept this key.`, models: [] };
	}
	if (list.reason === "offline") return { result: "unreachable", sentence: `Couldn't reach ${name}. Check your connection.`, models: [] };
	return { result: "error", sentence: `Couldn't test ${name} just now.`, models: [] };
}

/** What the assistant needs to talk to the service. The key lives only in memory here; the app keeps it in the Keychain. */
export interface ActiveConnection {
	providerId: ProviderId;
	baseUrl: string;
	model: string;
	apiKey?: string;
}
