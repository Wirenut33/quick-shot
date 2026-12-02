//
//  ScreenshotManager.swift
//  QuickShot
//

import AppKit
import ScreenCaptureKit

enum ScreenshotError: LocalizedError {
    case cancelled
    case permissionRequired
    case captureFailed(String)
    case invalidImage
    case noDisplay
    case noPreviousArea

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Capture cancelled."
        case .permissionRequired:
            return "QuickShot needs Screen Recording access before it can capture your screen."
        case .captureFailed(let detail):
            return detail.isEmpty ? "The screenshot could not be captured." : detail
        case .invalidImage:
            return "The screenshot was captured, but QuickShot could not open the image."
        case .noDisplay:
            return "QuickShot could not find a display to capture."
        case .noPreviousArea:
            return "No previous area has been captured yet. Use Capture Area first."
        }
    }
}

enum CaptureOutput {
    case image(NSImage)
    case text(String)
}

/// Runs one capture from start to finish: optionally hide desktop clutter, freeze (or live-overlay)
/// the screen, let the user choose, and return an image or recognised text.
@MainActor
final class ScreenshotManager {
    /// The selection overlay, while one is on screen.
    private(set) var overlay: SelectionOverlayController?

    func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    func capture(
        _ action: CaptureAction,
        settings: AppSettings = .shared,
        displayIndex: Int? = nil,
        cursorOverride: Bool? = nil,
        keepLineBreaksOverride: Bool? = nil
    ) async throws -> CaptureOutput {
        let shouldHideDesktop = settings.hideDesktopIconsOnCapture && action != .text
        if shouldHideDesktop { await DesktopIconHider.shared.beginTemporaryHide() }
        defer { if shouldHideDesktop { DesktopIconHider.shared.endTemporaryHide() } }

        let content = try await CaptureEngine.shareableContent()
        let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: settings.includePinnedInCaptures)
        let showsCursor = cursorOverride ?? settings.captureCursor

        if action == .fullScreen {
            guard let display = Self.resolveDisplay(index: displayIndex, in: content) else { throw ScreenshotError.noDisplay }
            return .image(Self.image(from: try await CaptureEngine.capture(display, excludingWindows: excluded, showsCursor: showsCursor).image))
        }

        if action == .previousArea {
            guard let last = settings.lastCaptureRegion else { throw ScreenshotError.noPreviousArea }
            guard let display = content.displays.first(where: { $0.displayID == last.displayID })
                    ?? CaptureEngine.display(underPointerIn: content) else { throw ScreenshotError.noDisplay }
            let cg = try await CaptureEngine.capture(display, rect: last.rect, excludingWindows: excluded, showsCursor: showsCursor)
            return .image(Self.image(from: cg))
        }

        guard !content.displays.isEmpty else { throw ScreenshotError.noDisplay }
        let displays = try await CaptureEngine.captureAll(content.displays, excludingWindows: excluded, showsCursor: showsCursor)
        let controller = SelectionOverlayController(
            displays: displays,
            windows: action == .text ? [] : CaptureEngine.windowCandidates(in: content),
            mode: action == .window ? .window : .area,
            areaHint: action == .text ? "Drag over the text to copy" : "Drag to select an area",
            returnsRegion: false,
            freezeScreen: settings.freezeScreen,
            showCrosshair: settings.showCrosshair,
            showMagnifier: settings.showMagnifier
        )
        overlay = controller
        defer { overlay = nil }

        let outcome = await controller.run()
        if let selected = controller.selectedRegion {
            settings.lastCaptureRegion = selected
        }

        switch outcome {
        case .cancelled:
            throw ScreenshotError.cancelled
        case .region(let rect, let displayID):
            // Live (non-frozen) mode: overlay is now dismissed, so acquire a fresh frame of the region!
            try? await Task.sleep(nanoseconds: 50_000_000)
            let freshContent = try await CaptureEngine.shareableContent()
            let freshExcluded = WindowRegistry.shared.excludedWindows(in: freshContent, includePinned: settings.includePinnedInCaptures)
            guard let display = freshContent.displays.first(where: { $0.displayID == displayID }) else { throw ScreenshotError.noDisplay }
            let cg = try await CaptureEngine.capture(display, rect: rect, excludingWindows: freshExcluded, showsCursor: showsCursor)
            if action == .text {
                var opts = settings.ocrOptions
                if let keepLineBreaksOverride { opts.keepLineBreaks = keepLineBreaksOverride }
                return .text(try await TextRecognizer.recognizeInBackground(cg, options: opts))
            }
            return .image(Self.image(from: cg))
        case .area(let image):
            if action == .text {
                var opts = settings.ocrOptions
                if let keepLineBreaksOverride { opts.keepLineBreaks = keepLineBreaksOverride }
                return .text(try await TextRecognizer.recognizeInBackground(image, options: opts))
            }
            return .image(Self.image(from: image))
        case .window(let candidate, let fallback):
            // In Freeze mode, honor the exact frozen instant the user saw when clicking the window
            // (so moving video or transient popovers inside the window are not replaced by a later frame).
            if settings.freezeScreen, let frozenWindow = fallback {
                let composited = applyWindowBackground(frozenWindow, windowFrame: candidate.frame, settings: settings)
                return .image(Self.image(from: composited))
            }
            do {
                if !settings.freezeScreen {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                let raw = try await CaptureEngine.capture(candidate.window, includeShadow: settings.windowCaptureShadow)
                let composited = applyWindowBackground(raw, windowFrame: candidate.frame, settings: settings)
                return .image(Self.image(from: composited))
            } catch {
                guard let fallback else { throw error }
                let composited = applyWindowBackground(fallback, windowFrame: candidate.frame, settings: settings)
                return .image(Self.image(from: composited))
            }
        }
    }

    /// Captures a specific rectangle directly (for URL scheme `capture-area?x=...` / `capture-text?x=...`).
    func captureDirect(
        urlRect: URLCaptureRect,
        displayIndex: Int?,
        asText: Bool,
        cursorOverride: Bool? = nil,
        keepLineBreaksOverride: Bool? = nil,
        settings: AppSettings = .shared
    ) async throws -> CaptureOutput {
        let content = try await CaptureEngine.shareableContent()
        let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: settings.includePinnedInCaptures)
        guard let display = Self.resolveDisplay(index: displayIndex, in: content) else { throw ScreenshotError.noDisplay }
        let topLeft = urlRect.topLeftRect(displayHeight: display.frame.height)
        settings.lastCaptureRegion = LastCaptureRegion(displayID: display.displayID, rect: topLeft)
        let cg = try await CaptureEngine.capture(
            display,
            rect: topLeft,
            excludingWindows: excluded,
            showsCursor: cursorOverride ?? settings.captureCursor
        )
        if asText {
            var opts = settings.ocrOptions
            if let keepLineBreaksOverride { opts.keepLineBreaks = keepLineBreaksOverride }
            return .text(try await TextRecognizer.recognizeInBackground(cg, options: opts))
        }
        return .image(Self.image(from: cg))
    }

    /// Launches CleanShot's All-In-One interactive selection + multi-mode toolbar.
    func runAllInOne(
        initialURLRect: URLCaptureRect? = nil,
        displayIndex: Int? = nil,
        settings: AppSettings = .shared
    ) async throws -> AllInOneOutcome {
        let content = try await CaptureEngine.shareableContent()
        let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: settings.includePinnedInCaptures)
        guard let display = Self.resolveDisplay(index: displayIndex, in: content),
              let screen = NSScreen.screens.first(where: { $0.displayID == display.displayID }) else {
            throw ScreenshotError.noDisplay
        }
        let frozen = try await CaptureEngine.capture(display, excludingWindows: excluded, showsCursor: settings.captureCursor)
        let windows = CaptureEngine.windowCandidates(in: content)
            .map { CaptureGeometry.overlayRect(for: $0.frame, displayFrame: display.frame) }
        let initialRect: CGRect?
        if let urlRect = initialURLRect {
            initialRect = urlRect.topLeftRect(displayHeight: display.frame.height)
        } else if let last = settings.lastCaptureRegion, last.displayID == display.displayID {
            initialRect = last.rect
        } else {
            initialRect = nil
        }
        let controller = AllInOneOverlayController(
            capture: frozen,
            screen: screen,
            windowFrames: windows,
            initialRect: initialRect
        )
        let outcome = await controller.run()
        switch outcome {
        case .captureArea(let rect, let id, _), .scrollingCapture(let rect, let id),
             .captureText(let rect, let id, _), .recordVideo(let rect, let id),
             .recordGIF(let rect, let id), .timedCapture(let rect, let id):
            settings.lastCaptureRegion = LastCaptureRegion(displayID: id, rect: rect)
        default:
            break
        }
        return outcome
    }

    /// Runs interactive Vertical or Horizontal Scrolling Capture over a user-selected or pre-supplied region.
    func runScrollingCapture(
        preselectedRect: CGRect? = nil,
        displayID: CGDirectDisplayID? = nil,
        displayIndex: Int? = nil,
        autoStart: Bool = true,
        autoScroll: Bool = false,
        settings: AppSettings = .shared
    ) async throws -> NSImage {
        let content = try await CaptureEngine.shareableContent()
        let targetDisplay: SCDisplay
        let targetRect: CGRect
        if let preselectedRect {
            if let displayID, let found = content.displays.first(where: { $0.displayID == displayID }) {
                targetDisplay = found
            } else if let resolved = Self.resolveDisplay(index: displayIndex, in: content) {
                targetDisplay = resolved
            } else {
                throw ScreenshotError.noDisplay
            }
            targetRect = preselectedRect
        } else {
            guard !content.displays.isEmpty else { throw ScreenshotError.noDisplay }
            let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: settings.includePinnedInCaptures)
            let displays = try await CaptureEngine.captureAll(content.displays, excludingWindows: excluded, showsCursor: false)
            let selector = SelectionOverlayController(
                displays: displays,
                windows: CaptureEngine.windowCandidates(in: content),
                mode: .area,
                areaHint: "Select the scrollable area (Space: pick window)",
                returnsRegion: true,
                freezeScreen: true,
                showCrosshair: settings.showCrosshair,
                showMagnifier: false
            )
            overlay = selector
            defer { overlay = nil }
            guard case .region(let rect, let chosenID) = await selector.run(),
                  let found = content.displays.first(where: { $0.displayID == chosenID }) else {
                throw ScreenshotError.cancelled
            }
            targetDisplay = found
            targetRect = rect
            settings.lastCaptureRegion = LastCaptureRegion(displayID: chosenID, rect: rect)
        }

        let scroller = ScrollingCaptureController(
            display: targetDisplay,
            regionTopLeft: targetRect,
            settings: settings,
            autoScroll: autoScroll
        )
        guard let stitched = await scroller.run(autoStart: autoStart) else {
            throw ScreenshotError.cancelled
        }
        return Self.image(from: stitched)
    }

    static func resolveDisplay(index: Int?, in content: SCShareableContent) -> SCDisplay? {
        if let index, index >= 1, index <= content.displays.count {
            return content.displays[index - 1]
        }
        return CaptureEngine.display(underPointerIn: content)
    }

    private func applyWindowBackground(_ raw: CGImage, windowFrame: CGRect, settings: AppSettings) -> CGImage {
        guard settings.windowBackgroundMode != .transparent else { return raw }
        var wallpaper: CGImage?
        if settings.windowBackgroundMode == .wallpaper {
            let screen = NSScreen.screens.first { $0.frame.intersects(windowFrame) } ?? NSScreen.main
            if let screen, let url = NSWorkspace.shared.desktopImageURL(for: screen),
               let img = NSImage(contentsOf: url) {
                wallpaper = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
        return WindowCaptureBackdrop.composite(
            windowImage: raw,
            mode: settings.windowBackgroundMode,
            padding: settings.windowBackgroundPadding,
            solidColor: settings.windowBackgroundColor,
            customImagePath: settings.windowBackgroundImagePath,
            wallpaperImage: wallpaper
        )
    }

    /// The editor works in pixels, so the image's size is its pixel size.
    static func image(from cgImage: CGImage) -> NSImage {
        let size = NSSize(width: cgImage.width, height: cgImage.height)
        let representation = NSBitmapImageRep(cgImage: cgImage)
        representation.size = size
        let image = NSImage(size: size)
        image.addRepresentation(representation)
        return image
    }

    @discardableResult
    func copyToClipboard(_ image: NSImage) -> Bool {
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return false
        }

        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        item.setData(tiffData, forType: .tiff)

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    @discardableResult
    func copyToClipboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}
