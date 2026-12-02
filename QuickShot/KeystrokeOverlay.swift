//
//  KeystrokeOverlay.swift
//  QuickShot
//

import AppKit
import Carbon.HIToolbox

/// Live on-screen Keystroke HUD during recording using a listen-only `CGEventTap` gated on
/// `CGPreflightListenEventAccess()` (Input Monitoring — works inside App Store sandbox with zero
/// extra entitlements). Registered as `.includeInCapture` so recordings include the keystroke pills.
@MainActor
final class KeystrokeOverlay {
    private let settings: AppSettings
    private let region: CGRect
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private let pill = NSVisualEffectView()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hideWork: DispatchWorkItem?
    private var recentText = ""
    private var lastKeyTime = Date.distantPast

    init(region: CGRect, settings: AppSettings) {
        self.region = region
        self.settings = settings
    }

    func start() {
        guard settings.recordKeystrokes else { return }
        guard CGPreflightListenEventAccess() else { return }
        buildPanel()
        installTap()
    }

    func stop() {
        hideWork?.cancel()
        hideWork = nil
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let panel {
            WindowRegistry.shared.unregister(panel)
            panel.orderOut(nil)
            self.panel = nil
        }
    }

    private func buildPanel() {
        let p = NSPanel(
            contentRect: NSRect(x: region.midX - 120, y: region.minY + 36, width: 240, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.alphaValue = 0

        let isDark = settings.keystrokeAppearance == .dark
        pill.material = isDark ? .hudWindow : .sheet
        pill.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        pill.state = .active
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 12
        pill.layer?.masksToBounds = true
        pill.layer?.borderWidth = 1
        pill.layer?.borderColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.18).cgColor

        label.font = .systemFont(ofSize: settings.keystrokeSize, weight: .semibold)
        label.textColor = isDark ? .white : .black
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -18),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -10)
        ])

        p.contentView = pill
        WindowRegistry.shared.register(p, policy: .includeInCapture)
        panel = p
    }

    private func installTap() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard type == .keyDown, let userInfo else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<KeystrokeOverlay>.fromOpaque(userInfo).takeUnretainedValue()
                let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
                let flags = event.flags
                Task { @MainActor in owner.handleKeyDown(keyCode: keyCode, flags: flags) }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else { return }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handleKeyDown(keyCode: UInt32, flags: CGEventFlags) {
        let hasCommandLike = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate)
        if settings.keystrokeFilter == .shortcutsOnly && !hasCommandLike { return }

        var mods = ""
        if flags.contains(.maskControl) { mods += "⌃" }
        if flags.contains(.maskAlternate) { mods += "⌥" }
        if flags.contains(.maskShift) { mods += "⇧" }
        if flags.contains(.maskCommand) { mods += "⌘" }
        let keyName = Shortcut.keyName(keyCode)
        let token = mods + keyName

        let now = Date()
        if hasCommandLike || now.timeIntervalSince(lastKeyTime) > 1.0 || recentText.count > 16 {
            recentText = token
        } else {
            recentText += " " + token
        }
        lastKeyTime = now
        showText(recentText)
    }

    private func showText(_ text: String) {
        guard let panel else { return }
        label.stringValue = text
        pill.layoutSubtreeIfNeeded()
        let size = pill.fittingSize
        let width = max(84, min(region.width - 32, size.width))
        let height = max(40, size.height)
        let margin: CGFloat = 28
        let x: CGFloat
        let y: CGFloat
        switch settings.keystrokePosition {
        case .bottomCenter:
            x = region.midX - width / 2; y = region.minY + margin
        case .bottomLeft:
            x = region.minX + margin; y = region.minY + margin
        case .bottomRight:
            x = region.maxX - width - margin; y = region.minY + margin
        case .topCenter:
            x = region.midX - width / 2; y = region.maxY - height - margin
        }
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        panel.orderFrontRegardless()
        panel.alphaValue = 1

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak panel] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                panel?.animator().alphaValue = 0
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }
}

/// Customizable live click-highlight overlay (color, size, Outline/Filled style, animation toggle).
/// Uses sandbox-safe 60Hz `NSEvent.pressedMouseButtons` polling so it works in both Direct and App Store builds.
@MainActor
final class LiveClickOverlay {
    private let settings: AppSettings
    private let region: CGRect
    private var panel: NSPanel?
    private var canvas: ClickRingCanvasView?
    private var timer: Timer?
    private var wasPressed = false

    init(region: CGRect, settings: AppSettings) {
        self.region = region
        self.settings = settings
    }

    func start() {
        let p = NSPanel(
            contentRect: region,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = ClickRingCanvasView(settings: settings)
        view.frame = NSRect(origin: .zero, size: region.size)
        p.contentView = view
        WindowRegistry.shared.register(p, policy: .includeInCapture)
        p.orderFrontRegardless()
        panel = p
        canvas = view

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let panel {
            WindowRegistry.shared.unregister(panel)
            panel.orderOut(nil)
            self.panel = nil
        }
        canvas = nil
    }

    private func tick() {
        let pressed = (NSEvent.pressedMouseButtons & 1) != 0
        if pressed && !wasPressed {
            let mouse = NSEvent.mouseLocation
            if region.contains(mouse) {
                canvas?.spawnRipple(at: CGPoint(x: mouse.x - region.minX, y: mouse.y - region.minY))
            }
        }
        wasPressed = pressed
        canvas?.advance()
    }
}

private final class ClickRingCanvasView: NSView {
    struct Ripple {
        var center: CGPoint
        var started: Date
    }

    private let settings: AppSettings
    private var ripples: [Ripple] = []

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func spawnRipple(at point: CGPoint) {
        ripples.append(Ripple(center: point, started: Date()))
        needsDisplay = true
    }

    func advance() {
        guard !ripples.isEmpty else { return }
        let now = Date()
        ripples.removeAll { now.timeIntervalSince($0.started) > 0.36 }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let now = Date()
        let baseColor = settings.clickColor.nsColor
        let maxDiameter = settings.clickSize
        for ripple in ripples {
            let age = now.timeIntervalSince(ripple.started) / 0.36
            guard age >= 0 && age <= 1 else { continue }
            let diameter = settings.clickAnimated ? maxDiameter * (0.45 + 0.75 * CGFloat(age)) : maxDiameter
            let alpha = settings.clickAnimated ? CGFloat(1.0 - age) : 0.75
            let rect = CGRect(x: ripple.center.x - diameter / 2, y: ripple.center.y - diameter / 2, width: diameter, height: diameter)
            let path = NSBezierPath(ovalIn: rect)
            if settings.clickStyle == .filled {
                baseColor.withAlphaComponent(alpha * 0.45).setFill()
                path.fill()
            } else {
                baseColor.withAlphaComponent(alpha * 0.95).setStroke()
                path.lineWidth = 3.5
                path.stroke()
            }
        }
    }
}
