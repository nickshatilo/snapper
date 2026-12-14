# Snapper performance and UX review

Evaluated against `deb37e2` on an Apple M4 Pro running macOS. Lift pairs a blue cutout mark with a compact native palette. The same mark appears in the menu bar, app icon and website. The website lifts a detail from a photo on click. Keyboard actions are immediate, and reduced motion disables the animation.

## Measurements

| Operation | Before | After | What changed |
| --- | ---: | ---: | --- |
| 4K clipboard encodings and PNG file write | 80.34 ms | 42.18 ms | Encode TIFF and PNG off the main thread and reuse matching file bytes |
| Render an untouched 4K canvas | 2.46 ms | <0.01 ms | Return the original image, avoiding a 31.6 MiB RGBA bitmap |
| Redraw a finished 3,000-point pencil stroke | 5.04 ms | 1.45 ms | Reuse the smoothed path |
| Generate a 600 × 16,000 scroll preview | 0.83 ms | 0.02 ms | Cap the longer side at 300 px, changing the result from 300 × 8,000 to 11 × 300 |
| Website HTML, CSS, JavaScript, sample photos, app screenshots and brand image | 4,221,149 bytes | 872,785 bytes | Use local WebP images, an SVG mark, a working capture sample and a native app tour |

These measurements isolate individual operations. They exclude screen acquisition, the system clipboard handoff, OCR, compositing to the display and network timing. The smaller scroll preview sacrifices detail at high magnification. Opening or exporting a capture still uses the original file or in-memory image.

- For the file test, use a 3840 × 2160 Display P3 bitmap with 8-bit premultiplied RGBA and 2× scale. Fill 90 rows of 28 colored bars on an off-white background. Compare the old bitmap representations plus a separate PNG encode to the new ImageIO representations plus a write of the existing PNG bytes. Reuse the same input and destination, warm each path once, then take the median of seven pairs in the Swift interpreter. Verify both formats decode to 1920 × 1080 points.
- For rendering, run a signed Debug XCTest on each revision. Warm once, then take the median of 21 calls in separate autorelease pools. Use a solid sRGB 4K input, a three-pixel-wide stroke with points (x, 100 + 50 sin(0.02x)) for integer x from 0 to 2,999, and an empty sRGB bitmap for the tall preview. The pencil figure measures repeated draws of a completed stroke. The untouched export is near the timer's resolution.
- For the site, count uncompressed production HTML, linked JavaScript and CSS, all demo and tour images and the brand asset. Exclude platform-specific icons, social preview images, optional external fonts and unreferenced files. The original demo GIF remains available at its existing URL.

## UX review

| Before | After | Why |
| --- | --- | --- |
| Fixed 480-point capture window with controls wider than the window | The palette sizes to its controls, measuring 493 × 66 points here. Keys 1–5 select modes, Return captures and Escape dismisses. | Avoid clipped controls and keep keyboard actions immediate. |
| Area selection anchored to the first click | Hold Space while dragging to move the frame. Release Space to resume resizing. | Correct the starting point without losing a selection. The display is dimmed outside the frame in a single pass. |
| Five setup screens including separate permission pages | Two screens for permissions and shortcut review | Both permission states are visible together, and missing access stays visible if setup is skipped. |
| Settings tabs above a scrolling form | Persistent sidebar with text labels and switch controls | Changing a section keeps navigation in place. |
| Export menu and a keyboard-only Spotlight tool | Direct Copy Image and Save actions, plus Spotlight in Effects | Make common actions and all editor tools discoverable. |
| History computed matches and checked disk paths during view updates | Debounced search, asynchronous availability checks, stable preview frames and one batched deletion | Keep selection changes cheap and remove only visible selections. Closing history drops its observers and clears the query. |
| Delayed landing page entrance and autoplay GIF | Immediate download link, a photo cutout and a five-mode demo with three local sample photos | Let visitors try a capture and save a PNG without screen access. Text mode exports a prepared caption. The native app uses Vision for OCR. |

## Correctness and coverage

The baseline passed 139 tests. Eight overlapping or literal-value cases were removed or folded into related tests. Thirteen regression tests cover fast mode selection and dismissal, selection movement, tool reachability, pixel and scale preservation, thumbnail bounds, history deletion, crop and undo behavior, grayscale annotation and redaction. All 144 tests passed locally. The suite also uses smaller fixtures, isolated preferences and a host that skips normal startup services. The reduced fixture work does not establish a suite-wide speedup.

- An early Quick Access action could reach history before its record existed. The insert now queues before the user can act. Records use capture time even if file writes finish in another order.
- A capture that finishes encoding after another app changes the clipboard leaves the newer clipboard contents intact. Quick Access still receives the capture.
- An image address or a reused annotation ID could identify the wrong redaction output. Each immutable effect now has a separate cache identity within a shared 128 MiB cost target. If processing fails, the affected rectangle is filled black. Blur and pixelation are visual effects and should not be relied on to remove sensitive information.
- Bulk history removal issues one fetch, save and change notification. The thumbnail cache has a 96-entry target. Failed Trash operations keep the capture available.

## Lift verification

- The signed test host opened the native palette and received each number key immediately followed by Return. All five modes dispatched correctly and Escape dismissed without capturing. The earlier SwiftUI shortcut handling failed this sequence. The panel now routes these keys directly.
- A temporary native test captured a controlled window through the area selector, checked the PNG, scale, corner colors and Quick Access record, then reopened the file through Quick Access. The same 168 × 96 point selection yielded 168 × 96 pixels live and 336 × 192 pixels with freezing and Retina enabled.
- ScreenCaptureKit returned a 3024 × 1964 full display and an 820 × 260 test window. Vision recognized “Snapper 2026” from the window. The tests left the system clipboard and installed app alone.
- The Release app includes arm64 and x86_64. Strict, deep signature verification passed locally.
- The production Astro build passed five tests each in Chromium and touch-enabled WebKit. They cover themes, reduced motion, responsive layout, dragging, keyboard resizing, timer completion and cancellation, scene changes and all five sample exports and the screenshot tour. The tour uses native radio buttons and CSS. Its four screenshots came from signed Mac app windows showing sample data. Escape restores focus even when WebKit returns it to the document after a download.
- [Balloon](https://images.unsplash.com/photo-1507608616759-54f48f0af0ee), [lake](https://images.unsplash.com/photo-1470770841072-f978cf4d019e) and [mountain](https://images.unsplash.com/photo-1519681393784-d120267933ba) photos come from Unsplash and are bundled locally. The HTML, JavaScript, CSS, mark and hero photo total 133,797 bytes before the two additional photos and four lazy-loaded app screenshots. The screenshots total 361,698 bytes. Actual transfer depends on caching, compression and lazy loading.

## Release checks still worth running

1. Exercise first launch with both permissions denied, then grant each separately. Check shortcut conflicts, the non-activating palette, Return, Escape and timer cancellation in another app.
2. Capture across mixed-scale displays, then paste into several apps and drag a saved and an unsaved capture. Test cancellation, overlapping clipboard writes and a long scrolling page with a sticky header.
3. Profile memory and input latency during repeated 4K captures and long OCR queues. History still fetches all records while open and searches OCR strings on the main actor. Editor exports still encode synchronously. Measure those paths on a large library before choosing pagination or asynchronous document saves.
4. Check VoiceOver, physical touch dragging and Safari on the oldest supported system. The test host lacked Accessibility access, so global shortcut interception and automated scrolling in other apps remain unverified. Scroll motion estimation and stitching have automated fixture coverage.
