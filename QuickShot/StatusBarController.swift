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
import UniformTypeIdentifiers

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
    private lazy var quickAccess = QuickAccessOverlayManager(settings: settings, historyStore: history)
    private let pinnedManager = PinnedScreenshotManager()
    private let urlThrottler = URLSchemeThrottler()
    private let loginItemManager = LoginItemManager.shared
    private var collectionWindow: SnapshotCollectionWindowController?
    private var historyWindow: CaptureHistoryWindowController?
    private var settingsWindow: HostedWindowController?
    private var welcomeWindow: HostedWindowController?
    private var annotationWindows: [AnnotationWindowController] = []
    private var videoEditors: [VideoEditorWindowController] = []
    private lazy var recordingController = RecordingController(settings: settings)
    /// Per-recording format override (e.g. All-In-One "Record GIF") so one GIF recording does
    /// not permanently mutate `settings.videoFormat`.
    private var pendingRecordingFormat: VideoFormat?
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
    private var historyItem: NSMenuItem!
    private var restoreOverlayItem: NSMenuItem!
    private var hideOverlaysItem: NSMenuItem!
    private var unlockPinnedItem: NSMenuItem!
    private var desktopIconsToggle: NSMenuItem!
    private var quickAccessToggle: NSMenuItem!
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
        recordingController.onUserStopped = { [weak self] in self?.stopRecording() }
        recordingController.onWarning = { [weak self] title, message, preserved in
            self?.showRecordingWarning(title: title, message: message, preservedFiles: preserved)
        }
        RecordingController.removeLeftovers()
        configureQuickAccessCallbacks()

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
            .allInOne: #selector(startAllInOne),
            .fullScreen: #selector(captureFullScreen),
            .selection: #selector(captureSelection),
            .previousArea: #selector(capturePreviousArea),
            .window: #selector(captureWindow),
            .scrollingCapture: #selector(startScrollingCapture),
            .text: #selector(captureText),
            .recordScreen: #selector(recordScreen),
            .recordSelection: #selector(recordSelection),
            .recordWindow: #selector(recordWindow)
        ]
        for action in CaptureAction.primaryCaptureActions {
            guard let selector = selectors[action] else { continue }
            let item = menuItem(title: action.title, action: selector)
            captureItems[action] = item
            menu.addItem(item)
            if action == .text { menu.addItem(createTimedCaptureItem()) }
        }
        menu.addItem(.separator())
        for action in CaptureAction.recordingActions {
            guard let selector = selectors[action] else { continue }
            let item = menuItem(title: action.title, action: selector)
            captureItems[action] = item
            menu.addItem(item)
        }
        microphoneToggle = menuItem(title: "Microphone", action: #selector(toggleMicrophone))
        systemAudioToggle = menuItem(title: "System Audio", action: #selector(toggleSystemAudio))
        cameraToggle = menuItem(title: "Camera", action: #selector(toggleCamera))
        for item in [microphoneToggle!, systemAudioToggle!, cameraToggle!] {
            item.indentationLevel = 1
            menu.addItem(item)
        }

        menu.addItem(.separator())
        desktopIconsToggle = menuItem(title: "Hide Desktop Icons", action: #selector(toggleDesktopIcons))
        captureItems[.toggleDesktopIcons] = desktopIconsToggle
        menu.addItem(desktopIconsToggle)
        historyItem = menuItem(title: "Capture History…", action: #selector(showHistory))
        captureItems[.openHistory] = historyItem
        menu.addItem(historyItem)
        restoreOverlayItem = menuItem(title: "Restore Recently Closed Overlay", action: #selector(restoreRecentlyClosedOverlay))
        captureItems[.restoreOverlay] = restoreOverlayItem
        menu.addItem(restoreOverlayItem)
        hideOverlaysItem = menuItem(title: "Hide Overlays", action: #selector(toggleHideOverlays))
        captureItems[.toggleHideOverlays] = hideOverlaysItem
        menu.addItem(hideOverlaysItem)
        let clipboardAnnotate = menuItem(title: "Annotate from Clipboard", action: #selector(annotateFromClipboard))
        captureItems[.openFromClipboard] = clipboardAnnotate
        menu.addItem(clipboardAnnotate)
        let clipboardPin = menuItem(title: "Pin from Clipboard", action: #selector(pinFromClipboard))
        captureItems[.pinFromClipboard] = clipboardPin
        menu.addItem(clipboardPin)
        menu.addItem(menuItem(title: "Pin Image File…", action: #selector(pinFilePicker)))
        unlockPinnedItem = menuItem(title: "Unlock All Pinned Screenshots", action: #selector(unlockAllPinned))
        menu.addItem(unlockPinnedItem)

        menu.addItem(.separator())
        collectionToggle = menuItem(title: "Collect Snapshots", action: #selector(toggleCollection))
        menu.addItem(collectionToggle)
        collectionItem = menuItem(title: "Snapshot Collection…", action: #selector(showCollection))
        menu.addItem(collectionItem)
        copyCollectionItem = menuItem(title: "Copy All Snapshots", action: #selector(copyCollection))
        menu.addItem(copyCollectionItem)

        menu.addItem(.separator())
        quickAccessToggle = menuItem(title: "Quick Access Overlay", action: #selector(toggleQuickAccess))
        menu.addItem(quickAccessToggle)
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
            if action == .previousArea {
                item.isEnabled = !isCapturing && recordingController.isIdle && settings.lastCaptureRegion != nil
            } else {
                item.isEnabled = !isCapturing && recordingController.isIdle
            }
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
        desktopIconsToggle?.title = DesktopIconHider.shared.isManuallyHidden ? "Show Desktop Icons" : "Hide Desktop Icons"
        desktopIconsToggle?.state = DesktopIconHider.shared.isManuallyHidden ? .on : .off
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
        historyItem?.title = "Capture History (\(history.items.count))…"
        restoreOverlayItem?.isEnabled = !history.items.isEmpty
        hideOverlaysItem?.title = quickAccess.isTemporarilyHidden ? "Show Overlays" : "Hide Overlays"
        hideOverlaysItem?.isEnabled = quickAccess.hasActiveOverlays
        unlockPinnedItem?.isHidden = !pinnedManager.hasLockedScreenshots
        // A recording or a timed capture shows its own time in the title.
        if recordingController.isIdle, countdownTask == nil {
            statusItem.button?.title = settings.collectMode ? " \(collection.snapshots.count)" : ""
        }
        quickAccessToggle?.state = settings.showQuickAccessOverlay ? .on : .off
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
        let url = history.fileURL(for: item)
        if item.kind == .screenshot, let image = NSImage(contentsOf: url) {
            quickAccess.present(.image(image, historyItem: item))
        } else if item.kind == .recording || item.kind == .gif {
            quickAccess.present(.video(url: url, duration: item.duration ?? 0, size: CGSize(width: item.width, height: item.height), historyItem: item))
        }
    }

    private func openHistoryItemInEditor(_ item: HistoryItem) {
        let url = history.fileURL(for: item)
        if item.kind == .screenshot, let image = NSImage(contentsOf: url) {
            openEditor(for: image, historyItemID: item.id)
        } else if item.kind == .recording {
            openVideoEditor(for: url)
        } else if item.kind == .gif {
            restoreHistoryItem(item)
        }
    }

    private func pinHistoryItem(_ item: HistoryItem) {
        let url = history.fileURL(for: item)
        if item.kind == .screenshot, let image = NSImage(contentsOf: url) {
            pinImage(image)
        }
    }

    private func configureQuickAccessCallbacks() {
        quickAccess.configure(callbacks: QuickAccessCallbacks(
            copy: { [weak self] card in
                guard let self else { return }
                switch card.content {
                case .image(let image, _):
                    if self.screenshotManager.copyToClipboard(image) {
                        card.statusBadge = "Copied"
                        self.confirm("Copied to clipboard")
                    }
                case .video(let url, _, _, _, _, _):
                    let item = NSPasteboardItem()
                    item.setString(url.absoluteString, forType: .fileURL)
                    if url.pathExtension.lowercased() == "gif", let data = try? Data(contentsOf: url) {
                        item.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
                    }
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.writeObjects([item]) {
                        card.statusBadge = "Copied"
                        self.confirm(url.pathExtension.lowercased() == "gif" ? "Copied GIF" : "Copied recording")
                    }
                }
            },
            save: { [weak self] card in
                guard let self else { return }
                switch card.content {
                case .image(let image, _):
                    self.saveImage(image)
                    card.statusBadge = "Saved"
                case .video(let url, _, _, _, _, _):
                    self.saveMediaFile(url)
                    card.statusBadge = "Saved"
                }
            },
            annotateOrEdit: { [weak self] card in
                guard let self else { return }
                switch card.content {
                case .image(let image, let historyItem):
                    self.quickAccess.dismiss(card)
                    self.openEditor(for: image, historyItemID: historyItem?.id)
                case .video(let url, let editableURL, let preferredFormat, _, _, _):
                    card.markEditorOpened()
                    self.quickAccess.dismiss(card)
                    if let editableURL, FileManager.default.fileExists(atPath: editableURL.path) {
                        self.openVideoEditor(for: editableURL, preferredFormat: preferredFormat)
                    } else if url.pathExtension.lowercased() == "gif" {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        self.openVideoEditor(for: url, preferredFormat: preferredFormat)
                    }
                }
            },
            pin: { [weak self] card in
                guard let self, case .image(let image, _) = card.content else { return }
                self.quickAccess.dismiss(card)
                self.pinImage(image)
            },
            ocr: { [weak self] card in
                guard let self, case .image(let image, _) = card.content else { return }
                self.recognizeText(in: image)
            },
            share: { [weak self] card, anchorView in
                guard let self, let url = card.ensureExportFileURL(settings: self.settings) else { return }
                let picker = NSSharingServicePicker(items: [url])
                picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
            },
            close: { [weak self] card in
                self?.quickAccess.dismiss(card)
            }
        ))
    }

    func pinImage(_ image: NSImage) {
        pinnedManager.pin(image, actions: PinnedScreenshotActions(
            copy: { [weak self] img in
                if self?.screenshotManager.copyToClipboard(img) == true { self?.confirm("Copied pinned screenshot") }
            },
            save: { [weak self] img in self?.saveImage(img) },
            annotate: { [weak self] img in self?.openEditor(for: img) },
            ocr: { [weak self] img in self?.recognizeText(in: img) },
            share: { [weak self] img, anchor in self?.shareImage(img, from: anchor) },
            close: { controller in controller.close() }
        ))
        refreshMenuState()
    }

    private func recognizeText(in image: NSImage) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let options = settings.ocrOptions
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let text = try? await TextRecognizer.recognizeInBackground(cg, options: options), !text.isEmpty {
                _ = self.screenshotManager.copyToClipboard(text)
                self.confirm("Copied text: \(Self.preview(of: text))", symbol: "text.viewfinder")
            } else {
                HUD.show("No text found", symbol: "text.magnifyingglass")
            }
        }
    }

    private func saveImage(_ image: NSImage, askWhere: Bool = false) {
        let format = settings.imageFormat
        let base = AppSettings.screenshotBaseName(prefix: settings.fileNamePrefix)
        guard let data = AppSettings.encodeImage(image, format: format, jpegQuality: settings.jpegQuality) else { return }
        if !askWhere {
            let savedURL: URL?? = settings.withSaveFolder { folder in
                let dest = AppSettings.uniqueFileURL(in: folder, base: base, fileExtension: format.fileExtension)
                try? data.write(to: dest, options: .withoutOverwriting)
                return FileManager.default.fileExists(atPath: dest.path) ? dest : nil
            }
            if let url = savedURL ?? nil {
                finishQuickImageSave(url)
                return
            }
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.directoryURL = settings.saveFolderURL ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = "\(base).\(format.fileExtension)"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url, (try? data.write(to: url, options: .atomic)) != nil {
            finishQuickImageSave(url)
        }
    }

    private func finishQuickImageSave(_ url: URL) {
        if settings.copyPathMode {
            _ = screenshotManager.copyToClipboard(url.path)
            confirm("Saved, path copied", symbol: "square.and.arrow.down.fill")
        } else {
            confirm("Saved \(url.lastPathComponent)", symbol: "square.and.arrow.down.fill")
        }
    }

    private func saveMediaFile(_ source: URL) {
        let ext = source.pathExtension.isEmpty ? "mp4" : source.pathExtension
        let base = source.deletingPathExtension().lastPathComponent
        let saved: URL?? = settings.withSaveFolder { folder in
            let dest = AppSettings.uniqueFileURL(in: folder, base: base, fileExtension: ext)
            try? FileManager.default.copyItem(at: source, to: dest)
            return FileManager.default.fileExists(atPath: dest.path) ? dest : nil
        }
        if let url = saved ?? nil {
            finishQuickImageSave(url)
            return
        }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = source.lastPathComponent
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: source, to: dest)) != nil {
                finishQuickImageSave(dest)
            }
        }
    }

    private func shareImage(_ image: NSImage, from view: NSView) {
        guard let data = AppSettings.encodeImage(image, format: settings.imageFormat, jpegQuality: settings.jpegQuality) else { return }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(AppSettings.screenshotBaseName(prefix: settings.fileNamePrefix))
            .appendingPathExtension(settings.imageFormat.fileExtension)
        guard (try? data.write(to: temp, options: .atomic)) != nil else { return }
        let picker = NSSharingServicePicker(items: [temp])
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    @objc private func restoreRecentlyClosedOverlay() {
        if let item = history.popRecentlyClosed() {
            restoreHistoryItem(item)
        } else {
            HUD.show("No recent capture to restore", symbol: "clock.arrow.circlepath")
        }
    }

    @objc private func toggleHideOverlays() {
        quickAccess.toggleTemporarilyHidden()
        refreshMenuState()
    }

    @objc private func annotateFromClipboard() {
        if let image = NSImage(pasteboard: .general) {
            openEditor(for: image)
        } else {
            HUD.show("No image on clipboard", symbol: "doc.on.clipboard")
        }
    }

    @objc private func pinFromClipboard() {
        if let image = NSImage(pasteboard: .general) {
            pinImage(image)
        } else {
            HUD.show("No image on clipboard", symbol: "doc.on.clipboard")
        }
    }

    @objc private func pinFilePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) {
            pinImage(image)
        }
    }

    @objc private func unlockAllPinned() {
        pinnedManager.unlockAll()
        refreshMenuState()
        HUD.show("Pinned screenshots unlocked", symbol: "lock.open")
    }

    @objc private func toggleQuickAccess() {
        settings.showQuickAccessOverlay.toggle()
        refreshMenuState()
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
            if let data = try? Data(contentsOf: url), let doc = AnnotationDocument.fromProjectData(data) {
                openEditor(for: doc)
            } else {
                HUD.show("Could not open QuickShot project", symbol: "exclamationmark.triangle.fill")
            }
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
        case .restoreRecentlyClosed:
            restoreRecentlyClosedOverlay()
        case .pin(let fileURL):
            if let fileURL, let image = NSImage(contentsOf: fileURL) {
                pinImage(image)
            } else {
                pinFilePicker()
            }
        case .addQuickAccessOverlay(let fileURL):
            if URLSchemeParser.allowedImageExtensions.contains(fileURL.pathExtension.lowercased()),
               let image = NSImage(contentsOf: fileURL) {
                let item = history.recordScreenshot(image, title: fileURL.deletingPathExtension().lastPathComponent, retentionDays: settings.historyRetentionDays)
                quickAccess.present(.image(image, historyItem: item))
            } else if URLSchemeParser.allowedVideoExtensions.contains(fileURL.pathExtension.lowercased()),
                      FileManager.default.fileExists(atPath: fileURL.path) {
                quickAccess.present(.video(url: fileURL, duration: 0, size: .zero, historyItem: nil))
            } else {
                HUD.show("Could not open \(fileURL.lastPathComponent)", symbol: "exclamationmark.triangle.fill")
            }
        case .openFromClipboard:
            annotateFromClipboard()
        case .openAnnotate(let fileURL):
            if let fileURL {
                if fileURL.pathExtension.lowercased() == "quickshot",
                   let data = try? Data(contentsOf: fileURL),
                   let doc = AnnotationDocument.fromProjectData(data) {
                    openEditor(for: doc)
                } else if let image = NSImage(contentsOf: fileURL) {
                    openEditor(for: image)
                } else {
                    openAnnotateFilePicker()
                }
            } else {
                openAnnotateFilePicker()
            }
        case .allInOne(let rect, let display):
            runAllInOneFlow(initialURLRect: rect, displayIndex: display, afterMenu: false)
        case .capturePreviousArea(let action):
            capture(.previousArea, afterMenu: false, overrideAction: action)
        case .captureFullscreen(let display, let cursor, let action):
            runCustomCapture(action: .fullScreen, displayIndex: display, cursorOverride: cursor, overrideAction: action)
        case .captureArea(let rect, let display, let action):
            if let rect {
                runDirectRectCapture(urlRect: rect, displayIndex: display, asText: false, overrideAction: action)
            } else {
                capture(.selection, afterMenu: false, overrideAction: action)
            }
        case .captureWindow(let action):
            capture(.window, afterMenu: false, overrideAction: action)
        case .scrollingCapture(let rect, let display, let start, let autoscroll):
            runScrollingFlow(urlRect: rect, displayIndex: display, autoStart: start, autoScroll: autoscroll, afterMenu: false)
        case .captureText(let fileURL, let rect, let display, let keepLineBreaks):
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
            } else if let rect {
                runDirectRectCapture(urlRect: rect, displayIndex: display, asText: true, keepLineBreaksOverride: keepLineBreaks, overrideAction: nil)
            } else {
                runCustomCapture(action: .text, displayIndex: display, keepLineBreaksOverride: keepLineBreaks, overrideAction: nil)
            }
        case .selfTimer(let rect, let display, let seconds, let cursor, let action):
            startTimedCapture(rect == nil ? .selection : .previousArea, customDelay: seconds, urlRect: rect, displayIndex: display, cursorOverride: cursor, overrideAction: action)
        case .recordScreen(let rect, let display):
            if let rect {
                startURLRegionRecording(urlRect: rect, displayIndex: display)
            } else {
                capture(.recordScreen, afterMenu: false)
            }
        case .toggleDesktopIcons:
            toggleDesktopIcons()
        case .hideDesktopIcons:
            Task { @MainActor in await DesktopIconHider.shared.setManuallyHidden(true); self.refreshMenuState() }
        case .showDesktopIcons:
            Task { @MainActor in await DesktopIconHider.shared.setManuallyHidden(false); self.refreshMenuState() }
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

    private func openEditor(for image: NSImage, historyItemID: UUID? = nil) {
        openEditor(for: AnnotationDocument(image: image), historyItemID: historyItemID)
    }

    private func openEditor(for document: AnnotationDocument, historyItemID: UUID? = nil) {
        let controller = AnnotationWindowController(document: document, settings: settings, collection: collection)
        controller.onPin = { [weak self] flattened in
            self?.pinImage(flattened)
        }
        controller.onOpenProject = { [weak self] openedDoc in
            self?.openEditor(for: openedDoc)
        }
        var trackedHistoryID = historyItemID
        controller.onExportedImage = { [weak self] rendered, isRedacted in
            guard let self else { return }
            if let existingID = trackedHistoryID {
                let updated = self.history.replaceScreenshot(id: existingID, with: rendered, isRedacted: isRedacted)
                if updated == nil, let original = self.history.items.first(where: { $0.id == existingID }) {
                    // Never silently leave an unredacted original sitting in Capture History on write failure.
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "Could Not Update Capture History"
                    alert.informativeText = isRedacted
                        ? "QuickShot exported your redacted image, but could not overwrite the earlier unredacted copy in Capture History. Remove the original from History now?"
                        : "QuickShot exported your annotated image, but could not update its entry in Capture History."
                    alert.addButton(withTitle: "Remove Original from History")
                    alert.addButton(withTitle: "Keep Original")
                    alert.buttons.first?.hasDestructiveAction = true
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertFirstButtonReturn {
                        self.history.delete(original)
                        trackedHistoryID = nil
                    }
                }
            } else if self.settings.historyRetentionDays > 0 {
                let created = self.history.recordScreenshot(rendered, isRedacted: isRedacted, retentionDays: self.settings.historyRetentionDays)
                trackedHistoryID = created?.id
            }
        }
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

    @objc private func startAllInOne() { runAllInOneFlow(initialURLRect: nil, displayIndex: nil, afterMenu: true) }
    @objc private func captureFullScreen() { capture(.fullScreen, afterMenu: true) }
    @objc private func captureSelection() { capture(.selection, afterMenu: true) }
    @objc private func capturePreviousArea() { capture(.previousArea, afterMenu: true) }
    @objc private func captureWindow() { capture(.window, afterMenu: true) }
    @objc private func startScrollingCapture() { runScrollingFlow(urlRect: nil, displayIndex: nil, autoStart: true, autoScroll: false, afterMenu: true) }
    @objc private func captureText() { capture(.text, afterMenu: true) }
    @objc private func recordScreen() { capture(.recordScreen, afterMenu: true) }
    @objc private func recordSelection() { capture(.recordSelection, afterMenu: true) }
    @objc private func recordWindow() { capture(.recordWindow, afterMenu: true) }
    @objc private func toggleDesktopIcons() {
        Task { @MainActor [weak self] in
            await DesktopIconHider.shared.toggleManual()
            self?.refreshMenuState()
            HUD.show(DesktopIconHider.shared.isManuallyHidden ? "Desktop icons hidden" : "Desktop icons shown",
                     symbol: DesktopIconHider.shared.isManuallyHidden ? "eye.slash" : "eye")
        }
    }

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
        case .recording, .paused:
            stopRecording()
        case .preparing, .countingDown:
            recordingController.cancel()
        case .finishing:
            return
        case .idle:
            guard !isCapturing, !isStartingRecording else { return }
            pendingRecordingFormat = nil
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
        let targetFormat = pendingRecordingFormat ?? settings.videoFormat
        pendingRecordingFormat = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let rawURL = try await self.recordingController.stop()
                let asset = AVURLAsset(url: rawURL)
                let duration = (try? await asset.load(.duration).seconds) ?? 0
                let natural = (try? await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize)) ?? .zero
                let hasAudio = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
                let telemetry = CursorTelemetry.load(alongside: rawURL)

                if self.settings.showQuickAccessOverlay {
                    // Render the user's selected delivery format ONCE (GIF, MP4, or cursor-composited MOV)
                    // so Quick Access Copy / Save / Share / Drag always deliver the finished artifact with
                    // the cursor intact, while retaining `rawURL` + sidecar for lossless Studio editing.
                    let needsDeliveryRender = targetFormat == .gif
                        || targetFormat == .mp4
                        || (telemetry?.cursorHiddenInVideo == true && self.settings.recordShowCursor)
                        || (self.settings.recordShowsClicks && !(telemetry?.clicks.isEmpty ?? true))

                    var deliveredURL = rawURL
                    var renderedTempURL: URL?
                    if needsDeliveryRender {
                        HUD.show(targetFormat == .gif ? "Finalizing GIF…" : "Finalizing \(targetFormat.shortTitle)…",
                                 symbol: "film")
                        defer { HUD.dismiss() }
                        do {
                            guard duration.isFinite, duration >= 0.05 else {
                                throw VideoExportError.emptyRange
                            }
                            var cfg = StudioEditConfig()
                            cfg.trimStart = 0
                            cfg.trimEnd = duration
                            cfg.includesAudio = hasAudio && targetFormat.isMovie
                            cfg.cursorEnabled = self.settings.recordShowCursor
                            cfg.cursorStyle = .arrow
                            cfg.cursorSmoothing = 0.45
                            cfg.clickEnabled = self.settings.recordShowsClicks
                            cfg.clickColor = self.settings.clickColor
                            cfg.clickSize = self.settings.clickSize
                            cfg.clickStyle = self.settings.clickStyle
                            cfg.clickAnimated = self.settings.clickAnimated
                            cfg.outputFrameRate = self.settings.recordingFrameRate
                            cfg.outputQuality = self.settings.recordingQuality

                            let outURL = AppSettings.uniqueFileURL(
                                in: RecordingController.recordingsFolder,
                                base: AppSettings.recordingBaseName(),
                                fileExtension: targetFormat.fileExtension
                            )
                            switch targetFormat {
                            case .gif:
                                try await StudioVideoRenderer.exportStudioGIF(
                                    from: rawURL,
                                    config: cfg,
                                    telemetry: telemetry,
                                    frameRate: self.settings.gifFrameRate,
                                    maxWidth: self.settings.gifMaxWidth,
                                    to: outURL
                                )
                            case .mp4:
                                try await StudioVideoRenderer.exportStudioMovie(
                                    from: rawURL,
                                    config: cfg,
                                    telemetry: telemetry,
                                    fileType: .mp4,
                                    to: outURL
                                )
                            case .mov:
                                try await StudioVideoRenderer.exportStudioMovie(
                                    from: rawURL,
                                    config: cfg,
                                    telemetry: telemetry,
                                    fileType: .mov,
                                    to: outURL
                                )
                            }
                            deliveredURL = outURL
                            renderedTempURL = outURL
                        } catch {
                            // Never silently deliver the wrong format (MOV) as GIF/MP4, AND never
                            // discard the captured raw recording on export failure: preserve it in
                            // History and offer Studio Editor / Finder recovery immediately.
                            let savedRaw = self.history.recordMedia(
                                from: rawURL,
                                kind: .recording,
                                width: Int(natural.width),
                                height: Int(natural.height),
                                duration: duration,
                                retentionDays: self.settings.historyRetentionDays
                            )
                            let preservedURL = savedRaw.map { self.history.fileURL(for: $0) } ?? rawURL
                            self.showDeliveryRenderFailure(
                                format: targetFormat,
                                error: error,
                                rawURL: rawURL,
                                preservedURL: preservedURL
                            )
                            return
                        }
                    }

                    let historyKind: HistoryItemKind = targetFormat == .gif ? .gif : .recording
                    let historyItem = self.history.recordMedia(
                        from: deliveredURL,
                        kind: historyKind,
                        width: Int(natural.width),
                        height: Int(natural.height),
                        duration: duration,
                        retentionDays: self.settings.historyRetentionDays
                    )
                    if let renderedTempURL, historyItem != nil {
                        try? FileManager.default.removeItem(at: renderedTempURL)
                    }
                    let overlayURL = historyItem.map { self.history.fileURL(for: $0) } ?? deliveredURL
                    self.quickAccess.present(.video(
                        url: overlayURL,
                        editableSourceURL: rawURL,
                        preferredFormat: targetFormat,
                        duration: duration,
                        size: natural,
                        historyItem: historyItem
                    ))
                } else {
                    self.openVideoEditor(for: rawURL, preferredFormat: targetFormat)
                }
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
        case .preparing, .countingDown, .recording, .paused, .finishing:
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
        if recordingController.isPaused {
            statusItem.button?.title = " ⏸ " + RecordingGeometry.timecode(recordingController.elapsed)
        } else if recordingController.isRecording {
            statusItem.button?.title = " " + RecordingGeometry.timecode(recordingController.elapsed)
        } else {
            statusItem.button?.title = ""
        }
    }

    @objc private func statusItemClickedWhileRecording() {
        switch recordingController.state {
        case .recording, .paused: stopRecording()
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
        case RecordingError.concatenationFailed(let segments, _):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could Not Merge Recording Segments"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Reveal Segments in Finder")
            if segments.first != nil {
                alert.addButton(withTitle: "Open First Segment")
            }
            alert.addButton(withTitle: "Close")
            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting(segments)
            } else if response == .alertSecondButtonReturn, let first = segments.first {
                openVideoEditor(for: first)
            }
        default:
            showAlert(title: "Recording Failed", message: error.localizedDescription)
        }
    }

    private func showDeliveryRenderFailure(format: VideoFormat, error: Error, rawURL: URL, preservedURL: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Finalize \(format.shortTitle)"
        alert.informativeText = "QuickShot could not convert the recording to \(format.shortTitle) (\(error.localizedDescription)). Your raw recording was preserved so no footage was lost."
        alert.addButton(withTitle: "Open in Studio Editor")
        alert.addButton(withTitle: "Reveal Raw Recording")
        alert.addButton(withTitle: "Close")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openVideoEditor(for: rawURL, preferredFormat: format)
        } else if response == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([preservedURL])
        }
    }

    private func showRecordingWarning(title: String, message: String, preservedFiles: [URL]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        if !preservedFiles.isEmpty {
            alert.addButton(withTitle: "Reveal Preserved File")
            alert.addButton(withTitle: "Continue")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting(preservedFiles)
            }
        } else {
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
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

    private func openVideoEditor(for url: URL, preferredFormat: VideoFormat? = nil) {
        let controller = VideoEditorWindowController(recording: url, settings: settings, preferredFormat: preferredFormat)
        var recordedForSession = false
        controller.onExportedMedia = { [weak self] exportedURL, format, duration, size in
            guard let self, !recordedForSession, self.settings.historyRetentionDays > 0 else { return }
            recordedForSession = true
            _ = self.history.recordMedia(
                from: exportedURL,
                kind: format == .gif ? .gif : .recording,
                width: Int(size.width),
                height: Int(size.height),
                duration: duration,
                retentionDays: self.settings.historyRetentionDays
            )
        }
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.videoEditors.removeAll { $0 === controller }
        }
        videoEditors.append(controller)
        controller.present()
    }

    // MARK: Capture

    private func capture(_ action: CaptureAction, afterMenu: Bool, overrideAction: URLPostCaptureAction? = nil) {
        switch action {
        case .allInOne:
            runAllInOneFlow(initialURLRect: nil, displayIndex: nil, afterMenu: afterMenu); return
        case .scrollingCapture:
            runScrollingFlow(urlRect: nil, displayIndex: nil, autoStart: true, autoScroll: false, afterMenu: afterMenu); return
        case .toggleDesktopIcons:
            toggleDesktopIcons(); return
        case .openHistory:
            showHistory(); return
        case .restoreOverlay:
            restoreRecentlyClosedOverlay(); return
        case .toggleHideOverlays:
            toggleHideOverlays(); return
        case .openFromClipboard:
            annotateFromClipboard(); return
        case .pinFromClipboard:
            pinFromClipboard(); return
        default:
            break
        }
        if action.isRecording {
            toggleRecording(action, afterMenu: afterMenu)
            return
        }
        guard beginCapture() else { return }
        Task { @MainActor [weak self] in
            // Let the menu finish closing so it is not part of the frozen frame.
            if afterMenu { try? await Task.sleep(nanoseconds: 250_000_000) }
            await self?.runCapture(action, overrideAction: overrideAction)
        }
    }

    private func runCustomCapture(
        action: CaptureAction,
        displayIndex: Int? = nil,
        cursorOverride: Bool? = nil,
        keepLineBreaksOverride: Bool? = nil,
        overrideAction: URLPostCaptureAction? = nil
    ) {
        guard beginCapture() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result: Result<CaptureOutput, Error>
            do {
                result = .success(try await self.screenshotManager.capture(
                    action,
                    settings: self.settings,
                    displayIndex: displayIndex,
                    cursorOverride: cursorOverride,
                    keepLineBreaksOverride: keepLineBreaksOverride
                ))
            } catch {
                result = .failure(error)
            }
            self.isCapturing = false
            self.refreshMenuState()
            self.handle(result, overrideAction: overrideAction)
        }
    }

    private func runDirectRectCapture(
        urlRect: URLCaptureRect,
        displayIndex: Int?,
        asText: Bool,
        cursorOverride: Bool? = nil,
        keepLineBreaksOverride: Bool? = nil,
        overrideAction: URLPostCaptureAction?
    ) {
        guard beginCapture() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result: Result<CaptureOutput, Error>
            do {
                result = .success(try await self.screenshotManager.captureDirect(
                    urlRect: urlRect,
                    displayIndex: displayIndex,
                    asText: asText,
                    cursorOverride: cursorOverride,
                    keepLineBreaksOverride: keepLineBreaksOverride,
                    settings: self.settings
                ))
            } catch {
                result = .failure(error)
            }
            self.isCapturing = false
            self.refreshMenuState()
            self.handle(result, overrideAction: overrideAction)
        }
    }

    private func runAllInOneFlow(initialURLRect: URLCaptureRect?, displayIndex: Int?, afterMenu: Bool) {
        guard beginCapture() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if afterMenu { try? await Task.sleep(nanoseconds: 250_000_000) }
            do {
                let outcome = try await self.screenshotManager.runAllInOne(
                    initialURLRect: initialURLRect,
                    displayIndex: displayIndex,
                    settings: self.settings
                )
                self.isCapturing = false
                self.refreshMenuState()
                switch outcome {
                case .cancelled:
                    break
                case .captureArea(let rect, let displayID, let frozenImage):
                    if self.settings.freezeScreen {
                        self.handle(.success(.image(ScreenshotManager.image(from: frozenImage))))
                    } else {
                        self.captureLiveRegion(displayID: displayID, rect: rect)
                    }
                case .captureWindow:
                    self.capture(.window, afterMenu: false)
                case .captureFullScreen:
                    self.capture(.fullScreen, afterMenu: false)
                case .scrollingCapture(let rect, let displayID):
                    self.runScrollingFlow(preselectedRect: rect, displayID: displayID, autoStart: true, autoScroll: false, afterMenu: false)
                case .captureText(_, _, let frozenImage):
                    if let text = try? await TextRecognizer.recognizeInBackground(frozenImage, options: self.settings.ocrOptions) {
                        self.handle(.success(.text(text)))
                    }
                case .recordVideo(let rect, let displayID):
                    self.pendingRecordingFormat = self.settings.videoFormat == .gif ? .mp4 : self.settings.videoFormat
                    self.startRegionRecording(displayID: displayID, rect: rect)
                case .recordGIF(let rect, let displayID):
                    self.pendingRecordingFormat = .gif
                    self.startRegionRecording(displayID: displayID, rect: rect)
                case .timedCapture(_, _):
                    self.startTimedCapture(.previousArea)
                }
            } catch {
                self.isCapturing = false
                self.refreshMenuState()
                self.handle(.failure(error))
            }
        }
    }

    private func captureLiveRegion(displayID: CGDirectDisplayID, rect: CGRect) {
        guard beginCapture() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 60_000_000)
            let result: Result<CaptureOutput, Error>
            do {
                let content = try await CaptureEngine.shareableContent()
                let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: self.settings.includePinnedInCaptures)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw ScreenshotError.noDisplay }
                let cg = try await CaptureEngine.capture(display, rect: rect, excludingWindows: excluded, showsCursor: self.settings.captureCursor)
                result = .success(.image(ScreenshotManager.image(from: cg)))
            } catch {
                result = .failure(error)
            }
            self.isCapturing = false
            self.refreshMenuState()
            self.handle(result)
        }
    }

    private func runScrollingFlow(
        urlRect: URLCaptureRect? = nil,
        preselectedRect: CGRect? = nil,
        displayID: CGDirectDisplayID? = nil,
        displayIndex: Int? = nil,
        autoStart: Bool,
        autoScroll: Bool,
        afterMenu: Bool
    ) {
        guard beginCapture() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if afterMenu { try? await Task.sleep(nanoseconds: 250_000_000) }
            let result: Result<CaptureOutput, Error>
            do {
                var resolvedRect = preselectedRect
                if let urlRect, let content = try? await CaptureEngine.shareableContent(),
                   let disp = ScreenshotManager.resolveDisplay(index: displayIndex, in: content) {
                    resolvedRect = urlRect.topLeftRect(displayHeight: disp.frame.height)
                }
                let image = try await self.screenshotManager.runScrollingCapture(
                    preselectedRect: resolvedRect,
                    displayID: displayID,
                    displayIndex: displayIndex,
                    autoStart: autoStart,
                    autoScroll: autoScroll,
                    settings: self.settings
                )
                result = .success(.image(image))
            } catch {
                result = .failure(error)
            }
            self.isCapturing = false
            self.refreshMenuState()
            self.handle(result)
        }
    }

    private func startRegionRecording(displayID: CGDirectDisplayID, rect: CGRect) {
        guard recordingController.isIdle, !isCapturing, !isStartingRecording else { return }
        isStartingRecording = true
        collectionWindow?.window?.orderOut(nil)
        HUD.dismiss()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isStartingRecording = false }
            do {
                try await self.recordingController.start(.recordSelection, after: 0.1, preselectedRegion: (displayID, rect))
            } catch {
                self.pendingRecordingFormat = nil
                self.handleRecordingError(error)
            }
        }
    }

    private func startURLRegionRecording(urlRect: URLCaptureRect, displayIndex: Int?) {
        Task { @MainActor [weak self] in
            guard let self, let content = try? await CaptureEngine.shareableContent(),
                  let display = ScreenshotManager.resolveDisplay(index: displayIndex, in: content) else { return }
            let rect = urlRect.topLeftRect(displayHeight: display.frame.height)
            self.startRegionRecording(displayID: display.displayID, rect: rect)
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

    private func runCapture(_ action: CaptureAction, overrideAction: URLPostCaptureAction? = nil) async {
        let result: Result<CaptureOutput, Error>
        do {
            result = .success(try await screenshotManager.capture(action, settings: settings))
        } catch {
            result = .failure(error)
        }
        isCapturing = false
        refreshMenuState()
        handle(result, overrideAction: overrideAction)
    }

    // MARK: Timed capture

    /// Counts down in the menu bar, then freezes the screen as it is, open menus and all.
    /// A click on the icon during the countdown cancels; it never opens QuickShot's menu,
    /// which would close the menu the user is waiting to capture.
    private func startTimedCapture(
        _ action: CaptureAction,
        customDelay: Int? = nil,
        urlRect: URLCaptureRect? = nil,
        displayIndex: Int? = nil,
        cursorOverride: Bool? = nil,
        overrideAction: URLPostCaptureAction? = nil
    ) {
        guard beginCapture() else { return }
        let delay = max(1, customDelay ?? settings.captureDelay)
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
            if let urlRect {
                let result: Result<CaptureOutput, Error>
                do {
                    result = .success(try await self.screenshotManager.captureDirect(
                        urlRect: urlRect,
                        displayIndex: displayIndex,
                        asText: false,
                        cursorOverride: cursorOverride,
                        settings: self.settings
                    ))
                } catch {
                    result = .failure(error)
                }
                self.isCapturing = false
                self.refreshMenuState()
                self.handle(result, overrideAction: overrideAction)
            } else {
                let result: Result<CaptureOutput, Error>
                do {
                    result = .success(try await self.screenshotManager.capture(
                        action,
                        settings: self.settings,
                        displayIndex: displayIndex,
                        cursorOverride: cursorOverride
                    ))
                } catch {
                    result = .failure(error)
                }
                self.isCapturing = false
                self.refreshMenuState()
                self.handle(result, overrideAction: overrideAction)
            }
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

    private func handle(_ result: Result<CaptureOutput, Error>, overrideAction: URLPostCaptureAction? = nil) {
        switch result {
        case .success(.image(let image)):
            let route = settings.postCaptureRoute(override: overrideAction)
            switch route {
            case .annotate:
                // Open directly in Annotate; history is stored on export so unredacted raw shots never linger.
                openEditor(for: image)
            case .collect:
                if collection.add(image) {
                    confirm("Added to collection (\(collection.snapshots.count))", symbol: "photo.stack")
                } else {
                    showAlert(title: "Save Failed", message: collection.message)
                }
            case .quickAccessOverlay(let alsoCopy):
                let item = history.recordScreenshot(image, retentionDays: settings.historyRetentionDays)
                if alsoCopy { _ = screenshotManager.copyToClipboard(image) }
                quickAccess.present(.image(image, historyItem: item))
            case .copy:
                _ = history.recordScreenshot(image, retentionDays: settings.historyRetentionDays)
                if screenshotManager.copyToClipboard(image) {
                    confirm("Copied to clipboard")
                } else {
                    showAlert(title: "Copy Failed", message: "QuickShot captured the screen but could not copy the image.")
                }
            case .save:
                _ = history.recordScreenshot(image, retentionDays: settings.historyRetentionDays)
                saveImage(image)
            case .pin:
                _ = history.recordScreenshot(image, retentionDays: settings.historyRetentionDays)
                pinImage(image)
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
