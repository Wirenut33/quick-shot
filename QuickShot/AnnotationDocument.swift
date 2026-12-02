//
//  AnnotationDocument.swift
//  QuickShot
//

import AppKit
import Combine
import CoreImage

enum AnnotationTool: String, CaseIterable, Identifiable, Codable {
    case select = "Select"
    case crop = "Crop"
    case rectangle = "Rectangle"
    case filledRectangle = "Filled Rectangle"
    case ellipse = "Ellipse"
    case arrow = "Arrow"
    case line = "Line"
    case polyline = "Polyline"
    case pencil = "Pencil"
    case highlight = "Highlight"
    case spotlight = "Spotlight"
    case counter = "Counter"
    case text = "Text"
    case blur = "Blur"
    case pixelate = "Pixelate"
    case redact = "Redact"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .crop: return "crop"
        case .rectangle: return "rectangle"
        case .filledRectangle: return "rectangle.fill"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .polyline: return "point.3.connected.trianglepath.dotted"
        case .pencil: return "pencil.tip"
        case .highlight: return "highlighter"
        case .spotlight: return "flashlight.on.fill"
        case .counter: return "1.circle.fill"
        case .text: return "textformat"
        case .blur: return "drop.halffull"
        case .pixelate: return "square.grid.3x3"
        case .redact: return "eye.slash"
        }
    }

    /// Unique single-key shortcut pressed while canvas has focus.
    var shortcutKey: String {
        switch self {
        case .select: return "V"
        case .crop: return "C"
        case .rectangle: return "R"
        case .filledRectangle: return "F"
        case .ellipse: return "O"
        case .arrow: return "A"
        case .line: return "L"
        case .polyline: return "P"
        case .pencil: return "D"
        case .highlight: return "H"
        case .spotlight: return "S"
        case .counter: return "N"
        case .text: return "T"
        case .blur: return "U"
        case .pixelate: return "X"
        case .redact: return "B"
        }
    }

    var defaultStyle: AnnotationStyle {
        switch self {
        case .highlight: return AnnotationStyle(color: .yellow)
        case .redact: return AnnotationStyle(color: .black)
        case .blur: return AnnotationStyle(color: .black, blurMode: .smooth, blurRadius: 16)
        case .pixelate: return AnnotationStyle(color: .black, pixelate: true, randomizePixelate: true)
        case .spotlight: return AnnotationStyle(color: .black)
        case .counter: return AnnotationStyle(color: .red, fontSize: 28)
        case .filledRectangle: return AnnotationStyle(color: .red, fillOpacity: 0.9)
        case .pencil: return AnnotationStyle(color: .red, width: 5, smoothFreehand: true)
        default: return AnnotationStyle()
        }
    }
}

/// 4 CleanShot arrow head styles (all support curved bends).
nonisolated enum ArrowStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case open = "Open"
    case filled = "Filled"
    case tapered = "Tapered"
    case doubleHeaded = "Double"

    var id: String { rawValue }
}

/// Smooth Gaussian blur vs. Secure randomized blur.
nonisolated enum BlurMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case smooth = "Smooth"
    case secure = "Secure"

    var id: String { rawValue }
}

/// 7 predefined CleanShot text styles.
nonisolated enum TextStylePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case plain = "Plain"
    case outlined = "Outlined"
    case pill = "Pill"
    case roundedCard = "Card"
    case shadowed = "Shadow"
    case banner = "Banner"
    case monospace = "Code"

    var id: String { rawValue }
}

/// Backwards-compatible alias kept so existing call sites referencing `AnnotationColor` continue working.
typealias AnnotationColor = CodableColor

nonisolated struct AnnotationStyle: Equatable, Codable, Sendable {
    var color: CodableColor = .red
    var width: CGFloat = 6
    var fontSize: CGFloat = 32
    var bold = true
    var dashed = false
    /// Redact only (legacy compatibility): off = solid opaque fill; on = mosaic pixelation.
    var pixelate = false
    /// Pixelate randomization for improved security against naive inversion.
    var randomizePixelate = true
    var arrowStyle: ArrowStyle = .open
    var blurMode: BlurMode = .smooth
    var blurRadius: CGFloat = 16
    var textPreset: TextStylePreset = .outlined
    var fillOpacity: Double = 1.0
    var ellipseFilled = false
    var smoothFreehand = true

    init(
        color: CodableColor = .red,
        width: CGFloat = 6,
        fontSize: CGFloat = 32,
        bold: Bool = true,
        dashed: Bool = false,
        pixelate: Bool = false,
        randomizePixelate: Bool = true,
        arrowStyle: ArrowStyle = .open,
        blurMode: BlurMode = .smooth,
        blurRadius: CGFloat = 16,
        textPreset: TextStylePreset = .outlined,
        fillOpacity: Double = 1.0,
        ellipseFilled: Bool = false,
        smoothFreehand: Bool = true
    ) {
        self.color = color
        self.width = width
        self.fontSize = fontSize
        self.bold = bold
        self.dashed = dashed
        self.pixelate = pixelate
        self.randomizePixelate = randomizePixelate
        self.arrowStyle = arrowStyle
        self.blurMode = blurMode
        self.blurRadius = blurRadius
        self.textPreset = textPreset
        self.fillOpacity = fillOpacity
        self.ellipseFilled = ellipseFilled
        self.smoothFreehand = smoothFreehand
    }

    private enum CodingKeys: String, CodingKey {
        case color, width, fontSize, bold, dashed, pixelate, randomizePixelate
        case arrowStyle, blurMode, blurRadius, textPreset, fillOpacity, ellipseFilled, smoothFreehand
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        color = try c.decodeIfPresent(CodableColor.self, forKey: .color) ?? .red
        width = try c.decodeIfPresent(CGFloat.self, forKey: .width) ?? 6
        fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? 32
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold) ?? true
        dashed = try c.decodeIfPresent(Bool.self, forKey: .dashed) ?? false
        pixelate = try c.decodeIfPresent(Bool.self, forKey: .pixelate) ?? false
        randomizePixelate = try c.decodeIfPresent(Bool.self, forKey: .randomizePixelate) ?? true
        arrowStyle = try c.decodeIfPresent(ArrowStyle.self, forKey: .arrowStyle) ?? .open
        blurMode = try c.decodeIfPresent(BlurMode.self, forKey: .blurMode) ?? .smooth
        blurRadius = try c.decodeIfPresent(CGFloat.self, forKey: .blurRadius) ?? 16
        textPreset = try c.decodeIfPresent(TextStylePreset.self, forKey: .textPreset) ?? .outlined
        fillOpacity = try c.decodeIfPresent(Double.self, forKey: .fillOpacity) ?? 1.0
        ellipseFilled = try c.decodeIfPresent(Bool.self, forKey: .ellipseFilled) ?? false
        smoothFreehand = try c.decodeIfPresent(Bool.self, forKey: .smoothFreehand) ?? true
    }
}

/// Embedded image layer for CleanShot's "Combine multiple images into one" workflow.
nonisolated struct ImageLayerPayload: Equatable, Codable, Sendable {
    var pngData: Data
}

struct AnnotationMark: Equatable, Identifiable, Codable {
    enum Kind: Equatable, Codable {
        case rectangle
        case filledRectangle
        case ellipse
        case arrow
        case line
        case polyline
        case pencil
        case highlight
        case spotlight
        case counter(Int)
        case redact
        case blur
        case pixelate
        case text(String)
        case image(ImageLayerPayload)
    }

    var tool: AnnotationTool {
        switch kind {
        case .rectangle: return .rectangle
        case .filledRectangle: return .filledRectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .line: return .line
        case .polyline: return .polyline
        case .pencil: return .pencil
        case .highlight: return .highlight
        case .spotlight: return .spotlight
        case .counter: return .counter
        case .redact: return .redact
        case .blur: return .blur
        case .pixelate: return .pixelate
        case .text: return .text
        case .image: return .select
        }
    }

    let id: UUID
    var kind: Kind
    var start: CGPoint
    var end: CGPoint
    var style = AnnotationStyle()
    /// Vertices of a polyline or pencil freehand stroke; start and end mirror its first and last points.
    var points: [CGPoint] = [] {
        didSet { if let first = points.first, let last = points.last { start = first; end = last } }
    }
    var bend: CGPoint? = nil

    init(
        id: UUID = UUID(),
        kind: Kind,
        start: CGPoint,
        end: CGPoint,
        style: AnnotationStyle = AnnotationStyle(),
        points: [CGPoint] = [],
        bend: CGPoint? = nil
    ) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.style = style
        self.points = points
        self.bend = bend
        if let first = points.first, let last = points.last {
            self.start = first
            self.end = last
        }
    }

    var midpoint: CGPoint { bend ?? CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) }
    var control: CGPoint {
        CGPoint(x: 2 * midpoint.x - (start.x + end.x) / 2,
                y: 2 * midpoint.y - (start.y + end.y) / 2)
    }
    func point(at t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u*u*start.x + 2*u*t*control.x + t*t*end.x,
                       y: u*u*start.y + 2*u*t*control.y + t*t*end.y)
    }

    var textAttributes: [NSAttributedString.Key: Any] {
        let font: NSFont = style.textPreset == .monospace
            ? NSFont.monospacedSystemFont(ofSize: style.fontSize, weight: style.bold ? .bold : .medium)
            : NSFont.systemFont(ofSize: style.fontSize, weight: style.bold ? .bold : .regular)
        switch style.textPreset {
        case .plain:
            return [.font: font, .foregroundColor: style.color.nsColor]
        case .outlined:
            return [.font: font, .foregroundColor: style.color.nsColor, .strokeColor: NSColor.white, .strokeWidth: -2.5]
        case .pill, .banner:
            let fg: NSColor = (style.color.red * 0.299 + style.color.green * 0.587 + style.color.blue * 0.114) > 0.65 ? .black : .white
            return [.font: font, .foregroundColor: fg]
        case .roundedCard:
            return [.font: font, .foregroundColor: style.color.nsColor]
        case .shadowed:
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            return [.font: font, .foregroundColor: style.color.nsColor, .shadow: shadow]
        case .monospace:
            return [.font: font, .foregroundColor: style.color.nsColor]
        }
    }

    var lineCurves: [[CGPoint]] {
        guard kind == .line, let b = bend else { return [] }
        let dx = end.x-start.x, dy = end.y-start.y, length = max(hypot(dx, dy), 0.001)
        let ux = dx/length, uy = dy/length
        let along = (b.x-start.x)*ux + (b.y-start.y)*uy
        let inLength = min(hypot(b.x-start.x, b.y-start.y)/3, max(0, along))
        let outLength = min(hypot(end.x-b.x, end.y-b.y)/3, max(0, length - along))
        let into = CGPoint(x: b.x-ux*inLength, y: b.y-uy*inLength)
        let out = CGPoint(x: b.x+ux*outLength, y: b.y+uy*outLength)
        return [[start, CGPoint(x: (start.x+into.x)/2, y: (start.y+into.y)/2), into, b],
                [b, out, CGPoint(x: (end.x+out.x)/2, y: (end.y+out.y)/2), end]]
    }

    func lineBend(for p: CGPoint, tolerance: CGFloat) -> CGPoint {
        let dx = end.x-start.x, dy = end.y-start.y, lengthSquared = dx*dx + dy*dy
        guard lengthSquared > 1 else { return p }
        let t = ((p.x-start.x)*dx + (p.y-start.y)*dy) / lengthSquared
        let distance = abs((p.x-start.x)*dy - (p.y-start.y)*dx) / sqrt(lengthSquared)
        guard distance <= tolerance else { return p }
        let along = max(0.05, min(0.95, t))
        return CGPoint(x: start.x + along*dx, y: start.y + along*dy)
    }

    mutating func moveLineEnd(_ index: Int, to p: CGPoint) {
        let oldStart = start, oldEnd = end
        if index == 0 { start = p } else { end = p }
        guard let b = bend else { return }
        let dx = oldEnd.x-oldStart.x, dy = oldEnd.y-oldStart.y, lengthSquared = dx*dx + dy*dy
        guard lengthSquared > 0.001 else { return }
        let ax = b.x-oldStart.x, ay = b.y-oldStart.y
        let along = (ax*dx + ay*dy) / lengthSquared, across = (ax*dy - ay*dx) / lengthSquared
        let nx = end.x-start.x, ny = end.y-start.y
        bend = CGPoint(x: start.x + along*nx + across*ny, y: start.y + along*ny - across*nx)
    }

    static func polyline(_ points: [CGPoint], style: AnnotationStyle) -> AnnotationMark {
        AnnotationMark(kind: .polyline, start: points.first ?? .zero, end: points.last ?? .zero, style: style, points: points)
    }

    static func pencil(_ points: [CGPoint], style: AnnotationStyle) -> AnnotationMark {
        let processed = style.smoothFreehand ? smoothPoints(points) : points
        return AnnotationMark(kind: .pencil, start: processed.first ?? .zero, end: processed.last ?? .zero, style: style, points: processed)
    }

    /// Chaikin corner-cutting smoothing for clean hand-drawn Pencil curves.
    static func smoothPoints(_ raw: [CGPoint], iterations: Int = 2) -> [CGPoint] {
        guard raw.count >= 3 else { return raw }
        var current = raw
        for _ in 0..<iterations {
            guard current.count >= 3 else { break }
            var next: [CGPoint] = [current[0]]
            for i in 0..<(current.count - 1) {
                let p0 = current[i], p1 = current[i + 1]
                next.append(CGPoint(x: 0.75 * p0.x + 0.25 * p1.x, y: 0.75 * p0.y + 0.25 * p1.y))
                next.append(CGPoint(x: 0.25 * p0.x + 0.75 * p1.x, y: 0.25 * p0.y + 0.75 * p1.y))
            }
            next.append(current[current.count - 1])
            current = next
        }
        return current
    }

    var isPath: Bool { kind == .arrow || kind == .line || kind == .polyline || kind == .pencil }

    var pathPoints: [CGPoint] {
        switch kind {
        case .arrow: return (0...48).map { point(at: CGFloat($0)/48) }
        case .polyline, .pencil: return points
        case .line where bend != nil:
            return [start] + lineCurves.flatMap { c in
                (1...24).map { step -> CGPoint in
                    let t = CGFloat(step)/24, u = 1-t
                    return CGPoint(x: u*u*u*c[0].x + 3*u*u*t*c[1].x + 3*u*t*t*c[2].x + t*t*t*c[3].x,
                                   y: u*u*u*c[0].y + 3*u*u*t*c[1].y + 3*u*t*t*c[2].y + t*t*t*c[3].y)
                }
            }
        default: return [start, end]
        }
    }

    var counterDiameter: CGFloat { max(26, style.fontSize * 1.45) }

    var bounds: CGRect {
        switch kind {
        case .text(let text):
            let rawSize = (text as NSString).size(withAttributes: textAttributes)
            switch style.textPreset {
            case .pill, .roundedCard, .banner, .monospace:
                let padX: CGFloat = style.textPreset == .pill ? 16 : 12
                let padY: CGFloat = 8
                return CGRect(x: start.x, y: start.y, width: rawSize.width + padX * 2, height: rawSize.height + padY * 2)
            default:
                return CGRect(origin: start, size: rawSize)
            }
        case .counter:
            let d = counterDiameter
            return CGRect(x: start.x - d / 2, y: start.y - d / 2, width: d, height: d)
        case .polyline, .pencil:
            if let first = points.first {
                return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            }
            return .zero
        default:
            return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        }
    }

    mutating func offset(dx: CGFloat, dy: CGFloat) {
        start.x += dx; start.y += dy
        end.x += dx; end.y += dy
        if let bend { self.bend = CGPoint(x: bend.x + dx, y: bend.y + dy) }
        if !points.isEmpty { points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
    }

    func contains(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .arrow, .line, .polyline, .pencil:
            let path = pathPoints
            return zip(path, path.dropFirst()).contains { a, b in
                let dx = b.x - a.x, dy = b.y - a.y
                let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(dx * dx + dy * dy, 0.001)))
                return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy) <= tolerance + style.width / 2
            }
        case .rectangle:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
                && !bounds.insetBy(dx: tolerance + style.width / 2, dy: tolerance + style.width / 2).contains(p)
        case .ellipse:
            let r = bounds
            guard r.width > 1, r.height > 1 else { return false }
            let rx = r.width / 2, ry = r.height / 2
            let nx = (p.x - r.midX) / rx, ny = (p.y - r.midY) / ry
            let dist = hypot(nx, ny)
            if style.ellipseFilled { return dist <= 1 + tolerance / max(1, min(rx, ry)) }
            let band = (tolerance + style.width / 2) / max(1, min(rx, ry))
            return abs(dist - 1) <= band
        case .counter:
            return hypot(p.x - start.x, p.y - start.y) <= counterDiameter / 2 + tolerance
        case .filledRectangle, .highlight, .spotlight, .redact, .blur, .pixelate, .text, .image:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }
}

enum EditorZoom: Equatable {
    case fit
    case scale(CGFloat)
}

enum EditorKeyCommand { case save, saveAs, copy, escape }

final class AnnotationDocument: ObservableObject {
    @Published private(set) var image: NSImage

    @Published var selectedTool: AnnotationTool = .rectangle {
        didSet {
            guard oldValue != selectedTool else { return }
            if oldValue == .polyline { commitPolyline(selecting: false) }
            if oldValue == .crop { cropDraft = nil }
            if selectedTool != .select {
                selectedID = nil
                style = style(for: selectedTool)
                statusMessage = hint(for: selectedTool)
            }
        }
    }
    @Published private(set) var polylineDraft: [CGPoint] = []
    @Published var cropDraft: CGRect?
    @Published var cropAspectLock: SelectionAspectLock = .free
    @Published var annotations: [AnnotationMark] = []
    @Published var descriptionText = ""
    @Published var zoom: EditorZoom = .fit
    @Published var hiddenMarkID: UUID?
    @Published var backgroundConfig = BackgroundConfig() {
        didSet { recomputeAutoBalanceIfNeeded() }
    }
    @Published var nextCounterValue: Int = 1

    var toolStyles: [AnnotationTool: AnnotationStyle] = [:]
    var onToolStyleChange: ((AnnotationTool, AnnotationStyle) -> Void)?
    var commitPendingEdits: (() -> Void)?
    var onKeyCommand: ((EditorKeyCommand) -> Void)?
    var backingScale: CGFloat = 2
    private(set) var lastDisplayScale: CGFloat = 1
    private var cleanState: SavedState?
    @Published var canvasPadding: CGFloat = 36
    @Published var statusMessage = "Draw a mark, then select it to move, resize, or style it."
    @Published var selectedID: UUID?
    @Published var style = AnnotationStyle()

    private struct Snapshot: Equatable {
        var imagePNG: Data?
        var annotations: [AnnotationMark]
        var nextCounterValue: Int
        var backgroundConfig: BackgroundConfig
        var canvasPadding: CGFloat
    }
    @Published private var undoStack: [Snapshot] = []
    @Published private var redoStack: [Snapshot] = []
    private var editStart: Snapshot?

    /// Cached text line boxes in image coordinates (bottom-left origin) for Smart Highlighter.
    private var cachedTextBoxes: [CGRect]?
    private var cachedAutoBalance: BackgroundRenderer.AutoBalanceResult?
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    var selectedMark: AnnotationMark? { annotations.first { $0.id == selectedID } }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasRedactions: Bool {
        annotations.contains { $0.kind == .redact || $0.kind == .blur || $0.kind == .pixelate }
    }

    init(image: NSImage) {
        self.image = image
        cleanState = currentState
    }

    private func makeSnapshot(includeImage: Bool = false) -> Snapshot {
        Snapshot(
            imagePNG: includeImage ? Self.pngBytes(of: image) : nil,
            annotations: annotations,
            nextCounterValue: nextCounterValue,
            backgroundConfig: backgroundConfig,
            canvasPadding: canvasPadding
        )
    }

    private func restore(_ snapshot: Snapshot) {
        if let data = snapshot.imagePNG, let img = NSImage(data: data) {
            image = img
            cachedTextBoxes = nil
            recomputeAutoBalanceIfNeeded()
        }
        annotations = snapshot.annotations
        nextCounterValue = snapshot.nextCounterValue
        backgroundConfig = snapshot.backgroundConfig
        canvasPadding = snapshot.canvasPadding
    }

    func select(_ id: UUID?) {
        selectedID = id
        if let mark = selectedMark {
            style = mark.style
            switch mark.kind {
            case .arrow: statusMessage = "Drag either end or the middle handle to bend the arrow."
            case .line: statusMessage = "Drag either end to adjust the line; slide or pull the middle dot to curve it."
            case .polyline: statusMessage = "Drag any point to reshape the line."
            case .text: statusMessage = "Drag to move; drag a corner to resize; double-click to edit the text."
            case .counter: statusMessage = "Drag to reposition this step badge."
            case .image: statusMessage = "Drag to move this image layer; drag a corner to resize."
            default: statusMessage = "Drag the mark to move it; drag a corner to resize."
            }
        } else {
            statusMessage = hint(for: selectedTool)
        }
    }

    func hint(for tool: AnnotationTool) -> String {
        switch tool {
        case .crop: return "Drag to choose the crop area, then press Return or click Apply Crop."
        case .text: return "Click where the label belongs, then type. Return finishes."
        case .polyline: return polylineHint
        case .pencil: return "Draw freely. Strokes auto-smooth when Auto-Smooth is on."
        case .highlight: return "Drag over text to highlight; Smart Highlight snaps to text lines."
        case .spotlight: return "Drag over the area to emphasize; everything else dims."
        case .counter: return "Click to stamp step \(nextCounterValue)."
        case .blur: return "Drag over areas to blur (Smooth or Secure)."
        case .pixelate: return "Drag over areas to pixelate with security randomization."
        case .redact: return "Drag over anything that must not be readable."
        case .select: return "Click a mark to select it. Drag an image file here to combine."
        default: return "Draw a mark, then select it to move, resize, or style it."
        }
    }

    func style(for tool: AnnotationTool) -> AnnotationStyle {
        toolStyles[tool] ?? tool.defaultStyle
    }

    private func remember(_ value: AnnotationStyle, for tool: AnnotationTool) {
        guard tool != .select && tool != .crop, toolStyles[tool] != value else { return }
        toolStyles[tool] = value
        onToolStyleChange?(tool, value)
    }

    func checkpoint(includeImage: Bool = false) {
        undoStack.append(makeSnapshot(includeImage: includeImage))
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func beginEdit() { editStart = makeSnapshot() }
    func endEdit() {
        if let before = editStart, before.annotations != annotations {
            undoStack.append(before)
            if undoStack.count > 100 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        editStart = nil
    }

    func replace(_ mark: AnnotationMark) {
        if let i = annotations.firstIndex(where: { $0.id == mark.id }) { annotations[i] = mark }
    }

    func applyStyle(_ value: AnnotationStyle) {
        style = value
        guard var mark = selectedMark else {
            remember(value, for: selectedTool)
            return
        }
        remember(value, for: mark.tool)
        guard mark.style != value else { return }
        checkpoint(); mark.style = value; replace(mark)
    }

    // MARK: - Smart Text Detection for Highlighter

    func smartHighlightRect(from start: CGPoint, to end: CGPoint, enabled: Bool) -> (CGPoint, CGPoint) {
        guard enabled else { return (start, end) }
        if cachedTextBoxes == nil, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            cachedTextBoxes = (try? TextRecognizer.detectTextBoxes(cg)) ?? []
        }
        guard let boxes = cachedTextBoxes, !boxes.isEmpty else { return (start, end) }
        let raw = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: max(1, abs(end.x - start.x)), height: max(1, abs(end.y - start.y)))
        let hits = boxes.filter { $0.intersects(raw) }
        guard !hits.isEmpty else { return (start, end) }
        // Snap Y height to union of intersected text lines while honoring the user's horizontal drag span.
        let minY = hits.map(\.minY).min()!
        let maxY = hits.map(\.maxY).max()!
        let padY: CGFloat = 2
        return (CGPoint(x: raw.minX, y: minY - padY), CGPoint(x: raw.maxX, y: maxY + padY))
    }

    // MARK: - Image Transforms (Crop, Resize, Rotate, Flip, Combine Images)

    func applyCrop() {
        guard let rect = cropDraft?.standardized else { return }
        let clamped = rect.intersection(CGRect(origin: .zero, size: image.size))
        guard clamped.width >= 4, clamped.height >= 4,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            cropDraft = nil
            return
        }
        checkpoint(includeImage: true)
        let scaleX = CGFloat(cg.width) / max(1, image.size.width)
        let scaleY = CGFloat(cg.height) / max(1, image.size.height)
        // Marks & cropDraft use bottom-left origin; CGImage.cropping uses top-left origin.
        let pixelCrop = CGRect(
            x: (clamped.minX * scaleX).rounded(),
            y: ((image.size.height - clamped.maxY) * scaleY).rounded(),
            width: max(1, (clamped.width * scaleX).rounded()),
            height: max(1, (clamped.height * scaleY).rounded())
        ).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let cropped = cg.cropping(to: pixelCrop) else { return }
        image = Self.makeNSImage(from: cropped)
        for idx in annotations.indices {
            annotations[idx].offset(dx: -clamped.minX, dy: -clamped.minY)
        }
        cropDraft = nil
        selectedTool = .select
        cachedTextBoxes = nil
        recomputeAutoBalanceIfNeeded()
        statusMessage = "Cropped to \(cropped.width) × \(cropped.height)."
    }

    func rotate(clockwise: Bool) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        checkpoint(includeImage: true)
        let oldW = CGFloat(cg.width), oldH = CGFloat(cg.height)
        let newW = Int(oldH), newH = Int(oldW)
        guard let ctx = CGContext(
            data: nil, width: newW, height: newH, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        if clockwise {
            ctx.translateBy(x: 0, y: CGFloat(newH))
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: CGFloat(newW), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: oldW, height: oldH))
        guard let rotated = ctx.makeImage() else { return }

        func transform(_ p: CGPoint) -> CGPoint {
            clockwise ? CGPoint(x: p.y, y: oldW - p.x) : CGPoint(x: oldH - p.y, y: p.x)
        }
        image = Self.makeNSImage(from: rotated)
        for i in annotations.indices {
            annotations[i].start = transform(annotations[i].start)
            annotations[i].end = transform(annotations[i].end)
            if let b = annotations[i].bend { annotations[i].bend = transform(b) }
            if !annotations[i].points.isEmpty { annotations[i].points = annotations[i].points.map(transform) }
        }
        cachedTextBoxes = nil
        recomputeAutoBalanceIfNeeded()
        statusMessage = clockwise ? "Rotated 90° right." : "Rotated 90° left."
    }

    func flip(horizontal: Bool) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        checkpoint(includeImage: true)
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        guard let ctx = CGContext(
            data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        if horizontal {
            ctx.translateBy(x: w, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        } else {
            ctx.translateBy(x: 0, y: h)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flipped = ctx.makeImage() else { return }

        func transform(_ p: CGPoint) -> CGPoint {
            horizontal ? CGPoint(x: w - p.x, y: p.y) : CGPoint(x: p.x, y: h - p.y)
        }
        image = Self.makeNSImage(from: flipped)
        for i in annotations.indices {
            annotations[i].start = transform(annotations[i].start)
            annotations[i].end = transform(annotations[i].end)
            if let b = annotations[i].bend { annotations[i].bend = transform(b) }
            if !annotations[i].points.isEmpty { annotations[i].points = annotations[i].points.map(transform) }
        }
        cachedTextBoxes = nil
        recomputeAutoBalanceIfNeeded()
        statusMessage = horizontal ? "Flipped horizontally." : "Flipped vertically."
    }

    func resizeImage(to newSize: CGSize) {
        let targetW = max(16, Int(newSize.width.rounded()))
        let targetH = max(16, Int(newSize.height.rounded()))
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let oldW = max(1, image.size.width), oldH = max(1, image.size.height)
        checkpoint(includeImage: true)
        guard let ctx = CGContext(
            data: nil, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let resized = ctx.makeImage() else { return }
        let sx = CGFloat(targetW) / oldW, sy = CGFloat(targetH) / oldH
        func scalePt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * sx, y: p.y * sy) }
        image = Self.makeNSImage(from: resized)
        for i in annotations.indices {
            annotations[i].start = scalePt(annotations[i].start)
            annotations[i].end = scalePt(annotations[i].end)
            if let b = annotations[i].bend { annotations[i].bend = scalePt(b) }
            if !annotations[i].points.isEmpty { annotations[i].points = annotations[i].points.map(scalePt) }
        }
        cachedTextBoxes = nil
        recomputeAutoBalanceIfNeeded()
        statusMessage = "Resized to \(targetW) × \(targetH)."
    }

    /// Combines another screenshot/image onto the canvas as a movable, resizable layer.
    @discardableResult
    func addImageLayer(_ layerImage: NSImage, at center: CGPoint? = nil) -> Bool {
        guard let png = Self.pngBytes(of: layerImage) else { return false }
        let maxW = max(200, image.size.width * 0.65)
        let maxH = max(200, image.size.height * 0.65)
        let scale = min(1, maxW / max(1, layerImage.size.width), maxH / max(1, layerImage.size.height))
        let w = (layerImage.size.width * scale).rounded()
        let h = (layerImage.size.height * scale).rounded()
        let c = center ?? CGPoint(x: image.size.width / 2, y: image.size.height / 2)
        let start = CGPoint(x: c.x - w / 2, y: c.y - h / 2)
        let end = CGPoint(x: start.x + w, y: start.y + h)
        add(AnnotationMark(kind: .image(ImageLayerPayload(pngData: png)), start: start, end: end, style: AnnotationStyle()))
        statusMessage = "Combined image added. Drag to position or resize corners."
        return true
    }

    // MARK: - Marks

    @discardableResult
    func addText(_ text: String, at point: CGPoint) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        add(AnnotationMark(kind: .text(text), start: point, end: point, style: style(for: .text)))
        return true
    }

    func setText(_ text: String, for id: UUID) {
        guard var mark = annotations.first(where: { $0.id == id }), case .text = mark.kind,
              mark.kind != .text(text) else { return }
        checkpoint()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            annotations.removeAll { $0.id == id }
            if selectedID == id { select(nil) }
        } else {
            mark.kind = .text(text)
            replace(mark)
        }
    }

    func addCounter(at point: CGPoint) {
        let number = nextCounterValue
        checkpoint()
        let mark = AnnotationMark(kind: .counter(number), start: point, end: point, style: style(for: .counter))
        annotations.append(mark)
        nextCounterValue = number + 1
        select(mark.id)
        statusMessage = "Placed step \(number). Click again for \(nextCounterValue)."
    }

    func deleteSelected() {
        guard selectedMark != nil else { return }
        checkpoint(); annotations.removeAll { $0.id == selectedID }; selectedID = nil
    }

    func makeMark(from start: CGPoint, to end: CGPoint) -> AnnotationMark {
        let kind: AnnotationMark.Kind
        switch selectedTool {
        case .filledRectangle: kind = .filledRectangle
        case .ellipse: kind = .ellipse
        case .arrow: kind = .arrow
        case .line: kind = .line
        case .highlight: kind = .highlight
        case .spotlight: kind = .spotlight
        case .blur: kind = .blur
        case .pixelate: kind = .pixelate
        case .redact: kind = .redact
        default: kind = .rectangle
        }
        return AnnotationMark(kind: kind, start: start, end: end, style: style)
    }

    let polylineHint = "Click to add points; double-click or press Return to finish, Escape to cancel."
    func addPolylinePoint(_ point: CGPoint) {
        if let last = polylineDraft.last, hypot(point.x - last.x, point.y - last.y) <= 4 { return }
        polylineDraft.append(point)
        statusMessage = polylineDraft.count == 1 ? polylineHint : "\(polylineDraft.count) points. Double-click or press Return to finish."
    }
    func removeLastPolylinePoint() {
        guard !polylineDraft.isEmpty else { return }
        polylineDraft.removeLast()
        statusMessage = polylineHint
    }
    @discardableResult
    func finishPolyline() -> Bool { commitPolyline(selecting: true) }
    func cancelPolyline() {
        guard !polylineDraft.isEmpty else { return }
        polylineDraft = []
        statusMessage = "Line canceled."
    }
    @discardableResult
    private func commitPolyline(selecting: Bool) -> Bool {
        let points = polylineDraft
        guard !points.isEmpty else { return false }
        polylineDraft = []
        guard points.count >= 2 else {
            statusMessage = "A line needs at least two points."
            return false
        }
        let mark = AnnotationMark.polyline(points, style: style)
        if selecting { add(mark) } else { checkpoint(); annotations.append(mark) }
        return true
    }

    // MARK: Unsaved work

    private struct SavedState: Equatable {
        var annotations: [AnnotationMark]
        var descriptionText: String
        var canvasPadding: CGFloat
        var backgroundConfig: BackgroundConfig
        var imageSize: NSSize
    }

    private var currentState: SavedState {
        SavedState(
            annotations: annotations,
            descriptionText: descriptionText,
            canvasPadding: canvasPadding,
            backgroundConfig: backgroundConfig,
            imageSize: image.size
        )
    }

    var hasUnsavedChanges: Bool { cleanState != currentState || !polylineDraft.isEmpty || !undoStack.isEmpty && cleanState != currentState }

    func markClean() { cleanState = currentState }

    // MARK: Background Tool & Layout

    private func recomputeAutoBalanceIfNeeded() {
        if backgroundConfig.enabled && backgroundConfig.autoBalance,
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            cachedAutoBalance = BackgroundRenderer.computeAutoBalance(for: cg)
        } else {
            cachedAutoBalance = nil
        }
    }

    private var activeBackgroundLayout: (canvasSize: CGSize, contentFrame: CGRect, cardFrame: CGRect)? {
        guard backgroundConfig.enabled else { return nil }
        return BackgroundRenderer.layout(contentSize: image.size, config: backgroundConfig, autoBalance: cachedAutoBalance)
    }

    // MARK: Zoom

    static let zoomSteps: [CGFloat] = [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4]

    func displayScale(fitting available: CGSize) -> CGFloat {
        let scale: CGFloat
        switch zoom {
        case .fit:
            guard available.width > 0, available.height > 0 else { return displayScale }
            scale = max(0.02, min(1, available.width / canvasSize.width, available.height / canvasSize.height))
        case .scale(let value):
            scale = value
        }
        lastDisplayScale = scale
        return scale
    }

    var zoomPercent: Int { Int((lastDisplayScale * backingScale * 100).rounded()) }
    func zoomIn() { step(by: 1) }
    func zoomOut() { step(by: -1) }
    func zoomToFit() { zoom = .fit }
    func zoomToActualSize() { zoom = .scale(1 / max(backingScale, 1)) }

    private func step(by direction: Int) {
        let current = lastDisplayScale * backingScale
        let next = direction > 0
            ? Self.zoomSteps.first { $0 > current + 0.005 }
            : Self.zoomSteps.last { $0 < current - 0.005 }
        guard let next else { return }
        zoom = .scale(next / max(backingScale, 1))
    }

    var descriptionHeight: CGFloat {
        descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 116
    }

    var canvasSize: NSSize {
        if let layout = activeBackgroundLayout {
            return NSSize(width: layout.canvasSize.width, height: layout.canvasSize.height + descriptionHeight)
        }
        return NSSize(
            width: image.size.width + (canvasPadding * 2),
            height: image.size.height + (canvasPadding * 2) + descriptionHeight
        )
    }

    var imageOrigin: CGPoint {
        if let layout = activeBackgroundLayout {
            return layout.contentFrame.origin
        }
        return CGPoint(x: canvasPadding, y: canvasPadding)
    }

    var displayScale: CGFloat {
        min(1, 1_080 / canvasSize.width, 620 / canvasSize.height)
    }

    func add(_ mark: AnnotationMark) {
        checkpoint()
        annotations.append(mark)
        selectedTool = .select
        select(mark.id)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(makeSnapshot(includeImage: previous.imagePNG != nil))
        restore(previous)
        select(nil)
        statusMessage = "Undone."
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(makeSnapshot(includeImage: next.imagePNG != nil))
        restore(next)
        select(nil)
        statusMessage = "Redone."
    }

    func clear() {
        guard !annotations.isEmpty else { return }
        checkpoint(); annotations.removeAll(); nextCounterValue = 1; select(nil)
        statusMessage = "Annotations cleared. Undo to restore them."
    }

    func expandCanvas() {
        canvasPadding = min(canvasPadding + 72, 360)
        statusMessage = "Canvas expanded."
    }

    // MARK: - Project Serialization (`.quickshot`)

    func makeProjectData() -> Data? {
        commitPendingEdits?()
        commitPolyline(selecting: false)
        guard let basePNG = Self.pngBytes(of: image) else { return nil }
        let project = QuickShotProject(
            version: 1,
            baseImagePNG: basePNG,
            annotations: annotations,
            descriptionText: descriptionText,
            canvasPadding: canvasPadding,
            backgroundConfig: backgroundConfig,
            nextCounterValue: nextCounterValue
        )
        return try? JSONEncoder().encode(project)
    }

    static func fromProjectData(_ data: Data) -> AnnotationDocument? {
        guard let project = try? JSONDecoder().decode(QuickShotProject.self, from: data),
              let baseImage = NSImage(data: project.baseImagePNG) else { return nil }
        let doc = AnnotationDocument(image: baseImage)
        doc.annotations = project.annotations
        doc.descriptionText = project.descriptionText
        doc.canvasPadding = project.canvasPadding
        doc.backgroundConfig = project.backgroundConfig
        doc.nextCounterValue = max(1, project.nextCounterValue)
        doc.markClean()
        return doc
    }

    // MARK: - Drawing

    func draw(in context: NSGraphicsContext, preview: AnnotationMark? = nil) {
        let size = canvasSize
        let cg = context.cgContext

        if let layout = activeBackgroundLayout {
            let bgRect = CGRect(x: 0, y: 0, width: layout.canvasSize.width, height: layout.canvasSize.height)
            BackgroundRenderer.drawFill(backgroundConfig.fill, in: cg, rect: bgRect)

            // Draw card shadow + rounded container + Auto Balance edge fill if needed.
            cg.saveGState()
            if backgroundConfig.shadowRadius > 0 && backgroundConfig.shadowOpacity > 0 {
                cg.setShadow(
                    offset: CGSize(width: 0, height: -backgroundConfig.shadowRadius * 0.35),
                    blur: backgroundConfig.shadowRadius,
                    color: NSColor.black.withAlphaComponent(backgroundConfig.shadowOpacity).cgColor
                )
            }
            let cardPath = CGPath(
                roundedRect: layout.cardFrame,
                cornerWidth: backgroundConfig.cornerRadius,
                cornerHeight: backgroundConfig.cornerRadius,
                transform: nil
            )
            let cardColor = cachedAutoBalance?.edgeColor?.cgColor ?? NSColor.white.cgColor
            cg.setFillColor(cardColor)
            cg.addPath(cardPath)
            cg.fillPath()
            cg.restoreGState()

            // Clip screenshot to rounded card corners.
            cg.saveGState()
            cg.addPath(cardPath)
            cg.clip()
            image.draw(
                in: layout.contentFrame,
                from: NSRect(origin: .zero, size: image.size),
                operation: .sourceOver,
                fraction: 1
            )
            cg.restoreGState()
        } else {
            NSColor.white.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
            image.draw(
                in: NSRect(origin: imageOrigin, size: image.size),
                from: NSRect(origin: .zero, size: image.size),
                operation: .sourceOver,
                fraction: 1
            )
        }

        // Combined image layers & non-spotlight marks.
        let allMarks = annotations.filter { $0.id != hiddenMarkID } + (preview.map { [$0] } ?? [])
        let spotlights = allMarks.filter { $0.kind == .spotlight }
        for mark in allMarks where mark.kind != .spotlight {
            draw(mark)
        }
        if !spotlights.isEmpty {
            drawSpotlights(spotlights)
        }

        drawDescriptionIfNeeded()
    }

    func renderedImage() -> NSImage? {
        commitPendingEdits?()
        commitPolyline(selecting: false)
        let size = canvasSize
        guard size.width > 0, size.height > 0,
              let representation = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width.rounded(.up)),
                pixelsHigh: Int(size.height.rounded(.up)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              ),
              let graphicsContext = NSGraphicsContext(bitmapImageRep: representation) else {
            return nil
        }

        representation.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        draw(in: graphicsContext)
        graphicsContext.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        let result = NSImage(size: size)
        result.addRepresentation(representation)
        return result
    }

    func pngData() -> Data? {
        guard let image = renderedImage() else { return nil }
        return Self.pngBytes(of: image)
    }

    func imageData(format: ImageExportFormat, jpegQuality: Double = 0.9) -> Data? {
        guard let image = renderedImage() else { return nil }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        switch format {
        case .png: return bitmap.representation(using: .png, properties: [:])
        case .jpeg: return bitmap.representation(using: .jpeg, properties: [.compressionFactor: NSNumber(value: jpegQuality)])
        case .tiff: return bitmap.representation(using: .tiff, properties: [:])
        }
    }

    @discardableResult
    func copyToClipboard() -> Bool {
        guard let renderedImage = renderedImage(), let pngData = Self.pngBytes(of: renderedImage) else {
            statusMessage = "QuickShot could not render the annotated screenshot."
            return false
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let wroteImage = pasteboard.writeObjects([renderedImage])
        pasteboard.setData(pngData, forType: .png)
        statusMessage = wroteImage ? "Annotated screenshot copied. Paste it anywhere." : "Copy failed."
        if wroteImage { markClean() }
        return wroteImage
    }

    @discardableResult
    func save(to url: URL, copyPath: Bool, overwrite: Bool = true, format: ImageExportFormat = .png, jpegQuality: Double = 0.9) -> Bool {
        guard let data = imageData(format: format, jpegQuality: jpegQuality) else {
            statusMessage = "QuickShot could not render the annotated screenshot."
            return false
        }

        do {
            try data.write(to: url, options: overwrite ? .atomic : .withoutOverwriting)
            markClean()
            if copyPath {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
                statusMessage = "Saved and copied the file path."
            } else {
                statusMessage = "Saved \(url.lastPathComponent)."
            }
            return true
        } catch {
            statusMessage = "Save failed: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Mark Rendering

    private func translated(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + imageOrigin.x, y: point.y + imageOrigin.y)
    }

    private func drawSpotlights(_ marks: [AnnotationMark]) {
        let imageRect = NSRect(origin: imageOrigin, size: image.size)
        let path = NSBezierPath(rect: imageRect)
        for mark in marks {
            let r = mark.bounds.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)
            path.append(NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6))
        }
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill()
        path.fill()
    }

    private func draw(_ annotation: AnnotationMark) {
        let start = translated(annotation.start)
        let end = translated(annotation.end)
        let color = annotation.style.color.nsColor

        switch annotation.kind {
        case .rectangle, .highlight, .filledRectangle:
            let rect = NSRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            path.lineWidth = annotation.style.width
            if annotation.kind == .highlight {
                color.withAlphaComponent(0.32).setFill()
                path.fill()
            } else if annotation.kind == .filledRectangle {
                color.withAlphaComponent(annotation.style.fillOpacity).setFill()
                path.fill()
            } else {
                color.setStroke()
                if annotation.style.dashed { path.setLineDash([12, 8], count: 2, phase: 0) }
                path.stroke()
            }

        case .ellipse:
            let rect = NSRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            let path = NSBezierPath(ovalIn: rect)
            if annotation.style.ellipseFilled {
                color.withAlphaComponent(annotation.style.fillOpacity).setFill()
                path.fill()
            } else {
                path.lineWidth = annotation.style.width
                if annotation.style.dashed { path.setLineDash([12, 8], count: 2, phase: 0) }
                color.setStroke()
                path.stroke()
            }

        case .redact:
            drawRedaction(annotation)

        case .pixelate:
            drawPixelate(annotation)

        case .blur:
            drawBlur(annotation)

        case .arrow:
            drawArrow(annotation, from: start, to: end, color: color)

        case .line, .polyline, .pencil:
            let points = annotation.pathPoints.map(translated)
            guard let first = points.first else { return }
            let path = NSBezierPath()
            path.move(to: first)
            let curves = annotation.lineCurves.map { $0.map(translated) }
            if curves.isEmpty { points.dropFirst().forEach { path.line(to: $0) } }
            else { curves.forEach { path.curve(to: $0[3], controlPoint1: $0[1], controlPoint2: $0[2]) } }
            path.lineWidth = annotation.style.width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            if annotation.style.dashed && annotation.kind != .pencil { path.setLineDash([12, 8], count: 2, phase: 0) }
            color.setStroke()
            path.stroke()

        case .counter(let number):
            drawCounter(number, at: start, mark: annotation, color: color)

        case .text(let text):
            drawText(text, at: start, mark: annotation)

        case .image(let payload):
            if let img = NSImage(data: payload.pngData) {
                let rect = annotation.bounds.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)
                img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            }

        case .spotlight:
            break
        }
    }

    private func drawCounter(_ number: Int, at center: CGPoint, mark: AnnotationMark, color: NSColor) {
        let d = mark.counterDiameter
        let rect = NSRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        let circle = NSBezierPath(ovalIn: rect)
        color.setFill()
        circle.fill()
        NSColor.white.setStroke()
        circle.lineWidth = 2.5
        circle.stroke()

        let text = "\(number)" as NSString
        let fg: NSColor = (mark.style.color.red * 0.299 + mark.style.color.green * 0.587 + mark.style.color.blue * 0.114) > 0.65 ? .black : .white
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: mark.style.fontSize * 0.72, weight: .bold),
            .foregroundColor: fg
        ]
        let textSize = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: center.x - textSize.width / 2, y: center.y - textSize.height / 2), withAttributes: attrs)
    }

    private func drawText(_ text: String, at origin: CGPoint, mark: AnnotationMark) {
        let attrs = mark.textAttributes
        let textSize = (text as NSString).size(withAttributes: attrs)
        let box = mark.bounds.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)
        switch mark.style.textPreset {
        case .plain, .outlined, .shadowed:
            (text as NSString).draw(at: origin, withAttributes: attrs)
        case .pill:
            let path = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
            mark.style.color.nsColor.setFill()
            path.fill()
            (text as NSString).draw(at: CGPoint(x: box.midX - textSize.width / 2, y: box.midY - textSize.height / 2), withAttributes: attrs)
        case .roundedCard:
            let path = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
            NSColor.white.withAlphaComponent(0.95).setFill()
            path.fill()
            mark.style.color.nsColor.setStroke()
            path.lineWidth = 2.5
            path.stroke()
            (text as NSString).draw(at: CGPoint(x: box.midX - textSize.width / 2, y: box.midY - textSize.height / 2), withAttributes: attrs)
        case .banner:
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            mark.style.color.nsColor.setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 1.5
            path.stroke()
            (text as NSString).draw(at: CGPoint(x: box.midX - textSize.width / 2, y: box.midY - textSize.height / 2), withAttributes: attrs)
        case .monospace:
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 0.12, alpha: 0.92).setFill()
            path.fill()
            (text as NSString).draw(at: CGPoint(x: box.midX - textSize.width / 2, y: box.midY - textSize.height / 2), withAttributes: attrs)
        }
    }

    private func drawArrow(_ mark: AnnotationMark, from start: CGPoint, to end: CGPoint, color: NSColor) {
        let control = translated(mark.control)
        let tangent = hypot(end.x - control.x, end.y - control.y) > 0.001 ? control : start
        let angle = atan2(end.y - tangent.y, end.x - tangent.x)
        let headLength: CGFloat = max(16, mark.style.width * 4)
        let headAngle: CGFloat = .pi / 7

        func drawHead(at tip: CGPoint, dirAngle: CGFloat, filled: Bool) {
            let left = CGPoint(x: tip.x - headLength * cos(dirAngle - headAngle), y: tip.y - headLength * sin(dirAngle - headAngle))
            let right = CGPoint(x: tip.x - headLength * cos(dirAngle + headAngle), y: tip.y - headLength * sin(dirAngle + headAngle))
            let head = NSBezierPath()
            head.move(to: left)
            head.line(to: tip)
            head.line(to: right)
            if filled {
                head.close()
                color.setFill()
                head.fill()
            } else {
                head.lineWidth = mark.style.width
                head.lineCapStyle = .round
                head.lineJoinStyle = .round
                color.setStroke()
                head.stroke()
            }
        }

        if mark.style.arrowStyle == .tapered {
            // Clean tapered modern arrow polygon along the curve.
            let samples = (0...24).map { translated(mark.point(at: CGFloat($0) / 24)) }
            let leftEdge: [CGPoint] = samples.enumerated().map { idx, pt in
                let prev = samples[max(0, idx - 1)], next = samples[min(samples.count - 1, idx + 1)]
                let a = atan2(next.y - prev.y, next.x - prev.x) + .pi / 2
                let halfW = max(1, mark.style.width * (0.2 + 0.75 * CGFloat(idx) / 24))
                return CGPoint(x: pt.x + cos(a) * halfW, y: pt.y + sin(a) * halfW)
            }
            let rightEdge: [CGPoint] = samples.enumerated().map { idx, pt in
                let prev = samples[max(0, idx - 1)], next = samples[min(samples.count - 1, idx + 1)]
                let a = atan2(next.y - prev.y, next.x - prev.x) - .pi / 2
                let halfW = max(1, mark.style.width * (0.2 + 0.75 * CGFloat(idx) / 24))
                return CGPoint(x: pt.x + cos(a) * halfW, y: pt.y + sin(a) * halfW)
            }
            let poly = NSBezierPath()
            if let first = leftEdge.first {
                poly.move(to: first)
                leftEdge.dropFirst().forEach { poly.line(to: $0) }
                rightEdge.reversed().forEach { poly.line(to: $0) }
                poly.close()
                color.setFill()
                poly.fill()
            }
            drawHead(at: end, dirAngle: angle, filled: true)
            return
        }

        let line = NSBezierPath()
        line.move(to: start)
        line.curve(
            to: end,
            controlPoint1: CGPoint(x: start.x + 2/3 * (control.x - start.x), y: start.y + 2/3 * (control.y - start.y)),
            controlPoint2: CGPoint(x: end.x + 2/3 * (control.x - end.x), y: end.y + 2/3 * (control.y - end.y))
        )
        line.lineWidth = mark.style.width
        if mark.style.dashed { line.setLineDash([12, 8], count: 2, phase: 0) }
        line.lineCapStyle = .round
        color.setStroke()
        line.stroke()

        switch mark.style.arrowStyle {
        case .open:
            drawHead(at: end, dirAngle: angle, filled: false)
        case .filled:
            drawHead(at: end, dirAngle: angle, filled: true)
        case .doubleHeaded:
            drawHead(at: end, dirAngle: angle, filled: true)
            let startTangent = hypot(control.x - start.x, control.y - start.y) > 0.001 ? control : end
            let reverseAngle = atan2(start.y - startTangent.y, start.x - startTangent.x)
            drawHead(at: start, dirAngle: reverseAngle, filled: true)
        case .tapered:
            break
        }
    }

    static func pixelBlockSize(for area: CGSize) -> CGFloat {
        max(16, (min(area.width, area.height) / 3).rounded(.up))
    }

    private func drawRedaction(_ mark: AnnotationMark) {
        let target = mark.bounds
        guard mark.style.pixelate, let mosaic = mosaic(for: target, randomize: false, seed: mark.id.hashValue) else {
            mark.style.color.nsColor.withAlphaComponent(1).setFill()
            NSBezierPath(rect: target.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)).fill()
            return
        }
        drawMosaic(mosaic)
    }

    private func drawPixelate(_ mark: AnnotationMark) {
        guard let mosaic = mosaic(for: mark.bounds, randomize: mark.style.randomizePixelate, seed: mark.id.hashValue) else { return }
        drawMosaic(mosaic)
    }

    private func drawMosaic(_ mosaic: (image: CGImage, rect: CGRect)) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        context.imageInterpolation = .none
        context.cgContext.interpolationQuality = .none
        context.cgContext.draw(mosaic.image, in: mosaic.rect.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y))
        context.restoreGraphicsState()
    }

    private func drawBlur(_ mark: AnnotationMark) {
        let covered = mark.bounds.intersection(CGRect(origin: .zero, size: image.size))
        guard !covered.isNull, covered.width >= 2, covered.height >= 2,
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = NSGraphicsContext.current else { return }

        let scaleX = CGFloat(source.width) / max(1, image.size.width)
        let scaleY = CGFloat(source.height) / max(1, image.size.height)
        let crop = CGRect(
            x: covered.minX * scaleX,
            y: (image.size.height - covered.maxY) * scaleY,
            width: covered.width * scaleX,
            height: covered.height * scaleY
        ).integral
        guard let patch = source.cropping(to: crop) else { return }

        let workingCG: CGImage
        if mark.style.blurMode == .secure,
           let randomized = mosaic(for: covered, randomize: true, seed: mark.id.hashValue)?.image {
            workingCG = randomized
        } else {
            workingCG = patch
        }

        let ciInput = CIImage(cgImage: workingCG)
        let radius = max(4, mark.style.blurRadius)
        let clamped = ciInput.clampedToExtent()
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return }
        filter.setValue(clamped, forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: ciInput.extent),
              let rendered = Self.ciContext.createCGImage(output, from: ciInput.extent) else { return }

        context.saveGraphicsState()
        context.cgContext.draw(rendered, in: covered.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y))
        context.restoreGraphicsState()
    }

    /// Averages the covered region into coarse blocks; when `randomize` is true, applies
    /// deterministic seeded per-block color perturbation + neighbor permutation for stronger privacy.
    private func mosaic(for rect: CGRect, randomize: Bool, seed: Int) -> (image: CGImage, rect: CGRect)? {
        let covered = rect.intersection(CGRect(origin: .zero, size: image.size))
        guard !covered.isNull, covered.width >= 1, covered.height >= 1,
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scaleX = CGFloat(source.width) / max(1, image.size.width)
        let scaleY = CGFloat(source.height) / max(1, image.size.height)
        let crop = CGRect(
            x: covered.minX * scaleX,
            y: (image.size.height - covered.maxY) * scaleY,
            width: covered.width * scaleX,
            height: covered.height * scaleY
        ).integral
        guard let patch = source.cropping(to: crop) else { return nil }
        let block = Self.pixelBlockSize(for: covered.size)
        let columns = max(1, Int((covered.width / block).rounded(.up)))
        let rows = max(1, Int((covered.height / block).rounded(.up)))
        var bytes = [UInt8](repeating: 0, count: columns * rows * 4)
        guard let ctx = CGContext(
            data: &bytes,
            width: columns,
            height: rows,
            bitsPerComponent: 8,
            bytesPerRow: columns * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: columns, height: rows))
        ctx.draw(patch, in: CGRect(x: 0, y: 0, width: columns, height: rows))

        if randomize {
            var state = UInt64(bitPattern: Int64(seed)) ^ 0x9E37_79B9_7F4A_7C15
            func nextRand() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state >> 33
            }
            let total = columns * rows
            // Locally permute adjacent blocks and inject bounded luma/chroma jitter.
            for idx in 0..<total {
                let swapIdx = min(total - 1, max(0, idx + Int(nextRand() % 3) - 1))
                for ch in 0..<3 {
                    let tmp = bytes[idx * 4 + ch]
                    let jitter = Int(nextRand() % 35) - 17
                    bytes[idx * 4 + ch] = UInt8(clamping: Int(bytes[swapIdx * 4 + ch]) + jitter)
                    bytes[swapIdx * 4 + ch] = UInt8(clamping: Int(tmp) - jitter / 2)
                }
            }
        }

        guard let small = ctx.makeImage() else { return nil }
        return (small, covered)
    }

    private func drawDescriptionIfNeeded() {
        let description = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else { return }

        let baseHeight = activeBackgroundLayout?.canvasSize.height ?? (image.size.height + (canvasPadding * 2))
        let pad = activeBackgroundLayout == nil ? canvasPadding : 28
        NSColor.separatorColor.setStroke()
        let separator = NSBezierPath()
        separator.move(to: CGPoint(x: pad, y: baseHeight))
        separator.line(to: CGPoint(x: canvasSize.width - pad, y: baseHeight))
        separator.lineWidth = 2
        separator.stroke()

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 24, weight: .medium),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        let rect = NSRect(
            x: pad,
            y: baseHeight + 18,
            width: canvasSize.width - (pad * 2),
            height: descriptionHeight - 28
        )
        (description as NSString).draw(in: rect, withAttributes: attributes)
    }

    private static func pngBytes(of image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func makeNSImage(from cgImage: CGImage) -> NSImage {
        let size = NSSize(width: cgImage.width, height: cgImage.height)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = size
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return img
    }
}

/// Editable `.quickshot` project file format (retains source image + vector marks + background settings).
nonisolated struct QuickShotProject: Codable, Equatable, Sendable {
    var version: Int
    var baseImagePNG: Data
    var annotations: [AnnotationMark]
    var descriptionText: String
    var canvasPadding: CGFloat
    var backgroundConfig: BackgroundConfig
    var nextCounterValue: Int
}
