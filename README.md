<p align="center">
  <img src="website/public/icon.png" width="96" alt="">
</p>

<h1 align="center">Snapper</h1>

<p align="center">
  Capture a scrolling page, mark up a detail, or copy text from anywhere on your Mac.<br>
  Free and open source for macOS 14 and later.
</p>

<p align="center">
  <strong><a href="https://github.com/nickshatilo/snapper/releases/latest/download/Snapper-latest.dmg">Download for Mac</a></strong>
  &nbsp; · &nbsp; <a href="https://snapper.tools/#features">Try the demo</a>
  &nbsp; · &nbsp; <a href="https://github.com/nickshatilo/snapper/releases">Release notes</a>
</p>

![Snapper’s editor with a resizable “Meet here” label and a curved arrow pointing to a lakeside dock](docs/screenshots/editor.webp)

## Take your first screenshot

Open the DMG, drag Snapper to Applications, then launch it from there. Allow **Screen Recording** for captures and **Accessibility** for global shortcuts and automatic scrolling.

<p align="center">
  <img src="website/public/app/palette.png" width="493" alt="Capture palette with Area, Screen, Window, Scroll, Text and a timer">
</p>

| Shortcut | What it does |
| --- | --- |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>3</kbd> | Capture the display the mouse is on, or all of them in one image. Choose in **Settings → Capture**. |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>4</kbd> | Drag to select an area. Hold Space to move the selection, or Option as you let go to adjust it first. Press Return instead to repeat the last area. |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>5</kbd> | Open the palette. Press 1–5 to choose a mode, then Return. |

Change these in **Settings → Shortcuts**. For a long page, choose **Scroll**, select one scrolling pane and keep the pointer over it. **Stop** keeps the capture. **Escape** discards it.

## After the shot

Drag the thumbnail into a chat, pin it above your windows, or click it to edit. Any other image opens with **Open With** in Finder. In the editor, press <kbd>⌘</kbd> <kbd>K</kbd> to find any tool. Drag a label’s corner to resize it, or press <kbd>N</kbd> and drag to add a numbered arrow.

| Crop a screenshot | Find it again |
| --- | --- |
| ![Crop handles around a mountain peak with the surrounding sky dimmed](docs/screenshots/crop.webp) | ![Capture History showing six screenshots and a search field](website/public/app/history.webp) |
| Drag inside the frame to move it. Press Return to apply. | Search by app, filename or words in the image. |

Text recognition and history stay on your Mac. To hide sensitive details, use **Solid cover** and review the exported image. The original capture and its history entry can still contain the text.

## Automate it

Open these links from a script, a launcher or a web page:

| Link | What it does |
| --- | --- |
| `snapper://capture/area` | Select an area. |
| `snapper://capture/window` | Click a window. |
| `snapper://capture/scroll` | Select a scrolling pane. |
| `snapper://capture/text` | Copy text from an area. |
| `snapper://history` | Open History. |
| `snapper://settings` | Open Settings. |

Any web page can open a link, so none captures without you choosing what. After a capture from a link, Snapper ignores further capture links for 10 seconds.

The Shortcuts app has actions for these captures, the whole screen and a timer. Each returns its picture or text for the next action. Cancelling a capture stops the shortcut.

<details>
<summary><strong>Build and test from source</strong></summary>

Use Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Set `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY` in [project.yml](project.yml) to match your Apple signing certificate. All builds and tests require valid signing.

```sh
brew install xcodegen
xcodegen generate
xcodebuild test -scheme Snapper -destination 'platform=macOS'
open Snapper.xcodeproj
```

Regenerate the project after changing settings or adding, removing or moving Swift files. Run the **Snapper** scheme in Xcode. [End-to-end checks](e2e/README.md) use the built app with a real mouse and keyboard.

The [website workflow](.github/workflows/website.yml) tests the site and deploys changes from `main`. The [release workflow](.github/workflows/release.yml) checks the version and publishes signed builds on version tags.

</details>

[MIT license](LICENSE) · Sample photos from Unsplash — [Lake](https://images.unsplash.com/photo-1470770841072-f978cf4d019e), [Peaks](https://images.unsplash.com/photo-1519681393784-d120267933ba) and [Balloons](https://images.unsplash.com/photo-1507608616759-54f48f0af0ee)
