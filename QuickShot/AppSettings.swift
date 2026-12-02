//
//  AppSettings.swift
//  QuickShot
//

import AppKit
import Combine
import UniformTypeIdentifiers

/// Export format for saved screenshots.
nonisolated enum ImageExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case png = "PNG"
    case jpeg = "JPEG"
    case tiff = "TIFF"

    var id: String { rawValue }
    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .tiff: return "tiff"
        }
    }
    var contentType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        }
    }
}

nonisolated enum QuickAccessCorner: String, CaseIterable, Identifiable, Codable, Sendable {
    case bottomLeft = "Bottom Left"
    case bottomRight = "Bottom Right"
    case topLeft = "Top Left"
    case topRight = "Top Right"

    var id: String { rawValue }
}

nonisolated enum QuickAccessSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case small = "Small"
    case medium = "Medium"
    case large = "Large"

    var id: String { rawValue }

    var cardWidth: CGFloat {
        switch self {
        case .small: return 228
        case .medium: return 276
        case .large: return 336
        }
    }

    var previewHeight: CGFloat {
        switch self {
        case .small: return 118
        case .medium: return 150
        case .large: return 190
        }
    }
}

nonisolated enum WindowBackgroundMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case transparent = "Transparent"
    case wallpaper = "Desktop Wallpaper"
    case solidColor = "Plain Color"
    case customImage = "Custom Image"

    var id: String { rawValue }
}

/// Stored coordinates of the last area capture so "Capture Previous Area" and All-In-One can reuse it.
nonisolated struct LastCaptureRegion: Equatable, Codable, Sendable {
    var displayID: UInt32
    /// Top-left display points matching ScreenCaptureKit / OverlayView.
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    init(displayID: UInt32, rect: CGRect) {
        self.displayID = displayID
        self.x = rect.minX
        self.y = rect.minY
        self.width = rect.width
        self.height = rect.height
    }
}

/// Concrete routing decision after capturing a screenshot, keeping upgrade precedence explicit and testable.
nonisolated enum PostCaptureRoute: Equatable, Sendable {
    case annotate
    case collect
    case quickAccessOverlay(alsoCopy: Bool)
    case copy
    case save
    case pin
}

/// Every user preference, in one place. Values live in `UserDefaults`; the save folder
/// is kept as a security-scoped bookmark so it keeps working inside the App Sandbox.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Key {
        static let annotate = "annotateMode"
        static let collect = "collectSnapshots"
        static let copyPath = "copyPathMode"
        static let welcome = "welcomeCompleted"
        static let shortcutsConfirmed = "shortcutsConfirmed"
        static let shortcuts = "shortcuts"
        static let folderBookmark = "saveFolderBookmark"
        static let legacyFolderPath = "saveLocation"
        static let toolStyles = "toolStyles"
        static let recordMicrophone = "recordMicrophone"
        static let recordSystemAudio = "recordSystemAudio"
        static let recordCamera = "recordCamera"
        static let recordShowsClicks = "recordShowsClicks"
        static let recordCountdown = "recordCountdown"
        static let microphoneID = "microphoneDeviceID"
        static let cameraID = "cameraDeviceID"
        static let videoFormat = "videoExportFormat"
        static let gifFrameRate = "gifFrameRate"
        static let gifMaxWidth = "gifMaxWidth"
        static let captureDelay = "captureDelay"

        // CleanShot parity preferences
        static let showQuickAccessOverlay = "showQuickAccessOverlay"
        static let autoCopyOnCapture = "autoCopyOnCapture"
        static let imageFormat = "imageExportFormat"
        static let jpegQuality = "jpegQuality"
        static let fileNamePrefix = "fileNamePrefix"

        static let quickAccessCorner = "quickAccessCorner"
        static let quickAccessSize = "quickAccessSize"
        static let quickAccessAutoClose = "quickAccessAutoClose"
        static let quickAccessShowInfo = "quickAccessShowInfo"
        static let quickAccessFollowCursor = "quickAccessFollowCursor"

        static let showCrosshair = "showCrosshair"
        static let showMagnifier = "showMagnifier"
        static let freezeScreen = "freezeScreen"
        static let captureCursor = "captureCursor"
        static let windowCaptureShadow = "windowCaptureShadow"
        static let windowBackgroundMode = "windowBackgroundMode"
        static let windowBackgroundColor = "windowBackgroundColor"
        static let windowBackgroundImagePath = "windowBackgroundImagePath"
        static let windowBackgroundPadding = "windowBackgroundPadding"
        static let hideDesktopIconsOnCapture = "hideDesktopIconsOnCapture"
        static let hideDesktopIconsOnRecord = "hideDesktopIconsOnRecord"
        static let desktopOverlaySolidColor = "desktopOverlaySolidColor"
        static let useSolidDesktopBackdrop = "useSolidDesktopBackdrop"

        static let ocrLanguageCode = "ocrLanguageCode"
        static let ocrKeepLineBreaks = "ocrKeepLineBreaks"

        static let customColors = "customColorPalette"
        static let autoSmoothPencil = "autoSmoothPencil"
        static let smartHighlighter = "smartHighlighter"
        static let randomizePixelate = "randomizePixelate"
        static let backgroundPresets = "backgroundPresets"
        static let customBackgroundPaths = "customBackgroundPaths"

        static let recordingFrameRate = "recordingFrameRate"
        static let recordingResolution = "recordingResolution"
        static let recordingQuality = "recordingQuality"
        static let recordShowCursor = "recordShowCursor"
        static let studioCursorCapture = "studioCursorCapture"
        static let clickColor = "clickColor"
        static let clickSize = "clickSize"
        static let clickStyle = "clickStyle"
        static let clickAnimated = "clickAnimated"
        static let recordKeystrokes = "recordKeystrokes"
        static let keystrokePosition = "keystrokePosition"
        static let keystrokeSize = "keystrokeSize"
        static let keystrokeAppearance = "keystrokeAppearance"
        static let keystrokeFilter = "keystrokeFilter"
        static let cameraShape = "cameraShape"
        static let enableDNDOnRecord = "enableDNDOnRecord"
        static let dndShortcutName = "dndShortcutName"

        static let historyRetentionDays = "historyRetentionDays"
        static let lastCaptureRegion = "lastCaptureRegion"
        static let includePinnedInCaptures = "includePinnedInCaptures"
    }

    private let defaults: UserDefaults

    // MARK: Core Capture & Post-Capture
    @Published var annotateMode: Bool { didSet { defaults.set(annotateMode, forKey: Key.annotate) } }
    @Published var collectMode: Bool { didSet { defaults.set(collectMode, forKey: Key.collect) } }
    @Published var showQuickAccessOverlay: Bool { didSet { defaults.set(showQuickAccessOverlay, forKey: Key.showQuickAccessOverlay) } }
    @Published var autoCopyOnCapture: Bool { didSet { defaults.set(autoCopyOnCapture, forKey: Key.autoCopyOnCapture) } }
    @Published var copyPathMode: Bool { didSet { defaults.set(copyPathMode, forKey: Key.copyPath) } }
    @Published var imageFormat: ImageExportFormat { didSet { defaults.set(imageFormat.rawValue, forKey: Key.imageFormat) } }
    @Published var jpegQuality: Double { didSet { defaults.set(jpegQuality, forKey: Key.jpegQuality) } }
    @Published var fileNamePrefix: String { didSet { defaults.set(fileNamePrefix, forKey: Key.fileNamePrefix) } }

    @Published var welcomeCompleted: Bool { didSet { defaults.set(welcomeCompleted, forKey: Key.welcome) } }
    @Published private(set) var shortcutsConfirmed: Bool
    @Published private(set) var shortcuts: [CaptureAction: Shortcut]
    @Published private(set) var saveFolderURL: URL?
    @Published var unavailableShortcuts: Set<CaptureAction> = []

    // MARK: Quick Access Overlay
    @Published var quickAccessCorner: QuickAccessCorner { didSet { defaults.set(quickAccessCorner.rawValue, forKey: Key.quickAccessCorner) } }
    @Published var quickAccessSize: QuickAccessSize { didSet { defaults.set(quickAccessSize.rawValue, forKey: Key.quickAccessSize) } }
    /// Seconds before auto-closing an overlay; 0 disables auto-close.
    @Published var quickAccessAutoClose: Int { didSet { defaults.set(quickAccessAutoClose, forKey: Key.quickAccessAutoClose) } }
    @Published var quickAccessShowInfo: Bool { didSet { defaults.set(quickAccessShowInfo, forKey: Key.quickAccessShowInfo) } }
    @Published var quickAccessFollowCursor: Bool { didSet { defaults.set(quickAccessFollowCursor, forKey: Key.quickAccessFollowCursor) } }

    // MARK: Screenshots & Selection
    @Published var showCrosshair: Bool { didSet { defaults.set(showCrosshair, forKey: Key.showCrosshair) } }
    @Published var showMagnifier: Bool { didSet { defaults.set(showMagnifier, forKey: Key.showMagnifier) } }
    @Published var freezeScreen: Bool { didSet { defaults.set(freezeScreen, forKey: Key.freezeScreen) } }
    @Published var captureCursor: Bool { didSet { defaults.set(captureCursor, forKey: Key.captureCursor) } }
    @Published var windowCaptureShadow: Bool { didSet { defaults.set(windowCaptureShadow, forKey: Key.windowCaptureShadow) } }
    @Published var windowBackgroundMode: WindowBackgroundMode { didSet { defaults.set(windowBackgroundMode.rawValue, forKey: Key.windowBackgroundMode) } }
    @Published var windowBackgroundColor: CodableColor { didSet { defaults.set(try? JSONEncoder().encode(windowBackgroundColor), forKey: Key.windowBackgroundColor) } }
    @Published var windowBackgroundImagePath: String? { didSet { defaults.set(windowBackgroundImagePath, forKey: Key.windowBackgroundImagePath) } }
    @Published var windowBackgroundPadding: CGFloat { didSet { defaults.set(Double(windowBackgroundPadding), forKey: Key.windowBackgroundPadding) } }
    @Published var hideDesktopIconsOnCapture: Bool { didSet { defaults.set(hideDesktopIconsOnCapture, forKey: Key.hideDesktopIconsOnCapture) } }
    @Published var hideDesktopIconsOnRecord: Bool { didSet { defaults.set(hideDesktopIconsOnRecord, forKey: Key.hideDesktopIconsOnRecord) } }
    @Published var useSolidDesktopBackdrop: Bool { didSet { defaults.set(useSolidDesktopBackdrop, forKey: Key.useSolidDesktopBackdrop) } }
    @Published var desktopOverlaySolidColor: CodableColor { didSet { defaults.set(try? JSONEncoder().encode(desktopOverlaySolidColor), forKey: Key.desktopOverlaySolidColor) } }
    @Published var includePinnedInCaptures: Bool { didSet { defaults.set(includePinnedInCaptures, forKey: Key.includePinnedInCaptures) } }
    @Published var captureDelay: Int { didSet { defaults.set(captureDelay, forKey: Key.captureDelay) } }
    @Published var lastCaptureRegion: LastCaptureRegion? { didSet { defaults.set(try? JSONEncoder().encode(lastCaptureRegion), forKey: Key.lastCaptureRegion) } }

    // MARK: OCR
    @Published var ocrLanguageCode: String? { didSet { defaults.set(ocrLanguageCode, forKey: Key.ocrLanguageCode) } }
    @Published var ocrKeepLineBreaks: Bool { didSet { defaults.set(ocrKeepLineBreaks, forKey: Key.ocrKeepLineBreaks) } }

    var ocrOptions: OCROptions {
        OCROptions(languageCode: ocrLanguageCode, keepLineBreaks: ocrKeepLineBreaks)
    }

    // MARK: Annotate & Background Tool
    @Published var customColors: [CodableColor] { didSet { defaults.set(try? JSONEncoder().encode(customColors), forKey: Key.customColors) } }
    @Published var autoSmoothPencil: Bool { didSet { defaults.set(autoSmoothPencil, forKey: Key.autoSmoothPencil) } }
    @Published var smartHighlighter: Bool { didSet { defaults.set(smartHighlighter, forKey: Key.smartHighlighter) } }
    @Published var randomizePixelate: Bool { didSet { defaults.set(randomizePixelate, forKey: Key.randomizePixelate) } }
    @Published var backgroundPresets: [BackgroundPreset] { didSet { defaults.set(try? JSONEncoder().encode(backgroundPresets), forKey: Key.backgroundPresets) } }
    @Published var customBackgroundPaths: [String] { didSet { defaults.set(customBackgroundPaths, forKey: Key.customBackgroundPaths) } }

    // MARK: Recording & Studio
    @Published var recordMicrophone: Bool { didSet { defaults.set(recordMicrophone, forKey: Key.recordMicrophone) } }
    @Published var recordSystemAudio: Bool { didSet { defaults.set(recordSystemAudio, forKey: Key.recordSystemAudio) } }
    @Published var recordCamera: Bool { didSet { defaults.set(recordCamera, forKey: Key.recordCamera) } }
    @Published var recordShowsClicks: Bool { didSet { defaults.set(recordShowsClicks, forKey: Key.recordShowsClicks) } }
    @Published var recordCountdown: Bool { didSet { defaults.set(recordCountdown, forKey: Key.recordCountdown) } }
    @Published var microphoneID: String? { didSet { defaults.set(microphoneID, forKey: Key.microphoneID) } }
    @Published var cameraID: String? { didSet { defaults.set(cameraID, forKey: Key.cameraID) } }
    @Published var videoFormat: VideoFormat { didSet { defaults.set(videoFormat.rawValue, forKey: Key.videoFormat) } }
    @Published var gifFrameRate: Int { didSet { defaults.set(gifFrameRate, forKey: Key.gifFrameRate) } }
    @Published var gifMaxWidth: Int { didSet { defaults.set(gifMaxWidth, forKey: Key.gifMaxWidth) } }
    @Published var recordingFrameRate: Int { didSet { defaults.set(recordingFrameRate, forKey: Key.recordingFrameRate) } }
    @Published var recordingResolution: RecordingResolution { didSet { defaults.set(recordingResolution.rawValue, forKey: Key.recordingResolution) } }
    @Published var recordingQuality: RecordingQuality { didSet { defaults.set(recordingQuality.rawValue, forKey: Key.recordingQuality) } }
    @Published var recordShowCursor: Bool { didSet { defaults.set(recordShowCursor, forKey: Key.recordShowCursor) } }
    /// When enabled, records a cursorless video track + 60Hz cursor telemetry so Studio Mode renders one smooth, customizable cursor.
    @Published var studioCursorCapture: Bool { didSet { defaults.set(studioCursorCapture, forKey: Key.studioCursorCapture) } }
    @Published var clickColor: CodableColor { didSet { defaults.set(try? JSONEncoder().encode(clickColor), forKey: Key.clickColor) } }
    @Published var clickSize: CGFloat { didSet { defaults.set(Double(clickSize), forKey: Key.clickSize) } }
    @Published var clickStyle: ClickHighlightStyle { didSet { defaults.set(clickStyle.rawValue, forKey: Key.clickStyle) } }
    @Published var clickAnimated: Bool { didSet { defaults.set(clickAnimated, forKey: Key.clickAnimated) } }
    @Published var recordKeystrokes: Bool { didSet { defaults.set(recordKeystrokes, forKey: Key.recordKeystrokes) } }
    @Published var keystrokePosition: KeystrokePosition { didSet { defaults.set(keystrokePosition.rawValue, forKey: Key.keystrokePosition) } }
    @Published var keystrokeSize: CGFloat { didSet { defaults.set(Double(keystrokeSize), forKey: Key.keystrokeSize) } }
    @Published var keystrokeAppearance: KeystrokeAppearance { didSet { defaults.set(keystrokeAppearance.rawValue, forKey: Key.keystrokeAppearance) } }
    @Published var keystrokeFilter: KeystrokeFilter { didSet { defaults.set(keystrokeFilter.rawValue, forKey: Key.keystrokeFilter) } }
    @Published var cameraShape: CameraShape { didSet { defaults.set(cameraShape.rawValue, forKey: Key.cameraShape) } }
    @Published var enableDNDOnRecord: Bool { didSet { defaults.set(enableDNDOnRecord, forKey: Key.enableDNDOnRecord) } }
    @Published var dndShortcutName: String { didSet { defaults.set(dndShortcutName, forKey: Key.dndShortcutName) } }

    // MARK: History
    /// Days to keep automatic capture history (0 = Off, 1, 7, 14, 30). Default 7 days.
    @Published var historyRetentionDays: Int { didSet { defaults.set(historyRetentionDays, forKey: Key.historyRetentionDays) } }
    static let historyRetentionOptions = [0, 1, 7, 14, 30]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let hasLegacyAnnotate = defaults.object(forKey: Key.annotate) != nil
        let hadCompletedWelcome = defaults.bool(forKey: Key.welcome)

        annotateMode = hasLegacyAnnotate ? defaults.bool(forKey: Key.annotate) : true
        collectMode = defaults.bool(forKey: Key.collect)
        // Upgrade migration: existing users who already ran QuickShot before Quick Access Overlay
        // existed keep their exact Annotate -> Collect -> Copy workflow unless they opt into Overlay.
        // Fresh installs enable Quick Access Overlay by default (CleanShot signature workflow).
        if defaults.object(forKey: Key.showQuickAccessOverlay) != nil {
            showQuickAccessOverlay = defaults.bool(forKey: Key.showQuickAccessOverlay)
        } else {
            showQuickAccessOverlay = !(hadCompletedWelcome || hasLegacyAnnotate)
        }
        autoCopyOnCapture = defaults.object(forKey: Key.autoCopyOnCapture) == nil ? true : defaults.bool(forKey: Key.autoCopyOnCapture)
        copyPathMode = defaults.bool(forKey: Key.copyPath)
        imageFormat = ImageExportFormat(rawValue: defaults.string(forKey: Key.imageFormat) ?? "") ?? .png
        jpegQuality = defaults.object(forKey: Key.jpegQuality) == nil ? 0.9 : min(max(defaults.double(forKey: Key.jpegQuality), 0.1), 1.0)
        fileNamePrefix = defaults.string(forKey: Key.fileNamePrefix) ?? "Screenshot"

        welcomeCompleted = hadCompletedWelcome
        shortcutsConfirmed = defaults.bool(forKey: Key.shortcutsConfirmed) || hadCompletedWelcome
        shortcuts = Self.decodeShortcuts(defaults.data(forKey: Key.shortcuts))

        quickAccessCorner = QuickAccessCorner(rawValue: defaults.string(forKey: Key.quickAccessCorner) ?? "") ?? .bottomLeft
        quickAccessSize = QuickAccessSize(rawValue: defaults.string(forKey: Key.quickAccessSize) ?? "") ?? .medium
        quickAccessAutoClose = defaults.object(forKey: Key.quickAccessAutoClose) == nil ? 0 : max(0, defaults.integer(forKey: Key.quickAccessAutoClose))
        quickAccessShowInfo = defaults.object(forKey: Key.quickAccessShowInfo) == nil ? true : defaults.bool(forKey: Key.quickAccessShowInfo)
        quickAccessFollowCursor = defaults.object(forKey: Key.quickAccessFollowCursor) == nil ? true : defaults.bool(forKey: Key.quickAccessFollowCursor)

        showCrosshair = defaults.object(forKey: Key.showCrosshair) == nil ? true : defaults.bool(forKey: Key.showCrosshair)
        showMagnifier = defaults.object(forKey: Key.showMagnifier) == nil ? true : defaults.bool(forKey: Key.showMagnifier)
        freezeScreen = defaults.object(forKey: Key.freezeScreen) == nil ? true : defaults.bool(forKey: Key.freezeScreen)
        captureCursor = defaults.bool(forKey: Key.captureCursor)
        windowCaptureShadow = defaults.object(forKey: Key.windowCaptureShadow) == nil ? true : defaults.bool(forKey: Key.windowCaptureShadow)
        windowBackgroundMode = WindowBackgroundMode(rawValue: defaults.string(forKey: Key.windowBackgroundMode) ?? "") ?? .transparent
        windowBackgroundColor = Self.decode(CodableColor.self, data: defaults.data(forKey: Key.windowBackgroundColor)) ?? CodableColor(hex: "#667EEA")!
        windowBackgroundImagePath = defaults.string(forKey: Key.windowBackgroundImagePath)
        windowBackgroundPadding = defaults.object(forKey: Key.windowBackgroundPadding) == nil ? 48 : CGFloat(max(0, defaults.double(forKey: Key.windowBackgroundPadding)))
        hideDesktopIconsOnCapture = defaults.bool(forKey: Key.hideDesktopIconsOnCapture)
        hideDesktopIconsOnRecord = defaults.bool(forKey: Key.hideDesktopIconsOnRecord)
        useSolidDesktopBackdrop = defaults.bool(forKey: Key.useSolidDesktopBackdrop)
        desktopOverlaySolidColor = Self.decode(CodableColor.self, data: defaults.data(forKey: Key.desktopOverlaySolidColor)) ?? CodableColor(hex: "#1C1C22")!
        includePinnedInCaptures = defaults.bool(forKey: Key.includePinnedInCaptures)
        captureDelay = TimedCapture.delays.contains(defaults.integer(forKey: Key.captureDelay))
            ? defaults.integer(forKey: Key.captureDelay) : TimedCapture.defaultDelay
        lastCaptureRegion = Self.decode(LastCaptureRegion.self, data: defaults.data(forKey: Key.lastCaptureRegion))

        ocrLanguageCode = defaults.string(forKey: Key.ocrLanguageCode)
        ocrKeepLineBreaks = defaults.object(forKey: Key.ocrKeepLineBreaks) == nil ? true : defaults.bool(forKey: Key.ocrKeepLineBreaks)

        customColors = Self.decode([CodableColor].self, data: defaults.data(forKey: Key.customColors)) ?? []
        autoSmoothPencil = defaults.object(forKey: Key.autoSmoothPencil) == nil ? true : defaults.bool(forKey: Key.autoSmoothPencil)
        smartHighlighter = defaults.object(forKey: Key.smartHighlighter) == nil ? true : defaults.bool(forKey: Key.smartHighlighter)
        randomizePixelate = defaults.object(forKey: Key.randomizePixelate) == nil ? true : defaults.bool(forKey: Key.randomizePixelate)
        backgroundPresets = Self.decode([BackgroundPreset].self, data: defaults.data(forKey: Key.backgroundPresets)) ?? []
        customBackgroundPaths = defaults.stringArray(forKey: Key.customBackgroundPaths) ?? []

        recordMicrophone = defaults.bool(forKey: Key.recordMicrophone)
        recordSystemAudio = defaults.bool(forKey: Key.recordSystemAudio)
        recordCamera = defaults.bool(forKey: Key.recordCamera)
        recordShowsClicks = defaults.object(forKey: Key.recordShowsClicks) == nil ? true : defaults.bool(forKey: Key.recordShowsClicks)
        recordCountdown = defaults.object(forKey: Key.recordCountdown) == nil ? true : defaults.bool(forKey: Key.recordCountdown)
        microphoneID = defaults.string(forKey: Key.microphoneID)
        cameraID = defaults.string(forKey: Key.cameraID)
        videoFormat = VideoFormat(rawValue: defaults.string(forKey: Key.videoFormat) ?? "") ?? .mp4
        gifFrameRate = GIFOptions.frameRates.contains(defaults.integer(forKey: Key.gifFrameRate))
            ? defaults.integer(forKey: Key.gifFrameRate) : GIFOptions.defaultFrameRate
        gifMaxWidth = defaults.object(forKey: Key.gifMaxWidth) == nil || !GIFOptions.widths.contains(defaults.integer(forKey: Key.gifMaxWidth))
            ? GIFOptions.defaultWidth : defaults.integer(forKey: Key.gifMaxWidth)
        recordingFrameRate = RecordingOptions.frameRates.contains(defaults.integer(forKey: Key.recordingFrameRate))
            ? defaults.integer(forKey: Key.recordingFrameRate) : RecordingOptions.defaultFrameRate
        recordingResolution = RecordingResolution(rawValue: defaults.string(forKey: Key.recordingResolution) ?? "") ?? .native
        recordingQuality = RecordingQuality(rawValue: defaults.string(forKey: Key.recordingQuality) ?? "") ?? .high
        recordShowCursor = defaults.object(forKey: Key.recordShowCursor) == nil ? true : defaults.bool(forKey: Key.recordShowCursor)
        studioCursorCapture = defaults.object(forKey: Key.studioCursorCapture) == nil ? true : defaults.bool(forKey: Key.studioCursorCapture)
        clickColor = Self.decode(CodableColor.self, data: defaults.data(forKey: Key.clickColor)) ?? .yellow
        clickSize = defaults.object(forKey: Key.clickSize) == nil ? 36 : CGFloat(min(max(defaults.double(forKey: Key.clickSize), 16), 96))
        clickStyle = ClickHighlightStyle(rawValue: defaults.string(forKey: Key.clickStyle) ?? "") ?? .outline
        clickAnimated = defaults.object(forKey: Key.clickAnimated) == nil ? true : defaults.bool(forKey: Key.clickAnimated)
        recordKeystrokes = defaults.bool(forKey: Key.recordKeystrokes)
        keystrokePosition = KeystrokePosition(rawValue: defaults.string(forKey: Key.keystrokePosition) ?? "") ?? .bottomCenter
        keystrokeSize = defaults.object(forKey: Key.keystrokeSize) == nil ? 22 : CGFloat(min(max(defaults.double(forKey: Key.keystrokeSize), 14), 40))
        keystrokeAppearance = KeystrokeAppearance(rawValue: defaults.string(forKey: Key.keystrokeAppearance) ?? "") ?? .dark
        keystrokeFilter = KeystrokeFilter(rawValue: defaults.string(forKey: Key.keystrokeFilter) ?? "") ?? .shortcutsOnly
        cameraShape = CameraShape(rawValue: defaults.string(forKey: Key.cameraShape) ?? "") ?? .circle
        enableDNDOnRecord = defaults.bool(forKey: Key.enableDNDOnRecord)
        dndShortcutName = defaults.string(forKey: Key.dndShortcutName) ?? ""

        let storedRetention = defaults.object(forKey: Key.historyRetentionDays) == nil ? 7 : defaults.integer(forKey: Key.historyRetentionDays)
        historyRetentionDays = Self.historyRetentionOptions.contains(storedRetention) ? storedRetention : 7

        saveFolderURL = nil
        migrateLegacySaveFolder()
        saveFolderURL = resolveSaveFolder()?.url
    }

    /// Resolves where a completed screenshot should go, respecting any URL override first
    /// and preserving QuickShot's Annotate -> Collect -> Copy precedence for upgrading users.
    func postCaptureRoute(override: URLPostCaptureAction? = nil) -> PostCaptureRoute {
        if let override {
            switch override {
            case .copy: return .copy
            case .save: return .save
            case .annotate: return .annotate
            case .pin: return .pin
            case .overlay: return .quickAccessOverlay(alsoCopy: autoCopyOnCapture)
            }
        }
        if collectMode {
            return annotateMode ? .annotate : .collect
        }
        if showQuickAccessOverlay {
            return .quickAccessOverlay(alsoCopy: autoCopyOnCapture)
        }
        return annotateMode ? .annotate : .copy
    }

    // MARK: Custom Palette & Background Presets

    func addCustomColor(_ color: CodableColor) {
        guard !customColors.contains(color) else { return }
        customColors.append(color)
        if customColors.count > 24 { customColors.removeFirst() }
    }

    func removeCustomColor(_ color: CodableColor) {
        customColors.removeAll { $0 == color }
    }

    func saveBackgroundPreset(name: String, config: BackgroundConfig) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = backgroundPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            backgroundPresets[index].config = config
        } else {
            backgroundPresets.append(BackgroundPreset(name: trimmed, config: config))
        }
    }

    func deleteBackgroundPreset(id: UUID) {
        backgroundPresets.removeAll { $0.id == id }
    }

    // MARK: Shortcuts

    func shortcut(for action: CaptureAction) -> Shortcut? {
        shortcuts[action]
    }

    func setShortcut(_ shortcut: Shortcut?, for action: CaptureAction) {
        if !shortcutsConfirmed {
            shortcutsConfirmed = true
            defaults.set(true, forKey: Key.shortcutsConfirmed)
        }
        var updated = shortcuts
        if let shortcut {
            for (other, existing) in updated where other != action && existing == shortcut {
                updated[other] = nil
            }
            updated[action] = shortcut
        } else {
            updated[action] = nil
        }
        shortcuts = updated
        let stored = Dictionary(uniqueKeysWithValues: updated.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(stored), forKey: Key.shortcuts)
    }

    private static func decodeShortcuts(_ data: Data?) -> [CaptureAction: Shortcut] {
        guard let data, let stored = try? JSONDecoder().decode([String: Shortcut].self, from: data) else { return [:] }
        var result: [CaptureAction: Shortcut] = [:]
        for (name, shortcut) in stored {
            if let action = CaptureAction(rawValue: name) { result[action] = shortcut }
        }
        return result
    }

    private static func decode<T: Decodable>(_ type: T.Type, data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: Tool styles

    func toolStyles() -> [String: AnnotationStyle] {
        guard let data = defaults.data(forKey: Key.toolStyles),
              let styles = try? JSONDecoder().decode([String: AnnotationStyle].self, from: data) else { return [:] }
        return styles
    }

    func setToolStyle(_ style: AnnotationStyle, for tool: String) {
        var styles = toolStyles()
        guard styles[tool] != style else { return }
        styles[tool] = style
        defaults.set(try? JSONEncoder().encode(styles), forKey: Key.toolStyles)
    }

    // MARK: Save folder

    var saveFolderName: String? { saveFolderURL?.lastPathComponent }

    @discardableResult
    func setSaveFolder(_ url: URL) -> Bool {
        guard let bookmark = Self.makeBookmark(for: url) else { return false }
        defaults.set(bookmark, forKey: Key.folderBookmark)
        saveFolderURL = url
        return true
    }

    func clearSaveFolder() {
        defaults.removeObject(forKey: Key.folderBookmark)
        saveFolderURL = nil
    }

    func withSaveFolder<T>(_ body: (URL) throws -> T) rethrows -> T? {
        guard let folder = openSaveFolder() else { return nil }
        defer { if folder.scoped { folder.url.stopAccessingSecurityScopedResource() } }
        return try body(folder.url)
    }

    func withSaveFolder<T>(_ body: (URL) async throws -> T) async rethrows -> T? {
        guard let folder = openSaveFolder() else { return nil }
        defer { if folder.scoped { folder.url.stopAccessingSecurityScopedResource() } }
        return try await body(folder.url)
    }

    private func openSaveFolder() -> (url: URL, scoped: Bool)? {
        guard let resolved = resolveSaveFolder() else {
            if saveFolderURL != nil { saveFolderURL = nil }
            return nil
        }
        let scoped = resolved.url.startAccessingSecurityScopedResource()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            if scoped { resolved.url.stopAccessingSecurityScopedResource() }
            return nil
        }
        if resolved.stale, let fresh = Self.makeBookmark(for: resolved.url) {
            defaults.set(fresh, forKey: Key.folderBookmark)
        }
        return (resolved.url, scoped)
    }

    private func resolveSaveFolder() -> (url: URL, stale: Bool)? {
        guard let data = defaults.data(forKey: Key.folderBookmark) else { return nil }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], bookmarkDataIsStale: &stale) {
            return (url, stale)
        }
        if let url = try? URL(resolvingBookmarkData: data, options: [], bookmarkDataIsStale: &stale) {
            return (url, stale)
        }
        return nil
    }

    private static func makeBookmark(for url: URL) -> Data? {
        if let scoped = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            return scoped
        }
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func migrateLegacySaveFolder() {
        guard let path = defaults.string(forKey: Key.legacyFolderPath) else { return }
        defaults.removeObject(forKey: Key.legacyFolderPath)
        guard defaults.data(forKey: Key.folderBookmark) == nil else { return }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
           let bookmark = Self.makeBookmark(for: URL(fileURLWithPath: path, isDirectory: true)) {
            defaults.set(bookmark, forKey: Key.folderBookmark)
        }
    }

    // MARK: File names

    static func screenshotBaseName(at date: Date = Date(), prefix: String = "Screenshot") -> String {
        let safe = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let label = safe.isEmpty ? "Screenshot" : safe
        return "\(label)_\(timestamp(date))"
    }

    static func recordingBaseName(at date: Date = Date()) -> String {
        "Recording_\(timestamp(date))"
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    static func uniqueFileURL(
        in folder: URL,
        base: String,
        fileExtension: String = "png",
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        var candidate = folder.appendingPathComponent(base).appendingPathExtension(fileExtension)
        var suffix = 2
        while exists(candidate) {
            candidate = folder.appendingPathComponent("\(base)_\(suffix)").appendingPathExtension(fileExtension)
            suffix += 1
        }
        return candidate
    }

    /// Encodes an NSImage into the configured export format (PNG, JPEG, or TIFF).
    static func encodeImage(_ image: NSImage, format: ImageExportFormat, jpegQuality: Double = 0.9) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        switch format {
        case .png:
            return bitmap.representation(using: .png, properties: [:])
        case .jpeg:
            return bitmap.representation(using: .jpeg, properties: [.compressionFactor: NSNumber(value: jpegQuality)])
        case .tiff:
            return bitmap.representation(using: .tiff, properties: [:])
        }
    }
}
