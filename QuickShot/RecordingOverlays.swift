//
//  RecordingOverlays.swift
//  QuickShot
//

@preconcurrency import AVFoundation
import AppKit

/// A floating camera preview supporting 4 shapes (Circle, Rounded Rect, Square, Vertical Pill),
/// draggable position, size cycling, AND Fullscreen Camera Mode toggle.
@MainActor
final class CameraBubble {
    private static let diameters: [CGFloat] = [140, 200, 280]

    private let session = AVCaptureSession()
    private let panel: NSPanel
    private let bubbleView: BubbleView
    private let region: CGRect
    private var shape: CameraShape
    private var isFullscreen = false
    private var savedPiPFrame: CGRect
    private let sessionQueue = DispatchQueue(label: "QuickShot.camera")

    static func availableCameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    init(deviceID: String?, frame: CGRect, region: CGRect? = nil, shape: CameraShape = .circle) throws {
        self.region = region ?? frame
        self.shape = shape
        self.savedPiPFrame = frame

        let cameras = Self.availableCameras()
        guard let device = cameras.first(where: { $0.uniqueID == deviceID })
                ?? AVCaptureDevice.default(for: .video) ?? cameras.first else {
            throw RecordingError.cameraUnavailable
        }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecordingError.failed("The camera could not be opened: \(error.localizedDescription)")
        }
        session.beginConfiguration()
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw RecordingError.cameraUnavailable
        }
        session.addInput(input)
        session.commitConfiguration()

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }

        bubbleView = BubbleView(preview: preview, shape: shape)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = bubbleView
        bubbleView.onDoubleClick = { [weak self] in self?.cycleSize() }
        bubbleView.onCycleShape = { [weak self] in self?.cycleShape() }
        bubbleView.onToggleFullscreen = { [weak self] in self?.toggleFullscreen() }
        panel.setAccessibilityLabel("Camera preview. Drag to move, double-click to resize.")
        WindowRegistry.shared.register(panel, policy: .includeInCapture)
    }

    func show() {
        panel.orderFrontRegardless()
        nonisolated(unsafe) let session = session
        sessionQueue.async { session.startRunning() }
    }

    func close() {
        WindowRegistry.shared.unregister(panel)
        panel.orderOut(nil)
        nonisolated(unsafe) let session = session
        sessionQueue.async { session.stopRunning() }
    }

    func cycleShape() {
        let all = CameraShape.allCases
        let idx = ((all.firstIndex(of: shape) ?? 0) + 1) % all.count
        shape = all[idx]
        bubbleView.setShape(shape, fullscreen: isFullscreen)
        if !isFullscreen {
            let current = panel.frame
            let target = RecordingGeometry.cameraBubbleFrame(in: region, preferredDiameter: max(current.width, current.height), shape: shape)
            let centered = CGRect(x: current.midX - target.width / 2, y: current.midY - target.height / 2, width: target.width, height: target.height)
            panel.setFrame(centered, display: true, animate: true)
            savedPiPFrame = centered
        }
    }

    func toggleFullscreen() {
        isFullscreen.toggle()
        bubbleView.setShape(shape, fullscreen: isFullscreen)
        if isFullscreen {
            savedPiPFrame = panel.frame
            panel.setFrame(region, display: true, animate: true)
        } else {
            panel.setFrame(savedPiPFrame, display: true, animate: true)
        }
    }

    private func cycleSize() {
        guard !isFullscreen else { toggleFullscreen(); return }
        let current = panel.frame
        let index = Self.diameters.firstIndex { $0 > max(current.width, current.height) + 1 } ?? 0
        let diameter = Self.diameters[index]
        let sized = RecordingGeometry.cameraBubbleFrame(in: region, preferredDiameter: diameter, shape: shape)
        let frame = CGRect(x: current.midX - sized.width / 2, y: current.midY - sized.height / 2, width: sized.width, height: sized.height)
        panel.setFrame(frame, display: true, animate: true)
        savedPiPFrame = frame
    }
}

private final class BubbleView: NSView {
    var onDoubleClick: (() -> Void)?
    var onCycleShape: (() -> Void)?
    var onToggleFullscreen: (() -> Void)?
    private let preview: AVCaptureVideoPreviewLayer
    private var shape: CameraShape
    private var isFullscreen = false

    init(preview: AVCaptureVideoPreviewLayer, shape: CameraShape) {
        self.preview = preview
        self.shape = shape
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        layer?.borderWidth = 3
        layer?.addSublayer(preview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var mouseDownCanMoveWindow: Bool { !isFullscreen }

    func setShape(_ newShape: CameraShape, fullscreen: Bool) {
        shape = newShape
        isFullscreen = fullscreen
        layer?.borderWidth = fullscreen ? 0 : 3
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if isFullscreen {
            layer?.cornerRadius = 0
        } else {
            switch shape {
            case .circle: layer?.cornerRadius = min(bounds.width, bounds.height) / 2
            case .roundedRect: layer?.cornerRadius = 18
            case .square: layer?.cornerRadius = 10
            case .pill: layer?.cornerRadius = min(bounds.width, bounds.height) / 2
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = bounds
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: isFullscreen ? "Exit Fullscreen Camera" : "Fullscreen Camera", action: #selector(toggleFS), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Switch Camera Shape", action: #selector(switchShape), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Cycle Camera Size", action: #selector(cycleSz), keyEquivalent: "").target = self
        return menu
    }

    @objc private func toggleFS() { onToggleFullscreen?() }
    @objc private func switchShape() { onCycleShape?() }
    @objc private func cycleSz() { onDoubleClick?() }
}

/// Compact floating Pause/Resume/Stop/Cancel/Camera control pill excluded from the recording.
@MainActor
final class RecordingControlBar {
    private let panel: NSPanel
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private let pauseButton: NSButton
    private let onPauseToggle: () -> Void
    private let onStop: () -> Void
    private let onCancel: () -> Void
    private let onFullscreenCamera: (() -> Void)?

    init(
        near region: CGRect,
        hasCamera: Bool,
        onPauseToggle: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onFullscreenCamera: (() -> Void)?
    ) {
        self.onPauseToggle = onPauseToggle
        self.onStop = onStop
        self.onCancel = onCancel
        self.onFullscreenCamera = onFullscreenCamera

        pauseButton = NSButton(image: NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Pause") ?? NSImage(), target: nil, action: nil)
        let width: CGFloat = hasCamera ? 250 : 214
        let height: CGFloat = 38
        let screen = NSScreen.screens.first { $0.frame.intersects(region) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        var y = region.minY - height - 10
        if y < visible.minY + 8 { y = min(visible.maxY - height - 8, visible.minY + 24) }
        let x = max(visible.minX + 8, min(region.midX - width / 2, visible.maxX - width - 8))

        panel = NSPanel(
            contentRect: NSRect(x: x, y: y, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        bg.material = .hudWindow
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = height / 2
        bg.layer?.masksToBounds = true

        let dot = NSImageView(image: NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording") ?? NSImage())
        dot.contentTintColor = .systemRed
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timeLabel.textColor = .white

        pauseButton.target = self
        pauseButton.action = #selector(pauseTapped)
        pauseButton.bezelStyle = .inline
        pauseButton.isBordered = false
        pauseButton.contentTintColor = .white
        pauseButton.toolTip = "Pause / Resume"

        let stopBtn = NSButton(image: NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop") ?? NSImage(), target: self, action: #selector(stopTapped))
        stopBtn.bezelStyle = .inline
        stopBtn.isBordered = false
        stopBtn.contentTintColor = .systemRed
        stopBtn.toolTip = "Stop recording"

        let cancelBtn = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel") ?? NSImage(), target: self, action: #selector(cancelTapped))
        cancelBtn.bezelStyle = .inline
        cancelBtn.isBordered = false
        cancelBtn.contentTintColor = .secondaryLabelColor
        cancelBtn.toolTip = "Discard recording"

        var views: [NSView] = [dot, timeLabel, pauseButton, stopBtn]
        if hasCamera {
            let camBtn = NSButton(image: NSImage(systemSymbolName: "person.crop.rectangle", accessibilityDescription: "Toggle fullscreen camera") ?? NSImage(), target: self, action: #selector(camTapped))
            camBtn.bezelStyle = .inline
            camBtn.isBordered = false
            camBtn.contentTintColor = .white
            camBtn.toolTip = "Toggle fullscreen camera"
            views.append(camBtn)
        }
        views.append(cancelBtn)

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: bg.centerYAnchor)
        ])

        panel.contentView = bg
        WindowRegistry.shared.register(panel, policy: .excludeFromCapture)
    }

    func show() { panel.orderFrontRegardless() }

    func close() {
        WindowRegistry.shared.unregister(panel)
        panel.orderOut(nil)
    }

    func update(elapsed: TimeInterval, paused: Bool) {
        timeLabel.stringValue = RecordingGeometry.timecode(elapsed) + (paused ? " ⏸" : "")
        pauseButton.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: paused ? "Resume" : "Pause")
    }

    @objc private func pauseTapped() { onPauseToggle() }
    @objc private func stopTapped() { onStop() }
    @objc private func cancelTapped() { onCancel() }
    @objc private func camTapped() { onFullscreenCamera?() }
}

/// A dashed outline drawn just outside the area being recorded, so it never appears in
/// the recording itself. It ignores the mouse.
@MainActor
final class RecordingFrame {
    private static let thickness: CGFloat = 4
    private let panel: NSPanel

    init(region: CGRect) {
        let frame = region.insetBy(dx: -Self.thickness, dy: -Self.thickness)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = FrameView(thickness: Self.thickness)
        WindowRegistry.shared.register(panel, policy: .excludeFromCapture)
    }

    func show() { panel.orderFrontRegardless() }
    func close() {
        WindowRegistry.shared.unregister(panel)
        panel.orderOut(nil)
    }

    private final class FrameView: NSView {
        let thickness: CGFloat
        init(thickness: CGFloat) { self.thickness = thickness; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: thickness / 2, dy: thickness / 2))
            path.lineWidth = thickness - 1
            NSColor.black.withAlphaComponent(0.5).setStroke()
            path.stroke()
            path.lineWidth = 2
            path.setLineDash([8, 6], count: 2, phase: 0)
            NSColor.systemRed.setStroke()
            path.stroke()
        }
    }
}

/// "3, 2, 1" in the middle of the area about to be recorded.
@MainActor
enum RecordingCountdown {
    static func run(over region: CGRect, seconds: Int = 3) async -> Bool {
        let size = CGSize(width: 150, height: 150)
        let panel = NSPanel(
            contentRect: CGRect(x: region.midX - size.width / 2, y: region.midY - size.height / 2, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let background = NSView(frame: CGRect(origin: .zero, size: size))
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        background.layer?.cornerRadius = 30
        background.layer?.masksToBounds = true
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 84, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = CGRect(x: 0, y: (size.height - 104) / 2, width: size.width, height: 104)
        background.addSubview(label)
        panel.contentView = background

        cancelled = false
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        for remaining in stride(from: seconds, to: 0, by: -1) {
            label.stringValue = "\(remaining)"
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: "\(remaining)", .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if cancelled { return false }
            }
        }
        return !cancelled
    }

    private static var cancelled = false
    static func cancel() { cancelled = true }
}
