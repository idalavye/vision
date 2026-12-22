# The lead: spaces, sessions and the assistant over them

Home is three columns. This page says what each does today, where its logic lives, and what is not built yet.

## The window

- **Left: the assistant and the spaces.** The assistant at the top, with one line of state ("watching 5 sessions") and
  the count of what waits on you. Under it one group per space (Task, Review, QA and On-call to start with), each with
  its sessions and a **+** that opens a new session in it. A session row shows its key, its name, one word of state and
  its last line. Only "Your move" is in the accent. Right-click a space to rename it, move it or remove it; "Add a
  space" adds Search, Analyze, Docs or one you name. Sessions whose name names no space you have sit under "Other".
  At the bottom: GitLab, Jira and Slack with what is bound from each, and all tasks.
- **Centre: the assistant's screen.** A headline with how many things wait on you, a card for each (a session's
  question or a task's ask) with the way to it, the step-by-step log of what the assistant saw and did, and the chat
  with three ready requests: summarise everything, start the QA runs, pause the reviews.
- **Centre: a session.** Its key and name, its state, the task's Jira issue, merge requests and Slack threads as chips,
  and "Opened in <space>, stays there". Follow, Stop or Resume, Queue, Ask the assistant, Open terminal and Open the
  task. Its run as it happens, read from pi's session file every few seconds: your messages, its words, the tools it
  ran, subagents it handed work to and the steps that failed. When two of its last steps failed it offers to keep your
  feedback in the space's memory file or to fix it in a new session. When it ends its turn on a question, the question
  stands in a card with quick answers. The message box sends a comment (it reads it when its current step ends) or a
  steer (it stops what it is doing and goes the new way).
- **Right: the panel.** Live (waiting on you, working, can wait), Sources (what Vision watches and the latest events),
  Terminal (the focused session's commands with their output, and the files it changed with lines added and removed)
  and Settings (the assistant's switches and the appearance). The title bar hides and shows both side columns.

## Where the assistant's freedom ends

On its own the assistant may only do what stays on this Mac, and only as far as you let it:

| Switch | Default | What it lets the assistant do |
|---|---|---|
| It makes small decisions itself | on | Stop, resume, queue and message sessions. |
| It may start sessions on its own | off | Start a session in a space. pi runs commands without asking, so this waits for you. |

There is no action for anything that leaves the Mac. Comments, approvals, merges and Slack or Jira messages are drafts
with a Send button, as [CONTRIBUTING.md](../CONTRIBUTING.md)'s first rule says. What the assistant was not allowed to do
shows in the log as "Would …, but …".

## Where it lives

- `app/Sources/VisionLead`: plain Foundation, tested in `app/Tests/VisionLeadTests`. `Space` and `SpaceList`,
  `SessionName` (`<space> <ref>`; a bare key is Task), and the `Orchestrator`: it takes the core's session reports,
  turns changes into decisions, keeps the holds it set (stopped, queued) until the session moves again by itself, lists
  what waits on you and decides on each action under the policy. It returns effects; it does no I/O.
- `app/Sources/Vision/Lead*.swift`: the screens, and `LeadModel`, which carries the effects out through the core and
  keeps spaces, the policy and the last 100 decisions in Vision's settings.
- The core: `sessions.list` gives each session's `space` and `lastLine`; `sessions.run` reads a run (steps, commands
  and output, changed files) for the app only, never for the AI service; `sessions.start` starts pi in print mode in a
  folder with a brief, named `<space> <ref>`; `sessions.stop` stops one it started; `sessions.remember` appends feedback
  to `~/.vision/memory/<space>.md`. Vision's extension for pi takes `pi.send` with `mode: "steer"` and `pi.stop`, which
  stops the run under way (Escape in pi's own window). Sessions running an older copy of the extension need it
  installed again from Settings → Tools.

## Not built yet

- The assistant does not yet act by itself on a schedule: its decisions come from what the core reports and from your
  presses and ready requests. Letting the AI behind the chat call these actions is the next step.
- The memory file is written, but sessions are not yet given it when they start.
- Changed lines are counted from the edits a session made (lines written and lines they replaced), not from git.
- GitLab review requests, Jira "ready for QA" and Slack on-call threads do not yet open sessions in their space.
- The interface is in English.
