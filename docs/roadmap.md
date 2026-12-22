# Roadmap: Vision as the lead for your agents

Vision follows an engineer's tasks today. Next, it becomes the place where that engineer runs and steers the coding
agents doing the work: one assistant over every session, sessions grouped by the kind of work they do, and a way to step
into any one of them. It stays a native macOS app in Swift and SwiftUI, over the same core.

These goals were worked out in December 2026 under the working name "Puddle Kit", first as a separate app on Pi Roam.
That app is not being built: its goals belong to Vision, and they are written down here. Nothing below is built yet
unless it says so.

## What does not change

- **Native.** The app stays SwiftUI, drawn from the tokens in `Theme.swift` (Puddle's light and dark themes). Calm, like
  a good desktop chat app: nothing that tires the eye, nothing moving while idle.
- **The rules in [CONTRIBUTING.md](../CONTRIBUTING.md).** Above all the first: nothing is sent without the engineer.
  Every goal here keeps it, including the assistant that decides on its own (see [the lead](#1-the-assistant-as-the-lead)).
- **A small kernel.** New behaviour arrives as extensions. A feature that names a service is an extension.
- **The AI connection.** Anthropic, a company gateway or a local server, as today. Vision is for a computer where only a
  company's own models may be used, so nothing here may need one particular provider.

## The day this is for

One engineer holds three roles every day:

1. **Their own tasks.** Several Jira issues at once, each with merge requests: their pipelines, the comments on them,
   the comments on the issue, and the replies to their own comments.
2. **Review.** Teammates' merge requests.
3. **QA.** When an issue reaches "ready for QA" it can be assigned to them: they test it and write its acceptance tests.

Around that, Slack channels they are responsible for, and on-call: when something breaks, they start a pi session to
debug it. Today each of these is a tab in a terminal, and keeping up with them all is the hard part. GitLab matters
most; Slack is where things slip.

## The goals

Each goal says what is wanted, what Vision already has, and what is missing.

### 1. The assistant as the lead

**Wanted.** One assistant over every session, not a session of its own: the engineer's general assistant, a mix of a
chat assistant and an orchestrator.

- It starts, stops and reads sessions, and sends them messages ("the engineer asks for this, do it").
- Sessions can reach it too: a session that is stuck or done tells the lead, not only the engineer.
- It makes the decisions itself, all of them, within Vision.
- After each step it leaves a short summary. What needs the engineer's decision, or matters more, stands out from the
  rest.
- The engineer talks to it by typing. No voice for now.

**There today.** The chat assistant reads tasks, issues, merge requests, followed threads and sessions, and creates
tasks and changes their state without asking (`create_task`, `set_task_state`, `set_task_key`). Vision's pi extension
lets the engineer prompt a running session and lets a session reach Vision with `message_vision`. Delegation starts a
piece's session in its own worktree, on a press.

**Missing.**

- Tools that let the assistant start a piece or session, stop one, send it a prompt and read its reply. Delegation's
  own "Not in this version" names the first step: the assistant drafting pieces.
- `message_vision` reaching the assistant, so a session can ask the lead before it asks the engineer.
- A decision log in the task's flow: what the lead started, stopped or sent, and why, one line each.
- Summaries per step, and a stronger look for asks that need a decision.

**Where its freedom ends.** "Decides on its own" covers what stays on this Mac: starting, stopping and prompting
sessions, splitting a task into pieces, moving tasks between states. Anything that leaves the Mac (a comment, an
approval, a merge, a Slack or Jira message) is still a draft with a Send button. Starting a session is not harmless,
because pi runs commands without asking (see [delegation.md](delegation.md)), so the lead starts sessions on its own only
when the engineer has switched that on.

### 2. Spaces

**Wanted.** The rail on the left groups sessions into spaces by the kind of work: Task, QA, Review. Not a fixed set:
the engineer adds spaces such as Search or Analyze later. Each space hands its sessions to its own agents. A session
stays in the space it was opened in; there is no switching modes.

**There today.** A pi session's name already says its kind: an issue key is a task, `review` plus a key is review, `qa`
plus a key is QA (`core/src/extensions/sessions/pi.ts`). Home has a rail of tasks, and Sessions lists sessions.

**Missing.** A space as a thing of its own: a name, an icon, a brief or skill its sessions start with, perhaps its own
model. Spaces the engineer adds. Session names that follow `<space> <key>` for any space, not only the three.

### 3. Following and steering a session

**Wanted.** From the middle of the window, open any session and follow it as it works. Leave a comment along the way.
If it is heading the wrong way, stop it and turn it. A session can call subagents and can ask the engineer questions
(Q&A).

**There today.** **Prompt** on a connected session; the prompt waits until the agent's run ends. Replies are not
streamed: Vision shows what the agent chooses to send. A piece's headless session cannot be prompted while it runs.

**Missing.** The session's run shown live in the app. Stop, then steer, without a terminal. A question from a session
arriving as an ask the engineer answers in place. A side panel beside the session: its terminal, its changes and its
notifications, with what it shows chosen in Settings.

### 4. Agent tooling that comes with Vision

**Wanted.** In pi, subagents, Q&A, session and context management all come from extensions, and pi's core is small on
purpose. Used one by one, subagents were hard to use well. Vision should bring the common ones, set up to work together,
so subagents earn their keep.

**There today.** Vision's pi extension adds `message_vision` and the prompt link.

**Missing.** Subagents, asking the engineer, and handing context to a fresh session, shipped with the extension Vision
installs in pi (or a second package beside it). Which existing community extensions to adopt, and which to write, is
open.

### 5. Agents that learn when they get stuck

**Wanted.** A session sometimes gets stuck and works around the problem. What it learned should not be lost:

- When the engineer gives feedback, the agent saves it to a memory file on this Mac and says so ("saved, I won't ask
  you this again").
- When the trouble is in a skill or an MCP tool, the agent offers to fix it in a new session.

**There today.** Skills in `<data folder>/skills`; MCP servers, with their state shown in Settings.

**Missing.** The memory file (where it lives, and whether it is per repository, per space or per agent), a tool to
write it, and an ask that offers "fix this skill in a new session". The team's own skills already cover some of this.

### 6. Work comes to Vision

**Wanted.** Vision manages the engineer's GitLab, Jira and Slack, not only the merge requests they bound by hand.

**There today.** Reading and asks for all three; replies and review actions on GitLab, each on a press; suggestions of
merge requests for a task's Jira issue. Slack and Jira are read-only.

**Missing.**

- Finding the merge requests assigned to the engineer, and review requests, without binding them first. Each can open
  a review session in the Review space.
- An issue that moves to "ready for QA" and is assigned to the engineer opening a QA task.
- An on-call thread in a followed Slack channel offering a debug session, started on a press.
- Replying in Slack and commenting on Jira, as drafts with a Send button.

## The foundation

The core runs the assistant on Pi Durable today and reads pi's own sessions. Pi Roam, which Earendil released as an
alpha on 21 December 2026, is built on Durable and Chord and adds a plugin system, shared sessions and a web app. The
first idea was to build on Pi Roam. With the app staying native, the open question is narrower: whether the core takes
anything from Pi Roam (its plugins, shared sessions), or stays on Durable and pi. In its alpha, Pi Roam's agents run with
full access to the machine, with no sandbox.

## A suggested order

1. The lead's session tools (start, stop, prompt, read) and the assistant drafting pieces.
2. Spaces in the rail, with sessions named by space.
3. A live session view, with stop and steer.
4. Questions from sessions as asks.
5. The memory file and its tool.
6. Merge requests, review requests and QA assignments found without binding.

## Open questions

- Which steps may the lead take without a press, and is "start sessions on its own" one setting or one per space?
- Where does the memory file live, and what goes in it?
- Which pi extensions for subagents and Q&A to adopt, and which to write.
- Does the core take anything from Pi Roam?
- The design: the canvas in the README comes first ([CONTRIBUTING.md](../CONTRIBUTING.md)). The rail of spaces, the
  lead's screen and the session view need to be drawn there.
