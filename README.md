<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Vision's icon: a dot inside two rings">
</p>

<h1 align="center">Vision</h1>

<p align="center">
  A desktop assistant for one engineer, on macOS.<br>
  Your tasks in one place, each with its Jira issue, merge requests, Slack threads and coding sessions.
</p>

<p align="center">
  <a href="https://github.com/idalavye/vision/releases/latest"><img src="https://img.shields.io/github/v/release/idalavye/vision?label=release&color=0369a1" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20Silicon-0369a1" alt="macOS 15 or later, Apple Silicon">
</p>

![Vision's Home: the chat in the centre, your tasks in a rail on the right](docs/images/home.png)

Review a merge request thread by thread: the lines, what was said, a reply you write or let Vision draft, and a Send
button that is the only thing that posts.

A **task** is the core item: it goes by its Jira key (`SAS-5555`), or by an id like `T-14` without one, and binds a
Jira issue, GitLab merge requests, Slack threads and coding-agent sessions. Events on anything bound flow into the task, in order. Vision drafts; nothing is sent until
you send it.

![A task's flow: what is bound to it, and every event in order](docs/images/task.png)

## Install

Download `Vision-<version>-arm64.dmg` from [the latest release](https://github.com/idalavye/vision/releases/latest),
open it and drag Vision to Applications. The app carries its core and a Node runtime inside it, so there is nothing
else to install. Your data lives in `~/.vision`.

Vision says when a newer version is out, and "Install and relaunch" downloads it, checks it and opens it in place of the
old one. What changed is in [CHANGELOG.md](CHANGELOG.md), and [docs/updates.md](docs/updates.md) says what the check
sends (only the request) and what is verified before anything is replaced.

Design: [mockups](https://claude.ai/artifact/JwjMhqMhm1QxwX6gGuLeTy) ·
[clickable prototype](https://claude.ai/artifact/UXRsmmfXdnVeZRcRFTPd32)

## Layout

- `core/` — the background process, in TypeScript on Node 22.19+. A small **kernel** (tasks, bindings and events in
  SQLite, the JSON-RPC channel to the app, a webhook listener on this computer) and the **extensions** that run on it:
  the session readers, the chat assistant on [Pi Durable](https://www.npmjs.com/package/@earendil-works/pi-durable),
  custom webhooks, and your own.
- `app/` — the macOS app, in Swift and SwiftUI. Starts the core as a child process and draws the window and the notch.

Docs: [Home: the lead over your sessions](docs/lead.md) · [the kernel](docs/kernel.md) · [requirements](docs/requirements.md) · [writing an extension](docs/extensions.md) · [connecting GitLab, Slack and Jira](docs/integrations.md) · [contributing](CONTRIBUTING.md) · [releasing](RELEASING.md)

## Run

```bash
cd core && npm install && npm run build && npm run smoke
```

```bash
cd app && open "$(./scripts/bundle.sh)"
```

`swift run` in `app/` also works, without a bundle.

A release is one pushed tag: GitHub builds, signs, notarizes and publishes `Vision.app` with the core and a Node
runtime inside it. See [RELEASING.md](RELEASING.md). `app/scripts/package.sh` builds the same bundle on your Mac.

## AI connection

Vision talks to Anthropic with an API key, or to any OpenAI-compatible service: a company gateway (https, or http on
this computer) or a local server such as Ollama or LM Studio. Add one in onboarding or in Settings (the gear in the
title bar): the key or the address, then Test loads the service's model list. The key is kept in the macOS Keychain
and handed to the core in memory.

## Extensions

Drop a file into `~/.vision/extensions/` and restart Vision:

```ts
import type { VisionAPI } from "vision-core/api";

export default function (vision: VisionAPI) {
	vision.registerWebhook("ping", () => {
		vision.deliver({ kind: "gitlab", ref: "!482" }, { kind: "Ping", who: "Me", text: "It works." });
	});
}
```

An extension runs inside the core with your permissions. See [docs/extensions.md](docs/extensions.md).

## Where Vision keeps things

Everything is in one folder in your home directory, the way pi keeps `~/.pi`:

```
~/.vision/
  config.json                  settings: the AI connection in use, onboarding, the notch (no keys)
  vision.sqlite                tasks, bindings, events
  extensions/                  your extensions
  extension-data/
    assistant/durable.sqlite   the assistant's chat sessions (Pi Durable), images you sent included
    webhooks/token             the custom webhook token
```

Keys are the one thing that is not there: they stay in the macOS Keychain.

## Configuration

| Variable | Meaning |
|---|---|
| `VISION_DATA_DIR` | Vision's folder: settings, tasks, chat sessions, extensions. Default: `~/.vision`. |
| `VISION_HOOKS_PORT` | The webhook listener's port on `127.0.0.1`. Default `4747`; `0` takes any free port. |
| `VISION_NODE`, `VISION_CORE` | Paths to `node` and `core/dist/main.js`, when the app cannot find them itself. |

## Sessions

Vision reads `~/.pi/agent/sessions`. A session binds to a task by its name (`pi --name`, or `/name` inside pi): an issue
key (`PAY-1287`), `review` plus a key, or `qa` plus a key. Its state (working, needs input, idle) is a guess from the
last entry in the file and how long ago it was written.


To send a running session a prompt from Vision, and to let it message you, install Vision's pi extension in
**Settings → Tools → pi sessions** ([what it does](docs/integrations.md#pi-sessions)).