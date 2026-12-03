//
//  AnnotationEditorView.swift
//  QuickShot
//

import AppKit
import SwiftUI

struct EditorCommands {
    var copyAndClose: () -> Void = {}
    var save: (_ askWhere: Bool) -> Void = { _ in }
    var saveProject: () -> Void = {}
    var openProject: () -> Void = {}
    var addImage: () -> Void = {}
    var addToCollection: () -> Void = {}
    var pin: () -> Void = {}
    var share: (_ anchor: NSView) -> Void = { _ in }
    var copyText: () -> Void = {}
    var makeDragFile: () -> URL? = { nil }
    var close: () -> Void = {}
}

struct AnnotationEditorView: View {
    @ObservedObject var document: AnnotationDocument
    @ObservedObject var settings: AppSettings
    let commands: EditorCommands
    @State private var shownScale: CGFloat = 1
    @State private var showBackgroundTool = false
    @State private var showResizePopover = false
    @State private var resizeWidthText = ""
    @State private var resizeHeightText = ""
    @State private var resizeLockAspect = true

    var body: some View {
        VStack(spacing: 0) {
            toolBar
            styleBar
            Divider()
            HStack(spacing: 0) {
                canvas
                if showBackgroundTool {
                    Divider()
                    BackgroundToolPanel(config: $document.backgroundConfig, settings: settings, showAutoBalance: true)
                }
            }
            Divider()
            descriptionArea
            Divider()
            actionBar
        }
        .frame(minWidth: 900, minHeight: 580)
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let scale = document.displayScale(fitting: CGSize(width: proxy.size.width - 48, height: proxy.size.height - 48))
            ScrollView([.horizontal, .vertical]) {
                AnnotationCanvasView(
                    document: document,
                    displayScale: scale,
                    smartHighlighterEnabled: settings.smartHighlighter
                )
                .frame(
                    width: document.canvasSize.width * scale,
                    height: document.canvasSize.height * scale
                )
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                .padding(24)
                .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
            }
            .onAppear { shownScale = scale }
            .onChange(of: scale) { _, value in shownScale = value }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Tools

    private var toolBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 3) {
                ForEach(AnnotationTool.allCases) { tool in
                    let selected = document.selectedTool == tool
                    Button {
                        document.selectedTool = tool
                    } label: {
                        Image(systemName: tool.symbolName)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(selected ? Color.accentColor.opacity(0.25) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1)
                    )
                    .help("\(tool.rawValue) (\(tool.shortcutKey))")
                    .accessibilityLabel(tool.rawValue)
                    .accessibilityHint("Shortcut \(tool.shortcutKey)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }

                Divider().frame(height: 18).padding(.horizontal, 4)

                // Transform & Combine tools
                iconButton("Rotate Left", "rotate.left", help: "Rotate 90° left") { document.rotate(clockwise: false) }
                iconButton("Rotate Right", "rotate.right", help: "Rotate 90° right") { document.rotate(clockwise: true) }
                iconButton("Flip Horizontal", "arrow.left.and.right.righttriangle.left.righttriangle.right", help: "Flip horizontally") { document.flip(horizontal: true) }
                iconButton("Flip Vertical", "arrow.up.and.down.righttriangle.up.righttriangle.down", help: "Flip vertically") { document.flip(horizontal: false) }
                iconButton("Resize Image", "arrow.up.left.and.arrow.down.right.circle", help: "Resize image dimensions") {
                    resizeWidthText = "\(Int(document.image.size.width.rounded()))"
                    resizeHeightText = "\(Int(document.image.size.height.rounded()))"
                    showResizePopover = true
                }
                .popover(isPresented: $showResizePopover) { resizePopover }

                iconButton("Combine Image", "photo.badge.plus", help: "Add another image to combine (or drag & drop onto canvas)") {
                    commands.addImage()
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showBackgroundTool.toggle() }
                } label: {
                    Label("Background", systemImage: "photo.artframe")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .tint(showBackgroundTool || document.backgroundConfig.enabled ? .accentColor : nil)
                .help("Open Background Tool (20 wallpapers, Auto Balance, aspect ratios, presets)")

                Divider().frame(height: 18).padding(.horizontal, 4)

                iconButton("Undo", "arrow.uturn.backward", help: "Undo (⌘Z)") { document.undo() }
                    .disabled(!document.canUndo)
                    .keyboardShortcut("z", modifiers: .command)
                iconButton("Redo", "arrow.uturn.forward", help: "Redo (⇧⌘Z)") { document.redo() }
                    .disabled(!document.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                iconButton("Delete Selected Mark", "delete.left", help: "Delete selected mark (⌫)") { document.deleteSelected() }
                    .disabled(document.selectedMark == nil)
                iconButton("Clear All Marks", "trash", help: "Remove every mark") { document.clear() }
                    .disabled(document.annotations.isEmpty)
                iconButton("Expand Canvas", "arrow.up.left.and.arrow.down.right", help: "Add room around screenshot") {
                    document.expandCanvas()
                }
                .disabled(document.canvasPadding >= 360 || document.backgroundConfig.enabled)

                Divider().frame(height: 18).padding(.horizontal, 4)

                iconButton("Zoom Out", "minus.magnifyingglass", help: "Zoom out (⌘−)") { document.zoomOut() }
                Menu {
                    Button("Fit to Window (⌘1)") { document.zoomToFit() }
                    Button("Actual Size (⌘0)") { document.zoomToActualSize() }
                } label: {
                    Text(document.zoom == .fit ? "Fit" : "\(Int((shownScale * document.backingScale * 100).rounded()))%")
                        .monospacedDigit()
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                iconButton("Zoom In", "plus.magnifyingglass", help: "Zoom in (⌘+)") { document.zoomIn() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var resizePopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Resize Image").font(.headline)
            HStack {
                TextField("Width", text: $resizeWidthText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .onChange(of: resizeWidthText) { _, val in
                        if resizeLockAspect, let w = Double(val), document.image.size.width > 0 {
                            let h = (w * Double(document.image.size.height / document.image.size.width)).rounded()
                            resizeHeightText = "\(Int(max(16, h)))"
                        }
                    }
                Text("×")
                TextField("Height", text: $resizeHeightText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                Text("px").foregroundStyle(.secondary)
            }
            Toggle("Lock aspect ratio", isOn: $resizeLockAspect).controlSize(.small)
            HStack {
                Spacer()
                Button("Cancel") { showResizePopover = false }
                Button("Apply") {
                    if let w = Double(resizeWidthText), let h = Double(resizeHeightText) {
                        document.resizeImage(to: CGSize(width: w, height: h))
                    }
                    showResizePopover = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 250)
    }

    private func iconButton(_ label: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 22, height: 20)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(label)
    }

    // MARK: Style Bar

    private func styleBinding<Value>(_ key: WritableKeyPath<AnnotationStyle, Value>) -> Binding<Value> {
        Binding(get: { document.style[keyPath: key] }, set: { value in
            var style = document.style; style[keyPath: key] = value; document.applyStyle(style)
        })
    }

    private var activeTool: AnnotationTool {
        document.selectedMark?.tool ?? document.selectedTool
    }

    private var styleBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                if activeTool == .crop {
                    Picker("Aspect", selection: $document.cropAspectLock) {
                        ForEach(SelectionAspectLock.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Button("Apply Crop") { document.applyCrop() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(document.cropDraft == nil)
                    Button("Cancel") { document.cropDraft = nil }
                        .controlSize(.small)
                        .disabled(document.cropDraft == nil)
                } else if activeTool == .select {
                    Text("Pick a tool, click a mark to edit, or drag & drop another image to combine.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    colorControls
                        .disabled(activeTool == .blur || activeTool == .pixelate || activeTool == .spotlight || (activeTool == .redact && document.style.pixelate))

                    Divider().frame(height: 16)

                    switch activeTool {
                    case .rectangle, .line, .polyline:
                        strokeWidthPicker
                        Toggle("Dashed", isOn: styleBinding(\.dashed)).controlSize(.small)
                    case .filledRectangle:
                        HStack(spacing: 4) {
                            Text("Opacity").font(.caption)
                            Slider(value: styleBinding(\.fillOpacity), in: 0.2...1.0).frame(width: 90).controlSize(.small)
                        }
                    case .ellipse:
                        strokeWidthPicker
                        Toggle("Filled", isOn: styleBinding(\.ellipseFilled)).controlSize(.small)
                        if !document.style.ellipseFilled {
                            Toggle("Dashed", isOn: styleBinding(\.dashed)).controlSize(.small)
                        }
                    case .arrow:
                        Picker("Arrow Style", selection: styleBinding(\.arrowStyle)) {
                            ForEach(ArrowStyle.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        strokeWidthPicker
                        Toggle("Dashed", isOn: styleBinding(\.dashed)).controlSize(.small)
                    case .pencil:
                        strokeWidthPicker
                        Toggle("Auto-Smooth", isOn: styleBinding(\.smoothFreehand)).controlSize(.small)
                    case .highlight:
                        Toggle("Smart Text Detection", isOn: $settings.smartHighlighter).controlSize(.small)
                    case .counter:
                        Stepper("Next: \(document.nextCounterValue)", value: $document.nextCounterValue, in: 1...99)
                            .fixedSize().controlSize(.small)
                        Stepper("Size \(Int(document.style.fontSize))", value: styleBinding(\.fontSize), in: 18...72, step: 4)
                            .fixedSize().controlSize(.small)
                    case .text:
                        Picker("Style", selection: styleBinding(\.textPreset)) {
                            ForEach(TextStylePreset.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().fixedSize().controlSize(.small)
                        Stepper("Size \(Int(document.style.fontSize))", value: styleBinding(\.fontSize), in: 12...144, step: 4)
                            .fixedSize().controlSize(.small)
                        Toggle("Bold", isOn: styleBinding(\.bold)).controlSize(.small)
                    case .blur:
                        Picker("Blur Mode", selection: styleBinding(\.blurMode)) {
                            ForEach(BlurMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        HStack(spacing: 4) {
                            Text("Strength").font(.caption)
                            Slider(value: styleBinding(\.blurRadius), in: 6...36).frame(width: 100).controlSize(.small)
                        }
                    case .pixelate:
                        Toggle("Randomize blocks (stronger privacy)", isOn: styleBinding(\.randomizePixelate))
                            .controlSize(.small)
                        Text("Use Solid Redact (B) for secrets that must never be recoverable.")
                            .font(.caption).foregroundStyle(.secondary)
                    case .redact:
                        Picker("Redaction", selection: styleBinding(\.pixelate)) {
                            Text("Solid").tag(false); Text("Pixelate").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Text(document.style.pixelate ? "Pixelation is for faces/shapes; use Solid for secrets." : "Solid fully hides underlying pixels.")
                            .font(.caption).foregroundStyle(.secondary)
                    case .spotlight:
                        Text("Drag over important areas to highlight them while dimming the rest.")
                            .font(.caption).foregroundStyle(.secondary)
                    default:
                        EmptyView()
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: 30)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }

    private var strokeWidthPicker: some View {
        Picker("Stroke", selection: styleBinding(\.width)) {
            Text("Thin").tag(CGFloat(3)); Text("Med").tag(CGFloat(6)); Text("Thick").tag(CGFloat(12))
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    private var colorControls: some View {
        HStack(spacing: 3) {
            ForEach(CodableColor.standardSwatches + settings.customColors, id: \.self) { color in
                let selected = document.style.color == color
                Button {
                    var s = document.style; s.color = color; document.applyStyle(s)
                } label: {
                    Circle()
                        .fill(color.swiftUIColor)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().stroke(Color.primary.opacity(selected ? 0.9 : 0.28), lineWidth: selected ? 2 : 1))
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(color.displayName)
            }

            ColorPicker("", selection: Binding(
                get: { document.style.color.swiftUIColor },
                set: {
                    var s = document.style
                    s.color = CodableColor(nsColor: NSColor($0))
                    document.applyStyle(s)
                }
            ))
            .labelsHidden()
            .frame(width: 24)
            .help("Choose any color")

            Button {
                ScreenColorSampler.pickColor { picked in
                    guard let picked else { return }
                    var s = document.style; s.color = picked; document.applyStyle(s)
                    settings.addCustomColor(picked)
                }
            } label: {
                Image(systemName: "eyedropper")
            }
            .buttonStyle(.borderless)
            .help("Pick color from screen and save to palette")

            Button {
                settings.addCustomColor(document.style.color)
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.borderless)
            .help("Save current color to palette")
        }
    }

    // MARK: Description and Action Bar

    private var descriptionArea: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Caption / note (optional)")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            TextEditor(text: $document.descriptionText)
                .font(.body)
                .frame(height: 40)
                .padding(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(nsColor: .separatorColor))
                )
                .accessibilityLabel("Description")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            DragMeExportButton(fileURLProvider: commands.makeDragFile)
                .help("Drag this flattened screenshot into Slack, Mail, Finder, or any app")

            Text(document.statusMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)

            Button("Copy Text", action: commands.copyText)
                .help("Copy the text and QR codes in this flattened image")

            Button {
                commands.pin()
            } label: {
                Label("Pin", systemImage: "pin")
            }
            .help("Pin this flattened screenshot floating above all windows")

            ShareAnchorButton(controlSize: .regular) { view in commands.share(view) }
                .help("Share flattened screenshot via macOS Share Sheet")

            Menu {
                Button("Save As… (⇧⌘S)") { commands.save(true) }
                Divider()
                Button("Save Editable Project (.quickshot — Keeps Originals)…") { commands.saveProject() }
                Button("Open Project (.quickshot)…") { commands.openProject() }
                Divider()
                Button("Add to Snapshot Collection") { commands.addToCollection() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("More actions & editable .quickshot project files")

            Button("Close", action: commands.close)

            Button {
                commands.save(false)
            } label: {
                Label(settings.copyPathMode ? "Save & Copy Path" : "Save", systemImage: "square.and.arrow.down")
            }
            .help(settings.saveFolderURL == nil
                  ? "Save flattened \(settings.imageFormat.rawValue) (⌘S)"
                  : "Save to \(settings.saveFolderName ?? "save folder") (⌘S). ⇧⌘S asks where.")

            Button(action: commands.copyAndClose) {
                Label("Copy & Close", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: [.command])
            .help("Copy flattened image and close (⌘↩)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// CleanShot's iconic "Drag Me" button inside Annotate — dragging it exports a flattened image
/// and starts a native macOS `NSDraggingSession` straight into any other app.
struct DragMeExportButton: View {
    let fileURLProvider: () -> URL?
    @State private var isHovering = false

    var body: some View {
        Label("Drag Me", systemImage: "hand.draw")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
            )
            .overlay(DragMeHitHost(fileURLProvider: fileURLProvider, isHovering: $isHovering))
            .fixedSize()
    }
}

private struct DragMeHitHost: NSViewRepresentable {
    let fileURLProvider: () -> URL?
    @Binding var isHovering: Bool

    func makeNSView(context: Context) -> DragMeNSView {
        let v = DragMeNSView()
        v.fileURLProvider = fileURLProvider
        v.onHoverChanged = { hovering in isHovering = hovering }
        return v
    }

    func updateNSView(_ nsView: DragMeNSView, context: Context) {
        nsView.fileURLProvider = fileURLProvider
        nsView.onHoverChanged = { hovering in isHovering = hovering }
    }
}

final class DragMeNSView: NSView, NSDraggingSource {
    var fileURLProvider: (() -> URL?)?
    var onHoverChanged: ((Bool) -> Void)?
    private var origin: CGPoint?
    private var pushedClosedHand = false
    private var tracking: NSTrackingArea?

    private func popClosedHandIfNeeded() {
        guard pushedClosedHand else { return }
        pushedClosedHand = false
        NSCursor.pop()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        origin = convert(event.locationInWindow, from: nil)
        if !pushedClosedHand {
            pushedClosedHand = true
            NSCursor.closedHand.push()
        }
    }

    override func mouseUp(with event: NSEvent) {
        origin = nil
        popClosedHandIfNeeded()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - origin.x, p.y - origin.y) > 4 else { return }
        self.origin = nil
        popClosedHandIfNeeded()
        guard let url = fileURLProvider?() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = NSImage(contentsOf: url) ?? NSWorkspace.shared.icon(forFile: url.path)
        item.setDraggingFrame(NSRect(x: 0, y: 0, width: 120, height: 80), contents: preview)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
