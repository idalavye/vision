import { join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { stillSetAside, syncAsks } from "./asks.js";
import { mergeRequestTools } from "./read.js";
import { suggestMergeRequests } from "./suggest.js";
import { clip, linkBindings, loadJson, message, param, saveJson, serviceAddress } from "../shared.js";
import { instantUpdates } from "./webhook.js";

/**
 * GitLab. Reads the merge requests your tasks bind and writes what happens on them into those tasks: comments and
 * review comments, approvals, new commits, the pipeline's verdict, merged or closed.
 *
 * Following needs only the `read_api` scope, and it polls, so it works from behind a firewall with no webhook to set
 * up. A project webhook can be added for instant updates (see webhook.ts). The app keeps the token in the Keychain and
 * hands it over with `gitlab.connect`.
 *
 * Reviewing: `gitlab.threads` reads a merge request's discussions in order, with the lines each one is about and a
 * draft reply kept beside it. `gitlab.setAside` says a thread needs no reply; that is kept here and sent nowhere.
 * `gitlab.reply`, `gitlab.setResolved`, `gitlab.approve`, `gitlab.unapprove` and `gitlab.thumbsUp` are the only calls
 * that write to GitLab. Each is one press of a button by the engineer; nothing here calls them on its own. They need a
 * token with the `api` scope.
 *
 * A binding's ref is `group/project!iid`. `gitlab.resolve` turns what a person pastes (a merge request's link, or
 * `group/project!7`) into that form and checks the merge request exists.
 */

interface Connection {
	address: string;
	token: string;
	user: { id: number; username: string; name: string };
}

/** What was last seen on one merge request, so only what is new becomes an event. */
interface Seen {
	note: number;
	pipeline: string;
	state: string;
}

export interface MergeRequest {
	iid: number;
	title: string;
	state: string;
	draft?: boolean;
	web_url?: string;
	description?: string | null;
	source_branch?: string;
	created_at?: string;
	references?: { full?: string };
	head_pipeline?: { id?: number; status?: string } | null;
	merged_by?: { name?: string } | null;
}

interface Note {
	id: number;
	body: string;
	system: boolean;
	type?: string | null;
	author: { id: number; name: string };
	created_at?: string;
	resolvable?: boolean;
	resolved?: boolean;
	position?: { new_path?: string; old_path?: string; new_line?: number | null; old_line?: number | null } | null;
}

export interface Discussion {
	id: string;
	individual_note: boolean;
	notes: Note[];
}

/** A reply written here and not yet sent. */
interface Draft {
	text: string;
	by: string;
	at: string;
}

interface HunkLine {
	n: number | null;
	sign: "+" | "-" | " ";
	text: string;
}

/** The few lines of a unified diff around one line: two before, one after. */
export function hunkAround(diff: string, line: { new?: number | null; old?: number | null }): HunkLine[] {
	const rows: (HunkLine & { old: number | null; new: number | null })[] = [];
	let oldN = 0;
	let newN = 0;
	const lines = diff.split("\n");
	// A diff ends with a newline; the empty piece after it is not a line of the file.
	if (lines[lines.length - 1] === "") lines.pop();
	for (const raw of lines) {
		const header = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(raw);
		if (header) {
			oldN = Number(header[1]);
			newN = Number(header[2]);
			continue;
		}
		if (raw.startsWith("\\")) continue;
		const sign = raw[0] === "+" ? "+" : raw[0] === "-" ? "-" : " ";
		const text = raw.slice(1);
		if (sign === "+") rows.push({ n: newN, sign, text, old: null, new: newN++ });
		else if (sign === "-") rows.push({ n: oldN, sign, text, old: oldN++, new: null });
		else rows.push({ n: newN, sign, text, old: oldN++, new: newN++ });
	}
	const at = rows.findIndex((row) => (line.new != null ? row.new === line.new : row.old === line.old));
	if (at === -1) return [];
	return rows.slice(Math.max(0, at - 2), at + 2).map(({ n, sign, text }) => ({ n, sign, text }));
}

/** The file and line a thread is on, from its first note; neither for a comment on the merge request as a whole. */
function lineOf(note: Note | undefined): { file: string | null; line: number | null } {
	const position = note?.position;
	return { file: position?.new_path ?? position?.old_path ?? null, line: position?.new_line ?? position?.old_line ?? null };
}

/** "session/store.go:83", or "General". */
function placeOf(note: Note | undefined): string {
	const { file, line } = lineOf(note);
	if (!file) return "General";
	return line ? `${file}:${line}` : file;
}

const DEFAULT_ADDRESS = "https://gitlab.com";
const VERDICTS: Record<string, string> = { failed: "Failed", success: "Passed", canceled: "Was cancelled" };

/** `https://host/group/project/-/merge_requests/7`, or `group/project!7`. */
export function parseMergeRequest(text: string): { project: string; iid: number } | undefined {
	const typed = text.trim();
	const link = /^https?:\/\/[^/]+\/(.+?)\/-\/merge_requests\/(\d+)/.exec(typed);
	if (link) return { project: link[1] as string, iid: Number(link[2]) };
	const short = /^([\w.-]+(?:\/[\w.-]+)+)!(\d+)$/.exec(typed);
	if (short) return { project: short[1] as string, iid: Number(short[2]) };
	return undefined;
}

export function labelFor(mr: MergeRequest): string {
	const state = mr.state === "opened" ? (mr.draft ? "draft" : "open") : mr.state;
	const pipeline = mr.head_pipeline?.status;
	return pipeline ? `${state} · pipeline ${pipeline}` : state;
}

export default function gitlab(vision: VisionAPI): void {
	const stateFile = join(vision.dataDir, "state.json");
	// `aside`: by merge request and discussion, the newest note "No reply needed" was said about.
	const state = loadJson<{ seen: Record<string, Seen>; drafts?: Record<string, Record<string, Draft>>; aside?: Record<string, Record<string, number>> }>(stateFile, { seen: {} });
	state.drafts ??= {};
	let connection: Connection | undefined;
	let lastError = "";
	let followed = 0;
	let busy = false;
	// What needs the engineer here is said as asks (./asks.ts), and those move the task.
	vision.asks.replaceWake();

	// Each merge request's own page, as GitLab gave it (`web_url`), by lower-case ref. The bindings keep it from there.
	const pages = new Map<string, string>();
	const notePage = (ref: string, mr: MergeRequest) => {
		if (mr.web_url) pages.set(ref.toLowerCase(), mr.web_url);
	};
	const link = linkBindings(vision, "gitlab", (ref) => pages.get(ref.toLowerCase()));

	/** One request. `send` makes it a write: the engineer's review actions are the only callers that pass it. */
	async function call<T>(conn: { address: string; token: string }, path: string, send?: { method: "POST" | "PUT"; body?: unknown }): Promise<T> {
		let response: Response;
		try {
			response = await fetch(`${conn.address}/api/v4${path}`, {
				method: send?.method ?? "GET",
				headers: { "PRIVATE-TOKEN": conn.token, Accept: "application/json", ...(send?.body ? { "Content-Type": "application/json" } : {}) },
				...(send?.body ? { body: JSON.stringify(send.body) } : {}),
				signal: AbortSignal.timeout(15_000),
			});
		} catch {
			throw new Error("Couldn't reach GitLab. Check the address and your connection.");
		}
		if (response.status === 401) throw new Error("GitLab didn't accept this token.");
		if (response.status === 403 && send) {
			throw new Error("This token can only read. To send from Vision, replace it in Settings with one that has the api scope.");
		}
		if (response.status === 403) throw new Error("This token is not allowed to read that. It needs the read_api scope.");
		if (response.status === 404) throw new Error("not found");
		if (!response.ok) throw new Error(`GitLab answered ${response.status}.`);
		return (await response.json()) as T;
	}

	const mrPath = (project: string, iid: number) => `/projects/${encodeURIComponent(project)}/merge_requests/${iid}`;

	async function whoAmI(address: string, token: string): Promise<Connection> {
		if (!token) throw new Error("Add an access token.");
		const checked = serviceAddress(address, DEFAULT_ADDRESS);
		const user = await call<Connection["user"]>({ address: checked, token }, "/user").catch((error) => {
			throw message(error) === "not found" ? new Error("That address does not answer like GitLab.") : error;
		});
		return { address: checked, token, user: { id: user.id, username: user.username, name: user.name } };
	}

	async function fetchMergeRequest(conn: Connection, project: string, iid: number): Promise<MergeRequest> {
		return call<MergeRequest>(conn, mrPath(project, iid)).catch((error) => {
			throw message(error) === "not found" ? new Error(`No merge request !${iid} in ${project}, or this token cannot see it.`) : error;
		});
	}

	/** All of a merge request's discussions. They come oldest first, so what is new may be on the last page. */
	async function discussionsOf(conn: Connection, project: string, iid: number): Promise<Discussion[]> {
		const all: Discussion[] = [];
		for (let page = 1; page <= 20; page += 1) {
			const some = await call<Discussion[]>(conn, `${mrPath(project, iid)}/discussions?per_page=100&page=${page}`);
			all.push(...some);
			if (some.length < 100) break;
		}
		return all;
	}

	/** Reads every bound merge request once, or those `wanted` picks, and delivers what is new since the last look. */
	async function poll(wanted?: (key: string) => boolean): Promise<{ checked: number; delivered: number; problems: string[] }> {
		const conn = connection;
		if (!conn || busy) return { checked: 0, delivered: 0, problems: [] };
		busy = true;
		let delivered = 0;
		// One merge request that cannot be read must not stop the others.
		const problems: string[] = [];
		try {
			// ref → the tasks that bind it, with the label each shows now.
			const bound = new Map<string, { task: string; label: string }[]>();
			for (const task of vision.tasks.list()) {
				for (const binding of task.bindings) {
					if (binding.kind !== "gitlab") continue;
					bound.set(binding.ref, [...(bound.get(binding.ref) ?? []), { task: task.id, label: binding.label }]);
				}
			}
			followed = 0;
			for (const [ref, tasks] of bound) {
				const parsed = parseMergeRequest(ref);
				// A bare `!482` names no project; it stays a label until it is bound again from a link.
				if (!parsed) continue;
				if (wanted && !wanted(ref.toLowerCase())) {
					if (hooks.hasRead(ref.toLowerCase())) followed += 1;
					continue;
				}
				try {
				const mr = await fetchMergeRequest(conn, parsed.project, parsed.iid);
				// Each note with its discussion, the note that opened it and the one it follows. System notes are not part of
				// the conversation.
				const notes = (await discussionsOf(conn, parsed.project, parsed.iid)).flatMap((discussion) => {
					const said = discussion.notes.filter((note) => !note.system);
					return discussion.notes.map((note) => ({
						note,
						discussion: discussion.id,
						first: said[0],
						before: note.system ? undefined : said[said.indexOf(note) - 1],
					}));
				});
				const newest = notes.reduce((max, { note }) => Math.max(max, note.id), 0);
				const pipeline = mr.head_pipeline?.status ?? "";
				const key = ref.toLowerCase();
				notePage(key, mr);
				const seen = state.seen[key];
				const target = { kind: "gitlab", ref };
				const short = `!${mr.iid}`;
				// Every event says which repository it is from: two of them can both have a !64.
				const about = { ref, project: parsed.project };

				if (seen) {
					const fresh = notes.filter(({ note }) => note.id > seen.note).sort((a, b) => a.note.id - b.note.id);
					for (const { note, discussion, first, before } of fresh) {
						const mine = note.author.id === conn.user.id;
						const who = (author: Note["author"]) => (author.id === conn.user.id ? "You" : author.name);
						if (note.system) {
							const kind = /approved/i.test(note.body) ? "Approval" : /added \d+ commit/i.test(note.body) ? "Commits" : "Activity";
							vision.deliver(target, { kind, who: mine ? "You" : note.author.name, text: `${clip(note.body.split("\n")[0] ?? "", 160)} on ${short}.`, detail: about });
						} else {
							const kind = before ? "Reply" : note.type === "DiffNote" ? "Review comment" : "Comment";
							const detail = {
								...about,
								discussion,
								place: placeOf(first),
								...(before ? { answers: { who: who(before.author), excerpt: clip(before.body, 160) } } : {}),
							};
							vision.deliver(target, { kind, who: who(note.author), text: `“${clip(note.body)}”`, note: `On ${short} ${clip(mr.title, 80)}`, detail }, { wake: !mine });
						}
						delivered += 1;
					}
					if (pipeline !== seen.pipeline && VERDICTS[pipeline]) {
						vision.deliver(target, { kind: "Pipeline", who: "Pipeline", text: `${VERDICTS[pipeline]} on ${short}.`, detail: about }, { wake: pipeline === "failed" });
						delivered += 1;
					}
					if (mr.state !== seen.state && (mr.state === "merged" || mr.state === "closed")) {
						const kind = mr.state === "merged" ? "Merged" : "Closed";
						vision.deliver(target, { kind, who: mr.merged_by?.name ?? "GitLab", text: `${short} ${clip(mr.title, 120)}`, detail: about });
						delivered += 1;
					}
				}
				// The first look only takes note of where things stand: binding an old merge request does not replay it.
				state.seen[key] = { note: Math.max(newest, seen?.note ?? 0), pipeline, state: mr.state };

				const label = labelFor(mr);
				for (const entry of tasks) {
					if (entry.label !== label) vision.tasks.bind(entry.task, { kind: "gitlab", ref, label });
				}
				followed += 1;

				// --- Asks: what this merge request needs from the engineer now. ---
				await syncAsks(vision, {
					ref,
					mr,
					me: conn.user.id,
					taskIds: tasks.map((entry) => entry.task),
					seen,
					setAside: (discussion) => state.aside?.[key]?.[discussion],
					read: (page) => call<Discussion[]>(conn, `${mrPath(parsed.project, parsed.iid)}/discussions?per_page=100&page=${page}`),
				});
				hooks.wasRead(key, true);
				} catch (error) {
					hooks.wasRead(ref.toLowerCase(), false);
					problems.push(message(error));
				}
			}
			link();
			saveJson(stateFile, state);
			lastError = problems[0] ?? "";
			return { checked: followed, delivered, problems };
		} finally {
			busy = false;
		}
	}

	// --- Reviewing ---

	function target(ref: string): { conn: Connection; project: string; iid: number; key: string } {
		if (!connection) throw new Error("GitLab is not connected. Add a token in Settings.");
		const parsed = parseMergeRequest(ref);
		if (!parsed) throw new Error("That binding names no project. Bind the merge request again from its link.");
		return { conn: connection, ...parsed, key: ref.toLowerCase() };
	}

	/** A merge request's discussions in the order GitLab lists them, each with its lines, its notes and its draft. */
	async function threads(ref: string) {
		const { conn, project, iid, key } = target(ref);
		const base = mrPath(project, iid);
		const [mr, discussions, diffs, approvals] = await Promise.all([
			fetchMergeRequest(conn, project, iid),
			discussionsOf(conn, project, iid),
			call<{ new_path: string; old_path: string; diff: string }[]>(conn, `${base}/diffs?per_page=100`).catch(() => []),
			call<{ approved_by?: { user?: { id?: number } }[] }>(conn, `${base}/approvals`).catch(() => ({ approved_by: [] })),
		]);
		const approved = (approvals.approved_by ?? []).some((entry) => entry.user?.id === conn.user.id);
		const drafts = state.drafts?.[key] ?? {};
		const list = discussions
			.map((discussion) => ({ discussion, notes: discussion.notes.filter((note) => !note.system) }))
			.filter(({ notes }) => notes.length > 0)
			.map(({ discussion, notes }) => {
				const first = notes[0] as Note;
				const last = notes[notes.length - 1] as Note;
				const position = first.position ?? null;
				const { file, line } = lineOf(first);
				const diff = file ? diffs.find((entry) => entry.new_path === file || entry.old_path === file)?.diff : undefined;
				const resolvable = notes.some((note) => note.resolvable);
				const resolved = resolvable && notes.filter((note) => note.resolvable).every((note) => note.resolved);
				const draft = drafts[discussion.id] ?? null;
				const answered = last.author.id === conn.user.id;
				const aside = !answered && stillSetAside(state.aside?.[key]?.[discussion.id], notes, conn.user.id);
				// A draft is kept when a thread is set aside, but what you said about the thread is what shows.
				const status = resolved ? "resolved" : aside ? "set-aside" : draft ? "draft" : answered ? "replied" : "needs-reply";
				return {
					id: discussion.id,
					resolvable,
					resolved,
					status,
					file,
					line,
					hunk: diff && position ? hunkAround(diff, { new: position.new_line, old: position.old_line }) : [],
					notes: notes.map((note) => ({
						id: note.id,
						who: note.author.id === conn.user.id ? "You" : note.author.name,
						mine: note.author.id === conn.user.id,
						body: note.body,
						at: note.created_at ?? "",
					})),
					draft,
				};
			});
		return { ref, iid: mr.iid, title: mr.title, state: mr.state, label: labelFor(mr), url: mr.web_url ?? null, approved, threads: list };
	}

	/** Says one merge request's asks again, after a change made here that should not wait for the next poll. */
	async function askAgain(ref: string): Promise<void> {
		const { conn, project, iid, key } = target(ref);
		// ref as each task wrote it → those tasks: asks are keyed by it.
		const bound = new Map<string, string[]>();
		for (const task of vision.tasks.list()) {
			for (const binding of task.bindings) {
				if (binding.kind !== "gitlab" || binding.ref.toLowerCase() !== key) continue;
				bound.set(binding.ref, [...(bound.get(binding.ref) ?? []), task.id]);
			}
		}
		if (bound.size === 0) return;
		const mr = await fetchMergeRequest(conn, project, iid);
		for (const [written, taskIds] of bound) {
			await syncAsks(vision, {
				ref: written,
				mr,
				me: conn.user.id,
				taskIds,
				seen: state.seen[key],
				setAside: (discussion) => state.aside?.[key]?.[discussion],
				read: (page) => call<Discussion[]>(conn, `${mrPath(project, iid)}/discussions?per_page=100&page=${page}`),
			});
		}
	}

	/** Keeps (or with `null`, takes back) "No reply needed" for a thread. Sends nothing to GitLab. */
	async function setAside(ref: string, discussion: string, note: number | null) {
		const { key } = target(ref);
		const aside = (state.aside ??= {});
		aside[key] ??= {};
		if (note === null) delete aside[key][discussion];
		else aside[key][discussion] = note;
		saveJson(stateFile, state);
		await askAgain(ref);
		return threads(ref);
	}

	/** The thread a call is about, and with `withNote` the newest note the engineer was looking at. */
	function threadParam(p: Record<string, unknown>, withNote: boolean): { discussion: string; note: number } {
		const discussion = param(p, "discussion");
		if (!discussion) throw new Error('"discussion" is missing.');
		const note = Number.isInteger(p.note) ? (p.note as number) : 0;
		// The app says which note it showed, so a comment that arrived since is not covered unread.
		if (withNote && note <= 0) throw new Error('"note" is missing.');
		return { discussion, note };
	}
	// What the chat assistant can read (./read.ts).
	mergeRequestTools(vision, {
		parse: parseMergeRequest,
		threads,
		description: async (ref) => {
			const { conn, project, iid } = target(ref);
			return (await fetchMergeRequest(conn, project, iid)).description ?? "";
		},
	});

	const every = Number(process.env.VISION_GITLAB_POLL_MS ?? 30_000);
	const hooks = instantUpdates(vision, { every, connected: () => connection !== undefined, busy: () => busy, read: (wanted) => poll(wanted) });
	const timer = setInterval(() => void poll(hooks.due).catch(() => undefined), every);
	timer.unref();
	vision.on("shutdown", () => clearInterval(timer));

	// --- Suggestions: open merge requests for the Jira issues your tasks bind (./suggest.ts). ---
	const suggestions = suggestMergeRequests(vision, {
		every,
		connection: () => connection,
		list: async (query) => {
			const found = await call<MergeRequest[]>(connection as Connection, `/merge_requests?${query}`);
			// So a suggestion that is accepted is linked at once.
			for (const mr of found) if (mr.references?.full) notePage(mr.references.full, mr);
			return found;
		},
		read: (ref) => {
			const parsed = parseMergeRequest(ref);
			return parsed ? call<MergeRequest>(connection as Connection, mrPath(parsed.project, parsed.iid)) : Promise.reject(new Error("not found"));
		},
	});

	const status = () => ({ ...account(), webhook: hooks.status() });
	const account = () =>
		connection
			? { connected: true, address: connection.address, user: connection.user.username, name: connection.user.name, followed, error: lastError || null }
			: { connected: false, address: null, user: null, name: null, followed: 0, error: null };

	vision.registerSource({
		id: "gitlab",
		label: "GitLab merge requests",
		status: () => {
			if (!connection) return { on: false, detail: "Not connected. Add a token in Settings." };
			const count = followed === 1 ? "one merge request" : `${followed} merge requests`;
			const detail = `Connected as @${connection.user.username}. ${hooks.listening(count)}`;
			const unsearched = suggestions.problem() ? ` Suggestions: ${suggestions.problem()}` : "";
			return lastError ? { on: followed > 0, detail: `${detail} Problem: ${lastError}${unsearched}` } : { on: true, detail: `${detail}${unsearched}` };
		},
	});

	vision.registerMethod("gitlab.status", status);
	vision.registerMethod("gitlab.test", async (p) => {
		try {
			const conn = await whoAmI(param(p, "address"), param(p, "token"));
			return { ok: true, sentence: `Connected as ${conn.user.name} (@${conn.user.username}).` };
		} catch (error) {
			return { ok: false, sentence: message(error) };
		}
	});
	vision.registerMethod("gitlab.connect", async (p) => {
		connection = await whoAmI(param(p, "address"), param(p, "token"));
		// Pages seen on another GitLab are not this one's.
		pages.clear();
		lastError = "";
		await poll().catch(() => undefined);
		// Not awaited: connecting does not wait for the searches.
		void suggestions.round();
		return status();
	});
	vision.registerMethod("gitlab.disconnect", () => {
		connection = undefined;
		lastError = "";
		return status();
	});
	vision.registerMethod("gitlab.poll", async () => {
		const result = await poll();
		await suggestions.round();
		return result;
	});

	vision.registerMethod("gitlab.threads", (p) => threads(param(p, "ref")));
	vision.registerMethod("gitlab.saveDraft", (p) => {
		const { key } = target(param(p, "ref"));
		const discussion = param(p, "discussion");
		const text = typeof p.text === "string" ? p.text : "";
		if (!discussion) throw new Error('"discussion" is missing.');
		const drafts = (state.drafts ??= {});
		drafts[key] ??= {};
		if (text.trim()) drafts[key][discussion] = { text, by: param(p, "by") || "you", at: new Date().toISOString() };
		else delete drafts[key][discussion];
		saveJson(stateFile, state);
		return { saved: Boolean(text.trim()) };
	});
	vision.registerMethod("gitlab.setAside", (p) => {
		const undo = p.aside === false;
		const { discussion, note } = threadParam(p, !undo);
		return setAside(param(p, "ref"), discussion, undo ? null : note);
	});
	// The calls below are the only ones that change anything on GitLab. Each is one button the engineer presses.
	vision.registerMethod("gitlab.thumbsUp", async (p) => {
		const ref = param(p, "ref");
		const { conn, project, iid } = target(ref);
		const { discussion, note } = threadParam(p, true);
		const path = `${mrPath(project, iid)}/notes/${note}/award_emoji`;
		await call(conn, path, { method: "POST", body: { name: "thumbsup" } }).catch(async (error) => {
			if (message(error) !== "not found") throw error;
			// GitLab also answers "not found" when you already gave this reaction, which is as good as sent.
			const given = await call<{ name: string; user: { id: number } }[]>(conn, `${path}?per_page=100`).catch(() => []);
			if (!given.some((award) => award.name === "thumbsup" && award.user.id === conn.user.id)) throw new Error("GitLab didn't find that comment.");
		});
		return setAside(ref, discussion, note);
	});
	vision.registerMethod("gitlab.reply", async (p) => {
		const ref = param(p, "ref");
		const { conn, project, iid, key } = target(ref);
		const discussion = param(p, "discussion");
		const text = param(p, "text");
		if (!discussion || !text) throw new Error("There is nothing to send.");
		await call(conn, `${mrPath(project, iid)}/discussions/${encodeURIComponent(discussion)}/notes`, { method: "POST", body: { body: text } });
		delete state.drafts?.[key]?.[discussion];
		saveJson(stateFile, state);
		await poll().catch(() => undefined);
		return threads(ref);
	});
	vision.registerMethod("gitlab.setResolved", async (p) => {
		const ref = param(p, "ref");
		const { conn, project, iid } = target(ref);
		const discussion = param(p, "discussion");
		if (!discussion) throw new Error('"discussion" is missing.');
		await call(conn, `${mrPath(project, iid)}/discussions/${encodeURIComponent(discussion)}?resolved=${p.resolved === false ? "false" : "true"}`, { method: "PUT" });
		await poll().catch(() => undefined);
		return threads(ref);
	});
	vision.registerMethod("gitlab.approve", async (p) => {
		const ref = param(p, "ref");
		const { conn, project, iid } = target(ref);
		await call(conn, `${mrPath(project, iid)}/approve`, { method: "POST" });
		await poll().catch(() => undefined);
		return threads(ref);
	});
	vision.registerMethod("gitlab.unapprove", async (p) => {
		const ref = param(p, "ref");
		const { conn, project, iid } = target(ref);
		await call(conn, `${mrPath(project, iid)}/unapprove`, { method: "POST" });
		await poll().catch(() => undefined);
		return threads(ref);
	});
	vision.registerMethod("gitlab.resolve", async (p) => {
		if (!connection) throw new Error("GitLab is not connected. Add a token in Settings.");
		const parsed = parseMergeRequest(param(p, "text"));
		if (!parsed) throw new Error("Paste the merge request's link, or write it as group/project!7.");
		const mr = await fetchMergeRequest(connection, parsed.project, parsed.iid);
		// The app binds it next, and this links it without waiting for a poll.
		notePage(`${parsed.project}!${parsed.iid}`, mr);
		return { ref: `${parsed.project}!${parsed.iid}`, label: labelFor(mr), title: mr.title };
	});
}
