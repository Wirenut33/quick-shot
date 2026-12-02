//
//  DesktopIconHider.swift
//  QuickShot
//

import AppKit
import ScreenCaptureKit

/// Hides desktop clutter instantaneously and safely in BOTH Direct and App Store sandboxed builds
/// by placing a click-through wallpaper window at `desktopIconWindow + 1` (just above Finder's
/// desktop icons and below every normal application window). Never restarts Finder or mutates
/// system preferences, and cleans up automatically on exit.
@MainActor
final class DesktopIconHider {
    static let shared = DesktopIconHider()

    private(set) var isManuallyHidden = false
    private var temporaryHideDepth = 0
    private var backdropWindows: [NSWindow] = []
    private var screenObserver: NSObjectProtocol?

    var isHidden: Bool { isManuallyHidden || temporaryHideDepth > 0 }
    var onChange: (() -> Void)?

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isHidden else { return }
                await self.rebuildWindows()
            }
        }
    }

    func toggleManual() async {
        await setManuallyHidden(!isManuallyHidden)
    }

    func setManuallyHidden(_ hidden: Bool) async {
        guard isManuallyHidden != hidden else { return }
        isManuallyHidden = hidden
        await syncWindows()
        onChange?()
    }

    /// Temporarily hides desktop icons for the duration of a capture or recording without
    /// changing the user's manual toggle state.
    func beginTemporaryHide() async {
        temporaryHideDepth += 1
        if temporaryHideDepth == 1, !isManuallyHidden {
            await syncWindows()
            // Brief yield so WindowServer composites the backdrop before ScreenCaptureKit grabs a frame.
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
    }

    func endTemporaryHide() {
        guard temporaryHideDepth > 0 else { return }
        temporaryHideDepth -= 1
        if temporaryHideDepth == 0, !isManuallyHidden {
            tearDownWindows()
        }
    }

    private func syncWindows() async {
        if isHidden {
            await rebuildWindows()
        } else {
            tearDownWindows()
        }
    }

    private func tearDownWindows() {
        for win in backdropWindows {
            WindowRegistry.shared.unregister(win)
            win.orderOut(nil)
        }
        backdropWindows = []
    }

    private func rebuildWindows() async {
        tearDownWindows()
        let settings = AppSettings.shared
        let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        let desktopImages: [CGDirectDisplayID: CGImage] = settings.useSolidDesktopBackdrop
            ? [:] : await captureDesktopWallpapers()

        for screen in NSScreen.screens {
            let win = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.level = desktopLevel
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.ignoresMouseEvents = true
            win.isOpaque = true
            win.hasShadow = false
            win.hidesOnDeactivate = false
            win.isReleasedWhenClosed = false
            win.animationBehavior = .none

            let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.wantsLayer = true
            if settings.useSolidDesktopBackdrop {
                view.layer?.backgroundColor = settings.desktopOverlaySolidColor.cgColor
            } else if let displayID = screen.displayID, let cg = desktopImages[displayID] {
                view.layer?.contents = cg
                view.layer?.contentsGravity = .resizeAspectFill
            } else if let url = NSWorkspace.shared.desktopImageURL(for: screen),
                      let img = NSImage(contentsOf: url),
                      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                view.layer?.contents = cg
                view.layer?.contentsGravity = .resizeAspectFill
            } else {
                view.layer?.backgroundColor = settings.desktopOverlaySolidColor.cgColor
            }

            win.contentView = view
            win.setFrame(screen.frame, display: true)
            // Explicitly INCLUDED in captures so screenshots/recordings see the clean wallpaper.
            WindowRegistry.shared.register(win, policy: .includeInCapture)
            win.orderFrontRegardless()
            backdropWindows.append(win)
        }
    }

    /// Captures each display's underlying desktop wallpaper window via ScreenCaptureKit,
    /// which works inside the App Store sandbox even when direct filesystem access to the wallpaper URL is restricted.
    private func captureDesktopWallpapers() async -> [CGDirectDisplayID: CGImage] {
        var result: [CGDirectDisplayID: CGImage] = [:]
        // First try direct NSWorkspace wallpaper URLs (instant and zero capture overhead when readable).
        var missingScreens: [NSScreen] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            if let url = NSWorkspace.shared.desktopImageURL(for: screen),
               let img = NSImage(contentsOf: url),
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                result[id] = cg
            } else {
                missingScreens.append(screen)
            }
        }
        guard !missingScreens.isEmpty, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return result
        }
        let wallpaperLayer = Int(CGWindowLevelForKey(.desktopWindow))
        for screen in missingScreens {
            guard let id = screen.displayID,
                  let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let wallpaperWindows = content.windows.filter {
                $0.windowLayer <= wallpaperLayer && $0.frame.intersects(display.frame)
            }
            if let target = wallpaperWindows.first {
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let cfg = SCStreamConfiguration()
                cfg.width = max(1, Int(display.frame.width))
                cfg.height = max(1, Int(display.frame.height))
                cfg.showsCursor = false
                if let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                    result[id] = cg
                }
            }
        }
        return result
    }
}
