/**
 * Jira, against a stand-in that answers as Jira Cloud (REST v3, Basic, document bodies) under /rest/api/3 and as Jira
 * Data Center (REST v2, Bearer, wiki markup) under /rest/api/2. Nothing here reaches a real Jira.
 */
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";

interface Smoke {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
	dataDir: string;
}

const EMAIL = "you@example.com";
const CLOUD_TOKEN = "jira-cloud-secret";
const PAT = "jira-pat-secret";

const you = { accountId: "acc-you", displayName: "You Yourself" };
const elif = { accountId: "acc-elif", displayName: "Elif" };
const dcYou = { name: "yyourself", key: "JIRAUSER1", displayName: "You Yourself" };
const dcElif = { name: "elif", key: "JIRAUSER2", displayName: "Elif" };

type Person = Record<string, string>;
interface Issue {
	summary: string;
	status: { name: string; statusCategory: { key: string } };
	assignee: Person | null;
	histories: { id: string; author: Person; created: string; items: Record<string, string | null>[] }[];
	comments: { id: string; author: Person; created: string; body: unknown }[];
}

const TODO = { name: "To Do", statusCategory: { key: "new" } };
const DOING = { name: "In Progress", statusCategory: { key: "indeterminate" } };
const DONE = { name: "Done", statusCategory: { key: "done" } };

let clock = Date.now() - 3_600_000;
let serial = 10_000;
/** A moment after the last one, written as Jira writes it. */
const now = () => new Date((clock += 1000)).toISOString().replace("Z", "+0000");

const issue = (summary: string): Issue => ({ summary, status: TODO, assignee: null, histories: [], comments: [] });
const change = (on: Issue, author: Person, ...items: Record<string, string | null>[]) => void on.histories.push({ id: String((serial += 1)), author, created: now(), items });
const move = (on: Issue, author: Person, to: typeof TODO) => {
	change(on, author, { field: "status", fromString: on.status.name, toString: to.name });
	on.status = to;
};
const comment = (on: Issue, author: Person, body: unknown) => {
	const id = String((serial += 1));
	on.comments.push({ id, author, created: now(), body });
	return id;
};
const doc = (...content: unknown[]) => ({ type: "doc", version: 1, content: [{ type: "paragraph", content }] });
const words = (text: string) => ({ type: "text", text });
const at = (id: string, name: string) => ({ type: "mention", attrs: { id, text: `@${name}` } });

export async function smokeJira({ call, check, dataDir }: Smoke): Promise<void> {
	const issues: Record<string, Issue> = { "DEMO-1": issue("Refund fails on partial capture"), "DEMO-2": issue("Retry the settlement job"), "DEMO-5": issue("Rounding in the FX report") };
	const first = issues["DEMO-1"] as Issue;
	const second = issues["DEMO-2"] as Issue;
	comment(first, elif, doc(words("Seen this on staging.")));
	change(first, elif, { field: "priority", fromString: "Low", toString: "Medium" });

	let expired = false;
	let seenHeader = "";
	const writes: string[] = [];
	const server = createServer((request, response) => {
		const reply = (status: number, body: unknown) => response.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(body));
		const url = new URL(request.url ?? "/", "http://stand-in");
		if (request.method !== "GET") writes.push(`${request.method} ${url.pathname}`);
		const version = /^\/rest\/api\/([23])\//.exec(url.pathname)?.[1];
		if (!version) return void reply(404, {});
		seenHeader = request.headers.authorization ?? "";
		const wanted = version === "3" ? `Basic ${Buffer.from(`${EMAIL}:${CLOUD_TOKEN}`).toString("base64")}` : `Bearer ${PAT}`;
		const path = url.pathname.slice("/rest/api/2".length);
		const signedIn = seenHeader === wanted && !expired;
		if (path === "/myself") return void (signedIn ? reply(200, { ...(version === "3" ? you : dcYou), emailAddress: EMAIL }) : reply(401, {}));
		// As Cloud does with a dead token: the issue is simply not there.
		if (!signedIn) return void reply(404, { errorMessages: ["Issue does not exist or you do not have permission to see it."] });
		if (path === "/user") return void reply(200, url.searchParams.get("username") === "mert" ? { name: "mert", displayName: "Mert Demir" } : {});
		const [, key = "", tail] = /^\/issue\/([^/]+)(\/comment)?$/.exec(path) ?? [];
		const found = issues[key.toUpperCase()];
		if (!found) return void reply(404, { errorMessages: ["Issue does not exist or you do not have permission to see it."] });
		if (tail) {
			const newestFirst = url.searchParams.get("orderBy") === "-created";
			const ordered = newestFirst ? [...found.comments].reverse() : found.comments;
			const from = Number(url.searchParams.get("startAt") ?? 0);
			return void reply(200, { startAt: from, total: ordered.length, comments: ordered.slice(from, from + Number(url.searchParams.get("maxResults") ?? 50)) });
		}
		const { summary, status, assignee, histories } = found;
		reply(200, {
			key: key.toUpperCase(),
			fields: { summary, status, assignee, project: { name: "Demo Project" } },
			...(url.searchParams.get("expand") === "changelog" ? { changelog: { total: histories.length, histories: [...histories].reverse() } } : {}),
		});
	});
	await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
	const address = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
	const refusal = (promise: Promise<unknown>) =>
		promise.then(
			() => "resolved",
			(error: Error) => error.message,
		);

	interface Flowed {
		id: string;
		state: string;
		bindings: { kind: string; ref: string; label: string; url?: string }[];
		asks: { id: number; key: string; text: string; source: string; openedAt: string; detail: { ref?: string; excerpt?: string; url?: string } }[];
		flow: { kind: string; source: string; who: string; text: string; note: string | null; detail: { ref?: string; project?: string; url?: string } | null }[];
	}
	interface Round {
		checked: number;
		delivered: number;
		problems: string[];
	}
	const poll = () => call<Round>("jira.poll");

	try {
		const bad = await call<{ ok: boolean; sentence: string }>("jira.test", { address, email: EMAIL, token: "wrong" });
		check("Jira reports a refused token", !bad.ok && bad.sentence.startsWith("Jira didn't accept this email and API token."), bad.sentence);
		const unmailed = await call<{ ok: boolean; sentence: string }>("jira.test", { address: "https://demo.atlassian.net", token: CLOUD_TOKEN });
		check("a Jira Cloud address without an email says what is missing", !unmailed.ok && unmailed.sentence === "Jira Cloud needs your account's email beside the API token.", unmailed.sentence);

		// Bound before Jira is connected, as a binding from before pages were kept is.
		const early = (await call<Flowed>("tasks.create", { title: "Jira, before connecting" })).id;
		await call("tasks.bind", { id: early, kind: "jira", ref: "DEMO-2" });
		const earlyPage = async () => (await call<Flowed>("tasks.get", { id: early })).bindings[0]?.url;
		const unlinked = await earlyPage();

		const status = await call<{ connected: boolean; name: string; deployment: string }>("jira.connect", { address, email: EMAIL, token: CLOUD_TOKEN });
		check("an issue bound before gets its page on the next look", unlinked === undefined && (await earlyPage()) === `${address}/browse/DEMO-2`, [unlinked, await earlyPage()]);
		await call("tasks.unbind", { id: early, kind: "jira", ref: "DEMO-2" });
		check("jira.connect says who the token is", status.connected && status.name === "You Yourself" && status.deployment === "cloud", status);
		check("with an email, the token goes out as Basic", seenHeader === `Basic ${Buffer.from(`${EMAIL}:${CLOUD_TOKEN}`).toString("base64")}`);
		const who = await call<{ ok: boolean; sentence: string }>("jira.test", { address, email: EMAIL, token: CLOUD_TOKEN });
		check("jira.test says who in one sentence, without the email", who.ok && who.sentence.startsWith("Connected as You Yourself on 127.0.0.1:") && !who.sentence.includes(EMAIL), who.sentence);

		const linked = await call<{ ref: string; label: string }>("jira.resolve", { text: `${address}/browse/demo-1?focusedCommentId=7&page=x#comment-7` });
		const typed = await call<{ ref: string; label: string }>("jira.resolve", { text: " demo-1 " });
		const board = await call<{ ref: string }>("jira.resolve", { text: `${address}/jira/software/projects/DEMO/boards/1?selectedIssue=DEMO-2` });
		check("an issue's link resolves to its key and status", linked.ref === "DEMO-1" && linked.label === "To Do" && board.ref === "DEMO-2", linked);
		check("so does a bare key in any case", typed.ref === "DEMO-1" && typed.label === "To Do", typed);
		const wrong = await refusal(call("jira.resolve", { text: "DEMO-99" }));
		const elsewhere = await refusal(call("jira.resolve", { text: "https://other.example.com/browse/DEMO-1" }));
		const nonsense = await refusal(call("jira.resolve", { text: "the refund one" }));
		check(
			"a wrong key, another site's link and nonsense are refused in words",
			wrong === "No issue DEMO-99, or this account cannot see it." && elsewhere.startsWith("That link is on other.example.com;") && nonsense.startsWith("Paste the issue's link"),
			[wrong, elsewhere, nonsense],
		);

		const task = (await call<Flowed>("tasks.create", { title: "Jira" })).id;
		for (const ref of ["DEMO-404", "DEMO-1", "DEMO-2"]) await call("tasks.bind", { id: task, kind: "jira", ref });
		const get = () => call<Flowed>("tasks.get", { id: task });
		const linked1 = (await get()).bindings.map((binding) => binding.url);
		check("a bound issue carries its page, also one Jira does not know", linked1.join() === ["DEMO-404", "DEMO-1", "DEMO-2"].map((key) => `${address}/browse/${key}`).join(), linked1);
		const events = async () => (await get()).flow.filter((event) => event.source === "jira");
		const label = async (ref: string) => (await get()).bindings.find((binding) => binding.ref === ref)?.label;

		const look = await poll();
		check("the first look at an issue replays nothing", look.delivered === 0 && (await events()).length === 0 && (await get()).asks.length === 0, look);
		check("and labels each binding with its status", (await label("DEMO-1")) === "To Do" && (await label("DEMO-2")) === "To Do");
		const source = async () => (await call<{ id: string; on: boolean; detail: string }[]>("sources.list")).find((s) => s.id === "jira");
		const watching = await source();
		check(
			"an unreadable issue is reported and does not stop the others",
			look.problems.some((p) => p === "No issue DEMO-404, or this account cannot see it.") && look.checked >= 2 && watching?.on === true && watching.detail.includes("Problem:"),
			watching?.detail,
		);

		move(first, elif, DOING);
		change(first, elif, { field: "assignee", from: null, fromString: null, to: you.accountId, toString: you.displayName });
		first.assignee = you;
		comment(first, elif, doc(words("Ask "), at("acc-mert", "Mert"), words(" too: "), { type: "inlineCard", attrs: { url: "https://example.com/log" } }));
		const rounds = [await poll(), await poll(), await poll()];
		const heard = await events();
		check(
			"a status change, an assignee change and a comment each arrive once",
			rounds.map((r) => r.delivered).join() === "3,0,0" && heard.map((e) => e.kind).join() === "Status,Assignee,Comment",
			heard.map((e) => e.text),
		);
		check(
			"they read as sentences, with who did it",
			heard[0]?.text === "DEMO-1 moved from To Do to In Progress." && heard[0].who === "Elif" && heard[1]?.text === "DEMO-1 is assigned to you." && heard[2]?.text === "“Ask @Mert too: https://example.com/log”" && heard[2].note === "On DEMO-1 Refund fails on partial capture",
			heard,
		);
		check(
			"each carries the issue, its project and where to open it",
			heard.every((e) => e.detail?.ref === "DEMO-1" && e.detail.project === "Demo Project" && e.detail.url?.startsWith(`${address}/browse/DEMO-1`)),
			heard[2]?.detail,
		);
		check("the label follows the status, and nothing here wakes the task", (await label("DEMO-1")) === "In Progress" && (await get()).state === "later" && (await get()).asks.length === 0);

		move(second, you, DOING);
		comment(second, you, doc(words("Taking this.")));
		change(second, elif, { field: "priority", fromString: "Medium", toString: "Highest" }, { field: "duedate", from: null, fromString: null, to: "2026-12-10", toString: "2026-12-10 00:00:00.0" }, { field: "description", fromString: "a", toString: "b" });
		const quiet = await poll();
		const more = (await events()).slice(heard.length);
		check(
			"your own comment and status change are skipped; priority and due date arrive",
			quiet.delivered === 2 && more.map((e) => e.text).join(" ") === "DEMO-2 priority changed from Medium to Highest. DEMO-2 is due 2026-12-10." && (await label("DEMO-2")) === "In Progress",
			more.map((e) => e.text),
		);

		const mention = comment(first, elif, doc(at(you.accountId, "You Yourself"), words(" can you check the rounding?")));
		await poll();
		await poll();
		const asked = await get();
		const ask = asked.asks[0];
		check(
			"a mention opens one ask and wakes the task",
			asked.state === "waiting" && asked.asks.length === 1 && ask?.text === "Answer Elif on DEMO-1" && ask.source === "jira" && ask.detail.ref === "DEMO-1" && ask.detail.excerpt === "@you can you check the rounding?" && ask.detail.url === `${address}/browse/DEMO-1?focusedCommentId=${mention}`,
			asked.asks,
		);
		check("and arrives as a Mention", (await events()).at(-1)?.kind === "Mention" && (await events()).at(-1)?.text === "“@you can you check the rounding?”");
		comment(first, you, doc(words("Checked, it rounds half up.")));
		await poll();
		check("your reply settles it", (await get()).asks.length === 0 && (await get()).state === "later", (await get()).asks);

		comment(first, elif, doc(at(you.accountId, "You Yourself"), words(" one more?")));
		await poll();
		await call("tasks.settleAsk", { id: task, ask: (await get()).asks[0]?.id });
		await poll();
		check("settled by hand, it does not come back", (await get()).asks.length === 0 && (await get()).state === "later", (await get()).asks);

		move(first, elif, DONE);
		await poll();
		move(first, elif, DOING);
		await poll();
		const reopened = await get();
		check("someone else reopening your issue asks", reopened.state === "waiting" && reopened.asks.map((a) => a.text).join() === "Look at DEMO-1: Elif reopened it", reopened.asks);
		await poll();
		check("and keeps asking until you act", (await get()).asks.length === 1);
		comment(first, you, doc(words("On it.")));
		await poll();
		check("your comment settles the reopening", (await get()).asks.length === 0 && (await get()).state === "later", (await get()).asks);

		expired = true;
		const dead = await poll();
		const off = await source();
		check("a token that stopped working turns the source off and says so", dead.checked === 0 && off?.on === false && off.detail.includes("Jira didn't accept this email and API token."), off?.detail);
		expired = false;

		const data = await call<{ connected: boolean; deployment: string; user: string }>("jira.connect", { address, token: PAT });
		check("without an email it is Data Center, and the token goes out as Bearer", data.connected && data.deployment === "datacenter" && data.user === "yyourself" && seenHeader === `Bearer ${PAT}`, data);
		const third = issues["DEMO-5"] as Issue;
		const other = (await call<Flowed>("tasks.create", { title: "Jira Data Center" })).id;
		await call("tasks.bind", { id: other, kind: "jira", ref: "DEMO-5" });
		await poll();
		change(third, dcElif, { field: "assignee", from: null, fromString: null, to: dcYou.key, toString: dcYou.displayName });
		third.assignee = dcYou;
		comment(third, dcElif, "h3. Question\n*Please* look, [~yyourself]: [the log|https://example.com/log] and {{round_half_up}} with [~mert].");
		comment(third, dcYou, "unrelated, written before the next one");
		comment(third, dcElif, "[~yyourself] still there?");
		await poll();
		await poll();
		const there = await call<Flowed>("tasks.get", { id: other });
		const said = there.flow.filter((event) => event.source === "jira");
		check(
			"wiki markup reads as words, with names for mentions",
			said[1]?.text === "“Question Please look, @you: the log and round_half_up with @Mert Demir.”" && said[0]?.text === "DEMO-5 is assigned to you.",
			said.map((e) => e.text),
		);
		check("only the mention you have not commented after is asked", there.asks.map((a) => a.detail.excerpt).join() === "@you still there?", there.asks);

		const flows = JSON.stringify([await get(), await call("tasks.get", { id: other }), await call("jira.status"), await call("sources.list")]);
		const kept = readFileSync(join(dataDir, "extension-data", "jira", "state.json"), "utf8");
		const secrets = [EMAIL, CLOUD_TOKEN, PAT, Buffer.from(`${EMAIL}:${CLOUD_TOKEN}`).toString("base64")];
		check("neither a token nor the email is stored, put in an event or reported", secrets.every((secret) => !flows.includes(secret) && !kept.includes(secret)));
		check("Jira is only ever read", writes.length === 0, writes);

		const gone = await call<{ connected: boolean }>("jira.disconnect");
		const unbound = await refusal(call("jira.resolve", { text: "DEMO-1" }));
		check("disconnecting keeps the pages already known", (await get()).bindings.every((binding) => binding.url === `${address}/browse/${binding.ref}`), (await get()).bindings);
		check("disconnecting stops reading", !gone.connected && (await source())?.on === false && unbound === "Jira is not connected. Add a token in Settings." && (await poll()).checked === 0, unbound);
	} finally {
		server.close();
	}
}
