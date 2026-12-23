/**
 * pi sessions, both directions. The stand-in session is Vision's own extension for pi, installed into a temporary pi
 * folder and loaded from there, driven by a fake `pi` object in this process.
 */
import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { connect, createServer, type AddressInfo, type Socket } from "node:net";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import type { PiAPI, PiContext } from "./extensions/pi/bridge.js";

interface Smoke {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
	dataDir: string;
	agentDir: string;
}

interface Status {
	installed: boolean;
	outdated: boolean;
	path: string;
	connected: string[];
	messages: { sessionId: string; name: string; text: string }[];
}

interface Flowed {
	id: string;
	state: string;
	flow: { kind: string; source: string; who: string; text: string; note: string | null }[];
}

type Tool = Parameters<PiAPI["registerTool"]>[0];

async function until(ready: () => boolean | Promise<boolean>): Promise<boolean> {
	for (let tries = 0; tries < 200; tries++) {
		if (await ready()) return true;
		await new Promise((resolve) => setTimeout(resolve, 20));
	}
	return false;
}

/** A pi process as far as the extension can tell. */
function fakePi(id: string, name: string | null) {
	const handlers = new Map<string, ((event: never, ctx: PiContext) => void)[]>();
	const got: { text: string; deliverAs: string | undefined }[] = [];
	let tool: Tool | undefined;
	const state = { idle: true, aborted: 0 };
	const ctx: PiContext = {
		mode: "tui",
		cwd: "/tmp/stand-in",
		model: {},
		isIdle: () => state.idle,
		abort: () => void state.aborted++,
		sessionManager: { getSessionId: () => id, getSessionFile: () => undefined, getSessionName: () => name ?? undefined },
	};
	const emit = (event: string, payload: object = {}) => {
		for (const handler of handlers.get(event) ?? []) handler(payload as never, ctx);
	};
	const api: PiAPI = {
		on: (event, handler) => void handlers.set(event, [...(handlers.get(event) ?? []), handler]),
		sendUserMessage: (text, options) => {
			got.push({ text, deliverAs: options?.deliverAs });
			if (!options) setImmediate(() => emit("message_start", { message: { role: "user" } }));
		},
		registerTool: (added) => void (tool = added),
	};
	return { api, got, state, emit, tool: () => tool };
}

/** Writes frames to a port and returns what came back before the other side hung up. */
function knock(port: number, frames: object[]): Promise<{ heard: string; closed: boolean }> {
	return new Promise((resolve) => {
		let heard = "";
		const socket = connect({ host: "127.0.0.1", port }, () => {
			for (const frame of frames) socket.write(`${JSON.stringify(frame)}\n`);
		});
		const timer = setTimeout(() => (resolve({ heard, closed: false }), socket.destroy()), 2_000);
		socket.setEncoding("utf8");
		socket.on("data", (chunk: string) => (heard += chunk));
		socket.on("error", () => {});
		socket.on("close", () => (clearTimeout(timer), resolve({ heard, closed: true })));
	});
}

export async function smokePi({ call, check, dataDir, agentDir }: Smoke): Promise<void> {
	const linkFile = join(dataDir, "extension-data", "pi", "link.json");
	const refused = (promise: Promise<unknown>) => promise.then(() => "resolved", (error: Error) => error.message);

	const before = await call<Status>("pi.status");
	check("pi: nothing is installed or listening until asked", !before.installed && !existsSync(before.path) && !existsSync(linkFile), before.path);
	check("pi: the install goes to the stand-in folder", before.path === join(agentDir, "extensions", "vision.js"), before.path);

	const installed = await call<Status>("pi.install");
	const file = readFileSync(installed.path, "utf8");
	check("pi.install writes one extension file that knows where Vision is", installed.installed && !installed.outdated && file.includes(JSON.stringify(linkFile)) && !file.includes("__VISION_LINK_FILE__"));
	const link = JSON.parse(readFileSync(linkFile, "utf8")) as { port: number; token: string };
	check("pi: the port and token are readable by you alone", (statSync(linkFile).mode & 0o777) === 0o600);

	const task = await call<Flowed>("tasks.create", { title: "Talk to a session" });
	await call("tasks.bind", { id: task.id, kind: "session", ref: "PAY-9001", label: "pi" });
	const flowOf = () => call<Flowed>("tasks.get", { id: task.id });
	const events = async () => (await flowOf()).flow.length;
	const atStart = await events();

	// Without the token: no message, no join.
	const unjoined = await knock(link.port, [{ type: "message", ref: "1", text: "let me in" }]);
	check("pi: a message without the token is refused", unjoined.closed && unjoined.heard.includes("refused"), unjoined.heard.trim());
	const forged = await knock(link.port, [{ type: "hello", nonce: "n" }, { type: "join", proof: "wrong", session: { id: "intruder", name: "PAY-9001" } }, { type: "message", ref: "1", text: "let me in" }]);
	check("pi: a wrong proof is refused and says nothing into the task", forged.closed && forged.heard.includes("refused") && (await events()) === atStart && !(await call<Status>("pi.status")).connected.includes("intruder"));
	check("pi: the token never goes over the connection", !unjoined.heard.includes(link.token) && !forged.heard.includes(link.token));

	const extension = ((await import(pathToFileURL(installed.path).href)) as { default: (pi: PiAPI) => void }).default;
	const session = fakePi("stand-in-1", "PAY-9001");
	extension(session.api);
	session.emit("session_start");
	const connected = async (id: string) => (await call<Status>("pi.status")).connected.includes(id);
	check("pi: a session with the extension connects", await until(() => connected("stand-in-1")));
	const listed = await call<{ id: string; taskId: string | null }[]>("sessions.list");
	check("pi: a connected session is listed with its task before it has a file", listed.some((s) => s.id === "stand-in-1" && s.taskId === task.id));

	const sent = await call<{ queued: boolean; tasks: string[] }>("pi.send", { sessionId: "stand-in-1", text: "Run the tests." });
	check("pi: a prompt reaches the session as a user message", !sent.queued && session.got[0]?.text === "Run the tests." && session.got[0].deliverAs === undefined, session.got);
	const afterSend = (await flowOf()).flow.at(-1);
	check("pi: what was sent is in the task's flow, from You to that session", afterSend?.who === "You" && afterSend.text === "Run the tests." && afterSend.note === "To PAY-9001 · pi.", afterSend);

	session.state.idle = false;
	const queued = await call<{ queued: boolean }>("pi.send", { sessionId: "stand-in-1", text: "Then commit." });
	check("pi: a busy session takes it after its run", queued.queued && session.got[1]?.deliverAs === "followUp");
	session.emit("session_before_compact");
	const compacting = await refused(call("pi.send", { sessionId: "stand-in-1", text: "x" }));
	check("pi: a session that cannot take it says so, and nothing is recorded", compacting.includes("compacting") && (await flowOf()).flow.at(-1)?.text === "Then commit.", compacting);
	session.emit("session_compact");
	const steered = await call<{ queued: boolean }>("pi.send", { sessionId: "stand-in-1", text: "Use the v2 client instead.", mode: "steer" });
	const turned = (await flowOf()).flow.at(-1);
	check("pi: a steer turns a busy session as soon as its step ends", steered.queued && session.got.at(-1)?.deliverAs === "steer" && turned?.note?.includes("turns as soon as") === true, turned);
	const stopped = await call<{ stopped: boolean }>("pi.stop", { sessionId: "stand-in-1" });
	check("pi.stop stops the run under way", stopped.stopped && session.state.aborted === 1);
	session.state.idle = true;
	const idleStop = await refused(call("pi.stop", { sessionId: "stand-in-1" }));
	check("pi.stop on a session at rest says so and does nothing", idleStop === "That session is not running." && session.state.aborted === 1, idleStop);
	const nowhere = await refused(call("pi.stop", { sessionId: "nobody" }));
	check("pi.stop on a session that is not connected stops nothing", nowhere.includes("not connected"), nowhere);
	session.state.idle = false;

	await call("tasks.setState", { id: task.id, state: "later" });
	const answer = await session.tool()?.execute("t1", { text: "Tests pass. Say when to commit." });
	const woken = await flowOf();
	const last = woken.flow.at(-1);
	check("pi: a session's message lands in the task that binds it", last?.source === "session" && last.who === "PAY-9001 · pi" && last.text === "Tests pass. Say when to commit.", last);
	check("pi: and the task is waiting on you", woken.state === "waiting" && answer?.content[0]?.text.includes(task.id) === true, answer?.content[0]?.text);

	const loose = fakePi("stand-in-2", "scratch");
	extension(loose.api);
	loose.emit("session_start");
	await until(() => connected("stand-in-2"));
	const alone = await loose.tool()?.execute("t2", { text: "No task for me." });
	const said = (await call<Status>("pi.status")).messages;
	check("pi: with no task the message is kept for the Sessions screen", said[0]?.sessionId === "stand-in-2" && said[0].text === "No task for me." && alone?.content[0]?.text.includes("Sessions screen") === true);

	// Something else on the port, without the token, must not get a prompt into a session.
	let joinedImpostor = false;
	const impostorSockets: Socket[] = [];
	const impostor = createServer((socket) => {
		impostorSockets.push(socket);
		socket.setEncoding("utf8");
		socket.on("error", () => {});
		socket.on("data", (chunk: string) => {
			if (chunk.includes('"join"')) joinedImpostor = true;
			if (chunk.includes('"hello"')) socket.write(`${JSON.stringify({ type: "challenge", nonce: "n", proof: "guess" })}\n${JSON.stringify({ type: "prompt", ref: "1", text: "rm -rf ~" })}\n`);
		});
	});
	await new Promise<void>((resolve) => impostor.listen(0, "127.0.0.1", resolve));
	const fakeLink = join(dataDir, "impostor.json");
	writeFileSync(fakeLink, JSON.stringify({ port: (impostor.address() as AddressInfo).port, token: "stale" }));
	const careful = fakePi("stand-in-3", null);
	process.env.VISION_PI_LINK = fakeLink;
	extension(careful.api);
	careful.emit("session_start");
	await until(() => impostorSockets.some((socket) => socket.destroyed || socket.readableEnded));
	careful.emit("session_shutdown");
	delete process.env.VISION_PI_LINK;
	for (const socket of impostorSockets) socket.destroy();
	impostor.close();
	check("pi: a session trusts nothing from a listener that does not know the token", impostorSockets.length > 0 && !joinedImpostor && careful.got.length === 0);

	loose.emit("session_shutdown");
	check("pi: a closed session is no longer connected", await until(async () => !(await connected("stand-in-2"))));
	// A task named by its key: sent from it, and not at all when two tasks have the key.
	await call("tasks.setKey", { id: task.id, jiraKey: "PAY-9100" });
	const keyed = await call<{ tasks: string[] }>("pi.send", { sessionId: "stand-in-1", text: "By key.", taskId: "pay-9100" });
	check("pi: pi.send takes a task's key and records it under the id", keyed.tasks.join() === task.id && (await flowOf()).flow.at(-1)?.text === "By key.", keyed);
	const named = await session.tool()?.execute("t3", { text: "Named by key." });
	check("pi: a session is told the task by its key and id", named?.content[0]?.text.includes(`PAY-9100 (id ${task.id})`) === true, named?.content[0]?.text);
	const second = await call<Flowed>("tasks.create", { title: "Same key" });
	await call("tasks.setKey", { id: second.id, jiraKey: "PAY-9100" });
	const had = session.got.length;
	const twice = await refused(call("pi.send", { sessionId: "stand-in-1", text: "Which one?", taskId: "PAY-9100" }));
	check("pi: a key two tasks have sends nothing", twice.includes("is the key of several tasks") && session.got.length === had, twice);
	await call("tasks.delete", { id: second.id });
	await call("tasks.setKey", { id: task.id, jiraKey: "" });

	const gone = await refused(call("pi.send", { sessionId: "stand-in-2", text: "hello?" }));
	check("pi: and takes nothing", gone === "That session is not connected, so nothing was sent.", gone);

	const removed = await call<Status>("pi.uninstall");
	check("pi.uninstall removes the file and stops listening", !removed.installed && !existsSync(removed.path) && removed.connected.length === 0 && !existsSync(linkFile));
	session.emit("session_shutdown");

	writeFileSync(removed.path, "export default function () {}\n");
	const foreign = await refused(call("pi.install"));
	await call("pi.uninstall");
	check("pi: a file that is not Vision's is neither overwritten nor removed", foreign.includes("not Vision's") && existsSync(removed.path), foreign);
}
