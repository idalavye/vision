/**
 * A task's shown key: its Jira issue's key, given and found by it. Against a stand-in Jira that notes every request, so
 * none of this can be seen to write anything there. Nothing here reaches a real Jira.
 */
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { shownKey } from "./kernel/keys.js";
import { Store } from "./kernel/store.js";

interface Smoke {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
}

interface Bound {
	kind: string;
	ref: string;
	label: string;
}

interface Keyed {
	id: string;
	key: string;
	title: string;
	updatedAt: string;
	bindings: Bound[];
	flow: { text: string }[];
	asks: unknown[];
}

interface Read {
	ref: string;
	label: string;
	title: string;
	shared: { id: string; key: string; title: string }[];
}

function rule(check: Smoke["check"]): void {
	const bound = (kind: string, ref: string): Bound => ({ kind, ref, label: "" });
	check("a task with nothing bound goes by its id", shownKey("T-9", []) === "T-9");
	check("one Jira issue gives the key", shownKey("T-9", [bound("jira", "SAS-5555")]) === "SAS-5555");
	check("of several, the first bound gives it", shownKey("T-9", [bound("jira", "SAS-2"), bound("jira", "SAS-1")]) === "SAS-2");
	check("a ref bound in lower case is shown in upper case", shownKey("T-9", [bound("jira", "sas-5555")]) === "SAS-5555");
	check("other bindings give no key", shownKey("T-9", [bound("gitlab", "pay/api!482"), bound("session", "SAS-1"), bound("slack", "#x")]) === "T-9");
	check(
		"a link bound as written, or a task id, is not a key",
		shownKey("T-9", [bound("jira", "https://x.example.com/browse/SAS-1"), bound("jira", "T-3")]) === "T-9" && shownKey("T-9", [bound("jira", "T-3"), bound("jira", "SAS-7")]) === "SAS-7",
	);

	const store = new Store(":memory:");
	const task = store.createTask("Order");
	for (const [kind, ref] of [["gitlab", "!1"], ["jira", "SAS-1"], ["jira", "SAS-2"], ["jira", "SAS-3"]] as const) store.bind(task.id, { kind, ref, label: ref });
	const before = store.getTask(task.id);
	store.asks.open(task.id, "jira", { key: "a", text: "Answer on SAS-1", source: "jira", detail: { ref: "SAS-1" } });
	const changed = store.setKey(task.id, { ref: "SAS-9", label: "Open" });
	const refs = (of: typeof changed) => of?.bindings.map((b) => `${b.kind} ${b.ref}`).join();
	check("changing the key replaces the first issue in its place and leaves the rest", refs(changed) === "gitlab !1,jira SAS-9,jira SAS-2,jira SAS-3" && changed?.key === "SAS-9", refs(changed));
	check("and settles what was asked about the old one", changed?.asks.length === 0, changed?.asks);
	check("a new key does not move the task in the lists", changed?.updatedAt !== undefined && changed.id === before?.id && changed.last === before.last);
	const raised = store.setKey(task.id, { ref: "SAS-3", label: "" });
	check("a key already bound further down moves up, and is not bound twice", refs(raised) === "gitlab !1,jira SAS-3,jira SAS-2" && raised?.key === "SAS-3" && raised.bindings[1]?.label === "SAS-3", raised?.bindings);
	const removed = store.setKey(task.id, null);
	check("removing the key takes only that issue; the next one then names the task", refs(removed) === "gitlab !1,jira SAS-2" && removed?.key === "SAS-2", refs(removed));
	store.close();
}

export async function smokeKeys({ call, check }: Smoke): Promise<void> {
	rule(check);

	const seen: string[] = [];
	let hold: (() => void) | undefined;
	let holding = false;
	const server = createServer((request, response) => {
		seen.push(`${request.method} ${request.url}`);
		const reply = (status: number, body: unknown) => response.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(body));
		const path = new URL(request.url ?? "/", "http://stand-in").pathname.slice("/rest/api/2".length);
		if (path === "/myself") return void reply(200, { name: "you", key: "U1", displayName: "You Yourself" });
		const [, key = "", tail] = /^\/issue\/([^/]+)(\/comment)?$/.exec(path) ?? [];
		if (!/^KEY-[1-8]$/.test(key)) return void reply(404, {});
		if (tail) return void reply(200, { total: 0, comments: [] });
		const answer = () => reply(200, { key, fields: { summary: `Summary of ${key}`, status: { name: "Open", statusCategory: { key: "new" } }, project: { name: "Keys" } } });
		// One issue can be kept waiting, to change a task while Jira is still being read.
		if (key === "KEY-8" && holding) hold = answer;
		else answer();
	});
	await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
	const address = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
	const refused = (promise: Promise<unknown>) =>
		promise.then(
			() => "resolved",
			(error: Error) => error.message,
		);
	const get = (id: string) => call<Keyed>("tasks.get", { id });
	const count = async () => (await call<unknown[]>("tasks.list")).length;
	const create = (title: string, jiraKey?: string) => call<Keyed>("tasks.create", { title, ...(jiraKey === undefined ? {} : { jiraKey }) });

	try {
		await call("jira.disconnect");

		// Not connected: a key is only a label.
		const plain = await create("No key");
		check("tasks carry a key, which is the id without a Jira issue", plain.key === plain.id && (await call<Keyed[]>("tasks.list")).every((task) => task.key.length > 0), plain);
		const typed = await create("Typed", " sas-5555 ");
		check("create with a key binds the issue and names the task by it, with Jira not connected", typed.key === "SAS-5555" && /^T-\d+$/.test(typed.id) && typed.bindings.length === 1 && typed.bindings[0]?.ref === "SAS-5555" && typed.bindings[0].label === "", typed);
		const linked = await create("Linked", "https://yourteam.atlassian.net/browse/sas-6000?focusedCommentId=1");
		check("create with an issue's link does the same", linked.key === "SAS-6000" && linked.bindings[0]?.ref === "SAS-6000", linked);
		const empty = await create("Empty field", "  ");
		check("an empty field makes a task without a key", empty.key === empty.id && empty.bindings.length === 0, empty);
		const before = await count();
		const nonsense = await refused(create("Refused", "the refund one"));
		const ownId = await refused(create("Refused", "t-3"));
		check(
			"text that is not a key or a link is refused in words and creates nothing",
			nonsense === "“the refund one” is not a Jira key or issue link. Write a key like SAS-5555, or paste the issue's link." && ownId === "T-3 is a task's own id, not a Jira key." && (await count()) === before,
			[nonsense, ownId],
		);

		// Set, change and remove on a task that exists.
		await call("tasks.bind", { id: plain.id, kind: "gitlab", ref: "pay/api!1" });
		const set = await call<Keyed>("tasks.setKey", { id: plain.id, jiraKey: "sas-7000" });
		check("a key is set on an existing task", set.id === plain.id && set.key === "SAS-7000", set);
		const changed = await call<Keyed>("tasks.setKey", { id: plain.id, jiraKey: "SAS-7001" });
		check("changed, the old issue's binding is replaced and the others stay", changed.key === "SAS-7001" && changed.bindings.map((b) => b.ref).join() === "pay/api!1,SAS-7001", changed.bindings);
		const bad = await refused(call("tasks.setKey", { id: plain.id, jiraKey: "nope" }));
		check("bad text is refused and leaves the key", bad.startsWith("“nope” is not a Jira key") && (await get(plain.id)).key === "SAS-7001", bad);
		const gone = await call<Keyed>("tasks.setKey", { id: plain.id, jiraKey: "" });
		check("removed, the task goes by its id again", gone.key === plain.id && gone.bindings.map((b) => b.ref).join() === "pay/api!1", gone);
		check("setKey on an unknown task is an error", (await refused(call("tasks.setKey", { id: "T-999999", jiraKey: "SAS-1" }))) === "No task T-999999");

		// Found by key wherever an id is taken.
		check("tasks.get finds a task by its key, in any case", (await get("Sas-5555")).id === typed.id && (await get(typed.id.toLowerCase())).id === typed.id);
		const state = await call<Keyed & { state: string }>("tasks.setState", { id: "sas-5555", state: "waiting" });
		check("so does tasks.setState", state.id === typed.id && state.state === "waiting");
		await call("tasks.bind", { id: "sas-5555", kind: "session", ref: "keys-session" });
		const unbound = await call<Keyed>("tasks.unbind", { id: "SAS-5555", kind: "session", ref: "keys-session" });
		check("so do tasks.bind and tasks.unbind", unbound.id === typed.id && !unbound.bindings.some((b) => b.kind === "session"), unbound.bindings);
		const noted = await call<Keyed & { asks: { id: number }[] }>("tasks.addEvent", { id: "sas-5555", kind: "Note", who: "You", text: "Waiting.", source: "you", wake: true });
		check("so does tasks.addEvent", noted.id === typed.id && noted.flow.at(-1)?.text === "Waiting.");
		const settled = await call<Keyed>("tasks.settleAsk", { id: "sas-5555", ask: noted.asks[0]?.id });
		check("so does tasks.settleAsk", settled.id === typed.id && settled.asks.length === 0, settled.asks);
		check("so does tasks.markSeen", (await call<Keyed>("tasks.markSeen", { id: "sas-5555" })).id === typed.id);
		check("so does tasks.setKey", (await call<Keyed>("tasks.setKey", { id: "sas-5555", jiraKey: "SAS-5555" })).id === typed.id);
		const suggest = await refused(call("tasks.dismissSuggestion", { id: "sas-5555", suggestion: 999999 }));
		check("so do the suggestion methods", suggest === `No suggestion 999999 on ${typed.id}`, suggest);
		const pieces = await call<{ pieces: unknown[] }>("delegation.get", { taskId: "sas-5555" });
		check("so does delegation.get", Array.isArray(pieces.pieces));

		const hook = await call<{ url: string; token: string }>("webhooks.info");
		const post = async (task: string) => {
			const response = await fetch(hook.url, { method: "POST", headers: { Authorization: `Bearer ${hook.token}` }, body: JSON.stringify({ task, text: "From a webhook.", wake: false }) });
			return { status: response.status, body: (await response.json()) as { delivered?: string[]; error?: string } };
		};
		const delivered = await post("sas-5555");
		check("a webhook may name the task by its key", delivered.status === 200 && delivered.body.delivered?.join() === typed.id && (await get(typed.id)).flow.at(-1)?.text === "From a webhook.", delivered);

		// Two tasks with one key.
		const twin = await create("Twin", "SAS-5555");
		const read = await call<Read>("tasks.readKey", { jiraKey: "sas-5555", id: twin.id });
		check("two tasks may share a key, and reading it says who else has it", twin.key === "SAS-5555" && read.shared.map((t) => t.id).join() === typed.id, read);
		const both = `SAS-5555 is the key of several tasks: ${typed.id} “Typed”, ${twin.id} “Twin”. Use one of those ids.`;
		const ambiguous = [await refused(get("sas-5555")), await refused(call("tasks.setState", { id: "SAS-5555", state: "done" })), await refused(call("tasks.delete", { id: "SAS-5555" }))];
		check("a key several tasks have lists them instead of picking one", ambiguous.every((said) => said === both) && (await get(typed.id)).id === typed.id && (await get(twin.id)).key === "SAS-5555", ambiguous);
		const hooked = await post("SAS-5555");
		check("a webhook is told the same, with 409", hooked.status === 409 && hooked.body.error === both, hooked);
		await call("tasks.delete", { id: twin.id });
		await call("tasks.setKey", { id: linked.id, jiraKey: "SAS-6001" });
		const deleted = await call<{ id: string }>("tasks.delete", { id: "sas-6001" });
		check("tasks.delete takes a key too, and answers with the id", deleted.id === linked.id && (await refused(get(linked.id))) === `No task ${linked.id}`, deleted);

		// Connected: the same resolver reads the issue.
		await call("jira.connect", { address, token: "pat-keys" });
		const real = await call<Read>("tasks.readKey", { jiraKey: `${address}/browse/key-1` });
		check("connected, a link is read from Jira with its status and summary", real.ref === "KEY-1" && real.label === "Open" && real.title === "Summary of KEY-1" && real.shared.length === 0, real);
		const made = await create("From Jira", "key-2");
		check("and a task created with it is labelled", made.key === "KEY-2" && made.bindings[0]?.label === "Open", made.bindings);
		const rekeyed = await call<Keyed>("tasks.setKey", { id: "key-2", jiraKey: "KEY-3" });
		check("as is one whose key changes", rekeyed.key === "KEY-3" && rekeyed.bindings.map((b) => `${b.ref} ${b.label}`).join() === "KEY-3 Open", rekeyed.bindings);
		const count2 = await count();
		const missing = await refused(create("Missing", "KEY-404"));
		const elsewhere = await refused(call("tasks.setKey", { id: made.id, jiraKey: "https://other.example.com/browse/KEY-1" }));
		check("an issue Jira does not have, or another site's link, is refused and changes nothing", missing === "No issue KEY-404, or this account cannot see it." && elsewhere.startsWith("That link is on other.example.com;") && (await count()) === count2 && (await get(made.id)).key === "KEY-3", [missing, elsewhere]);

		const racing = await create("Racing", "KEY-8");
		await call("tasks.bind", { id: racing.id, kind: "jira", ref: "KEY-8", label: "Old" });
		holding = true;
		const round = call("jira.poll");
		for (let waited = 0; !hold && waited < 5_000; waited += 10) await new Promise((resolve) => setTimeout(resolve, 10));
		await call("tasks.setKey", { id: racing.id, jiraKey: "" });
		holding = false;
		hold?.();
		await round;
		check("a key removed while Jira is being read stays removed", hold !== undefined && (await get(racing.id)).key === racing.id, (await get(racing.id)).bindings);

		await call("tasks.setKey", { id: made.id, jiraKey: "" });
		check("none of it sent Jira anything but reads", seen.length > 0 && seen.every((line) => line.startsWith("GET ")), seen.filter((line) => !line.startsWith("GET ")));
		for (const id of [plain.id, typed.id, empty.id, made.id, racing.id]) await call("tasks.delete", { id });
	} finally {
		await call("jira.disconnect");
		server.close();
		server.closeAllConnections();
	}
}
