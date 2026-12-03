//
//  VideoEditor.swift
//  QuickShot
//

import AVKit
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum StudioInspectorTab: String, CaseIterable, Identifiable {
    case background = "Background"
    case zoom = "Zoom"
    case cursor = "Cursor"
    var id: String { rawValue }
}

/// Full Studio Mode Video Editor model: playback, trim, multi-cut, Smart Zooms,
/// smoothed custom cursor & click ripples, 20-background framing, platform aspect ratios,
/// motion blur, and hardware-accelerated MP4/MOV/GIF export.
@MainActor
final class VideoEditorModel: ObservableObject {
    let sourceURL: URL
    let player: AVPlayer
    let baseName: String
    let telemetry: CursorTelemetry?
    private let smoothedCacheLock = NSLock()

    @Published private(set) var duration: Double = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var naturalSize: CGSize = CGSize(width: 1280, height: 720)
    @Published private(set) var isPlaying = false
    @Published private(set) var hasAudio = false
    @Published var studioConfig: StudioEditConfig
    @Published var outputFormat: VideoFormat
    @Published var selectedZoomID: UUID?
    @Published var inspectorTab: StudioInspectorTab = .background
    @Published var showInspector = true
    @Published private(set) var isBusy = false
    @Published private(set) var isTrimming = false
    @Published private(set) var progress: Double?
    @Published var statusMessage: String?
    @Published private(set) var hasUnsavedChanges = true
    @Published private(set) var isLoaded = false
    /// Live rendered Studio preview frame when Studio visual effects are enabled.
    @Published var liveCameraState = StudioCameraState(scale: 1, focusX: 0.5, focusY: 0.5, velocity: 0, motionAngle: 0)
    @Published var liveCursorPoint: (x: CGFloat, y: CGFloat, isPressed: Bool)?

    weak var playerView: AVPlayerView?
    private let settings: AppSettings
    private var lastExport: (key: ExportKey, url: URL)?
    private var exportFolders: [URL] = []
    private var timeObserver: Any?
    private var smoothedSamples: [CursorSample] = []

    struct ExportRequest: Hashable {
        let format: VideoFormat
        let gifFrameRate: Int
        let gifWidth: Int
        let studio: StudioEditConfig
    }

    private struct ExportKey: Hashable {
        let request: ExportRequest
    }

    init(url: URL, settings: AppSettings, preferredFormat: VideoFormat? = nil) {
        sourceURL = url
        baseName = url.deletingPathExtension().lastPathComponent
        player = AVPlayer(url: url)
        self.settings = settings
        self.outputFormat = preferredFormat ?? settings.videoFormat
        let loadedTelemetry = CursorTelemetry.load(alongside: url)
        self.telemetry = loadedTelemetry

        var initial = StudioEditConfig()
        initial.cursorEnabled = settings.recordShowCursor
        initial.clickEnabled = settings.recordShowsClicks
        initial.clickColor = settings.clickColor
        initial.clickSize = settings.clickSize
        initial.clickStyle = settings.clickStyle
        initial.clickAnimated = settings.clickAnimated
        initial.outputFrameRate = settings.recordingFrameRate
        initial.outputQuality = settings.recordingQuality
        self.studioConfig = initial

        refreshSmoothedSamples()
        installTimeObserver()
        Task { await load() }
    }

    deinit {
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
        }
    }

    var isTrimmed: Bool {
        studioConfig.trimStart > 0.01
            || (duration > 0 && studioConfig.trimEnd < duration - 0.01)
            || !studioConfig.cuts.isEmpty
    }

    var keptRanges: [(start: Double, end: Double)] {
        StudioTimelineEngine.keptSourceRanges(
            duration: duration,
            trimStart: studioConfig.trimStart,
            trimEnd: studioConfig.trimEnd,
            cuts: studioConfig.cuts
        )
    }

    var selectedDuration: Double {
        StudioTimelineEngine.totalKeptDuration(ranges: keptRanges)
    }

    func refreshSmoothedSamples() {
        smoothedSamples = telemetry.map { CursorSmoother.smooth($0.samples, strength: studioConfig.cursorSmoothing) } ?? []
        updateLiveOverlay(at: currentTime)
    }

    private func installTimeObserver() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let secs = time.seconds.isFinite ? max(0, time.seconds) : 0
                self.currentTime = secs
                self.isPlaying = self.player.rate > 0
                self.updateLiveOverlay(at: secs)
            }
        }
    }

    private func updateLiveOverlay(at time: Double) {
        liveCameraState = StudioTimelineEngine.cameraState(
            at: time,
            segments: studioConfig.zoomSegments,
            smoothedSamples: smoothedSamples
        )
        let shouldShowCursor = studioConfig.cursorEnabled
            && studioConfig.cursorStyle != .hidden
            && !smoothedSamples.isEmpty
            && (telemetry?.cursorHiddenInVideo == true || studioConfig.cursorStyle == .ring || studioConfig.cursorStyle == .spotlight)
        liveCursorPoint = shouldShowCursor ? CursorSmoother.position(at: time, in: smoothedSamples) : nil
    }

    private func load() async {
        let asset = AVURLAsset(url: sourceURL)
        do {
            let seconds = try await asset.load(.duration).seconds
            let audio = try await asset.loadTracks(withMediaType: .audio)
            if let video = try await asset.loadTracks(withMediaType: .video).first {
                let sz = try await video.load(.naturalSize).applying(video.load(.preferredTransform))
                naturalSize = CGSize(width: max(2, abs(sz.width)), height: max(2, abs(sz.height)))
            }
            guard seconds.isFinite, seconds > 0 else { throw VideoExportError.emptyRange }
            duration = seconds
            studioConfig.trimEnd = seconds
            hasAudio = !audio.isEmpty
            isLoaded = true
        } catch {
            statusMessage = "QuickShot could not open this recording."
        }
    }

    // MARK: Playback & Timeline Edits

    func togglePlayPause() {
        if player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            if currentTime >= max(0, duration - 0.05) { seek(to: studioConfig.trimStart) }
            player.play()
            isPlaying = true
        }
    }

    func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), max(0, duration))
        currentTime = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateLiveOverlay(at: clamped)
    }

    func beginTrim() {
        guard isLoaded, let playerView, playerView.canBeginTrimming else { return }
        isTrimming = true
        playerView.beginTrimming { [weak self] result in
            MainActor.assumeIsolated {
                self?.isTrimming = false
                guard result == .okButton else { return }
                self?.readTrim()
            }
        }
    }

    func resetTrim() {
        player.currentItem?.reversePlaybackEndTime = .invalid
        player.currentItem?.forwardPlaybackEndTime = .invalid
        studioConfig.trimStart = 0
        studioConfig.trimEnd = duration
        studioConfig.cuts = []
        statusMessage = nil
    }

    private func readTrim() {
        guard let item = player.currentItem else { return }
        let start = item.reversePlaybackEndTime
        let end = item.forwardPlaybackEndTime
        studioConfig.trimStart = start.isValid && start.isNumeric ? max(0, start.seconds) : 0
        studioConfig.trimEnd = end.isValid && end.isNumeric ? min(duration, end.seconds) : duration
        statusMessage = nil
    }

    /// Cuts out a middle mistake segment around the playhead (default 1.5s, adjustable on timeline).
    func addCutAtPlayhead() {
        guard duration >= 0.6 else { return }
        let span = min(1.5, max(0.3, duration * 0.15))
        let start = max(studioConfig.trimStart + 0.05, min(currentTime, studioConfig.trimEnd - span - 0.05))
        let end = min(studioConfig.trimEnd - 0.05, start + span)
        guard end - start >= 0.1 else { return }
        studioConfig.cuts.append(StudioCutRange(start: start, end: end))
        statusMessage = "Added middle cut (\(RecordingGeometry.timecode(start))–\(RecordingGeometry.timecode(end)))."
    }

    func removeCut(id: UUID) {
        studioConfig.cuts.removeAll { $0.id == id }
    }

    func autoGenerateSmartZooms() {
        guard let telemetry, !telemetry.clicks.isEmpty else {
            statusMessage = "No recorded click telemetry found — use + Add Zoom to place zooms manually."
            return
        }
        let generated = StudioTimelineEngine.autoGenerateSmartZooms(from: telemetry, duration: duration)
        studioConfig.zoomSegments = generated
        selectedZoomID = generated.first?.id
        statusMessage = "Generated \(generated.count) Smart Zoom\(generated.count == 1 ? "" : "s") from clicks."
        updateLiveOverlay(at: currentTime)
    }

    func addSmartZoomAtPlayhead() {
        guard duration >= 0.5 else { return }
        let span = min(2.4, max(0.8, duration * 0.25))
        let start = max(0, min(currentTime, duration - span))
        let end = min(duration, start + span)
        let focus = CursorSmoother.position(at: currentTime, in: smoothedSamples)
        let seg = SmartZoomSegment(
            start: start,
            end: end,
            scale: 1.85,
            focusX: focus?.x ?? 0.5,
            focusY: focus?.y ?? 0.5,
            followCursor: focus != nil
        )
        studioConfig.zoomSegments.append(seg)
        selectedZoomID = seg.id
        updateLiveOverlay(at: currentTime)
    }

    func removeSmartZoom(id: UUID) {
        studioConfig.zoomSegments.removeAll { $0.id == id }
        if selectedZoomID == id { selectedZoomID = studioConfig.zoomSegments.first?.id }
        updateLiveOverlay(at: currentTime)
    }

    // MARK: Export

    var summary: String {
        var parts = [RecordingGeometry.timecode(selectedDuration) + (isTrimmed ? " of " + RecordingGeometry.timecode(duration) : "")]
        if studioConfig.background.enabled { parts.append(studioConfig.background.aspectRatio.shortTitle) }
        if !studioConfig.zoomSegments.isEmpty { parts.append("\(studioConfig.zoomSegments.count) zoom\(studioConfig.zoomSegments.count == 1 ? "" : "s")") }
        switch outputFormat {
        case .mp4, .mov:
            parts.append(hasAudio ? (studioConfig.includesAudio ? "with sound" : "muted") : "no sound")
        case .gif:
            parts.append("\(settings.gifFrameRate) fps, \(GIFOptions.widthTitle(settings.gifMaxWidth).lowercased())")
        }
        return parts.joined(separator: " · ")
    }

    func currentRequest() -> ExportRequest {
        var cfg = studioConfig
        cfg.includesAudio = cfg.includesAudio && hasAudio && outputFormat.isMovie
        return ExportRequest(
            format: outputFormat,
            gifFrameRate: settings.gifFrameRate,
            gifWidth: settings.gifMaxWidth,
            studio: cfg
        )
    }

    func export(_ request: ExportRequest) async throws -> URL {
        guard isLoaded else { throw VideoExportError.failed("The recording is still opening.") }
        let format = request.format
        let key = ExportKey(request: request)
        if let lastExport, lastExport.key == key, FileManager.default.fileExists(atPath: lastExport.url.path) {
            return lastExport.url
        }

        let folder = RecordingController.recordingsFolder.appendingPathComponent("Exports/\(UUID().uuidString)", isDirectory: true)
        let destination = folder.appendingPathComponent(baseName).appendingPathExtension(format.fileExtension)

        progress = 0
        statusMessage = format == .gif ? "Rendering Studio GIF…" : "Rendering \(format.shortTitle)…"
        defer { progress = nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            exportFolders.append(folder)
            let relay = ProgressRelay { [weak self] fraction in self?.progress = fraction }
            switch format {
            case .mp4:
                try await StudioVideoRenderer.exportStudioMovie(
                    from: sourceURL, config: request.studio, telemetry: telemetry,
                    fileType: .mp4, to: destination
                ) { relay.send($0) }
            case .mov:
                try await StudioVideoRenderer.exportStudioMovie(
                    from: sourceURL, config: request.studio, telemetry: telemetry,
                    fileType: .mov, to: destination
                ) { relay.send($0) }
            case .gif:
                try await StudioVideoRenderer.exportStudioGIF(
                    from: sourceURL, config: request.studio, telemetry: telemetry,
                    frameRate: request.gifFrameRate, maxWidth: request.gifWidth, to: destination
                ) { relay.send($0) }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            statusMessage = error.localizedDescription
            throw error
        }
        statusMessage = nil
        lastExport = (key, destination)
        return destination
    }

    func markSaved() { hasUnsavedChanges = false }

    func beginWork() -> Bool {
        guard isLoaded, !isBusy else { return false }
        isBusy = true
        return true
    }

    func endWork() {
        isBusy = false
        progress = nil
    }

    func removeExports() {
        let onClipboard = (NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
        for folder in exportFolders {
            let inUse = onClipboard.contains { $0.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") }
            if !inUse { try? FileManager.default.removeItem(at: folder) }
        }
        exportFolders = []
        lastExport = nil
    }

    func fileSizeDescription(of url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

private final class ProgressRelay: @unchecked Sendable {
    private let apply: @MainActor (Double) -> Void
    init(_ apply: @escaping @MainActor (Double) -> Void) { self.apply = apply }
    nonisolated func send(_ value: Double) { Task { @MainActor in self.apply(value) } }
}

struct VideoEditorCommands {
    var copy: () -> Void
    var save: (_ askWhere: Bool) -> Void
    var share: (_ anchor: NSView) -> Void
    var close: () -> Void
}

struct VideoEditorView: View {
    @ObservedObject var model: VideoEditorModel
    @ObservedObject var settings: AppSettings
    let commands: VideoEditorCommands

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    previewStage
                    Divider()
                    timelineStrip
                }
                if model.showInspector {
                    Divider()
                    studioInspector
                }
            }
            Divider()
            VStack(spacing: 8) {
                editRow
                actionRow
            }
            .padding(12)
            .disabled(model.isBusy || model.isTrimming)
        }
    }

    // MARK: - Live Studio Preview Stage

    private var previewStage: some View {
        GeometryReader { proxy in
            let targetRatio = previewAspectRatio
            let availW = max(200, proxy.size.width - 28)
            let availH = max(160, proxy.size.height - 28)
            let stageW = min(availW, availH * targetRatio)
            let stageH = stageW / max(0.1, targetRatio)
            let pad = model.studioConfig.background.enabled ? min(44, model.studioConfig.background.padding * 0.45) : 0
            let cornerR = model.studioConfig.background.enabled ? model.studioConfig.background.cornerRadius * 0.6 : 0

            ZStack {
                Color(nsColor: .windowBackgroundColor)

                ZStack {
                    if model.studioConfig.background.enabled {
                        StudioBackgroundBackdrop(fill: model.studioConfig.background.fill)
                    } else {
                        Color.black
                    }

                    PlayerView(model: model)
                        .scaleEffect(model.liveCameraState.scale, anchor: UnitPoint(x: model.liveCameraState.focusX, y: model.liveCameraState.focusY))
                        .overlay {
                            if let cur = model.liveCursorPoint {
                                GeometryReader { g in
                                    Circle()
                                        .fill(Color.yellow.opacity(model.studioConfig.cursorStyle == .spotlight ? 0.45 : 0.25))
                                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                        .frame(width: 18 * model.studioConfig.cursorSize, height: 18 * model.studioConfig.cursorSize)
                                        .position(x: cur.x * g.size.width, y: cur.y * g.size.height)
                                }
                                .allowsHitTesting(false)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: cornerR))
                        .shadow(
                            color: .black.opacity(model.studioConfig.background.enabled ? model.studioConfig.background.shadowOpacity : 0),
                            radius: model.studioConfig.background.enabled ? model.studioConfig.background.shadowRadius * 0.5 : 0,
                            y: 6
                        )
                        .padding(pad)
                }
                .frame(width: stageW, height: stageH)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, minHeight: 300)
    }

    private var previewAspectRatio: CGFloat {
        if model.studioConfig.background.enabled, let explicit = model.studioConfig.background.aspectRatio.ratio {
            return explicit
        }
        return max(0.25, model.naturalSize.width / max(1, model.naturalSize.height))
    }

    // MARK: - Visual Multi-Track Studio Timeline

    private var timelineStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { model.togglePlayPause() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.space, modifiers: [])

                Text("\(RecordingGeometry.timecode(model.currentTime)) / \(RecordingGeometry.timecode(model.duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Button { model.addCutAtPlayhead() } label: {
                    Label("Cut Here", systemImage: "scissors")
                }
                .controlSize(.small)
                .disabled(!model.isLoaded)
                .help("Cut out a mistake around the playhead")

                Button { model.addSmartZoomAtPlayhead() } label: {
                    Label("Add Zoom", systemImage: "plus.magnifyingglass")
                }
                .controlSize(.small)
                .disabled(!model.isLoaded)

                Button { model.autoGenerateSmartZooms() } label: {
                    Label("Auto Smart Zooms", systemImage: "sparkles")
                }
                .controlSize(.small)
                .disabled(!model.isLoaded)
                .help("Automatically place smooth zooms around recorded clicks")
            }

            // Visual timeline bar (Trim + Cuts + Zoom pills + Playhead)
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let dur = max(0.01, model.duration)
                ZStack(alignment: .leading) {
                    // Base video track
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.16))
                        .frame(height: 22)

                    // Active trim window
                    let trimX = CGFloat(model.studioConfig.trimStart / dur) * w
                    let trimW = max(4, CGFloat((model.studioConfig.trimEnd - model.studioConfig.trimStart) / dur) * w)
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.accentColor.opacity(0.22))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor.opacity(0.6), lineWidth: 1))
                        .frame(width: trimW, height: 22)
                        .offset(x: trimX)

                    // Middle cuts (red)
                    ForEach(model.studioConfig.cuts) { cut in
                        let cx = CGFloat(cut.start / dur) * w
                        let cw = max(4, CGFloat((cut.end - cut.start) / dur) * w)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.red.opacity(0.55))
                            .frame(width: cw, height: 22)
                            .offset(x: cx)
                            .help("Cut \(RecordingGeometry.timecode(cut.start))–\(RecordingGeometry.timecode(cut.end)) (click to remove)")
                            .onTapGesture { model.removeCut(id: cut.id) }
                    }

                    // Smart Zoom track row below
                    ForEach(model.studioConfig.zoomSegments) { seg in
                        let zx = CGFloat(seg.start / dur) * w
                        let zw = max(14, CGFloat((seg.end - seg.start) / dur) * w)
                        let selected = model.selectedZoomID == seg.id
                        RoundedRectangle(cornerRadius: 4)
                            .fill(selected ? Color.blue : Color.blue.opacity(0.65))
                            .overlay(
                                Text(String(format: "%.1f×", seg.scale))
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                            .frame(width: zw, height: 16)
                            .offset(x: zx, y: 26)
                            .onTapGesture {
                                model.selectedZoomID = seg.id
                                model.inspectorTab = .zoom
                                model.showInspector = true
                            }
                    }

                    // Playhead line
                    Rectangle()
                        .fill(Color.primary)
                        .frame(width: 2, height: 46)
                        .offset(x: CGFloat(model.currentTime / dur) * w)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = min(max(0, value.location.x / w), 1)
                            model.seek(to: Double(frac) * dur)
                        }
                )
            }
            .frame(height: 48)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Studio Inspector Sidebar

    private var studioInspector: some View {
        VStack(spacing: 0) {
            Picker("Studio Tab", selection: $model.inspectorTab) {
                ForEach(StudioInspectorTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            Divider()

            switch model.inspectorTab {
            case .background:
                BackgroundToolPanel(config: $model.studioConfig.background, settings: settings, showAutoBalance: false)
            case .zoom:
                zoomInspector
            case .cursor:
                cursorInspector
            }
        }
        .frame(width: 274)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var zoomInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Smart Zooms").font(.headline)
                    Spacer()
                    Button("Auto") { model.autoGenerateSmartZooms() }.controlSize(.small)
                    Button("+") { model.addSmartZoomAtPlayhead() }.controlSize(.small)
                }

                if model.studioConfig.zoomSegments.isEmpty {
                    Text("Add Smart Zooms to smoothly zoom in and track the cursor on important actions.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach($model.studioConfig.zoomSegments) { $seg in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("\(RecordingGeometry.timecode(seg.start))–\(RecordingGeometry.timecode(seg.end))")
                                    .font(.caption.bold().monospacedDigit())
                                Spacer()
                                Text(String(format: "%.2f×", seg.scale))
                                    .font(.caption.monospacedDigit())
                                Button { model.removeSmartZoom(id: seg.id) } label: {
                                    Image(systemName: "trash").font(.caption)
                                }
                                .buttonStyle(.borderless)
                            }
                            Slider(value: $seg.scale, in: 1.2...3.0).controlSize(.small)
                            Toggle("Follow cursor", isOn: $seg.followCursor).controlSize(.small)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(model.selectedZoomID == seg.id ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08))
                        )
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Motion Blur").font(.headline)
                        Spacer()
                        Text("\(Int((model.studioConfig.motionBlurIntensity * 100).rounded()))%")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Slider(value: $model.studioConfig.motionBlurIntensity, in: 0...1)
                        .controlSize(.small)
                    Text("Adds cinematic motion blur during fast zooms and pans.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if !model.studioConfig.cuts.isEmpty {
                    Divider()
                    Text("Cut Segments").font(.headline)
                    ForEach(model.studioConfig.cuts) { cut in
                        HStack {
                            Text("\(RecordingGeometry.timecode(cut.start)) – \(RecordingGeometry.timecode(cut.end))")
                                .font(.caption.monospacedDigit())
                            Spacer()
                            Button("Remove") { model.removeCut(id: cut.id) }.controlSize(.mini)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private var cursorInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cursor Refinement").font(.headline)
                if model.telemetry == nil {
                    Text("Cursor telemetry was not captured for this clip.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Toggle("Enable Studio Cursor", isOn: $model.studioConfig.cursorEnabled)
                        .onChange(of: model.studioConfig.cursorEnabled) { _, _ in model.refreshSmoothedSamples() }
                    Picker("Style", selection: $model.studioConfig.cursorStyle) {
                        ForEach(StudioCursorStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .controlSize(.small)
                    .onChange(of: model.studioConfig.cursorStyle) { _, _ in model.refreshSmoothedSamples() }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Smooth Movement").font(.caption)
                            Spacer()
                            Text("\(Int((model.studioConfig.cursorSmoothing * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Slider(value: $model.studioConfig.cursorSmoothing, in: 0...1)
                            .controlSize(.small)
                            .onChange(of: model.studioConfig.cursorSmoothing) { _, _ in model.refreshSmoothedSamples() }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Cursor Size").font(.caption)
                            Spacer()
                            Text(String(format: "%.1f×", model.studioConfig.cursorSize)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Slider(value: $model.studioConfig.cursorSize, in: 0.5...3.0).controlSize(.small)
                    }

                    Divider()
                    Text("Click Effects").font(.headline)
                    Toggle("Highlight clicks", isOn: $model.studioConfig.clickEnabled)
                    if model.studioConfig.clickEnabled {
                        ColorPicker("Click Color", selection: Binding(
                            get: { model.studioConfig.clickColor.swiftUIColor },
                            set: { model.studioConfig.clickColor = CodableColor(nsColor: NSColor($0)) }
                        ))
                        .controlSize(.small)
                        Picker("Style", selection: $model.studioConfig.clickStyle) {
                            ForEach(ClickHighlightStyle.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                        Slider(value: $model.studioConfig.clickSize, in: 16...80).controlSize(.small)
                        Toggle("Animate ripple", isOn: $model.studioConfig.clickAnimated).controlSize(.small)
                    }
                }
            }
            .padding(12)
        }
    }

    // MARK: - Edit & Action Bars

    private var editRow: some View {
        HStack(spacing: 12) {
            Button(action: model.beginTrim) {
                Label("Trim", systemImage: "timeline.selection")
            }
            .disabled(!model.isLoaded)
            .keyboardShortcut("t", modifiers: .command)

            if model.isTrimmed {
                Button("Reset", action: model.resetTrim)
            }

            Toggle("Sound", isOn: $model.studioConfig.includesAudio)
                .toggleStyle(.checkbox)
                .disabled(!model.hasAudio || model.outputFormat == .gif)

            Button {
                withAnimation(.easeInOut(duration: 0.15)) { model.showInspector.toggle() }
            } label: {
                Label("Studio", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .tint(model.showInspector ? .accentColor : nil)

            Spacer(minLength: 8)

            Picker("Format", selection: $model.outputFormat) {
                Text("MP4").tag(VideoFormat.mp4)
                Text("MOV").tag(VideoFormat.mov)
                Text("GIF").tag(VideoFormat.gif)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            if model.outputFormat == .gif {
                Picker("Frame rate", selection: $settings.gifFrameRate) {
                    ForEach(GIFOptions.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                }
                .labelsHidden().fixedSize()
                Picker("Size", selection: $settings.gifMaxWidth) {
                    ForEach(GIFOptions.widths, id: \.self) { Text(GIFOptions.widthTitle($0)).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button("Close", action: commands.close)
                .keyboardShortcut(.cancelAction)
            if model.isBusy {
                if let progress = model.progress {
                    ProgressView(value: progress).frame(width: 90)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            Text(model.statusMessage ?? model.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Group {
                ShareAnchorButton(controlSize: .regular) { view in commands.share(view) }
                    .help("Share exported video via macOS Share Sheet")
                Button("Copy") { commands.copy() }
                    .keyboardShortcut("c", modifiers: .command)
                Button("Save As…") { commands.save(true) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Save") { commands.save(false) }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
            }
            .disabled(!model.isLoaded)
        }
    }
}

private struct StudioBackgroundBackdrop: View {
    let fill: BackgroundFill
    var body: some View {
        switch fill {
        case .transparent: Color.clear
        case .solid(let c): c.swiftUIColor
        case .gradient(let colors, _):
            LinearGradient(colors: colors.map(\.swiftUIColor), startPoint: .topLeading, endPoint: .bottomTrailing)
        case .mesh(let tl, let tr, let bl, let br):
            LinearGradient(colors: [tl.swiftUIColor, tr.swiftUIColor, br.swiftUIColor, bl.swiftUIColor], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .image(let path):
            if let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                Color.black
            }
        }
    }
}

private struct PlayerView: NSViewRepresentable {
    let model: VideoEditorModel

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = model.player
        view.controlsStyle = .inline
        view.showsFrameSteppingButtons = true
        view.showsFullScreenToggleButton = false
        view.videoGravity = .resizeAspect
        model.playerView = view
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

final class VideoEditorWindowController: NSWindowController, NSWindowDelegate {
    private let model: VideoEditorModel
    private let settings: AppSettings
    private var discardConfirmed = false
    var onExportedMedia: ((_ url: URL, _ format: VideoFormat, _ duration: Double, _ size: CGSize) -> Void)?
    var onClose: (() -> Void)?

    init(recording url: URL, settings: AppSettings, preferredFormat: VideoFormat? = nil) {
        model = VideoEditorModel(url: url, settings: settings, preferredFormat: preferredFormat)
        self.settings = settings

        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: min(1_180, visible.width - 40), height: min(780, visible.height - 60)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "QuickShot — Studio Video Editor"
        window.minSize = NSSize(width: 860, height: 520)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: VideoEditorView(
            model: model,
            settings: settings,
            commands: VideoEditorCommands(
                copy: { [weak self] in self?.copy() },
                save: { [weak self] askWhere in self?.save(askWhere: askWhere) },
                share: { [weak self] anchor in self?.share(from: anchor) },
                close: { [weak self] in self?.window?.performClose(nil) }
            )
        ))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        model.player.play()
    }

    var hasUnsavedRecording: Bool { model.hasUnsavedChanges }
    var isBusy: Bool { model.isBusy }

    func discardAndClose() {
        discardConfirmed = true
        window?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.isBusy {
            NSSound.beep()
            model.statusMessage = "Wait for the copy or save to finish, then close."
            return false
        }
        guard model.hasUnsavedChanges, !discardConfirmed else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard this recording?"
        alert.informativeText = "It has not been copied or saved."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.discardConfirmed = true
            sender.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        model.player.pause()
        model.player.replaceCurrentItem(with: nil)
        let tempRoot = RecordingController.recordingsFolder.standardizedFileURL.path + "/"
        if model.sourceURL.standardizedFileURL.path.hasPrefix(tempRoot) {
            try? FileManager.default.removeItem(at: model.sourceURL)
            try? FileManager.default.removeItem(at: CursorTelemetry.sidecarURL(for: model.sourceURL))
        }
        model.removeExports()
        onClose?()
        onClose = nil
    }

    // MARK: Commands

    private func share(from anchor: NSView) {
        let request = model.currentRequest()
        guard model.beginWork() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.model.endWork() }
            guard let url = try? await self.model.export(request) else { return }
            self.model.markSaved()
            self.onExportedMedia?(url, request.format, self.model.selectedDuration, self.model.naturalSize)
            let picker = NSSharingServicePicker(items: [url])
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    private func copy() {
        let request = model.currentRequest()
        let format = request.format
        guard model.beginWork() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.model.endWork() }
            guard let url = try? await self.model.export(request) else { return }
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if format == .gif, let data = try? Data(contentsOf: url) {
                item.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
            }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.writeObjects([item]) {
                self.model.markSaved()
                self.onExportedMedia?(url, format, self.model.selectedDuration, self.model.naturalSize)
                HUD.show(format == .gif ? "Copied GIF (\(self.model.fileSizeDescription(of: url)))" : "Copied \(format.shortTitle)",
                         symbol: "doc.on.clipboard.fill")
            } else {
                self.model.statusMessage = "QuickShot could not copy the file."
            }
        }
    }

    private func save(askWhere: Bool) {
        let request = model.currentRequest()
        let format = request.format
        let base = model.baseName
        if !askWhere, settings.saveFolderURL != nil {
            guard model.beginWork() else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let exported = try? await self.model.export(request) else {
                    self.model.endWork()
                    return
                }
                self.model.statusMessage = "Saving…"
                let saved = try? await self.settings.withSaveFolder { folder -> URL in
                    let destination = AppSettings.uniqueFileURL(in: folder, base: base, fileExtension: format.fileExtension)
                    try await Self.placeInBackground(exported, at: destination)
                    return destination
                }
                self.model.statusMessage = nil
                self.model.endWork()
                if let destination = saved ?? nil {
                    self.onExportedMedia?(destination, format, self.model.selectedDuration, self.model.naturalSize)
                    self.finishSave(destination, message: "Saved to \(self.settings.saveFolderName ?? "folder")")
                } else {
                    self.save(askWhere: true)
                }
            }
            return
        }

        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.directoryURL = settings.saveFolderURL
            ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = "\(base).\(format.fileExtension)"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self, self.model.beginWork() else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.model.endWork() }
                guard let exported = try? await self.model.export(request) else { return }
                self.model.statusMessage = "Saving…"
                do {
                    try await Self.placeInBackground(exported, at: url)
                    self.model.statusMessage = nil
                    self.onExportedMedia?(url, format, self.model.selectedDuration, self.model.naturalSize)
                    self.finishSave(url, message: "Saved \(url.lastPathComponent)")
                } catch {
                    self.model.statusMessage = "Could not save: \(error.localizedDescription)"
                }
            }
        }
    }

    private static func placeInBackground(_ exported: URL, at destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try place(exported, at: destination)
        }.value
    }

    nonisolated private static func place(_ exported: URL, at destination: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: destination.path) else {
            try manager.copyItem(at: exported, to: destination)
            return
        }
        let replacementFolder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: replacementFolder) }
        let staged = replacementFolder.appendingPathComponent("QuickShot-save-\(UUID().uuidString)")
            .appendingPathExtension(destination.pathExtension)
        try manager.copyItem(at: exported, to: staged)
        _ = try manager.replaceItemAt(destination, withItemAt: staged)
    }

    private func finishSave(_ url: URL, message: String) {
        model.markSaved()
        if settings.copyPathMode {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
            HUD.show("Saved, path copied", symbol: "square.and.arrow.down.fill")
        } else {
            HUD.show(message, symbol: "square.and.arrow.down.fill")
        }
    }
}
