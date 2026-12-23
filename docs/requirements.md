# Requirements: Vision, the lead for your agents

This is what Vision is to become. It replaces the separate app that was planned under the name "Puddle Kit": that app
is not being built, and its requirements are Vision's now. The app stays native, in Swift and SwiftUI, on macOS, over
the same core.

The rest of the docs say what Vision does today. This one says what it should do. Home's three columns, spaces and the
lead's session tools are built; [lead.md](lead.md) says what they do and what is not built yet. Anything else here is
not built unless [What Vision keeps, changes and drops](#what-vision-keeps-changes-and-drops) says so.

## Who it is for

One engineer who keeps several pieces of work going at once and hands most of them to coding agents (pi sessions). In a
day they hold three roles:

1. **Their own tasks.** Several Jira issues at once, each with merge requests: their pipelines, the comments on them,
   the comments on the issue, and the replies to their own comments.
2. **Review.** Teammates' merge requests.
3. **QA.** When an issue reaches "ready for QA" it can be assigned to them: they test it and write its acceptance tests.

Around that, Slack channels they are responsible for, and on-call: when something breaks, they start a session to debug
it. Today each of these is a tab in a terminal, and keeping up with them is the hard part. GitLab matters most; Slack is
where things slip. They use this at work, on a computer where only the company's own models may be used.

## The idea

Chat is not the point. Managing the agents is. The engineer splits work into **spaces** (Task, QA, Review, and more
they add) and gives each space's work to its own sessions. One **assistant** sits over all of them: it starts and stops
sessions, tells them what to do, hears from them, and decides on its own, so the engineer can read a short summary and
step in only where it matters. Any session can be opened, followed and turned.

## The window

Three columns, calm like a good desktop chat app.

### Left: the assistant and the spaces

- The **assistant** at the top, with one line of state ("watching 7 sessions").
- Under it, one group per **space**, each with its sessions and a count. Task, QA and Review exist from the start; the
  engineer adds others, such as Search or Analyze, and can rename, reorder and remove them.
- Each session shows its name, one word of state (Working, Waiting on you, Done, Queued, Stopped) and its last line.
  Only "Waiting on you" stands out; there are no badges.
- A **+** on a space opens a new session in it.
- A session stays in the space it was opened in. There is no switching modes.

### Centre: the assistant's screen

- **Waiting on you** at the top: the sessions and tasks that need the engineer, each with what it needs and an Open
  button.
- **Decisions**: what the assistant did, newest first, one line each with its time (started, stopped, sent a message,
  split a task, queued a QA run). A line opens the session it is about.
- **The chat** at the bottom, short: the engineer writes to the assistant here, with a few ready requests ("summarise
  everything", "start the QA runs", "pause the reviews"). Typing only; no voice.

### Centre: a session

- The space it belongs to, its name, its state, and "opened as <space>, stays that way".
- Its run as it happens: what it read, ran and changed, and the messages the assistant sent it, in the flow.
- A message box to comment while it works. **Stop** and **Resume**, and **Ask the assistant**.
- The session can call subagents and can ask the engineer a question, which arrives as an answer box in place.
- The task it works for (its Jira issue, merge requests and Slack threads) one click away.

### Right: the side panel

- Tabs: **Terminal** (the session's terminal), **Changes** (the files it changed, with lines added and removed),
  **Notifications** (what waits and what finished) and **Appearance**.
- Appearance switches space icons, macOS notifications and a monospaced session flow on and off.
- The panel can be hidden.

### Look

Puddle Design System, light and dark, from the tokens in `Theme.swift`. Calm and not tiring: nothing moves while idle,
and Reduce Motion is respected. The look of the terminal, the chat, the side panel, the icons and the notifications can
be adjusted.

## The assistant

- It is the engineer's general assistant over every session, not one more session.
- It starts, stops, reads and sends messages to sessions ("the engineer asks for this, do it"). Sessions can reach it
  as well as the engineer: a session that is stuck or done tells the assistant.
- It makes the decisions itself, about everything inside Vision.
- After each step it leaves a short summary. What needs the engineer's decision, or matters more, stands out from the
  rest.
- It knows everything that happens in the sessions: their events reach it.

**Where its freedom ends.** On its own, the assistant may do what stays on this Mac: start, stop and message sessions,
split a task into pieces, move tasks and sessions between states. Anything that leaves the Mac (a comment, an approval,
a merge, a Slack or Jira message) is a draft with a Send button, as [CONTRIBUTING.md](../CONTRIBUTING.md)'s first rule
says. Because pi runs commands without asking, the assistant starts sessions on its own only when the engineer has
switched that on.

## Sessions and their tooling

- Sessions are pi sessions. Subagents, asking the engineer, and session and context management come with Vision, set up
  to work together, so subagents are used well. (In pi each of these is a separate extension, and its core is small on
  purpose.)
- When a session gets stuck and works around it, what it learned is kept: feedback the engineer gives is saved to a
  memory file on this Mac, and the agent says so ("saved, I won't ask you this again").
- When the trouble is in a skill or an MCP tool, the agent offers to fix it in a new session.

## Work comes to Vision

- GitLab: the merge requests the engineer owns, is asked to review and is assigned, their pipelines, threads and replies,
  found without binding them by hand. A review request can open a session in Review.
- Jira: the issues they work on and the ones assigned to them for QA. An issue that reaches "ready for QA" can open a
  session in QA.
- Slack: the channels and threads they are responsible for. An on-call thread offers a debug session, started on a
  press.
- Replies in GitLab, Slack and Jira are drafts the engineer sends.

## What Vision keeps, changes and drops

| Today | From now on |
|---|---|
| The core: kernel, tasks, bindings, events, asks, suggestions, the data folder, extensions | **Keep.** Tasks stay the record of a piece of work; sessions in spaces work for them. |
| GitLab, Jira and Slack extensions, and the merge request review screen | **Keep.** The thread-by-thread review screen is where a Review session's work lands. |
| The assistant on Pi Durable, MCP servers, skills, code mode, the AI connection | **Keep.** The assistant gains the session tools above and becomes the lead. |
| Delegation: pieces in their own worktrees and sessions | **Keep.** It is how the assistant starts work; it may start pieces on its own when allowed. |
| Vision's pi extension (Prompt, `message_vision`) | **Keep and extend**: steer and stop are built; messages reaching the assistant are not yet. |
| Session names `<key>`, `review <key>`, `qa <key>` | **Changed** to `<space> <ref>` for any space (built). |
| Home: the chat in the centre, a rail of tasks on the right | **Changed** to the three columns above (built, see [lead.md](lead.md)). |
| The Tasks and Sessions screens | **Change**: their lists move into the left rail and the assistant's screen; a task's own page stays. |
| Watching (connected sources) | **Keep**, inside Settings. |
| The notch, updates, Login item, permissions, Keychain | **Keep.** |
| The earlier "Puddle Kit" plan: a separate app on Pi Roam's web app | **Drop.** Vision stays native. |

## Foundation

The core runs the assistant on Pi Durable and reads pi's own sessions. Pi Roam (Earendil's alpha from 21 December 2026)
is built on Durable and Chord, with plugins, shared sessions and a web app. Vision does not use Pi Roam's app. Whether
the core takes anything from it is open. In its alpha, Pi Roam's agents run with full access to the machine.

## Open questions

- Are the lead's two switches (small decisions, starting sessions) enough, or should they be set per space?
- The memory file is per space today (`~/.vision/memory/<space>.md`). Should it also be per repository, and what goes
  in it?
- Which pi extensions for subagents and Q&A to adopt, and which to write.
- Does a space have its own brief, skills or model?
- Does the core take anything from Pi Roam?
- The design canvas linked in the README comes first ([CONTRIBUTING.md](../CONTRIBUTING.md)): the three columns need
  to be drawn there before the screens change.
