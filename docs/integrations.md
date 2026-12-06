# Connecting GitLab, Slack, Jira and pi

GitLab, Slack and Jira connect with a token you create, in **Settings → Tools**. Following is read-only. The only
things Vision ever writes are the review actions on a GitLab merge request, and each of those is one button you press:
nothing is sent, reacted to, resolved or approved on its own. Tokens are kept in the macOS Keychain and handed to the core in memory.

None needs a webhook or a public address. Vision asks GitLab and Slack what is new every 30 seconds and Jira every
60, so it works from behind a firewall. GitLab can also be given a webhook for
[instant updates](#instant-updates-optional), as an option.

## What a task is waiting on you for

A task under "Waiting on you" lists why, above its flow. GitLab asks you to reply to each unresolved thread someone else
spoke in last (**Open thread** takes you to it) and to look at a failed pipeline; the first goes away when you reply,
the thread resolves or you press **No reply needed** on it, the second when the pipeline passes or the merge request is merged or closed. Slack asks you to
answer a followed thread whose newest message is someone else's, until you post there, and to read each related channel
message. Jira asks you to answer a comment that mentions you, and to look at an issue of yours that someone
reopened. **Done** and **Not needed** take a line off the list and send nothing. When the last one goes, the task returns
to "Can wait", unless you moved it to waiting yourself.

## The chips on a task

Everything a task follows is a chip in its platform's colour. Click it to open the issue, merge request, thread or
channel in your browser; right-click it for **Copy link**. **Threads** and **Prompt** are buttons at the end of the chip.
Hover to read what was cut short.

The page's address comes from the connected tool: the Jira address and the issue's key, the address GitLab gives for the
merge request, or your Slack workspace's address. A chip bound before this, or before you connected the tool, gains its
page at the next check. A fainter chip has no page yet, and its tooltip says why. A session has none.

## GitLab

**What you get.** For every merge request a task binds: comments and review comments, approvals, new commits, the
pipeline's verdict, merged or closed. An unanswered comment from someone else, or a failed pipeline, moves the task back
to "waiting on you"; a comment on a thread that is already resolved only lands in the flow. The binding's label follows the merge request (`open · pipeline failed`).

**Connect.**

1. In GitLab: your avatar → **Edit profile** → **Access tokens** → **Add new token**. Name it "Vision", pick the
   **read_api** scope, create it and copy the token (`glpat-…`).
2. In Vision: **Settings → Tools → GitLab**. Leave the address empty for gitlab.com, or enter your company's GitLab.
   Paste the token, press **Test**, then **Connect**.

**Follow a merge request.** Open a task → **Bind an issue or merge request** → paste the merge request's link
(or write `group/project!7`). Vision checks that it exists and binds it as `group/project!7`.

Binding takes note of where the merge request stands and replays nothing; what happens after that flows in.

**Suggested merge requests.** When a task binds a Jira issue (say `PAY-1312`), Vision looks for open merge requests
that carry that key in their title, description or source branch, among those your token can see, and offers up to
five under **Suggested** on the task, newest first. **Bind** or **Bind all** binds them; **×** dismisses one for that
task for good. Nothing is bound on its own and nothing is written to GitLab or Jira. A suggestion goes away when its
merge request is merged or closed. A finished task is offered nothing.

GitLab searches titles and descriptions but not parts of branch names, so a merge request that names the key only in
its branch is found when it is yours or among the 100 most recently updated open ones your token can see.

**Review a merge request.** On the task, press **Threads** on the merge request's chip. Its discussions open in
order: the lines each one is about, what was said, and a reply box.

- **Previous** and **Next**, or **J** and **K**, step through the threads.
- Write the reply yourself, or press **Draft with Vision**. **Ask for a revision** rewrites the draft from an
  instruction ("shorter", "ask for a test"). A draft is kept beside its thread until you send or discard it.
- **Send to GitLab** posts the reply to that thread. **Resolve thread** and **Approve** do what they say, and
  **Revoke approval** takes an approval back.
- **No reply needed**, or **N**, is for a thread that asks nothing of you. It stops counting as waiting and you move to
  the next one that does. It is kept on this computer; nothing is sent. **Needs a reply after all** takes it back, and
  a new comment from someone else does too.
- **Send 👍 to GitLab** reacts to the thread's newest comment, then does the same.

Send, Send 👍, Resolve (or Reopen) and Approve (or Revoke) are the only things that write to GitLab, and they need a token with the **api** scope instead of
read_api. With a read-only token they answer "This token can only read" and send nothing.

### Instant updates (optional)

With a project webhook, GitLab tells Vision the moment something happens, and Vision reads that merge request at once.
The webhook is only the signal: what lands in the task is read through the API with your access token, exactly as the
30-second check reads it, so nothing appears twice and nothing a webhook's body says is written anywhere.

**You need a tunnel or a relay.** Vision's listener is on `127.0.0.1` only, so GitLab cannot reach it by itself. Run
something that gives you a public `https://` address and forwards it to `127.0.0.1:4747` (the settings show the port in
use). Vision does not start one, open a port or create the webhook for you.

**What that exposes.** The public address forwards to a listener on your Mac, so anyone who finds it can send requests
to it. The secret token is what keeps strangers out: a request without it is refused with 401. The same listener serves
every extension's webhooks, so forwarding all of it also exposes `/hooks/webhooks/event` (behind its own token) and
any webhook of your own extensions (which are only as safe as the check they make). If your tunnel can, forward only
`/hooks/gitlab/`. Use `https://`, or the token travels unprotected, and stop the tunnel when you stop using it.

**Set it up.**

1. In Vision: **Settings → Tools → GitLab**, connected → switch on **Instant updates**. Enter the tunnel's address under
   **Public address**, then copy the **URL** and the **Secret token**.
2. In GitLab: the project → **Settings → Webhooks → Add new webhook**. Paste the URL and the secret token, and tick
   **Comments**, **Merge request events** and **Pipeline events**. Each project needs its own webhook.
3. Comment on a bound merge request. It appears in the task, and Settings shows when the last event arrived.

**The safety net.** The check carries on, because GitLab does not guarantee delivery and Vision hears nothing while it
is closed. A project that sent an event in the last 10 minutes is checked every 5 minutes; all others every 30 seconds.
After a restart everything is checked straight away.

**A new secret.** Press **New secret** (`gitlab.rotateWebhookSecret`) and paste the new one into each project's webhook;
the old one is refused from then on. It is kept in `~/.vision/extension-data/gitlab/webhook-token`, readable by you only.

## Slack

**What you get.** A task follows Slack in two ways:

- **A thread, always.** Every new message in it lands in the task.
- **A channel, when related.** Only messages that mention you, or that name the task or something it binds (its issue
  key, a merge request such as `!7`), land in it, each with the reason it matched.

**Connect.**

1. Go to <https://api.slack.com/apps> → **Create New App** → **From a manifest**, pick the workspace, and paste:

   ```yaml
   display_information:
     name: Vision
     description: Lets Vision read the threads and channels my tasks follow.
   oauth_config:
     scopes:
       user:
         - channels:history
         - groups:history
         - channels:read
         - groups:read
         - users:read
   settings:
     org_deploy_enabled: false
     socket_mode_enabled: false
     token_rotation_enabled: false
   ```

2. **Install to Workspace**, then open **OAuth & Permissions** and copy the **User OAuth Token** (`xoxp-…`).
3. In Vision: **Settings → Tools → Slack**. Paste the token, press **Test**, then **Connect**.

The token acts as you, so Vision sees the channels you are in. All five scopes are read-only.

**Follow a thread.** In Slack, on the thread's first message: **⋯ → Copy link**. In Vision, open a task →
**Follow in Slack** → paste the link.

**Follow a channel.** Open a task → **Follow in Slack** → write `#channel-name`.

## Jira

**What you get.** For every issue a task binds: status changes, new comments, assignee, priority and due date changes,
each with the project's name. What you did yourself is left out. The binding's label is the issue's status. These land
in the flow without moving the task; only an ask does that:

- A comment that mentions you asks "Answer Elif on PAY-1312". It settles when you comment on the issue afterwards.
- An issue assigned to you that someone else moves out of a **done** status asks "Look at PAY-1312: Elif reopened
  it". It settles when you comment or change its status, when it is done again, or when it stops being yours.

**Open issue** on an ask takes you to Jira. **Done** takes the line off and sends nothing.

**Connect: Jira Cloud** (`https://yourteam.atlassian.net`).

1. Open <https://id.atlassian.com/manage-profile/security/api-tokens> → **Create API token**. Choose the plain one,
   **not** "Create API token with scopes": a scoped token only works through another address, which Vision does not use
   yet. Atlassian ends every token within a year. Copy it.
2. In Vision: **Settings → Tools → Jira**. Enter the site's address, the email you sign in with, and the token. Press
   **Test**, then **Connect**.

**Connect: Jira Data Center or Server** (your company's own, 8.14 or newer).

1. In Jira: your avatar → **Profile** → **Personal access tokens** → **Create token**. Copy it.
2. In Vision: **Settings → Tools → Jira**. Enter the address as you open it (with its path, such as `/jira`, if it has
   one), leave **Email** empty, paste the token, press **Test**, then **Connect**.

The email is what tells the two apart: with one, Vision signs in to Jira Cloud (Basic); without one, to Data Center
(Bearer).

**Permissions.** Neither kind of token can be limited to reading: it can do what your account can. Vision only sends
GET requests. The account needs **Browse projects** on the projects you bind, and to be allowed to see any comment or
issue security level it should read.

**Follow an issue.** Open a task → **Bind an issue or merge request** → paste the issue's link or write its key
(`PAY-1312`). Vision checks that it can read it. The first look replays nothing; a mention you had not answered yet is
still asked about.

**Name a task by its issue.** A task goes by the key of its first Jira issue (`SAS-5555`) wherever Vision shows it, and
that key works wherever you would type the id. Give it in **Jira key** when you create a task, or later on the task page
with **Add Jira key** (**Change Jira key** to change or remove it). A key or the issue's link both work. The assistant
can do it too. The key is an ordinary Jira binding, so the issue is followed like any other. Nothing is sent to Jira.

Connected, Vision reads the issue first and refuses one it cannot find. Not connected, it takes the key as written, as a
label only, and says so; the status fills in once you connect.

**Where it is kept.** The token is in the Keychain (`tool_key:jira`), the address and email in
`~/.vision/config.json` under `tools.jira`. `extension-data/jira/state.json` holds only what was last seen.

**What is not built.**

- Writing: no comments, no transitions, no assigning.
- Scoped Cloud API tokens, OAuth, and signing in with a password.
- Changes to other fields (summary, description, sprint, links), edited or deleted comments, attachments.
- Finding your issues on its own: an issue is followed once a task binds it.
- Each look reads the newest 100 comments of an issue.

## pi sessions

Vision reads your pi sessions from their files with no setup. To talk with a running one, install Vision's extension:
**Settings → Tools → pi sessions → Install in pi**.

**What it does.** It writes one file, `~/.pi/agent/extensions/vision.js` (under `PI_CODING_AGENT_DIR` if you set that
for Vision), and nothing else in pi's folder. **Remove from pi** deletes it. Sessions you start afterwards load it;
run `/reload` in ones already open. After a Vision update the row says **Update** when the file is old.

**Send a prompt.** A connected session has **Prompt** on its row in Sessions, and on its chip in a task that binds it
by name. What you send appears in that terminal as your own message and runs there. If the agent is busy it waits
until the run ends. The task's flow records it as from You. Slash commands are sent as plain text, not run.

**Hear from a session.** The agent has a `message_vision` tool; ask it, for example, "tell Vision when the tests pass".
The message lands in the flow of the tasks that bind the session by name (or, if none does, the tasks that bind its
issue) and moves them to "waiting on you". With no task it shows on the session's row.

**The connection.** The extension connects to 127.0.0.1; Vision listens only while the file is installed. The port and
a new token each start are in `~/.vision/extension-data/pi/link.json`, readable by you alone. Each side proves it
knows the token without sending it, so another program that takes the port later cannot put a prompt in a session.
Only interactive (and `--mode rpc`) sessions connect; `pi -p` and subagent runs do not.

**Limits.** pi only. A prompt is text, up to what fits one line of the protocol; no images. Replies are not streamed
back: Vision shows what the agent chooses to send. Two processes on one session: the one that connected last receives.

## Trying it with demo accounts

A free GitLab account and a free Slack workspace are enough.

1. **GitLab.** Create a project, push a branch and open a merge request. Create a token and connect as above. In
   Vision, create a task and bind the merge request's link. Then, as a second user or yourself from the browser, add a
   comment on the merge request: within half a minute it appears in the task's flow. Your own comments arrive as
   "You" and do not wake the task; someone else's do.
2. **Slack.** Create a workspace and a channel, say `#demo`. Create the app and connect as above. Post a message in
   `#demo`, copy its link and follow it from the same task. Reply in the thread from another member (or a second
   account): the reply lands in the task. To try the channel rule, follow `#demo` from the task and post a message
   that names the merge request (`!1`) or the task's id.

3. **Jira.** Create a free Jira Cloud site with one project and an issue, and connect as above. Bind the issue's link
   to the same task. Then, from a second account, change its status, assign it to yourself and add a comment that
   mentions you: within a minute the three appear in the task's flow and the mention is asked. Answer it from your own
   account and the ask goes.

**Watching** shows each connection, how much it follows, and any problem it ran into.

## Limits today

- Slack is read-only: there is no replying to a thread from Vision.
- Drafts come from Vision's own assistant. Handing a thread to the coding session that did the work is not built.
- There is no "request changes", and no starting a new thread on a line: only replies to threads that exist.
- Polling, every 30 seconds (Jira: every 60). Only GitLab, with its webhook set up, brings anything sooner.
- Slack's channel rule is a word match, not a judgment: it does not yet ask the model whether a message is related.
- A merge request is followed once a task binds it. Vision does not yet find the merge requests assigned to you on
  its own.
- Jira is read-only: commenting on an issue or moving it from Vision is not built.
- The Jira extension has been checked against a stand-in, not yet against a real Jira.
