/**
 * Vision's extension for pi. This file runs inside pi, not inside Vision: the "Install" button in Settings → Tools copies
 * its compiled form to pi's extensions folder. It must stay one file that needs nothing but Node.
 *
 * It does two things. It takes a prompt typed in Vision and hands it to this session as a user message, and it gives the
 * agent a `message_vision` tool. Both travel over a connection to 127.0.0.1 that Vision opens only while installed.
 *
 * Neither side ever sends the token. Each proves it knows it, so a stranger that took Vision's port after Vision quit
 * cannot put a prompt into a session.
 */
import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import { readFileSync } from "node:fs";
import { connect, type Socket } from "node:net";

/** Where Vision writes its port and token. The installer replaces the placeholder. */
const LINK_FILE = "__VISION_LINK_FILE__";
const RETRY_MS = 3_000;
const ANSWER_MS = 10_000;
const START_MS = 5_000;

export function proof(token: string, role: "vision" | "session", sessionNonce: string, visionNonce: string): string {
	return createHmac("sha256", token).update(`${role}:${sessionNonce}:${visionNonce}`).digest("base64url");
}

export function sameProof(given: unknown, expected: string): boolean {
	const a = Buffer.from(typeof given === "string" ? given : "");
	const b = Buffer.from(expected);
	return a.length === b.length && timingSafeEqual(a, b);
}

/** The parts of pi's extension context and API this file uses. Written here so the core does not depend on pi. */
export interface PiContext {
	mode: string;
	cwd: string;
	model: unknown;
	isIdle(): boolean;
	/** Stops the run under way. Not in every pi version. */
	abort?(): void;
	sessionManager: { getSessionId(): string; getSessionFile(): string | undefined; getSessionName(): string | undefined };
}

export interface PiAPI {
	on(event: string, handler: (event: never, ctx: PiContext) => void): void;
	sendUserMessage(content: string, options?: { deliverAs: "steer" | "followUp" }): void;
	registerTool(tool: {
		name: string;
		label: string;
		description: string;
		promptSnippet: string;
		parameters: object;
		execute(id: string, params: { text: string }): Promise<{ content: { type: "text"; text: string }[]; details: undefined }>;
	}): void;
}

type Frame = Record<string, unknown>;

export default function vision(pi: PiAPI): void {
	let context: PiContext | undefined;
	let socket: Socket | undefined;
	let joined = false;
	let retry: ReturnType<typeof setTimeout> | undefined;
	let compacting = false;
	let started: (() => void) | undefined;
	let queue: Promise<unknown> = Promise.resolve();
	let nextRef = 1;
	const waiting = new Map<string, (answer: Frame) => void>();

	const write = (to: Socket, frame: Frame) => {
		if (!to.destroyed) to.write(`${JSON.stringify(frame)}\n`);
	};

	/**
	 * Hands a prompt to the session. Returns true when it waits behind a run already going: a comment waits for the run
	 * to end, a steer is read as soon as the step under way ends and turns the run.
	 */
	async function take(text: string, mode: unknown): Promise<boolean> {
		const ctx = context;
		if (!ctx) throw new Error("That session has closed.");
		if (compacting) throw new Error("That session is compacting. Try again in a moment.");
		if (!ctx.model) throw new Error("That session has no model selected.");
		if (!ctx.isIdle()) {
			pi.sendUserMessage(text, { deliverAs: mode === "steer" ? "steer" : "followUp" });
			return true;
		}
		// pi reports a failed start only in its own window, so wait to see the message arrive.
		const arrived = new Promise<boolean>((resolve) => {
			const timer = setTimeout(() => resolve(false), START_MS);
			started = () => {
				clearTimeout(timer);
				resolve(true);
			};
		});
		pi.sendUserMessage(text);
		const ok = await arrived;
		started = undefined;
		if (!ok) throw new Error("pi has not started on it. Look at its terminal before sending again.");
		return false;
	}

	/** Stops the run under way, as Escape does in pi's own window. */
	function stop(): boolean {
		const ctx = context;
		if (!ctx) throw new Error("That session has closed.");
		if (ctx.isIdle()) throw new Error("That session is not running.");
		if (typeof ctx.abort !== "function") throw new Error("This version of pi cannot be stopped from Vision. Press Escape in its terminal.");
		ctx.abort();
		return true;
	}

	function open(): void {
		retry = undefined;
		const ctx = context;
		if (!ctx) return;
		let link: { port: number; token: string };
		try {
			link = JSON.parse(readFileSync(process.env.VISION_PI_LINK || LINK_FILE, "utf8")) as { port: number; token: string };
		} catch {
			return again(); // Vision is not running.
		}
		const nonce = randomBytes(18).toString("base64url");
		const mine = connect({ host: "127.0.0.1", port: link.port });
		socket = mine;
		// Never the reason pi stays running.
		mine.unref();
		mine.setEncoding("utf8");
		let buffer = "";
		let trusted = false;

		const receive = (frame: Frame) => {
			if (frame.type === "challenge" && !trusted) {
				const theirs = String(frame.nonce);
				if (!sameProof(frame.proof, proof(link.token, "vision", nonce, theirs))) return void mine.destroy();
				trusted = true;
				write(mine, {
					type: "join",
					proof: proof(link.token, "session", nonce, theirs),
					session: {
						id: ctx.sessionManager.getSessionId(),
						name: ctx.sessionManager.getSessionName() ?? null,
						file: ctx.sessionManager.getSessionFile() ?? "",
						cwd: ctx.cwd,
					},
				});
				return;
			}
			// Nothing is acted on before Vision has proved itself.
			if (!trusted) return void mine.destroy();
			if (frame.type === "joined") joined = true;
			if (frame.type === "answer") waiting.get(String(frame.ref))?.(frame);
			if (frame.type === "stop") {
				try {
					write(mine, { type: "taken", ref: frame.ref, stopped: stop() });
				} catch (error) {
					write(mine, { type: "taken", ref: frame.ref, error: (error as Error).message });
				}
			}
			if (frame.type === "prompt" && typeof frame.text === "string") {
				const { ref, text, mode } = frame as { ref: unknown; text: string; mode?: unknown };
				queue = queue.then(() =>
					take(text, mode).then(
						(queued) => write(mine, { type: "taken", ref, queued }),
						(error: Error) => write(mine, { type: "taken", ref, error: error.message }),
					),
				);
			}
		};

		mine.on("connect", () => write(mine, { type: "hello", nonce }));
		mine.on("data", (chunk: string) => {
			buffer += chunk;
			let newline = buffer.indexOf("\n");
			while (newline !== -1 && !mine.destroyed) {
				const line = buffer.slice(0, newline);
				buffer = buffer.slice(newline + 1);
				try {
					receive(JSON.parse(line) as Frame);
				} catch {
					mine.destroy();
				}
				newline = buffer.indexOf("\n");
			}
		});
		mine.on("error", () => {});
		mine.on("close", () => {
			if (socket !== mine) return;
			socket = undefined;
			joined = false;
			for (const answer of waiting.values()) answer({ error: "Vision went away before it answered." });
			again();
		});
	}

	function again(): void {
		if (!context || retry) return;
		retry = setTimeout(open, RETRY_MS);
		retry.unref();
	}

	function close(): void {
		context = undefined;
		clearTimeout(retry);
		retry = undefined;
		socket?.destroy();
		socket = undefined;
		joined = false;
	}

	function send(text: string): Promise<Frame> {
		const to = socket;
		if (!to || !joined) throw new Error("Vision is not running, so the message was not delivered.");
		const ref = String(nextRef++);
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => finish({ error: "Vision did not answer." }), ANSWER_MS);
			const finish = (answer: Frame) => {
				clearTimeout(timer);
				waiting.delete(ref);
				if (typeof answer.error === "string") reject(new Error(answer.error));
				else resolve(answer);
			};
			waiting.set(ref, finish);
			write(to, { type: "message", ref, text });
		});
	}

	let toolAdded = false;
	pi.on("session_start", (_event, ctx) => {
		// Only a session someone is watching or driving. A one-shot or subagent run is not one to send prompts to.
		if (ctx.mode !== "tui" && ctx.mode !== "rpc") return;
		close();
		context = ctx;
		if (!toolAdded) {
			toolAdded = true;
			pi.registerTool({
				name: "message_vision",
				label: "Message Vision",
				description:
					"Send a short message to the engineer through Vision, their desktop app. It appears in the flow of the task this session belongs to and marks that task as waiting on them. Use it when the engineer asks you to tell them something in Vision, or when you are done or blocked and need their attention.",
				promptSnippet: "Tell the engineer something in Vision, their desktop app",
				parameters: {
					type: "object",
					properties: { text: { type: "string", description: "The message, a few plain sentences. No secrets." } },
					required: ["text"],
				},
				async execute(_id, params) {
					const answer = await send(params.text);
					const tasks = (answer.tasks as string[] | undefined) ?? [];
					const where = tasks.length > 0 ? `It is in ${tasks.join(", ")}.` : "No task binds this session, so it shows on Vision's Sessions screen.";
					return { content: [{ type: "text", text: `Delivered to Vision. ${where}` }], details: undefined };
				},
			});
		}
		open();
	});
	pi.on("session_shutdown", close);
	pi.on("session_info_changed", (event: never) => {
		if (socket && joined) write(socket, { type: "name", name: (event as { name?: string }).name ?? null });
	});
	pi.on("message_start", (event: never) => {
		if ((event as { message?: { role?: string } }).message?.role === "user") started?.();
	});
	pi.on("session_before_compact", () => void (compacting = true));
	pi.on("session_compact", () => void (compacting = false));
	pi.on("session_compact_failed", () => void (compacting = false));
}
