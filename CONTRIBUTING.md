# Contributing to Vision

Vision is a macOS app (`app/`, Swift and SwiftUI) over a core (`core/`, TypeScript on Node). The core is a kernel and
the extensions that run on it. Most new behaviour belongs in an extension, not in the kernel.

- [docs/kernel.md](docs/kernel.md): what the kernel owns, the JSON-RPC surface, the data folder.
- [docs/extensions.md](docs/extensions.md): the extension API, the rules every extension follows, a worked example.

## Set up

You need Node 22.19 or newer and Xcode 16 or newer (Swift 6, macOS 15 SDK).

```bash
cd core && npm install && npm run build && npm run smoke
```

```bash
cd app && swift build
```

## Run

```bash
cd app && open "$(./scripts/bundle.sh)"
```

To work on sample data instead of your own, give the app another data folder and load the sample tasks from the empty
Home screen:

```bash
cd app && open --env VISION_DATA_DIR="$PWD/.build/sample-data" "$(./scripts/bundle.sh)"
```

## Check your work

| Change | Run |
|---|---|
| Anything in `core/` | `npm run build && npm run smoke` in `core/`. Every line must say `ok`. |
| Anything in `app/` | `swift build` with no warnings, `swift test`, then the snapshots below. |
| Updating (`Update*.swift`, `Changelog.swift`) | `swift build` in `app/`, then `node --test scripts/tests/*.test.mjs`, which drives the built app against a stand-in server. |
| Anything in `scripts/` or the packaging | `node --test scripts/tests/*.test.mjs`, then `app/scripts/package.sh` and open the bundle it prints. |

The app renders every screen to a PNG, light and dark, without touching the display or your data:

```bash
cd app && swift build && ./.build/debug/Vision --snapshot .build/snapshots
```

`--snapshot-lead <folder>` renders only Home's three columns over sample sessions, and is quicker. The lead's own
logic (spaces, session names, the assistant's decisions and where its freedom ends) is the `VisionLead` target in
`app/Sources/VisionLead`, plain Foundation, with its tests in `app/Tests`. CI (`.github/workflows/ci.yml`) runs all of
this on a macOS runner for every branch and uploads the pictures.

Look at the pictures. A snapshot run uses its own throwaway data folder and keeps settings in memory, so it never
reads your Keychain or your tasks.

## Where a change goes

| You want to | Change |
|---|---|
| Watch a new service, receive its webhooks, read its sessions | A new extension. See [docs/extensions.md](docs/extensions.md). |
| Ship that extension with Vision | Put it in `core/src/extensions/` and add it to `BUILT_IN` in `core/src/main.ts`. |
| Change what a task, binding or event is | The kernel: `core/src/kernel/store.ts`, and [docs/kernel.md](docs/kernel.md). |
| Give extensions a new capability | `core/src/api.ts` and `core/src/kernel/kernel.ts`, with a smoke check and a section in [docs/extensions.md](docs/extensions.md). |
| Change a screen | `app/Sources/Vision/`. Match the [design canvas](https://claude.ai/artifact/JwjMhqMhm1QxwX6gGuLeTy); change the canvas first when the design changes. |

Keep the kernel small. If a feature names a service (GitLab, Slack, GitHub), it is an extension.

## Rules that do not bend

1. **Nothing is sent without the engineer.** Vision reads and drafts. A comment, a message, an approval or a merge
   goes out only when the engineer presses the button for that one action.
2. **Keys stay on the Mac.** The app keeps keys in the Keychain and hands them to the core in memory. Never log a key,
   write one into the store, or put one in an event, a test fixture or a commit.
3. **Do not touch real data in a test.** Tests and snapshots run on a throwaway `VISION_DATA_DIR`.
4. **Say what is true.** A source that is not working reports `on: false`. A feature that is not built says so in the
   interface instead of showing a control that does nothing.

## Style

**TypeScript.** Strict mode, ES modules, tabs. Types that must erase cleanly: no `enum`, no `namespace`. Comments say
why, not what. Errors are sentences a person can act on.

**Swift.** Swift 6 with strict concurrency. Views read tokens from `P` in `Theme.swift`; no colours or sizes inline
that a token already names. Motion follows Puddle's rule: nothing moves while idle except the loading shimmer and
Home's water rings, and everything respects Reduce Motion.

**Words in the interface.** Plain and short. Name things the way the rest of the app does: task, binding, event,
session, source.

## Commits and pull requests

A change the person using Vision can notice adds one line under "Unreleased" in [CHANGELOG.md](CHANGELOG.md), in
their words. The app shows it, and a release is refused without it.

One change per pull request, with the reason in the description. Say how you checked it: the smoke output, and which
snapshots you looked at. If the change is visible, attach the before and after pictures.
