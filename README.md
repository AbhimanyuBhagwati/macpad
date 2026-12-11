# macpad

Turn an iPhone into a trackpad, keyboard and voice remote for this Mac, over Wi-Fi.

- **Trackpad** — move, tap to click, two-finger scroll with real inertia, two-finger
  tap for right click, pinch to zoom, three- and four-finger swipes for Mission
  Control, App Exposé and Spaces. Tracking speed, acceleration, scroll speed and
  natural scrolling are all adjustable.
- **Keyboard** — type on the phone and the keystrokes land on the Mac as you type,
  plus on-screen ⌘ ⌥ ⌃ ⇧, arrows, esc, tab, ⏎ and ⌫.
- **Voice** — tap the 🎙 key on the iOS keyboard and talk. Dictate text straight into
  the Mac, or speak commands ("scroll down a bit", "copy", "new tab", "open Safari",
  "mission control", "type hello there").

No App Store, no Xcode, no signing: the Mac serves a small web app that the phone
opens in Safari and keeps on its Home Screen.

## Run it

```bash
./run.sh
```

It prints the address to open:

```
  On your iPhone, open Safari and go to:

      http://192.168.68.51:8080
```

On the phone, open that address, then **Share → Add to Home Screen** so it launches
full screen without Safari's chrome.

Two things to allow the first time:

1. **Accessibility** — System Settings › Privacy & Security › Accessibility, switch on
   the app you launched this from (Terminal, iTerm, Claude…). Without it the phone
   connects but nothing moves. Restart `./run.sh` after granting it.
2. **Incoming connections** — if macOS asks whether `macpad` may accept incoming
   network connections, say yes.

The Mac and the iPhone must be on the same Wi-Fi network.

Options: `./run.sh --port 9000` (the WebSocket uses the next port up),
`./run.sh --web /path/to/web` to serve a different client directory.

## Gestures

| On the phone | On the Mac |
| --- | --- |
| One finger | Move the pointer |
| Tap | Click |
| Two-finger tap | Right click |
| Three-finger tap | Middle click |
| Double-tap then drag | Drag |
| Press and hold, then move | Drag |
| Two fingers | Scroll, with momentum when you let go |
| Pinch | Zoom |
| Three fingers up / down | Mission Control / App Exposé |
| Three or four fingers left / right | Previous / next Space |
| Four fingers pinching in | Launchpad |
| **Drag** button | Hold the button down until you tap it again |

Pointer movement uses a macOS-style acceleration curve: slow fingers are precise,
fast flicks cross the screen. Drop **Acceleration** to 0 in Settings for a flat
one-finger-pixel-per-screen-pixel feel.

### What is faithful, and what is approximated

macOS has no public API for synthesising real Multi-Touch gesture events, so:

- **Scrolling is the real thing** — pixel-precise, continuous, with proper
  began/changed/ended phases and momentum, so apps scroll and rubber-band exactly as
  they do from the built-in trackpad.
- **Pinch sends ⌘-scroll** rather than a magnify gesture. Browsers, Preview, Maps,
  Photos and most document apps zoom correctly; an app that listens *only* for
  magnify gestures will not.
- **Three- and four-finger swipes send the keyboard shortcuts** that drive the same
  features (⌃↑, ⌃↓, ⌃←, ⌃→). If you have changed or disabled those in System
  Settings › Keyboard › Shortcuts, change them back or edit `gesture(_:)` in
  `Sources/macpad/EventInjector.swift`.
- **No Force Touch and no haptics** — Safari cannot drive the Taptic Engine.
- Rotate is not implemented.

## Voice commands

Dictation happens on the phone, so no microphone permission or HTTPS is involved —
what reaches the Mac is already text. With **Auto** on, a command runs as soon as you
stop talking.

Clicking (`click`, `double click`, `right click`), scrolling (`scroll down`,
`scroll up a lot`, `page down three`), editing (`copy`, `paste`, `cut`, `select all`,
`undo`, `redo`, `save`, `bold`), windows and tabs (`new tab`, `close tab`,
`next tab`, `switch app`, `minimize`, `full screen`, `quit app`), navigation
(`go back`, `go forward`, `reload`, `spotlight`, `mission control`, `show desktop`,
`launchpad`, `next space`), zoom (`zoom in`, `zoom out`, `actual size`), system
(`volume up`, `mute`, `screenshot`, `lock screen`), and three that take an argument:

- `type <anything>` — dictate text into the Mac
- `open <app name>` — launch an app
- `search for <words>` — Spotlight, then the query
- `press <key>` — return, escape, tab, delete, arrows, page up/down…

Add your own in one line each in the `simple` table in
`Sources/macpad/VoiceCommands.swift`.

## How it works

```
iPhone Safari  ──HTTP :8080──>  static web client   (web/)
               ──WS   :8081──>  JSON commands  ──>  CGEvent injection
```

| File | What it does |
| --- | --- |
| `Sources/macpad/main.swift` | CLI, finds the web root, prints the address |
| `Sources/macpad/HTTPServer.swift` | Serves `web/` |
| `Sources/macpad/WebSocketServer.swift` | The command socket |
| `Sources/macpad/CommandRouter.swift` | JSON wire format → injector calls |
| `Sources/macpad/EventInjector.swift` | Pointer, scroll, keys; the acceleration curve |
| `Sources/macpad/Keys.swift` | Key names → virtual key codes |
| `Sources/macpad/VoiceCommands.swift` | Spoken phrase → actions |
| `web/app.js` | Touch gesture recognition, one packet per frame |

Everything is in Swift's standard library plus Network.framework and CoreGraphics —
no dependencies to fetch, nothing to install.

Two details worth knowing if you change the injector: the CoreGraphics scroll-phase
field uses **1 = began, 2 = changed, 4 = ended**, which is *not* AppKit's
`NSEvent.Phase` bitmask — using AppKit's values makes the window server silently drop
every event after the first. And events posted for typed text must have their `flags`
cleared explicitly, or they inherit whatever modifier state the event source holds and
"hi" arrives as ⌘H.

## Troubleshooting

**The phone says "Allow Accessibility on Mac"** — grant it as above and restart.

**Connects, then goes Offline** — the client reconnects by itself; if it keeps
dropping, check the Mac did not sleep, and that you are on the same network.

**Safari cannot open the page** — confirm the address with `ipconfig getifaddr en0`,
and that macOS allowed incoming connections for `macpad`.

**The pointer drifts or feels heavy** — Settings › Tracking speed and Acceleration.

**Scrolling goes the wrong way** — Settings › Natural scrolling, to match the Mac.

## If you want a native iOS app later

This Mac only has the Command Line Tools, so a native app cannot be built here. The
web client already covers the gestures; a native app would mainly add 120 Hz touch
sampling, haptic clicks, and running in the background. The wire format in
`CommandRouter.swift` is small enough that a SwiftUI app could talk to the same server
unchanged.
