/**
 * What a server answers, made fit for the model: its own secrets taken out, pictures as pictures, long text cut in the
 * middle with the whole of it saved in the data folder, where `read_mcp_output` reads it.
 */
import { randomUUID } from "node:crypto";
import { lstatSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import { limitMcpContent, toMcpModelContent, type CallToolResult, type LlmContent } from "@earendil-works/pi-mcp";
import type { PromptMessage } from "./client.js";

/** The picture types every provider Vision talks to takes, and what one may weigh and one answer may carry. */
const IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"];
const MAX_IMAGE_BASE64 = 4 * 1024 * 1024;
const MAX_IMAGES = 5;
/** Saved answers kept; the oldest go first. */
const KEPT = 100;
/** The most one `read_mcp_output` gives. */
const PAGE = 12_000;
/** What a code mode script is given of an answer, whole, before it gets only what the model would. */
const LARGEST_STRUCTURED = 1024 * 1024;

export const READ_OUTPUT = "read_mcp_output";
export const READ_RESOURCE = "read_mcp_resource";

/** `value` with every one of `secrets` replaced, wherever it is. */
export function masked<T>(value: T, secrets: string[]): T {
	if (secrets.length === 0) return value;
	if (typeof value === "string") {
		let text: string = value;
		for (const secret of secrets) text = text.split(secret).join("•••");
		return text as T;
	}
	if (Array.isArray(value)) return value.map((item) => masked(item, secrets)) as T;
	if (typeof value === "object" && value !== null) {
		return Object.fromEntries(Object.entries(value).map(([key, item]) => [masked(key, secrets), masked(item, secrets)])) as T;
	}
	return value;
}

export class Outputs {
	constructor(private readonly folder: string) {}

	private files(): string[] {
		try {
			return readdirSync(this.folder);
		} catch {
			return [];
		}
	}

	get empty(): boolean {
		return this.files().length === 0;
	}

	readonly save = async (data: string | Uint8Array, extension: string): Promise<string> => {
		mkdirSync(this.folder, { recursive: true, mode: 0o700 });
		const name = `${Date.now().toString(36)}-${randomUUID().slice(0, 8)}${/^\.[A-Za-z0-9]{1,8}$/.test(extension) ? extension : ".bin"}`;
		const path = join(this.folder, name);
		writeFileSync(path, data, { mode: 0o600 });
		// Names begin with the time, so the first are the oldest.
		for (const old of this.files().sort().slice(0, -KEPT)) rmSync(join(this.folder, old), { force: true });
		return path;
	};

	/** A part of one saved answer, by characters. Only a file this saved, never anything else on the disk. */
	read(file: string, offset: number, limit: number): string {
		const name = basename(file);
		const path = join(this.folder, name);
		const refused = new Error("There is no saved answer by that name.");
		if (!name || name.startsWith(".") || (file !== name && file !== path)) throw refused;
		try {
			if (!lstatSync(path).isFile()) throw refused;
		} catch {
			throw refused;
		}
		const text = readFileSync(path, "utf8");
		const from = Math.max(0, Math.floor(offset) || 0);
		const size = Math.min(PAGE, Math.max(1, Math.floor(limit) || PAGE));
		const part = text.slice(from, from + size);
		const left = text.length - from - part.length;
		return `${part}\n\n[Characters ${from} to ${from + part.length} of ${text.length}.${left > 0 ? ` Read on from offset ${from + part.length}.` : ""}]`;
	}
}

const extensionOf = (mimeType: string) => `.${mimeType.split("/")[1]?.replace(/[^A-Za-z0-9]/g, "").slice(0, 8) || "bin"}`;

/** Pictures no provider would take are saved instead of sent. */
async function pictures(content: LlmContent[], outputs: Outputs): Promise<LlmContent[]> {
	const result: LlmContent[] = [];
	let sent = 0;
	for (const block of content) {
		if (block.type !== "image") {
			result.push(block);
			continue;
		}
		const usable = IMAGE_TYPES.includes(block.mimeType) && block.data.length <= MAX_IMAGE_BASE64 && sent < MAX_IMAGES;
		if (usable) {
			sent += 1;
			result.push(block);
		} else {
			const path = await outputs.save(Buffer.from(block.data, "base64"), extensionOf(block.mimeType));
			result.push({ type: "text", text: `[A picture (${block.mimeType.slice(0, 40)}) that can't be sent, saved to ${path}]` });
		}
	}
	return result;
}

async function limited(content: LlmContent[], outputs: Outputs): Promise<LlmContent[]> {
	const cut = await limitMcpContent(content, outputs.save);
	if (cut.fullOutputPath) cut.content.splice(1, 0, { type: "text", text: `Read the rest with ${READ_OUTPUT}.` });
	return cut.content.length > 0 ? cut.content : [{ type: "text", text: "(it answered with nothing)" }];
}

export interface Answer {
	content: LlmContent[];
	isError: boolean;
	/** The whole result, for a code mode script. */
	structured: Record<string, unknown>;
}

export async function toolAnswer(server: string, result: CallToolResult, secrets: string[], outputs: Outputs): Promise<Answer> {
	const { _meta: _, ...clean } = masked(result, secrets) as CallToolResult & { _meta?: unknown };
	clean.content ??= [];
	const blocks = await toMcpModelContent(server, clean, { saveOutput: outputs.save, readResourceTool: READ_RESOURCE });
	const content = await limited(await pictures(blocks, outputs), outputs);
	const structured = (JSON.stringify(clean).length > LARGEST_STRUCTURED ? { content, ...(clean.isError ? { isError: true } : {}) } : clean) as Record<string, unknown>;
	return { content, isError: clean.isError === true, structured };
}

export async function resourceAnswer(server: string, contents: unknown[], secrets: string[], outputs: Outputs): Promise<LlmContent[]> {
	const blocks = masked(contents, secrets).map((resource) => ({ type: "resource", resource })) as CallToolResult["content"];
	if (blocks.length === 0) return [{ type: "text", text: "(the resource is empty)" }];
	return limited(await pictures(await toMcpModelContent(server, { content: blocks }, { saveOutput: outputs.save }), outputs), outputs);
}

export async function textAnswer(text: string, outputs: Outputs): Promise<LlmContent[]> {
	return limited([{ type: "text", text }], outputs);
}

/** A prompt as one message for the box: what the server wrote, to read before sending it. */
export async function promptText(server: string, messages: PromptMessage[], secrets: string[], outputs: Outputs): Promise<string> {
	const clean = masked(messages, secrets);
	const several = clean.length > 1 || clean.some((message) => message.role === "assistant");
	const parts = await Promise.all(
		clean.map(async (message) => {
			const blocks = await toMcpModelContent(server, { content: [message.content] }, { saveOutput: outputs.save });
			const text = blocks.map((block) => (block.type === "text" ? block.text : "[a picture, left out]")).join("\n");
			return several ? `${message.role === "assistant" ? "Assistant" : "Me"}: ${text}` : text;
		}),
	);
	const [first] = await limited([{ type: "text", text: parts.join("\n\n").trim() }], outputs);
	return first?.type === "text" ? first.text : "";
}
