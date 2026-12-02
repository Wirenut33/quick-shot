//
//  WindowRegistry.swift
//  QuickShot
//

import AppKit
import ScreenCaptureKit

/// Controls whether a QuickShot window should appear in screenshots and recordings.
enum CaptureWindowPolicy: Equatable {
    /// Quick Access overlays, recording chrome, HUDs, editors: always excluded from captures.
    case excludeFromCapture
    /// Pinned floating screenshots: excluded unless the user enables `includePinnedInCaptures`.
    case pinnedScreenshot
    /// Desktop Icon Hider, Camera Bubble, live Click/Keystroke overlays: intentionally captured.
    case includeInCapture
}

/// Tracks QuickShot's own `NSWindow` instances so `CaptureEngine` and `ScreenRecorder`
/// build accurate `SCContentFilter(display:excludingWindows:)` sets without leaking app chrome
/// into screenshots or recordings.
@MainActor
final class WindowRegistry {
    static let shared = WindowRegistry()
    static let didChangeNotification = Notification.Name("QuickShotWindowRegistryDidChange")

    private struct Entry {
        weak var window: NSWindow?
        var policy: CaptureWindowPolicy
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    func register(_ window: NSWindow, policy: CaptureWindowPolicy) {
        prune()
        entries[ObjectIdentifier(window)] = Entry(window: window, policy: policy)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    func unregister(_ window: NSWindow) {
        entries.removeValue(forKey: ObjectIdentifier(window))
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// Returns all `SCWindow` objects belonging to QuickShot that should be excluded from
    /// a display capture or screen recording.
    func excludedWindows(in content: SCShareableContent, includePinned: Bool) -> [SCWindow] {
        prune()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var explicitlyIncluded: Set<CGWindowID> = []
        var explicitlyExcluded: Set<CGWindowID> = []

        for entry in entries.values {
            guard let win = entry.window, win.windowNumber > 0 else { continue }
            let id = CGWindowID(win.windowNumber)
            switch entry.policy {
            case .includeInCapture:
                explicitlyIncluded.insert(id)
            case .pinnedScreenshot:
                if includePinned { explicitlyIncluded.insert(id) } else { explicitlyExcluded.insert(id) }
            case .excludeFromCapture:
                explicitlyExcluded.insert(id)
            }
        }

        return content.windows.filter { window in
            if explicitlyIncluded.contains(window.windowID) { return false }
            if explicitlyExcluded.contains(window.windowID) { return true }
            // Any other QuickShot-owned window (HUD, Settings, Annotate, Welcome, History, etc.)
            // is excluded by default so app chrome never pollutes captures.
            return window.owningApplication?.processID == ownPID
        }
    }

    /// Builds a process-level `SCContentFilter` excluding QuickShot's entire process except for
    /// windows explicitly registered as `.includeInCapture` (Desktop Icon Hider, Camera Bubble,
    /// Keystroke HUD, Live Click Overlay) and optional `.pinnedScreenshot` windows.
    /// Because exclusion is process-wide, newly opened QuickShot windows (Settings, Capture History,
    /// alerts, etc.) can never leak into an active display recording.
    func displayContentFilter(for display: SCDisplay, in content: SCShareableContent, includePinned: Bool) -> SCContentFilter {
        prune()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        guard !ownApps.isEmpty else {
            return SCContentFilter(display: display, excludingWindows: excludedWindows(in: content, includePinned: includePinned))
        }
        var includedIDs: Set<CGWindowID> = []
        for entry in entries.values {
            guard let win = entry.window, win.windowNumber > 0 else { continue }
            switch entry.policy {
            case .includeInCapture:
                includedIDs.insert(CGWindowID(win.windowNumber))
            case .pinnedScreenshot where includePinned:
                includedIDs.insert(CGWindowID(win.windowNumber))
            default:
                break
            }
        }
        let exceptions = content.windows.filter { includedIDs.contains($0.windowID) }
        return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: exceptions)
    }

    private func prune() {
        entries = entries.filter { $0.value.window != nil }
    }
}
