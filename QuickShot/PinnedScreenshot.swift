//
//  PinnedScreenshot.swift
//  QuickShot
//

import AppKit
import SwiftUI

struct PinnedScreenshotActions {
    var copy: (NSImage) -> Void
    var save: (NSImage) -> Void
    var annotate: (NSImage) -> Void
    var ocr: (NSImage) -> Void
    var share: (NSImage, NSView) -> Void
    var close: (PinnedScreenshotController) -> Void
}

/// Manages all floating pinned screenshots on screen, including global Unlock All support.
@MainActor
final class PinnedScreenshotManager {
    private(set) var controllers: [PinnedScreenshotController] = []

    var hasLockedScreenshots: Bool { controllers.contains(where: \.isLocked) }
    var hasPinnedScreenshots: Bool { !controllers.isEmpty }

    func pin(_ image: NSImage, actions: PinnedScreenshotActions) {
        let controller = PinnedScreenshotController(image: image, actions: actions)
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.controllers.removeAll { $0 === controller }
        }
        controllers.append(controller)
        controller.present()
    }

    func unlockAll() {
        controllers.forEach { $0.setLocked(false) }
    }

    func closeAll() {
        let copy = controllers
        copy.forEach { $0.close() }
    }
}

/// Always-on-top floating screenshot window supporting drag-move, aspect-locked resize & scroll zoom,
/// opacity control, arrow-key precision positioning, and click-through Lock Mode.
@MainActor
final class PinnedScreenshotController: NSObject {
    let image: NSImage
    private let actions: PinnedScreenshotActions
    private let panel: PinnedPanel
    private let contentView: PinnedImageView
    private var unlockBadgePanel: NSPanel?
    private let naturalSize: CGSize
    private var currentOpacity: CGFloat = 1.0
    private(set) var isLocked = false
    var onClose: (() -> Void)?

    init(image: NSImage, actions: PinnedScreenshotActions) {
        self.image = image
        self.actions = actions

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let scaleFactor = screen?.backingScaleFactor ?? 2
        let logical = CGSize(
            width: max(60, image.size.width / max(1, scaleFactor)),
            height: max(60, image.size.height / max(1, scaleFactor))
        )
        let fitScale = min(1.0, (visible.width * 0.65) / logical.width, (visible.height * 0.65) / logical.height)
        let initialSize = CGSize(width: max(80, (logical.width * fitScale).rounded()), height: max(60, (logical.height * fitScale).rounded()))
        self.naturalSize = initialSize

        let origin = CGPoint(
            x: visible.midX - initialSize.width / 2,
            y: visible.midY - initialSize.height / 2
        )
        let frame = NSRect(origin: origin, size: initialSize)
        self.panel = PinnedPanel(contentRect: frame)
        self.contentView = PinnedImageView(image: image)
        super.init()

        panel.contentAspectRatio = initialSize
        panel.minSize = NSSize(width: 80, height: max(40, 80 * initialSize.height / max(1, initialSize.width)))
        panel.contentView = contentView

        contentView.onCopy = { [weak self] in guard let self else { return }; self.actions.copy(self.image) }
        contentView.onSave = { [weak self] in guard let self else { return }; self.actions.save(self.image) }
        contentView.onAnnotate = { [weak self] in guard let self else { return }; self.actions.annotate(self.image) }
        contentView.onOCR = { [weak self] in guard let self else { return }; self.actions.ocr(self.image) }
        contentView.onShare = { [weak self] view in guard let self else { return }; self.actions.share(self.image, view) }
        contentView.onToggleLock = { [weak self] in self?.toggleLock() }
        contentView.onClose = { [weak self] in self?.close() }
        contentView.onResetSize = { [weak self] in self?.resetSize() }
        contentView.onOpacityChange = { [weak self] value in self?.setOpacity(value) }
        contentView.onScaleBy = { [weak self] factor in self?.scale(by: factor) }
        contentView.onNudge = { [weak self] dx, dy in self?.nudge(dx: dx, dy: dy) }

        WindowRegistry.shared.register(panel, policy: .pinnedScreenshot)
    }

    func present() {
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(contentView)
    }

    func close() {
        unlockBadgePanel?.orderOut(nil)
        if let badge = unlockBadgePanel { WindowRegistry.shared.unregister(badge) }
        unlockBadgePanel = nil
        WindowRegistry.shared.unregister(panel)
        panel.orderOut(nil)
        onClose?()
        onClose = nil
    }

    func setOpacity(_ value: CGFloat) {
        currentOpacity = min(max(value, 0.2), 1.0)
        panel.alphaValue = currentOpacity
        contentView.updateOpacitySlider(currentOpacity)
    }

    func resetSize() {
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let target = NSRect(
            x: center.x - naturalSize.width / 2,
            y: center.y - naturalSize.height / 2,
            width: naturalSize.width,
            height: naturalSize.height
        )
        panel.setFrame(target, display: true, animate: true)
    }

    func scale(by factor: CGFloat) {
        let current = panel.frame
        let newW = min(max(current.width * factor, 80), 3200)
        let newH = newW * (naturalSize.height / max(1, naturalSize.width))
        let target = NSRect(
            x: current.midX - newW / 2,
            y: current.midY - newH / 2,
            width: newW,
            height: newH
        )
        panel.setFrame(target, display: true)
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        var frame = panel.frame
        frame.origin.x += dx
        frame.origin.y += dy
        panel.setFrame(frame, display: true)
        positionUnlockBadge()
    }

    func toggleLock() {
        setLocked(!isLocked)
    }

    /// Lock Mode lets the user click and interact directly with apps underneath the pinned screenshot,
    /// while a compact floating Unlock pill sits at the top-right edge to restore interaction anytime.
    func setLocked(_ locked: Bool) {
        isLocked = locked
        panel.ignoresMouseEvents = locked
        contentView.setLocked(locked)
        if locked {
            showUnlockBadge()
        } else {
            if let badge = unlockBadgePanel {
                badge.orderOut(nil)
                WindowRegistry.shared.unregister(badge)
                unlockBadgePanel = nil
            }
        }
    }

    private func showUnlockBadge() {
        if unlockBadgePanel == nil {
            let badge = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 92, height: 24),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            badge.isOpaque = false
            badge.backgroundColor = .clear
            badge.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            badge.hidesOnDeactivate = false
            badge.isReleasedWhenClosed = false
            badge.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let button = NSButton(title: "Unlock", target: self, action: #selector(unlockClicked))
            button.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Unlock pinned screenshot")
            button.imagePosition = .imageLeading
            button.bezelStyle = .recessed
            button.controlSize = .small
            button.wantsLayer = true
            button.layer?.cornerRadius = 10
            button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
            button.contentTintColor = .white
            button.frame = NSRect(x: 0, y: 0, width: 92, height: 24)
            badge.contentView = button
            WindowRegistry.shared.register(badge, policy: .excludeFromCapture)
            unlockBadgePanel = badge
        }
        positionUnlockBadge()
        unlockBadgePanel?.orderFrontRegardless()
    }

    private func positionUnlockBadge() {
        guard let badge = unlockBadgePanel else { return }
        let origin = CGPoint(x: panel.frame.maxX - badge.frame.width - 6, y: panel.frame.maxY - badge.frame.height - 6)
        badge.setFrameOrigin(origin)
    }

    @objc private func unlockClicked() {
        setLocked(false)
    }
}

private final class PinnedPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PinnedImageView: NSView {
    let image: NSImage
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onAnnotate: (() -> Void)?
    var onOCR: (() -> Void)?
    var onShare: ((NSView) -> Void)?
    var onToggleLock: (() -> Void)?
    var onClose: (() -> Void)?
    var onResetSize: (() -> Void)?
    var onOpacityChange: ((CGFloat) -> Void)?
    var onScaleBy: ((CGFloat) -> Void)?
    var onNudge: ((CGFloat, CGFloat) -> Void)?

    private let toolbar = NSVisualEffectView()
    private let opacitySlider = NSSlider(value: 1.0, minValue: 0.2, maxValue: 1.0, target: nil, action: nil)
    private var isLocked = false

    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        setupToolbar()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        toolbar.isHidden = true
        layer?.borderColor = locked
            ? NSColor.systemOrange.withAlphaComponent(0.6).cgColor
            : NSColor.white.withAlphaComponent(0.35).cgColor
    }

    func updateOpacitySlider(_ value: CGFloat) {
        opacitySlider.doubleValue = Double(value)
    }

    private func setupToolbar() {
        toolbar.material = .hudWindow
        toolbar.blendingMode = .withinWindow
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = 8
        toolbar.layer?.masksToBounds = true
        toolbar.isHidden = true

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)

        func addButton(symbol: String, tip: String, action: Selector) {
            let btn = NSButton(
                image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                target: self,
                action: action
            )
            btn.bezelStyle = .inline
            btn.isBordered = false
            btn.contentTintColor = .white
            btn.toolTip = tip
            stack.addArrangedSubview(btn)
        }

        addButton(symbol: "xmark", tip: "Close pinned screenshot (Esc)", action: #selector(closeTapped))
        addButton(symbol: "doc.on.doc", tip: "Copy (⌘C)", action: #selector(copyTapped))
        addButton(symbol: "pencil.and.outline", tip: "Annotate", action: #selector(annotateTapped))
        addButton(symbol: "text.viewfinder", tip: "Copy Text (OCR)", action: #selector(ocrTapped))
        addButton(symbol: "lock.open", tip: "Lock Mode (click-through)", action: #selector(lockTapped))
        addButton(symbol: "square.and.arrow.up", tip: "Share", action: #selector(shareTapped(_:)))

        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged)
        opacitySlider.controlSize = .mini
        opacitySlider.widthAnchor.constraint(equalToConstant: 64).isActive = true
        opacitySlider.toolTip = "Opacity"
        stack.addArrangedSubview(opacitySlider)

        toolbar.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: toolbar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor)
        ])

        addSubview(toolbar)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            toolbar.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        if !isLocked { toolbar.isHidden = false }
    }

    override func mouseExited(with event: NSEvent) {
        toolbar.isHidden = true
    }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            onOpacityChange?(CGFloat(opacitySlider.doubleValue) + event.scrollingDeltaY * 0.01)
        } else if abs(event.scrollingDeltaY) > 0.2 {
            let factor = 1.0 + max(-0.12, min(0.12, event.scrollingDeltaY * 0.01))
            onScaleBy?(factor)
        }
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 53: onClose?()
        case 123: onNudge?(-step, 0)
        case 124: onNudge?(step, 0)
        case 125: onNudge?(0, -step)
        case 126: onNudge?(0, step)
        default:
            if let key = event.charactersIgnoringModifiers?.lowercased() {
                switch key {
                case "+", "=": onScaleBy?(1.1)
                case "-": onScaleBy?(0.9)
                case "0": onResetSize?()
                case "[": onOpacityChange?(CGFloat(opacitySlider.doubleValue) - 0.1)
                case "]": onOpacityChange?(CGFloat(opacitySlider.doubleValue) + 0.1)
                case "l": onToggleLock?()
                case "c" where event.modifierFlags.contains(.command): onCopy?()
                case "s" where event.modifierFlags.contains(.command): onSave?()
                default: super.keyDown(with: event)
                }
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copyTapped), keyEquivalent: "c").target = self
        menu.addItem(withTitle: "Save As…", action: #selector(saveTapped), keyEquivalent: "s").target = self
        menu.addItem(withTitle: "Annotate…", action: #selector(annotateTapped), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Text (OCR)", action: #selector(ocrTapped), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Lock Mode (Click-Through)", action: #selector(lockTapped), keyEquivalent: "l").target = self
        menu.addItem(withTitle: "Reset Size", action: #selector(resetSizeTapped), keyEquivalent: "0").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(closeTapped), keyEquivalent: "").target = self
        return menu
    }

    @objc private func copyTapped() { onCopy?() }
    @objc private func saveTapped() { onSave?() }
    @objc private func annotateTapped() { onAnnotate?() }
    @objc private func ocrTapped() { onOCR?() }
    @objc private func lockTapped() { onToggleLock?() }
    @objc private func closeTapped() { onClose?() }
    @objc private func resetSizeTapped() { onResetSize?() }
    @objc private func shareTapped(_ sender: NSView) { onShare?(sender) }
    @objc private func opacityChanged() { onOpacityChange?(CGFloat(opacitySlider.doubleValue)) }
}
