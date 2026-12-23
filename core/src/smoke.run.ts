/** A pi session's file read for the lead: its space, its last line, and its run with commands and changed files. */
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { parseSessionName } from "./extensions/sessions/pi.js";

interface Smoke {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
	dataDir: string;
	piSessionsDir: string;
}

interface Listed {
	id: string;
	space?: string | null;
	issue: string | null;
	role: string | null;
	lastLine?: string | null;
}

interface Run {
	steps: { kind: string; text: string; tool?: string }[];
	changes: { path: string; added: number; removed: number }[];
	terminal: { command: string; output: string; failed: boolean }[];
	truncated: boolean;
}

export async function smokeRun({ call, check, dataDir, piSessionsDir }: Smoke): Promise<void> {
	const named = (name: string) => JSON.stringify(parseSessionName(name));
	check("sessions: `<space> <key>` names any space", named("oncall pay-77") === JSON.stringify({ role: null, issue: "PAY-77", space: "oncall" }), named("oncall pay-77"));
	check("sessions: a bare key and `task <key>` are Task", parseSessionName("PAY-1").space === "task" && parseSessionName("task PAY-1").role === "task");
	check("sessions: review and qa keep their role", parseSessionName("review PAY-2").role === "review" && parseSessionName("qa PAY-3").role === "qa");
	check("sessions: a name that is not `<space> <key>` names nothing", parseSessionName("tidy the docs").space === null);

	const folder = join(piSessionsDir, "--work-pay--");
	mkdirSync(folder, { recursive: true });
	const at = (minute: number) => `2026-12-22T10:${String(minute).padStart(2, "0")}:00.000Z`;
	const lines = [
		{ type: "session", version: 3, id: "run-1", timestamp: at(0), cwd: "/work/pay" },
		{ type: "message", timestamp: at(1), message: { role: "user", content: [{ type: "text", text: "Checkout errors spiked. Find out why." }] } },
		{ type: "message", timestamp: at(2), message: { role: "assistant", content: [
			{ type: "text", text: "Looking at the logs first." },
			{ type: "toolCall", id: "c1", name: "bash", arguments: { command: "npm test" } },
		] } },
		{ type: "message", timestamp: at(3), message: { role: "toolResult", toolCallId: "c1", toolName: "bash", isError: true, content: [{ type: "text", text: "1 failing: rounding" }] } },
		{ type: "message", timestamp: at(4), message: { role: "assistant", content: [
			{ type: "toolCall", id: "c2", name: "edit", arguments: { path: "src/money.ts", oldText: "a\nb", newText: "a\nb\nc" } },
			{ type: "toolCall", id: "c3", name: "write", arguments: { path: "src/money.test.ts", content: "x\ny\n" } },
			{ type: "toolCall", id: "c4", name: "subagent", arguments: { task: "Check the other currencies" } },
		] } },
		{ type: "session_info", timestamp: at(5), name: "oncall PAY-77" },
		{ type: "message", timestamp: at(6), message: { role: "assistant", content: [{ type: "text", text: "Fixed the rounding.\nShall I commit?" }] } },
	];
	writeFileSync(join(folder, "run-1.jsonl"), `${lines.map((line) => JSON.stringify(line)).join("\n")}\n`);

	const listed = await call<Listed[]>("sessions.list");
	const mine = listed.find((session) => session.id === "run-1");
	check("sessions.list says the space and the last line", mine?.space === "oncall" && mine.issue === "PAY-77" && mine.lastLine === "Fixed the rounding. Shall I commit?", mine);

	const run = await call<Run>("sessions.run", { sessionId: "run-1" });
	check("sessions.run reads the steps in order", run.steps.map((step) => step.kind).join() === "you,agent,tool,error,tool,tool,subagent,agent", run.steps.map((step) => step.kind));
	check("sessions.run describes the tools", run.steps[2]?.text === "Ran npm test" && run.steps[4]?.text === "Edited src/money.ts (+3 −2)" && run.steps[6]?.text === "Check the other currencies", run.steps);
	check("sessions.run keeps the terminal with its output", run.terminal.length === 1 && run.terminal[0]?.command === "npm test" && run.terminal[0].failed && run.terminal[0].output === "1 failing: rounding", run.terminal);
	check("sessions.run counts the changed files", JSON.stringify(run.changes) === JSON.stringify([{ path: "src/money.ts", added: 3, removed: 2 }, { path: "src/money.test.ts", added: 2, removed: 0 }]), run.changes);
	const missing = await call("sessions.run", { sessionId: "nope" }).then(() => "resolved", (error: Error) => error.message);
	check("sessions.run on an unknown session says so", missing === "That session is not one Vision can read.", missing);

	const refusedWith = (promise: Promise<unknown>) => promise.then(() => "resolved", (error: Error) => error.message);
	const opened = await call<{ sessionId: string; name: string; command: string }>("sessions.start", { space: "qa", ref: "pay-3 ", brief: "Write the acceptance tests.", cwd: dataDir });
	const prompt = readFileSync(join(dataDir, "extension-data", "sessions", "runs", opened.sessionId, "prompt.txt"), "utf8");
	check("sessions.start opens a session named <space> <ref> with the brief", opened.name === "qa pay-3" && prompt === "Write the acceptance tests.", opened);
	check("sessions.start wants a real folder", (await refusedWith(call("sessions.start", { space: "qa", ref: "x", brief: "y", cwd: "relative" }))).includes("folder"));
	check("sessions.start wants a space id", (await refusedWith(call("sessions.start", { space: "Q A", ref: "x", brief: "y", cwd: dataDir }))).includes("space"));
	check("sessions.stop stops a session it started", (await call<{ stopped: boolean }>("sessions.stop", { sessionId: opened.sessionId })).stopped);
	check("sessions.stop leaves others alone", (await refusedWith(call("sessions.stop", { sessionId: "run-1" }))).includes("did not start"));

	const kept = await call<{ path: string }>("sessions.remember", { space: "oncall", session: "oncall PAY-77", text: "Read the payment logs\nbefore the tests." });
	const memory = readFileSync(kept.path, "utf8");
	check("sessions.remember keeps feedback in the space's memory file in the data folder", kept.path === join(dataDir, "memory", "oncall.md") && memory.endsWith("(oncall PAY-77): Read the payment logs before the tests.\n"), memory);
	const badSpace = await call("sessions.remember", { space: "../etc", text: "x" }).then(() => "resolved", (error: Error) => error.message);
	check("sessions.remember takes only a space's id", badSpace === "Pick the space this feedback is for.", badSpace);
}
