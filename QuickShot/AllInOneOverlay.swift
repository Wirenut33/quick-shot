//
//  AllInOneOverlay.swift
//  QuickShot
//

import AppKit
import Combine
import ScreenCaptureKit
import SwiftUI

/// Action selected from CleanShot's All-In-One floating mode toolbar.
enum AllInOneOutcome {
    case captureArea(rect: CGRect, displayID: CGDirectDisplayID, frozenImage: CGImage)
    case captureWindow
    case captureFullScreen(displayID: CGDirectDisplayID)
    case scrollingCapture(rect: CGRect, displayID: CGDirectDisplayID)
    case captureText(rect: CGRect, displayID: CGDirectDisplayID, frozenImage: CGImage)
    case recordVideo(rect: CGRect, displayID: CGDirectDisplayID)
    case recordGIF(rect: CGRect, displayID: CGDirectDisplayID)
    case timedCapture(rect: CGRect, displayID: CGDirectDisplayID)
    case cancelled
}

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

@MainActor
final class AllInOneBarState: ObservableObject {
    @Published var rect: CGRect
    @Published var aspectLock: SelectionAspectLock = .free
    @Published var widthText: String
    @Published var heightText: String

    init(rect: CGRect) {
        self.rect = rect
        self.widthText = "\(Int(rect.width.rounded()))"
        self.heightText = "\(Int(rect.height.rounded()))"
    }

    func sync(from newRect: CGRect) {
        rect = newRect
        widthText = "\(Int(newRect.width.rounded()))"
        heightText = "\(Int(newRect.height.rounded()))"
    }
}

/// CleanShot's signature All-In-One Mode: one shortcut brings up a resizable, aspect-lockable
/// selection box (pre-seeded with the last selection) plus a floating toolbar to shoot an area,
/// window, fullscreen, scrolling capture, OCR text, video recording, GIF, or timed capture.
@MainActor
final class AllInOneOverlayController {
    private let capture: DisplayCapture
    private let screen: NSScreen
    private let windowFrames: [CGRect]
    private let state: AllInOneBarState
    private var backdropPanel: NSPanel?
    private var toolbarPanel: NSPanel?
    private var overlayView: AllInOneCanvasView?
    private var continuation: CheckedContinuation<AllInOneOutcome, Never>?

    init(capture: DisplayCapture, screen: NSScreen, windowFrames: [CGRect], initialRect: CGRect?) {
        self.capture = capture
        self.screen = screen
        self.windowFrames = windowFrames
        let defaultRect: CGRect
        if let initialRect, initialRect.width >= 20, initialRect.height >= 20 {
            defaultRect = initialRect.intersection(CGRect(origin: .zero, size: screen.frame.size))
        } else {
            let w = min(720, screen.frame.width * 0.5)
            let h = min(450, screen.frame.height * 0.5)
            defaultRect = CGRect(x: (screen.frame.width - w) / 2, y: (screen.frame.height - h) / 2, width: w, height: h)
        }
        self.state = AllInOneBarState(rect: defaultRect)
    }

    func run() async -> AllInOneOutcome {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            show()
        }
    }

    private func show() {
        let panel = AllInOnePanel(screen: screen, capture: capture)
        let canvas = AllInOneCanvasView(
            boundsSize: screen.frame.size,
            windowFrames: windowFrames,
            initialRect: state.rect,
            onRectChanged: { [weak self] newRect in
                self?.state.sync(from: newRect)
                self?.positionToolbar()
            },
            onCancel: { [weak self] in self?.finish(.cancelled) },
            onConfirm: { [weak self] in self?.triggerCaptureArea() }
        )
        canvas.frame = NSRect(origin: .zero, size: screen.frame.size)
        canvas.autoresizingMask = [.width, .height]
        panel.contentView?.addSubview(canvas)
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(canvas)
        backdropPanel = panel
        overlayView = canvas

        let barWidth: CGFloat = 650
        let barHeight: CGFloat = 78
        let bar = AllInOneToolbarPanel(contentRect: NSRect(x: 0, y: 0, width: barWidth, height: barHeight))
        bar.contentView = NSHostingView(rootView: AllInOneToolbarView(
            state: state,
            onApplyDimensions: { [weak self] w, h in self?.applyManualDimensions(width: w, height: h) },
            onAspectChanged: { [weak self] lock in
                self?.overlayView?.aspectLock = lock
                if let ratio = lock.ratio, let current = self?.state.rect {
                    let adjusted = CGRect(x: current.minX, y: current.minY, width: current.width, height: max(20, (current.width / ratio).rounded()))
                    self?.overlayView?.setSelection(adjusted)
                }
            },
            onAction: { [weak self] action in self?.handleToolbarAction(action) }
        ))
        toolbarPanel = bar
        positionToolbar()
        bar.orderFrontRegardless()
    }

    private func applyManualDimensions(width: CGFloat, height: CGFloat) {
        let clampedW = min(max(20, width), screen.frame.width)
        let clampedH = min(max(20, height), screen.frame.height)
        let cur = state.rect
        let x = min(max(0, cur.minX), screen.frame.width - clampedW)
        let y = min(max(0, cur.minY), screen.frame.height - clampedH)
        overlayView?.setSelection(CGRect(x: x, y: y, width: clampedW, height: clampedH))
    }

    private func positionToolbar() {
        guard let toolbarPanel else { return }
        let appKitRect = RecordingGeometry.appKitRect(for: state.rect, screenFrame: screen.frame)
        let w = toolbarPanel.frame.width
        let h = toolbarPanel.frame.height
        let x = max(screen.visibleFrame.minX + 12, min(appKitRect.midX - w / 2, screen.visibleFrame.maxX - w - 12))
        var y = appKitRect.minY - h - 12
        if y < screen.visibleFrame.minY + 12 {
            y = min(screen.visibleFrame.maxY - h - 12, appKitRect.maxY + 12)
        }
        toolbarPanel.setFrameOrigin(CGPoint(x: x, y: y))
    }

    enum ToolbarAction {
        case area, window, fullScreen, scroll, ocr, recordVideo, recordGIF, timer, cancel
    }

    private func handleToolbarAction(_ action: ToolbarAction) {
        let r = state.rect
        switch action {
        case .area:
            triggerCaptureArea()
        case .window:
            finish(.captureWindow)
        case .fullScreen:
            finish(.captureFullScreen(displayID: capture.displayID))
        case .scroll:
            finish(.scrollingCapture(rect: r, displayID: capture.displayID))
        case .ocr:
            if let cropped = cropCurrent() {
                finish(.captureText(rect: r, displayID: capture.displayID, frozenImage: cropped))
            } else {
                finish(.cancelled)
            }
        case .recordVideo:
            finish(.recordVideo(rect: r, displayID: capture.displayID))
        case .recordGIF:
            finish(.recordGIF(rect: r, displayID: capture.displayID))
        case .timer:
            finish(.timedCapture(rect: r, displayID: capture.displayID))
        case .cancel:
            finish(.cancelled)
        }
    }

    private func triggerCaptureArea() {
        guard let cropped = cropCurrent() else { finish(.cancelled); return }
        finish(.captureArea(rect: state.rect, displayID: capture.displayID, frozenImage: cropped))
    }

    private func cropCurrent() -> CGImage? {
        let pixels = CaptureGeometry.pixelRect(
            for: state.rect,
            overlaySize: screen.frame.size,
            imageSize: CGSize(width: capture.image.width, height: capture.image.height)
        )
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return capture.image.cropping(to: pixels)
    }

    private func finish(_ outcome: AllInOneOutcome) {
        guard let continuation else { return }
        self.continuation = nil
        toolbarPanel?.orderOut(nil)
        toolbarPanel = nil
        backdropPanel?.orderOut(nil)
        backdropPanel = nil
        NSCursor.arrow.set()
        continuation.resume(returning: outcome)
    }
}

private final class AllInOnePanel: NSPanel {
    init(screen: NSScreen, capture: DisplayCapture) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .black

        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        let frozen = NSView(frame: container.bounds)
        frozen.autoresizingMask = [.width, .height]
        frozen.wantsLayer = true
        frozen.layer?.contents = capture.image
        frozen.layer?.contentsGravity = .resize
        container.addSubview(frozen)
        contentView = container
        setFrame(screen.frame, display: true)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class AllInOneToolbarPanel: NSPanel {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel], backing backingStoreType: NSWindow.BackingStoreType = .buffered, defer flag: Bool = false) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class AllInOneCanvasView: NSView {
    enum DragKind { case move, newRect, handle(Int) }

    var aspectLock: SelectionAspectLock = .free
    private let windowFrames: [CGRect]
    private var selectionRect: CGRect
    private let onRectChanged: (CGRect) -> Void
    private let onCancel: () -> Void
    private let onConfirm: () -> Void
    private var dragKind: DragKind?
    private var dragOrigin = CGPoint.zero
    private var startRect = CGRect.zero

    init(
        boundsSize: CGSize,
        windowFrames: [CGRect],
        initialRect: CGRect,
        onRectChanged: @escaping (CGRect) -> Void,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self.windowFrames = windowFrames
        self.selectionRect = initialRect
        self.onRectChanged = onRectChanged
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        super.init(frame: NSRect(origin: .zero, size: boundsSize))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSelection(_ rect: CGRect) {
        selectionRect = rect.intersection(bounds)
        onRectChanged(selectionRect)
        needsDisplay = true
    }

    private func handlePoints(for r: CGRect) -> [CGPoint] {
        [
            CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
            CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY),
            CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)
        ]
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        startRect = selectionRect
        dragOrigin = p
        let handles = handlePoints(for: selectionRect)
        if let idx = handles.indices.first(where: { hypot(handles[$0].x - p.x, handles[$0].y - p.y) <= 10 }) {
            dragKind = .handle(idx)
        } else if selectionRect.contains(p) {
            dragKind = .move
        } else {
            dragKind = .newRect
            selectionRect = CGRect(origin: p, size: .zero)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragKind else { return }
        let raw = convert(event.locationInWindow, from: nil)
        let p = CaptureGeometry.snapPoint(raw, toFrames: windowFrames, bounds: bounds, threshold: 5)
        switch dragKind {
        case .move:
            let dx = p.x - dragOrigin.x
            let dy = p.y - dragOrigin.y
            let x = min(max(0, startRect.minX + dx), bounds.width - startRect.width)
            let y = min(max(0, startRect.minY + dy), bounds.height - startRect.height)
            setSelection(CGRect(x: x, y: y, width: startRect.width, height: startRect.height))
        case .newRect:
            if let ratio = aspectLock.ratio {
                setSelection(CaptureGeometry.aspectLockedSelection(from: dragOrigin, to: p, aspectRatio: ratio, in: bounds))
            } else {
                setSelection(CaptureGeometry.selection(from: dragOrigin, to: p, in: bounds))
            }
        case .handle(let idx):
            var minX = startRect.minX, maxX = startRect.maxX, minY = startRect.minY, maxY = startRect.maxY
            switch idx {
            case 0: minX = p.x; minY = p.y
            case 1: minY = p.y
            case 2: maxX = p.x; minY = p.y
            case 3: maxX = p.x
            case 4: maxX = p.x; maxY = p.y
            case 5: maxY = p.y
            case 6: minX = p.x; maxY = p.y
            default: minX = p.x
            }
            var rect = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: max(20, abs(maxX - minX)), height: max(20, abs(maxY - minY)))
            if let ratio = aspectLock.ratio {
                rect.size.height = max(20, (rect.width / ratio).rounded())
            }
            setSelection(rect)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragKind = nil
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel()
        case 36, 76: onConfirm()
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        if !selectionRect.isEmpty {
            dim.append(NSBezierPath(rect: selectionRect))
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.42).setFill()
        dim.fill()

        let border = NSBezierPath(rect: selectionRect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1.5
        NSColor.white.setStroke()
        border.stroke()

        for pt in handlePoints(for: selectionRect) {
            let dot = NSBezierPath(ovalIn: CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill(); dot.fill()
            NSColor.controlAccentColor.setStroke(); dot.lineWidth = 1.5; dot.stroke()
        }
    }
}

private struct AllInOneToolbarView: View {
    @ObservedObject var state: AllInOneBarState
    let onApplyDimensions: (CGFloat, CGFloat) -> Void
    let onAspectChanged: (SelectionAspectLock) -> Void
    let onAction: (AllInOneOverlayController.ToolbarAction) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                modeBtn("Area", "camera.viewfinder", prominent: true) { onAction(.area) }
                modeBtn("Window", "macwindow") { onAction(.window) }
                modeBtn("Full", "display") { onAction(.fullScreen) }
                modeBtn("Scroll", "scroll") { onAction(.scroll) }
                modeBtn("OCR", "text.viewfinder") { onAction(.ocr) }
                Divider().frame(height: 18)
                modeBtn("Video", "record.circle") { onAction(.recordVideo) }
                modeBtn("GIF", "sparkles.rectangle.stack") { onAction(.recordGIF) }
                modeBtn("Timer", "timer") { onAction(.timer) }
                Spacer(minLength: 4)
                Button { onAction(.cancel) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Cancel (Esc)")
            }

            HStack(spacing: 8) {
                Text("Size:").font(.caption).foregroundStyle(.secondary)
                TextField("W", text: $state.widthText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .controlSize(.small)
                    .onSubmit { applySize() }
                Text("×").font(.caption).foregroundStyle(.secondary)
                TextField("H", text: $state.heightText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .controlSize(.small)
                    .onSubmit { applySize() }
                Button("Set") { applySize() }
                    .controlSize(.small)

                Divider().frame(height: 14)

                Text("Ratio:").font(.caption).foregroundStyle(.secondary)
                Picker("Aspect", selection: Binding(
                    get: { state.aspectLock },
                    set: { state.aspectLock = $0; onAspectChanged($0) }
                )) {
                    ForEach(SelectionAspectLock.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.18), lineWidth: 1))
    }

    private func applySize() {
        if let w = Double(state.widthText), let h = Double(state.heightText) {
            onApplyDimensions(CGFloat(w), CGFloat(h))
        }
    }

    @ViewBuilder
    private func modeBtn(_ title: String, _ symbol: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        if prominent {
            Button(action: action) { Label(title, systemImage: symbol).font(.caption.weight(.semibold)) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            Button(action: action) { Label(title, systemImage: symbol).font(.caption) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}
