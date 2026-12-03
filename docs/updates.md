# Updates

Vision tells you when a newer version is out, downloads it when you ask, and shows what changed after you install it.
It does not replace itself.

## Why this is in the app, not the core

The app knows its own version and bundle id, owns macOS notifications, the Downloads folder and opening a disk image,
and has to show the answer whether or not the core is running or has an AI connection. Nothing here is an extension's
business, so no JSON-RPC method exists for it.

| Part | File in `app/Sources/Vision/` |
|---|---|
| Versions, asking GitHub, downloading and checking | `Updates.swift` |
| When to ask, what is remembered, the notification | `UpdateCenter.swift` |
| Title bar mark, sheets, Settings rows | `UpdateViews.swift` |
| Reading `CHANGELOG.md` | `Changelog.swift` |
| The test mode | `UpdateCommand.swift` |

## What is sent

`GET https://api.github.com/repos/idalavye/vision/releases/latest`, unauthenticated, with `User-Agent: Vision`,
`Accept-Language: en` (so your languages are not sent) and no cookies. No identifier, no version number, nothing about
your tasks. GitHub sees your network address, as with any request. Download fetches two files of that release:
`SHA256SUMS.txt` and the disk image.

## When

Only the released app (`com.idalavye.vision`) asks; development builds and snapshot runs never do. With "Check for
updates automatically" on, the default, a check runs about 20 seconds after launch if the last one was a day or more
ago, and then once a day. A failed check counts as that day's try. "Check now" asks at once. A failure is one sentence
in Settings → Updates, never an alert.

## What counts as newer

The release's tag, `vX.Y.Z`, ordered by semantic versioning (0.1.10 is newer than 0.1.9). Drafts, pre-releases and tags
with a pre-release suffix are ignored. The release must carry `Vision-X.Y.Z-arm64.dmg` and `SHA256SUMS.txt`.

A newer version shows a small arrow in the title bar and one notification per version (none when notifications are off
in Settings). Its sheet offers Download, Later and Skip this version; a skipped version stays out of the title bar and
can still be opened from Settings.

## Download

The disk image goes to your Downloads folder only if its SHA-256 matches the line in the same release's
`SHA256SUMS.txt`; otherwise it is deleted and the sheet says so. It is marked as quarantined, as a browser's download
is, so Gatekeeper checks its signature and notarization. The checksum proves the file arrived as published, not who
published it.

## What's new

On the first launch of a version newer than the last one seen, the app shows every `CHANGELOG.md` section since then,
once. A first-ever launch shows nothing. Someone who set Vision up before versions were remembered sees the running
version's section. Settings → Updates opens it again.

## Settings keys

In `config.json` under `updates`: `auto`, `lastCheck`, `result`, `found`, `skipped`, `notified`, `lastSeen`.

## Trying it

`node --test scripts/tests/updates.test.mjs`, after `swift build` in `app/`, runs the built app against a stand-in
server on this computer (`Vision --updates-test`, which refuses any address but 127.0.0.1). The snapshot run draws the
screens (`update-*`, `updates-settings-*`, `whats-new-*`) and checks the scheduling and "What's new" rules.
