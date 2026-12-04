/**
 * Images in a chat message: what `chat.send` accepts, which earlier ones a request still carries, and whether a local
 * model can read them at all. See "Images in chat" in docs/kernel.md.
 */
import type { ImageContent, Message, TextContent } from "@earendil-works/pi-ai";
import type { ActiveConnection } from "./connection.js";

/** The types every provider Vision talks to takes. */
export const IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"] as const;
export const MAX_IMAGES = 5;
/** Per image, decoded. As base64 this stays under the 5 MB Anthropic allows for one image. */
export const MAX_IMAGE_BYTES = 3 * 1024 * 1024;

/** What one request carries at most, newest first, so that a long chat never outgrows a service's request limit. */
const REPLAY_IMAGES = 20;
const REPLAY_BASE64 = 20 * 1024 * 1024;

const megabytes = (bytes: number) => `${(bytes / (1024 * 1024)).toFixed(1)} MB`;

/** The type the bytes themselves say they are. */
function sniff(bytes: Buffer): string | undefined {
	if (bytes.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return "image/png";
	if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
	if (/^GIF8[79]a/.test(bytes.toString("latin1", 0, 6))) return "image/gif";
	if (bytes.toString("latin1", 0, 4) === "RIFF" && bytes.toString("latin1", 8, 12) === "WEBP") return "image/webp";
	return undefined;
}

/** `chat.send`'s `images`, checked. Every refusal is a sentence the app can show as it is. */
export function readImages(value: unknown): ImageContent[] {
	if (value === undefined || value === null) return [];
	if (!Array.isArray(value)) throw new Error('"images" must be a list of { mimeType, data }');
	if (value.length > MAX_IMAGES) throw new Error(`Vision can send at most ${MAX_IMAGES} images with one message.`);
	return value.map((entry, index) => {
		const name = value.length === 1 ? "The image" : `Image ${index + 1}`;
		const { mimeType, data } = (entry ?? {}) as { mimeType?: unknown; data?: unknown };
		if (typeof mimeType !== "string" || typeof data !== "string" || !data) throw new Error(`${name} needs a "mimeType" and base64 "data".`);
		if (!(IMAGE_TYPES as readonly string[]).includes(mimeType)) {
			throw new Error(`${name} is ${mimeType.slice(0, 40)}. Vision can send PNG, JPEG, GIF and WebP images.`);
		}
		if (data.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(data)) throw new Error(`${name} could not be read: its data is not base64.`);
		const bytes = Buffer.from(data, "base64");
		if (bytes.length > MAX_IMAGE_BYTES) throw new Error(`${name} is too large (${megabytes(bytes.length)}). The limit is ${megabytes(MAX_IMAGE_BYTES)} per image.`);
		if (sniff(bytes) !== mimeType) throw new Error(`${name} is not a readable ${mimeType.slice("image/".length).toUpperCase()} file.`);
		return { type: "image", data, mimeType };
	});
}

/** A user message with its images replaced by a line saying why they are not there. */
function without(message: Message & { role: "user" }, note: string): Message {
	if (typeof message.content === "string") return message;
	const words = message.content.filter((part): part is TextContent => part.type === "text");
	return { ...message, content: [...words, { type: "text", text: note }] };
}

export const hasImages = (message: Message): message is Message & { role: "user"; content: (TextContent | ImageContent)[] } =>
	message.role === "user" && Array.isArray(message.content) && message.content.some((part) => part.type === "image");

/** A tool's answer with a picture in it, such as one from an MCP server. */
export const hasToolImages = (message: Message): boolean => message.role === "toolResult" && message.content.some((part) => part.type === "image");

/**
 * The history as one request sends it. The newest message always keeps its images. An earlier one loses them when it
 * was never answered (so images a service refused are not sent again with every later message), when the model cannot
 * read images (`blind`), or when newer ones already fill the request.
 */
export function replayed(messages: readonly Message[], blind: boolean): { messages: Message[]; carriesEarlier: boolean } {
	const result = [...messages];
	const turns = messages.map((message, index) => ({ message, index })).filter(({ message }) => message.role === "user" || (message.role === "assistant" && message.stopReason !== "error" && message.stopReason !== "aborted"));
	const newest = turns.findLast(({ message }) => message.role === "user")?.index;
	let count = 0;
	let size = 0;
	let carriesEarlier = false;
	for (let at = turns.length - 1; at >= 0; at--) {
		const { message, index } = turns[at]!;
		if (!hasImages(message)) continue;
		const images = message.content.filter((part): part is ImageContent => part.type === "image");
		const bytes = images.reduce((sum, image) => sum + image.data.length, 0);
		if (index !== newest) {
			if (turns[at + 1]?.message.role === "user") {
				result[index] = without(message, "(images that were not delivered)");
				continue;
			}
			if (blind) {
				result[index] = without(message, "(images this model cannot read)");
				continue;
			}
			if (count + images.length > REPLAY_IMAGES || size + bytes > REPLAY_BASE64) {
				result[index] = without(message, "(earlier images, no longer sent)");
				// Nothing older fits either.
				count = REPLAY_IMAGES;
				continue;
			}
			carriesEarlier = true;
		}
		count += images.length;
		size += bytes;
	}
	// Pictures tools returned: the newest that fit, and none for a model that cannot read them.
	for (let at = result.length - 1; at >= 0; at--) {
		const message = result[at]!;
		if (message.role !== "toolResult" || !hasToolImages(message)) continue;
		const images = message.content.filter((part): part is ImageContent => part.type === "image");
		const bytes = images.reduce((sum, image) => sum + image.data.length, 0);
		if (blind || count + images.length > REPLAY_IMAGES || size + bytes > REPLAY_BASE64) {
			const words = message.content.filter((part): part is TextContent => part.type === "text");
			result[at] = { ...message, content: [...words, { type: "text", text: blind ? "(images this model cannot read)" : "(earlier images, no longer sent)" }] };
			continue;
		}
		// So that a service which refuses them is asked once more without.
		carriesEarlier = true;
		count += images.length;
		size += bytes;
	}
	return { messages: result, carriesEarlier };
}

/**
 * Whether a model on a local server reads images. Ollama says so at `/api/show`; without it some models drop an image
 * and answer as if none had been sent. Undefined when the server does not say (LM Studio has no such address).
 */
export async function localModelSees(connection: ActiveConnection): Promise<boolean | undefined> {
	try {
		const response = await fetch(`${connection.baseUrl.replace(/\/v1$/, "")}/api/show`, {
			method: "POST",
			headers: { "Content-Type": "application/json", ...(connection.apiKey ? { Authorization: `Bearer ${connection.apiKey}` } : {}) },
			body: JSON.stringify({ model: connection.model }),
			signal: AbortSignal.timeout(5_000),
		});
		if (!response.ok) return undefined;
		const { capabilities } = (await response.json()) as { capabilities?: unknown };
		return Array.isArray(capabilities) ? capabilities.includes("vision") : undefined;
	} catch {
		return undefined;
	}
}
