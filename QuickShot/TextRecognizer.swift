//
//  TextRecognizer.swift
//  QuickShot
//

import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Settings for on-device text recognition.
nonisolated struct OCROptions: Equatable, Hashable, Codable, Sendable {
    /// BCP-47 language code (e.g. "en-US", "es-ES", "ja-JP"), or nil for automatic detection.
    var languageCode: String? = nil
    /// Keeps line breaks between detected lines when true; joins into flowing text when false.
    var keepLineBreaks: Bool = true
}

/// Reads text and QR codes from an image. Everything runs on this Mac; nothing is sent anywhere.
nonisolated enum TextRecognizer {
    /// All BCP-47 recognition languages supported on this Mac (30+ on macOS 15+).
    static func supportedLanguages() -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? ["en-US"]
    }

    /// Recognised lines in reading order, followed by any QR code contents that are
    /// not already part of the text. Empty when the image holds neither.
    static func recognize(_ image: CGImage, options: OCROptions = OCROptions()) throws -> String {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        if let code = options.languageCode, !code.isEmpty {
            text.automaticallyDetectsLanguage = false
            text.recognitionLanguages = [code]
        } else {
            text.automaticallyDetectsLanguage = true
        }

        let codes = VNDetectBarcodesRequest()
        codes.symbologies = [.qr]

        try VNImageRequestHandler(cgImage: image, options: [:]).perform([text, codes])

        let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        var body = lines.joined(separator: options.keepLineBreaks ? "\n" : " ")
        let payloads = (codes.results ?? []).compactMap(\.payloadStringValue)
        for payload in payloads where !body.contains(payload) {
            body = body.isEmpty ? payload : body + "\n" + payload
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Detects bounding boxes of text lines in image pixel coordinates (bottom-left origin)
    /// for Smart Highlighter text-size snapping.
    static func detectTextBoxes(_ image: CGImage) throws -> [CGRect] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        return (request.results ?? []).map { obs in
            let b = obs.boundingBox
            return CGRect(x: b.minX * w, y: b.minY * h, width: b.width * w, height: b.height * h)
        }
    }

    /// Runs recognition away from the main thread.
    static func recognizeInBackground(_ image: CGImage, options: OCROptions = OCROptions()) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try TextRecognizer.recognize(image, options: options)
        }.value
    }

    /// Recognises text from an image file on disk.
    static func recognizeFile(at url: URL, options: OCROptions = OCROptions()) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw NSError(domain: "QuickShot.OCR", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not read image at \(url.lastPathComponent)."])
            }
            return try TextRecognizer.recognize(image, options: options)
        }.value
    }
}
