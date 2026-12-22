import { readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

import type { AgentSession, SessionRole, SessionState } from "../../api.js";

/**
 * `<space> <key>`: `review PAY-1312` → review; `qa PAY-1298` → qa; `oncall PAY-77` → the oncall space; a bare issue key
 * or `task PAY-1287` → task. The role is set for the three spaces Vision has always had; any space carries the key.
 */
export function parseSessionName(name: string | null): { role: SessionRole | null; issue: string | null; space: string | null } {
	if (!name) return { role: null, issue: null, space: null };
	const match = /^\s*(?:([A-Za-z][A-Za-z0-9-]*)\s+)?([A-Za-z][A-Za-z0-9]*-\d+)\s*$/i.exec(name);
	if (!match) return { role: null, issue: null, space: null };
	const space = match[1] ? match[1].toLowerCase().replace(/[^a-z0-9]/g, "") : "task";
	const role: SessionRole | null = space === "review" || space === "qa" || space === "task" ? space : null;
	return { role, issue: (match[2] as string).toUpperCase(), space };
}

interface Entry {
	type?: string;
	id?: string;
	cwd?: string;
	timestamp?: string;
	name?: string;
	message?: { role?: string; content?: unknown };
}

function parse(line: string): Entry | undefined {
	try {
		return JSON.parse(line) as Entry;
	} catch {
		return undefined;
	}
}

/** One line for what an entry said or did, for the session's row. */
export function lineOf(entry: Entry | undefined): string | null {
	if (entry?.type !== "message") return null;
	const content = entry.message?.content;
	const parts = typeof content === "string" ? [{ type: "text", text: content }] : Array.isArray(content) ? (content as { type?: string; text?: string; name?: string }[]) : [];
	const role = entry.message?.role;
	if (role === "assistant") {
		const words = parts.filter((part) => part?.type === "text" && part.text?.trim()).map((part) => part.text as string).join(" ");
		if (words.trim()) return oneLine(words);
		const call = parts.find((part) => part?.type === "toolCall");
		return call ? `Ran ${call.name ?? "a tool"}` : null;
	}
	if (role === "user") {
		const words = parts.filter((part) => part?.type === "text").map((part) => part.text ?? "").join(" ");
		return words.trim() ? `You: ${oneLine(words)}` : null;
	}
	return null;
}

function oneLine(text: string, limit = 140): string {
	const line = text.replace(/\s+/g, " ").trim();
	return line.length <= limit ? line : `${line.slice(0, limit - 1)}…`;
}

function hasToolCall(content: unknown): boolean {
	return Array.isArray(content) && content.some((part) => (part as { type?: string } | null)?.type === "toolCall");
}

function guessState(last: Entry | undefined, ageMs: number): SessionState {
	// Still being written to.
	if (ageMs < 20_000) return "working";
	const role = last?.message?.role;
	// The assistant finished a turn without asking for a tool: it is your move.
	if (last?.type === "message" && role === "assistant" && !hasToolCall(last.message?.content)) {
		return ageMs < 12 * 3_600_000 ? "waiting" : "idle";
	}
	// Mid-run (a tool call or its result was the last thing written) and recent.
	if (ageMs < 120_000) return "working";
	return "idle";
}

/**
 * Reads one pi session file (JSONL, format version 3): the `session` header, the newest `session_info` name, and the
 * last entry. Lines are split on LF only, as pi's own tools do.
 */
export function readPiSession(file: string, now = Date.now()): AgentSession | undefined {
	let text: string;
	let mtimeMs: number;
	try {
		text = readFileSync(file, "utf8");
		mtimeMs = statSync(file).mtimeMs;
	} catch {
		return undefined;
	}
	const lines = text.split("\n");
	const header = parse(lines[0] ?? "");
	if (header?.type !== "session" || !header.id) return undefined;

	let name: string | null = null;
	let last: Entry | undefined;
	let lastLine: string | null = null;
	let looked = 0;
	for (let index = lines.length - 1; index > 0; index--) {
		const line = lines[index] as string;
		if (!line) continue;
		if (name !== null && (lastLine !== null || looked >= 40)) break;
		if (!last) last = parse(line);
		if (lastLine === null && looked < 40 && line.includes('"message"')) {
			looked++;
			lastLine = lineOf(parse(line));
		}
		if (name === null && line.includes('"session_info"')) {
			const entry = parse(line);
			// An absent name on the newest session_info means the name was cleared.
			if (entry?.type === "session_info") name = entry.name ?? "";
		}
	}
	const displayName = name ? name : null;
	return {
		tool: "pi",
		id: header.id,
		name: displayName,
		cwd: header.cwd ?? "",
		file,
		startedAt: header.timestamp ?? new Date(mtimeMs).toISOString(),
		lastActivityAt: new Date(mtimeMs).toISOString(),
		state: guessState(last, now - mtimeMs),
		lastLine,
		...parseSessionName(displayName),
	};
}

export function piSessionsDir(): string {
	return process.env.VISION_PI_SESSIONS_DIR ?? join(homedir(), ".pi", "agent", "sessions");
}

/** Every pi session touched within `maxAgeMs`, newest first. */
export function listPiSessions(maxAgeMs = 7 * 24 * 3_600_000, dir = piSessionsDir()): AgentSession[] {
	const now = Date.now();
	const found: AgentSession[] = [];
	let folders: string[];
	try {
		folders = readdirSync(dir);
	} catch {
		return found;
	}
	for (const folder of folders) {
		let files: string[];
		try {
			files = readdirSync(join(dir, folder));
		} catch {
			continue;
		}
		for (const name of files) {
			if (!name.endsWith(".jsonl")) continue;
			const file = join(dir, folder, name);
			try {
				if (now - statSync(file).mtimeMs > maxAgeMs) continue;
			} catch {
				continue;
			}
			const session = readPiSession(file, now);
			if (session) found.push(session);
		}
	}
	return found.sort((a, b) => b.lastActivityAt.localeCompare(a.lastActivityAt));
}

/** opencode is not wired yet: this Mac has no opencode binary to read sessions from. */
export function listOpencodeSessions(): AgentSession[] {
	return [];
}

export function listSessions(maxAgeMs?: number): AgentSession[] {
	return [...listPiSessions(maxAgeMs), ...listOpencodeSessions()];
}
