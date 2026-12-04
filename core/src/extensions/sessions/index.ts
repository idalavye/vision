import { existsSync } from "node:fs";
import type { VisionAPI } from "../../api.js";
import { listPiSessions, piSessionsDir } from "./pi.js";
import { sessionTools } from "./read.js";

/** Reads the coding-agent sessions you run in a terminal. pi today; opencode has no reader yet. */
export default function sessions(vision: VisionAPI): void {
	vision.registerSessions({ id: "pi", list: () => listPiSessions() });
	sessionTools(vision);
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
