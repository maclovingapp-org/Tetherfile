import AppKit
import SwiftUI
import TetherfileCore

/// Import Photos, as a native sheet: camera folders on the left, what's new on the right, where it goes below.
struct ImportSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var importing: ImportModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch importing.phase {
                case .scanning:
                    LoadingFolder(title: "Looking for camera folders", message: "Listing DCIM and Screenshots on the phone.")
                case let .failed(message):
                    InlineMessage(glyph: .warning, title: "Couldn't look for photos", message: message) {
                        Button("Try Again") { Task { await importing.scan() } }
                    }
                case .ready:
                    if importing.folders.isEmpty {
                        InlineMessage(glyph: .camera, title: "No camera folders", message: "This phone has no DCIM or Screenshots folder. Browse it to copy files by hand.") { EmptyView() }
                    } else {
                        HStack(spacing: 0) {
                            folderList
                                .frame(width: 240)
                            Divider()
                            ImportGrid(importing: importing)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 820, height: 580)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import Photos from \(importing.tab.name)")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Picker("Show", selection: $importing.includeImported) {
                Text("New").tag(false)
                Text("Everything").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(importing.phase != .ready)
            .accessibilityLabel("Which photos")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var subtitle: String {
        if let problem = importing.historyProblem { return problem }
        guard let last = importing.lastImport else { return "First import from this phone: everything is new." }
        return "New since the last import on \(last.formatted(date: .abbreviated, time: .shortened))."
    }

    private var folderList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Camera Folders")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(importing.folders.filter { importing.count(in: $0, newOnly: false) > 0 }) { folder in
                    let total = importing.count(in: folder, newOnly: false)
                    let fresh = importing.count(in: folder, newOnly: true)
                    Toggle(isOn: Binding(
                        get: { importing.enabledFolders.contains(folder.folder) },
                        set: { on in if on { importing.enabledFolders.insert(folder.folder) } else { importing.enabledFolders.remove(folder.folder) } }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(folder.path.joined(separator: " › "))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(total == 0 ? "Empty" : "\(fresh.formatted()) new of \(total.formatted())" + (importing.folders.contains { $0.storageName != folder.storageName } ? ", \(folder.storageName)" : ""))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(total == 0)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Save to")
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    HStack(spacing: 8) {
                        Text(model.settings.effectiveImportFolder.path.replacingOccurrences(of: AppSettings.realHome.path, with: "~"))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(model.settings.effectiveImportFolder.path)
                        Button("Change…") { chooseFolder() }
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
                GridRow {
                    Text("Folders")
                        .foregroundStyle(.secondary)
                    Picker("Folders", selection: Binding(get: { model.settings.importLayout }, set: { model.settings.importLayout = $0 })) {
                        ForEach(ImportLayout.allCases, id: \.self) { layout in
                            Text(layout.label).tag(layout)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Folder layout")
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Text(importing.phase == .ready ? "\(ByteFormat.count(importing.visible.count, "item")), \(ByteFormat.size(importing.visibleBytes))" : "")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Button("Cancel") { model.importing = nil }
                .keyboardShortcut(.cancelAction)
            Button(importing.visible.isEmpty ? "Import" : "Import \(importing.visible.count.formatted())") {
                if importing.start(queue: model.queue, destination: model.settings.effectiveImportFolder, layout: model.settings.importLayout) {
                    model.showTransfers = true
                    model.importing = nil
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(importing.phase != .ready || importing.visible.isEmpty)
            .help(importing.visible.isEmpty ? "Nothing new to import. Choose Everything to import again." : "Copy these to the Mac")
        }
        .controlSize(.regular)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.directoryURL = model.settings.effectiveImportFolder.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { model.settings.setImportFolder(url) }
    }
}

/// The photos that will be imported, as a grid of thumbnails (only the visible ones load).
struct ImportGrid: View {
    @Environment(AppModel.self) private var model
    let importing: ImportModel

    var body: some View {
        let items = importing.visible
        if items.isEmpty {
            InlineMessage(glyph: .check, title: "Nothing new", message: "Everything in these folders was imported before. Choose Everything to import again.") { EmptyView() }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItemLayout(.adaptive(minimum: 84, maximum: 110), spacing: 8)], spacing: 8) {
                    ForEach(items) { candidate in
                        ImportThumb(candidate: candidate, session: importing.tab.session)
                    }
                }
                .padding(16)
            }
        }
    }
}

typealias GridItemLayout = SwiftUI.GridItem

struct ImportThumb: View {
    @Environment(AppModel.self) private var model
    let candidate: ImportCandidate
    let session: DeviceSession?
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .background(Palette.hover.opacity(0.5))
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    GlyphView(Glyph.forKind(candidate.object.kind), size: 24, color: Palette.tertiaryLabel)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if candidate.object.kind == .video {
                    StatusBadge(text: "Video").background(.regularMaterial, in: Capsule()).padding(4)
                } else if !candidate.isNew {
                    StatusBadge(text: "Imported", tone: .ok).background(.regularMaterial, in: Capsule()).padding(4)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(candidate.object.name)\(candidate.isNew ? "" : ", imported before")")
            .task(id: candidate.id) {
                guard let session else { return }
                image = await model.thumbnails.thumbnail(for: candidate.object, session: session, pixelSize: 220)
            }
    }
}
