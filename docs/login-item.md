# Open Vision at login

Settings → General → "Open Vision at login" adds the released app to your macOS login items
(`SMAppService.mainApp`). It is off until you turn it on. The [Permissions](permissions.md) step of first-run setup
offers it too.

## What the switch shows

macOS owns the answer, so nothing is kept in `config.json`. The switch is read when Settings appears and again when
Vision becomes active, because System Settings → General → Login Items can change it.

| macOS says | The row |
|---|---|
| Enabled | On. |
| Not registered | Off. |
| Requires approval | Off, with a line and a button that opens Login Items. |
| Not found | Off. macOS also says this before the first registration. If turning it on fails, the row says to move Vision to Applications. |

A failed change is one sentence under the row, never an alert.

## Only the released app

Development builds (`local.vision.app`) and snapshot runs keep the row disabled and never ask macOS anything. The rule
is the one [updates](updates.md) use.

## Opened at login

Vision starts hidden: the notch shows (if it is on) and the core runs, but no window comes forward. Click the Dock
icon, the notch or a notification to show it. "What's new" waits until then.

macOS marks the event that opens an app at login, and Vision reads that mark. If it were missing, Vision would open as
it does when you open it yourself.

## Files

`app/Sources/Vision/LoginItem.swift` holds the logic and the row, `LoginItemSnapshot.swift` the pictures (`login-*`)
and checks. Registering for real can only be tried in the signed app, installed in `/Applications`.
