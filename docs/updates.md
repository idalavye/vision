# Updates

Vision tells you when a newer version is out. "Install and relaunch" downloads it, checks it, puts it in place of the
running app and opens it again. Afterwards it shows what changed.

## Why this is in the app, not the core

The app knows its own version, bundle id and signature, owns macOS notifications, quitting and opening itself, and has
to show the answer whether or not the core is running or has an AI connection. Nothing here is an extension's
business, so no JSON-RPC method exists for it.

| Part | File in `app/Sources/Vision/` |
|---|---|
| Versions, asking GitHub, downloading and checking | `Updates.swift` |
| When to ask, what is remembered, the notification | `UpdateCenter.swift` |
| Unpacking, checking, the swap and its leftovers | `UpdateInstall.swift` |
| What is typed and not sent, asked about before quitting | `Unsent.swift` |
| Title bar mark, sheets, Settings rows | `UpdateViews.swift` |
| Reading `CHANGELOG.md` | `Changelog.swift` |
| The test mode | `UpdateCommand.swift` |

## What is sent

`GET https://api.github.com/repos/idalavye/vision/releases/latest`, unauthenticated, with `User-Agent: Vision`,
`Accept-Language: en` (so your languages are not sent) and no cookies. No identifier, no version number, nothing about
your tasks. GitHub sees your network address, as with any request. Installing or downloading fetches two files of that
release: `SHA256SUMS.txt` and the zip or the disk image.

## When

Only the released app (`com.idalavye.vision`) asks; development builds and snapshot runs never do. With "Check for
updates automatically" on, the default, a check runs about 20 seconds after launch if the last one was a day or more
ago, and then once a day. A failed check counts as that day's try. "Check now" asks at once. A failure is one sentence
in Settings → Updates, never an alert.

## What counts as newer

The release's tag, `vX.Y.Z`, ordered by semantic versioning (0.1.10 is newer than 0.1.9). Drafts, pre-releases and tags
with a pre-release suffix are ignored. The release must carry `Vision-X.Y.Z-arm64.dmg` and `SHA256SUMS.txt`. With
`Vision-X.Y.Z-arm64.zip` too, Vision can install it itself.

A newer version shows a small arrow in the title bar and one notification per version (none when notifications are off
in Settings). Its sheet offers Install and relaunch, Later and Skip this version; a skipped version stays out of the title bar and
can still be opened from Settings.

## Install and relaunch

1. The zip goes to `updates/` in the data folder only if its SHA-256 matches its line in the release's
   `SHA256SUMS.txt`. It is fetched from GitHub over https, like the disk image.
2. `ditto` unpacks it into a private folder (`.vision-update-<id>`, readable by you alone) beside the installed app,
   so the swap is a rename on one volume.
3. The unpacked `Vision.app` is refused unless all of this holds:
   - its code signature is valid, strictly and for everything nested in it;
   - it is signed with a Developer ID certificate issued by Apple to the same team as the app running now, has the
     same bundle identifier, and is notarized;
   - its `CFBundleShortVersionString` is the offered version and is newer than the running one.
4. With work in flight the sheet asks first, once, with "Install now" and "Later": the assistant is still answering, a
   review reply is being drafted or sent, a piece or its tests are running, or something is typed and not sent. "Later"
   keeps the checked download. With the sheet closed while it downloads, nothing restarts by itself.
5. The check runs once more, a small shell script is started in a session of its own, and Vision quits as usual. The
   script waits for Vision and its core to be gone (a minute at most, then it gives up and touches nothing), moves the
   old app into the private folder, renames the new one into its place, opens it and removes the folder. If the rename
   fails it puts the old app back and opens that. Paths are its arguments; nothing from the network is in its text.

If the next launch is still the old version, the sheet says so once and offers the disk image.

A day after an install, a launch removes any private folder left behind (only folders with that name and Vision's mark
inside) and zips of versions no newer than the running one.

The zip is not marked as quarantined: the mark would pass to the app inside, and macOS would stop to ask about it.
Step 3 takes the place of that question.

### When Vision cannot install itself

If the app is not an app bundle, runs translocated or from a read-only volume (straight from the disk image, say), sits
where your account may not write, or has no Developer ID signature, the sheet says which and offers the disk image. It
never asks for an administrator password. A release without a zip also gets the disk image.

## The disk image

The disk image goes to your Downloads folder only if its SHA-256 matches the line in the same release's
`SHA256SUMS.txt`; otherwise it is deleted and the sheet says so. It is marked as quarantined, as a browser's download
is, so Gatekeeper checks its signature and notarization. The checksum proves the file arrived as published, not who
published it.

## What's new

On the first launch of a version newer than the last one seen, the app shows every `CHANGELOG.md` section since then,
once. A first-ever launch shows nothing. Someone who set Vision up before versions were remembered sees the running
version's section. Settings → Updates opens it again.

## Settings keys

In `config.json` under `updates`: `auto`, `lastCheck`, `result`, `found`, `skipped`, `notified`, `lastSeen`, and
`installing` (the version an install was started for, until the next launch has looked at it).

## Trying it

`node --test scripts/tests/updates.test.mjs`, after `swift build` in `app/`, runs the built app against a stand-in
server on this computer (`Vision --updates-test`, which refuses any address but 127.0.0.1). The snapshot run draws the
screens (`update-*`, `updates-settings-*`, `whats-new-*`) and checks the scheduling and "What's new" rules, and the
whole of installing in a throwaway folder: a stand-in app, a stand-in server, a stand-in for the signature check handed
over in code, and a stand-in for `open`.

A real install needs two signed and notarized releases: install the older one in Applications, publish the newer one,
then press "Check now" in Settings and "Install and relaunch".
