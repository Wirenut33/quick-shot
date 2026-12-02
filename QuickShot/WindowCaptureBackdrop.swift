//
//  WindowCaptureBackdrop.swift
//  QuickShot
//

import AppKit
import CoreGraphics

/// Wraps a transparent single-window capture onto a wallpaper, custom image, or plain color
/// background with configurable padding and optional drop shadow (CleanShot Window Screenshots).
nonisolated enum WindowCaptureBackdrop {
    static func composite(
        windowImage: CGImage,
        mode: WindowBackgroundMode,
        padding: CGFloat,
        solidColor: CodableColor,
        customImagePath: String?,
        wallpaperImage: CGImage? = nil
    ) -> CGImage {
        guard mode != .transparent else { return windowImage }
        let pad = max(0, padding.rounded())
        let outW = max(1, windowImage.width + Int(pad * 2))
        let outH = max(1, windowImage.height + Int(pad * 2))
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return windowImage
        }

        let fullRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        switch mode {
        case .transparent:
            break
        case .solidColor:
            BackgroundRenderer.drawFill(.solid(solidColor), in: ctx, rect: fullRect)
        case .customImage:
            if let customImagePath {
                BackgroundRenderer.drawFill(.image(path: customImagePath), in: ctx, rect: fullRect)
            } else {
                BackgroundRenderer.drawFill(.solid(solidColor), in: ctx, rect: fullRect)
            }
        case .wallpaper:
            if let wallpaperImage {
                let scale = max(fullRect.width / CGFloat(max(1, wallpaperImage.width)),
                                fullRect.height / CGFloat(max(1, wallpaperImage.height)))
                let drawW = CGFloat(wallpaperImage.width) * scale
                let drawH = CGFloat(wallpaperImage.height) * scale
                let drawRect = CGRect(x: fullRect.midX - drawW / 2, y: fullRect.midY - drawH / 2, width: drawW, height: drawH)
                ctx.draw(wallpaperImage, in: drawRect)
            } else {
                BackgroundRenderer.drawFill(BuiltInBackground.all[3].fill, in: ctx, rect: fullRect)
            }
        }

        let target = CGRect(x: pad, y: pad, width: CGFloat(windowImage.width), height: CGFloat(windowImage.height))
        ctx.draw(windowImage, in: target)
        return ctx.makeImage() ?? windowImage
    }
}
