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

All of them only read, through the connection the extension already has. A service that is not connected, or a thing
that cannot be read, comes back as a plain sentence.

**What a tool reads goes to the AI service you connected**, as your messages do. `read_session` leaves out what a
session's own tools printed, which holds file contents and sometimes secrets.

Besides these it has one tool that changes something, and only inside Vision: `set_task_state`.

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
