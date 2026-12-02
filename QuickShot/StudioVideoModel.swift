//
//  StudioVideoModel.swift
//  QuickShot
//

import CoreGraphics
import Foundation

/// Cursor rendering styles inside CleanShot Studio Mode Video Editor.
nonisolated enum StudioCursorStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case arrow = "Arrow"
    case ring = "Ring"
    case spotlight = "Spotlight"
    case hidden = "Hidden"

    var id: String { rawValue }
}

/// One smooth zoom segment on the Studio timeline.
nonisolated struct SmartZoomSegment: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID = UUID()
    var start: Double
    var end: Double
    /// Magnification factor (1.2× to 3.0×).
    var scale: CGFloat = 1.8
    /// Fallback focal point (normalized `0...1`, top-left origin) when `followCursor` is false or no telemetry exists.
    var focusX: CGFloat = 0.5
    var focusY: CGFloat = 0.5
    var followCursor: Bool = true
}

/// A middle section cut out of the recording during export.
nonisolated struct StudioCutRange: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID = UUID()
    var start: Double
    var end: Double
}

/// Full Studio Mode editing configuration for a recording.
nonisolated struct StudioEditConfig: Codable, Equatable, Hashable, Sendable {
    var trimStart: Double = 0
    var trimEnd: Double = 0
    var cuts: [StudioCutRange] = []
    var includesAudio: Bool = true

    var background: BackgroundConfig = BackgroundConfig()
    var zoomSegments: [SmartZoomSegment] = []

    var cursorEnabled: Bool = true
    var cursorStyle: StudioCursorStyle = .arrow
    var cursorSize: CGFloat = 1.25
    var cursorSmoothing: Double = 0.65

    var clickEnabled: Bool = true
    var clickColor: CodableColor = .yellow
    var clickSize: CGFloat = 36
    var clickStyle: ClickHighlightStyle = .outline
    var clickAnimated: Bool = true

    /// Motion blur intensity during zoom & pan transitions (`0.0 ... 1.0`).
    var motionBlurIntensity: Double = 0.35

    var outputFrameRate: Int = 30
    var outputQuality: RecordingQuality = .high

    /// True when any visual Studio transformation or multi-cut requires full GPU re-rendering
    /// rather than fast passthrough remuxing.
    var requiresStudioRender: Bool {
        background.enabled
            || !zoomSegments.isEmpty
            || !cuts.isEmpty
            || (cursorEnabled && cursorStyle != .hidden)
            || clickEnabled
            || motionBlurIntensity > 0.01
    }
}

/// Evaluated camera state at a given source timestamp `t`: zoom scale, normalized focus point,
/// and camera pan/zoom velocity for motion blur.
nonisolated struct StudioCameraState: Equatable, Sendable {
    var scale: CGFloat
    var focusX: CGFloat
    var focusY: CGFloat
    /// Normalized velocity magnitude & angle (radians) driving directional motion blur.
    var velocity: CGFloat
    var motionAngle: CGFloat
}

/// Pure, testable timeline, Smart Zoom planning, and camera interpolation engine.
nonisolated enum StudioTimelineEngine {
    /// Computes kept source intervals `[start, end)` after applying outer trim and subtracting all middle cuts.
    static func keptSourceRanges(duration: Double, trimStart: Double, trimEnd: Double, cuts: [StudioCutRange]) -> [(start: Double, end: Double)] {
        let lower = max(0, min(trimStart, duration))
        let upper = max(lower, min(trimEnd > 0 ? trimEnd : duration, duration))
        guard upper - lower >= 0.05 else { return [] }

        let sortedCuts = cuts
            .map { (start: max(lower, min($0.start, upper)), end: max(lower, min($0.end, upper))) }
            .filter { $0.end - $0.start >= 0.02 }
            .sorted { $0.start < $1.start }

        var mergedCuts: [(start: Double, end: Double)] = []
        for cut in sortedCuts {
            if let last = mergedCuts.last, cut.start <= last.end {
                mergedCuts[mergedCuts.count - 1].end = max(last.end, cut.end)
            } else {
                mergedCuts.append(cut)
            }
        }

        var kept: [(start: Double, end: Double)] = []
        var cursor = lower
        for cut in mergedCuts {
            if cut.start - cursor >= 0.02 {
                kept.append((cursor, cut.start))
            }
            cursor = max(cursor, cut.end)
        }
        if upper - cursor >= 0.02 {
            kept.append((cursor, upper))
        }
        return kept
    }

    static func totalKeptDuration(ranges: [(start: Double, end: Double)]) -> Double {
        ranges.reduce(0) { $0 + ($1.end - $1.start) }
    }

    /// Maps an output timeline timestamp `outputTime` back to its corresponding original source timestamp.
    static func sourceTime(forOutputTime outputTime: Double, keptRanges: [(start: Double, end: Double)]) -> Double {
        var remaining = max(0, outputTime)
        for range in keptRanges {
            let len = range.end - range.start
            if remaining <= len {
                return range.start + remaining
            }
            remaining -= len
        }
        return keptRanges.last?.end ?? 0
    }

    /// Auto-generates smooth Smart Zoom segments around recorded click clusters.
    static func autoGenerateSmartZooms(
        from telemetry: CursorTelemetry,
        duration: Double,
        defaultScale: CGFloat = 1.85
    ) -> [SmartZoomSegment] {
        guard duration >= 0.5, !telemetry.clicks.isEmpty else { return [] }
        let sorted = telemetry.clicks.sorted { $0.time < $1.time }
        var segments: [SmartZoomSegment] = []

        let leadIn = 0.35
        let leadOut = 1.35
        let coalesceGap = 1.6

        var clusterStart = max(0, sorted[0].time - leadIn)
        var clusterEnd = min(duration, sorted[0].time + leadOut)
        var anchorX = sorted[0].x
        var anchorY = sorted[0].y

        for click in sorted.dropFirst() {
            if click.time - clusterEnd <= coalesceGap {
                clusterEnd = min(duration, click.time + leadOut)
            } else {
                if clusterEnd - clusterStart >= 0.5 {
                    segments.append(SmartZoomSegment(
                        start: clusterStart, end: clusterEnd,
                        scale: defaultScale, focusX: anchorX, focusY: anchorY, followCursor: true
                    ))
                }
                clusterStart = max(0, click.time - leadIn)
                clusterEnd = min(duration, click.time + leadOut)
                anchorX = click.x
                anchorY = click.y
            }
        }
        if clusterEnd - clusterStart >= 0.5 {
            segments.append(SmartZoomSegment(
                start: clusterStart, end: clusterEnd,
                scale: defaultScale, focusX: anchorX, focusY: anchorY, followCursor: true
            ))
        }
        return segments
    }

    /// Evaluates smooth ease-in-out zoom scale, cursor-following focus point, and velocity at `sourceTime`.
    static func cameraState(
        at time: Double,
        segments: [SmartZoomSegment],
        smoothedSamples: [CursorSample]
    ) -> StudioCameraState {
        let base = rawCamera(at: time, segments: segments, smoothedSamples: smoothedSamples)
        let dt = 1.0 / 60.0
        let prev = rawCamera(at: max(0, time - dt), segments: segments, smoothedSamples: smoothedSamples)
        let dx = (base.focusX - prev.focusX) * base.scale
        let dy = (base.focusY - prev.focusY) * base.scale
        let ds = abs(base.scale - prev.scale) * 0.6
        let speed = hypot(dx, dy) + ds
        let angle = hypot(dx, dy) > 0.0001 ? atan2(dy, dx) : 0
        return StudioCameraState(scale: base.scale, focusX: base.focusX, focusY: base.focusY, velocity: speed, motionAngle: angle)
    }

    private static func rawCamera(
        at time: Double,
        segments: [SmartZoomSegment],
        smoothedSamples: [CursorSample]
    ) -> (scale: CGFloat, focusX: CGFloat, focusY: CGFloat) {
        let ramp = 0.35
        var activeScale: CGFloat = 1.0
        var activeX: CGFloat = 0.5
        var activeY: CGFloat = 0.5

        for seg in segments where time >= seg.start && time <= seg.end {
            let span = max(0.05, seg.end - seg.start)
            let edge = min(ramp, span * 0.35)
            let weight: CGFloat
            if time - seg.start < edge {
                weight = smoothstep(CGFloat((time - seg.start) / edge))
            } else if seg.end - time < edge {
                weight = smoothstep(CGFloat((seg.end - time) / edge))
            } else {
                weight = 1.0
            }
            let targetScale = 1.0 + (max(1.0, seg.scale) - 1.0) * weight
            if targetScale > activeScale {
                activeScale = targetScale
                var fx = seg.focusX
                var fy = seg.focusY
                if seg.followCursor, let pos = CursorSmoother.position(at: time, in: smoothedSamples) {
                    fx = min(max(pos.x, 0), 1)
                    fy = min(max(pos.y, 0), 1)
                }
                activeX = 0.5 + (fx - 0.5) * weight
                activeY = 0.5 + (fy - 0.5) * weight
            }
        }
        return (activeScale, activeX, activeY)
    }

    private static func smoothstep(_ t: CGFloat) -> CGFloat {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }
}
