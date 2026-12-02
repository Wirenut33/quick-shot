//
//  BackgroundModel.swift
//  QuickShot
//

import AppKit
import CoreGraphics
import Foundation

nonisolated enum SelectionAspectLock: String, CaseIterable, Identifiable, Sendable {
    case free = "Free"
    case square = "1:1"
    case r4x3 = "4:3"
    case r16x9 = "16:9"
    case r9x16 = "9:16"

    var id: String { rawValue }
    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .square: return 1.0
        case .r4x3: return 4.0 / 3.0
        case .r16x9: return 16.0 / 9.0
        case .r9x16: return 9.0 / 16.0
        }
    }
}

/// Aspect ratios shared by the Annotate Background Tool and Studio Video Editor.
nonisolated enum CanvasAspectRatio: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "Auto"
    case ratio16x9 = "16:9"
    case ratio4x3 = "4:3"
    case ratio1x1 = "1:1"
    case ratio4x5 = "4:5"
    case ratio9x16 = "9:16"
    case twitter = "16:10"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .ratio16x9: return "16:9 (YouTube / Landscape)"
        case .ratio4x3: return "4:3 (Classic)"
        case .ratio1x1: return "1:1 (Square)"
        case .ratio4x5: return "4:5 (Instagram Feed)"
        case .ratio9x16: return "9:16 (Reels / TikTok)"
        case .twitter: return "16:10 (Social Card)"
        }
    }

    var shortTitle: String { rawValue }

    /// Width / height, or nil when matching content bounds.
    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        case .ratio4x5: return 4.0 / 5.0
        case .ratio9x16: return 9.0 / 16.0
        case .twitter: return 16.0 / 10.0
        }
    }

    /// Computes output canvas dimensions fitting `content` + `padding` inside this aspect ratio.
    func outputSize(for content: CGSize, padding: CGFloat) -> CGSize {
        let paddedW = max(1, content.width + padding * 2)
        let paddedH = max(1, content.height + padding * 2)
        guard let target = ratio else {
            return CGSize(width: paddedW.rounded(.up), height: paddedH.rounded(.up))
        }
        let current = paddedW / paddedH
        if current > target {
            return CGSize(width: paddedW.rounded(.up), height: (paddedW / target).rounded(.up))
        } else {
            return CGSize(width: (paddedH * target).rounded(.up), height: paddedH.rounded(.up))
        }
    }
}

/// 9-point placement of content inside a padded background canvas.
nonisolated enum BackgroundAlignment: String, CaseIterable, Identifiable, Codable, Sendable {
    case topLeft, topCenter, topRight
    case centerLeft, center, centerRight
    case bottomLeft, bottomCenter, bottomRight

    var id: String { rawValue }

    /// Normalized anchor factor (0 = min edge, 0.5 = center, 1 = max edge) in AppKit bottom-left coordinates.
    var factors: (x: CGFloat, y: CGFloat) {
        switch self {
        case .topLeft: return (0, 1)
        case .topCenter: return (0.5, 1)
        case .topRight: return (1, 1)
        case .centerLeft: return (0, 0.5)
        case .center: return (0.5, 0.5)
        case .centerRight: return (1, 0.5)
        case .bottomLeft: return (0, 0)
        case .bottomCenter: return (0.5, 0)
        case .bottomRight: return (1, 0)
        }
    }
}

/// Visual fill used by the Background Tool, Window Backgrounds, and Studio Video Editor.
nonisolated enum BackgroundFill: Equatable, Hashable, Codable, Sendable {
    case transparent
    case solid(CodableColor)
    case gradient(colors: [CodableColor], angleDegrees: Double)
    case mesh(topLeft: CodableColor, topRight: CodableColor, bottomLeft: CodableColor, bottomRight: CodableColor)
    /// Path to a user-imported background image stored in Application Support or chosen folder.
    case image(path: String)
}

/// One of CleanShot's 20 hand-picked built-in wallpapers / studio backdrops.
nonisolated struct BuiltInBackground: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let fill: BackgroundFill

    static let all: [BuiltInBackground] = [
        BuiltInBackground(id: "sunset-coral", name: "Sunset Coral", fill: .gradient(colors: [CodableColor(hex: "#FF6B6B")!, CodableColor(hex: "#FFD93D")!], angleDegrees: 135)),
        BuiltInBackground(id: "ocean-breeze", name: "Ocean Breeze", fill: .gradient(colors: [CodableColor(hex: "#2E3192")!, CodableColor(hex: "#1BFFFF")!], angleDegrees: 135)),
        BuiltInBackground(id: "aurora-violet", name: "Aurora Violet", fill: .gradient(colors: [CodableColor(hex: "#667EEA")!, CodableColor(hex: "#764BA2")!], angleDegrees: 135)),
        BuiltInBackground(id: "macos-sequoia", name: "Sequoia Dusk", fill: .mesh(topLeft: CodableColor(hex: "#1A2980")!, topRight: CodableColor(hex: "#26D0CE")!, bottomLeft: CodableColor(hex: "#6A3093")!, bottomRight: CodableColor(hex: "#F2709C")!)),
        BuiltInBackground(id: "peach-bloom", name: "Peach Bloom", fill: .gradient(colors: [CodableColor(hex: "#FF9A9E")!, CodableColor(hex: "#FECFEF")!], angleDegrees: 120)),
        BuiltInBackground(id: "emerald-mist", name: "Emerald Mist", fill: .gradient(colors: [CodableColor(hex: "#11998E")!, CodableColor(hex: "#38EF7D")!], angleDegrees: 135)),
        BuiltInBackground(id: "midnight-slate", name: "Midnight Slate", fill: .gradient(colors: [CodableColor(hex: "#0F2027")!, CodableColor(hex: "#203A43")!, CodableColor(hex: "#2C5364")!], angleDegrees: 145)),
        BuiltInBackground(id: "cotton-candy", name: "Cotton Candy", fill: .mesh(topLeft: CodableColor(hex: "#A18CD1")!, topRight: CodableColor(hex: "#FBC2EB")!, bottomLeft: CodableColor(hex: "#8FD3F4")!, bottomRight: CodableColor(hex: "#F6D365")!)),
        BuiltInBackground(id: "solar-flare", name: "Solar Flare", fill: .gradient(colors: [CodableColor(hex: "#F12711")!, CodableColor(hex: "#F5AF19")!], angleDegrees: 130)),
        BuiltInBackground(id: "nordic-sky", name: "Nordic Sky", fill: .gradient(colors: [CodableColor(hex: "#4FACFE")!, CodableColor(hex: "#00F2FE")!], angleDegrees: 135)),
        BuiltInBackground(id: "velvet-rose", name: "Velvet Rose", fill: .gradient(colors: [CodableColor(hex: "#DA22FF")!, CodableColor(hex: "#9733EE")!], angleDegrees: 135)),
        BuiltInBackground(id: "forest-pine", name: "Forest Pine", fill: .mesh(topLeft: CodableColor(hex: "#134E5E")!, topRight: CodableColor(hex: "#71B280")!, bottomLeft: CodableColor(hex: "#0B486B")!, bottomRight: CodableColor(hex: "#3B8686")!)),
        BuiltInBackground(id: "warm-sand", name: "Warm Sand", fill: .gradient(colors: [CodableColor(hex: "#F6D365")!, CodableColor(hex: "#FDA085")!], angleDegrees: 135)),
        BuiltInBackground(id: "cyber-neon", name: "Cyber Neon", fill: .mesh(topLeft: CodableColor(hex: "#FC00FF")!, topRight: CodableColor(hex: "#00DBDE")!, bottomLeft: CodableColor(hex: "#3A1C71")!, bottomRight: CodableColor(hex: "#FFAF7B")!)),
        BuiltInBackground(id: "obsidian-glow", name: "Obsidian Glow", fill: .mesh(topLeft: CodableColor(hex: "#141E30")!, topRight: CodableColor(hex: "#243B55")!, bottomLeft: CodableColor(hex: "#000000")!, bottomRight: CodableColor(hex: "#434343")!)),
        BuiltInBackground(id: "lavender-cloud", name: "Lavender Cloud", fill: .gradient(colors: [CodableColor(hex: "#E0C3FC")!, CodableColor(hex: "#8EC5FC")!], angleDegrees: 135)),
        BuiltInBackground(id: "mint-frost", name: "Mint Frost", fill: .gradient(colors: [CodableColor(hex: "#D4FC79")!, CodableColor(hex: "#96E6A1")!], angleDegrees: 135)),
        BuiltInBackground(id: "studio-light", name: "Studio Light", fill: .solid(CodableColor(hex: "#F3F4F6")!)),
        BuiltInBackground(id: "studio-dark", name: "Studio Dark", fill: .solid(CodableColor(hex: "#18181B")!)),
        BuiltInBackground(id: "transparent", name: "Transparent", fill: .transparent)
    ]
}

/// Complete configuration for framing a screenshot or video on a polished background.
nonisolated struct BackgroundConfig: Equatable, Hashable, Codable, Sendable {
    var enabled: Bool = false
    var fill: BackgroundFill = BuiltInBackground.all[2].fill
    var padding: CGFloat = 64
    var inset: CGFloat = 0
    var cornerRadius: CGFloat = 14
    var shadowRadius: CGFloat = 28
    var shadowOpacity: Double = 0.35
    var alignment: BackgroundAlignment = .center
    var aspectRatio: CanvasAspectRatio = .auto
    var autoBalance: Bool = false
}

/// User-saved reusable Background Tool preset.
nonisolated struct BackgroundPreset: Identifiable, Equatable, Hashable, Codable, Sendable {
    var id: UUID = UUID()
    var name: String
    var config: BackgroundConfig
}

/// Pure, testable framing & Auto Balance engine shared by Annotate and Video Studio.
nonisolated enum BackgroundRenderer {
    /// Inspects uniform edge bands around `image` and computes symmetric edge trims/insets
    /// so off-center screenshots look optically balanced inside a background frame.
    struct AutoBalanceResult: Equatable, Sendable {
        var insetTop: CGFloat
        var insetBottom: CGFloat
        var insetLeft: CGFloat
        var insetRight: CGFloat
        var edgeColor: CodableColor?
    }

    static func computeAutoBalance(for image: CGImage, tolerance: Int = 10) -> AutoBalanceResult {
        let width = image.width
        let height = image.height
        guard width >= 16, height >= 16 else {
            return AutoBalanceResult(insetTop: 0, insetBottom: 0, insetLeft: 0, insetRight: 0, edgeColor: nil)
        }
        // Downsample to at most 256px on longest edge for fast deterministic inspection.
        let scale = min(1.0, 256.0 / Double(max(width, height)))
        let sw = max(8, Int((Double(width) * scale).rounded()))
        let sh = max(8, Int((Double(height) * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: sw * sh * 4)
        guard let ctx = CGContext(
            data: &bytes,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: sw * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return AutoBalanceResult(insetTop: 0, insetBottom: 0, insetLeft: 0, insetRight: 0, edgeColor: nil)
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
            let i = (y * sw + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
        }
        func close(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int)) -> Bool {
            abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance && abs(a.3 - b.3) <= tolerance
        }

        // Reference border color from the 4 corners (requires at least 3 corners to agree).
        let corners = [pixel(0, 0), pixel(sw - 1, 0), pixel(0, sh - 1), pixel(sw - 1, sh - 1)]
        let ref = corners[0]
        let matchingCorners = corners.filter { close($0, ref) }.count
        guard matchingCorners >= 3 else {
            return AutoBalanceResult(insetTop: 0, insetBottom: 0, insetLeft: 0, insetRight: 0, edgeColor: nil)
        }

        func rowUniform(_ y: Int) -> Bool {
            var mismatch = 0
            for x in 0..<sw where !close(pixel(x, y), ref) {
                mismatch += 1
                if mismatch > max(1, sw / 40) { return false }
            }
            return true
        }
        func colUniform(_ x: Int) -> Bool {
            var mismatch = 0
            for y in 0..<sh where !close(pixel(x, y), ref) {
                mismatch += 1
                if mismatch > max(1, sh / 40) { return false }
            }
            return true
        }

        var top = 0
        while top < sh / 3 && rowUniform(top) { top += 1 }
        var bottom = 0
        while bottom < sh / 3 && rowUniform(sh - 1 - bottom) { bottom += 1 }
        var left = 0
        while left < sw / 3 && colUniform(left) { left += 1 }
        var right = 0
        while right < sw / 3 && colUniform(sw - 1 - right) { right += 1 }

        // Balance each axis by adding compensating padding on the tighter side (not cropping content).
        let invScale = 1.0 / scale
        let targetH = max(left, right)
        let targetV = max(top, bottom)
        let maxExtraH = CGFloat(width) * 0.35
        let maxExtraV = CGFloat(height) * 0.35
        let addLeft = min(maxExtraH, CGFloat(max(0, targetH - left)) * invScale)
        let addRight = min(maxExtraH, CGFloat(max(0, targetH - right)) * invScale)
        let addTop = min(maxExtraV, CGFloat(max(0, targetV - top)) * invScale)
        let addBottom = min(maxExtraV, CGFloat(max(0, targetV - bottom)) * invScale)
        let color = CodableColor(
            red: Double(ref.0) / 255,
            green: Double(ref.1) / 255,
            blue: Double(ref.2) / 255,
            alpha: Double(ref.3) / 255
        )
        return AutoBalanceResult(
            insetTop: addTop.rounded(),
            insetBottom: addBottom.rounded(),
            insetLeft: addLeft.rounded(),
            insetRight: addRight.rounded(),
            edgeColor: color
        )
    }

    /// Computes output canvas size and placed content rect (in AppKit bottom-left coordinates).
    static func layout(
        contentSize: CGSize,
        config: BackgroundConfig,
        autoBalance: AutoBalanceResult? = nil
    ) -> (canvasSize: CGSize, contentFrame: CGRect, cardFrame: CGRect) {
        let extraL = autoBalance?.insetLeft ?? 0
        let extraR = autoBalance?.insetRight ?? 0
        let extraT = autoBalance?.insetTop ?? 0
        let extraB = autoBalance?.insetBottom ?? 0
        let inset = max(0, config.inset)
        let cardSize = CGSize(
            width: contentSize.width + extraL + extraR + inset * 2,
            height: contentSize.height + extraT + extraB + inset * 2
        )
        let canvas = config.aspectRatio.outputSize(for: cardSize, padding: max(0, config.padding))
        let availW = max(0, canvas.width - config.padding * 2 - cardSize.width)
        let availH = max(0, canvas.height - config.padding * 2 - cardSize.height)
        let f = config.alignment.factors
        let cardOrigin = CGPoint(
            x: (config.padding + availW * f.x).rounded(),
            y: (config.padding + availH * f.y).rounded()
        )
        let cardFrame = CGRect(origin: cardOrigin, size: cardSize)
        let contentFrame = CGRect(
            x: cardFrame.minX + inset + extraL,
            y: cardFrame.minY + inset + extraB,
            width: contentSize.width,
            height: contentSize.height
        )
        return (canvas, contentFrame, cardFrame)
    }

    /// Draws the background fill directly into a CoreGraphics context covering `rect`.
    static func drawFill(_ fill: BackgroundFill, in cgContext: CGContext, rect: CGRect) {
        cgContext.saveGState()
        defer { cgContext.restoreGState() }
        switch fill {
        case .transparent:
            cgContext.clear(rect)
        case .solid(let color):
            cgContext.setFillColor(color.cgColor)
            cgContext.fill(rect)
        case .gradient(let colors, let angleDegrees):
            let cgColors = (colors.isEmpty ? [CodableColor.blue, CodableColor.purple] : colors).map(\.cgColor) as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cgColors, locations: nil) else { return }
            let radians = angleDegrees * .pi / 180
            let dx = cos(radians) * rect.width * 0.5
            let dy = sin(radians) * rect.height * 0.5
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let start = CGPoint(x: center.x - dx, y: center.y - dy)
            let end = CGPoint(x: center.x + dx, y: center.y + dy)
            cgContext.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        case .mesh(let tl, let tr, let bl, let br):
            // Render smooth 4-corner bilinear mesh gradient cleanly in CoreGraphics.
            cgContext.setFillColor(bl.cgColor)
            cgContext.fill(rect)
            let space = CGColorSpaceCreateDeviceRGB()
            let spots: [(CodableColor, CGPoint)] = [
                (tl, CGPoint(x: rect.minX, y: rect.maxY)),
                (tr, CGPoint(x: rect.maxX, y: rect.maxY)),
                (br, CGPoint(x: rect.maxX, y: rect.minY)),
                (bl, CGPoint(x: rect.minX, y: rect.minY))
            ]
            let radius = hypot(rect.width, rect.height) * 0.85
            for (color, center) in spots {
                let clear = CodableColor(red: color.red, green: color.green, blue: color.blue, alpha: 0)
                if let g = CGGradient(colorsSpace: space, colors: [color.cgColor, clear.cgColor] as CFArray, locations: [0, 1]) {
                    cgContext.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
                }
            }
        case .image(let path):
            if let nsImage = NSImage(contentsOfFile: path),
               let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let imgSize = CGSize(width: cgImage.width, height: cgImage.height)
                let scale = max(rect.width / max(1, imgSize.width), rect.height / max(1, imgSize.height))
                let drawW = imgSize.width * scale
                let drawH = imgSize.height * scale
                let drawRect = CGRect(x: rect.midX - drawW / 2, y: rect.midY - drawH / 2, width: drawW, height: drawH)
                cgContext.clip(to: rect)
                cgContext.draw(cgImage, in: drawRect)
            } else {
                cgContext.setFillColor(CodableColor(hex: "#203A43")!.cgColor)
                cgContext.fill(rect)
            }
        }
    }
}
