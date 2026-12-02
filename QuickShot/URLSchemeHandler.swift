//
//  URLSchemeHandler.swift
//  QuickShot
//

import CoreGraphics
import Foundation

/// Post-capture action override accepted by `quickshot://` screenshot commands.
nonisolated enum URLPostCaptureAction: String, Equatable, Hashable, Sendable {
    case copy
    case save
    case annotate
    case pin
    case overlay
}

/// Settings tab identifiers shared by SettingsView and `quickshot://open-settings?tab=...`.
nonisolated enum SettingsTab: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case general
    case quickAccess = "quickaccess"
    case screenshots
    case annotate
    case recording
    case history
    case shortcuts
    case about

    var id: String { rawValue }

    init?(urlParameter: String) {
        switch urlParameter.lowercased() {
        case "general", "advanced": self = .general
        case "quickaccess", "quick-access", "overlay": self = .quickAccess
        case "screenshots", "wallpaper": self = .screenshots
        case "annotate": self = .annotate
        case "recording": self = .recording
        case "history": self = .history
        case "shortcuts": self = .shortcuts
        case "about", "cloud": self = .about
        default: return nil
        }
    }
}

/// Optional screen rectangle specified in CleanShot URL scheme coordinates (origin at display bottom-left).
nonisolated struct URLCaptureRect: Equatable, Hashable, Sendable {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// Converts lower-left display coordinates (CleanShot API convention) into top-left display coordinates.
    func topLeftRect(displayHeight: CGFloat) -> CGRect {
        CGRect(x: x, y: max(0, displayHeight - y - height), width: width, height: height)
    }
}

/// Parsed command from a `quickshot://` automation URL.
nonisolated enum URLSchemeCommand: Equatable, Hashable, Sendable {
    case allInOne(rect: URLCaptureRect?, display: Int?)
    case captureArea(rect: URLCaptureRect?, display: Int?, action: URLPostCaptureAction?)
    case capturePreviousArea(action: URLPostCaptureAction?)
    case captureFullscreen(display: Int?, cursor: Bool?, action: URLPostCaptureAction?)
    case captureWindow(action: URLPostCaptureAction?)
    case selfTimer(rect: URLCaptureRect?, display: Int?, seconds: Int?, cursor: Bool?, action: URLPostCaptureAction?)
    case scrollingCapture(rect: URLCaptureRect?, display: Int?, start: Bool, autoscroll: Bool)
    case pin(fileURL: URL?)
    case recordScreen(rect: URLCaptureRect?, display: Int?)
    case captureText(fileURL: URL?, rect: URLCaptureRect?, display: Int?, keepLineBreaks: Bool?)
    case openAnnotate(fileURL: URL?)
    case openFromClipboard
    case toggleDesktopIcons
    case hideDesktopIcons
    case showDesktopIcons
    case addQuickAccessOverlay(fileURL: URL)
    case openHistory
    case restoreRecentlyClosed
    case openSettings(tab: SettingsTab?)
}

nonisolated enum URLSchemeError: LocalizedError, Equatable, Sendable {
    case unsupportedScheme(String)
    case unknownCommand(String)
    case invalidParameters(String)
    case unsafeFilePath(String)
    case throttled

    var errorDescription: String? {
        switch self {
        case .unsupportedScheme(let scheme): return "Unsupported URL scheme '\(scheme)'."
        case .unknownCommand(let command): return "Unknown QuickShot URL command '\(command)'."
        case .invalidParameters(let detail): return "Invalid URL parameters: \(detail)"
        case .unsafeFilePath(let detail): return "Rejected file path: \(detail)"
        case .throttled: return "QuickShot ignored a rapid repeated URL request."
        }
    }
}

/// Pure, testable URL parser for `quickshot://` automation links.
/// Enforces path validation (no traversal, no remote schemes, media/project extensions only).
nonisolated enum URLSchemeParser {
    static let allowedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "tiff", "tif", "heic", "webp", "gif", "bmp"]
    static let allowedVideoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    static let allowedProjectExtensions: Set<String> = ["quickshot"]

    static func parse(_ url: URL) -> Result<URLSchemeCommand, URLSchemeError> {
        guard let scheme = url.scheme?.lowercased(), scheme == "quickshot" else {
            return .failure(.unsupportedScheme(url.scheme ?? ""))
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.invalidParameters("Malformed URL."))
        }
        let command = (components.host ?? components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        let query = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name.lowercased(), value)
            },
            uniquingKeysWith: { _, latest in latest }
        )

        func parseRect() -> Result<URLCaptureRect?, URLSchemeError> {
            let keys = ["x", "y", "width", "height"]
            let present = keys.filter { query[$0] != nil }
            if present.isEmpty { return .success(nil) }
            guard present.count == 4 else {
                return .failure(.invalidParameters("Specify all of x, y, width, and height together."))
            }
            guard let x = Double(query["x"]!), let y = Double(query["y"]!),
                  let w = Double(query["width"]!), let h = Double(query["height"]!),
                  x.isFinite, y.isFinite, w.isFinite, h.isFinite, w >= 4, h >= 4 else {
                return .failure(.invalidParameters("x, y, width, and height must be finite numbers with width/height >= 4."))
            }
            return .success(URLCaptureRect(x: x, y: y, width: w, height: h))
        }

        func parseDisplay() -> Result<Int?, URLSchemeError> {
            guard let raw = query["display"] else { return .success(nil) }
            guard let value = Int(raw), value >= 1 else {
                return .failure(.invalidParameters("display must be a positive integer (1 = main display)."))
            }
            return .success(value)
        }

        func parseBool(_ key: String) -> Bool? {
            guard let raw = query[key]?.lowercased() else { return nil }
            if raw == "true" || raw == "1" { return true }
            if raw == "false" || raw == "0" { return false }
            return nil
        }

        func parseAction() -> Result<URLPostCaptureAction?, URLSchemeError> {
            guard let raw = query["action"]?.lowercased() else { return .success(nil) }
            if raw == "upload" {
                return .failure(.invalidParameters("Cloud upload is not supported in local-only QuickShot; use copy, save, annotate, pin, or overlay."))
            }
            guard let parsed = URLPostCaptureAction(rawValue: raw) else {
                return .failure(.invalidParameters("Unknown action '\(raw)'."))
            }
            return .success(parsed)
        }

        func parseFilePath(allowedExtensions: Set<String>) -> Result<URL?, URLSchemeError> {
            guard let raw = query["filepath"], !raw.isEmpty else { return .success(nil) }
            return validateFilePath(raw, allowedExtensions: allowedExtensions).map { Optional($0) }
        }

        switch command {
        case "all-in-one":
            switch (parseRect(), parseDisplay()) {
            case (.failure(let e), _), (_, .failure(let e)): return .failure(e)
            case (.success(let rect), .success(let display)):
                return .success(.allInOne(rect: rect, display: display))
            }

        case "capture-area":
            switch (parseRect(), parseDisplay(), parseAction()) {
            case (.failure(let e), _, _), (_, .failure(let e), _), (_, _, .failure(let e)): return .failure(e)
            case (.success(let rect), .success(let display), .success(let action)):
                return .success(.captureArea(rect: rect, display: display, action: action))
            }

        case "capture-previous-area":
            return parseAction().map { .capturePreviousArea(action: $0) }

        case "capture-fullscreen":
            switch (parseDisplay(), parseAction()) {
            case (.failure(let e), _), (_, .failure(let e)): return .failure(e)
            case (.success(let display), .success(let action)):
                return .success(.captureFullscreen(display: display, cursor: parseBool("cursor"), action: action))
            }

        case "capture-window":
            return parseAction().map { .captureWindow(action: $0) }

        case "self-timer":
            let seconds: Int?
            if let raw = query["seconds"] {
                guard let s = Int(raw), (1...99).contains(s) else {
                    return .failure(.invalidParameters("seconds must be between 1 and 99."))
                }
                seconds = s
            } else {
                seconds = nil
            }
            switch (parseRect(), parseDisplay(), parseAction()) {
            case (.failure(let e), _, _), (_, .failure(let e), _), (_, _, .failure(let e)): return .failure(e)
            case (.success(let rect), .success(let display), .success(let action)):
                return .success(.selfTimer(rect: rect, display: display, seconds: seconds, cursor: parseBool("cursor"), action: action))
            }

        case "scrolling-capture":
            switch (parseRect(), parseDisplay()) {
            case (.failure(let e), _), (_, .failure(let e)): return .failure(e)
            case (.success(let rect), .success(let display)):
                return .success(.scrollingCapture(
                    rect: rect,
                    display: display,
                    start: parseBool("start") ?? false,
                    autoscroll: parseBool("autoscroll") ?? false
                ))
            }

        case "pin":
            return parseFilePath(allowedExtensions: allowedImageExtensions).map { .pin(fileURL: $0) }

        case "record-screen":
            switch (parseRect(), parseDisplay()) {
            case (.failure(let e), _), (_, .failure(let e)): return .failure(e)
            case (.success(let rect), .success(let display)):
                return .success(.recordScreen(rect: rect, display: display))
            }

        case "capture-text":
            let allowed = allowedImageExtensions
            switch (parseFilePath(allowedExtensions: allowed), parseRect(), parseDisplay()) {
            case (.failure(let e), _, _), (_, .failure(let e), _), (_, _, .failure(let e)): return .failure(e)
            case (.success(let fileURL), .success(let rect), .success(let display)):
                return .success(.captureText(fileURL: fileURL, rect: rect, display: display, keepLineBreaks: parseBool("linebreaks")))
            }

        case "open-annotate":
            let allowed = allowedImageExtensions.union(allowedProjectExtensions)
            return parseFilePath(allowedExtensions: allowed).map { .openAnnotate(fileURL: $0) }

        case "open-from-clipboard":
            return .success(.openFromClipboard)

        case "toggle-desktop-icons":
            return .success(.toggleDesktopIcons)

        case "hide-desktop-icons":
            return .success(.hideDesktopIcons)

        case "show-desktop-icons":
            return .success(.showDesktopIcons)

        case "add-quick-access-overlay":
            let allowed = allowedImageExtensions.union(allowedVideoExtensions)
            guard let raw = query["filepath"], !raw.isEmpty else {
                return .failure(.invalidParameters("filepath is required for add-quick-access-overlay."))
            }
            return validateFilePath(raw, allowedExtensions: allowed).map { .addQuickAccessOverlay(fileURL: $0) }

        case "open-history":
            return .success(.openHistory)

        case "restore-recently-closed":
            return .success(.restoreRecentlyClosed)

        case "open-settings":
            let tab = query["tab"].flatMap(SettingsTab.init(urlParameter:))
            return .success(.openSettings(tab: tab))

        default:
            return .failure(.unknownCommand(command))
        }
    }

    /// Validates an external `filepath` parameter: must be a clean absolute local path,
    /// with no URI scheme injection, no null bytes, no `..` traversal, and an allowed media extension.
    static func validateFilePath(_ raw: String, allowedExtensions: Set<String>) -> Result<URL, URLSchemeError> {
        guard !raw.contains("\0") else {
            return .failure(.unsafeFilePath("Null byte in path."))
        }
        // Reject any embedded scheme such as http://, https://, smb://, javascript:, or remote file://host/
        if raw.contains("://") || raw.lowercased().hasPrefix("file:") {
            return .failure(.unsafeFilePath("Only local absolute filesystem paths are accepted."))
        }
        guard raw.hasPrefix("/") else {
            return .failure(.unsafeFilePath("Path must be absolute."))
        }
        let rawSegments = raw.split(separator: "/")
        if rawSegments.contains("..") {
            return .failure(.unsafeFilePath("Path traversal segments ('..') are not allowed."))
        }
        let url = URL(fileURLWithPath: raw).standardizedFileURL
        let ext = url.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else {
            return .failure(.unsafeFilePath("Unsupported file type '.\(ext)'."))
        }
        return .success(url)
    }
}

/// Rate-limits external URL scheme invocations so a malicious webpage cannot spam captures or popups.
final class URLSchemeThrottler {
    private let cooldown: TimeInterval
    private var lastAccepted: Date = .distantPast

    init(cooldown: TimeInterval = 0.4) {
        self.cooldown = cooldown
    }

    func shouldAccept(at now: Date = Date()) -> Bool {
        guard now.timeIntervalSince(lastAccepted) >= cooldown else { return false }
        lastAccepted = now
        return true
    }
}
