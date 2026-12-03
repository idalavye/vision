/**
 * Suggests the open merge requests that belong to a task's Jira issue: the ones that carry its key in the title, the
 * description or the source branch's name. It only reads, and binds nothing.
 *
 * A round asks GitLab for (https://docs.gitlab.com/api/merge_requests/):
 *
 * - `GET /merge_requests?scope=all&state=opened&search=<key>&in=title,description`, once for each key. `search` looks at
 *   titles and descriptions only.
 * - Branch names cannot be searched (`source_branch` takes a whole name), so two lists are read once a round and
 *   matched here: the 100 most recently updated open merge requests the token sees, and the 100 of your own. A merge
 *   request that names the key only in its branch and is in neither is not found.
 * - `GET /projects/:id/merge_requests/:iid`, only for a suggestion the above no longer return, to learn whether it
 *   was merged or closed.
 */
import type { Binding, TaskSummary, VisionAPI } from "../../api.js";
import { clip, message } from "../shared.js";
import { labelFor, type MergeRequest, parseMergeRequest } from "./index.js";

/** At most this many open suggestions on a task, the newest merge requests first. */
const MOST = 5;
const ISSUE_KEY = /^[A-Za-z][A-Za-z0-9_]*-\d+$/;
const NEWEST = "state=opened&order_by=updated_at&sort=desc&per_page=100";

export interface SuggestSource {
	/** Milliseconds between rounds. */
	every: number;
	/** The connection in use, or undefined. Only compared: a round whose connection changed is dropped. */
	connection(): object | undefined;
	/** `GET /merge_requests?<query>`. */
	list(query: string): Promise<MergeRequest[]>;
	/** One merge request by its `group/project!iid` ref. Throws "not found" when there is none to see. */
	read(ref: string): Promise<MergeRequest>;
}

/** Whether `text` has the key as a whole word, in any case: `PAY-13` is not in `PAY-131`. */
export function mentions(text: string, key: string): boolean {
	return new RegExp(`(?<![\\p{L}\\p{N}])${key}(?![\\p{L}\\p{N}])`, "iu").test(text);
}

const issuesOf = (task: TaskSummary): Binding[] => task.bindings.filter((binding) => binding.kind === "jira" && ISSUE_KEY.test(binding.ref));
/** The Jira keys a task wants merge requests for. A finished task wants none. */
const wantedBy = (task: TaskSummary): Binding[] => (task.state === "done" ? [] : issuesOf(task));

/** A merge request's ref in one spelling, for a binding made from a link as written. */
function spelled(ref: string): string {
	const parsed = parseMergeRequest(ref);
	return (parsed ? `${parsed.project}!${parsed.iid}` : ref).toLowerCase();
}

export function suggestMergeRequests(vision: VisionAPI, source: SuggestSource) {
	let problem = "";
	/** The keys each task was last looked at with, so a binding made now is searched now. */
	const looked = new Map<string, string>();
	const signature = (task: TaskSummary) => wantedBy(task).map((binding) => binding.ref.toUpperCase()).sort().join();

	async function run(only?: string): Promise<void> {
		const conn = source.connection();
		if (!conn) {
			problem = "";
			return;
		}
		const tasks = vision.tasks
			.list()
			.filter((task) => (only === undefined || task.id === only) && (issuesOf(task).length > 0 || task.suggestions.some((suggestion) => suggestion.source === vision.id)));
		const problems: string[] = [];
		const attempt = async <T>(work: () => Promise<T>): Promise<T | undefined> => {
			try {
				return await work();
			} catch (error) {
				problems.push(message(error));
				return undefined;
			}
		};

		const keys = new Set(tasks.flatMap((task) => wantedBy(task).map((binding) => binding.ref.toUpperCase())));
		const found: MergeRequest[] = [];
		if (keys.size > 0) {
			// One request that fails costs what it would have found, not the round.
			for (const query of [`scope=all&${NEWEST}`, `scope=created_by_me&${NEWEST}`]) {
				found.push(...((await attempt(() => source.list(query))) ?? []));
			}
			for (const key of keys) {
				const query = new URLSearchParams({ scope: "all", state: "opened", search: key, in: "title,description", order_by: "created_at", sort: "desc", per_page: "100" });
				found.push(...((await attempt(() => source.list(query.toString()))) ?? []));
			}
		}
		const open = new Map<string, MergeRequest>();
		for (const mr of found) {
			if (mr.references?.full && mr.state === "opened") open.set(mr.references.full.toLowerCase(), mr);
		}

		for (const { id } of tasks) {
			// Read again: the searches took a while, and the task may have changed.
			const task = vision.tasks.get(id);
			if (!task || source.connection() !== conn) continue;
			const issues = wantedBy(task);
			looked.set(id, signature(task));
			const mine = task.suggestions.filter((suggestion) => suggestion.source === vision.id && suggestion.kind === "gitlab");
			const candidates = new Map(open);
			// One already offered that the searches did not return is not gone until GitLab says so: it may only have
			// dropped out of the lists above.
			const unsure = new Set<string>();
			for (const suggestion of issues.length > 0 ? mine : []) {
				const ref = suggestion.ref.toLowerCase();
				if (candidates.has(ref)) continue;
				try {
					const mr = await source.read(suggestion.ref);
					if (mr.state === "opened") candidates.set(ref, { ...mr, references: { full: suggestion.ref } });
				} catch (error) {
					if (message(error) !== "not found") {
						problems.push(message(error));
						unsure.add(ref);
					}
				}
			}
			if (source.connection() !== conn) return;

			const have = new Set(task.bindings.filter((binding) => binding.kind === "gitlab").map((binding) => spelled(binding.ref)));
			const matches = [...candidates.values()]
				.flatMap((mr) => {
					const text = [mr.title, mr.description ?? "", mr.source_branch ?? ""].join("\n");
					const issue = issues.find((binding) => mentions(text, binding.ref));
					const ref = mr.references?.full as string;
					return issue && !have.has(ref.toLowerCase()) ? [{ mr, issue, ref }] : [];
				})
				.sort((a, b) => (b.mr.created_at ?? "").localeCompare(a.mr.created_at ?? ""));

			const kept = new Set(unsure);
			for (const { mr, issue, ref } of matches) {
				if (kept.size >= MOST) break;
				const after = vision.tasks.suggest(id, {
					kind: "gitlab",
					ref,
					label: labelFor(mr),
					title: clip(mr.title, 160),
					reason: `Mentions ${issue.ref.toUpperCase()}`,
					because: { kind: "jira", ref: issue.ref },
					...(mr.created_at ? { at: mr.created_at } : {}),
				});
				// The kernel takes no offer for what is bound or was dismissed; those do not count towards the five.
				if (after?.suggestions.some((suggestion) => suggestion.kind === "gitlab" && suggestion.ref.toLowerCase() === ref.toLowerCase())) kept.add(ref.toLowerCase());
			}
			for (const suggestion of mine) {
				if (!kept.has(suggestion.ref.toLowerCase())) vision.tasks.withdrawSuggestion(id, "gitlab", suggestion.ref);
			}
		}
		if (problems[0] && problems[0] !== problem) vision.log(`looking for merge requests to suggest: ${problems[0]}`);
		problem = problems[0] ?? "";
	}

	// Rounds run one after another. A whole round already waiting to start serves every caller that asks for one.
	let tail: Promise<void> = Promise.resolve();
	let queued: Promise<void> | undefined;
	function round(only?: string): Promise<void> {
		if (only === undefined && queued) return queued;
		const next = tail
			.then(() => {
				if (only === undefined) queued = undefined;
				return run(only);
			})
			.catch((error) => vision.log(`suggesting merge requests failed: ${message(error)}`));
		tail = next;
		if (only === undefined) queued = next;
		return next;
	}

	vision.on("task.changed", ({ id }) => {
		const task = id ? vision.tasks.get(id) : undefined;
		if (!task) return;
		const now = signature(task);
		if (now === (looked.get(task.id) ?? "")) return;
		looked.set(task.id, now);
		void round(task.id);
	});
	const timer = setInterval(() => void round(), source.every);
	timer.unref();
	vision.on("shutdown", () => clearInterval(timer));

	return { round, problem: () => problem };
}
