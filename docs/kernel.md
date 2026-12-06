# The kernel

Vision's core is a small kernel and the extensions that run on it. The kernel knows what a task is and nothing about
any one service. GitLab, Jira, Slack, GitHub, the chat assistant and the session readers are all extensions, and each
gets the same API. This page describes the kernel; [extensions.md](extensions.md) describes how to write an extension. Checking for
a new version of the app is not the core's job: see [updates.md](updates.md).

```
┌──────────────────────────── macOS app (Swift) ────────────────────────────┐
│  window, notch, onboarding, Settings; keeps the AI key in the Keychain     │
└───────────────▲───────────────────────────────────────────┬───────────────┘
                │ JSON-RPC 2.0, one JSON object per line, on stdio            │
┌───────────────┴───────────────────────────────────────────▼───────────────┐
│  kernel        tasks · bindings · events · asks · suggestions (SQLite)     │
│                RPC server · webhook listener (127.0.0.1) · extension host  │
├────────────────────────────────────────────────────────────────────────────┤
│  extensions    sessions · pi · assistant · webhooks · yours                │
└────────────────────────────────────────────────────────────────────────────┘
```

## What the kernel owns

| Part | File | What it does |
|---|---|---|
| Store | `core/src/kernel/store.ts` | Tasks, what is bound to each, and the events that flowed into it, in SQLite. |
| Asks | `core/src/kernel/asks.ts` | What each task is waiting on you for, and how that moves the task. |
| Suggestions | `core/src/kernel/suggestions.ts` | What extensions propose each task could bind. |
| RPC server | `core/src/kernel/rpc.ts` | JSON-RPC 2.0 over stdio for the app. |
| Webhook listener | `core/src/kernel/hooks.ts` | `POST /hooks/<extension>/<name>` on this computer only. |
| Extension host | `core/src/kernel/kernel.ts` | Loads extensions, hands each its API, routes events between them. |
| Extension API | `core/src/api.ts` | The types an extension is written against. |
| Entry point | `core/src/main.ts` | Starts the kernel, loads the built-in extensions, then yours. |

## The model

**Task.** The core item. Its id is `T-<n>`, issued once and never reused. A task has a title, a state (`waiting`,
`later` or `done`), and a `last` line: the newest event, as `Kind: text`.

**Key.** What a person calls a task. A task summary carries it as `key`: the ref of its first `jira` binding that is
shaped like an issue key, in upper case, otherwise its id. A link bound as written, or a ref such as `T-3`, is never a
key. The app shows `key` and never works it out. The stored id does not change: bindings, events, sessions, webhooks and
files go on using `T-<n>`, and lists still sort by its number.

Where a person types a task's id, its key works too, without regard to case. An exact id wins. Two tasks may share a
key; asking by it then fails with a sentence that lists them, and nothing is picked.

**Deleting.** Only the engineer deletes a task (`tasks.delete`, from the app's "…" menu or a task row's menu, after a
confirmation). Everything the store keeps for it goes in one transaction: its bindings, events, asks, suggestions
(dismissed ones too), what had been seen and who moved it to waiting. Every such table references `tasks` (`wakes`
through `events`) with `ON DELETE CASCADE`; a new one has to as well. The id is not issued again. Nothing is written to
any service or session, and from then on nothing routes to the task. What extensions keep by ref, not by task (such as
GitLab's read marks and unsent drafts), stays, as after an unbind. So does what the assistant's own conversation store
already holds.

**Binding.** A thing a task follows: `{ kind, ref, label, url? }`. `kind` says what sort of thing it is (`jira`, `gitlab`,
`slack`, `session`, or whatever an extension brings, such as `github`); `ref` names it (`PAY-1312`, `!482`,
`#payments`, `review PAY-1312`); `label` is a short state shown beside it. A kind is lower-case letters, digits and
dashes. The kernel does not keep a list of kinds: any extension may use any kind. `url` is the thing's own page on the
web, left out when nobody knows it. The extension that owns the kind fills it in; binding the same thing again without a
`url` keeps the one it had, so a database from before pages were kept just gains them. `tasks.bind` from the app takes
none. The app opens it only when it is an `https` (or `http`) address, and only on a click.

**Event.** Something that happened, written into a task's flow: `{ kind, source, who, text, note, detail, at }`. Here
`kind` is what happened in a word or two (`Reply`, `Pipeline`, `Mention`), and `source` is where it came from: a binding
kind, `you`, `vision`, or an extension's id. The app picks the glyph from `source`. `detail` is null, or a JSON object an
extension defines: the kernel stores it and hands it back without reading it.

**Unread.** The store keeps, per task, the newest event the engineer has seen. An event is *from outside* when its
`source` is not `you` or `vision` and its `who` is not `You` (or `You · …`, which is how extensions write what the
engineer did on a service). A task's `unread` counts the outside events after its mark. A new task starts at nothing
seen; a task from before marks were kept starts with everything seen. The app moves the mark with `tasks.markSeen` while
the task's flow is on screen. An event written with `wake` is remembered as one that needs the engineer, whether or not
the task was already waiting.

**Routing.** An event that arrives for a thing (`gitlab !482`) is written into every task that binds that thing. An
event may wake a task: a task in `later` or `done` moves back to `waiting`.

**Ask.** Something a task is waiting on you for: `{ id, key, text, source, detail, openedAt }`. `text` is one sentence
saying what is expected and where; `key` names the thing so that saying it again changes nothing; `detail` is JSON that
takes the app there (`ref`, the binding it is about; `discussion`; `excerpt`; `reason`). Task summaries carry the open
asks, the oldest first, and `waitingBy`.

How asks move a task:

- A new ask moves the task to `waiting`, from `later` or `done`. So does an open or hand-settled ask whose `mark` (which
  note, which pipeline) is new. Refreshing an ask without a new mark moves nothing.
- When the last open ask settles, a task that asks moved to `waiting` goes back to `later`. One you put there stays.
- `waitingBy` says which it was: `asks`, `you`, or null when it was never recorded (a task that was already waiting
  before asks existed). A null one stays in `waiting` until you move it.
- Setting a task to `done` settles its asks, as if you had said so.
- Removing a binding settles the open asks from that kind whose `detail.ref` is it.
- An ask you settle by hand stays settled until its `mark` is new, or the extension has itself settled it since.
- An event delivered with `wake` becomes a "Look at: …" ask, which only you settle. An extension that opens its own
  asks turns that off (see [extensions.md](extensions.md)).

Asks are kept in the `asks` table, and who moved a task to `waiting` in `waits`.

**Suggestion.** Something an extension proposes a task could bind: `{ id, kind, ref, label, title, reason, source, at }`.
`source` is the extension that offered it. It is not a binding: nothing routes to it and nothing is written into the
flow. Tasks and task summaries carry the open ones, newest first.

- Accepting one binds `{ kind, ref, label }` like any other binding, and it leaves the list. So does binding the same
  thing by hand.
- Dismissing one is remembered: that `kind` and `ref` is not suggested for that task again, by anyone.
- What a task already binds is never suggested. `ref` matches without regard to case.
- Removing the binding that led to a suggestion removes it.
- A suggestion changes neither a task's state nor its place in the list.

Suggestions are kept in the `suggestions` table.

## Start-up

1. `main.ts` takes the data folder (`VISION_DATA_DIR`, default `~/.vision`) for itself: it listens on the socket
   `core.lock` in it. If another core answers there, this one opens nothing. It answers every call with
   "Another Vision is already open with the same data." and leaves when the app closes stdin. A lock left by a core
   that died is replaced.
   Then it creates the kernel on the folder and opens `vision.sqlite`.
2. The webhook listener starts on `127.0.0.1`, port `VISION_HOOKS_PORT` (default `4747`). If that port is taken, it
   takes any free port for this run and logs which. `0` asks for a free port outright.
3. The built-in extensions load, in order: `sessions`, `pi`, `assistant`, `webhooks`, `gitlab`, `slack`, `jira`.
4. Your extensions load from `<data folder>/extensions/`, in name order.
5. The kernel serves the app until the app closes stdin. Then every `shutdown` listener runs, the listener closes, and
   the store closes.

An extension that throws while loading is recorded with its error and skipped. It never stops the core or another
extension. `extensions.list` reports each extension with its `error`, methods, webhooks and sources.

## The data folder

```
~/.vision/
  config.json                the app's settings: AI connection in use, onboarding, the notch (no keys)
  vision.sqlite              tasks, bindings, events, asks, suggestions, what has been seen
  core.lock                  a socket the running core listens on, so a second core knows the folder is taken
  extensions/                your extensions (see extensions.md)
  extension-data/<id>/       one folder per extension, for its own files
    assistant/durable.sqlite the chat assistant's Pi Durable store, images you sent included
    webhooks/token           the custom webhook token, mode 0600
    pi/link.json             port and token for pi sessions, mode 0600, only while Vision runs and is installed in pi
    pi/messages.json         the newest message each pi session sent, mode 0600
    gitlab/webhook-token     GitLab's webhook secret, mode 0600
```

## JSON-RPC

One JSON object per line, LF-terminated. Stdout carries protocol records only; logs go to stderr. Requests are handled
concurrently and each reply carries its request's `id`.

### Kernel methods

| Method | Params | Result |
|---|---|---|
| `ping` | | `{ ok, dataDir }` |
| `extensions.list` | | `[{ id, origin, error, methods, webhooks, sources }]` |
| `sources.list` | | `[{ id, label, on, detail }]`, one per registered source |
| `tasks.list` | | Task summaries (each with its `unread` count), newest change first |
| `tasks.get` | `id` | The task with its `flow` |
| `tasks.create` | `title`, `state?`, `jiraKey?` | The new task. `jiraKey` is an issue key or link and becomes a `jira` binding. Text that is neither creates nothing. |
| `tasks.setState` | `id`, `state` | The task |
| `tasks.delete` | `id` | `{ id }`. Removes the task and everything kept for it. Extensions cannot call this. |
| `tasks.readKey` | `jiraKey`, `id?` | `{ ref, label, title, shared }`: what the text names, and the other tasks (not `id`) that already go by it. Changes nothing. |
| `tasks.setKey` | `id`, `jiraKey` | The task. Changes the binding its key comes from, or adds one; `""` removes it. Other bindings stay. Nothing is written to Jira. |
| `tasks.bind` | `id`, `kind`, `ref`, `label?` | The task |
| `tasks.unbind` | `id`, `kind`, `ref` | The task |
| `tasks.addEvent` | `id`, `kind`, `source`, `who`, `text`, `note?`, `wake?` | The task |
| `tasks.settleAsk` | `id`, `ask` (the ask's number) | The task. Settles one ask by hand: "Done" or "Not needed". |
| `tasks.acceptSuggestion` | `id`, `suggestion` (its number) | The task, now bound to it. |
| `tasks.dismissSuggestion` | `id`, `suggestion` | The task. It is not suggested to this task again. |
| `events.recent` | `limit?` | The newest events across all tasks, each with `taskId` and `unread` |
| `events.unread` | `after?` | Unread events from outside with an id above `after`, oldest first, each with `taskId` and `wakes` |
| `tasks.markSeen` | `id`, `upTo?` | Marks the flow seen up to the event `upTo`, or all of it. The mark only moves forward. The task |
| `sessions.list` | | Every session from every provider, each with its `taskId` |

`dev.seed` (in `main.ts`) fills an empty store with sample tasks. It refuses a store that already has tasks.

### Methods the built-in extensions add

| Method | From | What it does |
|---|---|---|
| `connection.providers` | assistant | The kinds of AI connection: Anthropic, custom endpoint, local server. |
| `connection.check` | assistant | Validates an address and returns the base URL requests are built on. |
| `connection.models` | assistant | The service's model list: Anthropic's through its SDK, otherwise `GET <base>/models`. |
| `connection.test` | assistant | The same request, reported as one sentence plus the model ids and a suggested model. |
| `connection.use` | assistant | Switches to `{ providerId, address, model, apiKey? }`. The key stays in memory. The conversation stays; see [Changing model](#changing-model). |
| `connection.current` | assistant | `{ model }`, as `provider/modelId`, or null. |
| `connection.clear` | assistant | Stops using the connection. |
| `chat.send` | assistant | `{ text, images?, requestId? }` → `{ text, submissionId }`. `images` is a list of `{ mimeType, data }`, the data in base64; `text` may be empty when there are images. See [Images in chat](#images-in-chat). The assistant may change a task's state on the way. |
| `chat.allow` | assistant | `{ callId, decision }`. The engineer's answer to a tool call that is waiting. See [assistant.md](assistant.md). |
| `mcp.status`, `mcp.reload`, `mcp.save`, `mcp.signIn`, `mcp.prompt` and others | mcp | The servers in `mcp.json`: state, secrets, sign-in, switches, prompts. See [assistant.md](assistant.md#mcp-servers). |
| `skills.list` | skills | `{ folder, skills: [{ name, description, error }] }` |
| `chat.setCodeMode` | assistant | `{ on }` → `{ on }`. The app keeps the setting. See [assistant.md](assistant.md#code-mode). |
| `webhooks.info` | webhooks | `{ url, token }` for the custom webhook. |
| `pi.status` | pi | `{ available, installed, outdated, path, connected, messages }`: whether Vision's extension is in pi, the ids of the sessions that can receive, and the newest message of each session that sent one. |
| `pi.send` | pi | `{ sessionId, text, taskId? }` → `{ queued, tasks }`. Hands one prompt to a connected session and records it in the flow of `taskId` and of the tasks the session belongs to. An error means it was not recorded. |
| `pi.install`, `pi.uninstall` | pi | Writes or removes Vision's one extension file in pi's folder, and starts or stops listening. Returns `pi.status`. |
| `gitlab.webhook` | gitlab | `{ on, url, token, lastEventAt }` for GitLab's webhook (instant updates). |
| `gitlab.setWebhook` | gitlab | `{ on }`. The app keeps the setting and hands it over at each start. |
| `gitlab.rotateWebhookSecret` | gitlab | Replaces the webhook's secret token. |
| `gitlab.test`, `slack.test` | gitlab, slack | Checks a token and says who it is, as `{ ok, sentence }`. |
| `gitlab.connect`, `slack.connect` | gitlab, slack | Starts reading with `{ address?, token }`. The token stays in memory. |
| `gitlab.disconnect`, `slack.disconnect` | gitlab, slack | Stops reading. |
| `gitlab.status`, `slack.status` | gitlab, slack | Whether it is connected, as whom, and how much it follows. GitLab adds `webhook: { on, lastEventAt }`. |
| `gitlab.resolve`, `slack.resolve` | gitlab, slack | Turns a pasted link or name into the ref to bind, `{ ref, label }`, after checking it exists. |
| `gitlab.poll`, `slack.poll` | gitlab, slack | Reads once now instead of waiting for the next round. |
| `jira.test`, `jira.connect` | jira | As above, with `{ address, email?, token }`. With an email it is Jira Cloud, without one Data Center. |
| `jira.disconnect`, `jira.status`, `jira.poll` | jira | As above. |
| `jira.resolve` | jira | Turns an issue's link or key into `{ ref, label }`, the label being its status. |
| `gitlab.threads` | gitlab | A merge request's discussions in order, each with its lines, its notes and its draft reply. |
| `gitlab.saveDraft` | gitlab | Keeps a reply beside a thread without sending it; empty text discards it. |
| `gitlab.setAside` | gitlab | `{ ref, discussion, note }`: the thread needs no reply, as of the note with that id. It then reads `set-aside` and its ask settles, until someone else adds a newer note. `{ ref, discussion, aside: false }` takes it back. Kept in `extension-data/gitlab/state.json`; nothing is sent. Returns the threads. |
| `gitlab.reply`, `gitlab.setResolved`, `gitlab.approve`, `gitlab.unapprove`, `gitlab.thumbsUp` | gitlab | The only calls that write to GitLab. Each is one button the engineer presses. `gitlab.thumbsUp` takes `{ ref, discussion, note }`, reacts 👍 to that note, then sets the thread aside as above. |

### Notifications to the app

| Method | Params | When |
|---|---|---|
| `tasks.changed` | `{ id }` (`null` when many changed) | A task was created, deleted, bound, unbound, changed state, got an event, had an ask or a suggestion on it change, or had unread events marked seen. |
| `sessions.changed` | the session list | The set of sessions, or any session's state, changed. Checked every 5 seconds. |
| `pi.changed` | `{}` | A pi session connected, left, was renamed or sent a message. |

Extensions may send their own with `vision.notify`.

### Errors

| Code | Meaning |
|---|---|
| `-32700` | The line was not JSON. |
| `-32601` | Unknown method. |
| `-32602` | A parameter is missing or has the wrong shape. |
| `-32004` | No such task. |
| `-32005` | The key belongs to several tasks. The message lists them. |
| `-32003` | `dev.seed` on a store that already has tasks. |
| `-32000` | An extension's method threw. The message is the error's message. |

## Changing model

`/model` in the message box (or a click on the model's name under it) switches without Settings. The app does it with
the two methods above: `connection.test` for each connected provider's model list, asked once a run, and
`connection.use` with that provider's saved address and its key read from the Keychain. The core keeps no list of
providers.

`connection.use` takes effect at once. An answer still being written is finished by the model it was asked of, and the
next message waits for it before it goes to the new one. `connection.clear` and quitting do not wait.

## Images in chat

You attach images to the message box (a button, a drop, or Cmd+V), under a task too. `chat.send` carries them, and
the assistant hands them to the model as image content in the provider's own form: a base64 `image` block for
Anthropic's Messages API, an `image_url` data URL for a custom endpoint or a local server.

**Over JSON-RPC** an image is base64 inside the call, not a path to a file. There is then no temporary file to write
with the right permissions and to clean up after a crash, and the core never opens a path it is handed. The price is a
long line on stdin, which the limits bound.

**Limits.** The core refuses, in a sentence, anything over them:

- PNG, JPEG, GIF or WebP, and the bytes must be what `mimeType` says.
- At most 5 images in a message, each at most 3 MB decoded (4 MB as base64).

The app prepares each image before it is sent: at most 2000 pixels on its longer side, as a PNG, or as a JPEG when the
PNG would pass 1 MB or the source was a JPEG. Encoding it again drops its metadata, such as a photo's location. Of an
animation only the first frame is kept. The app takes files of the four types up to 40 MB, and the clipboard's TIFF.

**Models that cannot read images** get a sentence saying so. For Anthropic, pi-ai's catalogue says what a model takes
(a model newer than the catalogue is taken to read images). For a local server Vision asks Ollama's `/api/show` and
refuses before anything is sent when the model has no `vision` capability; a server without that address, and every
custom endpoint, is simply sent the image, and a refusal from it is reported with the service's own words. A server that
accepts an image and silently ignores it cannot be detected.

**History.** Images are part of the conversation, so Pi Durable writes their bytes, as base64, into
`extension-data/assistant/durable.sqlite`, and sends them again with later messages. Nothing removes them from that
file, deleting a task included. `vision.sqlite` holds none: a task's flow records only that images were attached, and
the app shows their thumbnails, as in the free chat, only until it quits. What a request carries from earlier messages
is trimmed each time, without changing what is stored:

- Only the newest 20 images, and at most 20 MB of base64 in all.
- None from a message that never got an answer, so one a service refused does not break every later message.
- None when the model cannot read them. A service that refuses a text message because of earlier images (after you
  switched models) is asked once more without them.

## Webhooks

The listener accepts `POST` only, on `127.0.0.1` only, with a body of at most 1 MB. A path is
`/hooks/<extension id>/<name>`. The kernel does no authentication: each extension checks its own caller. Anything that
must reach the listener from another machine needs a tunnel or relay that you set up; the kernel never listens on a
public address.

A handler that throws answers `500` with a fixed message and logs the error; the caller never sees the detail.

## Sessions

A session provider returns the coding-agent sessions it can see. The kernel merges every provider's list and attaches a
`taskId` to each session: the task that binds the session by name (kind `session`), or else the task that binds the
session's issue (kind `jira`).

## Events between extensions

| Event | Payload | When |
|---|---|---|
| `task.event` | `{ task, event, woke }` | An event was written into a task's flow, by the app or any extension. `woke` is false when an ask, not the event, moves the task. |
| `task.changed` | `{ id }` | A task was created, bound, unbound or changed state. |
| `task.deleted` | `{ id, bindings }` | A task was deleted. It is already gone, so the event carries what it bound. |
| `shutdown` | | The core is stopping. |

Listeners run in the order they were registered. One that throws is logged and skipped. `shutdown` listeners are
awaited; the others are not.

## Limits today

- The chat assistant has one tool, `set_task_state`: asked to close a task, let it wait or bring it back, it changes
  the state through `vision.tasks.setState` and answers with what the call returned. Its instructions tell it to claim
  nothing a call did not do. It has no tool that reads, so it is handed the list of open tasks with a message whenever
  that list has changed, and no tool that reaches outside Vision. An extension cannot give it a tool yet; the hook will
  be `vision.registerTool`, built on Pi Durable's `defineTool`.
- Extensions load once, at start. There is no reload and no unload.
- Extensions run inside the core's process with your permissions. There is no sandbox. Install only code you trust.
- The store has no migrations yet. The schema is created if it is missing and otherwise left as it is, except that a
  nullable column added since (`events.detail`) is added when the store opens.
- A session finds its task through bindings of kind `session` and `jira` only.
