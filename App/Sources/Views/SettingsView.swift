import AppKit
import SwiftUI
import TetherfileCore

/// Settings: categories with search on the left, the chosen page's grouped native controls on the right.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, importing, storage
        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: "General"
            case .importing: "Import Photos"
            case .storage: "Storage"
            }
        }

        var glyph: Glyph {
            switch self {
            case .general: .gear
            case .importing: .camera
            case .storage: .storage
            }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var pane: Pane = .general
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Metrics.settingsSidebarWidth)
            Divider()
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: Metrics.settingsSize.width, height: Metrics.settingsSize.height)
        .onChange(of: query) {
            let matching = matchingPanes
            if !matching.isEmpty, !matching.contains(pane) { pane = matching[0] }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: Glyph.search.symbolName)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onExitCommand { query = "" }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(Palette.hover.opacity(0.6), in: RoundedRectangle(cornerRadius: Metrics.sidebarRowRadius, style: .continuous))
            .accessibilityLabel("Search settings")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    let panes = matchingPanes
                    if panes.isEmpty {
                        Text("No settings match “\(query)”.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, Metrics.sidebarRowPadding)
                            .padding(.top, 6)
                    }
                    ForEach(panes) { item in
                        SidebarRow(glyph: item.glyph, title: item.title, isSelected: item == pane) { pane = item }
                    }
                }
            }
        }
        .padding(Metrics.sidebarInset)
    }

    // MARK: Page

    @ViewBuilder private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(pane.title)
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            Group {
                switch pane {
                case .general: GeneralPane(settings: model.settings, query: query)
                case .importing: ImportPane(settings: model.settings, query: query)
                case .storage: StoragePane(query: query)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: Search

    /// What each page holds, for search.
    static let index: [Pane: [String]] = [
        .general: ["When a name is already taken", "Replace Keep Both Skip Ask", "Show hidden files", "Text size"],
        .importing: ["Save imported photos to", "Arrange into folders", "Year Month Day", "Import history", "Forget"],
        .storage: ["Thumbnails", "Quick Look copies", "Cache", "Clear"],
    ]

    private var matchingPanes: [Pane] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return Pane.allCases }
        return Pane.allCases.filter { pane in
            pane.title.localizedCaseInsensitiveContains(q) || (Self.index[pane] ?? []).contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    /// True when a row should show for the current search (everything shows when the page title matches).
    static func shows(_ texts: [String], in pane: Pane, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !pane.title.localizedCaseInsensitiveContains(q) else { return true }
        return texts.contains { $0.localizedCaseInsensitiveContains(q) }
    }
}

private struct GeneralPane: View {
    @Bindable var settings: AppSettings
    let query: String
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                if SettingsView.shows(["When a name is already taken", "Replace Keep Both Skip Ask"], in: .general, query: query) {
                    Picker(selection: Binding(
                        get: { settings.conflictChoice },
                        set: {
                            settings.conflictChoice = $0
                            model.queue.defaultConflictChoice = $0
                        }
                    )) {
                        ForEach(ConflictChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                    } label: {
                        Text("When a name is already taken")
                        Text("Applies to copies in both directions.")
                    }
                }
                if SettingsView.shows(["Show hidden files"], in: .general, query: query) {
                    Toggle(isOn: Binding(get: { settings.showHiddenFiles }, set: {
                        settings.showHiddenFiles = $0
                        model.tabs.forEach { $0.browser.hiddenSettingChanged() }
                    })) {
                        Text("Show hidden files")
                        Text("Files and folders whose names start with a dot.")
                    }
                }
            }
            if SettingsView.shows(["Text size"], in: .general, query: query) {
                Section {
                    Picker(selection: $settings.textSize) {
                        Text("Default").tag(0)
                        Text("Large").tag(1)
                        Text("Larger").tag(2)
                    } label: {
                        Text("Text size")
                        Text("For the file list and icon view.")
                    }
                }
            }
        }
    }
}

private struct ImportPane: View {
    @Bindable var settings: AppSettings
    let query: String
    @Environment(AppModel.self) private var model
    @State private var forgotten = false

    var body: some View {
        Form {
            Section {
                if SettingsView.shows(["Save imported photos to"], in: .importing, query: query) {
                    LabeledContent {
                        HStack(spacing: 8) {
                            if settings.importFolder != nil {
                                Button("Use Default") { settings.setImportFolder(nil) }
                            }
                            Button("Choose…") { choose() }
                        }
                    } label: {
                        Text("Save imported photos to")
                        Text(settings.effectiveImportFolder.path.replacingOccurrences(of: AppSettings.realHome.path, with: "~"))
                            .truncationMode(.middle)
                    }
                }
                if SettingsView.shows(["Arrange into folders", "Year Month Day"], in: .importing, query: query) {
                    Picker(selection: $settings.importLayout) {
                        ForEach(ImportLayout.allCases, id: \.self) { Text($0.label).tag($0) }
                    } label: {
                        Text("Arrange into folders")
                        Text("By the date each photo was taken.")
                    }
                }
            }
            if SettingsView.shows(["Import history", "Forget"], in: .importing, query: query) {
                Section {
                    LabeledContent {
                        Button("Forget History…") { forget() }
                            .disabled(forgotten)
                    } label: {
                        Text("Import history")
                        Text(forgotten ? "Forgotten. The next import treats everything as new." : "Tetherfile remembers which photos it imported from each phone, so it can offer only new ones.")
                    }
                }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let url = panel.url { settings.setImportFolder(url) }
    }

    private func forget() {
        let alert = NSAlert()
        alert.messageText = "Forget which photos were imported?"
        alert.informativeText = "The next import from each phone offers everything again. Photos already on this Mac stay where they are, and duplicates with the same name and size are skipped."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        try? FileManager.default.removeItem(at: model.folders.importHistory)
        forgotten = true
    }
}

private struct StoragePane: View {
    let query: String
    @Environment(AppModel.self) private var model
    @State private var thumbnails: UInt64 = 0
    @State private var previews: UInt64 = 0

    var body: some View {
        Form {
            Section {
                if SettingsView.shows(["Thumbnails", "Cache", "Clear"], in: .storage, query: query) {
                    LabeledContent {
                        Button("Clear") {
                            model.thumbnails.clear()
                            measure()
                        }
                        .disabled(thumbnails == 0)
                    } label: {
                        Text("Thumbnails")
                        Text("\(ByteFormat.size(thumbnails)). Small pictures of phone photos, so folders open faster next time.")
                    }
                }
                if SettingsView.shows(["Quick Look copies", "Cache", "Clear"], in: .storage, query: query) {
                    LabeledContent {
                        Button("Clear") {
                            model.previews.clear()
                            measure()
                        }
                        .disabled(previews == 0)
                    } label: {
                        Text("Quick Look copies")
                        Text("\(ByteFormat.size(previews)). Temporary copies of files you previewed. Removed when Tetherfile quits.")
                    }
                }
            } footer: {
                Text("Nothing from your phone is uploaded or indexed. These caches are all Tetherfile keeps.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: measure)
    }

    private func measure() {
        thumbnails = CacheSize.of(model.folders.thumbnails)
        previews = CacheSize.of(model.folders.previews)
    }
}
