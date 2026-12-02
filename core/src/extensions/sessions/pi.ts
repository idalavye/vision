import { readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

import type { AgentSession, SessionRole, SessionState } from "../../api.js";

/** `review PAY-1312` → review + PAY-1312; `qa PAY-1298` → qa; a bare issue key → task. */
export function parseSessionName(name: string | null): { role: SessionRole | null; issue: string | null } {
	if (!name) return { role: null, issue: null };
	const match = /^\s*(?:(review|qa)\s+)?([A-Za-z][A-Za-z0-9]*-\d+)\s*$/i.exec(name);
	if (!match) return { role: null, issue: null };
	const prefix = match[1]?.toLowerCase();
	return { role: prefix === "review" ? "review" : prefix === "qa" ? "qa" : "task", issue: (match[2] as string).toUpperCase() };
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
	for (let index = lines.length - 1; index > 0; index--) {
		const line = lines[index] as string;
		if (!line) continue;
		if (!last) last = parse(line);
		if (name === null && line.includes('"session_info"')) {
			const entry = parse(line);
			// An absent name on the newest session_info means the name was cleared.
			if (entry?.type === "session_info") {
				name = entry.name ?? "";
				break;
			}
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
