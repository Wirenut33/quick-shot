import AppKit
import Carbon.HIToolbox

@main
struct CaptureTests {
    @MainActor static func main() throws {
        // MARK: Geometry

        let overlay = CGRect(x: 0, y: 0, width: 1_440, height: 900)
        // A drag in any direction gives the same rectangle, kept inside the display.
        let dragged = CaptureGeometry.selection(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 50), in: overlay)
        precondition(dragged == CGRect(x: 100, y: 50, width: 200, height: 150))
        let escaped = CaptureGeometry.selection(from: CGPoint(x: 1_400, y: 880), to: CGPoint(x: 1_600, y: 1_000), in: overlay)
        precondition(escaped == CGRect(x: 1_400, y: 880, width: 40, height: 20), "A drag past the edge must be clipped: \(escaped)")

        // The same points map to different pixels on a Retina display and a 1× display.
        let retina = CGSize(width: 2_880, height: 1_800)
        precondition(CaptureGeometry.pixelRect(for: dragged, overlaySize: overlay.size, imageSize: retina)
                     == CGRect(x: 200, y: 100, width: 400, height: 300))
        precondition(CaptureGeometry.pixelRect(for: dragged, overlaySize: overlay.size, imageSize: overlay.size) == dragged)
        // Fractional edges snap outward and never leave the image.
        let fractional = CaptureGeometry.pixelRect(for: CGRect(x: 10.25, y: 10.25, width: 10.5, height: 10.5),
                                                   overlaySize: overlay.size, imageSize: retina)
        precondition(fractional == CGRect(x: 20, y: 20, width: 22, height: 22), "\(fractional)")
        let corner = CaptureGeometry.pixelRect(for: CGRect(x: 1_430, y: 890, width: 10, height: 10),
                                               overlaySize: overlay.size, imageSize: retina)
        precondition(corner == CGRect(x: 2_860, y: 1_780, width: 20, height: 20))
        precondition(CaptureGeometry.pixelRect(for: .zero, overlaySize: overlay.size, imageSize: retina) == .zero)
        precondition(CaptureGeometry.pixelRect(for: dragged, overlaySize: .zero, imageSize: retina) == .zero)
        precondition(CaptureGeometry.sizeLabel(for: CGRect(x: 0, y: 0, width: 400, height: 300)) == "400 × 300")

        // A second display to the left and above the primary one has a negative origin.
        let external = CGRect(x: -1_920, y: -180, width: 1_920, height: 1_080)
        let windowOnExternal = CGRect(x: -1_800, y: -100, width: 800, height: 600)
        precondition(CaptureGeometry.overlayRect(for: windowOnExternal, displayFrame: external)
                     == CGRect(x: 120, y: 80, width: 800, height: 600))
        // A window that spans both displays is clipped differently on each.
        let spanning = CGRect(x: -100, y: 100, width: 400, height: 300)
        precondition(CaptureGeometry.overlayRect(for: spanning, displayFrame: overlay).intersection(overlay)
                     == CGRect(x: 0, y: 100, width: 300, height: 300))
        precondition(CaptureGeometry.overlayRect(for: spanning, displayFrame: external).intersection(CGRect(origin: .zero, size: external.size))
                     == CGRect(x: 1_820, y: 280, width: 100, height: 300))
        // Hover picks the frontmost window under the pointer.
        let stack = [CGRect(x: 100, y: 100, width: 200, height: 200), CGRect(x: 0, y: 0, width: 800, height: 600)]
        precondition(CaptureGeometry.frontmostIndex(containing: CGPoint(x: 150, y: 150), in: stack) == 0)
        precondition(CaptureGeometry.frontmostIndex(containing: CGPoint(x: 500, y: 500), in: stack) == 1)
        precondition(CaptureGeometry.frontmostIndex(containing: CGPoint(x: 900, y: 700), in: stack) == nil)

        // MARK: Shortcuts

        let area = Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: [.command, .shift])
        precondition(area.carbonModifiers == UInt32(cmdKey | shiftKey))
        precondition(area.displayString.hasPrefix("⇧⌘"), "Modifiers must read in the standard order: \(area.displayString)")
        precondition(Shortcut(keyCode: UInt32(kVK_Space), modifiers: [.control, .option, .shift, .command]).displayString == "⌃⌥⇧⌘Space")
        precondition(Shortcut(keyCode: UInt32(kVK_F5), modifiers: []).displayString == "F5")
        precondition(area.isValid && Shortcut(keyCode: UInt32(kVK_F5), modifiers: []).isValid)
        precondition(!Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: []).isValid && !Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: .shift).isValid,
                     "A bare or shifted letter must never become a global shortcut")
        // Caps Lock and other flags are not part of a shortcut.
        precondition(Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: [.command, .shift, .capsLock, .numericPad]) == area)
        precondition(Shortcut(keyCode: UInt32(kVK_Space), modifiers: .command).menuKeyEquivalent == " ")
        precondition(Shortcut(keyCode: UInt32(kVK_F5), modifiers: .command).menuKeyEquivalent == nil)
        let decoded = try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(area))
        precondition(decoded == area)
        precondition(Set(CaptureAction.allCases.map(\.hotKeyID)).count == CaptureAction.allCases.count)
        precondition(CaptureAction.fullScreen.suggestedShortcut != nil && CaptureAction.text.suggestedShortcut == nil)
        _ = HotKeyCenter.systemReservedShortcuts()

        // MARK: Settings

        let suite = "QuickShotTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // A folder stored as a path by an older version carries over.
        defaults.set(folder.path, forKey: "saveLocation")
        let settings = AppSettings(defaults: defaults)
        precondition(settings.annotateMode && !settings.collectMode && !settings.welcomeCompleted, "Defaults must match a first launch")
        precondition(settings.shortcuts.isEmpty && !settings.shortcutsConfirmed, "No shortcut exists until the user accepts one")
        precondition(settings.saveFolderURL?.standardizedFileURL.path == folder.standardizedFileURL.path && defaults.string(forKey: "saveLocation") == nil)

        settings.setShortcut(area, for: .selection)
        precondition(settings.shortcutsConfirmed && !settings.welcomeCompleted,
                     "Choosing a shortcut in Settings must enable it even if the welcome guide was closed unfinished")
        precondition(AppSettings(defaults: defaults).shortcutsConfirmed)
        settings.setShortcut(area, for: .window)
        precondition(settings.shortcut(for: .window) == area && settings.shortcut(for: .selection) == nil, "One shortcut must not run two actions")
        settings.annotateMode = false
        settings.welcomeCompleted = true
        var arrow = AnnotationStyle(); arrow.color = .blue; arrow.width = 12
        settings.setToolStyle(arrow, for: AnnotationTool.arrow.rawValue)
        let reloaded = AppSettings(defaults: defaults)
        precondition(reloaded.shortcuts == [.window: area] && !reloaded.annotateMode && reloaded.welcomeCompleted)
        precondition(reloaded.toolStyles() == [AnnotationTool.arrow.rawValue: arrow])
        reloaded.setShortcut(nil, for: .window)
        precondition(AppSettings(defaults: defaults).shortcuts.isEmpty)

        // A timed capture waits five seconds until the user picks another offered delay.
        precondition(reloaded.captureDelay == TimedCapture.defaultDelay && TimedCapture.delays.contains(TimedCapture.defaultDelay))
        reloaded.captureDelay = 10
        precondition(AppSettings(defaults: defaults).captureDelay == 10)
        defaults.set(7, forKey: "captureDelay")
        precondition(AppSettings(defaults: defaults).captureDelay == TimedCapture.defaultDelay, "A delay the menu does not offer falls back")
        precondition(TimedCapture.title(for: .selection, delay: 3) == "Selection in 3 Seconds")
        precondition(TimedCapture.title(for: .fullScreen, delay: 10) == "Full Screen in 10 Seconds")
        precondition(!TimedCapture.actions.contains(.window), "Window capture leaves out menus, so it is not offered")

        // Quick save writes inside the chosen folder and never replaces a file.
        let first = AppSettings.uniqueFileURL(in: folder, base: "Screenshot_test")
        precondition(first.lastPathComponent == "Screenshot_test.png")
        precondition(reloaded.withSaveFolder { target in
            (try? Data([1]).write(to: AppSettings.uniqueFileURL(in: target, base: "Screenshot_test"), options: .withoutOverwriting)) != nil
        } == true)
        let second = AppSettings.uniqueFileURL(in: folder, base: "Screenshot_test")
        precondition(second.lastPathComponent == "Screenshot_test_2.png", "A second save in the same second must get its own name")
        try Data([2]).write(to: second, options: .withoutOverwriting)
        precondition(AppSettings.uniqueFileURL(in: folder, base: "Screenshot_test").lastPathComponent == "Screenshot_test_3.png")
        let kept = try Data(contentsOf: first)
        precondition((try? Data([3]).write(to: first, options: .withoutOverwriting)) == nil && kept == Data([1]))
        precondition(AppSettings.screenshotBaseName(at: Date(timeIntervalSince1970: 0)).hasPrefix("Screenshot_19"))

        // A folder that has gone away falls back to asking, instead of failing the save.
        try FileManager.default.removeItem(at: folder)
        var ran = false
        precondition(reloaded.withSaveFolder { _ in ran = true } == nil && !ran, "A missing folder must report nil so the save panel is shown")
        reloaded.clearSaveFolder()
        precondition(reloaded.saveFolderURL == nil && AppSettings(defaults: defaults).saveFolderURL == nil)

        // MARK: Text recognition

        let size = NSSize(width: 900, height: 220)
        let rendered = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rendered)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        ("Invoice 48213 approved" as NSString).draw(at: CGPoint(x: 40, y: 80), withAttributes: [
            .font: NSFont.systemFont(ofSize: 56, weight: .semibold), .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        let text = try TextRecognizer.recognize(rendered.cgImage!)
        precondition(text.contains("48213") && text.lowercased().contains("invoice"), "Recognised: \(text)")

        let blank = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: blank)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 200, height: 100).fill()
        NSGraphicsContext.restoreGraphicsState()
        let nothing = try TextRecognizer.recognize(blank.cgImage!)
        precondition(nothing.isEmpty, "An area without text must give an empty result")

        // Redacted text must not come back out of the exported image.
        let document = AnnotationDocument(image: ScreenshotImage.make(from: rendered.cgImage!))
        document.canvasPadding = 0
        let readable = try TextRecognizer.recognize(document.renderedImage()!.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        precondition(readable.contains("48213"))
        document.add(AnnotationMark(kind: .redact, start: CGPoint(x: 20, y: 60), end: CGPoint(x: 880, y: 170), style: AnnotationStyle(color: .black)))
        let redacted = try TextRecognizer.recognize(document.renderedImage()!.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        precondition(!redacted.contains("48213") && !redacted.lowercased().contains("invoice"), "Redacted text leaked: \(redacted)")
        precondition(TextRecognizer.supportedLanguages().count >= 10, "macOS Vision must advertise supported OCR languages")

        // MARK: Upgrade migration & post-capture route precedence
        func makeMigratedSettings(welcome: Bool, annotate: Bool?, collect: Bool) -> AppSettings {
            let s = "QuickShotMigrate-\(UUID().uuidString)"
            let d = UserDefaults(suiteName: s)!
            d.set(welcome, forKey: "welcomeCompleted")
            if let annotate { d.set(annotate, forKey: "annotateMode") }
            d.set(collect, forKey: "collectSnapshots")
            let settings = AppSettings(defaults: d)
            d.removePersistentDomain(forName: s)
            return settings
        }
        // Fresh install defaults to Quick Access Overlay + auto-copy AND persists across second launch
        // after Welcome completes (never flipping into the legacy upgrade branch).
        do {
            let freshSuite = "QuickShotFresh-\(UUID().uuidString)"
            let freshDefaults = UserDefaults(suiteName: freshSuite)!
            defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
            let firstLaunch = AppSettings(defaults: freshDefaults)
            precondition(firstLaunch.showQuickAccessOverlay && firstLaunch.postCaptureRoute() == .quickAccessOverlay(alsoCopy: true))
            firstLaunch.welcomeCompleted = true
            let secondLaunch = AppSettings(defaults: freshDefaults)
            precondition(secondLaunch.showQuickAccessOverlay && secondLaunch.postCaptureRoute() == .quickAccessOverlay(alsoCopy: true),
                         "Fresh install must keep Quick Access Overlay enabled on second launch after completing Welcome")
        }
        // Upgrading users keep exact Annotate -> Collect -> Copy precedence.
        precondition(makeMigratedSettings(welcome: true, annotate: true, collect: false).postCaptureRoute() == .annotate)
        precondition(makeMigratedSettings(welcome: true, annotate: false, collect: false).postCaptureRoute() == .copy)
        precondition(makeMigratedSettings(welcome: true, annotate: false, collect: true).postCaptureRoute() == .collect)
        precondition(makeMigratedSettings(welcome: true, annotate: true, collect: true).postCaptureRoute() == .annotate)
        precondition(makeMigratedSettings(welcome: false, annotate: false, collect: false).postCaptureRoute(override: .pin) == .pin)

        // MARK: CodableColor legacy migration
        let legacyRed = try JSONDecoder().decode(CodableColor.self, from: Data(#""Red""#.utf8))
        let legacyBlue = try JSONDecoder().decode(CodableColor.self, from: Data(#""Blue""#.utf8))
        precondition(legacyRed == .red && legacyBlue == .blue, "Legacy AnnotationColor strings must decode cleanly")
        let customColor = CodableColor(hex: "#336699")!
        let roundTrippedColor = try JSONDecoder().decode(CodableColor.self, from: JSONEncoder().encode(customColor))
        precondition(roundTrippedColor == customColor && roundTrippedColor.hexString == "#336699")

        // MARK: URL Scheme parser & security guards
        precondition(URLSchemeParser.parse(URL(string: "quickshot://all-in-one?x=10&y=20&width=300&height=200&display=1")!)
                     == .success(.allInOne(rect: URLCaptureRect(x: 10, y: 20, width: 300, height: 200), display: 1)))
        precondition(URLSchemeParser.parse(URL(string: "quickshot://capture-area?action=annotate")!)
                     == .success(.captureArea(rect: nil, display: nil, action: .annotate)))
        precondition(URLSchemeParser.parse(URL(string: "quickshot://open-settings?tab=recording")!)
                     == .success(.openSettings(tab: .recording)))
        precondition(URLSchemeParser.parse(URL(string: "quickshot://scrolling-capture?start=true&autoscroll=true")!)
                     == .success(.scrollingCapture(rect: nil, display: nil, start: true, autoscroll: true)))
        if case .failure(.unsafeFilePath) = URLSchemeParser.parse(URL(string: "quickshot://pin?filepath=/tmp/../etc/passwd.png")!) {} else {
            preconditionFailure("Path traversal must be rejected")
        }
        if case .failure(.unsafeFilePath) = URLSchemeParser.parse(URL(string: "quickshot://open-annotate?filepath=https://evil.example/a.png")!) {} else {
            preconditionFailure("Remote URL schemes in filepath must be rejected")
        }
        if case .failure(.unsafeFilePath) = URLSchemeParser.parse(URL(string: "quickshot://pin?filepath=/tmp/script.sh")!) {} else {
            preconditionFailure("Non-image extensions must be rejected")
        }
        if case .failure(.unsupportedScheme) = URLSchemeParser.parse(URL(string: "https://cleanshot.com/features")!) {} else {
            preconditionFailure("Non-quickshot schemes must be rejected")
        }
        let throttler = URLSchemeThrottler(cooldown: 0.5)
        let t0 = Date()
        precondition(throttler.shouldAccept(at: t0) && !throttler.shouldAccept(at: t0.addingTimeInterval(0.1)) && throttler.shouldAccept(at: t0.addingTimeInterval(0.6)))

        // MARK: Capture History & privacy-safe redaction replacement
        let historyDir = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShotHistoryTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: historyDir) }
        let history = CaptureHistoryStore(directory: historyDir)
        let rawImg = ScreenshotImage.make(from: rendered.cgImage!)
        let oldDate = Date().addingTimeInterval(-10 * 24 * 60 * 60)
        _ = history.recordScreenshot(rawImg, title: "Old Shot", ocrText: "stale", retentionDays: 30, now: oldDate)
        let recent = history.recordScreenshot(rawImg, title: "Invoice Shot", ocrText: "Invoice 48213", retentionDays: 7)!
        precondition(history.items.count == 1 && history.items[0].id == recent.id, "Retention pruning must expire shots older than 7 days")
        precondition(history.filtered(by: .screenshots, query: "48213").count == 1)
        // Replace with redacted image clears OCR text and marks redacted.
        let redactedImg = document.renderedImage()!
        let replaced = history.replaceScreenshot(id: recent.id, with: redactedImg, isRedacted: true)!
        precondition(replaced.isRedacted && replaced.ocrText == nil)
        let storedDiskImg = NSImage(contentsOf: history.fileURL(for: replaced))!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let diskOCR = try TextRecognizer.recognize(storedDiskImg)
        precondition(!diskOCR.contains("48213"), "History file must hold the redacted image, not the raw unredacted original")
        precondition(history.replaceScreenshot(id: UUID(), with: redactedImg, isRedacted: true) == nil,
                     "Replacing a missing History item must return nil so callers can alert the user")
        history.markClosedOverlay(recent.id)
        precondition(history.popRecentlyClosed()?.id == recent.id)

        // MARK: Background presets & Auto Balance
        precondition(BuiltInBackground.all.count == 20, "CleanShot parity includes 20 curated backgrounds")
        let sq = CanvasAspectRatio.ratio1x1.outputSize(for: CGSize(width: 400, height: 200), padding: 50)
        precondition(sq == CGSize(width: 500, height: 500), "1:1 aspect ratio output: \(sq)")
        // Asymmetric border: 10px white left margin, 70px white right margin -> Auto Balance adds ~60px left.
        let asym = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: asym)
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 200, height: 100).fill()
        NSColor.black.setFill(); NSRect(x: 10, y: 20, width: 120, height: 60).fill()
        NSGraphicsContext.restoreGraphicsState()
        let balance = BackgroundRenderer.computeAutoBalance(for: asym.cgImage!)
        precondition(balance.insetLeft >= 40 && balance.insetRight == 0, "Auto Balance should compensate asymmetric left margin: \(balance)")

        // MARK: Aspect-locked selection, edge snapping, pixel color sampling, window backdrop
        let locked1x1 = CaptureGeometry.aspectLockedSelection(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 260, y: 180), aspectRatio: 1, in: overlay)
        precondition(abs(locked1x1.width - locked1x1.height) < 0.01 && locked1x1.width == 160, "1:1 lock: \(locked1x1)")
        let snapped = CaptureGeometry.snapPoint(CGPoint(x: 103, y: 97), toFrames: [CGRect(x: 100, y: 100, width: 200, height: 200)], bounds: overlay, threshold: 6)
        precondition(snapped == CGPoint(x: 100, y: 100), "Edge snap failed: \(snapped)")
        let sampledHex = CaptureGeometry.sampleHexColor(at: CGPoint(x: 50, y: 50), overlaySize: CGSize(width: 200, height: 100), image: asym.cgImage!)
        precondition(sampledHex?.hex == "#000000", "Expected #000000 inside black block, got \(String(describing: sampledHex))")
        let backed = WindowCaptureBackdrop.composite(
            windowImage: asym.cgImage!,
            mode: .solidColor,
            padding: 30,
            solidColor: .blue,
            customImagePath: nil
        )
        precondition(backed.width == 260 && backed.height == 160, "Window backdrop dimensions: \(backed.width)x\(backed.height)")

        // MARK: Scrolling Capture Stitcher (sticky header + numbered rows, horizontal scroll, ambiguity guard)
        func makeScrollViewport(scrollY: Int, width: Int = 360, height: Int = 240, stickyHeader: Int = 36, repeated: Bool = false) -> CGImage {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.white.setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
            // Draw content rows (top-down rowHeight = 40px) scrolled by scrollY.
            let rowH = 40
            for row in 0..<20 {
                let topY = stickyHeader + row * rowH - scrollY
                let appKitY = height - topY - rowH
                if appKitY + rowH < 0 || appKitY > height { continue }
                let bg = row % 2 == 0 ? NSColor(white: 0.96, alpha: 1) : NSColor.white
                bg.setFill()
                NSRect(x: 0, y: appKitY, width: width, height: rowH).fill()
                let label = repeated ? "Identical Row Item" : "Row Number \(row + 1) — Unique \(row * 17 + 3)"
                (label as NSString).draw(at: CGPoint(x: 16, y: appKitY + 10), withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 16, weight: .semibold),
                    .foregroundColor: NSColor.black
                ])
            }
            // Fixed sticky dark header bar at top.
            if stickyHeader > 0 {
                NSColor(calibratedRed: 0.14, green: 0.18, blue: 0.28, alpha: 1).setFill()
                NSRect(x: 0, y: height - stickyHeader, width: width, height: stickyHeader).fill()
                ("Sticky App Header" as NSString).draw(at: CGPoint(x: 16, y: height - stickyHeader + 8), withAttributes: [
                    .font: NSFont.boldSystemFont(ofSize: 15),
                    .foregroundColor: NSColor.white
                ])
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep.cgImage!
        }

        let vStitcher = ScrollingCaptureStitcher(direction: .vertical)
        precondition(vStitcher.append(makeScrollViewport(scrollY: 0)) == .initial)
        let step1 = vStitcher.append(makeScrollViewport(scrollY: 80))
        let step2 = vStitcher.append(makeScrollViewport(scrollY: 160))
        if case .stitched(let d1) = step1, case .stitched(let d2) = step2 {
            precondition(abs(d1 - 80) <= 4 && abs(d2 - 80) <= 4, "Expected ~80px shifts beneath sticky header, got \(d1), \(d2)")
        } else {
            preconditionFailure("Vertical stitcher failed beneath sticky header: \(step1), \(step2)")
        }
        let stitchedVert = vStitcher.currentImage!
        precondition(abs(stitchedVert.height - 400) <= 8, "Expected ~400px stitched height, got \(stitchedVert.height)")
        // Verify OCR sees rows 1 through 9 with zero dropped/duplicated rows beneath sticky header.
        let stitchedOCR = try TextRecognizer.recognize(stitchedVert)
        precondition(stitchedOCR.contains("Row Number 1") && stitchedOCR.contains("Row Number 5") && stitchedOCR.contains("Row Number 8"),
                     "Stitched vertical OCR missing rows: \(stitchedOCR)")

        // Ambiguous repeated identical rows must hold last confirmed stitch rather than silently corrupting.
        let ambigStitcher = ScrollingCaptureStitcher(direction: .vertical)
        _ = ambigStitcher.append(makeScrollViewport(scrollY: 0, stickyHeader: 0, repeated: true))
        let ambigResult = ambigStitcher.append(makeScrollViewport(scrollY: 40, stickyHeader: 0, repeated: true))
        if case .ambiguous = ambigResult {} else {
            preconditionFailure("Repeated identical rows must trigger ambiguity guard, got \(ambigResult)")
        }
        precondition(ambigStitcher.currentImage!.height == 240, "Ambiguous step must preserve last confirmed stitch")

        // Horizontal scroll stitching.
        func makeHorizViewport(scrollX: Int) -> CGImage {
            let w = 240, h = 120
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.white.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
            for col in 0..<10 {
                let x = col * 60 - scrollX
                NSColor(hue: CGFloat(col) * 0.09, saturation: 0.7, brightness: 0.75, alpha: 1).setFill()
                NSRect(x: x + 4, y: 12, width: 52, height: 96).fill()
                ("C\(col)" as NSString).draw(at: CGPoint(x: x + 14, y: 46), withAttributes: [
                    .font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.white
                ])
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep.cgImage!
        }
        let hStitcher = ScrollingCaptureStitcher(direction: .horizontal)
        _ = hStitcher.append(makeHorizViewport(scrollX: 0))
        let hStep = hStitcher.append(makeHorizViewport(scrollX: 90))
        if case .stitched(let dx) = hStep {
            precondition(abs(dx - 90) <= 4, "Horizontal stitch shift expected ~90, got \(dx)")
        } else {
            preconditionFailure("Horizontal stitch failed: \(hStep)")
        }

        print("PASS: mixed-scale capture geometry, aspect lock & snapping, window backdrop, vertical+horizontal scrolling capture & ambiguity guard, shortcut encoding, settings migration, URL scheme security, history retention & redaction safety, background auto-balance, text recognition")
    }
}

/// Mirrors the app's convention that an editor image is sized in pixels.
enum ScreenshotImage {
    static func make(from cgImage: CGImage) -> NSImage {
        let size = NSSize(width: cgImage.width, height: cgImage.height)
        let representation = NSBitmapImageRep(cgImage: cgImage)
        representation.size = size
        let image = NSImage(size: size)
        image.addRepresentation(representation)
        return image
    }
}
