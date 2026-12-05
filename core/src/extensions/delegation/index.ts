/**
 * Delegation: a task split into pieces, each run by its own coding-agent session in its own git worktree, brought back
 * by merging. See docs/delegation.md. Everything that starts, merges or removes happens in a method the app calls on
 * one press; on its own this only watches. Nothing here pushes or fetches.
 */
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { basename, isAbsolute, join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { clip, loadJson, message, param, saveJson } from "../shared.js";
import { inFolder, NO_REMOTES, piRunner, type Run, type Runner, standInRunner } from "./runner.js";
import { git, shellEnv } from "./shell.js";

const MAX_BRIEF = 20_000;
const MAX_OUTPUT = 4_000;
const TEST_LIMIT_MS = 30 * 60_000;

export interface Repo {
	path: string;
	base: string;
	/** Run in the base checkout after a merge. Empty for none. */
	test: string;
}

export type PieceState = "drafted" | "running" | "finished" | "failed" | "resolving" | "merged" | "discarded";

export interface TestRun {
	command: string;
	state: "running" | "passed" | "failed" | "stopped";
	output: string;
}

/** A piece as it is kept. `repo` and `base` are set at its start and stay, whatever the task names later. */
interface Piece {
	id: string;
	taskId: string;
	number: number;
	title: string;
	brief: string;
	state: PieceState;
	repo: string | null;
	base: string | null;
	branch: string | null;
	/** The commit the branch was cut from. */
	cutFrom: string | null;
	/** Null before the start and once removed. */
	worktree: string | null;
	sessionId: string | null;
	sessionName: string | null;
	pid: number | null;
	said: string;
	conflicts: string[];
	/** While resolving by hand: the commit being merged, and the state to go back to if the merge is abandoned. */
	merging: { tip: string; from: PieceState } | null;
	test: TestRun | null;
}

type Action = "start" | "merge" | "resolve" | "test" | "discard" | "remove" | "deleteBranch";

interface Kept {
	repos: Record<string, Repo>;
	pieces: Piece[];
}

const slug = (title: string) =>
	title
		.toLowerCase()
		.normalize("NFKD")
		.replace(/[^a-z0-9]+/g, "-")
		.slice(0, 32)
		.replace(/^-+|-+$/g, "") || "piece";

const real = (path: string) => {
	try {
		return realpathSync(path);
	} catch {
		return path;
	}
};

const short = (path: string) => (path.startsWith(`${homedir()}/`) ? `~${path.slice(homedir().length)}` : path);

export default function delegation(vision: VisionAPI): void {
	const runner: Runner = process.env.VISION_PIECE_RUNNER === "stand-in" ? standInRunner : piRunner;
	const file = join(vision.dataDir, "pieces.json");
	const kept = loadJson<Kept>(file, { repos: {}, pieces: [] });
	const tests = new Map<string, () => void>();
	// A test run does not outlive the core.
	for (const piece of kept.pieces) {
		if (piece.test?.state === "running") piece.test = { ...piece.test, state: "stopped", output: "Vision quit before the tests finished." };
	}
	vision.asks.replaceWake();

	const save = (taskId: string) => {
		saveJson(file, kept);
		vision.notify("delegation.changed", { taskId });
	};

	const find = (id: string): Piece => {
		const piece = kept.pieces.find((candidate) => candidate.id === id);
		if (!piece) throw new Error("That piece is gone.");
		return piece;
	};

	/** One thing at a time: two presses must never run git over each other. */
	let queue: Promise<unknown> = Promise.resolve();
	function inTurn<T>(work: () => Promise<T>): Promise<T> {
		const next = queue.then(work);
		queue = next.catch(() => {});
		return next;
	}

	const runOf = (piece: Piece): Run => {
		const dir = join(vision.dataDir, "runs", piece.sessionId ?? "none");
		return { sessionId: piece.sessionId ?? "", name: piece.sessionName ?? "", cwd: piece.worktree ?? "", prompt: "", dir, pid: piece.pid };
	};

	const askKey = (piece: Piece) => `piece:${piece.id}`;
	const testKey = (piece: Piece) => `tests:${piece.id}`;

	const flow = (piece: Piece, kind: string, text: string, note: string | null = null) =>
		vision.tasks.addEvent(piece.taskId, { kind, source: "you", who: "You", text, note });

	// --- Reading git ---

	/** The folder is the top of a repository, and nothing else: git would otherwise walk up into some parent's. */
	async function top(folder: string): Promise<string> {
		const found = await git(folder, "rev-parse", "--show-toplevel");
		if (!found.ok) throw new Error(`${short(folder)} is not a git repository.`);
		const root = real(found.out);
		if (root !== real(folder)) throw new Error(`${short(folder)} is inside the repository at ${short(root)}. Choose that folder if you mean it.`);
		return root;
	}

	const hasBranch = async (repo: string, branch: string) => (await git(repo, "show-ref", "--verify", "--quiet", `refs/heads/${branch}`)).ok;
	const dirty = async (folder: string) => {
		const status = await git(folder, "status", "--porcelain");
		if (!status.ok) throw new Error(`git could not read ${short(folder)}: ${clip(status.err, 200)}`);
		return status.out !== "";
	};
	const ahead = async (piece: Piece) => {
		const count = await git(piece.repo as string, "rev-list", "--count", `refs/heads/${piece.base}..refs/heads/${piece.branch}`, "--");
		return count.ok ? Number(count.out) : null;
	};
	const midMerge = async (repo: string) => (await git(repo, "rev-parse", "-q", "--verify", "MERGE_HEAD")).ok;

	// --- What the app shows ---

	function note(piece: Piece, repo: Repo | undefined, commits: number | null, clean: boolean | null, tip: string | null): string | null {
		const base = piece.base ?? repo?.base;
		switch (piece.state) {
			case "drafted":
				return repo ? `Waiting on you: Start adds a worktree from ${base} and runs ${runner.tool} on this brief. It runs commands without asking.` : "Choose a repository first.";
			case "running":
				return null;
			case "resolving":
				return `Waiting on you: resolve the conflicts in ${short(piece.repo as string)} and commit. To give up, run “git merge --abort” there.`;
			case "merged":
				if (piece.test?.state === "running") return "Merged. The tests are running.";
				if (piece.test?.state === "failed") return `The tests failed after the merge. The merge stays in ${base}.`;
				if (piece.test?.state === "stopped") return "Merged, but the tests did not finish. Run them again.";
				return piece.worktree ? "Merged. Remove the worktree when you no longer need it." : null;
			case "discarded":
				return tip ? `The branch ${piece.branch} is kept.` : null;
			default: {
				if (piece.conflicts.length > 0) {
					return "The merge hit conflicts and was undone. Fix the branch in its worktree and merge again, or resolve by hand.";
				}
				if (clean === false) return "Waiting on you: the worktree has uncommitted changes. Commit them there before merging, or discard the piece.";
				// Nothing ahead, yet the branch moved: you brought it in yourself.
				if (commits === 0 && tip && tip !== piece.cutFrom) return `Its commits are already in ${base}. Discard the piece to remove the worktree.`;
				if (!commits) {
					return piece.state === "failed"
						? "Waiting on you: the session stopped with an error. Start it again, or discard the piece."
						: "Waiting on you: the session ended without a commit. Look in the worktree, or discard the piece.";
				}
				const test = repo?.test && repo.path === piece.repo ? ` Merge then runs “${repo.test}”.` : "";
				return piece.state === "failed"
					? `Waiting on you: the session stopped with an error. Start it again, merge what it committed, or discard it.${test}`
					: `Waiting on you: merge it into ${base}, or discard it.${test}`;
			}
		}
	}

	async function show(piece: Piece) {
		const repo = kept.repos[piece.taskId];
		const started = piece.repo !== null && piece.branch !== null;
		const found = started ? await git(piece.repo as string, "rev-parse", "--verify", "-q", `refs/heads/${piece.branch}`) : null;
		const tip = found?.ok ? found.out : null;
		const branchKept = tip !== null;
		const commits = branchKept ? await ahead(piece) : null;
		let clean: boolean | null = null;
		if (piece.worktree && existsSync(piece.worktree)) clean = !(await dirty(piece.worktree).catch(() => true));
		const canTest = piece.state === "merged" && !!repo?.test && repo.path === piece.repo && piece.test?.state !== "running";
		const canMerge = (piece.state === "finished" || piece.state === "failed") && !!commits && clean === true;
		const actions: Action[] = [];
		if (piece.state === "drafted" ? !!repo : piece.state === "failed") actions.push("start");
		if (canMerge) actions.push("merge");
		if (canMerge && piece.conflicts.length > 0) actions.push("resolve");
		if (canTest) actions.push("test");
		if (["drafted", "running", "finished", "failed"].includes(piece.state)) actions.push("discard");
		if (piece.state === "merged" && piece.worktree) actions.push("remove");
		if ((piece.state === "discarded" || (piece.state === "merged" && !piece.worktree)) && branchKept) actions.push("deleteBranch");
		return {
			id: piece.id,
			number: piece.number,
			title: piece.title,
			brief: piece.brief,
			state: piece.state,
			base: piece.base,
			branch: piece.branch,
			worktree: piece.worktree,
			session: piece.sessionName,
			ahead: piece.state === "merged" || piece.state === "discarded" ? null : commits,
			clean,
			said: piece.said,
			conflicts: piece.conflicts,
			test: piece.test,
			command: piece.worktree && piece.sessionId && piece.state !== "running" ? runner.command(runOf(piece)) : null,
			note: note(piece, repo, commits, clean, tip),
			actions,
		};
	}

	async function view(taskId: string) {
		const mine = kept.pieces.filter((piece) => piece.taskId === taskId);
		return { repo: kept.repos[taskId] ?? null, pieces: await Promise.all(mine.map(show)) };
	}

	// --- Starting ---

	const prompt = (piece: Piece, taskTitle: string) =>
		[
			"You are working on one piece of a larger task, in a git worktree of your own.",
			`Worktree: ${piece.worktree}`,
			`Branch: ${piece.branch}, cut from ${piece.base}.`,
			"",
			"Rules:",
			"- Work only in this worktree.",
			"- Commit your work on this branch before you finish. Only commits are merged.",
			"- Do not push, do not merge, and do not send anything to GitLab, Slack, Jira or any other service.",
			"- When you are done, say briefly what you changed and what you did not check.",
			"",
			`The task: ${taskTitle}`,
			`Your piece: ${piece.title}`,
			"",
			piece.brief,
		].join("\n");

	async function addWorktree(piece: Piece): Promise<void> {
		const repo = kept.repos[piece.taskId];
		if (!repo) throw new Error("Choose a repository for this task first.");
		await top(repo.path);
		if (!(await hasBranch(repo.path, repo.base))) throw new Error(`There is no branch “${repo.base}” in ${short(repo.path)}.`);
		const stem = `${piece.taskId.toLowerCase()}-${piece.number}-${slug(piece.title)}`;
		const folder = join(vision.dataDir, "worktrees");
		mkdirSync(folder, { recursive: true });
		let name = stem;
		for (let n = 2; (await hasBranch(repo.path, `vision/${name}`)) || existsSync(join(folder, `${basename(repo.path)}-${name}`)); n++) name = `${stem}-${n}`;
		const worktree = join(real(folder), `${basename(repo.path)}-${name}`);
		const added = await git(repo.path, "worktree", "add", "--no-track", "-b", `vision/${name}`, worktree, `refs/heads/${repo.base}`);
		if (!added.ok) throw new Error(`git could not add the worktree: ${clip(added.err, 300)}`);
		const cutFrom = (await git(worktree, "rev-parse", "HEAD")).out;
		Object.assign(piece, { repo: repo.path, base: repo.base, branch: `vision/${name}`, cutFrom, worktree });
	}

	async function start(piece: Piece): Promise<void> {
		if (piece.state !== "drafted" && piece.state !== "failed") throw new Error("That piece is not waiting to be started.");
		const task = vision.tasks.get(piece.taskId);
		if (!task) throw new Error("That task is gone.");
		const missing = await runner.unavailable();
		if (missing) throw new Error(missing);
		if (!piece.worktree) await addWorktree(piece);
		else if (!existsSync(piece.worktree)) throw new Error(`The worktree is gone: ${short(piece.worktree)}. Discard the piece.`);
		piece.sessionId ??= randomUUID();
		// Never just a task id or issue key, which the session list would read as the task's own session.
		piece.sessionName = `${piece.taskId} piece ${piece.number}: ${clip(piece.title, 60)}`;
		const run = { ...runOf(piece), prompt: prompt(piece, task.title) };
		mkdirSync(run.dir, { recursive: true, mode: 0o700 });
		try {
			piece.pid = (await runner.start(run)).pid;
		} catch (error) {
			piece.state = "failed";
			piece.said = message(error);
			save(piece.taskId);
			throw error;
		}
		Object.assign(piece, { state: "running", said: "", conflicts: [] });
		save(piece.taskId);
		vision.asks.settle(piece.taskId, askKey(piece));
		vision.tasks.bind(piece.taskId, { kind: "session", ref: piece.sessionName, label: runner.tool });
		flow(piece, "Piece", `Started “${piece.title}”.`, `On ${piece.branch}, from ${piece.base}.`);
	}

	// --- Watching ---

	function ended(piece: Piece, ok: boolean, said: string): void {
		Object.assign(piece, { state: ok ? "finished" : "failed", said, pid: null });
		save(piece.taskId);
		const how = ok ? "finished" : "stopped with an error";
		vision.tasks.addEvent(
			piece.taskId,
			{ kind: "Piece", source: "session", who: `${piece.sessionName} · ${runner.tool}`, text: `“${piece.title}” ${how}.`, note: said ? clip(said, 200) : null },
			{ wake: true },
		);
		vision.asks.open(piece.taskId, {
			key: askKey(piece),
			mark: randomUUID(),
			source: "session",
			text: ok ? `Piece “${piece.title}” finished: merge it or discard it.` : `Piece “${piece.title}” stopped with an error: start it again or discard it.`,
		});
	}

	let looking = false;
	async function watch(): Promise<void> {
		for (const piece of kept.pieces) {
			if (piece.state === "running") {
				const status = runner.status(runOf(piece));
				if (!status.running) ended(piece, status.ok, status.said);
			} else if (piece.state === "resolving" && piece.merging) {
				const repo = piece.repo as string;
				if ((await git(repo, "merge-base", "--is-ancestor", piece.merging.tip, `refs/heads/${piece.base}`)).ok) {
					// You committed it. The tests wait for your press: this was not Vision's merge.
					merged(piece, false);
				} else if (existsSync(repo) && !(await midMerge(repo))) {
					Object.assign(piece, { state: piece.merging.from, merging: null });
					save(piece.taskId);
				}
			}
		}
	}
	const timer = setInterval(() => {
		if (looking) return;
		looking = true;
		void inTurn(watch)
			.catch((error) => vision.log("watching pieces failed:", message(error)))
			.finally(() => (looking = false));
	}, Number(process.env.VISION_PIECES_POLL_MS) || 2_000);
	timer.unref();

	// --- Merging and testing ---

	/** The base checkout is where it should be and has nothing of yours that a merge or a test could mix with. */
	async function onBase(piece: Piece): Promise<string> {
		const repo = piece.repo as string;
		await top(repo);
		const head = await git(repo, "symbolic-ref", "--quiet", "--short", "HEAD");
		if (head.out !== piece.base) throw new Error(`Check out ${piece.base} in ${short(repo)} first. It is on ${head.ok ? head.out : "no branch"}.`);
		if (tests.has(repo)) throw new Error("Tests are still running in this repository. Try again when they end.");
		return repo;
	}

	async function merge(piece: Piece, byHand: boolean): Promise<void> {
		if (piece.state !== "finished" && piece.state !== "failed") throw new Error("Only a piece whose session has ended can be merged.");
		const repo = await onBase(piece);
		if (await midMerge(repo)) throw new Error(`${short(repo)} is in the middle of a merge. Finish or abort it first.`);
		if (await dirty(repo)) throw new Error(`${short(repo)} has uncommitted changes. Commit them or put them away, then merge.`);
		if (!piece.worktree || !existsSync(piece.worktree)) throw new Error("The piece's worktree is gone, so Vision cannot tell it is complete.");
		if (await dirty(piece.worktree)) throw new Error("The piece's worktree has uncommitted changes, which a merge would leave behind. Commit them there first.");
		if (!(await ahead(piece))) throw new Error("The piece has no commits to merge.");
		const tip = (await git(repo, "rev-parse", `refs/heads/${piece.branch}`)).out;
		const done = await git(repo, "merge", "--no-ff", "--no-edit", "-m", `Merge piece: ${piece.title}`, `refs/heads/${piece.branch}`);
		if (done.ok) return merged(piece, true);

		const unmerged = await git(repo, "diff", "--name-only", "--diff-filter=U", "-z");
		const files = unmerged.out.split("\0").filter(Boolean);
		if (files.length > 0 && byHand) {
			Object.assign(piece, { merging: { tip, from: piece.state }, state: "resolving", conflicts: files });
			save(piece.taskId);
			flow(piece, "Merge", `Merging “${piece.title}” by hand.`, `Conflicts in ${files.length} file${files.length === 1 ? "" : "s"}.`);
			return;
		}
		// Leave your checkout as it was.
		if (await midMerge(repo)) {
			const aborted = await git(repo, "merge", "--abort");
			if (!aborted.ok) throw new Error(`The merge failed and could not be undone. Look at ${short(repo)}: ${clip(aborted.err, 200)}`);
		}
		if (files.length === 0) throw new Error(`git could not merge: ${clip(done.err, 300)}`);
		piece.conflicts = files;
		save(piece.taskId);
	}

	function merged(piece: Piece, test: boolean): void {
		Object.assign(piece, { state: "merged", conflicts: [], merging: null });
		save(piece.taskId);
		vision.asks.settle(piece.taskId, askKey(piece));
		flow(piece, "Merge", `Merged “${piece.title}” into ${piece.base}.`, "Not pushed.");
		const repo = kept.repos[piece.taskId];
		if (test && repo?.test && repo.path === piece.repo) void runTests(piece, repo.test);
	}

	async function runTests(piece: Piece, command: string): Promise<void> {
		const repo = piece.repo as string;
		// Held before the first wait, so nothing else merges into a checkout about to be tested.
		let stop = () => {};
		tests.set(repo, () => stop());
		piece.test = { command, state: "running", output: "" };
		save(piece.taskId);
		const env = { ...(await shellEnv()), ...NO_REMOTES };
		let output = "";
		const keep = (chunk: Buffer) => {
			output = (output + chunk.toString("utf8")).slice(-MAX_OUTPUT);
		};
		const child = spawn("/bin/sh", ["-c", command], { cwd: repo, env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
		stop = () => {
			try {
				if (child.pid) process.kill(-child.pid, "SIGKILL");
			} catch {
				// Already gone.
			}
		};
		child.stdout.on("data", keep);
		child.stderr.on("data", keep);
		const limit = setTimeout(() => {
			keep(Buffer.from("\nVision stopped the tests after 30 minutes."));
			stop();
		}, TEST_LIMIT_MS);
		const passed = await new Promise<boolean>((resolve) => {
			child.on("error", (error) => {
				keep(Buffer.from(message(error)));
				resolve(false);
			});
			child.on("close", (code) => resolve(code === 0));
		});
		clearTimeout(limit);
		tests.delete(repo);
		// Discarding or deleting meanwhile leaves nothing to report on.
		if (!kept.pieces.includes(piece)) return;
		piece.test = { command, state: passed ? "passed" : "failed", output: output.trim() };
		save(piece.taskId);
		vision.tasks.addEvent(
			piece.taskId,
			{ kind: "Tests", source: "vision", who: "Vision", text: `Tests ${passed ? "passed" : "failed"} after merging “${piece.title}”.`, note: passed ? null : "The merge stays." },
			passed ? {} : { wake: true },
		);
		if (passed) {
			vision.asks.settle(piece.taskId, testKey(piece));
		} else {
			vision.asks.open(piece.taskId, { key: testKey(piece), mark: randomUUID(), source: "vision", text: `Tests failed after merging “${piece.title}”. The merge stays: fix it or revert it.` });
		}
	}

	// --- Discarding ---

	async function discard(piece: Piece, deleteBranch: boolean, loseChanges: boolean): Promise<void> {
		if (piece.state === "resolving") throw new Error("Finish or abort the merge first.");
		if (piece.state === "running" && !loseChanges) throw new Error("Its session is still running. Confirm that you want to stop it.");
		const worktree = piece.worktree;
		if (worktree && existsSync(worktree) && !loseChanges && (await dirty(worktree))) {
			throw new Error("The worktree has uncommitted changes that would be lost.");
		}
		if (piece.state === "running") {
			await runner.stop(runOf(piece));
			piece.pid = null;
			piece.state = "failed";
		}
		if (worktree) {
			const removed = await git(piece.repo as string, "worktree", "remove", ...(loseChanges ? ["--force"] : []), worktree);
			if (!removed.ok && existsSync(worktree)) throw new Error(`git could not remove the worktree: ${clip(removed.err, 300)}`);
			piece.worktree = null;
		}
		if (deleteBranch && piece.branch && (await hasBranch(piece.repo as string, piece.branch))) {
			const deleted = await git(piece.repo as string, "branch", "-D", piece.branch);
			if (!deleted.ok) throw new Error(`git could not delete the branch: ${clip(deleted.err, 300)}`);
		}
		const wasMerged = piece.state === "merged";
		if (!wasMerged) Object.assign(piece, { state: "discarded", conflicts: [] });
		save(piece.taskId);
		vision.asks.settle(piece.taskId, askKey(piece));
		if (!wasMerged) {
			vision.asks.settle(piece.taskId, testKey(piece));
			// A merged piece's session stays bound as the record of who did the work.
			if (piece.sessionName) vision.tasks.unbind(piece.taskId, "session", piece.sessionName);
			flow(piece, "Piece", `Discarded “${piece.title}”.`, deleteBranch || !piece.branch ? null : `The branch ${piece.branch} is kept.`);
		}
	}

	// --- The app's methods ---

	const task = (params: Record<string, unknown>) => {
		const typed = param(params, "taskId");
		const found = vision.tasks.find(typed);
		if (!found) throw new Error(`No task ${typed}.`);
		// Pieces are kept under the stored id, whatever the task was called by.
		return found.id;
	};

	vision.registerMethod("delegation.get", (p) => view(task(p)));

	vision.registerMethod("delegation.setRepo", (p) =>
		inTurn(async () => {
			const taskId = task(p);
			const typed = param(p, "path").replace(/^~(?=\/|$)/, homedir());
			if (!isAbsolute(typed) || !existsSync(typed)) throw new Error("Give the full path of a folder on this Mac.");
			const path = await top(typed);
			const base = param(p, "base") || (await git(path, "symbolic-ref", "--quiet", "--short", "HEAD")).out;
			if (!base || !(await hasBranch(path, base))) throw new Error(base ? `There is no branch “${base}” in ${short(path)}.` : "Name the base branch.");
			kept.repos[taskId] = { path, base, test: param(p, "test") };
			save(taskId);
			return view(taskId);
		}),
	);

	vision.registerMethod("delegation.add", (p) =>
		inTurn(async () => {
			const taskId = task(p);
			const title = clip(param(p, "title"), 120);
			const brief = param(p, "brief");
			if (!title || !brief) throw new Error("A piece needs a title and a brief.");
			if (brief.length > MAX_BRIEF) throw new Error("The brief is too long. Keep it under 20,000 characters.");
			const number = 1 + Math.max(0, ...kept.pieces.filter((piece) => piece.taskId === taskId).map((piece) => piece.number));
			kept.pieces.push({
				id: `${taskId}.${number}`,
				taskId,
				number,
				title,
				brief,
				state: "drafted",
				repo: null,
				base: null,
				branch: null,
				cutFrom: null,
				worktree: null,
				sessionId: null,
				sessionName: null,
				pid: null,
				said: "",
				conflicts: [],
				merging: null,
				test: null,
			});
			save(taskId);
			return view(taskId);
		}),
	);

	/** A press on one piece: do it, then answer with the task's pieces as they now are. */
	const press = (name: string, work: (piece: Piece, params: Record<string, unknown>) => Promise<void>) =>
		vision.registerMethod(`delegation.${name}`, (p) =>
			inTurn(async () => {
				const piece = find(param(p, "id"));
				await work(piece, p);
				return view(piece.taskId);
			}),
		);

	press("start", (piece) => start(piece));
	press("merge", (piece, p) => merge(piece, p.byHand === true));
	press("discard", (piece, p) => discard(piece, p.deleteBranch === true, p.loseChanges === true));
	press("test", async (piece) => {
		const repo = kept.repos[piece.taskId];
		if (piece.state !== "merged" || !repo?.test || repo.path !== piece.repo) throw new Error("There is no test command to run for this piece.");
		await onBase(piece);
		void runTests(piece, repo.test);
	});

	vision.on("task.deleted", ({ id }) =>
		inTurn(async () => {
			const mine = kept.pieces.filter((piece) => piece.taskId === id);
			// Nobody would be watching them. Their worktrees and branches stay: removing those takes your press.
			for (const piece of mine) if (piece.state === "running") await runner.stop(runOf(piece));
			for (const piece of mine) if (piece.worktree) vision.log("left a worktree of a deleted task:", inFolder(piece.worktree, "git status"));
			kept.pieces = kept.pieces.filter((piece) => piece.taskId !== id);
			delete kept.repos[id];
			saveJson(file, kept);
		}),
	);

	vision.on("shutdown", () => {
		clearInterval(timer);
		for (const stop of tests.values()) stop();
	});
}
