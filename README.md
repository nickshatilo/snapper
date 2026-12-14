# Snapper

Open-source screenshot tool for macOS. Capture, annotate and search screenshots locally, without an account or subscription.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
![Swift](https://img.shields.io/badge/Swift-5.9-orange)
![License](https://img.shields.io/badge/License-MIT-green)
[![CI](https://github.com/nickshatilo/snapper/actions/workflows/ci.yml/badge.svg)](https://github.com/nickshatilo/snapper/actions/workflows/ci.yml)

## Features

**Capture Modes**
- **Fullscreen** — every connected display, composed into one image
- **Area Selection** — crosshair with live pixel dimensions, optional magnifier and frozen screen. Hold Space while dragging to move the frame, then release Space to keep resizing.
- **Window Capture** — hover-to-highlight, optional window shadow
- **All-in-One HUD** — open the palette with ⌘⇧5. Press 1–5 for Area, Screen, Window, Scroll or Text. Choose an optional delay, then press Return to capture or Escape to cancel.
- **Scrolling Capture** — auto-scroll and stitch long content
- **OCR** — select area, extract text on-device via Apple Vision (copied to clipboard)
- **Self-Timer** — 3/5/10 second countdown on any capture mode from the HUD, Esc to cancel

**Quick Access Overlay**
- Floating thumbnail after every capture, persistent until dismissed
- Stack multiple captures, drag-and-drop into any app
- One-click copy, save or reveal in Finder, annotate, pin, or move to Trash

**Annotation Editor**
- Arrow, rectangle, ellipse, line, pencil, highlighter, text, blur, pixelate, spotlight, counter, crop
- OCR tool to select and copy text from any screenshot
- Undo/redo, keyboard shortcuts for every tool

**Floating Screenshots**
- Pin captures as always-on-top windows
- Resize, adjust opacity, lock in place
- Persists across app restarts

**History**
- Local SQLite database via SwiftData
- Search by recognized text, app or filename with ⌘F, filter by capture type, and remove entries without deleting saved files
- Configurable retention

**Other**
- Menu bar agent app (no dock icon)
- Global hotkeys via CGEvent taps (replaces ⌘⇧3/4/5)
- Fully customizable shortcuts with conflict detection
- Auto-updates via Sparkle
- Launch at login
- Show or hide desktop icons from the menu bar

Updates are delivered in-app through Sparkle. Snapper verifies both the signed
appcast and update archive before installing, while macOS independently verifies
the Developer ID signature and notarization.

## Install

### Download

Grab the latest `.dmg` from [Releases](https://github.com/nickshatilo/snapper/releases).

### Build from Source

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
git clone https://github.com/nickshatilo/snapper.git
cd snapper
xcodegen generate
open Snapper.xcodeproj
```

Build and run the `Snapper` scheme.

The project uses manual Developer ID signing with the maintainer's team. To build
with your own Apple certificate, change `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY`
in `project.yml` before running `xcodegen generate`.

### Permissions

Snapper needs two permissions on first launch:

1. **Screen Recording** — for capturing your screen
2. **Accessibility** — for global hotkey registration

## Default Shortcuts

| Shortcut | Action |
|----------|--------|
| `⌘⇧3` | Capture Fullscreen |
| `⌘⇧4` | Capture Area |
| `⌘⇧5` | All-in-One HUD |

Window, scrolling, OCR and timer capture and the desktop-icons toggle have no
shortcut by default. Assign or change any of them in Settings → Shortcuts.

## Website verification

Run the following from the repository root with Node 22. The browser tests load the built files directly, exercise the capture demo in Chromium and WebKit, and verify downloaded files.

```bash
cd website
npm ci
npm run build
npx playwright install --only-shell chromium webkit
npm test
```

The sample uses bundled photos and prepared text captions. It does not request screen access. The Mac app uses Vision to recognize text on-device.

## Contributing

1. Fork the repo
2. Create a feature branch
3. Make your changes
4. Run tests: `xcodebuild test -scheme Snapper -destination 'platform=macOS'`
5. Open a PR

## License

[MIT](LICENSE)
