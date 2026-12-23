/**
 * Vision's end of the connection to pi sessions: a TCP listener on 127.0.0.1 that speaks one JSON object per line. A
 * session proves it knows the token before anything it says is read.
 *
 *     session → hello { nonce }                    vision → challenge { nonce, proof }
 *     session → join { proof, session }            vision → joined
 *     vision  → prompt { ref, text, mode }         session → taken { ref, queued | error }
 *     vision  → stop { ref }                       session → taken { ref, stopped | error }
 *     session → message { ref, text }              vision → answer { ref, tasks | error }
 *     session → name { name }
 */
import { randomBytes } from "node:crypto";
import { chmodSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type AddressInfo, type Server, type Socket } from "node:net";
import { proof, sameProof } from "./bridge.js";

const MAX_BUFFER = 262_144;
const MAX_UNJOINED = 4_096;
const JOIN_MS = 5_000;
const TAKE_MS = 8_000;

export interface LinkedSession {
	id: string;
	name: string | null;
	cwd: string;
	file: string;
	since: string;
}

interface Connection {
	socket: Socket;
	session: LinkedSession;
	waiting: Map<string, (answer: Record<string, unknown>) => void>;
}

export interface LinkHandlers {
	changed(): void;
	/** A session sent a message. Returns the tasks it reached. */
	message(session: LinkedSession, text: string): string[];
}

const text = (value: unknown, max = 4_096) => (typeof value === "string" ? value.slice(0, max) : "");

export class Link {
	private server: Server | undefined;
	private readonly sockets = new Set<Socket>();
	private readonly joined = new Map<string, Connection>();
	private token = "";
	private port = 0;
	private nextRef = 1;

	/** `file` is where the port and token are written for the sessions to read, readable by you alone. */
	constructor(
		private readonly file: string,
		private readonly handlers: LinkHandlers,
	) {}

	sessions(): LinkedSession[] {
		return [...this.joined.values()].map((connection) => connection.session);
	}

	async start(): Promise<void> {
		if (this.server) return;
		const token = randomBytes(24).toString("base64url");
		const server = createServer((socket) => this.accept(socket));
		this.server = server;
		this.token = token;
		await new Promise<void>((resolve, reject) => {
			server.once("error", (error) => {
				this.server = undefined;
				reject(error);
			});
			server.listen(0, "127.0.0.1", resolve);
		});
		this.port = (server.address() as AddressInfo).port;
		writeFileSync(this.file, JSON.stringify({ port: this.port, token }), { mode: 0o600 });
		chmodSync(this.file, 0o600);
	}

	stop(): void {
		if (!this.server) return;
		this.server.close();
		this.server = undefined;
		for (const socket of this.sockets) socket.destroy();
		this.joined.clear();
		try {
			// Leave the file alone if a second core has since written its own.
			if ((JSON.parse(readFileSync(this.file, "utf8")) as { token?: string }).token === this.token) rmSync(this.file);
		} catch {
			// Already gone.
		}
	}

	/**
	 * Hands a prompt to a session and waits for it to say it took it. A comment waits for the step under way to end; a
	 * steer turns the session at once.
	 */
	send(sessionId: string, prompt: string, mode: "comment" | "steer" = "comment"): Promise<{ queued: boolean }> {
		return this.ask(sessionId, { type: "prompt", text: prompt, mode }).then((answer) => ({ queued: answer.queued === true }));
	}

	/** Asks a running session to stop where it is. */
	halt(sessionId: string): Promise<{ stopped: boolean }> {
		return this.ask(sessionId, { type: "stop" }).then((answer) => ({ stopped: answer.stopped === true }));
	}

	private ask(sessionId: string, frame: Record<string, unknown>): Promise<Record<string, unknown>> {
		const connection = this.joined.get(sessionId);
		if (!connection) return Promise.reject(new Error("That session is not connected, so nothing was sent."));
		const ref = String(this.nextRef++);
		return new Promise((resolve, reject) => {
			const finish = (answer: Record<string, unknown>) => {
				clearTimeout(timer);
				connection.waiting.delete(ref);
				if (typeof answer.error === "string") reject(new Error(answer.error));
				else resolve(answer);
			};
			const timer = setTimeout(() => finish({ error: "The session did not answer. Look at its terminal before sending again." }), TAKE_MS);
			connection.waiting.set(ref, finish);
			this.write(connection.socket, { ...frame, ref });
		});
	}

	private write(socket: Socket, frame: Record<string, unknown>): void {
		if (!socket.destroyed) socket.write(`${JSON.stringify(frame)}\n`);
	}

	private accept(socket: Socket): void {
		this.sockets.add(socket);
		socket.setEncoding("utf8");
		const nonce = randomBytes(18).toString("base64url");
		let hello: string | undefined;
		let connection: Connection | undefined;
		let buffer = "";
		const refuse = (why: string) => {
			this.write(socket, { type: "refused", error: why });
			socket.end();
			socket.destroySoon();
		};
		const slow = setTimeout(() => socket.destroy(), JOIN_MS);

		const receive = (frame: Record<string, unknown>) => {
			if (!connection) {
				if (frame.type === "hello" && hello === undefined && text(frame.nonce)) {
					hello = text(frame.nonce);
					return this.write(socket, { type: "challenge", nonce, proof: proof(this.token, "vision", hello, nonce) });
				}
				const session = (frame.session ?? {}) as Record<string, unknown>;
				if (frame.type !== "join" || hello === undefined || !sameProof(frame.proof, proof(this.token, "session", hello, nonce)) || !text(session.id)) {
					return refuse("Vision's token is missing or wrong.");
				}
				clearTimeout(slow);
				connection = {
					socket,
					session: { id: text(session.id), name: text(session.name) || null, cwd: text(session.cwd), file: text(session.file), since: new Date().toISOString() },
					waiting: new Map(),
				};
				this.joined.set(connection.session.id, connection);
				this.write(socket, { type: "joined" });
				return this.handlers.changed();
			}
			if (frame.type === "name") {
				connection.session.name = text(frame.name) || null;
				return this.handlers.changed();
			}
			if (frame.type === "taken") return connection.waiting.get(text(frame.ref))?.(frame);
			if (frame.type === "message") {
				const ref = text(frame.ref);
				const body = text(frame.text, 8_000).trim();
				if (!body) return this.write(socket, { type: "answer", ref, error: "The message is empty." });
				try {
					this.write(socket, { type: "answer", ref, tasks: this.handlers.message(connection.session, body) });
				} catch {
					this.write(socket, { type: "answer", ref, error: "Vision could not keep the message." });
				}
			}
		};

		socket.on("data", (chunk: string) => {
			buffer += chunk;
			if (buffer.length > (connection ? MAX_BUFFER : MAX_UNJOINED)) return void socket.destroy();
			let newline = buffer.indexOf("\n");
			while (newline !== -1 && !socket.destroyed && !socket.writableEnded) {
				const line = buffer.slice(0, newline);
				buffer = buffer.slice(newline + 1);
				let frame: Record<string, unknown> | null = null;
				try {
					frame = JSON.parse(line) as Record<string, unknown>;
				} catch {
					// Not ours: an HTTP request from a browser, say.
				}
				if (!frame || typeof frame !== "object") return void socket.destroy();
				receive(frame);
				newline = buffer.indexOf("\n");
			}
		});
		socket.on("error", () => {});
		socket.on("close", () => {
			clearTimeout(slow);
			this.sockets.delete(socket);
			if (!connection) return;
			for (const answer of connection.waiting.values()) answer({ error: "The session closed before it took the prompt." });
			// A newer connection of the same session keeps its place.
			if (this.joined.get(connection.session.id) === connection) {
				this.joined.delete(connection.session.id);
				this.handlers.changed();
			}
		});
	}
}
