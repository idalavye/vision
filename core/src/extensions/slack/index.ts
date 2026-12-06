import { join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { clip, linkBindings, loadJson, message, param, saveJson } from "../shared.js";
import { askAboutMessage, askAboutThread } from "./asks.js";
import { threadTools } from "./read.js";

/**
 * Slack. A task follows Slack in two ways:
 *
 * - a thread, always: every new message in it lands in the task. The ref is `<channel id>:<thread ts>`.
 * - a channel, when related: only messages that mention you, or that name the task or something else it binds (its
 *   issue key, a merge request), land in it, each with the reason it matched. The ref is `#name`.
 *
 * It only reads, and it polls. The token needs `channels:history`, `groups:history`, `channels:read`, `groups:read`
 * and `users:read`. The app keeps it in the Keychain and hands it over with `slack.connect`.
 */

interface Connection {
	token: string;
	team: string;
	user: string;
	userId: string;
	/** The workspace's own address, `https://team.slack.com`, when Slack says it. */
	address: string | null;
}

interface Message {
	ts: string;
	user?: string;
	username?: string;
	text?: string;
	subtype?: string;
}

interface SlackState {
	/** `#name` → channel id. */
	channels: Record<string, string>;
	/** ref → the newest message ts already seen. */
	seen: Record<string, string>;
}

const API = process.env.VISION_SLACK_URL ?? "https://slack.com/api";
const ERRORS: Record<string, string> = {
	invalid_auth: "Slack didn't accept this token.",
	not_authed: "Slack didn't accept this token.",
	token_revoked: "This Slack token was revoked.",
	account_inactive: "This Slack token belongs to a deactivated account.",
	channel_not_found: "Slack cannot find that channel, or this token cannot see it.",
	not_in_channel: "The token's user is not in that channel. Join it, or invite the app.",
	thread_not_found: "Slack cannot find that thread.",
	ratelimited: "Slack is rate limiting Vision. It will try again shortly.",
};

/** A message's link (`…/archives/C123/p1700000000123456`), or a channel as `#name` or `name`. */
export function parseSlack(text: string): { thread: { channel: string; ts: string } } | { channel: string } | undefined {
	const typed = text.trim();
	const link = /^https?:\/\/[^/]+\/archives\/([A-Z0-9]+)\/p(\d{10})(\d{6})/.exec(typed);
	if (link) {
		const root = /[?&]thread_ts=(\d{10}\.\d{6})/.exec(typed);
		return { thread: { channel: link[1] as string, ts: root ? (root[1] as string) : `${link[2]}.${link[3]}` } };
	}
	const stored = /^([A-Z0-9]{6,}):(\d{10}\.\d{6})$/.exec(typed);
	if (stored) return { thread: { channel: stored[1] as string, ts: stored[2] as string } };
	const channel = /^#?([\p{L}\p{N}_-]{1,80})$/u.exec(typed);
	if (channel) return { channel: (channel[1] as string).toLowerCase() };
	return undefined;
}

/** Whether `text` names `needle` as a whole word: `!7` is in "on !7." and not in "on !76". */
export function mentions(text: string, needle: string): boolean {
	const escaped = needle.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
	return new RegExp(`(?<![\\p{L}\\p{N}_-])${escaped}(?![\\p{L}\\p{N}_-])`, "iu").test(text);
}

export default function slack(vision: VisionAPI): void {
	const stateFile = join(vision.dataDir, "state.json");
	const state = loadJson<SlackState>(stateFile, { channels: {}, seen: {} });
	const names = new Map<string, string>();
	const channelNames = new Map<string, string>();
	let connection: Connection | undefined;
	let lastError = "";
	let followed = 0;
	let busy = false;
	// What needs the engineer here is said as asks (./asks.ts), and those move the task.
	vision.asks.replaceWake();

	/** A thread's or a channel's page in the workspace: what Slack's "Copy link" gives. */
	function pageOf(ref: string): string | undefined {
		const base = connection?.address;
		const parsed = base ? parseSlack(ref) : undefined;
		if (!parsed) return undefined;
		if ("thread" in parsed) return `${base}/archives/${parsed.thread.channel}/p${parsed.thread.ts.replace(".", "")}`;
		// A channel is bound by name; its id is known once it has been looked up.
		const id = state.channels[parsed.channel];
		return id ? `${base}/archives/${id}` : undefined;
	}
	const link = linkBindings(vision, "slack", pageOf);

	async function call<T>(token: string, method: string, query: Record<string, string> = {}): Promise<T> {
		let response: Response;
		try {
			response = await fetch(`${API}/${method}?${new URLSearchParams(query)}`, {
				headers: { Authorization: `Bearer ${token}` },
				signal: AbortSignal.timeout(15_000),
			});
		} catch {
			throw new Error("Couldn't reach Slack. Check your connection.");
		}
		if (response.status === 429) throw new Error(ERRORS.ratelimited as string);
		if (!response.ok) throw new Error(`Slack answered ${response.status}.`);
		const body = (await response.json()) as { ok: boolean; error?: string; needed?: string } & T;
		if (!body.ok) {
			if (body.error === "missing_scope") throw new Error(`The token is missing a scope: ${body.needed ?? "see the list in Settings"}.`);
			throw new Error(ERRORS[body.error ?? ""] ?? `Slack said: ${body.error ?? "unknown error"}.`);
		}
		return body;
	}

	async function whoAmI(token: string): Promise<Connection> {
		if (!token) throw new Error("Add a token.");
		const auth = await call<{ team: string; user: string; user_id: string; url?: string }>(token, "auth.test");
		const address = auth.url?.startsWith("https://") ? auth.url.replace(/\/+$/, "") : null;
		return { token, team: auth.team, user: auth.user, userId: auth.user_id, address };
	}

	async function nameOf(conn: Connection, id: string | undefined, fallback = "Someone"): Promise<string> {
		if (!id) return fallback;
		if (id === conn.userId) return "You";
		const known = names.get(id);
		if (known) return known;
		const info = await call<{ user: { real_name?: string; name?: string; profile?: { display_name?: string } } }>(conn.token, "users.info", { user: id }).catch(
			() => undefined,
		);
		const name = info?.user.profile?.display_name || info?.user.real_name || info?.user.name || fallback;
		names.set(id, name);
		return name;
	}

	async function channelName(conn: Connection, id: string): Promise<string> {
		const known = channelNames.get(id);
		if (known) return known;
		const info = await call<{ channel: { name?: string } }>(conn.token, "conversations.info", { channel: id }).catch(() => undefined);
		const name = info?.channel.name ?? id;
		channelNames.set(id, name);
		return name;
	}

	async function channelId(conn: Connection, name: string): Promise<string> {
		const known = state.channels[name];
		if (known) return known;
		let cursor = "";
		for (let page = 0; page < 10; page += 1) {
			const list = await call<{ channels: { id: string; name: string }[]; response_metadata?: { next_cursor?: string } }>(conn.token, "conversations.list", {
				types: "public_channel,private_channel",
				exclude_archived: "true",
				limit: "1000",
				...(cursor ? { cursor } : {}),
			});
			for (const channel of list.channels) channelNames.set(channel.id, channel.name);
			const match = list.channels.find((channel) => channel.name === name);
			if (match) {
				state.channels[name] = match.id;
				return match.id;
			}
			cursor = list.response_metadata?.next_cursor ?? "";
			if (!cursor) break;
		}
		throw new Error(`Slack has no channel #${name} that this token can see.`);
	}

	/** Slack's markup, as a person would read it: mentions, channels and links without the angle brackets. */
	async function readable(conn: Connection, text: string): Promise<string> {
		let out = text;
		for (const match of text.matchAll(/<@([A-Z0-9]+)>/g)) {
			const name = await nameOf(conn, match[1]);
			out = out.replace(match[0], name === "You" ? "@you" : `@${name}`);
		}
		return out.replace(/<#[A-Z0-9]+\|([^>]*)>/g, "#$1").replace(/<(https?:[^|>]+)\|([^>]+)>/g, "$2").replace(/<(https?:[^>]+)>/g, "$1");
	}

	const isNewer = (ts: string, than: string) => Number(ts) > Number(than);
	const newest = (messages: Message[], floor: string) => messages.reduce((max, m) => (isNewer(m.ts, max) ? m.ts : max), floor);
	const worthShowing = (m: Message) => !m.subtype || m.subtype === "thread_broadcast" || m.subtype === "bot_message";

	async function poll(): Promise<{ checked: number; delivered: number; problems: string[] }> {
		const conn = connection;
		if (!conn || busy) return { checked: 0, delivered: 0, problems: [] };
		busy = true;
		let delivered = 0;
		// One thread or channel that cannot be read must not stop the others.
		const problems: string[] = [];
		try {
			const tasks = vision.tasks.list();
			const refs = new Set(tasks.flatMap((task) => task.bindings.filter((b) => b.kind === "slack").map((b) => b.ref)));
			followed = 0;
			for (const ref of refs) {
				const parsed = parseSlack(ref);
				if (!parsed) continue;
				try {
				const seen = state.seen[ref];

				if ("thread" in parsed) {
					const { channel, ts } = parsed.thread;
					const replies = await call<{ messages: Message[] }>(conn.token, "conversations.replies", { channel, ts, oldest: seen ?? ts, limit: "100" });
					if (seen) {
						const where = `#${await channelName(conn, channel)}`;
						for (const reply of replies.messages.filter((m) => isNewer(m.ts, seen) && worthShowing(m))) {
							const who = await nameOf(conn, reply.user, reply.username ?? "Someone");
							vision.deliver(
								{ kind: "slack", ref },
								{ kind: "Message", who: `${who} · ${where}`, text: `“${clip(await readable(conn, reply.text ?? ""))}”`, note: "In a thread you follow." },
								{ wake: who !== "You" },
							);
							delivered += 1;
						}
					}
					// --- Asks: is the newest message in this thread someone else's? ---
					const fresh = replies.messages.filter((m) => worthShowing(m) && (!seen || isNewer(m.ts, seen)));
					const latest = fresh.sort((a, b) => Number(a.ts) - Number(b.ts)).at(-1);
					if (latest) {
						await askAboutThread(vision, {
							ref,
							firstLook: !seen,
							ts: latest.ts,
							mine: latest.user === conn.userId,
							who: () => nameOf(conn, latest.user, latest.username ?? "Someone"),
							where: () => channelName(conn, channel),
							text: () => readable(conn, latest.text ?? ""),
						});
					}

					state.seen[ref] = newest(replies.messages, seen ?? ts);
					followed += 1;
					continue;
				}

				const id = await channelId(conn, parsed.channel);
				// The first look starts from now: following a channel does not replay its history.
				const since = seen ?? (Date.now() / 1000).toFixed(6);
				const history = await call<{ messages: Message[] }>(conn.token, "conversations.history", { channel: id, oldest: since, limit: "100" });
				for (const posted of history.messages.filter((m) => isNewer(m.ts, since) && worthShowing(m)).reverse()) {
					const raw = posted.text ?? "";
					const who = await nameOf(conn, posted.user, posted.username ?? "Someone");
					if (who === "You") continue;
					const text = await readable(conn, raw);
					for (const task of tasks.filter((candidate) => candidate.bindings.some((b) => b.kind === "slack" && b.ref === ref))) {
						// What makes a channel message this task's business: you are mentioned, or it names the task or something it binds.
						const needles = [task.id, ...task.bindings.filter((b) => b.kind !== "slack").map((b) => (b.kind === "gitlab" ? (/![0-9]+$/.exec(b.ref)?.[0] ?? b.ref) : b.ref))];
						const hit = raw.includes(`<@${conn.userId}>`) ? "you" : needles.find((needle) => needle && mentions(text, needle));
						if (!hit) continue;
						vision.tasks.addEvent(
							task.id,
							{ kind: "Message", source: "slack", who: `${who} · #${parsed.channel}`, text: `“${clip(text)}”`, note: `Matched to this task: mentions ${hit}.` },
							{ wake: true },
						);
						askAboutMessage(vision, task.id, { ref, ts: posted.ts, who, channel: parsed.channel, text, reason: `mentions ${hit}` });
						delivered += 1;
					}
				}
				state.seen[ref] = newest(history.messages, since);
				followed += 1;
				} catch (error) {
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

	// What the chat assistant can read (./read.ts).
	threadTools<Connection>(vision, {
		connection: () => connection,
		parse: parseSlack,
		replies: async (conn, channel, ts) => (await call<{ messages: Message[] }>(conn.token, "conversations.replies", { channel, ts, limit: "200" })).messages,
		who: (conn, said) => nameOf(conn, said.user, said.username ?? "Someone"),
		channel: channelName,
		readable,
	});

	const every = Number(process.env.VISION_SLACK_POLL_MS ?? 30_000);
	const timer = setInterval(() => void poll().catch(() => undefined), every);
	timer.unref();
	vision.on("shutdown", () => clearInterval(timer));

	const status = () =>
		connection
			? { connected: true, team: connection.team, user: connection.user, followed, error: lastError || null }
			: { connected: false, team: null, user: null, followed: 0, error: null };

	vision.registerSource({
		id: "slack",
		label: "Slack threads and channels you follow",
		status: () => {
			if (!connection) return { on: false, detail: "Not connected. Add a token in Settings." };
			const count = followed === 1 ? "one thread or channel" : `${followed} threads and channels`;
			const detail = `Connected to ${connection.team} as ${connection.user}. Checks ${count} every ${Math.round(every / 1000)} seconds.`;
			return lastError ? { on: followed > 0, detail: `${detail} Problem: ${lastError}` } : { on: true, detail };
		},
	});

	vision.registerMethod("slack.status", status);
	vision.registerMethod("slack.test", async (p) => {
		try {
			const conn = await whoAmI(param(p, "token"));
			return { ok: true, sentence: `Connected to ${conn.team} as ${conn.user}.` };
		} catch (error) {
			return { ok: false, sentence: message(error) };
		}
	});
	vision.registerMethod("slack.connect", async (p) => {
		connection = await whoAmI(param(p, "token"));
		lastError = "";
		await poll().catch(() => undefined);
		return status();
	});
	vision.registerMethod("slack.disconnect", () => {
		connection = undefined;
		lastError = "";
		return status();
	});
	vision.registerMethod("slack.poll", () => poll());
	vision.registerMethod("slack.resolve", async (p) => {
		if (!connection) throw new Error("Slack is not connected. Add a token in Settings.");
		const parsed = parseSlack(param(p, "text"));
		if (!parsed) throw new Error("Paste a message's link to follow its thread, or write a channel as #name.");
		if ("thread" in parsed) {
			// Reading it once proves the token can see the thread.
			await call(connection.token, "conversations.replies", { channel: parsed.thread.channel, ts: parsed.thread.ts, limit: "1" });
			const name = await channelName(connection, parsed.thread.channel);
			return { ref: `${parsed.thread.channel}:${parsed.thread.ts}`, label: `#${name} thread, always` };
		}
		await channelId(connection, parsed.channel);
		saveJson(stateFile, state);
		return { ref: `#${parsed.channel}`, label: "channel, when related" };
	});
}
