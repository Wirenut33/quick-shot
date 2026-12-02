//
//  CursorTracker.swift
//  QuickShot
//

import AppKit
import CoreGraphics
import Foundation

/// Single timestamped cursor observation normalized to `[0, 1]` inside the recorded region
/// (top-left origin: `(0, 0)` is top-left of video, `(1, 1)` is bottom-right).
nonisolated struct CursorSample: Codable, Equatable, Sendable {
    var time: Double
    var x: CGFloat
    var y: CGFloat
    var isPressed: Bool
}

nonisolated struct ClickEvent: Codable, Equatable, Sendable {
    var time: Double
    var x: CGFloat
    var y: CGFloat
}

/// Per-segment cursor capture recorded relative to that segment's start (`0...`).
nonisolated struct CursorSegmentTelemetry: Codable, Equatable, Sendable {
    var samples: [CursorSample]
    var clicks: [ClickEvent]
    var recordedDuration: Double
}

/// Sidecar cursor telemetry saved alongside a recording so Studio Mode can apply Smart Zooms,
/// Smooth Cursor Movement, and customizable cursor/click appearance without a double cursor.
nonisolated struct CursorTelemetry: Codable, Equatable, Sendable {
    var version: Int = 1
    var samples: [CursorSample] = []
    var clicks: [ClickEvent] = []
    var sourceWidth: CGFloat = 0
    var sourceHeight: CGFloat = 0
    /// True when the native OS cursor was hidden during recording so Studio Mode renders one clean pointer.
    var cursorHiddenInVideo: Bool = false

    static func sidecarURL(for videoURL: URL) -> URL {
        videoURL.deletingPathExtension().appendingPathExtension("quickshot-telemetry.json")
    }

    func save(alongside videoURL: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.sidecarURL(for: videoURL), options: .atomic)
    }

    static func load(alongside videoURL: URL) -> CursorTelemetry? {
        let url = sidecarURL(for: videoURL)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CursorTelemetry.self, from: data)
    }

    /// Rebuilds one unified cursor timeline from per-segment telemetry aligned to each
    /// finalized segment's real AVFoundation media duration and video start offset so
    /// pauses and stream warm-up latency never cause cumulative cursor/click drift.
    static func assemble(
        segments: [(telemetry: CursorSegmentTelemetry, mediaDuration: Double, videoStartOffset: Double)],
        sourceWidth: CGFloat,
        sourceHeight: CGFloat,
        cursorHiddenInVideo: Bool
    ) -> CursorTelemetry {
        var allSamples: [CursorSample] = []
        var allClicks: [ClickEvent] = []
        var timelineOffset: Double = 0

        for entry in segments {
            let mediaDur = max(0, entry.mediaDuration)
            guard mediaDur > 0.001 else { continue }
            let startupLag = max(0, entry.telemetry.recordedDuration - mediaDur)
            let shift = max(startupLag, max(0, entry.videoStartOffset))

            for sample in entry.telemetry.samples {
                let local = min(max(0, sample.time - shift), mediaDur)
                allSamples.append(CursorSample(
                    time: timelineOffset + local,
                    x: sample.x,
                    y: sample.y,
                    isPressed: sample.isPressed
                ))
            }
            for click in entry.telemetry.clicks {
                let local = min(max(0, click.time - shift), mediaDur)
                allClicks.append(ClickEvent(
                    time: timelineOffset + local,
                    x: click.x,
                    y: click.y
                ))
            }
            timelineOffset += mediaDur
        }

        return CursorTelemetry(
            version: 1,
            samples: allSamples,
            clicks: allClicks,
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            cursorHiddenInVideo: cursorHiddenInVideo
        )
    }
}

/// Records capture-relative cursor positions and clicks at 60Hz using sandbox-safe AppKit polling
/// (`NSEvent.mouseLocation` + `NSEvent.pressedMouseButtons`). Records each Pause/Resume segment
/// independently from `t = 0` so `CursorTelemetry.assemble` can anchor each segment to its
/// actual finalized video duration with zero pause drift.
@MainActor
final class CursorRecorder {
    private let regionProvider: () -> CGRect
    private var segmentSamples: [CursorSample] = []
    private var segmentClicks: [ClickEvent] = []
    private var timer: Timer?
    private var activeSegmentStart: Date?
    private var wasPressed = false
    let cursorHiddenInVideo: Bool

    /// `regionProvider` returns the recorded region in AppKit global coordinates (bottom-left origin).
    init(cursorHiddenInVideo: Bool, regionProvider: @escaping () -> CGRect) {
        self.cursorHiddenInVideo = cursorHiddenInVideo
        self.regionProvider = regionProvider
    }

    var currentSourceSize: CGSize { regionProvider().size }

    func startSegment() {
        timer?.invalidate()
        timer = nil
        segmentSamples = []
        segmentClicks = []
        wasPressed = false
        activeSegmentStart = Date()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleNow() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        sampleNow()
    }

    func finishSegment() -> CursorSegmentTelemetry {
        timer?.invalidate()
        timer = nil
        let duration = activeSegmentStart.map { max(0, Date().timeIntervalSince($0)) } ?? 0
        activeSegmentStart = nil
        let result = CursorSegmentTelemetry(
            samples: segmentSamples,
            clicks: segmentClicks,
            recordedDuration: duration
        )
        segmentSamples = []
        segmentClicks = []
        wasPressed = false
        return result
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        activeSegmentStart = nil
    }

    private func sampleNow() {
        guard let start = activeSegmentStart else { return }
        let region = regionProvider()
        guard region.width > 1, region.height > 1 else { return }
        let t = Date().timeIntervalSince(start)
        let mouse = NSEvent.mouseLocation
        // Convert AppKit global (bottom-left) to normalized video coordinates (top-left).
        let nx = (mouse.x - region.minX) / region.width
        let ny = (region.maxY - mouse.y) / region.height
        let pressed = (NSEvent.pressedMouseButtons & 1) != 0
        segmentSamples.append(CursorSample(time: t, x: nx, y: ny, isPressed: pressed))
        if pressed && !wasPressed && nx >= 0 && nx <= 1 && ny >= 0 && ny <= 1 {
            segmentClicks.append(ClickEvent(time: t, x: nx, y: ny))
        }
        wasPressed = pressed
    }
}

/// Pure, testable trajectory smoother eliminating shaky hand motion while keeping cursor intent crisp.
nonisolated enum CursorSmoother {
    /// Applies bidirectional exponential smoothing weighted by `strength` (`0...1`).
    static func smooth(_ samples: [CursorSample], strength: Double) -> [CursorSample] {
        guard samples.count >= 3, strength > 0.01 else { return samples }
        let s = min(max(strength, 0), 1)
        // alpha close to 1 = raw; smaller alpha = smoother trajectory.
        let alpha = CGFloat(max(0.06, 1.0 - s * 0.88))

        // Forward pass
        var forward = samples
        for i in 1..<forward.count {
            let prev = forward[i - 1]
            let cur = forward[i]
            let dt = max(0.001, cur.time - prev.time)
            // Keep discontinuities minimal across cuts/pauses; adapt alpha to sample step.
            let a = min(1, 1 - pow(1 - alpha, CGFloat(dt * 60)))
            forward[i].x = prev.x + (cur.x - prev.x) * a
            forward[i].y = prev.y + (cur.y - prev.y) * a
        }

        // Backward pass removes phase lag so smoothed cursor arrives at clicks on time!
        var result = forward
        for i in stride(from: result.count - 2, through: 0, by: -1) {
            let next = result[i + 1]
            let cur = result[i]
            let dt = max(0.001, next.time - cur.time)
            let a = min(1, 1 - pow(1 - alpha, CGFloat(dt * 60)))
            result[i].x = cur.x + (next.x - cur.x) * a * 0.5
            result[i].y = cur.y + (next.y - cur.y) * a * 0.5
        }
        return result
    }

    /// Interpolates smoothed cursor position at `time`.
    static func position(at time: Double, in samples: [CursorSample]) -> (x: CGFloat, y: CGFloat, isPressed: Bool)? {
        guard !samples.isEmpty else { return nil }
        if time <= samples[0].time { return (samples[0].x, samples[0].y, samples[0].isPressed) }
        if time >= samples[samples.count - 1].time {
            let last = samples[samples.count - 1]
            return (last.x, last.y, last.isPressed)
        }
        // Binary search
        var lo = 0, hi = samples.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time <= time { lo = mid } else { hi = mid }
        }
        let a = samples[lo], b = samples[hi]
        let span = max(0.0001, b.time - a.time)
        let f = CGFloat(min(max((time - a.time) / span, 0), 1))
        return (a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f, a.isPressed)
    }
}
