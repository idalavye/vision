# Writing an extension

An extension is a module whose default export takes the Vision API and registers what it brings. It is the same shape
pi uses:

```ts
import type { VisionAPI } from "vision-core/api";

export default function (vision: VisionAPI) {
	vision.registerSource({
		id: "hello",
		label: "Hello",
		status: () => ({ on: true, detail: "Says hello on every event" }),
	});
	vision.on("task.event", ({ task, event }) => {
		vision.log(`${task.id} got “${event.kind}” from ${event.source}`);
	});
}
```

Read [kernel.md](kernel.md) first for what a task, a binding and an event are.

## Where an extension lives

| Kind | Where | Loaded |
|---|---|---|
| Yours | `<data folder>/extensions/<name>.ts`, `.js` or `.mjs`, or `<name>/index.ts`, `.js` or `.mjs` | After the built-in ones, in name order |
| Built-in | `core/src/extensions/`, listed in `BUILT_IN` in `core/src/main.ts` | First, in list order |

The data folder is `~/.vision` unless `VISION_DATA_DIR` says otherwise. The file or folder
name is the extension's id: lower-case letters, digits and dashes. Files and folders starting with a dot are skipped.

Node runs TypeScript files directly by stripping the types, so a `.ts` extension needs no build step. That only works
for syntax that can be erased: no `enum`, no `namespace`, no constructor parameter properties. `import type` lines are
erased too, so `vision-core/api` does not need to be installed for the extension to run. To get the types in your
editor, point a `paths` entry at this repository:

```json
{ "compilerOptions": { "paths": { "vision-core/api": ["/path/to/vision/core/src/api.ts"] } } }
```

An extension may be `async`. The kernel waits for it before loading the next one.

**An extension runs inside the core with your permissions.** It can read your files and reach the network. There is no
sandbox. Read an extension before you install it.

## The API

### `vision.id`, `vision.dataDir`, `vision.home`, `vision.log`

`id` is the extension's id. `dataDir` is a folder of its own, `<data folder>/extension-data/<id>`, created the first
time it is read. `home` is the data folder itself, for a file the engineer writes by hand. `log` writes to the core's stderr, prefixed with the id.

### `vision.tasks`

| Call | Returns |
|---|---|
| `list()` | Task summaries, newest change first |
| `get(id)` | The task with its `flow`, or `undefined` |
| `create(title, state?)` | The new task. `state` defaults to `later`. |
| `find(typed)` | The ids a typed id or key means: one, none, or every task that shares the key. |
| `readKey(text, own?)` | `{ ref, label, title, shared }` for an issue key or link. Throws a sentence when it is neither. |
| `setKey(id, { ref, label } \| null)` | The task. Sets, changes or (`null`) removes the binding its key comes from. |
| `setState(id, state)` | The task, or `undefined` if there is none |
| `bind(id, { kind, ref, label, url? })` | The task. Binding the same `kind` and `ref` again updates the label, and the `url` when you give one. |
| `unbind(id, kind, ref)` | The task |
| `boundTo(kind, ref)` | The ids of every task that binds this thing. `ref` matches without regard to case. |
| `addEvent(id, event, { wake? })` | The task. Writes one event into one task. |
| `suggest(id, suggestion)` | The task. Proposes something it could bind. |
| `withdrawSuggestion(id, kind, ref)` | The task. Takes a proposal of yours back. |

Every change tells the app, so the window updates on its own.

A summary's `id` is what every call takes; its `key` is what to call the task in text a person reads (see
[kernel.md](kernel.md#the-model)). Take what a person typed through `find` first.

### Suggestions

A suggestion is something a task could bind. The task screen offers it with **Bind** and a dismiss control; nothing is
bound until the engineer presses one of them.

```ts
vision.tasks.suggest(taskId, {
	kind: "gitlab",
	ref: "payments/api!41",
	label: "open",
	title: "Cap the retry backoff",
	reason: "Mentions PAY-1312",
	because: { kind: "jira", ref: "PAY-1312" },
	at: mr.created_at,
});
// Later, when it no longer applies:
vision.tasks.withdrawSuggestion(taskId, "gitlab", "payments/api!41");
```

- `kind`, `ref` and `label` are the binding it becomes. `title` is the thing's own name and `reason` a few words on why.
- `because` is the binding that led you to it: removing that binding removes the suggestion.
- `at` (ISO 8601) orders the list, newest first.
- Calling `suggest` on every poll is safe. It does nothing for a thing the task already binds or has dismissed, or that
  another extension is already offering; the returned task's `suggestions` says what is offered.
- Withdraw what stops applying, from how things stand now rather than from what just happened. You can withdraw only
  your own (`source` is your id).
- Keep the list short. The built-in GitLab extension offers at most five per task.
- A suggestion is no event: it writes nothing into the flow, wakes nothing and sends no `task.changed`.

### `vision.deliver(target, event, options?)`

The call most extensions exist for. It routes something that happened outside to every task that binds the thing:

```ts
const reached = vision.deliver(
	{ kind: "gitlab", ref: "!482" },
	{ kind: "Reply", who: "Elif", text: "Does the retry cover a 502 from the provider?" },
	{ wake: true },
);
```

It returns the ids of the tasks it reached, which is an empty list when no task binds the thing. `wake: true` moves a
parked task back to "waiting on you"; use it for things that need the engineer and leave it off for things that only
inform. The engineer sees it as an ask, "Look at: …", and settles it by hand. If you can tell when the thing is done,
open asks of your own instead.

An event is `{ kind, who, text, note?, detail?, source?, at? }`. `source` defaults to the binding kind for `deliver` and
to the extension's id for `tasks.addEvent`. `at` is ISO 8601 and defaults to now. `detail` is a JSON object of your own
for facts that do not belong in the words. The kernel stores it and returns it with the event; never put a token in it.

The app reads one shape of it, from `gitlab`'s events. All of them carry `ref` and `project`; the rest is on comments:

| Field | Meaning |
|---|---|
| `ref` | The merge request's binding ref. |
| `project` | The repository's full path, `group/subgroup/name`. The flow shows the name, and the path on hover. |
| `discussion` | The id of the discussion the note is in. |
| `place` | `path/file.ts:83`, or `General`. |
| `answers` | `{ who, excerpt }` of the note before it. Absent on the first note of a discussion. |

With these the task's flow shows the repository, what a reply answers, and a click opens that thread.

`jira`'s events use the same shape: `ref` is the issue key, `project` the project's name (shown whole), and `url` the
issue's page, or the comment on it. An ask from `jira` whose `detail.url` is an http(s) address gets an **Open issue**
button.

### `vision.asks`

An ask says what a task is waiting on the engineer for. [kernel.md](kernel.md) has how asks move a task.

| Call | What it does |
|---|---|
| `open(taskId, ask)` | Opens an ask, or refreshes the one with this key |
| `settle(taskId, key)` | The thing is done |
| `replaceWake()` | You open your own asks: from now on `wake` on your events does nothing |

```ts
vision.asks.replaceWake(); // once, while loading

for (const taskId of vision.tasks.boundTo("github", "owner/name")) {
	if (pull.reviewRequested) {
		vision.asks.open(taskId, {
			key: `review:${pull.number}`,
			text: `Review #${pull.number} for ${pull.author}`,
			mark: pull.headSha,
			source: "github",
			detail: { ref: "owner/name", excerpt: pull.title },
		});
	} else vision.asks.settle(taskId, `review:${pull.number}`);
}
```

- `key` is yours and stable. Calling `open` on every poll is safe and does not duplicate anything.
- `text` is one plain sentence: what is expected and where. Backticks mark a file and line.
- `mark` says which occurrence this is. Give it something that changes when there is something new, or an ask the
  engineer settled by hand never comes back.
- `at` is since when (ISO 8601, default now). `source` picks the glyph and defaults to your id.
- `detail.ref` should be the binding's ref: unbinding it then settles the ask, when `source` is the binding's kind.
- Work asks out from how things stand now, not from what just happened, so a missed poll corrects itself. Do not open
  one from old state on a task that is `done`: it would bring the task back.

### `vision.on(event, handler)`

| Event | Payload |
|---|---|
| `task.event` | `{ task, event, woke }`: an event was written into a task's flow, by anyone |
| `task.changed` | `{ id }`: a task was created, bound, unbound or changed state |
| `task.deleted` | `{ id, bindings }`: the engineer deleted a task, and this is what it bound |
| `shutdown` | The core is stopping. Close what you opened. This one is awaited. |

A handler that throws is logged and skipped.

An extension cannot delete a task; that is the engineer's. A deleted one sends `task.deleted` and no `task.changed`,
and its id is never used again. Any id you held on to, across an `await` or in a file, may be gone: `get` and every
other call on it return `undefined` and do nothing, and `deliver` and `boundTo` no longer reach it. State you keep by
ref needs no clean-up if you work from `vision.tasks.list()`; drop on `task.deleted` what you keep by task id.

### `vision.registerSource(source)`

Adds a line to the Watching screen and to the tool list in Settings. `status()` is called each time the app asks, so keep
it cheap and never let it block:

```ts
vision.registerSource({
	id: "github",
	label: "Pull requests you review",
	status: () => (token ? { on: true, detail: "Polls every minute" } : { on: false, detail: "No token yet" }),
});
```

### `vision.registerIssueReader(read)`

`read(text)` returns `{ ref, label, title }` for an issue key or link, or throws a plain sentence. The kernel calls it
when someone gives a task its key, so that it stays free of any one service. The `jira` extension registers it. It must
only read, and must still parse a key when its service is not connected.

### `vision.registerSessions(provider)`

Adds a place coding-agent sessions are read from. `list()` returns `AgentSession` records (see `core/src/api.ts`). The
kernel calls it every five seconds, so it must be fast and synchronous. The kernel attaches each session to its task.

### `vision.registerMethod(name, handler)`

Adds a JSON-RPC method the app can call. Names are global and a second registration of the same name fails the
extension, so prefix yours with your id: `github.repos`. Throw an `Error` and its message reaches the app as the
method's error.

### `vision.registerWebhook(name, handler)`

Listens for `POST` at `/hooks/<id>/<name>` and returns the full URL, `http://127.0.0.1:<port>/hooks/<id>/<name>`.

```ts
const url = vision.registerWebhook("push", (request) => {
	if (request.headers["x-hub-signature-256"] !== sign(request.body)) return { status: 401 };
	const push = request.json() as { ref: string; pusher: { name: string } };
	vision.deliver({ kind: "github", ref: push.ref }, { kind: "Push", who: push.pusher.name, text: "New commits." });
});
```

The request is `{ headers, query, body, json() }`. Header names are lower-case; `body` is a `Buffer` of at most 1 MB.
Return nothing for `200 { ok: true }`, or `{ status?, body? }`.

**The kernel does not authenticate the caller. Your handler must.** Check a shared secret or a signature before you
do anything else, and compare it in constant time (`crypto.timingSafeEqual`). The listener is reachable from this
computer only; exposing it further is a tunnel or relay you set up and are responsible for.

### `vision.notify(method, params)`

Pushes a JSON-RPC notification to the app. The app ignores methods it does not know, so this is for app code you add
alongside the extension.

### `vision.registerTools(provide)`

Gives the chat assistant tools. `provide` returns the list and is asked before each message, so it may change.

```ts
vision.registerTools(() => [
	{
		name: "read_build",
		description: "Read one build: its result and the last lines of its log.",
		parameters: { type: "object", properties: { id: { type: "string" } }, required: ["id"], additionalProperties: false },
		readOnly: true,
		title: (args) => `Read build ${args.id}`,
		run: async (args) => await readBuild(String(args.id)),
	},
]);
```

`run` returns the answer for the model, or `{ text, isError }`. Throw an `Error` with a plain sentence when the thing
cannot be read. It may also return `{ content, isError?, structured? }`, with text and pictures; a tool may set `namespace`
(its group in code mode) and `structuredSchema` (the shape of `structured`, which a script gets). `title` is the line the chat shows. A tool without `readOnly: true` waits for the engineer to allow each
call in the chat; give it `always: { allowed, remember }` to offer **Always allow this tool**. Mark a tool `readOnly`
only if it changes nothing anywhere. What the arguments carry still leaves this Mac when the tool asks a service for
something.

`vision.assistantTools()` returns every registered tool and `vision.sessions()` every coding session with its task.
How the assistant runs them: [assistant.md](assistant.md).

## Rules for every extension

1. **Nothing is sent without the engineer.** An extension reads and drafts. Posting a comment, sending a message,
   approving or merging happens only when the engineer presses the button for that one action. Do not post on a timer,
   on a webhook, or because a model said to.
2. **Keys stay on this Mac and out of the logs.** Do not pass a token to `vision.log`, put it in an event's text, or
   write it into the store. Keep it in the Keychain, or in a mode-`0600` file under `vision.dataDir` the way the
   webhooks extension keeps its token.
3. **Be honest in `status()`.** `on: true` means it is working now. A missing token or an unreachable server is
   `on: false` with a `detail` that says which.
4. **Fail in words.** Throw `Error`s whose message a person can act on: what happened, and what to do next.
5. **Stay off the main path.** `status()` and `list()` are called often. Do network work on your own timer, cache the
   result, and return the cache.
6. **Close what you open.** Clear timers and close sockets in a `shutdown` listener.

## A worked example: a polling source

A GitHub extension that watches pull requests and writes review requests into the tasks that bind them.

```ts
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { VisionAPI } from "vision-core/api";

export default function github(vision: VisionAPI) {
	let token = "";
	try {
		token = readFileSync(join(vision.dataDir, "token"), "utf8").trim();
	} catch {
		// No token yet; status() says so.
	}
	let lastError = "";
	const seen = new Set<number>();

	async function poll() {
		if (!token) return;
		try {
			const response = await fetch("https://api.github.com/notifications?reason=review_requested", {
				headers: { Authorization: `Bearer ${token}`, Accept: "application/vnd.github+json" },
				signal: AbortSignal.timeout(15_000),
			});
			if (!response.ok) throw new Error(`GitHub answered ${response.status}.`);
			for (const item of (await response.json()) as { id: number; subject: { title: string }; repository: { full_name: string } }[]) {
				if (seen.has(item.id)) continue;
				seen.add(item.id);
				vision.deliver(
					{ kind: "github", ref: item.repository.full_name },
					{ kind: "Review request", who: "GitHub", text: item.subject.title },
					{ wake: true },
				);
			}
			lastError = "";
		} catch (error) {
			lastError = error instanceof Error ? error.message : String(error);
		}
	}

	const timer = setInterval(poll, 60_000);
	vision.on("shutdown", () => clearInterval(timer));
	vision.registerSource({
		id: "github",
		label: "Pull requests you review",
		status: () =>
			!token ? { on: false, detail: "No token in the extension's folder" }
			: lastError ? { on: false, detail: lastError }
			: { on: true, detail: "Checks GitHub every minute" },
	});
}
```

Bind a task to the repository (`kind: "github"`, `ref: "owner/name"`) and its review requests flow into that task.

## The built-in extensions

Each is an ordinary extension and a reference for writing your own.

| Extension | File | Brings |
|---|---|---|
| `sessions` | `core/src/extensions/sessions/` | pi's sessions, read from `~/.pi/agent/sessions` |
| `assistant` | `core/src/extensions/assistant/` | The chat assistant on Pi Durable (text and images), and the AI connection methods |
| `mcp` | `core/src/extensions/mcp/` | The MCP servers in `mcp.json`: tools and resources for the assistant, prompts for you |
| `skills` | `core/src/extensions/skills/` | `read_skill`, over the folders in `skills` |
| `webhooks` | `core/src/extensions/webhooks.ts` | A token-protected endpoint that writes into a task's flow |
| `gitlab` | `core/src/extensions/gitlab/` | Comments, approvals, commits and pipelines on the merge requests your tasks bind, asks for unanswered threads and failed pipelines, and suggestions of open merge requests for your tasks’ Jira issues |
| `slack` | `core/src/extensions/slack/` | Threads a task follows always, channels it follows when a message is related, and asks for both |
| `jira` | `core/src/extensions/jira/` | Status, comments, assignee, priority and due date on the issues your tasks bind, and asks for mentions and reopened issues. Reads only |

`gitlab`, `slack` and `jira` are the pattern for a service that has to be asked: a token handed over by the app and kept in
memory, a poll on a timer, a note of what was last seen so only what is new becomes an event, and a `resolve` method
that turns what a person pastes into the ref a task binds. How to connect them: [integrations.md](integrations.md).

### Custom webhooks

Anything that can `POST` JSON can write into a task. `webhooks.info` returns the URL and the token.

```
POST http://127.0.0.1:4747/hooks/webhooks/event
Authorization: Bearer <token>          (or X-Vision-Token: <token>)
Content-Type: application/json

{ "kind": "gitlab", "ref": "!482", "event": "Pipeline", "who": "GitLab", "text": "Pipeline passed." }
```

| Field | Meaning |
|---|---|
| `task` | A task's id or key, to write into that one task. A key shared by several tasks is `409`, with an `error` that lists them. |
| `kind`, `ref` | Or the thing that happened to: every task that binds it gets the event. |
| `text` | What happened. Required. |
| `event` | The short label. Default `Webhook`. |
| `who` | Who did it. Default `Webhook`. |
| `note` | A quiet second line. |
| `source` | Overrides the glyph's source. |
| `wake` | `false` leaves a parked task parked. Default `true`. |

It answers `{ "delivered": ["T-14"] }`. No task binding the thing is not an error: it answers `200` with an empty
list, so the sender does not retry. A wrong or missing token is `401`; an unknown `task` is `404`.

## Testing

`npm run smoke` in `core/` starts the core on a throwaway data folder and walks the RPC surface. It writes a `.ts`
extension and a deliberately broken one into that folder, then checks that both are reported, that a webhook reaches
the tasks that bind a thing, and that the extension heard the event. Add a check there when you add a kernel feature
or a built-in extension.

To try your own extension without touching your real data:

```bash
VISION_DATA_DIR=/tmp/vision-try VISION_HOOKS_PORT=0 node core/dist/main.js
```

Then type a request, one JSON object per line:

```json
{"jsonrpc":"2.0","id":1,"method":"extensions.list"}
```

## What an extension cannot do yet

- Add a screen or a control to the app. The app draws what the kernel reports: tasks, events, sessions and sources.
- Reload without restarting the core.
- Define its own binding picker. The app offers Jira, GitLab, Slack and sessions; other kinds are bound through
  `tasks.bind`.
