/**
 * A session's run for the app's session screen: what was said, which tools ran, what the commands printed and which
 * files changed. Read from pi's session file on this Mac and shown only in the app. Unlike `read.ts`, this keeps tool
 * output, so none of it is ever handed to the assistant or the AI service.
 */
import { readFileSync } from "node:fs";

export interface RunStep {
	id: number;
	kind: "you" | "agent" | "tool" | "subagent" | "error";
	text: string;
	tool?: string;
	at?: string;
}

export interface RunChange {
	path: string;
	added: number;
	removed: number;
}

export interface RunCommand {
	id: number;
	command: string;
	output: string;
	failed: boolean;
}

export interface SessionRun {
	steps: RunStep[];
	changes: RunChange[];
	terminal: RunCommand[];
	truncated: boolean;
}

interface Part {
	type?: string;
	text?: string;
	id?: string;
	name?: string;
	arguments?: Record<string, unknown>;
}

interface Entry {
	type?: string;
	timestamp?: string;
	message?: { role?: string; content?: string | Part[]; toolCallId?: string; toolName?: string; isError?: boolean };
}

const KEEP_STEPS = 300;
const KEEP_COMMANDS = 40;
const OUTPUT_CHARS = 4_000;

const SUBAGENT = /subagent|delegate|^task$/i;

function oneLine(text: string, limit = 400): string {
	const line = text.replace(/\s+/g, " ").trim();
	return line.length <= limit ? line : `${line.slice(0, limit - 1)}…`;
}

function lines(text: unknown): number {
	if (typeof text !== "string" || text === "") return 0;
	return text.replace(/\n$/, "").split("\n").length;
}

function str(value: unknown): string {
	return typeof value === "string" ? value : "";
}

function partsOf(content: string | Part[] | undefined): Part[] {
	if (typeof content === "string") return [{ type: "text", text: content }];
	return Array.isArray(content) ? content : [];
}

/** The edits of one edit call: pi's `oldText`/`newText`, or a list of them. */
function editsOf(args: Record<string, unknown>): { oldText: string; newText: string }[] {
	if (Array.isArray(args.edits)) return (args.edits as Record<string, unknown>[]).map((edit) => ({ oldText: str(edit.oldText), newText: str(edit.newText) }));
	return [{ oldText: str(args.oldText ?? args.old_string), newText: str(args.newText ?? args.new_string) }];
}

function describe(name: string, args: Record<string, unknown>): string {
	const path = str(args.path ?? args.file_path);
	switch (name) {
		case "read":
			return `Read ${path || "a file"}`;
		case "bash":
			return `Ran ${oneLine(str(args.command), 200)}`;
		case "edit": {
			const edits = editsOf(args);
			const added = edits.reduce((sum, edit) => sum + lines(edit.newText), 0);
			const removed = edits.reduce((sum, edit) => sum + lines(edit.oldText), 0);
			return `Edited ${path || "a file"} (+${added} −${removed})`;
		}
		case "write":
			return `Wrote ${path || "a file"} (${lines(args.content)} lines)`;
		case "grep":
		case "find":
		case "ls":
			return `${name} ${oneLine(str(args.pattern ?? args.path), 120)}`.trim();
		default: {
			if (SUBAGENT.test(name)) return oneLine(str(args.task ?? args.prompt ?? args.brief) || `Handed work to ${name}`, 300);
			const brief = Object.values(args).find((value) => typeof value === "string") as string | undefined;
			return brief ? `${name}: ${oneLine(brief, 160)}` : name;
		}
	}
}

/** Reads a pi session file (JSONL) into a run. The newest steps are kept when it is long. */
export function readRun(file: string): SessionRun {
	let text: string;
	try {
		text = readFileSync(file, "utf8");
	} catch {
		throw new Error("That session has not written a file Vision can read.");
	}
	const steps: RunStep[] = [];
	const changes = new Map<string, RunChange>();
	const terminal: RunCommand[] = [];
	const commands = new Map<string, RunCommand>();
	let id = 0;

	for (const raw of text.split("\n")) {
		if (!raw.includes('"message"')) continue;
		let entry: Entry;
		try {
			entry = JSON.parse(raw) as Entry;
		} catch {
			continue;
		}
		if (entry.type !== "message" || !entry.message) continue;
		const { role } = entry.message;
		const at = entry.timestamp;
		const parts = partsOf(entry.message.content);

		if (role === "user") {
			const words = parts.filter((part) => part.type === "text").map((part) => str(part.text)).join("\n").trim();
			if (words) steps.push({ id: ++id, kind: "you", text: words.slice(0, 4_000), at });
			continue;
		}
		if (role === "assistant") {
			for (const part of parts) {
				if (part.type === "text" && str(part.text).trim()) {
					steps.push({ id: ++id, kind: "agent", text: str(part.text).trim().slice(0, 8_000), at });
				} else if (part.type === "toolCall") {
					const name = part.name ?? "tool";
					const args = part.arguments ?? {};
					steps.push({ id: ++id, kind: SUBAGENT.test(name) ? "subagent" : "tool", tool: name, text: describe(name, args), at });
					const path = str(args.path ?? args.file_path);
					if ((name === "edit" || name === "write") && path) {
						const change = changes.get(path) ?? { path, added: 0, removed: 0 };
						if (name === "write") change.added += lines(args.content);
						for (const edit of name === "edit" ? editsOf(args) : []) {
							change.added += lines(edit.newText);
							change.removed += lines(edit.oldText);
						}
						changes.set(path, change);
					}
					if (name === "bash") {
						const command: RunCommand = { id, command: str(args.command), output: "", failed: false };
						terminal.push(command);
						if (part.id) commands.set(part.id, command);
					}
				}
			}
			continue;
		}
		if (role === "toolResult") {
			const output = parts.filter((part) => part.type === "text").map((part) => str(part.text)).join("\n");
			const command = entry.message.toolCallId ? commands.get(entry.message.toolCallId) : undefined;
			if (command) {
				command.output = output.length > OUTPUT_CHARS ? `…${output.slice(-OUTPUT_CHARS)}` : output;
				command.failed = entry.message.isError === true;
			}
			if (entry.message.isError) {
				steps.push({ id: ++id, kind: "error", tool: entry.message.toolName, text: `${entry.message.toolName ?? "A tool"} failed: ${oneLine(output, 300)}`, at });
			}
		}
	}
	return {
		steps: steps.slice(-KEEP_STEPS),
		changes: [...changes.values()],
		terminal: terminal.slice(-KEEP_COMMANDS),
		truncated: steps.length > KEEP_STEPS,
	};
}
