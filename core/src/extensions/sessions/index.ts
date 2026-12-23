import { randomUUID } from "node:crypto";
import { appendFileSync, existsSync, mkdirSync, statSync } from "node:fs";
import { isAbsolute, join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { listPiSessions, piSessionsDir } from "./pi.js";
import { sessionTools } from "./read.js";
import { readRun } from "./run.js";
import { piRunner, type Run, standInRunner } from "../delegation/runner.js";
import { leadPolicy } from "../lead.js";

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
	// A new session in a space, on the engineer's press (or the lead's, only when they switched that on in the app). pi
	// runs in print mode over the brief in the folder named, as delegation's pieces do, and cannot push anywhere.
	const runner = process.env.VISION_PIECE_RUNNER === "stand-in" ? standInRunner : piRunner;
	const started = new Map<string, Run>();
	const start = async (params: Record<string, unknown>) => {
		const text = (key: string) => (typeof params[key] === "string" ? (params[key] as string).trim() : "");
		const space = text("space");
		const ref = text("ref").replace(/\s+/g, " ");
		const brief = text("brief");
		const cwd = text("cwd");
		if (!/^[a-z0-9]{1,40}$/.test(space)) throw new Error("Pick the space the session opens in.");
		if (!ref || ref.length > 80) throw new Error("Say what the session works on: an issue key or a few words.");
		if (!brief) throw new Error("Write the brief the session starts with.");
		let folder = false;
		try {
			folder = isAbsolute(cwd) && statSync(cwd).isDirectory();
		} catch {
			folder = false;
		}
		if (!folder) throw new Error("Choose a folder on this Mac for the session to work in.");
		const why = await runner.unavailable();
		if (why) throw new Error(why);
		const sessionId = randomUUID();
		const dir = join(vision.dataDir, "runs", sessionId);
		mkdirSync(dir, { recursive: true });
		const run: Run = { sessionId, name: `${space} ${ref}`, cwd, prompt: brief, dir, pid: null };
		run.pid = (await runner.start(run)).pid;
		started.set(sessionId, run);
		return { sessionId, name: run.name, command: runner.command(run) };
	};
	vision.registerMethod("sessions.start", start);
	// The app says how far the assistant may go on its own; until it does, every call waits for a press.
	vision.registerMethod("lead.setPolicy", (params) => {
		leadPolicy.smallDecisions = params.smallDecisions === true;
		leadPolicy.startsSessions = params.startsSessions === true;
		return { ...leadPolicy };
	});
	vision.registerMethod("lead.policy", () => ({ ...leadPolicy }));
	vision.registerTools(() => [
		{
			name: "start_session",
			description:
				"Start a coding-agent session (pi, in print mode) in one of the engineer's spaces, in a folder on this Mac, with a brief. It is named “<space> <ref>”. pi runs commands without asking, so the engineer allows each start unless they switched starting on.",
			parameters: {
				type: "object",
				properties: {
					space: { type: "string", description: "The space's id: task, review, qa, oncall, or one the engineer added." },
					ref: { type: "string", description: "What it works on: an issue key such as PAY-1312, or a few words." },
					brief: { type: "string", description: "What the session should do, in full." },
					cwd: { type: "string", description: "The absolute path of the folder to work in." },
				},
				required: ["space", "ref", "brief", "cwd"],
				additionalProperties: false,
			},
			title: (args) => `Start ${String(args.space ?? "")} ${String(args.ref ?? "")}`.trim(),
			always: {
				allowed: () => leadPolicy.startsSessions,
				remember: () => {
					leadPolicy.startsSessions = true;
					vision.notify("lead.policy", { ...leadPolicy });
				},
			},
			run: async (args) => {
				const opened = (await start(args)) as { name: string; command: string };
				return `Started ${opened.name}. To take it over in a terminal: ${opened.command}`;
			},
		},
	]);

	// Stops a session this core started, when it is not connected to Vision's extension for pi.
	vision.registerMethod("sessions.stop", async (params) => {
		const run = started.get(typeof params.sessionId === "string" ? params.sessionId : "");
		if (!run) throw new Error("Vision did not start that session, so it cannot stop it. Press Escape in its terminal.");
		await runner.stop(run);
		return { stopped: true };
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
