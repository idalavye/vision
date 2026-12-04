/**
 * A task in pieces, against throwaway repositories in the temp data folder. The core runs the stand-in runner, so no
 * agent starts: this file does the piece's "work" itself and then says how the session ended. The real pi runner is
 * driven separately with a shell script in pi's place.
 */
import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { piRunner, type Run } from "./extensions/delegation/runner.js";

interface Smoke {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
	dataDir: string;
}

interface Piece {
	id: string;
	state: string;
	branch: string | null;
	worktree: string | null;
	session: string | null;
	ahead: number | null;
	clean: boolean | null;
	said: string;
	conflicts: string[];
	test: { state: string; output: string } | null;
	command: string | null;
	note: string | null;
	actions: string[];
}
interface View {
	repo: { path: string; base: string; test: string } | null;
	pieces: Piece[];
}
interface Task {
	state: string;
	bindings: { kind: string; ref: string }[];
	asks: { text: string }[];
	flow: { kind: string; text: string }[];
}

async function until(ready: () => boolean | Promise<boolean>): Promise<boolean> {
	for (let tries = 0; tries < 300; tries++) {
		if (await ready()) return true;
		await new Promise((resolve) => setTimeout(resolve, 20));
	}
	return false;
}

const git = (folder: string, ...args: string[]) =>
	execFileSync("git", ["-C", folder, ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], env: { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1" } }).trim();

function commit(folder: string, file: string, text: string): void {
	writeFileSync(join(folder, file), text);
	git(folder, "add", file);
	git(folder, "commit", "-m", `Write ${file}`);
}

export async function smokeDelegation({ call, check, dataDir }: Smoke): Promise<void> {
	const root = join(dataDir, "delegation-repos");
	const repo = join(root, "shop");
	const remote = join(root, "remote.git");
	mkdirSync(repo, { recursive: true });
	git(root, "init", "--bare", "-b", "main", remote);
	git(repo, "init", "-b", "main");
	git(repo, "config", "user.name", "Smoke");
	git(repo, "config", "user.email", "smoke@example.invalid");
	commit(repo, "a.txt", "one\n");
	git(repo, "remote", "add", "origin", remote);
	git(repo, "push", "-q", "origin", "main");
	const pushed = git(remote, "show-ref");
	mkdirSync(join(repo, "sub"));
	mkdirSync(join(root, "plain"));

	const task = await call<{ id: string }>("tasks.create", { title: "Split this up" });
	const taskId = task.id;
	const refused = (method: string, params: Record<string, unknown>) =>
		call(method, params).then(
			() => "accepted",
			(error: Error) => error.message,
		);
	const view = () => call<View>("delegation.get", { taskId });
	const piece = async (n: number) => (await view()).pieces[n - 1] as Piece;
	const full = () => call<Task>("tasks.get", { id: taskId });
	const head = () => git(repo, "rev-parse", "HEAD");
	const add = (title: string, brief = `Do ${title}.`) => call<View>("delegation.add", { taskId, title, brief });
	const setRepo = (test = "") => call<View>("delegation.setRepo", { taskId, path: repo, base: "main", test });
	const press = (name: string, n: number, more: Record<string, unknown> = {}) => call<View>(`delegation.${name}`, { id: `${taskId}.${n}`, ...more });

	/** Plays the agent: how its session ended, written where the stand-in runner looks. */
	const end = async (n: number, ok = true) => {
		const kept = JSON.parse(readFileSync(join(dataDir, "extension-data", "delegation", "pieces.json"), "utf8")) as { pieces: { id: string; sessionId: string }[] };
		const session = kept.pieces.find((p) => p.id === `${taskId}.${n}`)?.sessionId as string;
		const folder = join(dataDir, "extension-data", "delegation", "runs", session);
		writeFileSync(join(folder, "result.json"), JSON.stringify({ ok, said: ok ? "Done. Tests not run." : "It broke." }));
		await until(async () => (await piece(n)).state !== "running");
		return readFileSync(join(folder, "prompt.txt"), "utf8");
	};

	const notRepo = await refused("delegation.setRepo", { taskId, path: join(root, "plain") });
	check("a folder that is not a repository is refused", notRepo.includes("is not a git repository"), notRepo);
	const inside = await refused("delegation.setRepo", { taskId, path: join(repo, "sub") });
	check("a folder inside a repository is not taken for it", inside.includes("is inside the repository"), inside);
	const noBranch = await refused("delegation.setRepo", { taskId, path: repo, base: "nope" });
	check("an unknown base branch is refused", noBranch.includes("no branch"), noBranch);

	const early = await add("Greet", "Add greet.txt saying hello.");
	check("a piece without a repository only waits for one", early.pieces[0]?.actions.join() === "discard" && early.pieces[0]?.note === "Choose a repository first.", early.pieces[0]?.note);
	const named = await setRepo("test -f greet.txt && echo tests-ran");
	check("the task names its repository, and the piece can start", named.repo?.base === "main" && named.pieces[0]?.actions.includes("start") === true);
	check("a drafted piece has put nothing on disk", named.pieces[0]?.worktree === null && git(repo, "branch", "--list", "vision/*") === "");

	const started = (await press("start", 1)).pieces[0] as Piece;
	check(
		"Start adds a worktree on a new branch from the base",
		started.state === "running" && started.branch === `vision/${taskId.toLowerCase()}-1-greet` && existsSync(join(started.worktree as string, "a.txt")),
		`${started.state} ${started.branch}`,
	);
	check("the session is bound to the task by name", (await full()).bindings.some((b) => b.kind === "session" && b.ref === started.session), started.session);
	check("starting twice is refused", (await refused("delegation.start", { id: `${taskId}.1` })).includes("not waiting to be started"));
	check("a running piece cannot be discarded without a confirmation", (await refused("delegation.discard", { id: `${taskId}.1` })).includes("still running"));

	commit(started.worktree as string, "greet.txt", "hello\n");
	const prompt = await end(1);
	check("the session was given the brief and told not to push", prompt.includes("Add greet.txt saying hello.") && prompt.includes("Do not push"));
	const finished = await piece(1);
	check("a finished piece reports its commits and a clean worktree", finished.state === "finished" && finished.ahead === 1 && finished.clean === true && finished.actions.includes("merge"), `${finished.state} ${finished.ahead} ${finished.clean}`);
	check("it says what the session said and how to take it over", finished.said.includes("Tests not run") && finished.command?.startsWith("cd ") === true, finished.command);
	const asked = await full();
	check("the task waits on you for the finished piece", asked.state === "waiting" && asked.asks.some((a) => a.text.includes("Greet")), asked.asks.map((a) => a.text));

	const before = head();
	writeFileSync(join(repo, "scratch.txt"), "mine\n");
	const dirtyBase = await refused("delegation.merge", { id: `${taskId}.1` });
	check("a merge is refused while the base checkout has uncommitted changes", dirtyBase.includes("uncommitted changes") && head() === before, dirtyBase);
	execFileSync("rm", [join(repo, "scratch.txt")]);
	git(repo, "checkout", "-q", "-b", "elsewhere");
	const wrongBranch = await refused("delegation.merge", { id: `${taskId}.1` });
	check("and while it is on another branch", wrongBranch.includes("Check out main"), wrongBranch);
	git(repo, "checkout", "-q", "main");
	writeFileSync(join(started.worktree as string, "left.txt"), "not committed\n");
	const dirtyPiece = await refused("delegation.merge", { id: `${taskId}.1` });
	check("and while the piece has uncommitted work", dirtyPiece.includes("leave behind") && head() === before, dirtyPiece);
	execFileSync("rm", [join(started.worktree as string, "left.txt")]);

	await press("merge", 1);
	await until(async () => (await piece(1)).test?.state !== "running");
	const merged = await piece(1);
	check("Merge brings it into the base with a merge commit", merged.state === "merged" && git(repo, "rev-list", "--parents", "-n1", "HEAD").split(" ").length === 3 && existsSync(join(repo, "greet.txt")), git(repo, "log", "-1", "--format=%s"));
	check("the test command ran in the base checkout and passed", merged.test?.state === "passed" && merged.test.output === "tests-ran", merged.test);
	check("a passing merge asks nothing more", !(await full()).asks.some((a) => a.text.includes("Greet")));
	check("the merged worktree stays until you remove it", existsSync(started.worktree as string) && merged.actions.includes("remove"), merged.actions);
	const removed = (await press("discard", 1)).pieces[0] as Piece;
	check("Remove takes the worktree and keeps the branch", removed.state === "merged" && removed.worktree === null && !existsSync(started.worktree as string) && git(repo, "branch", "--list", started.branch as string) !== "");
	const deleted = (await press("discard", 1, { deleteBranch: true })).pieces[0] as Piece;
	check("the branch goes only when asked", deleted.state === "merged" && git(repo, "branch", "--list", started.branch as string) === "" && deleted.actions.length === 1, deleted.actions);

	// A conflict: the piece and the base change the same line.
	await setRepo("echo broken; exit 1");
	await add("Rename");
	const second = (await press("start", 2)).pieces[1] as Piece;
	commit(second.worktree as string, "a.txt", "from the piece\n");
	await end(2);
	commit(repo, "a.txt", "from the base\n");
	const clean = head();
	const clash = (await press("merge", 2)).pieces[1] as Piece;
	check("a conflict is reported as a list of files", clash.state === "finished" && clash.conflicts.join() === "a.txt" && clash.actions.includes("resolve"), clash.conflicts);
	check("and the repository is left as it was, not mid-merge", head() === clean && git(repo, "status", "--porcelain") === "" && !existsSync(join(repo, ".git", "MERGE_HEAD")));

	const byHand = (await press("merge", 2, { byHand: true })).pieces[1] as Piece;
	check("resolving by hand leaves the merge open, as asked", byHand.state === "resolving" && existsSync(join(repo, ".git", "MERGE_HEAD")) && byHand.actions.length === 0, byHand.note);
	git(repo, "merge", "--abort");
	await until(async () => (await piece(2)).state === "finished");
	check("abandoning it puts the piece back", (await piece(2)).state === "finished" && head() === clean);
	await press("merge", 2, { byHand: true });
	writeFileSync(join(repo, "a.txt"), "both\n");
	git(repo, "add", "a.txt");
	git(repo, "commit", "-q", "--no-edit");
	await until(async () => (await piece(2)).state === "merged");
	const resolved = await piece(2);
	check("committing it turns the piece merged, and no test starts by itself", resolved.state === "merged" && resolved.test === null && resolved.actions.includes("test"), resolved.actions);
	const kept = head();
	await press("test", 2);
	await until(async () => (await piece(2)).test?.state === "failed");
	const failedTests = await piece(2);
	const afterTests = await full();
	check("a failing test says so and the merge stays", failedTests.test?.output === "broken" && failedTests.note?.includes("The merge stays") === true && head() === kept, failedTests.note);
	check("and the task asks you to look", afterTests.asks.some((a) => a.text.startsWith("Tests failed")), afterTests.asks.map((a) => a.text));

	// A session that fails, and one that is thrown away.
	await setRepo();
	await add("Flaky");
	const third = (await press("start", 3)).pieces[2] as Piece;
	await end(3, false);
	const failed = await piece(3);
	check("a session that errors leaves the piece failed and restartable", failed.state === "failed" && failed.actions.includes("start") && !failed.actions.includes("merge"), failed.note);
	const again = (await press("start", 3)).pieces[2] as Piece;
	check("starting again uses the same worktree and session", again.state === "running" && again.worktree === third.worktree && again.session === third.session);
	await end(3);
	check("a session that ends with no commit offers no merge", (await piece(3)).note?.includes("without a commit") === true, (await piece(3)).note);
	writeFileSync(join(third.worktree as string, "half.txt"), "unfinished\n");
	const unsaved = await refused("delegation.discard", { id: `${taskId}.3` });
	check("discarding uncommitted work needs a confirmation", unsaved.includes("would be lost") && existsSync(join(third.worktree as string, "half.txt")), unsaved);
	const gone = (await press("discard", 3, { loseChanges: true })).pieces[2] as Piece;
	check("Discard removes the worktree and keeps the branch", gone.state === "discarded" && !existsSync(third.worktree as string) && git(repo, "branch", "--list", third.branch as string) !== "", gone.note);
	check("and unbinds its session", !(await full()).bindings.some((b) => b.ref === third.session));

	await add("Merged by you");
	const own = (await press("start", 4)).pieces[3] as Piece;
	commit(own.worktree as string, "own.txt", "mine\n");
	await end(4);
	git(repo, "merge", "-q", "--no-ff", "-m", "Merged by hand", own.branch as string);
	const broughtIn = await piece(4);
	check("a branch you merged yourself says so", broughtIn.note?.startsWith("Its commits are already in main") === true && !broughtIn.actions.includes("merge"), broughtIn.note);

	check("nothing was pushed", git(remote, "show-ref") === pushed);

	await add("Left behind");
	const last = (await press("start", 5)).pieces[4] as Piece;
	await call("tasks.delete", { id: taskId });
	await until(() => !(JSON.parse(readFileSync(join(dataDir, "extension-data", "delegation", "pieces.json"), "utf8")) as { pieces: { taskId: string }[] }).pieces.some((p) => p.taskId === taskId));
	check("deleting the task leaves its worktrees and branches on disk", existsSync(last.worktree as string) && git(repo, "branch", "--list", last.branch as string) !== "");

	await smokePiRunner(check, root);
}

/** The real runner, with a script where pi would be. */
async function smokePiRunner(check: Smoke["check"], root: string): Promise<void> {
	const folder = join(root, "runner");
	mkdirSync(folder);
	const bin = join(folder, "pi");
	writeFileSync(
		bin,
		`#!/bin/sh
printf '%s\\n' "$@" > args.txt
case "$*" in
	*slow*) sleep 30 ;;
	*broken*) echo "no model" >&2; exit 1 ;;
esac
git ls-remote https://127.0.0.1:1/none 2> remote.txt
echo "stand-in pi done"
`,
	);
	chmodSync(bin, 0o755);
	process.env.VISION_PI_BIN = bin;
	process.env.VISION_SHELL_ENV = "off";
	const run = async (id: string, prompt: string): Promise<Run> => {
		const dir = join(folder, id);
		mkdirSync(dir);
		const made: Run = { sessionId: `smoke-${id}-session`, name: `T-9 piece 1: ${id}`, cwd: dir, prompt, dir, pid: null };
		made.pid = (await piRunner.start(made)).pid;
		return made;
	};
	const settled = async (of: Run) => {
		await until(() => !piRunner.status(of).running);
		return piRunner.status(of) as { running: false; ok: boolean; said: string };
	};

	const good = await run("good", "-starts with a dash");
	const done = await settled(good);
	check("pi is run headless, named, with the brief after --", readFileSync(join(good.dir, "args.txt"), "utf8") === `-p\n--name\n${good.name}\n--session-id\n${good.sessionId}\n--\n-starts with a dash\n`);
	check("its end and last words are read from disk", done.ok && done.said === "stand-in pi done", done);
	const remote = readFileSync(join(good.dir, "remote.txt"), "utf8");
	check("git in a session cannot reach a network remote", remote.includes("'https' not allowed"), remote.trim());
	const bad = await settled(await run("bad", "broken"));
	check("a pi that errors is a failed run, with why", !bad.ok && bad.said === "no model", bad);
	const slow = await run("slow", "slow");
	const running = piRunner.status(slow).running;
	await piRunner.stop(slow);
	const stopped = await settled(slow);
	check("a running pi is seen as running, and can be stopped", running && !stopped.ok, stopped);
}
