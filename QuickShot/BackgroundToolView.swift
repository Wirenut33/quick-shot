//
//  BackgroundToolView.swift
//  QuickShot
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Collapsible CleanShot-style Background Tool inspector shared by Annotate and Studio Video Editor.
struct BackgroundToolPanel: View {
    @Binding var config: BackgroundConfig
    @ObservedObject var settings: AppSettings
    var showAutoBalance: Bool = true
    @State private var newPresetName = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Background Tool", systemImage: "photo.artframe")
                        .font(.headline)
                    Spacer()
                    Toggle("", isOn: $config.enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                Group {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("20 Curated Backgrounds").font(.caption.bold()).foregroundStyle(.secondary)
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(BuiltInBackground.all) { bg in
                                BackgroundSwatch(fill: bg.fill, isSelected: config.fill == bg.fill)
                                    .help(bg.name)
                                    .onTapGesture {
                                        config.enabled = true
                                        config.fill = bg.fill
                                    }
                            }
                        }
                    }

                    HStack {
                        ColorPicker("Solid", selection: Binding(
                            get: {
                                if case .solid(let c) = config.fill { return c.swiftUIColor }
                                return Color.accentColor
                            },
                            set: {
                                config.enabled = true
                                config.fill = .solid(CodableColor(nsColor: NSColor($0)))
                            }
                        ))
                        .controlSize(.small)
                        Spacer()
                        Button("Custom Image…", action: pickCustomBackground)
                            .controlSize(.small)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Aspect Ratio", selection: $config.aspectRatio) {
                            ForEach(CanvasAspectRatio.allCases) { Text($0.title).tag($0) }
                        }
                        .controlSize(.small)

                        if showAutoBalance {
                            Toggle("Auto Balance", isOn: $config.autoBalance)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .help("Automatically balances uneven screenshot margins around content")
                        }

                        sliderRow("Padding", value: $config.padding, range: 0...220, unit: "px")
                        sliderRow("Inset", value: $config.inset, range: 0...80, unit: "px")
                        sliderRow("Corners", value: $config.cornerRadius, range: 0...40, unit: "px")
                        sliderRow("Shadow", value: $config.shadowRadius, range: 0...64, unit: "px")
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Alignment").font(.caption.bold()).foregroundStyle(.secondary)
                        let gridRows: [[BackgroundAlignment]] = [
                            [.topLeft, .topCenter, .topRight],
                            [.centerLeft, .center, .centerRight],
                            [.bottomLeft, .bottomCenter, .bottomRight]
                        ]
                        VStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { row in
                                HStack(spacing: 4) {
                                    ForEach(gridRows[row]) { align in
                                        Button {
                                            config.alignment = align
                                        } label: {
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(config.alignment == align ? Color.accentColor : Color.secondary.opacity(0.18))
                                                .frame(height: 20)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Reusable Presets").font(.caption.bold()).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            TextField("Preset name", text: $newPresetName)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            Button("Save") {
                                settings.saveBackgroundPreset(name: newPresetName, config: config)
                                newPresetName = ""
                            }
                            .controlSize(.small)
                            .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if !settings.backgroundPresets.isEmpty {
                            ForEach(settings.backgroundPresets) { preset in
                                HStack {
                                    Button(preset.name) { config = preset.config }
                                        .buttonStyle(.plain)
                                        .font(.callout)
                                    Spacer()
                                    Button {
                                        settings.deleteBackgroundPreset(id: preset.id)
                                    } label: {
                                        Image(systemName: "trash").font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .disabled(!config.enabled)
                .opacity(config.enabled ? 1 : 0.55)
            }
            .padding(14)
        }
        .frame(width: 264)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func sliderRow(_ title: String, value: Binding<CGFloat>, range: ClosedRange<CGFloat>, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text("\(Int(value.wrappedValue.rounded())) \(unit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    private func pickCustomBackground() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            // Copy into App Support so sandboxed builds can reuse the custom wallpaper across launches.
            let destDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("QuickShot/Backgrounds", isDirectory: true)
            try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let dest = destDir.appendingPathComponent("\(UUID().uuidString)_\(url.lastPathComponent)")
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                config.enabled = true
                config.fill = .image(path: dest.path)
                if !settings.customBackgroundPaths.contains(dest.path) {
                    settings.customBackgroundPaths.append(dest.path)
                }
            }
        }
    }
}

private struct BackgroundSwatch: View {
    let fill: BackgroundFill
    let isSelected: Bool

    var body: some View {
        ZStack {
            swatchContent
        }
        .frame(height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.2), lineWidth: isSelected ? 2 : 1)
        )
    }

    @ViewBuilder
    private var swatchContent: some View {
        switch fill {
        case .transparent:
            ZStack {
                Color.white
                Image(systemName: "checkerboard.rectangle").foregroundStyle(.secondary)
            }
        case .solid(let color):
            color.swiftUIColor
        case .gradient(let colors, _):
            LinearGradient(
                colors: colors.map(\.swiftUIColor),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .mesh(let tl, let tr, let bl, let br):
            LinearGradient(
                colors: [tl.swiftUIColor, tr.swiftUIColor, br.swiftUIColor, bl.swiftUIColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .image(let path):
            if let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                Color.gray
            }
        }
    }
}
