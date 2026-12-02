//
//  AnnotationWindowController.swift
//  QuickShot
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class AnnotationWindowController: NSWindowController, NSWindowDelegate {
    private let editorDocument: AnnotationDocument
    private let settings: AppSettings
    private let collection: SnapshotCollection
    private var discardConfirmationExpires: Date?
    private var discardConfirmed = false
    var onClose: (() -> Void)?
    var onPin: ((NSImage) -> Void)?
    var onOpenProject: ((AnnotationDocument) -> Void)?
    /// Called whenever the user copies or saves a flattened image so Capture History can replace
    /// the stored entry (ensuring redacted screenshots do not leave unredacted originals behind).
    var onExportedImage: ((NSImage, Bool) -> Void)?

    convenience init(image: NSImage, settings: AppSettings, collection: SnapshotCollection) {
        self.init(document: AnnotationDocument(image: image), settings: settings, collection: collection)
    }

    init(document: AnnotationDocument, settings: AppSettings, collection: SnapshotCollection) {
        self.editorDocument = document
        self.settings = settings
        self.collection = collection

        for (name, style) in settings.toolStyles() {
            if let tool = AnnotationTool(rawValue: name) { document.toolStyles[tool] = style }
        }
        document.style = document.style(for: document.selectedTool)
        document.onToolStyleChange = { [weak settings] tool, style in
            settings?.setToolStyle(style, for: tool.rawValue)
        }

        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: min(1_220, visible.width - 40), height: min(840, visible.height - 60)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "QuickShot — Annotate"
        window.minSize = NSSize(width: 900, height: 580)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        document.onKeyCommand = { [weak self] command in self?.perform(command) }
        window.contentView = NSHostingView(
            rootView: AnnotationEditorView(
                document: document,
                settings: settings,
                commands: EditorCommands(
                    copyAndClose: { [weak self] in self?.copyAndClose() },
                    save: { [weak self] askWhere in self?.save(askWhere: askWhere) },
                    saveProject: { [weak self] in self?.saveEditableProject() },
                    openProject: { [weak self] in self?.openEditableProject() },
                    addImage: { [weak self] in self?.addCombinedImagePicker() },
                    addToCollection: { [weak self] in self?.addToCollection() },
                    pin: { [weak self] in self?.pinFlattened() },
                    share: { [weak self] anchor in self?.shareFlattened(from: anchor) },
                    copyText: { [weak self] in self?.copyText() },
                    makeDragFile: { [weak self] in self?.makeFlattenedDragFile() },
                    close: { [weak self] in self?.window?.performClose(nil) }
                )
            )
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard editorDocument.hasUnsavedChanges, !discardConfirmed else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard your markup?"
        alert.informativeText = "This screenshot has changes that have not been copied or saved."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.discardConfirmed = true
            sender.close()
        }
        return false
    }

    // MARK: Commands

    private func perform(_ command: EditorKeyCommand) {
        switch command {
        case .save: save(askWhere: false)
        case .saveAs: save(askWhere: true)
        case .copy: copyImage()
        case .escape: handleEscape()
        }
    }

    private func handleEscape() {
        if !editorDocument.hasUnsavedChanges {
            window?.performClose(nil)
        } else if let expires = discardConfirmationExpires, expires > Date() {
            discardConfirmed = true
            window?.performClose(nil)
        } else {
            discardConfirmationExpires = Date().addingTimeInterval(4)
            editorDocument.statusMessage = "Unsaved markup. Press Esc again to discard it, or ⌘↩ to copy."
        }
    }

    private func notifyExported() {
        guard let rendered = editorDocument.renderedImage() else { return }
        onExportedImage?(rendered, editorDocument.hasRedactions)
    }

    private func copyImage() {
        if editorDocument.copyToClipboard() {
            notifyExported()
            HUD.show("Copied to clipboard")
        }
    }

    private func copyAndClose() {
        if editorDocument.copyToClipboard() {
            notifyExported()
            HUD.show("Copied to clipboard")
            window?.performClose(nil)
        }
    }

    private func addToCollection() {
        if let image = editorDocument.renderedImage(), collection.add(image) {
            editorDocument.markClean()
            HUD.show("Added to collection (\(collection.snapshots.count))", symbol: "photo.stack")
            window?.performClose(nil)
        } else {
            editorDocument.statusMessage = collection.message
        }
    }

    private func pinFlattened() {
        guard let rendered = editorDocument.renderedImage() else { return }
        editorDocument.markClean()
        notifyExported()
        onPin?(rendered)
    }

    /// Exports a flattened image file for Drag Me and macOS Share Sheet — never exposing unflattened originals.
    private func makeFlattenedDragFile() -> URL? {
        let format = settings.imageFormat
        guard let data = editorDocument.imageData(format: format, jpegQuality: settings.jpegQuality) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot Drag", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(AppSettings.screenshotBaseName(prefix: settings.fileNamePrefix))
            .appendingPathExtension(format.fileExtension)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        notifyExported()
        return url
    }

    private func shareFlattened(from anchor: NSView) {
        guard let url = makeFlattenedDragFile() else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func addCombinedImagePicker() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            for url in panel.urls {
                if let img = NSImage(contentsOf: url) {
                    _ = self.editorDocument.addImageLayer(img)
                }
            }
        }
    }

    private func save(askWhere: Bool) {
        let format = settings.imageFormat
        let base = AppSettings.screenshotBaseName(prefix: settings.fileNamePrefix)
        if !askWhere {
            let quickSaved = settings.withSaveFolder { folder in
                editorDocument.save(
                    to: AppSettings.uniqueFileURL(in: folder, base: base, fileExtension: format.fileExtension),
                    copyPath: settings.copyPathMode,
                    overwrite: false,
                    format: format,
                    jpegQuality: settings.jpegQuality
                )
            }
            if quickSaved == true {
                notifyExported()
                HUD.show(settings.copyPathMode ? "Saved, path copied" : "Saved to \(settings.saveFolderName ?? "folder")",
                         symbol: "square.and.arrow.down.fill")
                return
            }
        }

        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.directoryURL = settings.saveFolderURL
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = "\(base).\(format.fileExtension)"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            if self.editorDocument.save(to: url, copyPath: self.settings.copyPathMode, format: format, jpegQuality: self.settings.jpegQuality) {
                self.notifyExported()
                HUD.show(self.settings.copyPathMode ? "Saved, path copied" : "Saved \(url.lastPathComponent)",
                         symbol: "square.and.arrow.down.fill")
            }
        }
    }

    /// Saves an editable `.quickshot` project file. Explicitly reminds the user if redactions
    /// are present that editable project files retain the original unflattened source pixels.
    private func saveEditableProject() {
        guard let window, let data = editorDocument.makeProjectData() else {
            editorDocument.statusMessage = "Could not serialize editable project."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "quickshot") ?? .data]
        panel.canCreateDirectories = true
        panel.message = editorDocument.hasRedactions
            ? "Note: Editable .quickshot files retain the original unflattened image so marks stay editable. Share flattened PNG/JPEG files for redacted handoff."
            : "Save as an editable QuickShot project (.quickshot) so you can change annotations later."
        panel.directoryURL = settings.saveFolderURL
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = "\(AppSettings.screenshotBaseName(prefix: settings.fileNamePrefix)).quickshot"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                self.editorDocument.markClean()
                self.editorDocument.statusMessage = "Saved editable project \(url.lastPathComponent)."
                HUD.show("Saved project", symbol: "doc.badge.gearshape")
            } catch {
                self.editorDocument.statusMessage = "Project save failed: \(error.localizedDescription)"
            }
        }
    }

    private func openEditableProject() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "quickshot") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url,
                  let data = try? Data(contentsOf: url),
                  let doc = AnnotationDocument.fromProjectData(data) else { return }
            self.onOpenProject?(doc)
        }
    }

    private func copyText() {
        guard let rendered = editorDocument.renderedImage(),
              let image = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            editorDocument.statusMessage = "QuickShot could not read this image."
            return
        }
        editorDocument.statusMessage = "Reading text…"
        let options = settings.ocrOptions
        Task { @MainActor [weak self] in
            let result = try? await TextRecognizer.recognizeInBackground(image, options: options)
            guard let self else { return }
            guard let text = result, !text.isEmpty else {
                self.editorDocument.statusMessage = "No text found in this image."
                HUD.show("No text found", symbol: "text.magnifyingglass")
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self.editorDocument.statusMessage = "Text copied."
            HUD.show("Copied text: \(StatusBarController.preview(of: text))", symbol: "text.viewfinder")
        }
    }
}
