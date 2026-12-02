//
//  SettingsView.swift
//  QuickShot
//

import AVFoundation
import AppKit
import Combine
import SwiftUI

/// Lets views open app windows that the menu bar controller owns.
enum AppCommands {
    @MainActor static var showWelcome: () -> Void = {}
    @MainActor static var openHistory: () -> Void = {}
    @MainActor static var clearHistory: () -> Void = {}
    @MainActor static var historySummary: () -> String = { "" }
}

final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()
    @Published var selectedTab: SettingsTab = .general
}

enum AppInfo {
    static let privacyPolicyURL = URL(string: "https://github.com/Wirenut33/quick-shot/blob/main/PRIVACY.md")
    static let supportURL = URL(string: "https://github.com/Wirenut33/quick-shot/issues")

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }
}

struct SettingsView: View {
    @ObservedObject private var navigation = SettingsNavigation.shared
    var showWelcome: () -> Void = { AppCommands.showWelcome() }

    var body: some View {
        TabView(selection: $navigation.selectedTab) {
            GeneralSettings(showWelcome: showWelcome)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            QuickAccessSettings()
                .tabItem { Label("Quick Access", systemImage: "rectangle.bottomthird.inset.filled") }
                .tag(SettingsTab.quickAccess)
            ScreenshotSettings()
                .tabItem { Label("Screenshots", systemImage: "camera.viewfinder") }
                .tag(SettingsTab.screenshots)
            AnnotateSettings()
                .tabItem { Label("Annotate", systemImage: "pencil.and.outline") }
                .tag(SettingsTab.annotate)
            RecordingSettings()
                .tabItem { Label("Recording", systemImage: "record.circle") }
                .tag(SettingsTab.recording)
            HistorySettings()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(SettingsTab.history)
            ShortcutSettings()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts)
            AboutSettings()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        .padding(.top, 8)
        .frame(width: 660, height: 560)
    }
}

private struct GeneralSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var launchAtLogin = LoginItemManager.shared.isEnabled
    @State private var loginProblem: String?
    let showWelcome: () -> Void

    var body: some View {
        Form {
            Section("After a capture") {
                Toggle("Show Quick Access Overlay", isOn: $settings.showQuickAccessOverlay)
                Toggle("Also copy to clipboard when overlay appears", isOn: $settings.autoCopyOnCapture)
                    .disabled(!settings.showQuickAccessOverlay)
                Toggle("Open Annotate editor directly (when overlay is off)", isOn: $settings.annotateMode)
                Text(settings.showQuickAccessOverlay
                     ? "A floating preview appears in the corner to copy, save, annotate, pin, share, or drag into any app."
                     : settings.annotateMode
                        ? "Each capture opens in Annotate for markup."
                        : "Captures go straight to the clipboard, or to Snapshot Collection while collecting.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Saving & Format") {
                LabeledContent("Save folder") {
                    HStack {
                        Text(settings.saveFolderName ?? "Ask each time")
                            .foregroundStyle(settings.saveFolderURL == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        Button("Choose…", action: chooseFolder)
                        if settings.saveFolderURL != nil {
                            Button("Reset") { settings.clearSaveFolder() }
                        }
                    }
                }
                Picker("Image format", selection: $settings.imageFormat) {
                    ForEach(ImageExportFormat.allCases) { Text($0.rawValue).tag($0) }
                }
                if settings.imageFormat == .jpeg {
                    LabeledContent("JPEG quality (\(Int((settings.jpegQuality * 100).rounded()))%)") {
                        Slider(value: $settings.jpegQuality, in: 0.4...1.0, step: 0.05)
                            .frame(width: 180)
                    }
                }
                TextField("Filename prefix", text: $settings.fileNamePrefix)
                Toggle("Copy the file path after saving", isOn: $settings.copyPathMode)
            }

            Section("Startup") {
                Toggle("Open QuickShot at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                if let loginProblem {
                    Text(loginProblem).font(.caption).foregroundStyle(.orange)
                }
                Button("Show Welcome Guide…", action: showWelcome)
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = LoginItemManager.shared.isEnabled }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where QuickShot saves screenshots"
        if let current = settings.saveFolderURL { panel.directoryURL = current }
        if panel.runModal() == .OK, let url = panel.url {
            settings.setSaveFolder(url)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItemManager.shared.setEnabled(enabled)
            loginProblem = LoginItemManager.shared.requiresApproval
                ? "Approve QuickShot in System Settings > General > Login Items."
                : nil
        } catch {
            loginProblem = error.localizedDescription
        }
        launchAtLogin = LoginItemManager.shared.isEnabled
    }
}

private struct QuickAccessSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Overlay Appearance") {
                Toggle("Enable Quick Access Overlay", isOn: $settings.showQuickAccessOverlay)
                Picker("Screen corner", selection: $settings.quickAccessCorner) {
                    ForEach(QuickAccessCorner.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Overlay size", selection: $settings.quickAccessSize) {
                    ForEach(QuickAccessSize.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Show file dimensions and size", isOn: $settings.quickAccessShowInfo)
                Toggle("Show on display under cursor", isOn: $settings.quickAccessFollowCursor)
            }

            Section("Behavior") {
                Picker("Auto-close after", selection: $settings.quickAccessAutoClose) {
                    Text("Never").tag(0)
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                }
                Text("Hovering over a card pauses auto-close. Swipe on the trackpad to dismiss, and use Restore Recently Closed Overlay to bring it back.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ScreenshotSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    private let languages = TextRecognizer.supportedLanguages()

    var body: some View {
        Form {
            Section("Capture Overlay") {
                Toggle("Freeze screen during area selection", isOn: $settings.freezeScreen)
                Toggle("Show crosshair", isOn: $settings.showCrosshair)
                Toggle("Show pixel magnifier & color readout", isOn: $settings.showMagnifier)
                Toggle("Include mouse cursor in screenshots", isOn: $settings.captureCursor)
                Toggle("Include pinned screenshots in captures", isOn: $settings.includePinnedInCaptures)
                Picker("Self-timer delay", selection: $settings.captureDelay) {
                    ForEach(TimedCapture.delays, id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }

            Section("Window Screenshots") {
                Picker("Window background", selection: $settings.windowBackgroundMode) {
                    ForEach(WindowBackgroundMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Include window drop shadow", isOn: $settings.windowCaptureShadow)
                if settings.windowBackgroundMode != .transparent {
                    LabeledContent("Padding (\(Int(settings.windowBackgroundPadding)) px)") {
                        Slider(value: $settings.windowBackgroundPadding, in: 0...160, step: 8)
                            .frame(width: 180)
                    }
                }
                if settings.windowBackgroundMode == .solidColor {
                    ColorPicker("Background color", selection: Binding(
                        get: { settings.windowBackgroundColor.swiftUIColor },
                        set: { settings.windowBackgroundColor = CodableColor(nsColor: NSColor($0)) }
                    ))
                }
                if settings.windowBackgroundMode == .customImage {
                    HStack {
                        Text(settings.windowBackgroundImagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "None chosen")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose Image…") { pickWindowBackgroundImage() }
                    }
                }
            }

            Section("Desktop Icons") {
                Toggle("Automatically hide desktop icons when capturing", isOn: $settings.hideDesktopIconsOnCapture)
                Toggle("Use solid color backdrop instead of wallpaper", isOn: $settings.useSolidDesktopBackdrop)
                if settings.useSolidDesktopBackdrop {
                    ColorPicker("Backdrop color", selection: Binding(
                        get: { settings.desktopOverlaySolidColor.swiftUIColor },
                        set: { settings.desktopOverlaySolidColor = CodableColor(nsColor: NSColor($0)) }
                    ))
                }
            }

            Section("Text Recognition (OCR)") {
                Picker("Language", selection: $settings.ocrLanguageCode) {
                    Text("Automatic (\(languages.count) languages)").tag(String?.none)
                    ForEach(languages, id: \.self) { code in
                        Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(Optional(code))
                    }
                }
                Toggle("Keep line breaks in copied text", isOn: $settings.ocrKeepLineBreaks)
            }
        }
        .formStyle(.grouped)
    }

    private func pickWindowBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            settings.windowBackgroundImagePath = url.path
        }
    }
}

private struct AnnotateSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Drawing & Privacy") {
                Toggle("Auto-smooth pencil strokes", isOn: $settings.autoSmoothPencil)
                Toggle("Smart text-size detection for Highlighter", isOn: $settings.smartHighlighter)
                Toggle("Apply randomization to Pixelate redactions", isOn: $settings.randomizePixelate)
                Text("Opaque Solid Redact remains the only redaction style guaranteed non-recoverable. Editable .quickshot project files retain unflattened source pixels.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Saved Color Palette") {
                if settings.customColors.isEmpty {
                    Text("Use the color picker or screen eyedropper inside Annotate to save favorite swatches.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 32))], spacing: 8) {
                        ForEach(settings.customColors, id: \.self) { color in
                            ZStack(alignment: .topTrailing) {
                                Circle()
                                    .fill(color.swiftUIColor)
                                    .frame(width: 24, height: 24)
                                    .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                                    .help(color.hexString)
                                    .onTapGesture { settings.removeCustomColor(color) }
                            }
                        }
                    }
                    Text("Click any saved swatch to remove it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct RecordingSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var microphones: [AVCaptureDevice] = []
    @State private var cameras: [AVCaptureDevice] = []

    var body: some View {
        Form {
            Section("Video & Quality") {
                Picker("Default export format", selection: $settings.videoFormat) {
                    ForEach(VideoFormat.allCases) { Text($0.title).tag($0) }
                }
                Picker("Frame rate", selection: $settings.recordingFrameRate) {
                    ForEach(RecordingOptions.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                }
                Picker("Resolution", selection: $settings.recordingResolution) {
                    ForEach(RecordingResolution.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Quality", selection: $settings.recordingQuality) {
                    ForEach(RecordingQuality.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Count down before recording", isOn: $settings.recordCountdown)
                Toggle("Hide desktop icons while recording", isOn: $settings.hideDesktopIconsOnRecord)
                #if !APPSTORE
                Toggle("Run Do Not Disturb Shortcut while recording", isOn: $settings.enableDNDOnRecord)
                if settings.enableDNDOnRecord {
                    TextField("Shortcuts name (optional Focus toggle)", text: $settings.dndShortcutName)
                }
                #endif
            }

            Section("Sound") {
                Toggle("Record the microphone", isOn: $settings.recordMicrophone)
                Picker("Microphone", selection: $settings.microphoneID) {
                    Text("System default").tag(String?.none)
                    ForEach(microphones, id: \.uniqueID) { Text($0.localizedName).tag(Optional($0.uniqueID)) }
                }
                .disabled(!settings.recordMicrophone)
                permissionNote(for: .audio, enabled: settings.recordMicrophone, name: "Microphone", pane: "Privacy_Microphone")
                Toggle("Record system audio", isOn: $settings.recordSystemAudio)
            }

            Section("Camera") {
                Toggle("Show the camera", isOn: $settings.recordCamera)
                Picker("Camera", selection: $settings.cameraID) {
                    Text("System default").tag(String?.none)
                    ForEach(cameras, id: \.uniqueID) { Text($0.localizedName).tag(Optional($0.uniqueID)) }
                }
                .disabled(!settings.recordCamera)
                Picker("Camera shape", selection: $settings.cameraShape) {
                    ForEach(CameraShape.allCases) { Text($0.rawValue).tag($0) }
                }
                .disabled(!settings.recordCamera)
                permissionNote(for: .video, enabled: settings.recordCamera, name: "Camera", pane: "Privacy_Camera")
            }

            Section("Cursor, Clicks & Keystrokes") {
                Toggle("Show cursor in recordings", isOn: $settings.recordShowCursor)
                Toggle("Studio Mode editable cursor (smooth & resize in Video Editor)", isOn: $settings.studioCursorCapture)
                    .disabled(!settings.recordShowCursor)
                Toggle("Highlight mouse clicks", isOn: $settings.recordShowsClicks)
                if settings.recordShowsClicks {
                    ColorPicker("Click highlight color", selection: Binding(
                        get: { settings.clickColor.swiftUIColor },
                        set: { settings.clickColor = CodableColor(nsColor: NSColor($0)) }
                    ))
                    Picker("Click style", selection: $settings.clickStyle) {
                        ForEach(ClickHighlightStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    LabeledContent("Click ring size (\(Int(settings.clickSize)) pt)") {
                        Slider(value: $settings.clickSize, in: 16...80, step: 4).frame(width: 160)
                    }
                    Toggle("Animate click ripples", isOn: $settings.clickAnimated)
                }
                Toggle("Show keystrokes on screen", isOn: $settings.recordKeystrokes)
                if settings.recordKeystrokes {
                    Picker("Position", selection: $settings.keystrokePosition) {
                        ForEach(KeystrokePosition.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Style", selection: $settings.keystrokeAppearance) {
                        ForEach(KeystrokeAppearance.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Keys shown", selection: $settings.keystrokeFilter) {
                        ForEach(KeystrokeFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    LabeledContent("Font size (\(Int(settings.keystrokeSize)) pt)") {
                        Slider(value: $settings.keystrokeSize, in: 14...36, step: 2).frame(width: 160)
                    }
                    if !CGPreflightListenEventAccess() {
                        HStack {
                            Text("Input Monitoring permission is needed to display keystrokes from other apps.")
                                .font(.caption).foregroundStyle(.orange)
                            Button("Allow…") { _ = CGRequestListenEventAccess() }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: loadDevices)
    }

    @ViewBuilder
    private func permissionNote(for mediaType: AVMediaType, enabled: Bool, name: String, pane: String) -> some View {
        let status = AVCaptureDevice.authorizationStatus(for: mediaType)
        if enabled, status == .denied || status == .restricted {
            HStack {
                Text("\(name) access is turned off for QuickShot.")
                    .font(.caption).foregroundStyle(.orange)
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func loadDevices() {
        microphones = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        ).devices
        cameras = CameraBubble.availableCameras()
    }
}

private struct HistorySettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var summary = ""

    var body: some View {
        Form {
            Section("Automatic Capture History") {
                Picker("Keep recent captures for", selection: $settings.historyRetentionDays) {
                    Text("Off (do not keep history)").tag(0)
                    Text("1 day").tag(1)
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("1 month (30 days)").tag(30)
                }
                Text("Captures are stored locally on your Mac only. When you redact an image in Annotate and save or copy it, QuickShot replaces the stored entry with the redacted version.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Storage") {
                if !summary.isEmpty {
                    Text(summary).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Open Capture History…") { AppCommands.openHistory() }
                    Button("Clear History", role: .destructive) {
                        AppCommands.clearHistory()
                        summary = AppCommands.historySummary()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { summary = AppCommands.historySummary() }
    }
}

struct ShortcutList: View {
    @Binding var shortcuts: [CaptureAction: Shortcut]
    var unavailable: Set<CaptureAction> = []
    var actions: [CaptureAction] = CaptureAction.allCases
    /// Plain rows for use outside a grouped form.
    var plain = false

    var body: some View {
        ForEach(actions) { action in
            if plain {
                HStack(alignment: .firstTextBaseline) {
                    label(for: action)
                    Spacer(minLength: 12)
                    recorder(for: action)
                }
            } else {
                LabeledContent {
                    recorder(for: action)
                } label: {
                    label(for: action)
                }
            }
        }
    }

    private func label(for action: CaptureAction) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(action.title)
            Text(action.detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func recorder(for action: CaptureAction) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            ShortcutRecorder(title: action.title, shortcut: shortcuts[action]) { shortcut in
                if let shortcut {
                    for (other, existing) in shortcuts where other != action && existing == shortcut {
                        shortcuts[other] = nil
                    }
                }
                shortcuts[action] = shortcut
            }
            if unavailable.contains(action), shortcuts[action] != nil {
                Text("Not available. Another app may be using it.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                ShortcutList(
                    shortcuts: Binding(
                        get: { settings.shortcuts },
                        set: { updated in
                            for action in CaptureAction.allCases where settings.shortcuts[action] != updated[action] {
                                settings.setShortcut(updated[action], for: action)
                            }
                        }
                    ),
                    unavailable: settings.unavailableShortcuts
                )
            } header: {
                Text("Global shortcuts")
            } footer: {
                Text("These work in any app. Click a shortcut, then press the keys you want.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Use Suggested Shortcuts") {
                    for action in CaptureAction.allCases {
                        if let suggested = action.suggestedShortcut { settings.setShortcut(suggested, for: action) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutSettings: View {
    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("QuickShot").font(.title3.bold())
                        Text("Version \(AppInfo.version) (\(AppInfo.build))").foregroundStyle(.secondary)
                    }
                }
            }
            Section("Privacy & Local Sharing") {
                Text("QuickShot collects nothing. Captures, recordings, history, and OCR stay on your Mac. Share captures locally via macOS Share Sheet, Drag & Drop, or any synced folder — no account or cloud upload.")
                    .fixedSize(horizontal: false, vertical: true)
                if let url = AppInfo.privacyPolicyURL {
                    Link("Privacy Policy", destination: url)
                }
                if let url = AppInfo.supportURL {
                    Link("Support", destination: url)
                }
            }
            Section("Automation (URL Scheme API)") {
                Text("Trigger captures from scripts, Raycast, or Shortcuts using quickshot:// commands (e.g. quickshot://all-in-one, quickshot://capture-area?action=annotate, quickshot://scrolling-capture, quickshot://open-history).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if !APPSTORE
            Section("Updates") {
                AutomaticUpdatesToggle()
                CheckForUpdatesButton()
            }
            #endif
        }
        .formStyle(.grouped)
    }
}
