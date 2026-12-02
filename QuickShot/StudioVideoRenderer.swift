//
//  StudioVideoRenderer.swift
//  QuickShot
//

import AppKit
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Native Apple Silicon hardware-accelerated Studio Mode video & GIF renderer.
/// Composites 20+ backgrounds, platform aspect ratios (16:9 / 1:1 / 9:16 / 4:3 / 4:5),
/// rounded corners, drop shadows, smooth cursor-following Smart Zooms, velocity-coupled
/// directional Motion Blur, custom cursor & click ripples, and multi-cut audio mixing.
nonisolated enum StudioVideoRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Computes even H.264 output dimensions for a source video under `config.background`.
    static func outputSize(for naturalSize: CGSize, config: StudioEditConfig) -> (width: Int, height: Int) {
        let raw: CGSize
        if config.background.enabled {
            let layout = BackgroundRenderer.layout(contentSize: naturalSize, config: config.background)
            raw = layout.canvasSize
        } else {
            raw = naturalSize
        }
        // Cap longest edge to 3840 (4K) and ensure even dimensions for H.264.
        let cap: CGFloat = 3840
        let scale = min(1, cap / max(1, max(raw.width, raw.height)))
        func even(_ v: CGFloat) -> Int {
            let px = Int((v * scale).rounded())
            return max(2, px - px % 2)
        }
        return (even(raw.width), even(raw.height))
    }

    /// Exports a Studio-edited MP4 or MOV movie with hardware H.264 VideoToolbox encoding
    /// and synchronized multi-cut mixed audio.
    @concurrent nonisolated static func exportStudioMovie(
        from source: URL,
        config: StudioEditConfig,
        telemetry: CursorTelemetry?,
        fileType: AVFileType,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        // Fast passthrough when no Studio visual effects or middle cuts are requested.
        let needsCustomCursor = config.cursorEnabled && config.cursorStyle != .hidden && (telemetry?.cursorHiddenInVideo == true)
        let needsCustomClicks = config.clickEnabled && telemetry != nil && !(telemetry?.clicks.isEmpty ?? true)
        let hasVisualStudio = config.background.enabled || !config.zoomSegments.isEmpty || needsCustomCursor || needsCustomClicks || !config.cuts.isEmpty
        if !hasVisualStudio {
            let edit = VideoEdit(start: config.trimStart, end: config.trimEnd, includesAudio: config.includesAudio)
            try await VideoExporter.exportMovie(from: source, edit: edit, to: destination, fileType: fileType)
            progress(1)
            return
        }

        let asset = AVURLAsset(url: source)
        let totalDuration = try await asset.load(.duration).seconds
        let kept = StudioTimelineEngine.keptSourceRanges(
            duration: totalDuration,
            trimStart: config.trimStart,
            trimEnd: config.trimEnd,
            cuts: config.cuts
        )
        let outDuration = StudioTimelineEngine.totalKeptDuration(ranges: kept)
        guard !kept.isEmpty, outDuration >= 0.05 else { throw VideoExportError.emptyRange }
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.noVideo
        }

        let videoSpan = try await videoTrack.load(.timeRange)
        let firstFrameTime = videoSpan.start.seconds
        let lastFrameTime = max(firstFrameTime, videoSpan.end.seconds - 0.001)
        let transformed = try await videoTrack.load(.naturalSize).applying(videoTrack.load(.preferredTransform))
        let natural = CGSize(width: max(2, abs(transformed.width)), height: max(2, abs(transformed.height)))
        let outDims = outputSize(for: natural, config: config)
        let fps = max(15, min(60, config.outputFrameRate))
        let frameCount = max(1, Int((outDuration * Double(fps)).rounded(.up)))

        // Prepare smoothed telemetry samples once.
        let smoothedSamples = telemetry.map { CursorSmoother.smooth($0.samples, strength: config.cursorSmoothing) } ?? []
        let clicks = telemetry?.clicks ?? []
        let renderCursor = config.cursorEnabled && config.cursorStyle != .hidden && !smoothedSamples.isEmpty
            && (telemetry?.cursorHiddenInVideo == true || config.cursorStyle == .ring || config.cursorStyle == .spotlight)

        // Prepare background image once (constant across all frames).
        let bgCGImage = config.background.enabled
            ? renderStaticBackground(size: CGSize(width: outDims.width, height: outDims.height), fill: config.background.fill)
            : nil

        // Prepare mixed multi-cut audio file if audio is present & enabled.
        let sourceAudioTracks = config.includesAudio ? (try await asset.loadTracks(withMediaType: .audio)) : []
        var audioAsset: AVURLAsset?
        var tempAudioURL: URL?
        defer { if let tempAudioURL { try? FileManager.default.removeItem(at: tempAudioURL) } }
        if !sourceAudioTracks.isEmpty {
            let mixed = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot-studio-audio-\(UUID().uuidString).m4a")
            if try await buildCutAudio(from: asset, audioTracks: sourceAudioTracks, keptRanges: kept, to: mixed) {
                tempAudioURL = mixed
                audioAsset = AVURLAsset(url: mixed)
            }
        }

        // Write final video + audio via AVAssetWriter (VideoToolbox hardware H.264).
        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        let bitrate = max(1_200_000, Int(Double(outDims.width * outDims.height * fps) * config.outputQuality.bitsPerPixelFactor))
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outDims.width,
            AVVideoHeightKey: outDims.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: outDims.width,
                kCVPixelBufferHeightKey as String: outDims.height,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
        )
        guard writer.canAdd(videoInput) else { throw VideoExportError.failed("Could not configure hardware video encoder.") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        var audioReader: AVAssetReader?
        var audioReaderOutput: AVAssetReaderTrackOutput?
        if let audioAsset, let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first {
            let reader = try AVAssetReader(asset: audioAsset)
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            if reader.canAdd(out) {
                reader.add(out)
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 192_000
                ])
                aIn.expectsMediaDataInRealTime = false
                if writer.canAdd(aIn) {
                    writer.add(aIn)
                    audioInput = aIn
                    audioReader = reader
                    audioReaderOutput = out
                }
            }
        }

        guard writer.startWriting() else {
            throw VideoExportError.failed(writer.error?.localizedDescription ?? "Could not start Studio export.")
        }
        writer.startSession(atSourceTime: .zero)
        audioReader?.startReading()

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5 / Double(fps), preferredTimescale: 6_000)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25 / Double(fps), preferredTimescale: 6_000)

        let outCGSize = CGSize(width: outDims.width, height: outDims.height)
        var nextVideoIndex = 0
        var pendingAudio: CMSampleBuffer? = audioReaderOutput?.copyNextSampleBuffer()
        var audioDone = (audioInput == nil || pendingAudio == nil)
        var videoDone = (frameCount == 0)
        if audioDone { audioInput?.markAsFinished() }
        if videoDone { videoInput.markAsFinished() }

        while !videoDone || !audioDone {
            try Task.checkCancellation()
            var progressed = false

            let videoPTS = Double(nextVideoIndex) / Double(fps)

            // Interleave audio with video so AVAssetWriter never stalls waiting for the lagging track.
            while !audioDone, let aIn = audioInput, aIn.isReadyForMoreMediaData {
                let audioPTS = pendingAudio.map { CMSampleBufferGetPresentationTimeStamp($0).seconds } ?? .infinity
                if !videoDone && audioPTS > videoPTS + 0.1 && videoInput.isReadyForMoreMediaData {
                    break
                }
                guard let sample = pendingAudio else {
                    audioDone = true
                    aIn.markAsFinished()
                    break
                }
                if !aIn.append(sample) {
                    audioDone = true
                    aIn.markAsFinished()
                    break
                }
                pendingAudio = audioReaderOutput?.copyNextSampleBuffer()
                if pendingAudio == nil {
                    audioDone = true
                    aIn.markAsFinished()
                }
                progressed = true
            }

            if !videoDone, videoInput.isReadyForMoreMediaData {
                let index = nextVideoIndex
                let outTime = Double(index) / Double(fps)
                let srcTime = StudioTimelineEngine.sourceTime(forOutputTime: outTime, keptRanges: kept)
                let clampedSrc = min(max(srcTime, firstFrameTime), lastFrameTime)

                let rawFrame: CGImage
                do {
                    rawFrame = try await generator.image(at: CMTime(seconds: clampedSrc, preferredTimescale: 6_000)).image
                } catch {
                    writer.cancelWriting()
                    audioReader?.cancelReading()
                    throw VideoExportError.failed(error.localizedDescription)
                }

                let camera = StudioTimelineEngine.cameraState(at: srcTime, segments: config.zoomSegments, smoothedSamples: smoothedSamples)
                let cursorPos = renderCursor ? CursorSmoother.position(at: srcTime, in: smoothedSamples) : nil
                let composed = composeFrame(
                    sourceFrame: rawFrame,
                    outputSize: outCGSize,
                    backgroundImage: bgCGImage,
                    config: config,
                    camera: camera,
                    cursor: cursorPos,
                    clicks: config.clickEnabled ? clicks : [],
                    sourceTime: srcTime
                )

                guard let pool = adaptor.pixelBufferPool else {
                    writer.cancelWriting()
                    audioReader?.cancelReading()
                    throw VideoExportError.failed("No pixel buffer pool available.")
                }
                var pixelBuffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
                guard let buffer = pixelBuffer else {
                    writer.cancelWriting()
                    audioReader?.cancelReading()
                    throw VideoExportError.failed("Could not allocate frame buffer.")
                }
                draw(composed, into: buffer, size: outCGSize)
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
                    writer.cancelWriting()
                    audioReader?.cancelReading()
                    throw VideoExportError.failed(writer.error?.localizedDescription ?? "Failed to append Studio video frame.")
                }
                nextVideoIndex += 1
                if nextVideoIndex >= frameCount {
                    videoDone = true
                    videoInput.markAsFinished()
                }
                progress(Double(nextVideoIndex) / Double(frameCount) * 0.92)
                progressed = true
            }

            if !progressed {
                if writer.status == .failed || writer.status == .cancelled {
                    audioReader?.cancelReading()
                    throw VideoExportError.failed(writer.error?.localizedDescription ?? "Studio export aborted.")
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
        }

        if let audioReader, audioReader.status == .failed {
            writer.cancelWriting()
            throw VideoExportError.failed(audioReader.error?.localizedDescription ?? "Studio audio reader failed.")
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw VideoExportError.failed(writer.error?.localizedDescription ?? "Studio export failed.")
        }
        progress(1)
    }

    /// Exports a Studio-styled looping GIF applying backgrounds, aspect ratio, smart zooms,
    /// smoothed cursor, click ripples, and multi-cut trims.
    @concurrent nonisolated static func exportStudioGIF(
        from source: URL,
        config: StudioEditConfig,
        telemetry: CursorTelemetry?,
        frameRate: Int,
        maxWidth: Int,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let needsCustomCursor = config.cursorEnabled && config.cursorStyle != .hidden && (telemetry?.cursorHiddenInVideo == true)
        let needsCustomClicks = config.clickEnabled && telemetry != nil && !(telemetry?.clicks.isEmpty ?? true)
        let hasVisualStudio = config.background.enabled || !config.zoomSegments.isEmpty || needsCustomCursor || needsCustomClicks || !config.cuts.isEmpty
        if !hasVisualStudio {
            try await VideoExporter.exportGIF(
                from: source, start: config.trimStart, end: config.trimEnd,
                frameRate: frameRate, maxWidth: maxWidth, to: destination, progress: progress
            )
            return
        }

        let asset = AVURLAsset(url: source)
        let totalDuration = try await asset.load(.duration).seconds
        let kept = StudioTimelineEngine.keptSourceRanges(
            duration: totalDuration, trimStart: config.trimStart, trimEnd: config.trimEnd, cuts: config.cuts
        )
        let outDuration = StudioTimelineEngine.totalKeptDuration(ranges: kept)
        guard !kept.isEmpty, outDuration >= 0.05,
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.emptyRange
        }

        let videoSpan = try await track.load(.timeRange)
        let firstFrameTime = videoSpan.start.seconds
        let lastFrameTime = max(firstFrameTime, videoSpan.end.seconds - 0.001)
        let transformed = try await track.load(.naturalSize).applying(track.load(.preferredTransform))
        let natural = CGSize(width: max(2, abs(transformed.width)), height: max(2, abs(transformed.height)))
        let studioDims = outputSize(for: natural, config: config)
        let gifSize = RecordingGeometry.gifSize(natural: CGSize(width: studioDims.width, height: studioDims.height), maxWidth: maxWidth)
        let times = RecordingGeometry.frameTimes(start: 0, duration: outDuration, frameRate: frameRate)
        guard !times.isEmpty, gifSize.width > 0 else { throw VideoExportError.emptyRange }

        let smoothedSamples = telemetry.map { CursorSmoother.smooth($0.samples, strength: config.cursorSmoothing) } ?? []
        let clicks = telemetry?.clicks ?? []
        let renderCursor = config.cursorEnabled && config.cursorStyle != .hidden && !smoothedSamples.isEmpty
            && (telemetry?.cursorHiddenInVideo == true || config.cursorStyle == .ring || config.cursorStyle == .spotlight)
        let bgCGImage = config.background.enabled ? renderStaticBackground(size: gifSize, fill: config.background.fill) : nil

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5 / Double(frameRate), preferredTimescale: 6_000)
        generator.requestedTimeToleranceAfter = .zero

        try? FileManager.default.removeItem(at: destination)
        guard let output = CGImageDestinationCreateWithURL(destination as CFURL, UTType.gif.identifier as CFString, times.count, nil) else {
            throw VideoExportError.failed("QuickShot could not create the GIF file.")
        }
        CGImageDestinationSetProperties(output, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)

        for (index, outTime) in times.enumerated() {
            try Task.checkCancellation()
            let srcTime = StudioTimelineEngine.sourceTime(forOutputTime: outTime, keptRanges: kept)
            let clampedSrc = min(max(srcTime, firstFrameTime), lastFrameTime)
            let raw = try await generator.image(at: CMTime(seconds: clampedSrc, preferredTimescale: 6_000)).image
            let camera = StudioTimelineEngine.cameraState(at: srcTime, segments: config.zoomSegments, smoothedSamples: smoothedSamples)
            let cursorPos = renderCursor ? CursorSmoother.position(at: srcTime, in: smoothedSamples) : nil
            let frame = composeFrame(
                sourceFrame: raw,
                outputSize: gifSize,
                backgroundImage: bgCGImage,
                config: config,
                camera: camera,
                cursor: cursorPos,
                clicks: config.clickEnabled ? clicks : [],
                sourceTime: srcTime
            )
            let nextTime = index + 1 < times.count ? times[index + 1] : outDuration
            let delay = RecordingGeometry.gifDelay(from: outTime, to: nextTime)
            CGImageDestinationAddImage(output, frame, [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]
            ] as CFDictionary)
            progress(Double(index + 1) / Double(times.count))
        }
        guard CGImageDestinationFinalize(output) else {
            throw VideoExportError.failed("QuickShot could not finish the GIF file.")
        }
    }

    /// Composes one single Studio frame (also reusable for live preview thumbnails & unit tests!).
    static func composeFrame(
        sourceFrame: CGImage,
        outputSize: CGSize,
        backgroundImage: CGImage?,
        config: StudioEditConfig,
        camera: StudioCameraState,
        cursor: (x: CGFloat, y: CGFloat, isPressed: Bool)?,
        clicks: [ClickEvent],
        sourceTime: Double
    ) -> CGImage {
        let outW = max(2, Int(outputSize.width.rounded()))
        let outH = max(2, Int(outputSize.height.rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return sourceFrame }

        let fullRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        if let bg = backgroundImage {
            ctx.draw(bg, in: fullRect)
        } else if config.background.enabled {
            BackgroundRenderer.drawFill(config.background.fill, in: ctx, rect: fullRect)
        } else {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(fullRect)
        }

        // Compute content card frame scaled cleanly to outputSize.
        let srcSize = CGSize(width: sourceFrame.width, height: sourceFrame.height)
        let cardFrame: CGRect
        let cornerRadius: CGFloat
        if config.background.enabled {
            let unscaled = BackgroundRenderer.layout(contentSize: srcSize, config: config.background)
            let sx = fullRect.width / max(1, unscaled.canvasSize.width)
            let sy = fullRect.height / max(1, unscaled.canvasSize.height)
            cardFrame = CGRect(
                x: unscaled.contentFrame.minX * sx,
                y: unscaled.contentFrame.minY * sy,
                width: unscaled.contentFrame.width * sx,
                height: unscaled.contentFrame.height * sy
            )
            cornerRadius = config.background.cornerRadius * min(sx, sy)
        } else {
            let fit = min(fullRect.width / max(1, srcSize.width), fullRect.height / max(1, srcSize.height))
            let w = srcSize.width * fit, h = srcSize.height * fit
            cardFrame = CGRect(x: fullRect.midX - w / 2, y: fullRect.midY - h / 2, width: w, height: h)
            cornerRadius = 0
        }

        // Compute zoomed crop inside sourceFrame (top-left coordinates for CGImage.cropping).
        let zoom = max(1.0, camera.scale)
        let cropW = CGFloat(sourceFrame.width) / zoom
        let cropH = CGFloat(sourceFrame.height) / zoom
        let desiredCenterX = camera.focusX * CGFloat(sourceFrame.width)
        let desiredCenterY = camera.focusY * CGFloat(sourceFrame.height)
        let cropX = min(max(0, desiredCenterX - cropW / 2), CGFloat(sourceFrame.width) - cropW)
        let cropY = min(max(0, desiredCenterY - cropH / 2), CGFloat(sourceFrame.height) - cropH)
        let cropRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
        var drawnFrame = sourceFrame.cropping(to: cropRect.integral) ?? sourceFrame

        // Apply directional Motion Blur when camera velocity is significant.
        if config.motionBlurIntensity > 0.01 && camera.velocity > 0.004 {
            let radius = min(22.0, Double(camera.velocity) * 260.0 * config.motionBlurIntensity)
            if radius >= 0.8 {
                let ci = CIImage(cgImage: drawnFrame)
                if let blur = CIFilter(name: "CIMotionBlur") {
                    blur.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
                    blur.setValue(radius, forKey: kCIInputRadiusKey)
                    blur.setValue(Double(-camera.motionAngle), forKey: kCIInputAngleKey)
                    if let out = blur.outputImage?.cropped(to: ci.extent),
                       let cg = ciContext.createCGImage(out, from: ci.extent) {
                        drawnFrame = cg
                    }
                }
            }
        }

        // Draw card shadow if background enabled.
        if config.background.enabled && config.background.shadowRadius > 0 {
            ctx.saveGState()
            let shadowPath = CGPath(roundedRect: cardFrame, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.setShadow(
                offset: CGSize(width: 0, height: -config.background.shadowRadius * 0.35),
                blur: config.background.shadowRadius,
                color: CGColor(gray: 0, alpha: config.background.shadowOpacity)
            )
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.addPath(shadowPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Clip to rounded card & draw zoomed frame.
        ctx.saveGState()
        let clipPath = CGPath(roundedRect: cardFrame, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(drawnFrame, in: cardFrame)

        // Helper mapping normalized video coords (top-left) -> card pixel coords (bottom-left CGContext).
        func mapPoint(nx: CGFloat, ny: CGFloat) -> CGPoint {
            let srcX = nx * CGFloat(sourceFrame.width)
            let srcY = ny * CGFloat(sourceFrame.height)
            let relX = (srcX - cropRect.minX) / max(1, cropRect.width)
            let relY = (srcY - cropRect.minY) / max(1, cropRect.height)
            return CGPoint(
                x: cardFrame.minX + relX * cardFrame.width,
                y: cardFrame.maxY - relY * cardFrame.height
            )
        }

        // Render active click ripples.
        for click in clicks {
            let age = sourceTime - click.time
            guard age >= 0 && age <= 0.42 else { continue }
            let progress = CGFloat(age / 0.42)
            let pt = mapPoint(nx: click.x, ny: click.y)
            let scaleRatio = cardFrame.width / max(1, CGFloat(sourceFrame.width)) * zoom
            let baseDiameter = config.clickSize * max(0.75, scaleRatio)
            let diameter = config.clickAnimated ? baseDiameter * (0.45 + 0.85 * progress) : baseDiameter
            let alpha = config.clickAnimated ? Double(1.0 - progress) : 0.75
            let ringRect = CGRect(x: pt.x - diameter / 2, y: pt.y - diameter / 2, width: diameter, height: diameter)
            let color = CodableColor(
                red: config.clickColor.red,
                green: config.clickColor.green,
                blue: config.clickColor.blue,
                alpha: alpha * (config.clickStyle == .filled ? 0.45 : 0.95)
            ).cgColor
            if config.clickStyle == .filled {
                ctx.setFillColor(color)
                ctx.fillEllipse(in: ringRect)
            } else {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(max(2, 3.5 * scaleRatio))
                ctx.strokeEllipse(in: ringRect)
            }
        }

        // Render crisp smoothed custom cursor.
        if let cursor, cursor.x >= -0.05 && cursor.x <= 1.05 && cursor.y >= -0.05 && cursor.y <= 1.05 {
            let pt = mapPoint(nx: cursor.x, ny: cursor.y)
            let unit = max(14, 24 * config.cursorSize * (cardFrame.width / max(1, CGFloat(sourceFrame.width))))
            drawCustomCursor(at: pt, size: unit, style: config.cursorStyle, pressed: cursor.isPressed, in: ctx)
        }

        ctx.restoreGState()
        return ctx.makeImage() ?? sourceFrame
    }

    private static func drawCustomCursor(at pt: CGPoint, size: CGFloat, style: StudioCursorStyle, pressed: Bool, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let pressScale: CGFloat = pressed ? 0.86 : 1.0
        let s = size * pressScale

        switch style {
        case .hidden:
            return
        case .ring:
            let r = CGRect(x: pt.x - s * 0.65, y: pt.y - s * 0.65, width: s * 1.3, height: s * 1.3)
            ctx.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.1, alpha: 0.35))
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
            ctx.setLineWidth(2.5)
            ctx.strokeEllipse(in: r)
            fallthrough
        case .arrow:
            // Classic crisp macOS-style vector pointer tip at `pt`.
            let path = CGMutablePath()
            path.move(to: pt)
            path.addLine(to: CGPoint(x: pt.x, y: pt.y - s))
            path.addLine(to: CGPoint(x: pt.x + s * 0.27, y: pt.y - s * 0.74))
            path.addLine(to: CGPoint(x: pt.x + s * 0.48, y: pt.y - s * 1.08))
            path.addLine(to: CGPoint(x: pt.x + s * 0.63, y: pt.y - s * 0.99))
            path.addLine(to: CGPoint(x: pt.x + s * 0.42, y: pt.y - s * 0.65))
            path.addLine(to: CGPoint(x: pt.x + s * 0.74, y: pt.y - s * 0.64))
            path.closeSubpath()
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: CGColor(gray: 0, alpha: 0.45))
            ctx.addPath(path)
            ctx.setFillColor(CGColor(gray: 0.05, alpha: 1))
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.setLineWidth(max(1.5, s * 0.08))
            ctx.setLineJoin(.round)
            ctx.strokePath()
        case .spotlight:
            let r = CGRect(x: pt.x - s * 0.9, y: pt.y - s * 0.9, width: s * 1.8, height: s * 1.8)
            ctx.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.2, alpha: 0.42))
            ctx.fillEllipse(in: r)
            let dot = CGRect(x: pt.x - s * 0.22, y: pt.y - s * 0.22, width: s * 0.44, height: s * 0.44)
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
            ctx.fillEllipse(in: dot)
        }
    }

    private static func renderStaticBackground(size: CGSize, fill: BackgroundFill) -> CGImage? {
        let w = max(2, Int(size.width.rounded()))
        let h = max(2, Int(size.height.rounded()))
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        BackgroundRenderer.drawFill(fill, in: ctx, rect: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static func draw(_ image: CGImage, into buffer: CVPixelBuffer, size: CGSize) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if let ctx = CGContext(
            data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo
        ) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    private static func buildCutAudio(
        from asset: AVURLAsset,
        audioTracks: [AVAssetTrack],
        keptRanges: [(start: Double, end: Double)],
        to destination: URL
    ) async throws -> Bool {
        let composition = AVMutableComposition()
        var compTracks: [AVMutableCompositionTrack] = []
        for sourceTrack in audioTracks {
            let trackRange = try await sourceTrack.load(.timeRange)
            guard let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            var cursor = CMTime.zero
            var insertedAny = false
            for seg in keptRanges {
                let requested = CMTimeRange(
                    start: CMTime(seconds: seg.start, preferredTimescale: 6_000),
                    end: CMTime(seconds: seg.end, preferredTimescale: 6_000)
                )
                let inter = trackRange.intersection(requested)
                if !inter.isEmpty {
                    try compTrack.insertTimeRange(inter, of: sourceTrack, at: cursor + (inter.start - requested.start))
                    insertedAny = true
                }
                cursor = cursor + requested.duration
            }
            if insertedAny { compTracks.append(compTrack) } else { composition.removeTrack(compTrack) }
        }
        guard !compTracks.isEmpty else { return false }
        try await VideoExporter.mixAudioPublic(compTracks, of: composition, to: destination)
        return true
    }
}
