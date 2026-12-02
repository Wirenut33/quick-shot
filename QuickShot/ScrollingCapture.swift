//
//  ScrollingCapture.swift
//  QuickShot
//

import AppKit
import Combine
import ScreenCaptureKit
import SwiftUI

@MainActor
final class ScrollingCaptureModel: ObservableObject {
    @Published var direction: ScrollDirection = .vertical
    @Published var preview: NSImage?
    @Published var statusText = "Scroll smoothly inside the outlined area, then click Done."
    @Published var dimensionsText = ""
    @Published var autoScrollEnabled = false
    @Published var isCapturing = false
}

/// Interactive Scrolling Capture controller supporting both vertical and horizontal scrolling.
/// Manual scrolling works identically in Direct and App Store sandboxed builds.
/// Direct build also offers optional Auto-Scroll behind `#if !APPSTORE` (zero `CGEventPost` in App Store).
@MainActor
final class ScrollingCaptureController {
    private let display: SCDisplay
    private let regionTopLeft: CGRect
    private let settings: AppSettings
    private let model = ScrollingCaptureModel()
    private var stitcher: ScrollingCaptureStitcher
    private var frameOutline: RecordingFrame?
    private var controlPanel: NSPanel?
    private var pollTask: Task<Void, Never>?
    private var continuation: CheckedContinuation<CGImage?, Never>?

    init(display: SCDisplay, regionTopLeft: CGRect, settings: AppSettings, autoScroll: Bool = false) {
        self.display = display
        self.regionTopLeft = regionTopLeft
        self.settings = settings
        self.stitcher = ScrollingCaptureStitcher(direction: .vertical)
        #if !APPSTORE
        self.model.autoScrollEnabled = autoScroll
        #endif
    }

    func run(autoStart: Bool = true) async -> CGImage? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            showUI()
            if autoStart { startPolling() }
        }
    }

    private func showUI() {
        let screenFrame = NSScreen.screens.first { $0.displayID == display.displayID }?.frame
            ?? CGRect(origin: .zero, size: display.frame.size)
        let appKitRegion = RecordingGeometry.appKitRect(for: regionTopLeft, screenFrame: screenFrame)

        let outline = RecordingFrame(region: appKitRegion)
        outline.show()
        frameOutline = outline

        let panelSize = NSSize(width: 340, height: 220)
        var panelX = appKitRegion.maxX + 16
        if panelX + panelSize.width > screenFrame.maxX - 12 {
            panelX = max(screenFrame.minX + 12, appKitRegion.minX - panelSize.width - 16)
        }
        let panelY = max(screenFrame.minY + 12, min(appKitRegion.midY - panelSize.height / 2, screenFrame.maxY - panelSize.height - 12))

        let panel = NSPanel(
            contentRect: NSRect(x: panelX, y: panelY, width: panelSize.width, height: panelSize.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: ScrollingCaptureControlView(
            model: model,
            onDirectionChanged: { [weak self] dir in self?.reset(direction: dir) },
            onStartStop: { [weak self] in
                guard let self else { return }
                if self.model.isCapturing { self.finish(saving: true) } else { self.startPolling() }
            },
            onCancel: { [weak self] in self?.finish(saving: false) }
        ))
        WindowRegistry.shared.register(panel, policy: .excludeFromCapture)
        panel.orderFrontRegardless()
        controlPanel = panel
    }

    private func reset(direction: ScrollDirection) {
        model.direction = direction
        stitcher = ScrollingCaptureStitcher(direction: direction)
        model.preview = nil
        model.dimensionsText = ""
        model.statusText = direction == .vertical
            ? "Scroll down inside the outlined area, then click Done."
            : "Scroll right inside the outlined area, then click Done."
    }

    private func startPolling() {
        guard !model.isCapturing else { return }
        model.isCapturing = true
        let screenFrame = NSScreen.screens.first { $0.displayID == display.displayID }?.frame
            ?? CGRect(origin: .zero, size: display.frame.size)
        let centerTopLeft = CGPoint(
            x: display.frame.minX + regionTopLeft.midX,
            y: display.frame.minY + regionTopLeft.midY
        )
        _ = screenFrame
        pollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                await self.grabFrame()
                #if !APPSTORE
                if self.model.autoScrollEnabled {
                    self.performAutoScrollStep(at: centerTopLeft)
                }
                #endif
                try? await Task.sleep(nanoseconds: 190_000_000)
            }
        }
    }

    private func grabFrame() async {
        guard let content = try? await CaptureEngine.shareableContent() else { return }
        let excluded = WindowRegistry.shared.excludedWindows(in: content, includePinned: settings.includePinnedInCaptures)
        guard let frame = try? await CaptureEngine.capture(
            display,
            rect: regionTopLeft,
            excludingWindows: excluded,
            showsCursor: false
        ) else { return }

        let result = stitcher.append(frame)
        switch result {
        case .initial, .stitched:
            if let img = stitcher.currentImage {
                model.preview = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
                model.dimensionsText = "\(img.width) × \(img.height) px"
                model.statusText = "Capturing… keep scrolling slowly, then click Done."
            }
        case .unchanged:
            break
        case .ambiguous(let msg):
            model.statusText = msg
        case .limitReached:
            model.statusText = "Maximum capture size reached. Click Done to keep."
            model.autoScrollEnabled = false
        }
    }

    #if !APPSTORE
    private func performAutoScrollStep(at globalTopLeftPoint: CGPoint) {
        let deltaY: Int32 = model.direction == .vertical ? -4 : 0
        let deltaX: Int32 = model.direction == .horizontal ? -4 : 0
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0) else { return }
        event.location = globalTopLeftPoint
        event.post(tap: .cghidEventTap)
    }
    #endif

    private func finish(saving: Bool) {
        pollTask?.cancel()
        pollTask = nil
        frameOutline?.close()
        frameOutline = nil
        if let panel = controlPanel {
            WindowRegistry.shared.unregister(panel)
            panel.orderOut(nil)
            controlPanel = nil
        }
        let image = saving ? stitcher.currentImage : nil
        let cont = continuation
        continuation = nil
        cont?.resume(returning: image)
    }
}

private struct ScrollingCaptureControlView: View {
    @ObservedObject var model: ScrollingCaptureModel
    let onDirectionChanged: (ScrollDirection) -> Void
    let onStartStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Scrolling Capture", systemImage: "scroll")
                    .font(.headline)
                Spacer()
                if !model.dimensionsText.isEmpty {
                    Text(model.dimensionsText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Picker("Direction", selection: Binding(
                get: { model.direction },
                set: { onDirectionChanged($0) }
            )) {
                ForEach(ScrollDirection.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.12))
                if let preview = model.preview {
                    Image(nsImage: preview)
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                } else {
                    Text("Preview will grow as you scroll")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 82)

            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            HStack {
                #if !APPSTORE
                Toggle("Auto-scroll", isOn: $model.autoScrollEnabled)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                #endif
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(model.isCapturing ? "Done" : "Start", action: onStartStop)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.16), lineWidth: 1))
    }
}
