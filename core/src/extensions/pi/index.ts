/**
 * Talking with running pi sessions. Reading them stays with the `sessions` extension; this one carries a prompt from
 * Vision into a session and a message from a session back, once the engineer has installed Vision's extension into pi.
 */
import { statSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import type { VisionAPI } from "../../api.js";
import { parseSessionName, piSessionsDir } from "../sessions/pi.js";
import { clip, loadJson, message, nameOf, param, saveJson } from "../shared.js";
import { install, installState, uninstall } from "./install.js";
import { Link, type LinkedSession } from "./link.js";

/** The last thing a session said, kept so it shows on the Sessions screen even when no task binds the session. */
interface Said {
	sessionId: string;
	name: string;
	text: string;
	at: string;
}

const WEEK = 7 * 24 * 3_600_000;
const KEEP = 50;

const labelOf = (session: LinkedSession) => session.name ?? basename(session.cwd);

/** True when the session reader already lists this session from its file. */
function listed(file: string): boolean {
	// The reader looks one folder down; a session kept elsewhere (`--session-dir`) is not its to list.
	if (!file || resolve(dirname(dirname(file))) !== resolve(piSessionsDir())) return false;
	try {
		return Date.now() - statSync(file).mtimeMs <= WEEK;
	} catch {
		return false;
	}
}

export default async function pi(vision: VisionAPI): Promise<void> {
	const linkFile = join(vision.dataDir, "link.json");
	const saidFile = join(vision.dataDir, "messages.json");
	let said = loadJson<Said[]>(saidFile, []);

	/** The tasks a session belongs to: those that bind it by name, or else those that bind its issue. */
	const tasksOf = (name: string | null): string[] => {
		if (!name) return [];
		const byName = vision.tasks.boundTo("session", name);
		if (byName.length > 0) return byName;
		const { issue } = parseSessionName(name);
		return issue ? vision.tasks.boundTo("jira", issue) : [];
	};

	const link = new Link(linkFile, {
		changed: () => vision.notify("pi.changed", {}),
		message(session, text) {
			const at = new Date().toISOString();
			const tasks = tasksOf(session.name);
			const event = { kind: "Message", source: "session", who: `${labelOf(session)} · pi`, text, at };
			for (const id of tasks) vision.tasks.addEvent(id, event, { wake: true });
			// One per session: the screen shows only the newest.
			said = [{ sessionId: session.id, name: labelOf(session), text, at }, ...said.filter((m) => m.sessionId !== session.id)].slice(0, KEEP);
			saveJson(saidFile, said);
			vision.notify("pi.changed", {});
			// The session is told these names.
			return tasks.map((id) => {
				const task = vision.tasks.get(id);
				return task ? nameOf(task) : id;
			});
		},
	});

	const status = () => ({
		...installState(linkFile),
		connected: link.sessions().map((session) => session.id),
		messages: said,
	});

	// For the chat assistant: reading only. Nothing here lets it send a prompt; that stays the engineer's button.
	vision.registerTools(() => [
		{
			name: "read_pi_messages",
			description: "Read the latest message each pi session sent to Vision, and which sessions are connected.",
			parameters: { type: "object", properties: {}, additionalProperties: false },
			readOnly: true,
			title: () => "Read messages from pi sessions",
			run: () => {
				const connected = link.sessions().map((session) => `${labelOf(session)} (id ${session.id})`);
				const lines = said.slice(0, 10).map((m) => `- ${m.name}, ${m.at}: ${clip(m.text, 700)}`);
				return [
					connected.length === 0 ? "No pi session is connected." : `Connected: ${connected.join(", ")}.`,
					lines.length === 0 ? "No session has sent Vision a message." : "Latest messages:",
					...lines,
				].join("\n");
			},
		},
	]);

	// A session that has not written its file yet is still one you can send to.
	vision.registerSessions({
		id: "pi-connected",
		list: () =>
			link
				.sessions()
				.filter((session) => !listed(session.file))
				.map((session) => ({
					tool: "pi",
					id: session.id,
					name: session.name,
					cwd: session.cwd,
					file: session.file,
					startedAt: session.since,
					lastActivityAt: session.since,
					state: "idle" as const,
					...parseSessionName(session.name),
				})),
	});

	vision.registerMethod("pi.status", status);
	vision.registerMethod("pi.install", async () => {
		install(linkFile);
		await link.start();
		return status();
	});
	vision.registerMethod("pi.uninstall", () => {
		uninstall();
		link.stop();
		return status();
	});
	// The only way a prompt reaches a session: one call for the one message the engineer sent.
	vision.registerMethod("pi.send", async (params) => {
		const sessionId = param(params, "sessionId");
		const text = param(params, "text");
		if (!text) throw new Error("Write a message first.");
		const session = link.sessions().find((candidate) => candidate.id === sessionId);
		if (!session) throw new Error("That session is not connected, so nothing was sent.");
		const typed = param(params, "taskId");
		// Read before anything goes out, so a key that several tasks have sends nothing.
		const from = typed ? (vision.tasks.find(typed)?.id ?? typed) : "";
		const mode = param(params, "mode") === "steer" ? "steer" : "comment";
		const { queued } = await link.send(sessionId, text, mode);
		const tasks = [...new Set([...(from ? [from] : []), ...tasksOf(session.name)])];
		const note = `To ${labelOf(session)} · pi.${queued ? (mode === "steer" ? " It turns as soon as its current step ends." : " It takes it up when its current run ends.") : ""}`;
		for (const id of tasks) vision.tasks.addEvent(id, { kind: "Prompt", source: "you", who: "You", text: clip(text, 2_000), note });
		return { queued, tasks };
	});

	// Stops the run under way in one session, on the engineer's press or the lead's decision. Nothing leaves this Mac.
	vision.registerMethod("pi.stop", async (params) => {
		const sessionId = param(params, "sessionId");
		if (!link.sessions().some((candidate) => candidate.id === sessionId)) throw new Error("That session is not connected, so it was not stopped.");
		return link.halt(sessionId);
	});

	vision.on("shutdown", () => link.stop());

	// Until it is installed nothing listens, and sessions stay read-only.
	if (installState(linkFile).installed) {
		try {
			await link.start();
		} catch (error) {
			vision.log("could not listen for pi sessions:", message(error));
		}
	}
}
