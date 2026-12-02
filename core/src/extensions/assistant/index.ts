import { randomUUID } from "node:crypto";
import { join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { Assistant } from "./assistant.js";
import { type ActiveConnection, checkAddress, listModels, PROVIDERS, type ProviderId, testConnection } from "./connection.js";

/**
 * The chat assistant, on Pi Durable, talking to an OpenAI-compatible service. The app owns the saved settings and the
 * key (in the Keychain) and hands them over with `connection.use`; the key lives only in memory here.
 */
export default function assistant(vision: VisionAPI): void {
	const text = (params: Record<string, unknown>, key: string) => (typeof params[key] === "string" ? (params[key] as string).trim() : "");
	const provider = (params: Record<string, unknown>): ProviderId => {
		const id = text(params, "providerId");
		if (!(id in PROVIDERS)) throw new Error(`"providerId" must be one of: ${Object.keys(PROVIDERS).join(", ")}`);
		return id as ProviderId;
	};

	let connection: ActiveConnection | undefined;
	let open: Promise<Assistant> | undefined;

	async function use(next: ActiveConnection | undefined): Promise<void> {
		const previous = open;
		open = undefined;
		connection = next;
		if (previous) await (await previous).close().catch((error) => vision.log("closing the assistant failed:", error));
	}

	const label = () => (connection ? `${connection.providerId}/${connection.model}` : null);

	vision.registerMethod("connection.providers", () => Object.values(PROVIDERS));
	vision.registerMethod("connection.current", () => ({ model: label() }));
	vision.registerMethod("connection.check", (p) => checkAddress(provider(p), text(p, "address")));
	vision.registerMethod("connection.models", (p) => listModels(provider(p), text(p, "address"), text(p, "apiKey")));
	vision.registerMethod("connection.test", (p) => testConnection(provider(p), text(p, "address"), text(p, "apiKey")));
	vision.registerMethod("connection.use", async (p) => {
		const providerId = provider(p);
		const checked = checkAddress(providerId, text(p, "address"));
		if (!checked.ok) throw new Error(checked.sentence);
		const model = text(p, "model");
		if (!model) throw new Error("Pick a model.");
		const apiKey = text(p, "apiKey");
		if (PROVIDERS[providerId].needsKey && !apiKey) throw new Error(`Add your ${PROVIDERS[providerId].name} API key.`);
		await use({ providerId, baseUrl: checked.baseUrl, model, ...(apiKey ? { apiKey } : {}) });
		return { model: label(), baseUrl: checked.baseUrl };
	});
	vision.registerMethod("connection.clear", async () => {
		await use(undefined);
		return { model: null };
	});
	vision.registerMethod("chat.send", async (p) => {
		if (!connection) throw new Error("No AI connection yet. Add one in Settings.");
		const message = text(p, "text");
		if (!message) throw new Error('"text" must be a non-empty string');
		open ??= Assistant.open(join(vision.dataDir, "durable.sqlite"), connection);
		return (await open).ask(message, text(p, "requestId") || randomUUID());
	});
	vision.on("shutdown", () => use(undefined));
}
