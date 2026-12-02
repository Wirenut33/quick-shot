//
//  AnnotationCanvasView.swift
//  QuickShot
//

import AppKit
import Combine
import SwiftUI

final class AnnotationCanvasNSView: NSView, NSTextFieldDelegate {
    var document: AnnotationDocument {
        didSet {
            guard oldValue !== document else { return }
            cancelTextEdit()
            observeDocument()
        }
    }
    var displayScale: CGFloat {
        didSet { if oldValue != displayScale { layoutTextField() } }
    }
    /// Controls whether Highlighter uses Vision text-box snapping.
    var smartHighlighterEnabled: Bool = true

    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?
    private var pencilPoints: [CGPoint] = []
    private var originalMark: AnnotationMark?
    private var activeHandle: Int?
    private var placingVertex = false
    private var observation: AnyCancellable?
    private var textField: NSTextField?
    private var textOrigin = CGPoint.zero
    private var editingMarkID: UUID?
    private var finishingTextEdit = false

    init(document: AnnotationDocument, displayScale: CGFloat) {
        self.document = document
        self.displayScale = displayScale
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Screenshot canvas")
        setAccessibilityHelp("Draw with the selected tool. Press a tool's letter to switch tools. Drag an image file here to combine images.")
        registerForDraggedTypes([.fileURL, .png, .tiff])
        observeDocument()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        document.backingScale = window.backingScaleFactor
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window, self.textField == nil else { return }
            window.makeFirstResponder(self)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window { document.backingScale = window.backingScaleFactor }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        guard document.selectedTool == .polyline, !document.polylineDraft.isEmpty else { return }
        currentPoint = modelPoint(for: event)
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: document.selectedTool == .select ? .arrow : .crosshair)
    }

    // MARK: - Drag & Drop Image Combining

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        let dropPoint = modelPoint(fromWindowLocation: sender.draggingLocation)
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL] {
            var added = false
            for url in urls {
                if let img = NSImage(contentsOf: url) {
                    added = document.addImageLayer(img, at: dropPoint) || added
                }
            }
            if added { return true }
        }
        if let img = NSImage(pasteboard: pb) {
            return document.addImageLayer(img, at: dropPoint)
        }
        return false
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current else { return }

        // Checkerboard when Background Tool is set to transparent.
        if document.backgroundConfig.enabled, case .transparent = document.backgroundConfig.fill {
            drawCheckerboard(in: bounds)
        }

        context.saveGraphicsState()
        context.cgContext.scaleBy(x: displayScale, y: displayScale)
        document.draw(in: context, preview: previewMark)

        // Draw active Crop overlay with rule-of-thirds guides.
        if document.selectedTool == .crop, let crop = activeCropRect {
            let origin = document.imageOrigin
            let fullImageRect = NSRect(origin: origin, size: document.image.size)
            let cropCanvas = crop.offsetBy(dx: origin.x, dy: origin.y)
            let dim = NSBezierPath(rect: fullImageRect)
            dim.append(NSBezierPath(rect: cropCanvas))
            dim.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.45).setFill()
            dim.fill()

            let border = NSBezierPath(rect: cropCanvas)
            border.lineWidth = 2 / displayScale
            NSColor.white.setStroke()
            border.stroke()

            // Rule of thirds lines
            let grid = NSBezierPath()
            for i in 1...2 {
                let fx = cropCanvas.minX + cropCanvas.width * CGFloat(i) / 3
                let fy = cropCanvas.minY + cropCanvas.height * CGFloat(i) / 3
                grid.move(to: CGPoint(x: fx, y: cropCanvas.minY))
                grid.line(to: CGPoint(x: fx, y: cropCanvas.maxY))
                grid.move(to: CGPoint(x: cropCanvas.minX, y: fy))
                grid.line(to: CGPoint(x: cropCanvas.maxX, y: fy))
            }
            grid.lineWidth = 1 / displayScale
            NSColor.white.withAlphaComponent(0.45).setStroke()
            grid.stroke()
        }

        if let mark = document.selectedMark, document.selectedTool == .select {
            NSColor.controlAccentColor.setStroke()
            let origin = document.imageOrigin
            if !mark.isPath && !isCounter(mark) {
                let box = NSBezierPath(rect: mark.bounds.offsetBy(dx: origin.x, dy: origin.y))
                box.lineWidth = 1 / displayScale
                box.setLineDash([4 / displayScale, 4 / displayScale], count: 2, phase: 0)
                box.stroke()
            }
            for point in handles(for: mark) {
                let radius = 5 / displayScale
                let path = NSBezierPath(ovalIn: CGRect(x: point.x + origin.x - radius, y: point.y + origin.y - radius, width: 2 * radius, height: 2 * radius))
                NSColor.white.setFill(); path.fill()
                NSColor.controlAccentColor.setStroke(); path.lineWidth = 1.5 / displayScale; path.stroke()
            }
        }
        context.restoreGraphicsState()
    }

    private func drawCheckerboard(in rect: NSRect) {
        NSColor(white: 0.92, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.80, alpha: 1).setFill()
        let tile: CGFloat = 10
        var y: CGFloat = 0
        var row = 0
        while y < rect.height {
            var x: CGFloat = (row % 2 == 0) ? 0 : tile
            while x < rect.width {
                NSRect(x: x, y: y, width: tile, height: tile).fill()
                x += tile * 2
            }
            y += tile
            row += 1
        }
    }

    private func isCounter(_ mark: AnnotationMark) -> Bool {
        if case .counter = mark.kind { return true }
        return false
    }

    private var activeCropRect: CGRect? {
        if let start = startPoint, let cur = currentPoint, document.selectedTool == .crop {
            return constrainedCropRect(from: start, to: cur)
        }
        return document.cropDraft
    }

    private func constrainedCropRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        let imageBounds = CGRect(origin: .zero, size: document.image.size)
        var target = end
        // Snap crop edge to image borders within 8 px.
        if abs(target.x) <= 8 { target.x = 0 }
        if abs(target.x - imageBounds.maxX) <= 8 { target.x = imageBounds.maxX }
        if abs(target.y) <= 8 { target.y = 0 }
        if abs(target.y - imageBounds.maxY) <= 8 { target.y = imageBounds.maxY }

        if let ratio = document.cropAspectLock.ratio {
            let dx = target.x - start.x
            let dy = target.y - start.y
            let signX: CGFloat = dx >= 0 ? 1 : -1
            let signY: CGFloat = dy >= 0 ? 1 : -1
            let w = abs(dx), h = abs(dy)
            let finalW = w / max(1, h) >= ratio ? w : h * ratio
            let finalH = finalW / ratio
            let clampedEnd = CGPoint(x: start.x + signX * finalW, y: start.y + signY * finalH)
            return CGRect(x: min(start.x, clampedEnd.x), y: min(start.y, clampedEnd.y),
                          width: abs(clampedEnd.x - start.x), height: abs(clampedEnd.y - start.y)).intersection(imageBounds)
        }
        return CGRect(x: min(start.x, target.x), y: min(start.y, target.y),
                      width: abs(target.x - start.x), height: abs(target.y - start.y)).intersection(imageBounds)
    }

    private func handles(for mark: AnnotationMark) -> [CGPoint] {
        switch mark.kind {
        case .arrow, .line: return [mark.start, mark.midpoint, mark.end]
        case .polyline: return mark.points
        case .pencil: return []
        case .counter: return [mark.start]
        default: break
        }
        let r = mark.bounds
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let drafting = !document.polylineDraft.isEmpty
        if drafting { placingVertex = false }
        if event.keyCode == 51 || event.keyCode == 117 {
            if drafting { document.removeLastPolylinePoint() } else { document.deleteSelected() }
        } else if event.keyCode == 53 {
            if drafting { document.cancelPolyline() }
            else if document.selectedTool == .crop && document.cropDraft != nil { document.cropDraft = nil }
            else if document.selectedID != nil { document.select(nil) }
            else { document.onKeyCommand?(.escape) }
        } else if event.keyCode == 36 || event.keyCode == 76 {
            if drafting { document.finishPolyline() }
            else if document.selectedTool == .crop, document.cropDraft != nil { document.applyCrop() }
        } else if let tool = tool(for: event) {
            document.selectedTool = tool
        } else {
            super.keyDown(with: event)
        }
        needsDisplay = true
    }

    private func tool(for event: NSEvent) -> AnnotationTool? {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let key = event.charactersIgnoringModifiers?.uppercased(), !key.isEmpty else { return nil }
        return AnnotationTool.allCases.first { $0.shortcutKey == key }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard event.type == .keyDown, event.window === window, modifiers.contains(.command),
              !modifiers.contains(.control), !modifiers.contains(.option),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let shift = modifiers.contains(.shift)
        switch key {
        case "s":
            document.onKeyCommand?(shift ? .saveAs : .save)
        case "c" where !shift && window?.firstResponder === self:
            document.onKeyCommand?(.copy)
        case "v" where !shift && window?.firstResponder === self:
            if let img = NSImage(pasteboard: .general) {
                _ = document.addImageLayer(img)
                needsDisplay = true
            } else {
                return super.performKeyEquivalent(with: event)
            }
        case "=", "+":
            document.zoomIn()
        case "-" where !shift:
            document.zoomOut()
        case "0" where !shift:
            document.zoomToActualSize()
        case "1" where !shift:
            document.zoomToFit()
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        if textField != nil {
            commitTextEdit()
            return
        }
        window?.makeFirstResponder(self)
        let point = modelPoint(for: event)
        if document.selectedTool == .select {
            if event.clickCount > 1,
               let mark = document.annotations.reversed().first(where: { $0.contains(point, tolerance: 7 / displayScale) }),
               case .text = mark.kind {
                document.select(mark.id)
                beginTextEdit(at: mark.start, editing: mark)
                return
            }
            if let selected = document.selectedMark {
                let distances = handles(for: selected).map { hypot($0.x - point.x, $0.y - point.y) }
                activeHandle = distances.indices.filter { distances[$0] < 10 / displayScale }.min { distances[$0] < distances[$1] }
            }
            if activeHandle == nil {
                document.select(document.annotations.reversed().first { $0.contains(point, tolerance: 7 / displayScale) }?.id)
            }
            originalMark = document.selectedMark
            if originalMark != nil { document.beginEdit(); startPoint = point }
            needsDisplay = true
            return
        }
        document.select(nil)
        if document.selectedTool == .polyline {
            if event.clickCount > 1 { document.finishPolyline() }
            else { document.addPolylinePoint(point); placingVertex = true }
            currentPoint = point; needsDisplay = true
            return
        }
        if document.selectedTool == .text {
            beginTextEdit(at: point, editing: nil)
            return
        }
        if document.selectedTool == .counter {
            document.addCounter(at: point)
            needsDisplay = true
            return
        }
        if document.selectedTool == .pencil {
            pencilPoints = [point]
            startPoint = point
            currentPoint = point
            needsDisplay = true
            return
        }
        startPoint = point; currentPoint = point; needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if placingVertex { currentPoint = modelPoint(for: event); needsDisplay = true; return }
        guard let startPoint else { return }
        let point = modelPoint(for: event)
        if document.selectedTool == .pencil && originalMark == nil {
            if let last = pencilPoints.last, hypot(point.x - last.x, point.y - last.y) >= 3 {
                pencilPoints.append(point)
            }
            currentPoint = point
            needsDisplay = true
            return
        }
        if var mark = originalMark {
            if let handle = activeHandle {
                switch mark.kind {
                case .arrow:
                    switch handle {
                    case 0: mark.start = point
                    case 1: mark.bend = point
                    default: mark.end = point
                    }
                case .line:
                    if handle == 1 { mark.bend = mark.lineBend(for: point, tolerance: 8 / displayScale) }
                    else { mark.moveLineEnd(handle, to: point) }
                case .polyline:
                    mark.points[handle] = point
                case .counter:
                    mark.start = point; mark.end = point
                default:
                    let corners = handles(for: mark)
                    guard corners.count == 4 else { break }
                    let anchor = corners[(handle + 2) % 4]
                    if case .text = mark.kind {
                        let oldDistance = hypot(corners[handle].x - anchor.x, corners[handle].y - anchor.y)
                        let ratio = hypot(point.x - anchor.x, point.y - anchor.y) / max(1, oldDistance)
                        mark.style.fontSize = min(144, max(12, mark.style.fontSize * ratio))
                        let size = mark.bounds.size
                        mark.start = CGPoint(x: (handle == 0 || handle == 3) ? anchor.x - size.width : anchor.x,
                                             y: handle < 2 ? anchor.y - size.height : anchor.y)
                    } else {
                        mark.start = anchor; mark.end = point
                    }
                }
            } else {
                mark.offset(dx: point.x - startPoint.x, dy: point.y - startPoint.y)
            }
            document.replace(mark)
        } else {
            currentPoint = point
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if placingVertex {
            placingVertex = false
            document.addPolylinePoint(modelPoint(for: event))
            needsDisplay = true
            return
        }
        guard let startPoint else { return }
        if document.selectedTool == .pencil && originalMark == nil {
            let end = modelPoint(for: event)
            if let last = pencilPoints.last, hypot(end.x - last.x, end.y - last.y) >= 2 {
                pencilPoints.append(end)
            }
            if pencilPoints.count >= 2 {
                let mark = AnnotationMark.pencil(pencilPoints, style: document.style)
                document.checkpoint()
                document.annotations.append(mark)
                document.statusMessage = "Stroke drawn. Keep drawing or press V to select."
            }
            pencilPoints = []
            self.startPoint = nil; currentPoint = nil
            needsDisplay = true
            return
        }
        if document.selectedTool == .crop && originalMark == nil {
            let end = modelPoint(for: event)
            let rect = constrainedCropRect(from: startPoint, to: end)
            if rect.width >= 8 && rect.height >= 8 {
                document.cropDraft = rect
                document.statusMessage = "Crop \(Int(rect.width)) × \(Int(rect.height)). Press Return or click Apply Crop."
            }
            self.startPoint = nil; currentPoint = nil
            needsDisplay = true
            return
        }
        if originalMark != nil {
            mouseDragged(with: event)
            document.endEdit()
            document.select(document.selectedID)
        } else {
            let end = modelPoint(for: event)
            if hypot(end.x - startPoint.x, end.y - startPoint.y) > 4 {
                if document.selectedTool == .highlight {
                    let (s, e) = document.smartHighlightRect(from: startPoint, to: end, enabled: smartHighlighterEnabled)
                    document.add(document.makeMark(from: s, to: e))
                } else {
                    document.add(document.makeMark(from: startPoint, to: end))
                }
            }
        }
        self.startPoint = nil; currentPoint = nil; originalMark = nil; activeHandle = nil
        needsDisplay = true
    }

    private var previewMark: AnnotationMark? {
        if document.selectedTool == .polyline, !document.polylineDraft.isEmpty {
            return .polyline(document.polylineDraft + (currentPoint.map { [$0] } ?? []), style: document.style)
        }
        if document.selectedTool == .pencil, pencilPoints.count >= 2 {
            return .pencil(pencilPoints, style: document.style)
        }
        if document.selectedTool == .crop { return nil }
        guard originalMark == nil, let startPoint, let currentPoint else { return nil }
        if document.selectedTool == .highlight {
            let (s, e) = document.smartHighlightRect(from: startPoint, to: currentPoint, enabled: smartHighlighterEnabled)
            return document.makeMark(from: s, to: e)
        }
        return document.makeMark(from: startPoint, to: currentPoint)
    }

    private func modelPoint(for event: NSEvent) -> CGPoint {
        modelPoint(fromWindowLocation: event.locationInWindow)
    }

    private func modelPoint(fromWindowLocation location: CGPoint) -> CGPoint {
        let local = convert(location, from: nil)
        let fullResolution = CGPoint(x: local.x / displayScale, y: local.y / displayScale)
        let relative = CGPoint(
            x: fullResolution.x - document.imageOrigin.x,
            y: fullResolution.y - document.imageOrigin.y
        )
        let margin = max(document.canvasPadding, document.backgroundConfig.enabled ? document.backgroundConfig.padding : 0)
        return CGPoint(
            x: min(max(relative.x, -margin), document.image.size.width + margin),
            y: min(max(relative.y, -margin), document.image.size.height + margin)
        )
    }

    private func observeDocument() {
        document.commitPendingEdits = { [weak self] in self?.commitTextEdit() }
        observation = document.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.needsDisplay = true
                self.styleTextField()
                self.window?.invalidateCursorRects(for: self)
            }
        }
        needsDisplay = true
    }

    // MARK: Typing a label in place

    var isEditingText: Bool { textField != nil }

    func beginTextEdit(at point: CGPoint, editing mark: AnnotationMark?) {
        commitTextEdit()
        let field = NSTextField(string: "")
        if let mark, case .text(let text) = mark.kind {
            field.stringValue = text
            editingMarkID = mark.id
            document.hiddenMarkID = mark.id
        }
        field.isBordered = false
        field.isBezeled = false
        field.focusRingType = .none
        field.drawsBackground = true
        field.backgroundColor = NSColor.white.withAlphaComponent(0.85)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.setAccessibilityLabel("Label text")
        field.wantsLayer = true
        field.layer?.borderColor = NSColor.controlAccentColor.cgColor
        field.layer?.borderWidth = 1
        textOrigin = point
        textField = field
        addSubview(field)
        styleTextField()
        window?.makeFirstResponder(field)
        document.statusMessage = "Type the label. Return finishes, Escape cancels."
    }

    func setEditingText(_ text: String) {
        textField?.stringValue = text
        layoutTextField()
    }

    func commitTextEdit() {
        guard let field = textField, !finishingTextEdit else { return }
        let text = field.stringValue
        let id = editingMarkID
        endTextEdit()
        if let id {
            document.setText(text, for: id)
            if document.annotations.contains(where: { $0.id == id }) { document.select(id) }
        } else if !document.addText(text, at: textOrigin) {
            document.statusMessage = document.hint(for: document.selectedTool)
        }
        needsDisplay = true
    }

    func cancelTextEdit() {
        guard textField != nil, !finishingTextEdit else { return }
        endTextEdit()
        document.statusMessage = document.hint(for: document.selectedTool)
        needsDisplay = true
    }

    private func endTextEdit() {
        finishingTextEdit = true
        defer { finishingTextEdit = false }
        let field = textField
        textField = nil
        editingMarkID = nil
        if document.hiddenMarkID != nil { document.hiddenMarkID = nil }
        field?.delegate = nil
        if let field, window?.firstResponder === field.currentEditor() || window?.firstResponder === field {
            window?.makeFirstResponder(self)
        }
        field?.removeFromSuperview()
    }

    private func styleTextField() {
        guard let field = textField else { return }
        let style = editingMarkID.flatMap { id in document.annotations.first { $0.id == id }?.style }
            ?? document.style(for: .text)
        field.font = NSFont.systemFont(ofSize: max(6, style.fontSize * displayScale), weight: style.bold ? .bold : .regular)
        field.textColor = style.color.nsColor
        layoutTextField()
    }

    private func layoutTextField() {
        guard let field = textField else { return }
        let fitting = field.cell?.cellSize ?? field.fittingSize
        let origin = CGPoint(x: (textOrigin.x + document.imageOrigin.x) * displayScale - 2,
                             y: (textOrigin.y + document.imageOrigin.y) * displayScale - 1)
        let width = min(max(fitting.width + 16, 140), max(140, bounds.maxX - origin.x))
        field.frame = CGRect(x: origin.x, y: origin.y, width: width, height: fitting.height)
    }

    func controlTextDidChange(_ notification: Notification) { layoutTextField() }
    func controlTextDidEndEditing(_ notification: Notification) { commitTextEdit() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { commitTextEdit(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { cancelTextEdit(); return true }
        return false
    }
}

struct AnnotationCanvasView: NSViewRepresentable {
    @ObservedObject var document: AnnotationDocument
    let displayScale: CGFloat
    var smartHighlighterEnabled: Bool = true

    func makeNSView(context: Context) -> AnnotationCanvasNSView {
        let view = AnnotationCanvasNSView(document: document, displayScale: displayScale)
        view.smartHighlighterEnabled = smartHighlighterEnabled
        return view
    }

    func updateNSView(_ nsView: AnnotationCanvasNSView, context: Context) {
        nsView.document = document
        nsView.displayScale = displayScale
        nsView.smartHighlighterEnabled = smartHighlighterEnabled
        nsView.needsDisplay = true
    }
}
