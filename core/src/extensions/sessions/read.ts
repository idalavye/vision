/**
 * The assistant's way to see coding-agent sessions. It reads what was said, not what tools printed: that output holds
 * file contents and sometimes secrets, and everything a tool reads goes to the AI service in use.
 */
import { readFileSync } from "node:fs";
import type { VisionAPI } from "../../api.js";
import { arg, excerpt, nameOf, takes } from "../shared.js";

interface Part {
	type?: string;
	text?: string;
	name?: string;
}

/** The last messages of a pi session file, one line each. */
export function said(file: string, keep = 20): string[] {
	let text: string;
	try {
		text = readFileSync(file, "utf8");
	} catch {
		throw new Error("That session has not written a file Vision can read.");
	}
	const lines: string[] = [];
	for (const raw of text.split("\n").reverse()) {
		if (lines.length >= keep) break;
		if (!raw.includes('"message"')) continue;
		let entry: { type?: string; message?: { role?: string; content?: string | Part[] } };
		try {
			entry = JSON.parse(raw) as typeof entry;
		} catch {
			continue;
		}
		const role = entry.message?.role;
		if (entry.type !== "message" || (role !== "user" && role !== "assistant")) continue;
		const content = entry.message?.content ?? "";
		const parts = typeof content === "string" ? [{ type: "text", text: content }] : content;
		const words = parts
			.map((part) => (part.type === "text" ? (part.text ?? "") : part.type === "toolCall" ? `[ran ${part.name ?? "a tool"}]` : ""))
			.filter(Boolean)
			.join(" ");
		if (words) lines.push(`- ${role === "user" ? "Engineer" : "Agent"}: ${excerpt(words, 700)}`);
	}
	return lines.reverse();
}

export function sessionTools(vision: VisionAPI): void {
	const taskName = (id: string) => {
		const task = vision.tasks.get(id);
		return task ? nameOf(task) : id;
	};
	const line = (s: ReturnType<VisionAPI["sessions"]>[number]) =>
		`- ${s.name ?? "(unnamed)"} · id ${s.id} · ${s.tool} · ${s.state} · in ${s.cwd}${s.taskId ? ` · task ${taskName(s.taskId)}` : ""} · last active ${s.lastActivityAt}`;

	vision.registerTools(() => [
		{
			name: "list_sessions",
			description: "List the engineer's coding-agent sessions of the last week.",
			parameters: { type: "object", properties: {}, additionalProperties: false },
			readOnly: true,
			title: () => "Listed coding sessions",
			run: () => {
				const all = vision.sessions();
				return all.length === 0 ? "There are no coding sessions from the last week." : all.slice(0, 40).map(line).join("\n");
			},
		},
		{
			name: "read_session",
			description: "Read the latest messages of one coding-agent session.",
			parameters: takes({ session: "Its id or name, from list_sessions." }),
			readOnly: true,
			title: (args) => `Read session ${arg(args, "session")}`,
			run: (args) => {
				const wanted = arg(args, "session").toLowerCase();
				// Only a session on the list can be read: the model never gives a path.
				const found = vision.sessions().find((s) => s.id.toLowerCase() === wanted || s.name?.toLowerCase() === wanted);
				if (!found) throw new Error(`There is no session “${arg(args, "session")}”.`);
				const lines = said(found.file);
				return [line(found), "", lines.length === 0 ? "Nothing has been said in it yet." : "Latest messages, oldest first:", ...lines].join("\n");
			},
		},
	]);
}
