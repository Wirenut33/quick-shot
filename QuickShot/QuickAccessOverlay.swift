//
//  QuickAccessOverlay.swift
//  QuickShot
//

import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Payload presented in a Quick Access Overlay card.
enum QuickAccessContent {
    case image(NSImage, historyItem: HistoryItem?)
    /// `url` is the finished delivery file (GIF / MP4 / MOV with cursor rendered) used by Save,
    /// Copy, Share, and Drag-and-Drop. `editableSourceURL` optionally points to the lossless raw
    /// recording + telemetry sidecar so clicking Edit opens Studio Mode without double cursors.
    case video(
        url: URL,
        editableSourceURL: URL? = nil,
        preferredFormat: VideoFormat? = nil,
        duration: Double,
        size: CGSize,
        historyItem: HistoryItem?
    )

    var historyItem: HistoryItem? {
        switch self {
        case .image(_, let item), .video(_, _, _, _, _, let item): return item
        }
    }

    var isImage: Bool {
        if case .image = self { return true }
        return false
    }
}

struct QuickAccessCallbacks {
    var copy: (QuickAccessCardModel) -> Void
    var save: (QuickAccessCardModel) -> Void
    var annotateOrEdit: (QuickAccessCardModel) -> Void
    var pin: (QuickAccessCardModel) -> Void
    var ocr: (QuickAccessCardModel) -> Void
    var share: (QuickAccessCardModel, NSView) -> Void
    var close: (QuickAccessCardModel) -> Void
}

@MainActor
final class QuickAccessCardModel: ObservableObject, Identifiable {
    let id = UUID()
    let content: QuickAccessContent
    @Published var thumbnail: NSImage?
    @Published var isHovering = false
    @Published var statusBadge: String?
    /// Temp file URL backing drag-and-drop and macOS Share Sheet.
    private(set) var dragFileURL: URL?
    /// Set true once handed off to Studio Video Editor so dismiss does not delete `editableSourceURL`.
    private(set) var handedOffToEditor = false

    func markEditorOpened() {
        handedOffToEditor = true
    }

    var dimensionsText: String {
        switch content {
        case .image(let image, _):
            return "\(Int(image.size.width)) × \(Int(image.size.height))"
        case .video(_, _, _, let duration, let size, _):
            let dims = size.width > 0 ? "\(Int(size.width)) × \(Int(size.height)) · " : ""
            return "\(dims)\(RecordingGeometry.timecode(duration))"
        }
    }

    var fileSizeText: String {
        if let url = dragFileURL,
           let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        }
        if let item = content.historyItem, item.fileSize > 0 {
            return item.fileSizeLabel
        }
        return ""
    }

    var formatLabel: String {
        switch content {
        case .image: return AppSettings.shared.imageFormat.rawValue
        case .video(let url, _, _, _, _, _): return url.pathExtension.uppercased()
        }
    }

    init(content: QuickAccessContent, historyStore: CaptureHistoryStore) {
        self.content = content
        switch content {
        case .image(let image, let historyItem):
            self.thumbnail = image
            if let historyItem {
                self.dragFileURL = historyStore.fileURL(for: historyItem)
            } else {
                self.dragFileURL = Self.writeTempImage(image)
            }
        case .video(let url, _, _, _, _, _):
            self.dragFileURL = url
            loadVideoThumbnail(url: url)
        }
    }

    func ensureExportFileURL(settings: AppSettings) -> URL? {
        if let existing = dragFileURL, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        if case .image(let image, _) = content {
            let url = Self.writeTempImage(image, format: settings.imageFormat, jpegQuality: settings.jpegQuality)
            dragFileURL = url
            return url
        }
        return nil
    }

    private func loadVideoThumbnail(url: URL) {
        if url.pathExtension.lowercased() == "gif" {
            Task.detached {
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                   let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    await MainActor.run { [weak self] in self?.thumbnail = img }
                }
            }
            return
        }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 420)
        Task.detached {
            if let cg = try? await generator.image(at: .zero).image {
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                await MainActor.run { [weak self] in self?.thumbnail = img }
            }
        }
    }

    private static func writeTempImage(_ image: NSImage, format: ImageExportFormat = .png, jpegQuality: Double = 0.9) -> URL? {
        guard let data = AppSettings.encodeImage(image, format: format, jpegQuality: jpegQuality) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot Overlay", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(AppSettings.screenshotBaseName()).appendingPathExtension(format.fileExtension)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

/// Manages stacked Quick Access Overlay floating corner cards, swipe dismissal, auto-close,
/// temporary hiding, and restoring recently closed cards.
@MainActor
final class QuickAccessOverlayManager {
    private let settings: AppSettings
    private let historyStore: CaptureHistoryStore
    private var cards: [(model: QuickAccessCardModel, panel: QuickAccessPanel, timer: Timer?)] = []
    private(set) var isTemporarilyHidden = false
    private var callbacks: QuickAccessCallbacks?

    var hasActiveOverlays: Bool { !cards.isEmpty }

    init(settings: AppSettings, historyStore: CaptureHistoryStore) {
        self.settings = settings
        self.historyStore = historyStore
    }

    func configure(callbacks: QuickAccessCallbacks) {
        self.callbacks = callbacks
    }

    func present(_ content: QuickAccessContent) {
        guard let callbacks else { return }
        if isTemporarilyHidden { setTemporarilyHidden(false) }

        let model = QuickAccessCardModel(content: content, historyStore: historyStore)
        let panel = QuickAccessPanel(
            model: model,
            settings: settings,
            callbacks: callbacks,
            onSwipeDismiss: { [weak self, weak model] in
                guard let self, let model else { return }
                self.dismiss(model)
            },
            onHoverChanged: { [weak self, weak model] hovering in
                guard let self, let model else { return }
                model.isHovering = hovering
                if hovering {
                    self.pauseAutoClose(for: model.id)
                } else {
                    self.scheduleAutoClose(for: model.id)
                }
            }
        )
        WindowRegistry.shared.register(panel, policy: .excludeFromCapture)
        cards.append((model: model, panel: panel, timer: nil))

        // Keep stack tidy (at most 5 concurrent cards).
        if cards.count > 5, let oldest = cards.first?.model {
            dismiss(oldest)
        }
        layoutCards(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }
        scheduleAutoClose(for: model.id)
    }

    func dismiss(_ model: QuickAccessCardModel) {
        guard let index = cards.firstIndex(where: { $0.model.id == model.id }) else { return }
        let entry = cards.remove(at: index)
        entry.timer?.invalidate()
        if let historyID = entry.model.content.historyItem?.id {
            historyStore.markClosedOverlay(historyID)
        }
        // Clean up temporary lossless Studio source if the card was closed without opening Editor.
        if !entry.model.handedOffToEditor,
           case .video(let deliveryURL, let editableURL?, _, _, _, _) = entry.model.content,
           editableURL.standardizedFileURL != deliveryURL.standardizedFileURL {
            let tempRoot = RecordingController.recordingsFolder.standardizedFileURL.path + "/"
            if editableURL.standardizedFileURL.path.hasPrefix(tempRoot) {
                try? FileManager.default.removeItem(at: editableURL)
                try? FileManager.default.removeItem(at: CursorTelemetry.sidecarURL(for: editableURL))
            }
        }
        WindowRegistry.shared.unregister(entry.panel)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            entry.panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { entry.panel.orderOut(nil) }
        })
        layoutCards(animated: true)
    }

    func dismissAll() {
        let all = cards.map(\.model)
        all.forEach { dismiss($0) }
    }

    func setTemporarilyHidden(_ hidden: Bool) {
        isTemporarilyHidden = hidden
        for entry in cards {
            if hidden {
                entry.panel.orderOut(nil)
            } else {
                entry.panel.orderFrontRegardless()
            }
        }
    }

    func toggleTemporarilyHidden() {
        setTemporarilyHidden(!isTemporarilyHidden)
    }

    private func pauseAutoClose(for id: UUID) {
        guard let idx = cards.firstIndex(where: { $0.model.id == id }) else { return }
        cards[idx].timer?.invalidate()
        cards[idx].timer = nil
    }

    private func scheduleAutoClose(for id: UUID) {
        pauseAutoClose(for: id)
        let delay = settings.quickAccessAutoClose
        guard delay > 0, let idx = cards.firstIndex(where: { $0.model.id == id }) else { return }
        let model = cards[idx].model
        let timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(delay), repeats: false) { [weak self, weak model] _ in
            MainActor.assumeIsolated {
                guard let self, let model, !model.isHovering else { return }
                self.dismiss(model)
            }
        }
        cards[idx].timer = timer
    }

    private func targetScreen() -> NSScreen {
        if settings.quickAccessFollowCursor,
           let underPointer = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) {
            return underPointer
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    private func layoutCards(animated: Bool) {
        let visible = targetScreen().visibleFrame
        let corner = settings.quickAccessCorner
        let cardWidth = settings.quickAccessSize.cardWidth
        let margin: CGFloat = 18
        let gap: CGFloat = 12
        var offsetY: CGFloat = margin

        for entry in cards.reversed() {
            let height = entry.panel.frame.height
            let x: CGFloat
            switch corner {
            case .bottomLeft, .topLeft: x = visible.minX + margin
            case .bottomRight, .topRight: x = visible.maxX - cardWidth - margin
            }
            let y: CGFloat
            switch corner {
            case .bottomLeft, .bottomRight: y = visible.minY + offsetY
            case .topLeft, .topRight: y = visible.maxY - offsetY - height
            }
            let target = CGRect(x: x, y: y, width: cardWidth, height: height)
            if animated {
                entry.panel.animator().setFrame(target, display: true)
            } else {
                entry.panel.setFrame(target, display: true)
            }
            offsetY += height + gap
        }
    }
}

/// Borderless floating panel for a single Quick Access card with trackpad swipe-to-dismiss.
final class QuickAccessPanel: NSPanel {
    private var accumulatedSwipeX: CGFloat = 0
    private let onSwipeDismiss: () -> Void

    init(
        model: QuickAccessCardModel,
        settings: AppSettings,
        callbacks: QuickAccessCallbacks,
        onSwipeDismiss: @escaping () -> Void,
        onHoverChanged: @escaping (Bool) -> Void
    ) {
        self.onSwipeDismiss = onSwipeDismiss
        let width = settings.quickAccessSize.cardWidth
        let estimatedHeight = settings.quickAccessSize.previewHeight + (settings.quickAccessShowInfo ? 96 : 74)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: width, height: estimatedHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let root = QuickAccessCardView(
            model: model,
            settings: settings,
            callbacks: callbacks,
            onHoverChanged: onHoverChanged
        )
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: estimatedHeight)
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if event.phase == .began { accumulatedSwipeX = 0 }
        accumulatedSwipeX += event.scrollingDeltaX
        if abs(accumulatedSwipeX) > 70 {
            accumulatedSwipeX = 0
            onSwipeDismiss()
        }
    }
}

private struct QuickAccessCardView: View {
    @ObservedObject var model: QuickAccessCardModel
    @ObservedObject var settings: AppSettings
    let callbacks: QuickAccessCallbacks
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                DraggableThumbnailHost(
                    image: model.thumbnail,
                    fileURLProvider: { model.ensureExportFileURL(settings: settings) }
                )
                .frame(height: settings.quickAccessSize.previewHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )

                HStack(spacing: 4) {
                    if let badge = model.statusBadge {
                        Text(badge)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Button {
                        callbacks.close(model)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss (swipe to close)")
                }
                .padding(6)
            }

            if settings.quickAccessShowInfo {
                HStack(spacing: 6) {
                    Text(model.formatLabel)
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    Text(model.dimensionsText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !model.fileSizeText.isEmpty {
                        Text(model.fileSizeText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 6) {
                quickButton("Copy", symbol: "doc.on.doc") { callbacks.copy(model) }
                quickButton("Save", symbol: "square.and.arrow.down") { callbacks.save(model) }
                quickButton(model.content.isImage ? "Annotate" : "Edit", symbol: model.content.isImage ? "pencil.and.outline" : "slider.horizontal.3") {
                    callbacks.annotateOrEdit(model)
                }
                if model.content.isImage {
                    iconAction("Pin floating screenshot", symbol: "pin") { callbacks.pin(model) }
                    iconAction("Copy Text (OCR)", symbol: "text.viewfinder") { callbacks.ocr(model) }
                }
                ShareAnchorButton { view in callbacks.share(model, view) }
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.15), lineWidth: 1))
        .onHover(perform: onHoverChanged)
    }

    private func quickButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func iconAction(_ help: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(help)
    }
}

/// Provides a real `NSView` anchor for `NSSharingServicePicker`, sized strictly to its native
/// button dimensions so it never stretches across SwiftUI toolbars.
struct ShareAnchorButton: NSViewRepresentable {
    var controlSize: NSControl.ControlSize = .small
    let onShare: (NSView) -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share") ?? NSImage(),
            target: context.coordinator,
            action: #selector(Coordinator.clicked(_:))
        )
        button.bezelStyle = .rounded
        button.controlSize = controlSize
        button.toolTip = "Share…"
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.sizeToFit()
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        nsView.controlSize = controlSize
        context.coordinator.onShare = onShare
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        nsView.fittingSize
    }

    func makeCoordinator() -> Coordinator { Coordinator(onShare: onShare) }

    final class Coordinator: NSObject {
        var onShare: (NSView) -> Void
        init(onShare: @escaping (NSView) -> Void) { self.onShare = onShare }
        @objc func clicked(_ sender: NSButton) { onShare(sender) }
    }
}

/// AppKit thumbnail view that initiates a real native `NSDraggingSession` so users can drag
/// captures straight into Slack, Mail, Messages, Finder, or any browser upload dropzone.
struct DraggableThumbnailHost: NSViewRepresentable {
    let image: NSImage?
    let fileURLProvider: () -> URL?

    func makeNSView(context: Context) -> DraggableThumbnailNSView {
        let view = DraggableThumbnailNSView()
        view.image = image
        view.fileURLProvider = fileURLProvider
        return view
    }

    func updateNSView(_ nsView: DraggableThumbnailNSView, context: Context) {
        nsView.image = image
        nsView.fileURLProvider = fileURLProvider
        nsView.needsDisplay = true
    }
}

final class DraggableThumbnailNSView: NSView, NSDraggingSource {
    var image: NSImage?
    var fileURLProvider: (() -> URL?)?
    private var dragOrigin: CGPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.08).setFill()
        bounds.fill()
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        let dest = NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        image.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 1)
    }

    override func mouseDown(with event: NSEvent) {
        dragOrigin = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - origin.x, point.y - origin.y) > 5 else { return }
        dragOrigin = nil
        guard let fileURL = fileURLProvider?() else { return }
        let draggingItem = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        let preview = image ?? NSWorkspace.shared.icon(forFile: fileURL.path)
        draggingItem.setDraggingFrame(bounds, contents: preview)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .move]
    }
}
