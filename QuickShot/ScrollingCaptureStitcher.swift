//
//  ScrollingCaptureStitcher.swift
//  QuickShot
//

import CoreGraphics
import Foundation

nonisolated enum ScrollDirection: String, CaseIterable, Identifiable, Sendable {
    case vertical = "Vertical"
    case horizontal = "Horizontal"
    var id: String { rawValue }
}

nonisolated enum StitchStepResult: Equatable, Sendable {
    case initial
    case stitched(addedPixels: Int)
    case unchanged
    case ambiguous(String)
    case limitReached
}

/// Pure, testable overlap-stitching engine for vertical and horizontal Scrolling Capture.
///
/// Handles real-world app chrome cleanly:
/// 1. Detects unchanged sticky headers/footers (or sticky left/right sidebars) between consecutive
///    frames and excludes them from overlap search so fixed chrome never corrupts correlation or duplicates.
/// 2. Computes a peak-uniqueness confidence margin (best vs. second-best distinct shift) so repeated
///    similar rows hold the last confirmed stitch and ask for a smaller scroll rather than dropping rows.
nonisolated final class ScrollingCaptureStitcher {
    let direction: ScrollDirection
    let maxDimension: Int

    private(set) var frameCount = 0
    private var stitched: CGImage?
    private var previousFrame: CGImage?
    private var stickyLeading = 0
    private var stickyTrailing = 0
    /// Cached latest trailing sticky strip (e.g. sticky footer) re-applied cleanly on final export.
    private var latestTrailingStrip: CGImage?

    init(direction: ScrollDirection = .vertical, maxDimension: Int = 24_000) {
        self.direction = direction
        self.maxDimension = maxDimension
    }

    var currentImage: CGImage? {
        guard let stitched else { return nil }
        guard stickyTrailing > 0, let footer = latestTrailingStrip else { return stitched }
        return compositeFooter(footer, onto: stitched)
    }

    var currentSize: CGSize {
        guard let img = stitched else { return .zero }
        let extra = stickyTrailing
        return direction == .vertical
            ? CGSize(width: img.width, height: img.height + extra)
            : CGSize(width: img.width + extra, height: img.height)
    }

    /// Feeds the next captured frame (must match the first frame's pixel dimensions).
    @discardableResult
    func append(_ frame: CGImage) -> StitchStepResult {
        if stitched == nil {
            stitched = frame
            previousFrame = frame
            frameCount = 1
            return .initial
        }
        guard let prev = previousFrame, let current = stitched,
              frame.width == prev.width, frame.height == prev.height else {
            return .ambiguous("Capture region size changed.")
        }

        let currentExtent = direction == .vertical ? current.height : current.width
        guard currentExtent < maxDimension else { return .limitReached }

        guard let prevLuma = lumaBuffer(for: prev), let nextLuma = lumaBuffer(for: frame) else {
            return .ambiguous("Could not inspect captured frame.")
        }

        // Check if the frame hasn't moved at all.
        if meanAbsDiff(prevLuma.pixels, nextLuma.pixels) < 1.2 {
            return .unchanged
        }

        // Detect static sticky margins (header/footer for vertical, left/right rail for horizontal).
        let (lead, trail) = detectStaticMargins(prev: prevLuma, next: nextLuma)
        if frameCount == 1 {
            stickyLeading = lead
            stickyTrailing = trail
            // Trim sticky footer off the base so appended content joins smoothly above the footer.
            if stickyTrailing > 0, let trimmed = cropWithoutTrailing(current, trailing: stickyTrailing) {
                stitched = trimmed
            }
        } else {
            // Keep the conservative intersection of sticky margins observed across frames.
            stickyLeading = min(stickyLeading, lead)
            stickyTrailing = min(stickyTrailing, trail)
        }

        let searchResult = findScrollShift(prev: prevLuma, next: nextLuma, lead: stickyLeading, trail: stickyTrailing)
        switch searchResult {
        case .unchanged:
            return .unchanged
        case .ambiguous(let reason):
            return .ambiguous(reason)
        case .shift(let deltaScaled):
            let scale = direction == .vertical
                ? Double(frame.height) / Double(prevLuma.height)
                : Double(frame.width) / Double(prevLuma.width)
            let deltaPx = max(1, Int((Double(deltaScaled) * scale).rounded()))
            let activeSpan = (direction == .vertical ? frame.height : frame.width) - stickyLeading - stickyTrailing
            guard deltaPx > 0, deltaPx < activeSpan else {
                return .ambiguous("Scrolled too far between frames. Scroll a little slower.")
            }

            let clampedDelta = min(deltaPx, maxDimension - (direction == .vertical ? (stitched?.height ?? 0) : (stitched?.width ?? 0)))
            guard clampedDelta > 0 else { return .limitReached }

            guard let merged = appendSlice(from: frame, delta: clampedDelta, onto: stitched!, trailing: stickyTrailing) else {
                return .ambiguous("Could not composite stitched image.")
            }
            if stickyTrailing > 0 {
                latestTrailingStrip = extractTrailing(from: frame, trailing: stickyTrailing)
            }
            stitched = merged
            previousFrame = frame
            frameCount += 1
            return .stitched(addedPixels: clampedDelta)
        }
    }

    // MARK: - Core matching internals

    private struct LumaImage {
        let width: Int
        let height: Int
        /// Row-major top-to-bottom 8-bit luminance values.
        let pixels: [UInt8]
    }

    private enum ShiftSearchResult {
        case unchanged
        case shift(Int)
        case ambiguous(String)
    }

    private func lumaBuffer(for image: CGImage) -> LumaImage? {
        // Keep full resolution along the scroll axis (up to 1200px) and downsample cross-axis to <= 200px
        // so matching is both pixel-accurate along scroll direction and blazing fast.
        let targetW: Int
        let targetH: Int
        if direction == .vertical {
            targetW = min(image.width, 180)
            targetH = min(image.height, 1200)
        } else {
            targetW = min(image.width, 1200)
            targetH = min(image.height, 180)
        }
        guard targetW >= 8, targetH >= 8 else { return nil }
        var bytes = [UInt8](repeating: 0, count: targetW * targetH)
        guard let ctx = CGContext(
            data: &bytes,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return LumaImage(width: targetW, height: targetH, pixels: bytes)
    }

    private func meanAbsDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        var sum = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            sum += abs(Int(a[i]) - Int(b[i]))
        }
        return Double(sum) / Double((a.count + 3) / 4)
    }

    /// Detects contiguous rows/columns at the start and end of the frame that stayed virtually identical
    /// despite movement in the middle (sticky navbars, toolbars, footers, chat input bars).
    private func detectStaticMargins(prev: LumaImage, next: LumaImage) -> (leading: Int, trailing: Int) {
        let axisLen = direction == .vertical ? prev.height : prev.width
        let maxMargin = axisLen / 3
        let origAxis = direction == .vertical ? (previousFrame?.height ?? axisLen) : (previousFrame?.width ?? axisLen)
        let scale = Double(origAxis) / Double(max(1, axisLen))

        func lineDiff(_ idx: Int) -> Double {
            if direction == .vertical {
                let base = idx * prev.width
                var sum = 0
                for x in 0..<prev.width {
                    sum += abs(Int(prev.pixels[base + x]) - Int(next.pixels[base + x]))
                }
                return Double(sum) / Double(prev.width)
            } else {
                var sum = 0
                for y in 0..<prev.height {
                    let i = y * prev.width + idx
                    sum += abs(Int(prev.pixels[i]) - Int(next.pixels[i]))
                }
                return Double(sum) / Double(prev.height)
            }
        }

        // Only treat a top/bottom band as sticky if it stays flat AND has real non-uniform content
        // or sits immediately before changed content (avoid treating a plain white margin as sticky header
        // when it's just empty whitespace scrolling smoothly).
        func lineVariance(_ img: LumaImage, _ idx: Int) -> Double {
            if direction == .vertical {
                let base = idx * img.width
                var mean = 0
                for x in 0..<img.width { mean += Int(img.pixels[base + x]) }
                let m = Double(mean) / Double(img.width)
                var v = 0.0
                for x in 0..<img.width { v += abs(Double(img.pixels[base + x]) - m) }
                return v / Double(img.width)
            } else {
                var mean = 0
                for y in 0..<img.height { mean += Int(img.pixels[y * img.width + idx]) }
                let m = Double(mean) / Double(img.height)
                var v = 0.0
                for y in 0..<img.height { v += abs(Double(img.pixels[y * img.width + idx]) - m) }
                return v / Double(img.height)
            }
        }

        var lead = 0
        var leadHasTexture = false
        while lead < maxMargin && lineDiff(lead) < 1.5 {
            if lineVariance(prev, lead) > 3.0 { leadHasTexture = true }
            lead += 1
        }
        var trail = 0
        var trailHasTexture = false
        while trail < maxMargin && lineDiff(axisLen - 1 - trail) < 1.5 {
            if lineVariance(prev, axisLen - 1 - trail) > 3.0 { trailHasTexture = true }
            trail += 1
        }

        let leadPx = (lead >= 4 && leadHasTexture) ? Int((Double(lead) * scale).rounded()) : 0
        let trailPx = (trail >= 4 && trailHasTexture) ? Int((Double(trail) * scale).rounded()) : 0
        return (leadPx, trailPx)
    }

    /// Searches forward scroll displacement `shift` such that `prev[a + shift] ~= next[a]`
    /// inside the active non-sticky region `[leadS ..< endS]`.
    private func findScrollShift(prev: LumaImage, next: LumaImage, lead: Int, trail: Int) -> ShiftSearchResult {
        let axisLen = direction == .vertical ? prev.height : prev.width
        let origAxis = direction == .vertical ? (previousFrame?.height ?? axisLen) : (previousFrame?.width ?? axisLen)
        let invScale = Double(axisLen) / Double(max(1, origAxis))
        let leadS = min(axisLen / 3, Int((Double(lead) * invScale).rounded(.up)))
        let trailS = min(axisLen / 3, Int((Double(trail) * invScale).rounded(.up)))
        let activeStart = leadS
        let activeEnd = axisLen - trailS
        let activeLen = activeEnd - activeStart
        guard activeLen >= 24 else {
            return .ambiguous("Scrollable area is too small to match.")
        }

        // Minimum overlap of 22% of active region to avoid false coincidences.
        let minOverlap = max(16, Int(Double(activeLen) * 0.22))
        let maxShift = activeLen - minOverlap
        guard maxShift >= 2 else { return .unchanged }

        func score(shift: Int) -> Double {
            let overlap = activeLen - shift
            let step = max(1, overlap / 48)
            var total = 0
            var samples = 0
            if direction == .vertical {
                let w = prev.width
                let xStep = max(1, w / 48)
                for off in stride(from: 0, to: overlap, by: step) {
                    let prevRow = (activeStart + shift + off) * w
                    let nextRow = (activeStart + off) * w
                    for x in stride(from: 0, to: w, by: xStep) {
                        total += abs(Int(prev.pixels[prevRow + x]) - Int(next.pixels[nextRow + x]))
                        samples += 1
                    }
                }
            } else {
                let w = prev.width
                let h = prev.height
                let yStep = max(1, h / 48)
                for off in stride(from: 0, to: overlap, by: step) {
                    let prevCol = activeStart + shift + off
                    let nextCol = activeStart + off
                    for y in stride(from: 0, to: h, by: yStep) {
                        total += abs(Int(prev.pixels[y * w + prevCol]) - Int(next.pixels[y * w + nextCol]))
                        samples += 1
                    }
                }
            }
            return samples > 0 ? Double(total) / Double(samples) : 255
        }

        var scores = [Double](repeating: 255, count: maxShift + 1)
        for s in 1...maxShift {
            scores[s] = score(shift: s)
        }

        var bestShift = 1
        var bestErr = scores[1]
        for s in 2...maxShift where scores[s] < bestErr {
            bestErr = scores[s]
            bestShift = s
        }

        // Must be a genuinely good match.
        guard bestErr < 14.0 else {
            return .ambiguous("Could not find a confident overlap — try scrolling slightly slower.")
        }

        // Check peak uniqueness: compare against best non-adjacent shift (outside +/- max(6, activeLen/25)).
        let exclusionRadius = max(6, activeLen / 25)
        var secondBestErr = 255.0
        for s in 1...maxShift where abs(s - bestShift) > exclusionRadius {
            if scores[s] < secondBestErr { secondBestErr = scores[s] }
        }

        // If another distinct shift matches almost as well (e.g., identical repeated table rows),
        // hold the last confirmed stitch rather than silently dropping or duplicating rows.
        if secondBestErr < bestErr + 2.2 && secondBestErr < bestErr * 1.45 + 1.5 {
            return .ambiguous("Ambiguous repeated pattern — scroll slightly further or slower.")
        }

        return .shift(bestShift)
    }

    // MARK: - Image slicing & compositing

    private func cropWithoutTrailing(_ image: CGImage, trailing: Int) -> CGImage? {
        guard trailing > 0 else { return image }
        let rect: CGRect
        if direction == .vertical {
            guard image.height > trailing else { return image }
            rect = CGRect(x: 0, y: 0, width: image.width, height: image.height - trailing)
        } else {
            guard image.width > trailing else { return image }
            rect = CGRect(x: 0, y: 0, width: image.width - trailing, height: image.height)
        }
        return image.cropping(to: rect)
    }

    private func extractTrailing(from frame: CGImage, trailing: Int) -> CGImage? {
        guard trailing > 0 else { return nil }
        let rect: CGRect
        if direction == .vertical {
            rect = CGRect(x: 0, y: frame.height - trailing, width: frame.width, height: trailing)
        } else {
            rect = CGRect(x: frame.width - trailing, y: 0, width: trailing, height: frame.height)
        }
        return frame.cropping(to: rect)
    }

    private func appendSlice(from frame: CGImage, delta: Int, onto base: CGImage, trailing: Int) -> CGImage? {
        if direction == .vertical {
            let sliceY = max(0, frame.height - trailing - delta)
            guard let slice = frame.cropping(to: CGRect(x: 0, y: sliceY, width: frame.width, height: delta)) else { return nil }
            let newH = base.height + delta
            guard let ctx = makeContext(width: base.width, height: newH) else { return nil }
            // CoreGraphics origin is bottom-left: base goes at top (y = delta), new slice at bottom (y = 0).
            ctx.draw(base, in: CGRect(x: 0, y: delta, width: base.width, height: base.height))
            ctx.draw(slice, in: CGRect(x: 0, y: 0, width: slice.width, height: delta))
            return ctx.makeImage()
        } else {
            let sliceX = max(0, frame.width - trailing - delta)
            guard let slice = frame.cropping(to: CGRect(x: sliceX, y: 0, width: delta, height: frame.height)) else { return nil }
            let newW = base.width + delta
            guard let ctx = makeContext(width: newW, height: base.height) else { return nil }
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
            ctx.draw(slice, in: CGRect(x: base.width, y: 0, width: delta, height: slice.height))
            return ctx.makeImage()
        }
    }

    private func compositeFooter(_ footer: CGImage, onto base: CGImage) -> CGImage {
        if direction == .vertical {
            let newH = base.height + footer.height
            guard let ctx = makeContext(width: base.width, height: newH) else { return base }
            ctx.draw(base, in: CGRect(x: 0, y: footer.height, width: base.width, height: base.height))
            ctx.draw(footer, in: CGRect(x: 0, y: 0, width: footer.width, height: footer.height))
            return ctx.makeImage() ?? base
        } else {
            let newW = base.width + footer.width
            guard let ctx = makeContext(width: newW, height: base.height) else { return base }
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
            ctx.draw(footer, in: CGRect(x: base.width, y: 0, width: footer.width, height: footer.height))
            return ctx.makeImage() ?? base
        }
    }

    private func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: max(1, width),
            height: max(1, height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
