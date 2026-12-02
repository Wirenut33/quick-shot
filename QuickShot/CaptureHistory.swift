//
//  CaptureHistory.swift
//  QuickShot
//

import AppKit
import AVFoundation
import Combine
import SwiftUI

nonisolated enum HistoryItemKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case screenshot
    case recording
    case gif

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenshot: return "Screenshots"
        case .recording: return "Recordings"
        case .gif: return "GIFs"
        }
    }

    var symbolName: String {
        switch self {
        case .screenshot: return "photo"
        case .recording: return "video"
        case .gif: return "sparkles.rectangle.stack"
        }
    }
}

nonisolated enum HistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case screenshots = "Screenshots"
    case recordings = "Recordings"
    case gifs = "GIFs"

    var id: String { rawValue }
}

nonisolated struct HistoryItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var kind: HistoryItemKind
    var fileName: String
    var createdAt: Date
    var width: Int
    var height: Int
    var fileSize: Int64
    var duration: Double?
    var ocrText: String?
    var isRedacted: Bool
    var title: String

    var dimensionsLabel: String {
        width > 0 && height > 0 ? "\(width) × \(height)" : ""
    }

    var fileSizeLabel: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

/// Automatic local capture history with configurable retention (default 7 days, up to 30 days).
/// Privacy-aware: when an image is edited/redacted in Annotate, its history file is replaced
/// with the final flattened/redacted image so unredacted originals do not linger on disk.
final class CaptureHistoryStore: ObservableObject {
    @Published private(set) var items: [HistoryItem] = []
    /// Most recently closed Quick Access overlay item IDs (newest last) for Restore Recently Closed.
    @Published private(set) var recentlyClosedIDs: [UUID] = []

    let directory: URL
    private var manifestURL: URL { directory.appendingPathComponent("history.json") }
    var onChange: (() -> Void)?

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuickShot/History", isDirectory: true)
        load()
    }

    func fileURL(for item: HistoryItem) -> URL {
        directory.appendingPathComponent(item.fileName)
    }

    func load() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: manifestURL.path) {
                let data = try Data(contentsOf: manifestURL)
                let decoded = try JSONDecoder().decode([HistoryItem].self, from: data)
                items = decoded.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
                    .sorted { $0.createdAt > $1.createdAt }
            }
        } catch {
            items = []
        }
        onChange?()
    }

    private func saveManifest() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: manifestURL, options: .atomic)
        } catch {}
        onChange?()
    }

    /// Stores a screenshot PNG in Capture History. Returns the new `HistoryItem` (or nil if history is disabled).
    @discardableResult
    func recordScreenshot(
        _ image: NSImage,
        title: String? = nil,
        ocrText: String? = nil,
        isRedacted: Bool = false,
        retentionDays: Int,
        now: Date = Date()
    ) -> HistoryItem? {
        guard retentionDays > 0 else { return nil }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }
        let id = UUID()
        let stamp = Self.fileTimestamp(now)
        let fileName = "Shot_\(stamp)_\(id.uuidString.prefix(8)).png"
        let dest = directory.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
            let item = HistoryItem(
                id: id,
                kind: .screenshot,
                fileName: fileName,
                createdAt: now,
                width: bitmap.pixelsWide,
                height: bitmap.pixelsHigh,
                fileSize: Int64(data.count),
                duration: nil,
                ocrText: ocrText,
                isRedacted: isRedacted,
                title: title ?? "Screenshot \(Self.displayTimestamp(now))"
            )
            items.insert(item, at: 0)
            pruneExpired(retentionDays: retentionDays, now: now)
            saveManifest()
            return item
        } catch {
            return nil
        }
    }

    /// Replaces an existing screenshot entry on disk with the final annotated/redacted image so
    /// unredacted raw pixels do not remain in Capture History.
    @discardableResult
    func replaceScreenshot(id: UUID, with image: NSImage, isRedacted: Bool) -> HistoryItem? {
        guard let index = items.firstIndex(where: { $0.id == id && $0.kind == .screenshot }),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }
        let dest = fileURL(for: items[index])
        do {
            try data.write(to: dest, options: .atomic)
            items[index].width = bitmap.pixelsWide
            items[index].height = bitmap.pixelsHigh
            items[index].fileSize = Int64(data.count)
            items[index].isRedacted = isRedacted
            if isRedacted { items[index].ocrText = nil }
            saveManifest()
            return items[index]
        } catch {
            return nil
        }
    }

    /// Copies a recorded movie or exported GIF into Capture History.
    @discardableResult
    func recordMedia(
        from sourceURL: URL,
        kind: HistoryItemKind,
        width: Int = 0,
        height: Int = 0,
        duration: Double? = nil,
        title: String? = nil,
        retentionDays: Int,
        now: Date = Date()
    ) -> HistoryItem? {
        guard retentionDays > 0, FileManager.default.fileExists(atPath: sourceURL.path) else { return nil }
        let id = UUID()
        let ext = sourceURL.pathExtension.isEmpty ? (kind == .gif ? "gif" : "mp4") : sourceURL.pathExtension.lowercased()
        let prefix = kind == .gif ? "GIF" : "Rec"
        let fileName = "\(prefix)_\(Self.fileTimestamp(now))_\(id.uuidString.prefix(8)).\(ext)"
        let dest = directory.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            // Preserve Studio Mode cursor telemetry sidecar if present alongside the recording.
            let srcSidecar = sourceURL.deletingPathExtension().appendingPathExtension("quickshot-telemetry.json")
            if FileManager.default.fileExists(atPath: srcSidecar.path) {
                let dstSidecar = dest.deletingPathExtension().appendingPathExtension("quickshot-telemetry.json")
                try? FileManager.default.copyItem(at: srcSidecar, to: dstSidecar)
            }
            let bytes = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let item = HistoryItem(
                id: id,
                kind: kind,
                fileName: fileName,
                createdAt: now,
                width: width,
                height: height,
                fileSize: bytes,
                duration: duration,
                ocrText: nil,
                isRedacted: false,
                title: title ?? "\(kind == .gif ? "GIF" : "Recording") \(Self.displayTimestamp(now))"
            )
            items.insert(item, at: 0)
            pruneExpired(retentionDays: retentionDays, now: now)
            saveManifest()
            return item
        } catch {
            return nil
        }
    }

    func markClosedOverlay(_ id: UUID) {
        recentlyClosedIDs.removeAll { $0 == id }
        recentlyClosedIDs.append(id)
        if recentlyClosedIDs.count > 20 { recentlyClosedIDs.removeFirst() }
    }

    func popRecentlyClosed() -> HistoryItem? {
        while let id = recentlyClosedIDs.popLast() {
            if let item = items.first(where: { $0.id == id }),
               FileManager.default.fileExists(atPath: fileURL(for: item).path) {
                return item
            }
        }
        return items.first { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
    }

    func filtered(by filter: HistoryFilter, query: String = "") -> [HistoryItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            let matchesKind: Bool
            switch filter {
            case .all: matchesKind = true
            case .screenshots: matchesKind = item.kind == .screenshot
            case .recordings: matchesKind = item.kind == .recording
            case .gifs: matchesKind = item.kind == .gif
            }
            guard matchesKind else { return false }
            guard !trimmed.isEmpty else { return true }
            return item.title.lowercased().contains(trimmed)
                || item.fileName.lowercased().contains(trimmed)
                || (item.ocrText?.lowercased().contains(trimmed) ?? false)
        }
    }

    func delete(_ item: HistoryItem) {
        let url = fileURL(for: item)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("quickshot-telemetry.json"))
        items.removeAll { $0.id == item.id }
        recentlyClosedIDs.removeAll { $0 == item.id }
        saveManifest()
    }

    func clearAll() {
        for item in items {
            let url = fileURL(for: item)
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("quickshot-telemetry.json"))
        }
        items = []
        recentlyClosedIDs = []
        saveManifest()
    }

    @discardableResult
    func pruneExpired(retentionDays: Int, now: Date = Date()) -> Int {
        guard retentionDays > 0 else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 24 * 60 * 60)
        var removed = 0
        items.removeAll { item in
            if item.createdAt < cutoff {
                let url = fileURL(for: item)
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("quickshot-telemetry.json"))
                recentlyClosedIDs.removeAll { $0 == item.id }
                removed += 1
                return true
            }
            return false
        }
        if removed > 0 { saveManifest() }
        return removed
    }

    var totalStorageBytes: Int64 {
        items.reduce(0) { $0 + $1.fileSize }
    }

    private static func fileTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: date)
    }

    private static func displayTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f.string(from: date)
    }
}

// MARK: - Capture History Browser Window

struct CaptureHistoryActions {
    var restoreOverlay: (HistoryItem) -> Void
    var openEditor: (HistoryItem) -> Void
    var pin: (HistoryItem) -> Void
    var copy: (HistoryItem) -> Void
    var saveAs: (HistoryItem) -> Void
    var share: (HistoryItem, NSView?) -> Void
}

struct CaptureHistoryView: View {
    @ObservedObject var store: CaptureHistoryStore
    let actions: CaptureHistoryActions
    @State private var filter: HistoryFilter = .all
    @State private var query = ""
    @State private var confirmClear = false

    private var visibleItems: [HistoryItem] {
        store.filtered(by: filter, query: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if visibleItems.isEmpty {
                ContentUnavailableView(
                    store.items.isEmpty ? "No Capture History Yet" : "No Matching Captures",
                    systemImage: "clock.arrow.circlepath",
                    description: Text(store.items.isEmpty
                                      ? "Screenshots and recordings are automatically kept here for quick restore."
                                      : "Try another filter or search term.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 14)], spacing: 14) {
                        ForEach(visibleItems) { item in
                            HistoryCard(item: item, url: store.fileURL(for: item), actions: actions) {
                                store.delete(item)
                            }
                        }
                    }
                    .padding(16)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 780, minHeight: 500)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Picker("Filter", selection: $filter) {
                ForEach(HistoryFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer()

            TextField("Search history…", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        HStack {
            Text("\(visibleItems.count) item\(visibleItems.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: store.totalStorageBytes, countStyle: .file))")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Show Folder") { NSWorkspace.shared.open(store.directory) }
            Button("Clear History", role: .destructive) { confirmClear = true }
                .disabled(store.items.isEmpty)
                .confirmationDialog("Clear all Capture History?", isPresented: $confirmClear) {
                    Button("Clear All", role: .destructive) { store.clearAll() }
                    Button("Cancel", role: .cancel) {}
                }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct HistoryCard: View {
    let item: HistoryItem
    let url: URL
    let actions: CaptureHistoryActions
    let onDelete: () -> Void
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(systemName: item.kind.symbolName)
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 136)
                .background(Color.black.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Text(item.kind == .screenshot ? "IMG" : item.kind == .gif ? "GIF" : "VID")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(6)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !item.dimensionsLabel.isEmpty { Text(item.dimensionsLabel) }
                    Text(item.fileSizeLabel)
                    if let d = item.duration { Text(RecordingGeometry.timecode(d)) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Button("Copy") { actions.copy(item) }.controlSize(.small)
                Button(item.kind == .screenshot ? "Annotate" : "Edit") { actions.openEditor(item) }.controlSize(.small)
                if item.kind == .screenshot {
                    Button("Pin") { actions.pin(item) }.controlSize(.small)
                }
                Spacer()
                Menu {
                    Button("Restore to Quick Access Overlay") { actions.restoreOverlay(item) }
                    Button("Save As…") { actions.saveAs(item) }
                    Button("Share…") { actions.share(item, NSApp.keyWindow?.contentView) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Divider()
                    Button("Delete", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .task(id: url) { loadThumbnail() }
    }

    private func loadThumbnail() {
        if item.kind == .screenshot || item.kind == .gif {
            thumbnail = NSImage(contentsOf: url)
        } else {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 320)
            Task.detached {
                if let cg = try? await gen.image(at: .zero).image {
                    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    await MainActor.run { thumbnail = img }
                }
            }
        }
    }
}

final class CaptureHistoryWindowController: NSWindowController {
    init(store: CaptureHistoryStore, actions: CaptureHistoryActions) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "QuickShot — Capture History"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CaptureHistoryView(store: store, actions: actions))
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
