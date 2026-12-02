//
//  StatusBarController.swift
//  QuickShot
//

import AVFoundation
import AppKit
import Combine
import ImageIO
import ScreenCaptureKit
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    var canInstallUpdate: Bool {
        !isCapturing && annotationWindows.isEmpty && NSApp.modalWindow == nil && !isMenuOpen
            && welcomeWindow?.window?.isVisible != true
            && recordingController.isIdle && videoEditors.isEmpty
    }

    private let statusItem: NSStatusItem
    private let settings = AppSettings.shared
    private let screenshotManager = ScreenshotManager()
    private let collection = SnapshotCollection()
    private let history = CaptureHistoryStore()
    private let urlThrottler = URLSchemeThrottler()
    private let loginItemManager = LoginItemManager.shared
    private var collectionWindow: SnapshotCollectionWindowController?
    private var historyWindow: CaptureHistoryWindowController?
    private var settingsWindow: HostedWindowController?
    private var welcomeWindow: HostedWindowController?
    private var annotationWindows: [AnnotationWindowController] = []
    private var videoEditors: [VideoEditorWindowController] = []
    private lazy var recordingController = RecordingController(settings: settings)
    private var recordingTimer: Timer?
    private var isCapturing = false
    /// Set from the moment a recording is requested until its start finishes, so a
    /// capture cannot slip in before the recorder leaves its idle state.
    private var isStartingRecording = false
    private var isMenuOpen = false
    private var isRecordingShortcut = false
    private var iconReset: DispatchWorkItem?
    /// The menu is detached while recording, so a click on the icon can stop.
    private var savedMenu: NSMenu?
    private var observers: Set<AnyCancellable> = []

    private var captureItems: [CaptureAction: NSMenuItem] = [:]
    private var timedCaptureItem: NSMenuItem!
    private var timedCaptureItems: [CaptureAction: NSMenuItem] = [:]
    private var delayItems: [NSMenuItem] = []
    /// Counts down a timed capture in the menu bar. Nil when none is waiting.
    private var countdownTask: Task<Void, Never>?
    private var collectionToggle: NSMenuItem!
    private var collectionItem: NSMenuItem!
    private var copyCollectionItem: NSMenuItem!
    private var annotationToggle: NSMenuItem!
    private var microphoneToggle: NSMenuItem!
    private var systemAudioToggle: NSMenuItem!
    private var cameraToggle: NSMenuItem!
    private var permissionItem: NSMenuItem!
    #if !APPSTORE
    private var updateItem: NSMenuItem!
    #endif

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        setStatusIcon(symbolName: "camera.viewfinder", description: "QuickShot")
        statusItem.menu = createMenuIfNeeded()
        collection.onChange = { [weak self] in self?.refreshMenuState() }
        history.onChange = { [weak self] in self?.refreshMenuState() }
        history.pruneExpired(retentionDays: settings.historyRetentionDays)
        AppCommands.showWelcome = { [weak self] in self?.showWelcome() }
        AppCommands.openHistory = { [weak self] in self?.showHistory() }
        AppCommands.clearHistory = { [weak self] in self?.history.clearAll() }
        AppCommands.historySummary = { [weak self] in
            guard let self else { return "" }
            return "\(self.history.items.count) items · \(ByteCountFormatter.string(fromByteCount: self.history.totalStorageBytes, countStyle: .file))"
        }
        recordingController.onStateChange = { [weak self] in self?.recordingStateChanged() }
        recordingController.onInterrupted = { [weak self] in self?.stopRecording() }
        RecordingController.removeLeftovers()

        // Published values change after these fire, so read them on the next turn.
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshMenuState() }
            .store(in: &observers)
        settings.$shortcuts.combineLatest(settings.$shortcutsConfirmed)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyShortcuts() }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: .shortcutRecordingChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.isRecordingShortcut = (note.object as? Bool) == true
                self?.applyShortcuts()
            }
            .store(in: &observers)
        applyShortcuts()
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        refreshMenuState()
    }

    func menuDidClose(_ menu: NSMenu) { isMenuOpen = false }

    // MARK: Menu

    private func createMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let selectors: [CaptureAction: Selector] = [
            .fullScreen: #selector(captureFullScreen),
            .selection: #selector(captureSelection),
            .window: #selector(captureWindow),
            .text: #selector(captureText),
            .recordScreen: #selector(recordScreen),
            .recordSelection: #selector(recordSelection)
        ]
        for action in CaptureAction.allCases {
            guard let selector = selectors[action] else { continue }
            if action == .recordScreen { menu.addItem(.separator()) }
            let item = menuItem(title: action.title, action: selector)
            captureItems[action] = item
            menu.addItem(item)
            if action == .text { menu.addItem(createTimedCaptureItem()) }
        }
        microphoneToggle = menuItem(title: "Microphone", action: #selector(toggleMicrophone))
        systemAudioToggle = menuItem(title: "System Audio", action: #selector(toggleSystemAudio))
        cameraToggle = menuItem(title: "Camera", action: #selector(toggleCamera))
        for item in [microphoneToggle!, systemAudioToggle!, cameraToggle!] {
            item.indentationLevel = 1
            menu.addItem(item)
        }

        menu.addItem(.separator())
        collectionToggle = menuItem(title: "Collect Snapshots", action: #selector(toggleCollection))
        menu.addItem(collectionToggle)
        collectionItem = menuItem(title: "Snapshot Collection…", action: #selector(showCollection))
        menu.addItem(collectionItem)
        copyCollectionItem = menuItem(title: "Copy All Snapshots", action: #selector(copyCollection))
        menu.addItem(copyCollectionItem)

        menu.addItem(.separator())
        annotationToggle = menuItem(title: "Annotate Before Copying", action: #selector(toggleAnnotationMode))
        menu.addItem(annotationToggle)

        menu.addItem(.separator())
        permissionItem = menuItem(title: "Allow Screen Recording…", action: #selector(openScreenRecordingSettings))
        menu.addItem(permissionItem)
        menu.addItem(menuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ","))
        #if !APPSTORE
        updateItem = menuItem(title: "Check for Updates…", action: #selector(checkForUpdates))
        menu.addItem(updateItem)
        #endif

        menu.addItem(.separator())
        menu.addItem(menuItem(title: "Quit QuickShot", action: #selector(quitApp), keyEquivalent: "q"))

        refreshMenuState()
        return menu
    }

    /// Clicking QuickShot closes any menu open in another app, so these wait a few
    /// seconds before freezing the screen, which leaves time to open it again.
    private func createTimedCaptureItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let selectors: [CaptureAction: Selector] = [
            .selection: #selector(timedCaptureSelection),
            .fullScreen: #selector(timedCaptureFullScreen)
        ]
        for action in TimedCapture.actions {
            guard let selector = selectors[action] else { continue }
            let item = menuItem(title: TimedCapture.title(for: action, delay: settings.captureDelay), action: selector)
            timedCaptureItems[action] = item
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let header = NSMenuItem(title: "Delay", action: nil, keyEquivalent: "")
        header.isEnabled = false
        submenu.addItem(header)
        delayItems = TimedCapture.delays.map { seconds in
            let item = menuItem(title: "\(seconds) Seconds", action: #selector(chooseCaptureDelay(_:)))
            item.tag = seconds
            item.indentationLevel = 1
            submenu.addItem(item)
            return item
        }
        let item = NSMenuItem(title: "Timed Capture", action: nil, keyEquivalent: "")
        item.submenu = submenu
        timedCaptureItem = item
        return item
    }

    private func menuItem(title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    private func refreshMenuState() {
        #if !APPSTORE
        updateItem?.isEnabled = AppUpdater.shared.canCheckForUpdates
        #endif
        for (action, item) in captureItems {
            item.isEnabled = !isCapturing && recordingController.isIdle
            // Show the global shortcut once it is active; otherwise leave the item bare.
            if settings.shortcutsConfirmed, let shortcut = settings.shortcut(for: action),
               !settings.unavailableShortcuts.contains(action), let key = shortcut.menuKeyEquivalent {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = shortcut.modifierFlags
            } else {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
        }
        timedCaptureItem?.isEnabled = !isCapturing && recordingController.isIdle
        for (action, item) in timedCaptureItems {
            item.title = TimedCapture.title(for: action, delay: settings.captureDelay)
        }
        for item in delayItems {
            item.state = item.tag == settings.captureDelay ? .on : .off
        }
        collectionToggle?.state = settings.collectMode ? .on : .off
        collectionItem?.title = "Snapshot Collection (\(collection.snapshots.count))…"
        copyCollectionItem?.isEnabled = !collection.snapshots.isEmpty
        // A recording or a timed capture shows its own time in the title.
        if recordingController.isIdle, countdownTask == nil {
            statusItem.button?.title = settings.collectMode ? " \(collection.snapshots.count)" : ""
        }
        annotationToggle?.state = settings.annotateMode ? .on : .off
        microphoneToggle?.state = settings.recordMicrophone ? .on : .off
        systemAudioToggle?.state = settings.recordSystemAudio ? .on : .off
        cameraToggle?.state = settings.recordCamera ? .on : .off
        permissionItem?.isHidden = screenshotManager.hasScreenRecordingPermission()
    }

    // MARK: Shortcuts

    /// Global shortcuts become active only after the user has chosen them, in the welcome
    /// guide or in Settings, and they pause while a recorder is listening.
    private func applyShortcuts() {
        HotKeyCenter.shared.unregisterAll()
        var unavailable: Set<CaptureAction> = []
        if settings.shortcutsConfirmed, !isRecordingShortcut {
            for (action, shortcut) in settings.shortcuts {
                let registered = HotKeyCenter.shared.register(id: action.hotKeyID, shortcut: shortcut) { [weak self] in
                    self?.capture(action, afterMenu: false)
                }
                if !registered { unavailable.insert(action) }
            }
        }
        if settings.unavailableShortcuts != unavailable, !isRecordingShortcut {
            settings.unavailableShortcuts = unavailable
        }
        refreshMenuState()
    }

    // MARK: Windows

    func showWelcomeIfNeeded() {
        if !settings.welcomeCompleted { showWelcome() }
    }

    @objc func showWelcome() {
        if welcomeWindow == nil {
            let controller = HostedWindowController(
                title: "Welcome to QuickShot",
                content: WelcomeView { [weak self] in self?.welcomeWindow?.close() }
            )
            controller.onClose = { [weak self] in self?.welcomeWindow = nil }
            welcomeWindow = controller
        }
        welcomeWindow?.present()
    }

    @objc private func showSettings() {
        openSettings(tab: nil)
    }

    func openSettings(tab: SettingsTab?) {
        if let tab { SettingsNavigation.shared.selectedTab = tab }
        if settingsWindow == nil {
            settingsWindow = HostedWindowController(
                title: "QuickShot Settings",
                content: SettingsView()
            )
        }
        settingsWindow?.present()
    }

    @objc func showHistory() {
        if historyWindow == nil {
            historyWindow = CaptureHistoryWindowController(
                store: history,
                actions: CaptureHistoryActions(
                    restoreOverlay: { [weak self] item in self?.restoreHistoryItem(item) },
                    openEditor: { [weak self] item in self?.openHistoryItemInEditor(item) },
                    pin: { [weak self] item in self?.pinHistoryItem(item) },
                    copy: { [weak self] item in self?.copyHistoryItem(item) },
                    saveAs: { [weak self] item in self?.saveHistoryItemAs(item) },
                    share: { [weak self] item, view in self?.shareHistoryItem(item, from: view) }
                )
            )
        }
        historyWindow?.present()
    }

    private func restoreHistoryItem(_ item: HistoryItem) {
        openHistoryItemInEditor(item)
    }

    private func openHistoryItemInEditor(_ item: HistoryItem) {
        let url = history.fileURL(for: item)
        if item.kind == .screenshot, let image = NSImage(contentsOf: url) {
            openEditor(for: image)
        } else if item.kind == .recording || item.kind == .gif {
            openVideoEditor(for: url)
        }
    }

    private func pinHistoryItem(_ item: HistoryItem) {
        openHistoryItemInEditor(item)
    }

    private func copyHistoryItem(_ item: HistoryItem) {
        let url = history.fileURL(for: item)
        if item.kind == .screenshot, let image = NSImage(contentsOf: url) {
            if screenshotManager.copyToClipboard(image) { confirm("Copied from history") }
        } else {
            let pbItem = NSPasteboardItem()
            pbItem.setString(url.absoluteString, forType: .fileURL)
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.writeObjects([pbItem]) { confirm("Copied file from history") }
        }
    }

    private func saveHistoryItemAs(_ item: HistoryItem) {
        let source = history.fileURL(for: item)
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = item.fileName
        panel.directoryURL = settings.saveFolderURL
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: source, to: dest)) != nil {
                confirm("Saved \(dest.lastPathComponent)", symbol: "square.and.arrow.down.fill")
            }
        }
    }

    private func shareHistoryItem(_ item: HistoryItem, from view: NSView?) {
        let url = history.fileURL(for: item)
        guard let targetView = view ?? historyWindow?.window?.contentView else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: targetView.bounds, of: targetView, preferredEdge: .minY)
    }

    func handleIncomingURL(_ url: URL) {
        if url.isFileURL, url.pathExtension.lowercased() == "quickshot" {
            // Project opening wired in Pillar 3.
            return
        }
        guard urlThrottler.shouldAccept() else { return }
        switch URLSchemeParser.parse(url) {
        case .failure(let error):
            HUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        case .success(let command):
            executeURLCommand(command)
        }
    }

    private func executeURLCommand(_ command: URLSchemeCommand) {
        switch command {
        case .openSettings(let tab):
            openSettings(tab: tab)
        case .openHistory:
            showHistory()
        case .openFromClipboard:
            if let image = NSImage(pasteboard: .general) {
                openEditor(for: image)
            } else {
                HUD.show("No image on clipboard", symbol: "doc.on.clipboard")
            }
        case .openAnnotate(let fileURL):
            if let fileURL, let image = NSImage(contentsOf: fileURL) {
                openEditor(for: image)
            } else {
                openAnnotateFilePicker()
            }
        case .captureFullscreen:
            capture(.fullScreen, afterMenu: false)
        case .captureArea:
            capture(.selection, afterMenu: false)
        case .captureWindow:
            capture(.window, afterMenu: false)
        case .captureText(let fileURL, _, _, let keepLineBreaks):
            if let fileURL {
                let options = OCROptions(languageCode: settings.ocrLanguageCode, keepLineBreaks: keepLineBreaks ?? settings.ocrKeepLineBreaks)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let text = try? await TextRecognizer.recognizeFile(at: fileURL, options: options), !text.isEmpty {
                        _ = self.screenshotManager.copyToClipboard(text)
                        self.confirm("Copied text: \(Self.preview(of: text))", symbol: "text.viewfinder")
                    } else {
                        HUD.show("No text found", symbol: "text.magnifyingglass")
                    }
                }
            } else {
                capture(.text, afterMenu: false)
            }
        case .selfTimer(_, _, let seconds, _, _):
            if let seconds { settings.captureDelay = TimedCapture.delays.contains(seconds) ? seconds : settings.captureDelay }
            startTimedCapture(.selection)
        case .recordScreen:
            capture(.recordScreen, afterMenu: false)
        default:
            // Remaining actions wired in Pillars 1-3.
            break
        }
    }

    private func openAnnotateFilePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) {
            openEditor(for: image)
        }
    }

    @objc private func showCollection() {
        if collectionWindow == nil {
            collectionWindow = SnapshotCollectionWindowController(collection: collection) { [weak self] image in
                self?.openEditor(for: image)
            }
        }
        collectionWindow?.present()
    }

    private func openEditor(for image: NSImage) {
        let controller = AnnotationWindowController(image: image, settings: settings, collection: collection)
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.annotationWindows.removeAll { $0 === controller }
        }
        annotationWindows.append(controller)
        controller.present()
    }

    // MARK: Menu actions

    #if !APPSTORE
    @objc private func checkForUpdates() { AppUpdater.shared.checkForUpdates() }
    #endif

    @objc private func toggleCollection() {
        settings.collectMode.toggle()
        refreshMenuState()
    }

    @objc private func copyCollection() {
        if collection.copy(collection.snapshots) {
            confirm("Copied \(collection.snapshots.count) snapshots")
        } else {
            showAlert(title: "Copy Failed", message: collection.message)
        }
    }

    @objc private func toggleAnnotationMode() {
        settings.annotateMode.toggle()
        refreshMenuState()
    }

    @objc private func captureFullScreen() { capture(.fullScreen, afterMenu: true) }
    @objc private func captureSelection() { capture(.selection, afterMenu: true) }
    @objc private func captureWindow() { capture(.window, afterMenu: true) }
    @objc private func captureText() { capture(.text, afterMenu: true) }
    @objc private func recordScreen() { capture(.recordScreen, afterMenu: true) }
    @objc private func recordSelection() { capture(.recordSelection, afterMenu: true) }

    @objc private func timedCaptureSelection() { startTimedCapture(.selection) }
    @objc private func timedCaptureFullScreen() { startTimedCapture(.fullScreen) }
    @objc private func chooseCaptureDelay(_ sender: NSMenuItem) { settings.captureDelay = sender.tag }

    @objc private func toggleMicrophone() { settings.recordMicrophone.toggle() }
    @objc private func toggleSystemAudio() { settings.recordSystemAudio.toggle() }
    @objc private func toggleCamera() { settings.recordCamera.toggle() }

    // MARK: Recording

    /// A recording shortcut starts a recording, and pressing it again stops it.
    private func toggleRecording(_ action: CaptureAction, afterMenu: Bool) {
        switch recordingController.state {
        case .recording:
            stopRecording()
        case .preparing, .countingDown:
            recordingController.cancel()
        case .finishing:
            return
        case .idle:
            guard !isCapturing, !isStartingRecording else { return }
            isStartingRecording = true
            collectionWindow?.window?.orderOut(nil)
            HUD.dismiss()
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isStartingRecording = false }
                do {
                    // Let the menu finish closing so it is not in the first frame.
                    try await self.recordingController.start(action, after: afterMenu ? 0.25 : 0)
                } catch {
                    self.handleRecordingError(error)
                }
            }
        }
    }

    private func stopRecording() {
        guard recordingController.isRecording else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let url = try await self.recordingController.stop()
                self.openVideoEditor(for: url)
            } catch {
                self.handleRecordingError(error)
            }
        }
    }

    /// While recording, the menu bar icon becomes a stop button with the elapsed time.
    /// One click stops; before recording begins, a click cancels.
    private func recordingStateChanged() {
        recordingTimer?.invalidate()
        recordingTimer = nil
        guard let button = statusItem.button else { return }
        switch recordingController.state {
        case .idle:
            statusItem.menu = createMenuIfNeeded()
            button.action = nil
            button.target = nil
            button.title = ""
            setStatusIcon(symbolName: "camera.viewfinder", description: "QuickShot")
            button.toolTip = nil
            refreshMenuState()
        case .preparing, .countingDown, .recording, .finishing:
            iconReset?.cancel()
            statusItem.menu = nil
            button.target = self
            button.action = #selector(statusItemClickedWhileRecording)
            let configuration = NSImage.SymbolConfiguration(paletteColors: [.white, .systemRed])
            button.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")?
                .withSymbolConfiguration(configuration)
            button.image?.size = NSSize(width: 18, height: 18)
            button.image?.isTemplate = false
            button.toolTip = recordingController.isRecording ? "Stop recording" : "Cancel recording"
            updateRecordingTitle()
            if recordingController.isRecording {
                let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateRecordingTitle() }
                }
                RunLoop.main.add(timer, forMode: .common)
                recordingTimer = timer
            }
        }
    }

    private func updateRecordingTitle() {
        statusItem.button?.title = recordingController.isRecording
            ? " " + RecordingGeometry.timecode(recordingController.elapsed)
            : ""
    }

    @objc private func statusItemClickedWhileRecording() {
        switch recordingController.state {
        case .recording: stopRecording()
        case .preparing, .countingDown: recordingController.cancel()
        case .idle, .finishing: break
        }
    }

    private func createMenuIfNeeded() -> NSMenu {
        if let menu = savedMenu { return menu }
        let menu = createMenu()
        menu.delegate = self
        savedMenu = menu
        return menu
    }

    private func handleRecordingError(_ error: Error) {
        switch error {
        case ScreenshotError.cancelled:
            return
        case ScreenshotError.permissionRequired:
            showScreenRecordingFailure()
        case RecordingError.microphoneDenied:
            showPrivacyAlert(title: "Microphone Access Needed", message: error.localizedDescription, pane: "Privacy_Microphone")
        case RecordingError.cameraDenied:
            showPrivacyAlert(title: "Camera Access Needed", message: error.localizedDescription, pane: "Privacy_Camera")
        default:
            showAlert(title: "Recording Failed", message: error.localizedDescription)
        }
    }

    private func showPrivacyAlert(title: String, message: String, pane: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Quitting skips each window's own close check, so a recording in progress and
    /// unsaved recordings are offered here instead: discard them and quit, or keep working.
    func shouldTerminate() -> NSApplication.TerminateReply {
        // A copy or save in progress is never cut off, even for a recording already saved once.
        if videoEditors.contains(where: \.isBusy) {
            let alert = NSAlert()
            alert.messageText = "QuickShot is still saving a recording."
            alert.informativeText = "Quit again when the copy or save has finished."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return .terminateCancel
        }
        let recording = !recordingController.isIdle
        let unsaved = videoEditors.filter(\.hasUnsavedRecording)
        guard recording || !unsaved.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch (recording, unsaved.count) {
        case (true, 0):
            alert.messageText = "Quit and discard the recording in progress?"
            alert.informativeText = "QuickShot is recording. Stop the recording first to keep it."
        case (true, let count):
            alert.messageText = "Quit and discard the recording in progress and \(count) unsaved recording\(count == 1 ? "" : "s")?"
            alert.informativeText = "Stop the recording and copy or save the others first to keep them."
        case (false, 1):
            alert.messageText = "Quit and discard a recording?"
            alert.informativeText = "A recording has not been copied or saved."
        case (false, let count):
            alert.messageText = "Quit and discard \(count) recordings?"
            alert.informativeText = "These recordings have not been copied or saved."
        }
        alert.addButton(withTitle: "Discard and Quit")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        if recording { recordingController.abandon() }
        unsaved.forEach { $0.discardAndClose() }
        return .terminateNow
    }

    private func openVideoEditor(for url: URL) {
        let controller = VideoEditorWindowController(recording: url, settings: settings)
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.videoEditors.removeAll { $0 === controller }
        }
        videoEditors.append(controller)
        controller.present()
    }

    // MARK: Capture

    private func capture(_ action: CaptureAction, afterMenu: Bool) {
        if action.isRecording {
            toggleRecording(action, afterMenu: afterMenu)
            return
        }
        guard beginCapture() else { return }
        Task { @MainActor [weak self] in
            // Let the menu finish closing so it is not part of the frozen frame.
            if afterMenu { try? await Task.sleep(nanoseconds: 250_000_000) }
            await self?.runCapture(action)
        }
    }

    /// A shortcut pressed twice, or pressed while the menu item is also firing, must
    /// start only one capture. Screenshots wait until a recording has ended.
    private func beginCapture() -> Bool {
        guard !isCapturing, !isStartingRecording, recordingController.isIdle else { return false }
        isCapturing = true
        refreshMenuState()
        collectionWindow?.window?.orderOut(nil)
        HUD.dismiss()
        return true
    }

    private func runCapture(_ action: CaptureAction) async {
        let result: Result<CaptureOutput, Error>
        do {
            result = .success(try await screenshotManager.capture(action))
        } catch {
            result = .failure(error)
        }
        isCapturing = false
        refreshMenuState()
        handle(result)
    }

    // MARK: Timed capture

    /// Counts down in the menu bar, then freezes the screen as it is, open menus and all.
    /// A click on the icon during the countdown cancels; it never opens QuickShot's menu,
    /// which would close the menu the user is waiting to capture.
    private func startTimedCapture(_ action: CaptureAction) {
        guard beginCapture() else { return }
        let delay = settings.captureDelay
        iconReset?.cancel()
        statusItem.menu = nil
        statusItem.button?.target = self
        statusItem.button?.action = #selector(cancelTimedCapture)
        setStatusIcon(symbolName: "timer", description: "Timed capture")
        statusItem.button?.toolTip = "Cancel timed capture"
        countdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: delay, to: 0, by: -1) {
                self?.statusItem.button?.title = " \(remaining)"
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.countdownTask = nil
            self.endCountdown()
            // Let the menu bar redraw its usual icon before the screen freezes.
            try? await Task.sleep(nanoseconds: 100_000_000)
            await self.runCapture(action)
        }
    }

    @objc private func cancelTimedCapture() {
        guard let countdownTask else { return }
        countdownTask.cancel()
        self.countdownTask = nil
        isCapturing = false
        endCountdown()
    }

    private func endCountdown() {
        // A recording owns the menu bar button while it runs; leave its stop control alone.
        guard recordingController.isIdle else {
            recordingStateChanged()
            return
        }
        statusItem.menu = createMenuIfNeeded()
        statusItem.button?.action = nil
        statusItem.button?.target = nil
        statusItem.button?.toolTip = nil
        setStatusIcon(symbolName: "camera.viewfinder", description: "QuickShot")
        // Restores the collection count in place of the countdown.
        refreshMenuState()
    }

    private func handle(_ result: Result<CaptureOutput, Error>) {
        switch result {
        case .success(.image(let image)):
            // An enabled annotation preference also applies while collecting.
            if settings.annotateMode {
                openEditor(for: image)
            } else if settings.collectMode {
                if collection.add(image) {
                    confirm("Added to collection (\(collection.snapshots.count))", symbol: "photo.stack")
                } else {
                    showAlert(title: "Save Failed", message: collection.message)
                }
            } else if screenshotManager.copyToClipboard(image) {
                confirm("Copied to clipboard")
            } else {
                showAlert(title: "Copy Failed", message: "QuickShot captured the screen but could not copy the image.")
            }
        case .success(.text(let text)):
            // An empty result must not look like a successful copy; the clipboard is untouched.
            if text.isEmpty {
                HUD.show("No text found", symbol: "text.magnifyingglass")
            } else if screenshotManager.copyToClipboard(text) {
                confirm("Copied text: \(Self.preview(of: text))", symbol: "text.viewfinder")
            } else {
                showAlert(title: "Copy Failed", message: "QuickShot read the text but could not copy it.")
            }
        case .failure(ScreenshotError.cancelled):
            return
        case .failure(ScreenshotError.permissionRequired):
            showScreenRecordingFailure()
        case .failure(let error):
            showAlert(title: "Capture Failed", message: error.localizedDescription)
        }
    }

    static func preview(of text: String, limit: Int = 36) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    private func showScreenRecordingFailure() {
        // The first capture makes macOS show its own permission prompt. A modal alert
        // here would cover it, so the failure is shown without taking focus.
        flashStatusIcon(symbolName: "exclamationmark.triangle.fill", description: "Screen Recording access blocked",
                        toolTip: "Allow QuickShot in Screen Recording settings, then reopen QuickShot.", duration: 8)
        HUD.show("Screen Recording access is needed", symbol: "exclamationmark.triangle.fill")
        if !settings.welcomeCompleted { showWelcome() }
    }

    private func confirm(_ message: String, symbol: String = "checkmark.circle.fill") {
        flashStatusIcon(symbolName: "checkmark.circle.fill", description: message, toolTip: message, duration: 1.2)
        HUD.show(message, symbol: symbol)
    }

    private func flashStatusIcon(symbolName: String, description: String, toolTip: String, duration: TimeInterval) {
        iconReset?.cancel()
        setStatusIcon(symbolName: symbolName, description: description)
        statusItem.button?.toolTip = toolTip
        let reset = DispatchWorkItem { [weak self] in
            guard self?.recordingController.isIdle == true else { return }
            self?.setStatusIcon(symbolName: "camera.viewfinder", description: "QuickShot")
            self?.statusItem.button?.toolTip = nil
        }
        iconReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: reset)
    }

    private func setStatusIcon(symbolName: String, description: String) {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
        button.image?.size = NSSize(width: 18, height: 18)
        button.image?.isTemplate = true
    }

    @objc private func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: Diagnostics

    #if !APPSTORE
    // Explicit diagnostic launch only: exercise actual capture, durable storage, and
    // multi-item pasteboard serialization without replacing the user's clipboard.
    func testCollectionCapture() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot-Capture-Test-\(UUID().uuidString)")
        let testCollection = SnapshotCollection(directory: folder)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var report = "FAIL: capture"
            do {
                guard case .image(let image) = try await self.screenshotManager.capture(.fullScreen) else {
                    throw ScreenshotError.invalidImage
                }
                let board = NSPasteboard.withUniqueName()
                let saved = testCollection.add(image) && testCollection.add(image)
                let restored = SnapshotCollection(directory: folder)
                let copied = restored.copy(restored.snapshots, to: board)
                report = saved && copied && board.pasteboardItems?.count == 2
                    ? "PASS: real capture, two saved snapshots, reload, two clipboard attachments"
                    : "FAIL: collection or clipboard"
                board.releaseGlobally()
                self.collectionWindow = SnapshotCollectionWindowController(collection: testCollection) { [weak self] image in
                    self?.openEditor(for: image)
                }
                self.collectionWindow?.present()
            } catch {
                report = "FAIL: \(error.localizedDescription)"
            }
            try? report.write(
                to: FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot-collection-test.txt"),
                atomically: true, encoding: .utf8
            )
        }
    }

    /// Records the whole display and then a region through the real recorder, checks each
    /// movie's length and pixel size, exports a GIF and a trimmed movie, writes a report
    /// and opens the editor on the region recording.
    func runRecordingSelfTest() {
        Task { @MainActor in
            var lines: [String] = []
            var lastRecording: URL?
            do {
                guard CGPreflightScreenCaptureAccess() else {
                    throw ScreenshotError.captureFailed("SKIP: Screen Recording is not granted to this build")
                }
                let content = try await CaptureEngine.shareableContent()
                guard let display = CaptureEngine.display(underPointerIn: content) else { throw ScreenshotError.noDisplay }
                let scale = CGFloat(SCContentFilter(display: display, excludingWindows: []).pointPixelScale)
                try FileManager.default.createDirectory(at: RecordingController.recordingsFolder, withIntermediateDirectories: true)
                for (label, rect) in [("display", nil), ("region", CGRect(x: 120, y: 120, width: 401, height: 301))] as [(String, CGRect?)] {
                    let url = RecordingController.recordingsFolder.appendingPathComponent("SelfTest-\(label)-\(UUID().uuidString).mov")
                    let recorder = ScreenRecorder(outputURL: url)
                    try await recorder.start(RecordingRequest(
                        display: display, sourceRect: rect, systemAudio: true,
                        microphone: false, microphoneID: nil, showsClicks: true
                    ))
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    let movie = try await recorder.stop()
                    let asset = AVURLAsset(url: movie)
                    let seconds = try await asset.load(.duration).seconds
                    let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? .zero
                    let expected = RecordingGeometry.pixelSize(points: rect?.size ?? display.frame.size, scale: scale)
                    let sizeOK = Int(size.width) == expected.width && Int(size.height) == expected.height
                    let lengthOK = seconds > 1.2 && seconds < 3.5
                    lines.append("\(sizeOK && lengthOK ? "PASS" : "FAIL"): \(label) recorded \(Int(size.width))x\(Int(size.height)) (expected \(expected.width)x\(expected.height)) for \(String(format: "%.2f", seconds))s")

                    let gif = movie.deletingPathExtension().appendingPathExtension("gif")
                    try await VideoExporter.exportGIF(from: movie, start: 0.2, end: 1.2, frameRate: 10, maxWidth: 320, to: gif)
                    let gifFrames = CGImageSourceCreateWithURL(gif as CFURL, nil).map(CGImageSourceGetCount) ?? 0
                    lines.append("\(gifFrames > 0 ? "PASS" : "FAIL"): \(label) GIF has \(gifFrames) frames")
                    let trimmed = movie.deletingPathExtension().appendingPathExtension("trim.mov")
                    try await VideoExporter.exportMovie(from: movie, edit: VideoEdit(start: 0.5, end: 1.5, includesAudio: true), to: trimmed)
                    let trimmedSeconds = try await AVURLAsset(url: trimmed).load(.duration).seconds
                    lines.append("\(abs(trimmedSeconds - 1) < 0.2 ? "PASS" : "FAIL"): \(label) trimmed movie lasts \(String(format: "%.2f", trimmedSeconds))s")
                    try? FileManager.default.removeItem(at: gif)
                    try? FileManager.default.removeItem(at: trimmed)
                    if let lastRecording { try? FileManager.default.removeItem(at: lastRecording) }
                    lastRecording = movie
                }
            } catch {
                let detail = error.localizedDescription
                lines.append(detail.hasPrefix("SKIP") ? detail : "FAIL: \(detail)")
            }
            try? lines.joined(separator: "\n").write(
                to: FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot-recording-self-test.txt"),
                atomically: true, encoding: .utf8
            )
            if let lastRecording { self.openVideoEditor(for: lastRecording) }
        }
    }

    func captureForTesting(_ action: CaptureAction) {
        capture(action, afterMenu: false)
    }

    func openEditorForTesting() {
        let size = NSSize(width: 1_000, height: 620)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.18, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        let title = "QuickShot annotation smoke test" as NSString
        title.draw(
            at: CGPoint(x: 70, y: 310),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 44, weight: .bold),
                .foregroundColor: NSColor.white
            ]
        )
        image.unlockFocus()
        openEditor(for: image)
    }
    #endif

    #if DEBUG
    func showSettingsForTesting() { showSettings() }

    /// Development builds only: captures every display through the real engine, checks
    /// that each frame's pixel size matches its display, and writes a report.
    func runCaptureSelfTest() {
        Task { @MainActor in
            var lines: [String] = []
            do {
                // Asking ScreenCaptureKit without permission would raise the system prompt.
                guard CGPreflightScreenCaptureAccess() else {
                    throw ScreenshotError.captureFailed("SKIP: Screen Recording is not granted to this build")
                }
                let content = try await CaptureEngine.shareableContent()
                for capture in try await CaptureEngine.captureAll(content.displays) {
                    let mode = CGDisplayCopyDisplayMode(capture.displayID)
                    let expected = "\(mode?.pixelWidth ?? 0)x\(mode?.pixelHeight ?? 0)"
                    let actual = "\(capture.image.width)x\(capture.image.height)"
                    lines.append("\(actual == expected ? "PASS" : "FAIL"): display \(capture.displayID) captured \(actual), expected \(expected), frame \(capture.frame)")
                }
                lines.append("INFO: \(CaptureEngine.windowCandidates(in: content).count) window candidates")
                if lines.isEmpty { lines.append("FAIL: no displays") }
            } catch {
                let detail = error.localizedDescription
                lines.append(detail.hasPrefix("SKIP") ? detail : "FAIL: \(detail)")
            }
            try? lines.joined(separator: "\n").write(
                to: FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot-capture-self-test.txt"),
                atomically: true, encoding: .utf8
            )
            NSApp.terminate(nil)
        }
    }
    #endif
}
