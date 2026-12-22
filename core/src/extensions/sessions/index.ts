import { appendFileSync, existsSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { listPiSessions, piSessionsDir } from "./pi.js";
import { sessionTools } from "./read.js";
import { readRun } from "./run.js";

/** Reads the coding-agent sessions you run in a terminal. pi today; opencode has no reader yet. */
export default function sessions(vision: VisionAPI): void {
	vision.registerSessions({ id: "pi", list: () => listPiSessions() });
	sessionTools(vision);
	// For the app's session screen only: it carries tool output, which never goes to the assistant.
	vision.registerMethod("sessions.run", (params) => {
		const id = typeof params.sessionId === "string" ? params.sessionId : "";
		const session = listPiSessions(30 * 24 * 3_600_000).find((candidate) => candidate.id === id);
		if (!session) throw new Error("That session is not one Vision can read.");
		return readRun(session.file);
	});
	// Feedback the engineer gives a stuck session, kept on this Mac in one file per space so the next session in that
	// space can be told it. Nothing here is sent anywhere.
	vision.registerMethod("sessions.remember", (params) => {
		const space = typeof params.space === "string" ? params.space : "";
		const text = typeof params.text === "string" ? params.text.trim() : "";
		const about = typeof params.session === "string" ? params.session.trim() : "";
		if (!/^[a-z0-9]{1,40}$/.test(space)) throw new Error("Pick the space this feedback is for.");
		if (!text) throw new Error("Write the feedback first.");
		const folder = join(vision.home, "memory");
		mkdirSync(folder, { recursive: true, mode: 0o700 });
		const path = join(folder, `${space}.md`);
		const day = new Date().toISOString().slice(0, 10);
		appendFileSync(path, `- ${day}${about ? ` (${about.replace(/\s+/g, " ")})` : ""}: ${text.replace(/\s+/g, " ")}\n`, { mode: 0o600 });
		return { path };
	});
	vision.registerSource({
		id: "pi",
		label: "Your pi sessions",
		status: () =>
			existsSync(piSessionsDir())
				? { on: true, detail: "Reads ~/.pi/agent/sessions every 5 seconds" }
				: { on: false, detail: "No pi sessions folder on this Mac" },
	});
	vision.registerSource({
		id: "opencode",
		label: "Your opencode sessions",
		status: () => ({ on: false, detail: "No reader for opencode yet" }),
	});
}
