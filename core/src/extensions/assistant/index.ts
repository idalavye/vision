import { randomUUID } from "node:crypto";
import { join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { Assistant, type Hands, type Input } from "./assistant.js";
import { type ActiveConnection, checkAddress, listModels, PROVIDERS, type ProviderId, testConnection } from "./connection.js";
import { readImages } from "./images.js";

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
	/** The messages the open assistant is still answering. */
	let answering = new Set<Promise<unknown>>();
	/** Settles when every assistant replaced by another model has closed; the next one opens after it. */
	let closing: Promise<unknown> = Promise.resolve();

	/**
	 * Takes `next` into use at once. With `finish`, the assistant being replaced is closed only when its answers are in:
	 * closed under them, a message sent just before a change of model would never be answered.
	 */
	async function use(next: ActiveConnection | undefined, finish = false): Promise<void> {
		lastBoard = "";
		const previous = open;
		const waiting = finish ? [...answering] : [];
		open = undefined;
		answering = new Set();
		connection = next;
		if (!previous) return;
		const closed = Promise.allSettled(waiting)
			.then(async () => (await previous).close())
			.catch((error) => vision.log("closing the assistant failed:", error));
		closing = Promise.all([closing, closed]);
		if (waiting.length === 0) await closed;
	}

	const label = () => (connection ? `${connection.providerId}/${connection.model}` : null);

	let lastBoard = "";
	/** Every open task in a few lines: id, state, title, what it binds, its latest event. */
	function taskBoard(): string {
		const open = vision.tasks.list().filter((task) => task.state !== "done");
		if (open.length === 0) return "[Vision: the engineer has no open tasks right now.]";
		const lines = open.map((task) => {
			const bound = task.bindings.map((b) => `${b.kind} ${b.ref}${b.label ? ` (${b.label})` : ""}`).join(", ") || "nothing bound";
			return `- ${task.id} [${task.state === "waiting" ? "waiting on them" : "can wait"}] ${task.title}. Bound: ${bound}. Latest: ${task.last || "nothing yet"}`;
		});
		return `[Vision: the engineer's open tasks right now, for your reference. Do not repeat this list unless asked.]\n${lines.join("\n")}`;
	}

	const hands: Hands = {
		setState(id, state) {
			const task = vision.tasks.setState(id.trim().toUpperCase(), state);
			if (!task) throw new Error(`No task ${id}.`);
			const now = state === "done" ? "done" : state === "later" ? "one that can wait" : "waiting on the engineer";
			return `${task.id} “${task.title}” is now ${now}.`;
		},
	};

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
		await use({ providerId, baseUrl: checked.baseUrl, model, ...(apiKey ? { apiKey } : {}) }, true);
		return { model: label(), baseUrl: checked.baseUrl };
	});
	vision.registerMethod("connection.clear", async () => {
		await use(undefined);
		return { model: null };
	});
	async function send(p: Record<string, unknown>) {
		if (!connection) throw new Error("No AI connection yet. Add one in Settings.");
		const message = text(p, "text");
		const images = readImages(p.images);
		if (!message && images.length === 0) throw new Error('"text" must be a non-empty string');
		const using = connection;
		const { model } = using;
		open ??= closing.then(() => Assistant.open(join(vision.dataDir, "durable.sqlite"), using, hands));
		const assistant = await open;
		if (images.length > 0 && !(await assistant.takesImages())) {
			throw new Error(`${model} can't read images. Send the message without them, or pick another model in Settings.`);
		}
		// The assistant has no tool that reads, so what it knows about your tasks travels with the message: the list,
		// whenever it differs from the one it was last given.
		const board = taskBoard();
		const said = message ? `The engineer says: ${message}` : "The engineer sent this without any words.";
		const words = board === lastBoard ? message : `${board}\n\n${said}`;
		const content: Input = images.length === 0 ? words : [...(words ? [{ type: "text" as const, text: words }] : []), ...images];
		const answer = await assistant.ask(content, text(p, "requestId") || randomUUID());
		// Unless the model changed meanwhile: its assistant is then given the list afresh.
		if (using === connection) lastBoard = board;
		return answer;
	}
	vision.registerMethod("chat.send", (p) => {
		// `send` reads the connection and `open` before its first await, so it belongs to the set it is added to.
		const answer = send(p);
		answering.add(answer);
		const done = () => answering.delete(answer);
		answer.then(done, done);
		return answer;
	});
	vision.on("shutdown", () => use(undefined));
}
