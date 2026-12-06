# The assistant

The chat assistant is the `assistant` extension, run on Pi Durable: every message, model turn and tool call is committed
to `<data folder>/extension-data/assistant/durable.sqlite` before it is shown. It works with Anthropic and with any
OpenAI-compatible service, small models included.

It knows two things on its own: the list of open tasks, which travels with your message when it changes, and what its
tools return. Its instructions tell it to read before it says anything about an issue, a merge request, a thread or a
session, and to say so when it cannot. Instructions are a request, not a guarantee: the chat shows every call, so you can
see whether it looked.

## What it can read

| Tool | From | Reads |
|---|---|---|
| `read_task` | assistant | A task: state, bindings, asks, latest events |
| `read_jira_issue` | jira | Summary, status, people, description, the newest comments |
| `read_merge_request` | gitlab | State, pipeline, description, comment threads |
| `read_slack_thread` | slack | A thread a task follows, and no other |
| `list_sessions`, `read_session` | sessions | Coding-agent sessions, and the latest messages in one |
| `read_pi_messages` | pi | What pi sessions sent to Vision |
| `read_skill` | skills | One of [your skills](#skills) |
| `list_mcp_resources`, `read_mcp_resource`, `read_mcp_output` | mcp | What your [MCP servers](#mcp-servers) offer to read |

All of them only read, through the connection the extension already has. A service that is not connected, or a thing
that cannot be read, comes back as a plain sentence.

**What a tool reads goes to the AI service you connected**, as your messages do. `read_session` leaves out what a
session's own tools printed, which holds file contents and sometimes secrets.

Besides these it has three tools that change something, and only inside Vision: `create_task` (a title, and the Jira
issue, by key or link, or the merge request to bind), `set_task_state`, and `set_task_key` (gives a task its Jira key,
changes it, or with an empty string removes it). They run without asking, and send nothing to any service.

It names a task by its key, with the id beside it when they differ (`SAS-5555 (id T-9)`), and its task tools take
either. A key that several tasks share gets the list of them back.

## Tool calls in the chat

Each call is a quiet line above the answer: what was read or run, and whether it failed. In a task's own message box the
answer's event says the same in its note.

`chat.send` takes `{ text, images?, requestId?, interactive? }` and answers `{ text, submissionId, tools }`. While it
works, each change to a call arrives as the notification `chat.tool` with `{ requestId, call }`. A call is
`{ id, name, title, status, detail, args, canAlways }`, with `status` one of `running`, `waiting`, `done`, `failed`,
`denied`. Messages are answered one at a time, in the order sent.

## The wait before a tool that may change something

A tool that is not marked read-only does not run on the model's say. The call is parked before it starts (a Pi Durable
`beforeTool` gate), the chat shows it with its arguments, and it runs only when you press **Allow once** or **Always
allow this tool**. `chat.allow { callId, decision: "once" | "always" | "deny" }` carries that press, and only the app
can send it.

- Only the chat can ask. A task's message box and "draft a reply" send `interactive` unset, so such a call does not run
  and the model is told why.
- A call nobody answers is dropped after 30 minutes. One that was waiting when Vision quit is never run.
- An answer is limited to 16 tool rounds.

## MCP servers

The `mcp` extension uses Pi's MCP client, `@earendil-works/pi-mcp`: a program is run on this Mac and spoken to on its
input and output (stdio), an address is reached over streamable HTTP. You add servers under **Settings → MCP servers**,
or in `<data folder>/mcp.json` followed by **Reload**.

```json
{
  "mcpServers": {
    "tracker": { "command": "npx", "args": ["-y", "some-server"], "env": { "API_KEY": "${TRACKER_KEY}" } },
    "docs": { "url": "https://example.com/mcp" }
  }
}
```

The `mcpServers` shape other clients use and Vision's earlier `servers` one are both read, with the same entries. A name
is letters, digits, `-` and `_`, at most 64. An entry has `command` (with `args`, `env`, `cwd`) or `url` (with
`headers`, `oauth`), and may have `enabled`, `description`, `timeout` (seconds one call may take, otherwise 120),
`protocol`, `tokenEnv` and `token`.

### Secrets

**No token goes in the file.** Write `${NAME}` in `env`, `headers` or `oauth.clientSecret` and Settings asks for the
value; `HOME`, `USER`, `PATH` and the few other variables a program gets anyway are filled from your environment.
`tokenEnv` (the variable a program reads a token from) and `token: true` (sent to an address as a bearer token) still
work. A literal value under a secret-looking name, and tokens in an address, are refused. Values are kept in the
Keychain, handed to the core at each start, held in memory only, and replaced by `•••` in what a server answers.

An address must be `https`, or on this computer. A saved secret, a sign-in and a standing "always allow" belong to the
entry as written: change the command, address, variables, headers or OAuth settings and they are asked for again.

A program starts with a short list of your environment variables (such as `HOME` and `PATH`), not all of them. It still
runs with your permissions and has no sandbox. **Adding a server is trusting its code.**

### Signing in (OAuth)

An address with no credential of its own (or with an `oauth` object) that answers "unauthorized" is marked **Needs
sign-in**. **Sign in** gets the authorization page from the core and the app opens it in your browser; the browser comes
back to a listener on `127.0.0.1`. Vision registers itself with the server if it can (or uses `oauth.clientId`). Tokens
and the registration are kept in the Keychain; the core renews tokens and hands the new ones back to be saved.
**Sign out** forgets them. The core never opens a browser, and nothing opens without that press.

### What the assistant gets

- **Tools**, named `mcp__server__tool`. One the server marks read-only (`readOnlyHint`) runs without asking. That mark
  is the server's own claim, and what the assistant puts in the arguments reaches the server. Every other tool waits for
  you, as above; **Always allow this tool** is remembered per server and tool, applies only to the chat, and **Ask
  again** in Settings takes it back. Each server and each tool can be switched off.
- **Resources**, through `list_mcp_resources` (resources and templates) and `read_mcp_resource`. Both only read.
- **Long answers** are cut in the middle; the whole is saved under the extension's data folder (the newest 100 are
  kept), and `read_mcp_output` reads parts of those files and nothing else. Pictures reach a model that takes images.
- **Prompts** are for you: type `/prompt` in the message box, pick `server:name`, add its arguments (`name=value`, or in
  order). The text lands in the box for you to read and send; nothing is sent on its own. Pictures in a prompt are left
  out.
- **In code mode** a script calls them as `tools.mcp__server__tool(…)`, under one namespace per server
  (`describeNamespace("mcp__server")`), and gets the whole MCP result. The same wait applies.

Tool, resource and prompt lists are read again when a server says they changed, without a restart. A program is told one
root, its `cwd`, if it has one.

### When something goes wrong

A server is **Connecting**, **Connected**, **Needs a secret**, **Needs sign-in**, **Failed** (with why) or **Off**. One
that stops or cannot be reached is tried again after 1, 2, 4 … seconds, six times; then **Reconnect** starts over.
Stopping an answer cancels the call under way. Programs are stopped when Vision quits. The assistant works without any
server.

Not supported: the older HTTP+SSE transport, sampling and elicitation, and OAuth client ID metadata documents. A
server's `outputSchema` is not passed to code mode.

The app calls `mcp.status`, `mcp.reload`, `mcp.reconnect`, `mcp.entry`, `mcp.save`, `mcp.remove`, `mcp.setEnabled`,
`mcp.setToolEnabled`, `mcp.askAgain`, `mcp.setSecrets`, `mcp.setOAuth`, `mcp.takeCredentials`, `mcp.signIn`,
`mcp.cancelSignIn`, `mcp.signOut` and `mcp.prompt`. The core sends `mcp.changed` when a server's state or lists change,
and `mcp.credentials` when there is a sign-in to save or forget.

## Skills

A skill is your own instructions for one kind of request: a folder in `<data folder>/skills` with a `SKILL.md`.

```markdown
---
name: release-notes
description: How to write release notes for this team.
---
Start each line with a verb. See examples/good.md.
```

The folder's name is the skill's name (letters, digits, dashes, underscores). A `description` is required. Only names
and descriptions travel with a message, in the description of one read-only tool, `read_skill { name, file? }`. The
model reads a skill when a request calls for it, and the chat shows that it did. Whether it picks the right one is up to
the model.

`file` reads another file inside the same folder, never outside it and never a hidden one. Files are read, not run. A
long answer is cut at 16,000 characters, and at most 40 skills are offered. An edit counts from the next message.

A skill is the one thing a tool returns that the assistant treats as instructions, so **read a skill before you add
it**. It gives no new powers: a tool that asks still asks.

Pi Durable has no skills of its own; this is the `skills` extension. The app calls `skills.list`.

## Code mode

Off until you switch it on under **Settings → Code mode**. It is Pi Durable's own `codemode` tool: the model writes a
JavaScript function that calls the assistant's tools, and only what the script prints or returns comes back to the
model. That helps with work such as reading many things and keeping a few lines of each.

- **Sealed.** The script runs in a QuickJS VM (WebAssembly) in a worker thread. It has no Node, files, network, timers
  or environment. Its one way out is calling the assistant's tools. It gets no scratch folder and no `models.*`, so it
  cannot call the AI service itself.
- **Same rules for tools.** Each call a script makes is an ordinary tool call: shown in the chat, and one that may
  change something waits for you with its real arguments. Away from the chat it does not run. A tool you chose
  **Always allow** for runs without asking from a script too, as often as the script calls it.
- **Bounded.** Vision adds two limits, because Pi Durable gives a script no deadline: 10 seconds of computing between
  two results, and 50 tool calls. Time spent waiting for a tool or for you does not count. Its output is cut at 16,000
  characters.
- Values a script keeps with `store()` stay in the conversation's database.

Small models are often poor at writing these scripts; leave it off if yours is. The app calls `chat.setCodeMode { on }`
at each start.

