/**
 * What runs a piece's coding-agent session. pi today; opencode would be a second one. The stand-in does nothing but
 * wait to be told how it ended, so tests never start an agent.
 */
import { execFileSync, spawn } from "node:child_process";
import { accessSync, constants, existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, join } from "node:path";
import { shellEnv } from "./shell.js";

export interface Run {
	sessionId: string;
	/** The session's display name, which the task binds it by. */
	name: string;
	/** The piece's worktree. */
	cwd: string;
	prompt: string;
	/** A folder of this run's own, for its output. */
	dir: string;
	pid: number | null;
}

export type RunStatus = { running: true } | { running: false; ok: boolean; said: string };

export interface Runner {
	readonly tool: string;
	/** Why no session can be started, in a sentence, or null. */
	unavailable(): Promise<string | null>;
	start(run: Run): Promise<{ pid: number | null }>;
	status(run: Run): RunStatus;
	stop(run: Run): Promise<void>;
	/** What you would type to take the session over in a terminal. */
	command(run: Run): string;
}

/** Sessions and test commands reach local repositories only: nothing an agent writes can push over the network. */
export const NO_REMOTES = { GIT_ALLOW_PROTOCOL: "file" };

const quote = (text: string) => (/^[\w@%+=:,./-]+$/.test(text) ? text : `'${text.replaceAll("'", `'\\''`)}'`);
export const inFolder = (folder: string, command: string) => `cd ${quote(folder)} && ${command}`;

/** The end of a file, short enough to show. */
function tail(file: string, max = 2_000): string {
	try {
		const text = readFileSync(file, "utf8").trim();
		return text.length > max ? `…${text.slice(-max)}` : text;
	} catch {
		return "";
	}
}

function runnable(file: string): boolean {
	try {
		accessSync(file, constants.X_OK);
		return true;
	} catch {
		return false;
	}
}

function findPi(env: NodeJS.ProcessEnv): string | undefined {
	if (env.VISION_PI_BIN) return runnable(env.VISION_PI_BIN) ? env.VISION_PI_BIN : undefined;
	const folders = [...(env.PATH ?? "").split(delimiter), join(homedir(), ".pi", "agent", "bin"), "/opt/homebrew/bin", "/usr/local/bin"];
	return folders.filter(Boolean).map((folder) => join(folder, "pi")).find(runnable);
}

const MISSING = "pi was not found on this Mac. Install it, then start the piece again.";

/** True while the process we started for this run is still there, and is not some other one that got its number. */
function alive(run: Run): boolean {
	if (!run.pid) return false;
	try {
		return execFileSync("/bin/ps", ["-ww", "-o", "command=", "-p", String(run.pid)], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).includes(run.sessionId);
	} catch {
		return false;
	}
}

/**
 * pi in print mode: one run over the brief, then it exits. It is started in its own process group and writes how it
 * ended into a file, so it carries on if Vision quits and is still read correctly afterwards.
 */
export const piRunner: Runner = {
	tool: "pi",

	async unavailable() {
		return findPi(await shellEnv()) ? null : MISSING;
	},

	async start(run) {
		const env = { ...(await shellEnv()), ...NO_REMOTES };
		const bin = findPi(env);
		if (!bin) throw new Error(MISSING);
		const [out, err, exit] = ["out", "err", "exit"].map((name) => join(run.dir, name)) as [string, string, string];
		for (const file of [out, err, exit]) rmSync(file, { force: true });
		const script = 'out=$1 err=$2 exit=$3; shift 3; "$@" >"$out" 2>"$err"; echo $? >"$exit"';
		const child = spawn(
			"/bin/sh",
			["-c", script, "vision-piece", out, err, exit, bin, "-p", "--name", run.name, "--session-id", run.sessionId, "--", run.prompt],
			{ cwd: run.cwd, env, detached: true, stdio: "ignore" },
		);
		await new Promise<void>((resolve, reject) => {
			child.once("spawn", resolve);
			child.once("error", reject);
		});
		child.unref();
		return { pid: child.pid ?? null };
	},

	status(run) {
		const exit = join(run.dir, "exit");
		const code = () => (existsSync(exit) ? readFileSync(exit, "utf8").trim() : "");
		let ended = code();
		if (!ended) {
			if (alive(run)) return { running: true };
			// It may have written the file between the two looks.
			ended = code();
		}
		if (!ended) return { running: false, ok: false, said: "The session stopped before it finished." };
		const ok = ended === "0";
		return { running: false, ok, said: (ok ? "" : tail(join(run.dir, "err"))) || tail(join(run.dir, "out")) };
	},

	async stop(run) {
		const signal = (name: NodeJS.Signals) => {
			try {
				process.kill(-(run.pid as number), name);
			} catch {
				// Already gone.
			}
		};
		if (!alive(run)) return;
		signal("SIGTERM");
		for (let tries = 0; tries < 50 && alive(run); tries++) await new Promise((resolve) => setTimeout(resolve, 100));
		if (alive(run)) signal("SIGKILL");
	},

	command: (run) => inFolder(run.cwd, `pi --session ${run.sessionId}`),
};

/** For tests: "running" until someone writes `result.json` ({ ok, said }) into the run's folder. */
export const standInRunner: Runner = {
	tool: "stand-in",
	unavailable: async () => null,
	async start(run) {
		rmSync(join(run.dir, "result.json"), { force: true });
		writeFileSync(join(run.dir, "prompt.txt"), run.prompt);
		return { pid: null };
	},
	status(run) {
		try {
			const result = JSON.parse(readFileSync(join(run.dir, "result.json"), "utf8")) as { ok?: boolean; said?: string };
			return { running: false, ok: result.ok === true, said: result.said ?? "" };
		} catch {
			return { running: true };
		}
	},
	async stop() {},
	command: (run) => inFolder(run.cwd, `echo stand-in ${run.sessionId}`),
};
