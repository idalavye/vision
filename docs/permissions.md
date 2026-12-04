# Permissions

What macOS has to allow for Vision. First-run setup has a "Permissions" step and Settings has the same section. All of
it is optional: nothing blocks finishing setup.

Vision is not sandboxed and has no entitlements of its own (`app/Resources/Vision.entitlements` is empty). The core is
a child process of the app, so what it opens counts as Vision.

## What Vision uses

| Permission | Needed now | Without it | Reading it without a prompt | How it is granted |
|---|---|---|---|---|
| Notifications | Yes, for news on tasks and new versions. | News shows only inside Vision and in the notch. | `UNUserNotificationCenter.notificationSettings()` | A system prompt. After a no, the switch in System Settings → Notifications. |
| Login item | Only if you want Vision to open at login. | Nothing is watched until you open Vision. | `SMAppService.mainApp.status` | `SMAppService.register()`. If macOS wants approval, a switch in Login Items. See [login-item](login-item.md). |
| Downloads folder | Only when you press Download on an update. | The update cannot be saved. | Not possible. Any look at the folder is what asks. | A system prompt on first use. After a no, the switch in Privacy & Security → Files and Folders. |
| Local network | Only for a GitLab, Jira or AI address on your own network. This Mac itself (`localhost`) does not count. | Those addresses fail. Internet services are not affected. | Not possible. macOS has no call for it. | A system prompt on first use. After a no, the switch in Privacy & Security → Local Network. |
| Keychain | Yes, for AI keys and tool tokens. | A key works until Vision quits and is not saved. | Not a standing permission. Each item has its own access list. | Nothing to do in a signed app for the items it made. A development build may be asked ("Always Allow"). |

In the app, the first four have a row. The Keychain has none: there is no state to show and nothing to switch on.
Settings leaves out the login row, because its switch is already under General.

For Downloads and Local network the row says "Asked when needed" and opens the pane.

## What Vision does not need

| Permission | Why not |
|---|---|
| Accessibility | The notch watches mouse moves and clicks (`NSEvent` monitors), which need nothing. It reads no keys of other apps and controls none. |
| Input Monitoring | Escape on a pinned notch is a Carbon hot key (`RegisterEventHotKey`), which needs nothing. |
| Automation (Apple Events) | Vision sends no Apple Events to other apps. It only reads the one that opens it at login. |
| Full Disk Access | It reads `~/.vision` and `~/.pi`, and writes pi's extension there. Neither is protected. |
| Screen Recording, Camera, Microphone, Contacts, Calendar, Photos, Location | Not used. |
| Files you attach | Choosing, dropping or pasting a file is itself the permission. |
| Incoming connections (firewall) | Every listener is on `127.0.0.1`. |

So **nothing today is granted by adding Vision to a list**.

## Dragging Vision into a list

`DragIntoList` (in `Permissions.swift`) is ready for the day something does need that, such as Accessibility or Full
Disk Access: a button that opens the pane, and Vision's icon to drag into the list. It carries the file URL of the
running bundle, so the grant goes to the copy you are running. In a development build it says so. No permission uses it
yet; only the snapshots draw it.

Check this page again when Vision starts to read or run things in your own folders. A project under Documents or
Desktop brings its own prompts.

## When the state is read

When the rows appear, when Vision becomes active, and every two seconds while they are on screen.

## Files

`app/Sources/Vision/Permissions.swift` holds the rows and the drag item, `PermissionsSnapshot.swift` the pictures
(`permissions-*`) and checks. Snapshot runs answer for macOS themselves. Real prompts, real grants, the panes opening
and the drop into a list can only be tried in a signed app.
