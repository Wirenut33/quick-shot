//
//  ScreenRecorder.swift
//  QuickShot
//

import AVFoundation
import ScreenCaptureKit

/// What to record and with which sound.
struct RecordingRequest {
    let display: SCDisplay
    /// Optional single window to record via desktopIndependentWindow filter.
    let window: SCWindow?
    /// Display points measured from the display's top-left corner. Nil records the whole display.
    let sourceRect: CGRect?
    let systemAudio: Bool
    let microphone: Bool
    /// Nil uses the system's default microphone.
    let microphoneID: String?
    let showsCursor: Bool
    let showsClicks: Bool
    let frameRate: Int
    let resolution: RecordingResolution
    let excludedWindows: [SCWindow]
    /// Optional pre-built process-level display filter (excluding QuickShot except included overlays).
    let displayFilter: SCContentFilter?

    init(
        display: SCDisplay,
        window: SCWindow? = nil,
        sourceRect: CGRect?,
        systemAudio: Bool,
        microphone: Bool,
        microphoneID: String?,
        showsCursor: Bool = true,
        showsClicks: Bool,
        frameRate: Int = 30,
        resolution: RecordingResolution = .native,
        excludedWindows: [SCWindow] = [],
        displayFilter: SCContentFilter? = nil
    ) {
        self.display = display
        self.window = window
        self.sourceRect = sourceRect
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.microphoneID = microphoneID
        self.showsCursor = showsCursor
        self.showsClicks = showsClicks
        self.frameRate = frameRate
        self.resolution = resolution
        self.excludedWindows = excludedWindows
        self.displayFilter = displayFilter
    }
}

enum RecordingError: LocalizedError {
    case microphoneDenied
    case cameraDenied
    case cameraUnavailable
    case failed(String)
    /// Multi-segment assembly failed, but every recorded segment file was preserved on disk for recovery.
    case concatenationFailed(segments: [URL], underlying: String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "QuickShot is not allowed to use the microphone. Allow it in System Settings › Privacy & Security › Microphone, or turn Microphone off in the QuickShot menu."
        case .cameraDenied:
            return "QuickShot is not allowed to use the camera. Allow it in System Settings › Privacy & Security › Camera, or turn Camera off in the QuickShot menu."
        case .cameraUnavailable:
            return "No camera is available. Connect one, or turn Camera off in the QuickShot menu."
        case .failed(let detail):
            return detail.isEmpty ? "The recording could not be made." : detail
        case .concatenationFailed(let segments, let underlying):
            return "QuickShot could not merge the \(segments.count) recording segments (\(underlying)). Your individual recording segments were preserved so no footage was lost."
        }
    }
}

/// Records one display, or part of it, straight to a QuickTime movie with
/// ScreenCaptureKit. The same code runs in the direct and App Store builds.
@MainActor
final class ScreenRecorder {
    let outputURL: URL
    /// Called once if the system ends the recording on its own, for example when the
    /// user chooses Stop in the menu bar's screen-sharing indicator.
    var onInterrupted: (() -> Void)?

    private var stream: SCStream?
    private var activeDisplay: SCDisplay?
    private var isWindowRecording = false
    private var events: RecordingEvents?
    private var output: SCRecordingOutput?
    private var finished = false
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []
    private var failure: Error?
    private let sampleQueue = DispatchQueue(label: "QuickShot.recording.samples")

    init(outputURL: URL) {
        self.outputURL = outputURL
    }

    func start(_ request: RecordingRequest) async throws {
        let filter: SCContentFilter
        let areaSize: CGSize
        if let window = request.window {
            filter = SCContentFilter(desktopIndependentWindow: window)
            let rect = filter.contentRect.isEmpty ? window.frame : filter.contentRect
            areaSize = rect.size
            isWindowRecording = true
            activeDisplay = nil
        } else {
            filter = request.displayFilter ?? SCContentFilter(display: request.display, excludingWindows: request.excludedWindows)
            areaSize = request.sourceRect?.size ?? request.display.frame.size
            isWindowRecording = false
            activeDisplay = request.display
        }
        let configuration = SCStreamConfiguration()
        if request.window == nil, let sourceRect = request.sourceRect { configuration.sourceRect = sourceRect }
        let pixels = RecordingGeometry.pixelSize(
            points: areaSize,
            scale: CGFloat(filter.pointPixelScale),
            maxHeight: request.resolution.maxHeight
        )
        configuration.width = pixels.width
        configuration.height = pixels.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, request.frameRate)))
        configuration.queueDepth = 8
        configuration.showsCursor = request.showsCursor
        configuration.showMouseClicks = request.showsClicks && request.showsCursor
        configuration.capturesAudio = request.systemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.captureMicrophone = request.microphone
        if request.microphone { configuration.microphoneCaptureDeviceID = request.microphoneID }

        let events = RecordingEvents()
        events.owner = self
        self.events = events

        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = outputURL
        recording.outputFileType = .mov
        recording.videoCodecType = .h264
        // The microphone lands on its own audio track; VideoExporter mixes the tracks on
        // export, so this works the same on every macOS version and with Xcode 26.
        let output = SCRecordingOutput(configuration: recording, delegate: events)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: events)
        do {
            // Sample handlers keep each kind of media flowing; the recording output writes the file.
            try stream.addStreamOutput(events, type: .screen, sampleHandlerQueue: sampleQueue)
            if request.systemAudio { try stream.addStreamOutput(events, type: .audio, sampleHandlerQueue: sampleQueue) }
            if request.microphone { try stream.addStreamOutput(events, type: .microphone, sampleHandlerQueue: sampleQueue) }
            try stream.addRecordingOutput(output)
            self.output = output
            self.stream = stream
            try await stream.startCapture()
        } catch {
            self.stream = nil
            throw Self.classify(error)
        }
    }

    /// Updates the display filter live during a display recording when intentionally included
    /// overlays (Camera Bubble, Keystroke HUD, Pinned windows) are added or removed.
    func updateContentFilter(_ filter: SCContentFilter) async {
        guard let stream, !isWindowRecording, activeDisplay != nil, !finished else { return }
        try? await stream.updateContentFilter(filter)
    }

    /// Ends the recording and returns once the movie file is complete.
    func stop() async throws -> URL {
        if let stream, !finished {
            // Removing the recording output is what finishes the movie file;
            // ScreenCaptureKit confirms with recordingOutputDidFinishRecording.
            if let output { try? stream.removeRecordingOutput(output) }
            await waitForFinish(timeout: 5)
            try? await stream.stopCapture()
        }
        stream = nil
        output = nil
        await waitForFinish(timeout: 5)
        if let failure { throw Self.classify(failure) }
        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            throw RecordingError.failed("The recording ended before anything was captured.")
        }
        return outputURL
    }

    /// Stops without keeping anything.
    func cancel() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        await waitForFinish(timeout: 2)
        try? FileManager.default.removeItem(at: outputURL)
    }

    fileprivate func recordingFinished(_ error: Error?) {
        if let error, failure == nil { failure = error }
        finished = true
        let waiters = finishWaiters
        finishWaiters = []
        waiters.forEach { $0.resume() }
    }

    fileprivate func streamStoppedUnexpectedly() {
        guard stream != nil else { return }
        onInterrupted?()
        onInterrupted = nil
    }

    private func waitForFinish(timeout seconds: Double) async {
        guard !finished else { return }
        await withCheckedContinuation { continuation in
            finishWaiters.append(continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                // Without ScreenCaptureKit's confirmation the file may be incomplete, so a
                // timeout is a failure rather than a finished movie.
                guard let self, !self.finished else { return }
                self.recordingFinished(RecordingError.failed("The recording did not finish saving. Try recording again."))
            }
        }
    }

    private static func classify(_ error: Error) -> Error {
        if error is RecordingError || error is ScreenshotError { return error }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.userDeclined.rawValue {
            return ScreenshotError.permissionRequired
        }
        if !CGPreflightScreenCaptureAccess() { return ScreenshotError.permissionRequired }
        return RecordingError.failed(error.localizedDescription)
    }

    // MARK: Permissions

    /// Asks for microphone or camera access when it has never been asked. Throws when
    /// the user has turned it down, so the recording does not start silently without it.
    static func requestAccess(for mediaType: AVMediaType) async throws {
        let denied: RecordingError = mediaType == .audio ? .microphoneDenied : .cameraDenied
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: mediaType) { return }
            throw denied
        default:
            throw denied
        }
    }
}

/// Receives ScreenCaptureKit callbacks on its own queues and hands them to the main actor.
private final class RecordingEvents: NSObject, SCStreamDelegate, SCStreamOutput, SCRecordingOutputDelegate, @unchecked Sendable {
    @MainActor weak var owner: ScreenRecorder?

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.owner?.streamStoppedUnexpectedly() }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {}

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in self.owner?.recordingFinished(error) }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.owner?.recordingFinished(nil) }
    }
}
