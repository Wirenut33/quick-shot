//
//  RecordingController.swift
//  QuickShot
//

import AppKit
import ScreenCaptureKit

/// Runs a screen recording from start to finish with Pause/Resume segment stitching,
/// 60Hz capture-relative Studio cursor telemetry, Keystrokes HUD, Custom Clicks overlay,
/// multi-shape/fullscreen Camera Bubble, Hide Desktop Icons, and Direct-build DND hook.
@MainActor
final class RecordingController {
    enum State: Equatable {
        case idle
        case preparing
        case countingDown
        case recording(since: Date)
        case paused(accumulated: TimeInterval)
        case finishing
    }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?() } }
    }
    var onStateChange: (() -> Void)?
    var onInterrupted: (() -> Void)?
    var onUserStopped: (() -> Void)?
    /// Non-fatal warnings (e.g. a segment failed while pausing/resuming, with any preserved files).
    var onWarning: ((_ title: String, _ message: String, _ preservedFiles: [URL]) -> Void)?

    private let settings: AppSettings
    private var recorder: ScreenRecorder?
    private var currentRequest: RecordingRequest?
    private var completedSegments: [(url: URL, telemetry: CursorSegmentTelemetry)] = []
    private var pauseTransitionTask: Task<Void, Never>?
    private var windowObserver: NSObjectProtocol?
    private var accumulatedTime: TimeInterval = 0
    private var camera: CameraBubble?
    private var frame: RecordingFrame?
    private var controlBar: RecordingControlBar?
    private var barTimer: Timer?
    private var keystrokeOverlay: KeystrokeOverlay?
    private var clickOverlay: LiveClickOverlay?
    private var cursorRecorder: CursorRecorder?
    private var overlay: SelectionOverlayController?
    private var hidDesktopIcons = false
    private var triggeredDND = false
    private var cancelRequested = false
    private var interruptedDuringStart = false

    static var recordingsFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot Recordings", isDirectory: true)
    }

    init(settings: AppSettings) {
        self.settings = settings
    }

    var isIdle: Bool { state == .idle }

    var isRecording: Bool {
        switch state {
        case .recording, .paused: return true
        default: return false
        }
    }

    var isPaused: Bool {
        if case .paused = state { return true }
        return false
    }

    var elapsed: TimeInterval {
        switch state {
        case .recording(let since): return accumulatedTime + Date().timeIntervalSince(since)
        case .paused(let acc): return acc
        default: return 0
        }
    }

    func start(_ action: CaptureAction, after delay: TimeInterval = 0, preselectedRegion: (displayID: CGDirectDisplayID, rect: CGRect)? = nil) async throws {
        guard state == .idle else { return }
        state = .preparing
        cancelRequested = false
        interruptedDuringStart = false
        completedSegments = []
        accumulatedTime = 0
        do {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            try checkCancelled()
            try await begin(action, preselectedRegion: preselectedRegion)
        } catch {
            cleanUp()
            if let recorder { await recorder.cancel() }
            removeCompletedSegments()
            recorder = nil
            currentRequest = nil
            state = .idle
            throw error
        }
    }

    private func begin(_ action: CaptureAction, preselectedRegion: (displayID: CGDirectDisplayID, rect: CGRect)? = nil) async throws {
        if settings.recordMicrophone { try await ScreenRecorder.requestAccess(for: .audio) }
        if settings.recordCamera { try await ScreenRecorder.requestAccess(for: .video) }
        try checkCancelled()

        let content = try await CaptureEngine.shareableContent()
        let display: SCDisplay
        var sourceRect: CGRect?
        var targetWindow: SCWindow?
        if let preselectedRegion,
           let matched = content.displays.first(where: { $0.displayID == preselectedRegion.displayID }),
           let snapped = RecordingGeometry.sourceRect(preselectedRegion.rect, displaySize: matched.frame.size) {
            display = matched
            sourceRect = snapped
        } else if action == .recordWindow {
            let (win, matchedDisplay) = try await chooseWindow(in: content)
            display = matchedDisplay
            targetWindow = win
        } else if action == .recordSelection {
            (display, sourceRect) = try await chooseRegion(in: content)
        } else {
            guard let underPointer = CaptureEngine.display(underPointerIn: content) else { throw ScreenshotError.noDisplay }
            display = underPointer
        }
        try checkCancelled()

        if settings.hideDesktopIconsOnRecord {
            await DesktopIconHider.shared.beginTemporaryHide()
            hidDesktopIcons = true
        }

        let screenFrame = NSScreen.screens.first { $0.displayID == display.displayID }?.frame
            ?? CGRect(origin: .zero, size: display.frame.size)
        let region: CGRect
        if let targetWindow {
            let local = CaptureGeometry.overlayRect(for: targetWindow.frame, displayFrame: display.frame)
            region = RecordingGeometry.appKitRect(for: local, screenFrame: screenFrame)
        } else {
            region = sourceRect.map { RecordingGeometry.appKitRect(for: $0, screenFrame: screenFrame) } ?? screenFrame
        }

        if sourceRect != nil {
            let outline = RecordingFrame(region: region)
            outline.show()
            frame = outline
        }
        if settings.recordCamera {
            let bubbleFrame = RecordingGeometry.cameraBubbleFrame(in: region, shape: settings.cameraShape)
            let bubble = try CameraBubble(deviceID: settings.cameraID, frame: bubbleFrame, region: region, shape: settings.cameraShape)
            bubble.show()
            camera = bubble
        }

        if settings.recordCountdown {
            state = .countingDown
            guard await RecordingCountdown.run(over: region) else { throw ScreenshotError.cancelled }
        }
        try checkCancelled()
        try? await Task.sleep(nanoseconds: 120_000_000)
        try checkCancelled()

        // Studio cursorless mode: hide native OS cursor & system click ring so Studio Mode renders
        // ONE smooth, customizable cursor & click ripple with zero double-cursor artifact!
        let useStudioCursorless = settings.recordShowCursor && settings.studioCursorCapture
        if settings.recordKeystrokes {
            let hud = KeystrokeOverlay(region: region, settings: settings)
            hud.start()
            keystrokeOverlay = hud
        }
        if settings.recordShowsClicks && !useStudioCursorless {
            let clicks = LiveClickOverlay(region: region, settings: settings)
            clicks.start()
            clickOverlay = clicks
        }

        let bar = RecordingControlBar(
            near: region,
            hasCamera: settings.recordCamera,
            onPauseToggle: { [weak self] in Task { @MainActor in await self?.togglePause() } },
            onStop: { [weak self] in self?.onUserStopped?() },
            onCancel: { [weak self] in Task { @MainActor in await self?.discardActiveRecording() } },
            onFullscreenCamera: { [weak self] in self?.camera?.toggleFullscreen() }
        )
        bar.show()
        controlBar = bar
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.controlBar?.update(elapsed: self.elapsed, paused: self.isPaused)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        barTimer = timer

        let refreshedContent = (try? await CaptureEngine.shareableContent()) ?? content
        let displayFilter = targetWindow == nil
            ? WindowRegistry.shared.displayContentFilter(for: display, in: refreshedContent, includePinned: settings.includePinnedInCaptures)
            : nil
        let request = RecordingRequest(
            display: display,
            window: targetWindow,
            sourceRect: sourceRect,
            systemAudio: settings.recordSystemAudio,
            microphone: settings.recordMicrophone,
            microphoneID: settings.microphoneID,
            showsCursor: settings.recordShowCursor && !useStudioCursorless,
            showsClicks: false, // Handled cleanly by LiveClickOverlay or Studio Mode renderer.
            frameRate: settings.recordingFrameRate,
            resolution: settings.recordingResolution,
            displayFilter: displayFilter
        )
        currentRequest = request

        #if !APPSTORE
        if settings.enableDNDOnRecord, !settings.dndShortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            runDNDShortcut(named: settings.dndShortcutName)
            triggeredDND = true
        }
        #endif

        let tracker = CursorRecorder(cursorHiddenInVideo: useStudioCursorless) { region }
        cursorRecorder = tracker

        try await startNextSegment(request: request)
        try checkCancelled()
        if interruptedDuringStart {
            throw RecordingError.failed("macOS stopped the recording as it started. Try again.")
        }
        tracker.startSegment()
        installWindowExclusionObserver()
        state = .recording(since: Date())
    }

    private func installWindowExclusionObserver() {
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver = NotificationCenter.default.addObserver(
            forName: WindowRegistry.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshLiveExcludedWindows()
            }
        }
    }

    private func refreshLiveExcludedWindows() async {
        guard let recorder, let request = currentRequest, request.window == nil else { return }
        guard let content = try? await CaptureEngine.shareableContent() else { return }
        let filter = WindowRegistry.shared.displayContentFilter(for: request.display, in: content, includePinned: settings.includePinnedInCaptures)
        await recorder.updateContentFilter(filter)
    }

    private func startNextSegment(request: RecordingRequest) async throws {
        try FileManager.default.createDirectory(at: Self.recordingsFolder, withIntermediateDirectories: true)
        let url = AppSettings.uniqueFileURL(in: Self.recordingsFolder, base: AppSettings.recordingBaseName() + "_seg", fileExtension: "mov")
        let rec = ScreenRecorder(outputURL: url)
        rec.onInterrupted = { [weak self] in self?.recorderInterrupted() }
        self.recorder = rec
        // Refresh process-level display filter right before each resumed segment starts too.
        var freshRequest = request
        if request.window == nil, let content = try? await CaptureEngine.shareableContent() {
            let filter = WindowRegistry.shared.displayContentFilter(for: request.display, in: content, includePinned: settings.includePinnedInCaptures)
            freshRequest = RecordingRequest(
                display: request.display,
                window: nil,
                sourceRect: request.sourceRect,
                systemAudio: request.systemAudio,
                microphone: request.microphone,
                microphoneID: request.microphoneID,
                showsCursor: request.showsCursor,
                showsClicks: request.showsClicks,
                frameRate: request.frameRate,
                resolution: request.resolution,
                displayFilter: filter
            )
        }
        try await rec.start(freshRequest)
    }

    func togglePause() async {
        guard pauseTransitionTask == nil else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            switch self.state {
            case .recording(let since):
                self.accumulatedTime += Date().timeIntervalSince(since)
                let segTelemetry = self.cursorRecorder?.finishSegment() ?? CursorSegmentTelemetry(samples: [], clicks: [], recordedDuration: 0)
                self.state = .paused(accumulated: self.accumulatedTime)
                if let rec = self.recorder {
                    self.recorder = nil
                    do {
                        let segURL = try await rec.stop()
                        self.completedSegments.append((url: segURL, telemetry: segTelemetry))
                    } catch {
                        // Never silently lose footage on pause failure: preserve any partial file on disk and warn the user.
                        let partialExists = FileManager.default.fileExists(atPath: rec.outputURL.path)
                            && ((try? rec.outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
                        let preserved = partialExists ? [rec.outputURL] : []
                        let detail = partialExists
                            ? "The paused segment did not finalize cleanly (\(error.localizedDescription)). The partial segment was preserved so you can recover it."
                            : "The paused segment could not be saved (\(error.localizedDescription)). Earlier segments remain safe."
                        self.onWarning?("Segment Pause Warning", detail, preserved)
                    }
                }
                self.controlBar?.update(elapsed: self.accumulatedTime, paused: true)
            case .paused:
                guard let request = self.currentRequest else { return }
                do {
                    try await self.startNextSegment(request: request)
                    self.cursorRecorder?.startSegment()
                    self.state = .recording(since: Date())
                    self.controlBar?.update(elapsed: self.accumulatedTime, paused: false)
                } catch {
                    self.onWarning?("Could Not Resume Recording", error.localizedDescription, [])
                }
            default:
                break
            }
        }
        pauseTransitionTask = task
        await task.value
        if pauseTransitionTask == task { pauseTransitionTask = nil }
    }

    func discardActiveRecording() async {
        if let pending = pauseTransitionTask { await pending.value }
        guard isRecording else { return }
        state = .finishing
        if let rec = recorder { await rec.cancel() }
        recorder = nil
        removeCompletedSegments()
        cleanUp()
        currentRequest = nil
        state = .idle
    }

    private func recorderInterrupted() {
        if isRecording {
            onInterrupted?()
        } else {
            interruptedDuringStart = true
        }
    }

    private func chooseRegion(in content: SCShareableContent) async throws -> (SCDisplay, CGRect) {
        guard !content.displays.isEmpty else { throw ScreenshotError.noDisplay }
        let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: settings.includePinnedInCaptures)
        let displays = try await CaptureEngine.captureAll(content.displays, excludingWindows: excluded)
        try checkCancelled()
        let controller = SelectionOverlayController(
            displays: displays,
            windows: CaptureEngine.windowCandidates(in: content),
            mode: .area,
            areaHint: "Drag over the area to record",
            returnsRegion: true
        )
        overlay = controller
        defer { overlay = nil }
        guard case .region(let rect, let displayID) = await controller.run(),
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenshotError.cancelled
        }
        guard let snapped = RecordingGeometry.sourceRect(rect, displaySize: display.frame.size) else {
            throw RecordingError.failed("That area is too small to record. Drag over a larger area.")
        }
        return (display, snapped)
    }

    private func chooseWindow(in content: SCShareableContent) async throws -> (SCWindow, SCDisplay) {
        guard !content.displays.isEmpty else { throw ScreenshotError.noDisplay }
        let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: settings.includePinnedInCaptures)
        let displays = try await CaptureEngine.captureAll(content.displays, excludingWindows: excluded)
        try checkCancelled()
        let controller = SelectionOverlayController(
            displays: displays,
            windows: CaptureEngine.windowCandidates(in: content),
            mode: .window,
            areaHint: "Click the window to record",
            returnsRegion: false
        )
        overlay = controller
        defer { overlay = nil }
        guard case .window(let candidate, _) = await controller.run() else {
            throw ScreenshotError.cancelled
        }
        let display = content.displays.first { $0.frame.intersects(candidate.frame) } ?? content.displays[0]
        return (candidate.window, display)
    }

    func stop() async throws -> URL {
        // Wait for any in-flight Pause/Resume segment transition before inspecting `recorder`
        // or `completedSegments`, so clicking Stop immediately after Pause never drops a segment.
        if let pending = pauseTransitionTask { await pending.value }
        guard isRecording else { throw ScreenshotError.cancelled }
        state = .finishing
        let trailingTelemetry = cursorRecorder?.finishSegment()
        let sourceSize = cursorRecorder?.currentSourceSize ?? .zero
        let cursorHidden = cursorRecorder?.cursorHiddenInVideo ?? false
        defer {
            cleanUp()
            self.recorder = nil
            self.currentRequest = nil
            state = .idle
        }

        if let rec = recorder {
            recorder = nil
            do {
                let finalSeg = try await rec.stop()
                let segTel = trailingTelemetry ?? CursorSegmentTelemetry(samples: [], clicks: [], recordedDuration: 0)
                completedSegments.append((url: finalSeg, telemetry: segTel))
            } catch {
                // If earlier paused segments already succeeded, do not throw them away when a brief
                // trailing segment captured no frames; preserve earlier footage and warn if needed.
                if completedSegments.isEmpty {
                    throw error
                }
                let partialExists = FileManager.default.fileExists(atPath: rec.outputURL.path)
                    && ((try? rec.outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
                let preserved = partialExists ? [rec.outputURL] : []
                onWarning?(
                    "Trailing Segment Skipped",
                    "The final resumed segment did not contain new frames (\(error.localizedDescription)). Your earlier recorded segments were kept.",
                    preserved
                )
            }
        }
        guard !completedSegments.isEmpty else {
            throw RecordingError.failed("The recording ended before anything was captured.")
        }

        // Measure each finalized segment's real AVFoundation media duration and first-frame offset
        // so cursor telemetry aligns cleanly across pauses with zero drift.
        var assembledInput: [(telemetry: CursorSegmentTelemetry, mediaDuration: Double, videoStartOffset: Double)] = []
        for seg in completedSegments {
            let asset = AVURLAsset(url: seg.url)
            let mediaDur = (try? await asset.load(.duration).seconds) ?? seg.telemetry.recordedDuration
            let startOffset = (try? await asset.loadTracks(withMediaType: .video).first?.load(.timeRange).start.seconds) ?? 0
            assembledInput.append((
                telemetry: seg.telemetry,
                mediaDuration: mediaDur.isFinite ? max(0, mediaDur) : seg.telemetry.recordedDuration,
                videoStartOffset: startOffset.isFinite ? max(0, startOffset) : 0
            ))
        }
        let telemetry = CursorTelemetry.assemble(
            segments: assembledInput,
            sourceWidth: sourceSize.width,
            sourceHeight: sourceSize.height,
            cursorHiddenInVideo: cursorHidden
        )

        let finalURL: URL
        if completedSegments.count == 1 {
            finalURL = completedSegments[0].url
            completedSegments = []
        } else {
            let urls = completedSegments.map(\.url)
            let merged = AppSettings.uniqueFileURL(in: Self.recordingsFolder, base: AppSettings.recordingBaseName(), fileExtension: "mov")
            do {
                try await VideoExporter.concatenateSegments(urls, to: merged)
                removeCompletedSegments()
                finalURL = merged
            } catch {
                // Preserve every recorded segment on disk for user recovery instead of discarding them!
                completedSegments = []
                throw RecordingError.concatenationFailed(segments: urls, underlying: error.localizedDescription)
            }
        }
        telemetry.save(alongside: finalURL)
        return finalURL
    }

    func cancel() {
        cancelRequested = true
        overlay?.cancel()
        RecordingCountdown.cancel()
    }

    func abandon() {
        cancel()
        cleanUp()
        if let recorder { try? FileManager.default.removeItem(at: recorder.outputURL) }
        removeCompletedSegments()
    }

    private func removeCompletedSegments() {
        for seg in completedSegments { try? FileManager.default.removeItem(at: seg.url) }
        completedSegments = []
    }

    private func checkCancelled() throws {
        if cancelRequested { throw ScreenshotError.cancelled }
    }

    private func cleanUp() {
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        barTimer?.invalidate()
        barTimer = nil
        controlBar?.close()
        controlBar = nil
        keystrokeOverlay?.stop()
        keystrokeOverlay = nil
        clickOverlay?.stop()
        clickOverlay = nil
        cursorRecorder?.stop()
        cursorRecorder = nil
        camera?.close()
        camera = nil
        frame?.close()
        frame = nil
        if hidDesktopIcons {
            DesktopIconHider.shared.endTemporaryHide()
            hidDesktopIcons = false
        }
        #if !APPSTORE
        if triggeredDND, !settings.dndShortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            runDNDShortcut(named: settings.dndShortcutName)
            triggeredDND = false
        }
        #endif
    }

    #if !APPSTORE
    private func runDNDShortcut(named name: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        proc.arguments = ["run", name]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
    }
    #endif

    static func removeLeftovers(olderThan age: TimeInterval = 24 * 60 * 60) {
        let manager = FileManager.default
        let cutoff = Date().addingTimeInterval(-age)
        for folder in [recordingsFolder, recordingsFolder.appendingPathComponent("Exports")] {
            guard let items = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for item in items where item.lastPathComponent != "Exports" {
                let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if modified < cutoff { try? manager.removeItem(at: item) }
            }
        }
    }
}
