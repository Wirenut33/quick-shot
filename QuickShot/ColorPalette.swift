//
//  ColorPalette.swift
//  QuickShot
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Export format for saved screenshots.
nonisolated enum ImageExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case png = "PNG"
    case jpeg = "JPEG"
    case tiff = "TIFF"

    var id: String { rawValue }
    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .tiff: return "tiff"
        }
    }
    var contentType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        }
    }
}

/// RGBA color persisted cleanly in UserDefaults and `.quickshot` projects.
/// Decodes legacy `AnnotationColor` string values ("Red", "Blue", etc.) so
/// upgrading users never lose saved tool styles.
nonisolated struct CodableColor: Equatable, Hashable, Codable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }

    init(nsColor: NSColor) {
        let rgb = nsColor.usingColorSpace(.sRGB) ?? nsColor.usingColorSpace(.deviceRGB) ?? .systemRed
        self.init(
            red: Double(rgb.redComponent),
            green: Double(rgb.greenComponent),
            blue: Double(rgb.blueComponent),
            alpha: Double(rgb.alphaComponent)
        )
    }

    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6 || cleaned.count == 8, let value = UInt64(cleaned, radix: 16) else { return nil }
        if cleaned.count == 6 {
            self.init(
                red: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255,
                alpha: 1
            )
        } else {
            self.init(
                red: Double((value >> 24) & 0xFF) / 255,
                green: Double((value >> 16) & 0xFF) / 255,
                blue: Double((value >> 8) & 0xFF) / 255,
                alpha: Double(value & 0xFF) / 255
            )
        }
    }

    // Named presets matching legacy AnnotationColor cases + extended palette.
    static let red = CodableColor(red: 1.0, green: 0.231, blue: 0.188)
    static let orange = CodableColor(red: 1.0, green: 0.584, blue: 0.0)
    static let yellow = CodableColor(red: 1.0, green: 0.8, blue: 0.0)
    static let green = CodableColor(red: 0.157, green: 0.804, blue: 0.255)
    static let blue = CodableColor(red: 0.0, green: 0.478, blue: 1.0)
    static let purple = CodableColor(red: 0.686, green: 0.322, blue: 0.871)
    static let pink = CodableColor(red: 1.0, green: 0.176, blue: 0.333)
    static let cyan = CodableColor(red: 0.196, green: 0.678, blue: 0.902)
    static let white = CodableColor(red: 1, green: 1, blue: 1)
    static let black = CodableColor(red: 0, green: 0, blue: 0)

    static let standardSwatches: [CodableColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .pink, .white, .black
    ]

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    var cgColor: CGColor {
        nsColor.cgColor
    }

    var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    var hexString: String {
        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    var displayName: String {
        switch self {
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .cyan: return "Cyan"
        case .white: return "White"
        case .black: return "Black"
        default: return hexString
        }
    }

    private enum CodingKeys: String, CodingKey { case red, green, blue, alpha }

    init(from decoder: Decoder) throws {
        // Legacy v1.5 UserDefaults stored AnnotationColor raw string names ("Red", "Blue", ...).
        if let single = try? decoder.singleValueContainer(), let legacy = try? single.decode(String.self) {
            if let mapped = Self.fromLegacyName(legacy) {
                self = mapped
                return
            }
            if let fromHex = CodableColor(hex: legacy) {
                self = fromHex
                return
            }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        red = try container.decode(Double.self, forKey: .red)
        green = try container.decode(Double.self, forKey: .green)
        blue = try container.decode(Double.self, forKey: .blue)
        alpha = try container.decodeIfPresent(Double.self, forKey: .alpha) ?? 1
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(red, forKey: .red)
        try container.encode(green, forKey: .green)
        try container.encode(blue, forKey: .blue)
        try container.encode(alpha, forKey: .alpha)
    }

    static func fromLegacyName(_ name: String) -> CodableColor? {
        switch name.lowercased() {
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "blue": return .blue
        case "black": return .black
        case "white": return .white
        case "purple": return .purple
        case "pink": return .pink
        case "cyan": return .cyan
        default: return nil
        }
    }
}

/// Samples a pixel color anywhere on screen using macOS's native `NSColorSampler`.
@MainActor
enum ScreenColorSampler {
    static func pickColor(completion: @escaping (CodableColor?) -> Void) {
        let sampler = NSColorSampler()
        sampler.show { selected in
            guard let selected else { completion(nil); return }
            completion(CodableColor(nsColor: selected))
        }
    }
}
