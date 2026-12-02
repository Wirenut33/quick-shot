//
//  CaptureGeometry.swift
//  QuickShot
//

import CoreGraphics
import Foundation

/// The one place that converts between the three coordinate spaces a capture touches:
///
/// - global display space: points, origin at the top-left of the primary display
///   (ScreenCaptureKit and Quartz window frames);
/// - overlay space: points, origin at the top-left of one display's overlay;
/// - image space: pixels, origin at the top-left of that display's frozen frame.
///
/// Each display is converted on its own, so a Retina display beside a 1× display works.
nonisolated enum CaptureGeometry {
    /// The rectangle spanned by a drag, kept inside the overlay.
    static func selection(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(bounds)
    }

    /// The rectangle spanned by a drag locked to `aspectRatio` (width / height), anchored at `start`.
    static func aspectLockedSelection(from start: CGPoint, to end: CGPoint, aspectRatio: CGFloat, in bounds: CGRect) -> CGRect {
        guard aspectRatio > 0 else { return selection(from: start, to: end, in: bounds) }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let signX: CGFloat = dx >= 0 ? 1 : -1
        let signY: CGFloat = dy >= 0 ? 1 : -1
        let absW = abs(dx)
        let absH = abs(dy)
        let width: CGFloat
        let height: CGFloat
        if absW / max(1, absH) >= aspectRatio {
            width = absW
            height = absW / aspectRatio
        } else {
            height = absH
            width = absH * aspectRatio
        }
        let target = CGPoint(x: start.x + signX * width, y: start.y + signY * height)
        return selection(from: start, to: target, in: bounds)
    }

    /// Snaps a dragged point to nearby window edges or display edges within `threshold` points.
    static func snapPoint(_ point: CGPoint, toFrames frames: [CGRect], bounds: CGRect, threshold: CGFloat = 6) -> CGPoint {
        var x = point.x
        var y = point.y
        var bestDX = threshold + 1
        var bestDY = threshold + 1
        let candidates = frames + [bounds]
        for frame in candidates {
            for edgeX in [frame.minX, frame.maxX] {
                let d = abs(point.x - edgeX)
                if d <= threshold && d < bestDX { bestDX = d; x = edgeX }
            }
            for edgeY in [frame.minY, frame.maxY] {
                let d = abs(point.y - edgeY)
                if d <= threshold && d < bestDY { bestDY = d; y = edgeY }
            }
        }
        return CGPoint(x: x, y: y)
    }

    /// Converts an overlay rectangle into whole pixels of the frozen frame.
    /// Edges snap outward so a selection never loses the pixel it visibly covers.
    static func pixelRect(for rect: CGRect, overlaySize: CGSize, imageSize: CGSize) -> CGRect {
        guard overlaySize.width > 0, overlaySize.height > 0, !rect.isNull, !rect.isEmpty else { return .zero }
        let scaleX = imageSize.width / overlaySize.width
        let scaleY = imageSize.height / overlaySize.height
        let minX = (rect.minX * scaleX).rounded(.down)
        let minY = (rect.minY * scaleY).rounded(.down)
        let maxX = (rect.maxX * scaleX).rounded(.up)
        let maxY = (rect.maxY * scaleY).rounded(.up)
        let pixels = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .intersection(CGRect(origin: .zero, size: imageSize))
        return pixels.isNull ? .zero : pixels
    }

    /// Samples the RGB hex color of the single pixel under `point` (top-left overlay coordinates).
    static func sampleHexColor(at point: CGPoint, overlaySize: CGSize, image: CGImage) -> (hex: String, r: Int, g: Int, b: Int)? {
        guard overlaySize.width > 0, overlaySize.height > 0, image.width > 0, image.height > 0 else { return nil }
        let px = min(image.width - 1, max(0, Int((point.x / overlaySize.width * CGFloat(image.width)).rounded(.down))))
        let py = min(image.height - 1, max(0, Int((point.y / overlaySize.height * CGFloat(image.height)).rounded(.down))))
        guard let patch = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &bytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Int(bytes[0]), g = Int(bytes[1]), b = Int(bytes[2])
        return (String(format: "#%02X%02X%02X", r, g, b), r, g, b)
    }

    /// Moves a global rectangle into one display's overlay space.
    static func overlayRect(for globalRect: CGRect, displayFrame: CGRect) -> CGRect {
        globalRect.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
    }

    /// Index of the frontmost frame under the point. `frames` is ordered front to back.
    static func frontmostIndex(containing point: CGPoint, in frames: [CGRect]) -> Int? {
        frames.firstIndex { $0.contains(point) }
    }

    /// Pixel dimensions shown beside a selection.
    static func sizeLabel(for pixels: CGRect) -> String {
        "\(Int(pixels.width)) × \(Int(pixels.height))"
    }
}
