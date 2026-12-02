# QuickShot

A fast, privacy-first, Mac-native screen capture, annotation, and Studio video recording app built for macOS 15+.

## Features

### Capture & Productivity
- **All-In-One Mode.** One shortcut opens a resizable, aspect-lockable selection box (remembering your last area) with a floating toolbar to capture an area, window, fullscreen, scrolling content, OCR text, video, GIF, or self-timer.
- **Area, Full Screen, Window & Previous Area.** Frozen or live screen selection with toggleable crosshair, 8× pixel magnifier loupe + HEX color copy (`C`), window-edge snapping, and Shift 1:1 lock. Repeat your last region instantly with **Capture Previous Area**.
- **Window Screenshots.** Capture transparent windows with or without drop shadow, or automatically framed on your desktop wallpaper, a custom image, or a solid color with configurable padding.
- **Scrolling Capture.** Capture tall web pages, chat logs, or wide tables with both vertical and horizontal scrolling, sticky header/footer detection, ambiguity protection, and live preview (plus optional Auto-Scroll in the direct build).
- **Self-Timer (Timed Capture).** 3, 5, or 10 second menu bar countdown so open menus stay open.
- **Hide Desktop Icons.** Instantly hide desktop clutter manually or automatically while capturing/recording using a sandbox-safe desktop wallpaper layer (never restarts Finder).
- **Text Recognition (OCR) & QR Codes.** On-device Vision OCR across 30+ languages with keep/remove line breaks, file OCR, and QR code decoding.
- **Capture History & Snapshot Collection.** Automatic local history (Off / 1 / 7 / 14 / 30 days) with type filters, search, Restore Recently Closed Overlay, and redaction-safe replacement — alongside QuickShot's Snapshot Collection.
- **URL Scheme API (`quickshot://`).** Automate captures, pinning, OCR, scrolling capture, desktop icons, history, and Settings from scripts, Raycast, or Shortcuts.

### Quick Access Overlay & Floating Screenshots
- **Quick Access Overlay.** Floating corner preview cards for screenshots and recordings with Drag & Drop into any app, Copy, Save, Annotate/Edit, Pin, OCR, native Share Sheet, dimensions/file-size info, trackpad swipe-to-dismiss, hover-paused auto-close, multi-display support, Temporary Hide, and Restore Recently Closed.
- **Floating (Pinned) Screenshots.** Pin any screenshot always on top with aspect-locked corner/scroll resizing, opacity slider (20%–100%), arrow-key pixel nudging, and click-through **Lock Mode** to interact with apps underneath.

### Annotate Pro & Background Tool
- **16 Native Tools (1-key shortcuts):** Select (`V`), Crop (`C`, with aspect presets & edge snap), Rectangle (`R`), Filled Rectangle (`F`), Ellipse (`O`), Arrow (`A`, 4 styles including curved & tapered), Line (`L`, straight or curved), Polyline (`P`), Pencil (`D`, with auto-smoothing), Highlighter (`H`, with Smart Text Size Detection), Spotlight (`S`), Counter (`N`, auto-incrementing steps), Text (`T`, 7 predefined styles), Blur (`U`, Smooth & Secure), Pixelate (`X`, with randomization), and Solid Redact (`B`).
- **Transforms & Combining.** Rotate 90° L/R, Flip H/V, Resize with aspect lock, and combine multiple screenshots by dragging images or pasting (`⌘V`) onto the canvas.
- **Color Picker & Palette.** Built-in screen eyedropper (`NSColorSampler`), full color picker, and saved favorite color swatches.
- **Background Tool.** 20 hand-picked built-in backgrounds, custom background images, padding, inset, corner radius, shadow, 9-point alignment, social aspect ratios (`Auto`, `16:9`, `4:3`, `1:1`, `4:5`, `9:16`, `16:10`), **Magical Auto Balance**, and reusable presets.
- **Editable `.quickshot` Projects & Flattened Sharing.** Save editable `.quickshot` project files to revisit markup later, while Copy, Save (PNG/JPEG/TIFF), Share (`NSSharingServicePicker`), and **"Drag Me"** always export flattened pixels.

### Screen Recording & Studio Mode Video Editor
- **Flexible Screen Recording.** Record fullscreen, custom area, or a single window as MP4 (H.264), MOV, or GIF with configurable FPS (15/24/30/60), resolution (Native/1080p/720p), quality, microphone, system audio, **Pause/Resume**, floating control bar, and optional Do Not Disturb trigger (direct build).
- **Camera, Clicks & Keystrokes.** Draggable camera overlay with 4 shapes (Circle, Rounded, Square, Vertical Pill) and **Fullscreen Camera Mode**; customizable click highlights (color, size, Outline/Filled, animation); and a listen-only **Keystrokes HUD** (position, size, Dark/Light, All Keys or Shortcuts Only).
- **Studio Mode Video Editor.** Hardware-accelerated native editor with **Smart Zooms** (auto-generated from clicks or manual on the timeline), **Smooth Cursor Movement**, customizable cursor size/style & click ripples, 20+ **Video Backgrounds**, platform aspect ratios (YouTube `16:9`, Square `1:1`, TikTok/Reels `9:16`), velocity-coupled **Motion Blur**, and multi-cut trimming.

### Local-First Privacy Scope
QuickShot is private by design: no account, no analytics, no proprietary cloud servers. Sharing uses native macOS Share Sheet, Drag & Drop, and local/synced folders rather than a hosted SaaS cloud. See [PRIVACY.md](PRIVACY.md).

## Requirements

- macOS 15.0 or later
- Xcode 26 or later to build

## Two builds from one codebase

| | Direct build | App Store build |
|---|---|---|
| Scheme | `QuickShot` | `QuickShot-AppStore` |
| App Sandbox | Off | On |
| Updates | Sparkle, automatic | Through the App Store |
| Bundle ID | `com.quickshot.QuickShot` | `com.michaelmorale.QuickShot` |

Both use ScreenCaptureKit and share the same local-first feature set. Direct-only helpers (Sparkle updates, optional auto-scroll `CGEvent` injection, optional Shortcuts DND trigger) are wrapped in `#if !APPSTORE`. See [docs/APP_STORE.md](docs/APP_STORE.md).

## Testing

```bash
bash scripts/validate.sh
```

Runs Python release/App Store contract tests, Collection, Annotation Pro, Capture/History/Scrolling/URL Scheme, and Recording/Studio Video tests, builds universal (`arm64 x86_64`) Release binaries for both `QuickShot` and `QuickShot-AppStore`, and verifies sandbox entitlements, URL schemes, and forbidden symbols.

## Automatic updates (direct build)

The direct build checks for signed updates hourly via Sparkle. **A merge to `main` publishes an update to every installed copy.** See [docs/AUTOMATIC_UPDATES.md](docs/AUTOMATIC_UPDATES.md).

## Author

Michael Morale — MIT License
