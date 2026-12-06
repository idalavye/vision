import { join } from "node:path";
import type { Issue as ReadIssue, VisionAPI } from "../../api.js";
import { isTaskId } from "../../kernel/keys.js";
import { clip, linkBindings, loadJson, message, param, saveJson, serviceAddress } from "../shared.js";
import { type Reopened, syncAsks, type Waiting } from "./asks.js";
import { issueTools } from "./read.js";
import { type AdfNode, adfMentions, fromAdf, fromWiki, wikiMentions } from "./text.js";

/**
 * Jira. Reads the issues your tasks bind and writes what happens on them into those tasks: status, assignee, priority
 * and due date changes, and new comments. It only reads: every request here is a GET, and it polls, so it works from
 * behind a firewall with no webhook to set up. The app keeps the token in the Keychain and hands it over with
 * `jira.connect`.
 *
 * Two kinds of Jira, told apart by whether you give an email:
 * - Jira Cloud: your account's email and an API token, sent as Basic. REST v3; comments are Atlassian Document Format.
 * - Jira Data Center: a personal access token, sent as Bearer. REST v2; comments are wiki markup.
 *
 * A binding's ref is the issue key (`PAY-1312`). `jira.resolve` turns what a person pastes (an issue's link, or a key
 * in any case) into that form and checks the issue exists.
 */

/** A person as Jira writes them: Cloud knows them by `accountId`, Data Center by `name` and `key`. */
interface Person {
	accountId?: string;
	name?: string;
	key?: string;
	displayName?: string;
}

interface Connection {
	address: string;
	cloud: boolean;
	/** The whole Authorization header. Holds the token: never logged, stored or put in an event. */
	authorization: string;
	me: Person;
}

/** How far one list (comments, or changes) has been read. */
interface Mark {
	/** The newest creation time seen, as epoch milliseconds. */
	at: number;
	/** The ids seen that are within `SLACK` of it. */
	ids: string[];
}

/** What was last seen of one issue, so only what is new becomes an event. */
interface Seen {
	/** The status category: "new", "indeterminate" or "done". */
	category: string;
	comments: Mark;
	changes: Mark;
}

interface Issue {
	key: string;
	fields: {
		summary?: string;
		status?: { name?: string; statusCategory?: { key?: string } } | null;
		assignee?: Person | null;
		project?: { name?: string } | null;
	};
	changelog?: { histories?: History[] };
}

interface History {
	id: string;
	author?: Person;
	created: string;
	items: { field: string; from?: string | null; fromString?: string | null; to?: string | null; toString?: string | null }[];
}

interface Comment {
	id: string;
	author?: Person;
	created: string;
	body?: AdfNode | string;
}

interface CommentPage {
	comments: Comment[];
	total?: number;
}

// Ids are not strictly in time order across the nodes of a Jira cluster, so a little overlap is read again and the ids
// tell what was already seen.
const SLACK = 10 * 60_000;
const PAGE = 100;
const KEY = /^[A-Z][A-Z0-9_]*-\d+$/i;

/** An issue's link (`…/browse/PAY-1312`, a project view, a board with `selectedIssue`), or a bare key. */
export function parseIssue(text: string): { key: string; host: string | null } | undefined {
	const typed = text.trim();
	if (KEY.test(typed)) return { key: typed.toUpperCase(), host: null };
	let url: URL;
	try {
		url = new URL(typed);
	} catch {
		return undefined;
	}
	if (url.protocol !== "https:" && url.protocol !== "http:") return undefined;
	const key = /\/(?:browse|issues)\/([^/]+)\/?$/.exec(url.pathname)?.[1] ?? url.searchParams.get("selectedIssue") ?? "";
	return KEY.test(key) ? { key: key.toUpperCase(), host: url.host } : undefined;
}

/** The site's address and which kind of Jira it is, from what was typed. Throws a sentence. */
export function siteOf(address: string, email: string): { address: string; cloud: boolean } {
	if (!address.trim()) throw new Error("Add your Jira's address, like https://yourteam.atlassian.net.");
	const checked = serviceAddress(address, "");
	const url = new URL(checked);
	if (url.hostname.endsWith(".atlassian.net")) {
		if (!email) throw new Error("Jira Cloud needs your account's email beside the API token.");
		return { address: url.origin, cloud: true };
	}
	// A company's Jira may live under a path; a pasted page of it does not belong to the address.
	return { address: checked.replace(/\/(?:browse|secure|projects|issues)(?:\/.*)?$/, ""), cloud: Boolean(email) };
}

const isMe = (conn: Connection, person: Person | null | undefined): boolean =>
	Boolean(person) && (conn.cloud ? person?.accountId === conn.me.accountId : person?.name === conn.me.name || (Boolean(conn.me.key) && person?.key === conn.me.key));

/** A user's id as a change's `from` and `to` write it. */
const isMyId = (conn: Connection, id: string | null | undefined): boolean => Boolean(id) && [conn.me.accountId, conn.me.key, conn.me.name].includes(id as string);

const time = (when: string): number => Date.parse(when) || 0;

function unseen<T extends { id: string; created: string }>(items: T[], mark: Mark): T[] {
	const known = new Set(mark.ids);
	return items.filter((item) => !known.has(item.id) && time(item.created) >= mark.at - SLACK);
}

function markOf(items: { id: string; created: string }[], before?: Mark): Mark {
	const at = items.reduce((max, item) => Math.max(max, time(item.created)), before?.at ?? 0);
	return { at, ids: items.filter((item) => time(item.created) >= at - SLACK).map((item) => item.id) };
}

/** One change to one field, as an event's kind and words. Fields Vision does not follow are skipped. */
function describe(conn: Connection, key: string, item: History["items"][number]): { kind: string; text: string } | undefined {
	const from = item.fromString || "";
	const to = item.toString && typeof item.toString === "string" ? item.toString : "";
	switch (item.field) {
		case "status":
			return { kind: "Status", text: `${key} moved from ${from} to ${to}.` };
		case "assignee": {
			const name = (id: string | null | undefined, written: string) => (isMyId(conn, id) ? "you" : written);
			const was = name(item.from, from);
			if (!to) return { kind: "Assignee", text: `${key} is unassigned${was ? `, was ${was}` : ""}.` };
			return { kind: "Assignee", text: `${key} is assigned to ${name(item.to, to)}${was ? `, was ${was}` : ""}.` };
		}
		case "priority":
			return { kind: "Priority", text: from ? `${key} priority changed from ${from} to ${to || "none"}.` : `${key} priority set to ${to}.` };
		case "duedate": {
			// `to` is the plain date; the string form carries a midnight that means nothing.
			const day = (item.to || to).slice(0, 10);
			const before = (item.from || from).slice(0, 10);
			if (!day) return { kind: "Due date", text: `${key} no longer has a due date.` };
			return { kind: "Due date", text: before ? `${key} due date moved from ${before} to ${day}.` : `${key} is due ${day}.` };
		}
		default:
			return undefined;
	}
}

export default function jira(vision: VisionAPI): void {
	const stateFile = join(vision.dataDir, "state.json");
	const state = loadJson<{ seen: Record<string, Seen> }>(stateFile, { seen: {} });
	const names = new Map<string, string>();
	let connection: Connection | undefined;
	let lastError = "";
	let followed = 0;
	let busy = false;
	// What needs the engineer here is said as asks (./asks.ts), and those move the task.
	vision.asks.replaceWake();
	const pageOf = (key: string) => (connection && KEY.test(key) ? `${connection.address}/browse/${key.toUpperCase()}` : undefined);
	const link = linkBindings(vision, "jira", pageOf);

	/** One request. There is no method argument: this extension only ever reads. */
	async function call<T>(conn: Omit<Connection, "me">, path: string): Promise<T> {
		let response: Response;
		try {
			response = await fetch(`${conn.address}/rest/api/${conn.cloud ? 3 : 2}${path}`, {
				headers: { Authorization: conn.authorization, Accept: "application/json" },
				signal: AbortSignal.timeout(15_000),
			});
		} catch {
			throw new Error("Couldn't reach Jira. Check the address and your connection.");
		}
		if (response.status === 401) {
			throw new Error(
				conn.cloud
					? "Jira didn't accept this email and API token. Use a token created without scopes, and check it has not expired."
					: "Jira didn't accept this token. Check it has not expired.",
			);
		}
		if (response.status === 403) throw new Error("Jira would not let this account read that.");
		if (response.status === 404) throw new Error("not found");
		if (response.status === 429) throw new Error("Jira is rate limiting Vision. It will try again shortly.");
		if (!response.ok) throw new Error(`Jira answered ${response.status}.`);
		try {
			return (await response.json()) as T;
		} catch {
			// A single sign-on page answers 200 with HTML.
			throw new Error("That address does not answer like Jira.");
		}
	}

	async function whoAmI(address: string, email: string, token: string): Promise<Connection> {
		if (!token) throw new Error("Add a token.");
		const site = siteOf(address, email);
		const authorization = site.cloud ? `Basic ${Buffer.from(`${email}:${token}`).toString("base64")}` : `Bearer ${token}`;
		const conn = { ...site, authorization };
		const me = await call<Person>(conn, "/myself").catch((error) => {
			if (message(error) !== "not found") throw error;
			throw new Error(
				site.cloud ? "That address does not answer like Jira Cloud. For a company's own Jira, leave the email empty." : "That address does not answer like Jira.",
			);
		});
		if (!(site.cloud ? me.accountId : me.name)) throw new Error("That address does not answer like Jira.");
		// Only what tells you apart. The answer also carries your email, which is not kept.
		return { ...conn, me: { accountId: me.accountId, name: me.name, key: me.key, displayName: me.displayName } };
	}

	async function fetchIssue(conn: Connection, key: string, changes = false): Promise<Issue> {
		return call<Issue>(conn, `/issue/${encodeURIComponent(key)}?fields=summary,status,assignee,project${changes ? "&expand=changelog" : ""}`).catch((error) => {
			throw message(error) === "not found" ? new Error(`No issue ${key}, or this account cannot see it.`) : error;
		});
	}

	/** The newest comments, oldest of them first. */
	async function commentsOf(conn: Connection, key: string): Promise<Comment[]> {
		const base = `/issue/${encodeURIComponent(key)}/comment?maxResults=${PAGE}&orderBy=-created`;
		let page = await call<CommentPage>(conn, base);
		const first = page.comments[0];
		const last = page.comments.at(-1);
		// A server that ignores the order hands over the oldest page; the newest is then at the end.
		if (first && last && (page.total ?? 0) > page.comments.length && time(first.created) < time(last.created)) {
			page = await call<CommentPage>(conn, `${base}&startAt=${(page.total as number) - PAGE}`);
		}
		return [...page.comments].sort((a, b) => time(a.created) - time(b.created));
	}

	/** Data Center writes a mention as a username; this finds the name to show for it. */
	async function learnNames(conn: Connection, usernames: string[]): Promise<void> {
		for (const username of usernames) {
			if (names.has(username) || isMyId(conn, username)) continue;
			const user = await call<Person>(conn, `/user?username=${encodeURIComponent(username)}`).catch(() => undefined);
			if (user?.displayName) names.set(username, user.displayName);
		}
	}

	async function read(conn: Connection, comment: Comment): Promise<{ text: string; mentionsMe: boolean }> {
		const body = comment.body ?? "";
		if (typeof body !== "string") {
			const me = conn.me.accountId ?? "";
			return { text: clip(fromAdf(body, me)), mentionsMe: adfMentions(body, me) };
		}
		const mentioned = wikiMentions(body);
		await learnNames(conn, mentioned);
		return {
			text: clip(fromWiki(body, (username) => (isMyId(conn, username) ? "you" : (names.get(username) ?? username)))),
			mentionsMe: mentioned.some((username) => isMyId(conn, username)),
		};
	}

	/** Reads every bound issue once and delivers what is new since the last look. */
	async function poll(): Promise<{ checked: number; delivered: number; problems: string[] }> {
		const conn = connection;
		if (!conn || busy) return { checked: 0, delivered: 0, problems: [] };
		busy = true;
		let delivered = 0;
		let checked = 0;
		// One issue that cannot be read must not stop the others.
		const problems: string[] = [];
		try {
			// key → the tasks that bind it, each with its own spelling of the ref and the label it shows now.
			const bound = new Map<string, { id: string; ref: string; label: string }[]>();
			for (const task of vision.tasks.list()) {
				for (const binding of task.bindings) {
					if (binding.kind !== "jira" || !KEY.test(binding.ref)) continue;
					const key = binding.ref.toUpperCase();
					bound.set(key, [...(bound.get(key) ?? []), { id: task.id, ref: binding.ref, label: binding.label }]);
				}
			}
			for (const [key, tasks] of bound) {
				try {
					// Everything is read before anything is delivered, so a request that fails leaves the round to be repeated whole.
					const issue = await fetchIssue(conn, key, true);
					const comments = await commentsOf(conn, key);
					const histories = [...(issue.changelog?.histories ?? [])].sort((a, b) => time(a.created) - time(b.created));
					const readings = new Map<string, { text: string; mentionsMe: boolean }>();
					for (const comment of comments) readings.set(comment.id, await read(conn, comment));

					const seen = state.seen[key];
					const url = `${conn.address}/browse/${key}`;
					const about = { ref: key, project: issue.fields.project?.name ?? key.replace(/-\d+$/, ""), url };
					const summary = clip(issue.fields.summary ?? "", 80);
					const category = issue.fields.status?.statusCategory?.key ?? "";
					const mine = isMe(conn, issue.fields.assignee);
					const who = (person: Person | undefined, fallback: string) => person?.displayName ?? fallback;
					const commentUrl = (id: string) => `${url}?focusedCommentId=${encodeURIComponent(id)}`;
					const newComments = new Set(seen ? unseen(comments, seen.comments).map((comment) => comment.id) : []);
					// What you did last, which is what answers an ask.
					const answered = Math.max(0, ...comments.filter((comment) => isMe(conn, comment.author)).map((comment) => time(comment.created)));
					const acted = Math.max(
						answered,
						...histories.filter((change) => isMe(conn, change.author) && change.items.some((item) => item.field === "status")).map((change) => time(change.created)),
					);
					let reopened: Reopened | undefined;

					// The first look only takes note of where things stand: binding an old issue does not replay it.
					if (seen) {
						// Delivered oldest first, and dated when heard, as other sources' are: a task's "updated" follows its newest event.
						const events: { at: number; send(): void }[] = [];
						const target = { kind: "jira", ref: key };
						const changes = unseen(histories, seen.changes);
						for (const change of changes) {
							if (isMe(conn, change.author)) continue;
							for (const item of change.items) {
								const said = describe(conn, key, item);
								if (!said) continue;
								events.push({ at: time(change.created), send: () => void vision.deliver(target, { ...said, who: who(change.author, "Jira"), note: summary, detail: about }) });
							}
						}
						for (const comment of comments) {
							if (!newComments.has(comment.id) || isMe(conn, comment.author)) continue;
							const reading = readings.get(comment.id) as { text: string; mentionsMe: boolean };
							const event = {
								kind: reading.mentionsMe ? "Mention" : "Comment",
								who: who(comment.author, "Someone"),
								text: `“${reading.text}”`,
								note: `On ${key} ${summary}`,
								detail: { ...about, url: commentUrl(comment.id) },
							};
							events.push({ at: time(comment.created), send: () => void vision.deliver(target, event) });
						}
						for (const event of events.sort((a, b) => a.at - b.at)) {
							event.send();
							delivered += 1;
						}

						// Done, and now not: and someone else's hand on an issue that is yours.
						const moved = changes.flatMap((change) => change.items.filter((item) => item.field === "status").map((item) => ({ change, item }))).at(-1);
						if (seen.category === "done" && category && category !== "done" && mine && moved && !isMe(conn, moved.change.author) && acted <= time(moved.change.created)) {
							reopened = {
								id: moved.change.id,
								who: who(moved.change.author, "Someone"),
								at: new Date(time(moved.change.created)).toISOString(),
								from: moved.item.fromString ?? "",
								to: issue.fields.status?.name ?? "",
							};
						}
					}

					const waiting: Waiting[] = comments
						.filter((comment) => !isMe(conn, comment.author) && readings.get(comment.id)?.mentionsMe && time(comment.created) > answered)
						.map((comment) => ({
							id: comment.id,
							who: who(comment.author, "Someone"),
							at: new Date(time(comment.created)).toISOString(),
							text: (readings.get(comment.id) as { text: string }).text,
							url: commentUrl(comment.id),
							isNew: newComments.has(comment.id),
						}));
					syncAsks(vision, { key, url, tasks, waiting, reopened, notYours: category === "done" || !mine, acted });

					state.seen[key] = { category, comments: markOf(comments, seen?.comments), changes: markOf(histories, seen?.changes) };

					const label = issue.fields.status?.name ?? "";
					for (const entry of tasks) {
						// Not one unbound or re-keyed while Jira was being read: labelling it would bind it again.
						const still = vision.tasks.get(entry.id)?.bindings.some((binding) => binding.kind === "jira" && binding.ref === entry.ref);
						if (still && label && entry.label !== label) vision.tasks.bind(entry.id, { kind: "jira", ref: entry.ref, label });
					}
					checked += 1;
				} catch (error) {
					const said = message(error);
					problems.push(said.includes(key) ? said : `${key}: ${said}`);
				}
			}
			// Every bound issue, also one that could not be read just now: its address does not depend on that.
			link();
			saveJson(stateFile, state);
			followed = checked;
			lastError = problems[0] ?? "";
			// Jira Cloud answers a dead token on an issue with "not found", as if nobody had signed in. Ask who we are.
			if (problems.length > 0) {
				await call(conn, "/myself").catch((error) => {
					followed = 0;
					lastError = message(error);
				});
			}
			return { checked, delivered, problems };
		} finally {
			busy = false;
		}
	}

	// What the chat assistant can read (./read.ts).
	issueTools<Connection>(vision, { connection: () => connection, parse: parseIssue, call, comments: commentsOf });

	const every = Number(process.env.VISION_JIRA_POLL_MS ?? 60_000);
	const timer = setInterval(() => void poll().catch(() => undefined), every);
	timer.unref();
	vision.on("shutdown", () => clearInterval(timer));

	const status = () =>
		connection
			? {
					connected: true,
					address: connection.address,
					deployment: connection.cloud ? "cloud" : "datacenter",
					user: connection.me.name ?? connection.me.displayName ?? null,
					name: connection.me.displayName ?? null,
					followed,
					error: lastError || null,
				}
			: { connected: false, address: null, deployment: null, user: null, name: null, followed: 0, error: null };

	const whoLine = (conn: Connection) =>
		`Connected as ${conn.me.displayName ?? conn.me.name ?? "you"}${!conn.cloud && conn.me.name ? ` (@${conn.me.name})` : ""} on ${new URL(conn.address).host}.`;

	vision.registerSource({
		id: "jira",
		label: "Jira issues",
		status: () => {
			if (!connection) return { on: false, detail: "Not connected. Add a token in Settings." };
			const count = followed === 1 ? "one issue" : `${followed} issues`;
			const detail = `${whoLine(connection)} Checks ${count} every ${Math.round(every / 1000)} seconds.`;
			return lastError ? { on: followed > 0, detail: `${detail} Problem: ${lastError}` } : { on: true, detail };
		},
	});

	const connect = (p: Record<string, unknown>) => whoAmI(param(p, "address"), param(p, "email"), param(p, "token"));

	vision.registerMethod("jira.status", status);
	vision.registerMethod("jira.test", async (p) => {
		try {
			return { ok: true, sentence: whoLine(await connect(p)) };
		} catch (error) {
			return { ok: false, sentence: message(error) };
		}
	});
	vision.registerMethod("jira.connect", async (p) => {
		connection = await connect(p);
		names.clear();
		lastError = "";
		await poll().catch(() => undefined);
		return status();
	});
	vision.registerMethod("jira.disconnect", () => {
		connection = undefined;
		lastError = "";
		return status();
	});
	vision.registerMethod("jira.poll", () => poll());
	/** The issue a parsed link or key names on the connected Jira, which must have it. Only reads. */
	async function resolve(conn: Connection, parsed: { key: string; host: string | null }): Promise<ReadIssue> {
		const here = new URL(conn.address).host;
		if (parsed.host && parsed.host !== here) throw new Error(`That link is on ${parsed.host}; Vision is connected to ${here}.`);
		const issue = await fetchIssue(conn, parsed.key);
		return { ref: issue.key, label: issue.fields.status?.name ?? "", title: issue.fields.summary ?? "" };
	}

	vision.registerMethod("jira.resolve", async (p) => {
		if (!connection) throw new Error("Jira is not connected. Add a token in Settings.");
		const parsed = parseIssue(param(p, "text"));
		if (!parsed) throw new Error("Paste the issue's link, or write its key, like PAY-1312.");
		return resolve(connection, parsed);
	});

	// A task's key (the kernel's `tasks.create`, `tasks.setKey`, `tasks.readKey`). Unlike a bind, it works with Jira not
	// connected: the key is then only a label, and nothing is asked of anyone.
	vision.registerIssueReader(async (text) => {
		const parsed = parseIssue(text);
		if (parsed && isTaskId(parsed.key)) throw new Error(`${parsed.key} is a task's own id, not a Jira key.`);
		if (!parsed) throw new Error(`“${clip(text.trim(), 60)}” is not a Jira key or issue link. Write a key like SAS-5555, or paste the issue's link.`);
		return connection ? resolve(connection, parsed) : { ref: parsed.key, label: "", title: "" };
	});
}
