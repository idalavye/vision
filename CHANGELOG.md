# Changelog

What changed in Vision, for the person using it. The app shows this file under "What's new", and the release workflow
puts a version's section into its GitHub release.

Keep the shape: `## Unreleased` first, then one `## X.Y.Z - YYYY-MM-DD` section per version, newest first, with one
short `- ` line per change. `scripts/bump-version.mjs` turns Unreleased into the new version's section.

## Unreleased

## 0.6.0 - 2026-12-23

- Home is three columns: the assistant and your spaces (Task, Review, QA, On-call and any you add) with their sessions on the left, the assistant's screen or a session in the middle, and a panel with what is live, your sources, a session's terminal and changes, and settings on the right.
- The assistant watches every session and keeps a step-by-step log: what started, finished, stopped or waits on you. "Waiting on you" stands at the top of its screen.
- Open a session to follow its run, comment while it works or stop it and steer it somewhere else, stop and resume it, and answer its question in place.
- Start a session in a space from the sidebar's +. It is named `<space> <key>` and stays in that space.
- A session that got stuck offers to keep your feedback in that space's memory file, or to fix it in a new session.
- The assistant may stop, resume, queue and message sessions on this Mac on its own; starting sessions on its own stays off until you turn it on. Nothing leaves your Mac without your Send.
- Changed: Vision has its own calm look, in warm neutrals with serif headlines, in light and dark.

## 0.5.0 - 2026-12-06

- Fixed: the notch panel is sized from your screen's own notch instead of fixed numbers, and is a pill as tall as the menu bar where there is none.
- Settings has a list of its sections on the left: it marks where you are, and a click goes there. A narrow window hides it.
- Changed: the merge request review page is compact, so more threads and more of a conversation fit on screen, and long diff lines scroll sideways.
- Updating is one click: "Install and relaunch" downloads the new version, checks its signature and notarization, puts it in place and opens it again. No disk image and no dragging.
- Vision asks before it restarts while the assistant is answering, a piece is running or something you typed is not sent.
- Where Vision cannot replace itself, such as when it runs from the disk image, it says why and offers the disk image as before.
- A task's bound chips are one size and in their platform's colour, and a click opens the issue, merge request or Slack message in your browser; Threads and Prompt are buttons at the chip's end.
- Give a task its Jira key, when you create it or on its page, and it goes by that key instead of `T-9` everywhere.
- Type the key wherever an id works, including with the assistant. Nothing is sent to Jira.

## 0.4.0 - 2026-12-05

- The assistant can start a task when you ask, bound to its Jira issue or merge request.
- MCP support now uses Pi's own client: resources, prompts (`/prompt` in the message box), pictures, long answers saved and read in parts, lists that follow the server, and reconnecting by itself.
- Sign in to remote MCP servers with OAuth from Settings; tokens stay in the Keychain.
- Settings adds, edits and removes MCP servers, switches servers and single tools off, and takes secrets for `${NAME}` in headers and variables. `mcp.json` also takes the `mcpServers` shape.
- Changed: MCP tools are now named `mcp__server__tool`, and in code mode a script gets their whole result.
- The Pi packages are at 1.8.0. The conversation database is migrated on first start; an older Vision may not read it afterwards.
- Fixed: times such as "now" and "5m" keep up with the clock instead of standing still until something else changes.
- Comments, chat answers and release notes are shown as formatted text: headings, lists, tables, code you can copy, and the folded sections bots send. Pictures are never loaded, and links open only when you click them.

## 0.3.0 - 2026-12-04

- Setup and Settings have a Permissions section: what macOS has to allow, what you lose without it, and a button to fix it.
- Fixed: typing J or K in a review reply no longer jumps to another thread. Escape leaves the reply box.
- In a merge request review, say a thread needs no reply, or send a 👍 and move on.
- Split a task into pieces: each runs pi in its own git worktree, and you start, merge or discard it with a button.
- The assistant reads Jira issues, merge requests, followed Slack threads, tasks and coding sessions before it answers about them, and says so when it cannot.
- The chat shows each thing the assistant read or ran, and whether it failed.
- Add your own MCP servers in `mcp.json` and see them under Settings. The assistant asks before it runs a tool that may change something.
- Skills: put a folder with a `SKILL.md` in the data folder, and the assistant reads it when a request calls for it.
- Code mode, off until you switch it on in Settings: the assistant writes a sealed script for work that takes many tool calls.
- Type `/model` in the message box, or click the model's name under it, to switch models without opening Settings.

## 0.2.1 - 2026-12-03

- Open Vision at login, from Settings. Opened that way, it stays out of your way: no window comes forward.

## 0.2.0 - 2026-12-03

- Vision tells you when a newer version is out, downloads it and checks it, and shows what changed after you install it.
- Each waiting task says what it is waiting on you for.
- Unread marks on tasks, a count on the Dock icon, and macOS notifications.
- Jira: connect it in Settings to see the status, comments, assignee, priority and due date of the issues your tasks bind.
- GitLab can send Vision events the moment they happen, through a webhook, beside the regular checks.
- Tasks suggest the open merge requests for their Jira issue.
- GitLab events show their repository and thread, and a reply opens that thread.
- Send a prompt to a running pi session from Vision, and let it message you back.
- Start a task with "+" or Command-N, from a title or a pasted merge request, issue or Slack link.
- Delete a task.
- Attach images to a chat message.
- The assistant can change a task's state, and only says it did something when it did.
- Back and forward in the title bar, and Vision's mark takes you Home.
- Clicking an activity opens its task on that activity.
- The notch opens when you rest the pointer on it.
- Choose a light or dark appearance, or follow macOS.
- The newest messages and events stay readable above the message box.
- A custom or local AI service that needs no key works without one.
- Fixed: a Keychain question no longer leaves the window empty, and quitting no longer leaves the core running.
- Fixed: two copies of Vision open at once no longer both write to the same data. The second one says so instead.
- The disk image opens to a drag-to-Applications window.

## 0.1.2 - 2026-12-02

- Review a merge request's threads in Vision: read them in order, draft replies, send them, resolve and approve.
- The assistant can write or revise a reply draft. Nothing is sent until you press the button.

## 0.1.1 - 2026-12-02

- GitLab: comments, approvals, new commits and pipelines of bound merge requests flow into their tasks.
- Slack: a task can follow a thread, or a channel when a message is about it.
- The assistant sees your open tasks.

## 0.1.0 - 2026-12-02

- Tasks that bind a Jira issue, merge requests, Slack threads and coding-agent sessions.
- A notch that shows what is waiting on you.
- Chat with Anthropic or any OpenAI-compatible service, with your key kept in the Keychain.
- Your pi sessions are listed and bound to tasks by their names.
- Webhooks and your own extensions can write into tasks.
