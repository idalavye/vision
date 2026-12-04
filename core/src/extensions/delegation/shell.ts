/** The environment your own terminal has, and git run in it. */
import { execFile } from "node:child_process";

const MARK = "\0VISION_ENV\0";
// Variables that would point git at some other repository than the folder it is run in.
const REDIRECTS = ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_NAMESPACE"];

let cached: Promise<NodeJS.ProcessEnv> | undefined;

/**
 * An app opened from the Dock has hardly any PATH and none of what your shell sets, so pi, your hooks and your tests
 * would not run as they do in a terminal. Asked of a login shell once. Never logged: it can hold keys.
 * `VISION_SHELL_ENV=off` takes the core's own environment instead (tests).
 */
export function shellEnv(): Promise<NodeJS.ProcessEnv> {
	cached ??= new Promise<NodeJS.ProcessEnv>((resolve) => {
		const own = clean({ ...process.env });
		if (process.env.VISION_SHELL_ENV === "off") return resolve(own);
		const child = execFile(
			process.env.SHELL || "/bin/zsh",
			["-ilc", `printf '\\0VISION_ENV\\0'; /usr/bin/env -0`],
			{ timeout: 10_000, maxBuffer: 4_194_304 },
			(_error, stdout) => {
				const at = stdout.indexOf(MARK);
				if (at === -1) return resolve(own);
				const found: NodeJS.ProcessEnv = {};
				for (const pair of stdout.slice(at + MARK.length).split("\0")) {
					const eq = pair.indexOf("=");
					if (eq > 0) found[pair.slice(0, eq)] = pair.slice(eq + 1);
				}
				resolve(clean({ ...own, ...found }));
			},
		);
		child.stdin?.end();
	});
	return cached;
}

function clean(env: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
	for (const name of REDIRECTS) delete env[name];
	return env;
}

export interface GitResult {
	ok: boolean;
	out: string;
	err: string;
}

/** Runs git in one folder. Never throws for a git failure; the caller decides what it means. */
export async function git(folder: string, ...args: string[]): Promise<GitResult> {
	// Looking at a worktree must not take its index lock while the session there is committing.
	const env = { ...(await shellEnv()), GIT_OPTIONAL_LOCKS: "0", GIT_TERMINAL_PROMPT: "0", GIT_EDITOR: "true", GIT_MERGE_AUTOEDIT: "no" };
	return new Promise((resolve) => {
		execFile("git", ["-C", folder, ...args], { env, maxBuffer: 16_777_216, timeout: 120_000 }, (error, stdout, stderr) => {
			resolve({ ok: !error, out: stdout.replace(/\n$/, ""), err: (stderr || stdout || error?.message || "").trim() });
		});
	});
}
