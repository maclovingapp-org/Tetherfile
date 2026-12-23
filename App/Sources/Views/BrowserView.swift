import SwiftUI
import TetherfileCore

/// A connected phone's folder: the top bar, any notices, the files, and a footer with counts and free space.
struct BrowserView: View {
    @Environment(AppModel.self) private var model
    let tab: DeviceTab

    var body: some View {
        Screen {
            BrowserBar(browser: tab.browser)
        } content: {
            VStack(spacing: 0) {
                ForEach(tab.interruptedCopies) { copy in
                    InterruptedNotice(tab: tab, copy: copy)
                }
                FolderContent(tab: tab, browser: tab.browser)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                BrowserFooter(tab: tab, browser: tab.browser)
            }
        }
    }
}

// MARK: - Top bar

struct BrowserBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Bindable var browser: BrowserModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        BarGroup {
            BarIconButton(glyph: .back, label: "Back") { browser.goBack() }
                .disabled(!browser.canGoBack)
            BarIconButton(glyph: .forward, label: "Forward") { browser.goForward() }
                .disabled(!browser.canGoForward)
        }
        PathBar(browser: browser)
            .layoutPriority(-1)
        Spacer(minLength: 8)
        TransfersToggle()
        BarGroup {
            BarIconButton(glyph: .newFolder, label: "New Folder") {
                Task { _ = await browser.newFolder(undoManager: undoManager) }
            }
            .disabled(browser.searchResults != nil)
            SortMenu(browser: browser)
        }
        BarGroup {
            BarIconButton(glyph: .list, label: "View as List", isOn: model.settings.viewMode == .list) { model.settings.viewMode = .list }
            BarIconButton(glyph: .grid, label: "View as Icons", isOn: model.settings.viewMode == .icons) { model.settings.viewMode = .icons }
        }
        BarSearchField(text: $browser.searchText, prompt: "Search", focus: $searchFocused)
            .help("Search this folder and the folders inside it (⌘F)")
            .accessibilityLabel("Search this folder")
            .onChange(of: browser.focusSearchRequest) { searchFocused = true }
    }
}

/// Where you are, as clickable steps in a capsule that fits its content: "Internal storage › DCIM › Camera".
/// Steps collapse into "…" when the window is narrow.
struct PathBar: View {
    let browser: BrowserModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            steps(limit: nil)
            steps(limit: 2)
            steps(limit: 1)
            steps(limit: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Path")
    }

    private func steps(limit: Int?) -> some View {
        let trail = browser.location?.trail ?? []
        let hidden = limit.map { max(0, trail.count - $0) } ?? 0
        return HStack(spacing: 2) {
            PathStep(title: browser.currentStorage?.displayName ?? "Phone", isCurrent: trail.isEmpty) { browser.goToTrail(count: 0) }
            if hidden > 0 {
                separator
                PathStep(title: "…", isCurrent: false) { browser.goToTrail(count: hidden) }
                    .help(trail.prefix(hidden).map(\.name).joined(separator: " › "))
            }
            ForEach(Array(trail.enumerated()).dropFirst(hidden), id: \.offset) { index, step in
                separator
                PathStep(title: step.name, isCurrent: index == trail.count - 1) { browser.goToTrail(count: index + 1) }
            }
        }
        .padding(.horizontal, Metrics.barGroupInset)
        .frame(height: Metrics.barControlHeight)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }

    private var separator: some View {
        Image(systemName: Glyph.chevronRight.symbolName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

private struct PathStep: View {
    let title: String
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(isCurrent ? .headline : .body)
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .lineLimit(1)
        }
        .buttonStyle(BarButtonStyle())
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

struct SortMenu: View {
    @Bindable var browser: BrowserModel

    var body: some View {
        Menu {
            ForEach(SortKey.allCases) { key in
                Button {
                    if browser.sortKey == key { browser.ascending.toggle() } else {
                        browser.sortKey = key
                        browser.ascending = key == .name || key == .kind
                    }
                } label: {
                    if browser.sortKey == key {
                        Label(key.label, systemImage: browser.ascending ? "chevron.up" : "chevron.down")
                    } else {
                        Text(key.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: Glyph.sort.symbolName)
                    .font(.system(size: 14, weight: .medium))
                Image(systemName: Glyph.chevronDown.symbolName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(BarButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort by \(browser.sortKey.label.lowercased())")
        .accessibilityLabel("Sort")
        .accessibilityValue("\(browser.sortKey.label), \(browser.ascending ? "ascending" : "descending")")
    }
}

// MARK: - Content and footer

struct FolderContent: View {
    @Environment(AppModel.self) private var model
    let tab: DeviceTab
    let browser: BrowserModel

    var body: some View {
        ZStack {
            if browser.loadState == .loading, browser.rows.isEmpty {
                LoadingFolder(waiting: browser.waitingForPhone)
            } else if case let .failed(message) = browser.loadState {
                InlineMessage(glyph: .warning, title: "Couldn't open this folder", message: message) {
                    Button("Try Again") { browser.reload(refresh: true) }
                }
            } else {
                Group {
                    switch model.settings.viewMode {
                    case .list: FileListView(app: model, browser: browser)
                    case .icons: FileGridView(app: model, browser: browser)
                    }
                }
                if browser.loadState == .loaded, browser.rows.isEmpty {
                    if browser.searchResults != nil {
                        if !browser.isSearching {
                            InlineMessage(glyph: .search, title: "No matches", message: "Nothing here or in the folders inside is named like “\(browser.searchText)”.") { EmptyView() }
                                .allowsHitTesting(false)
                        }
                    } else {
                        InlineMessage(glyph: .folder, title: "This folder is empty", message: "Drag files here from Finder to copy them to the phone.") { EmptyView() }
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }
}

/// A copy to the phone that stopped part-way, shown above the files until it's dealt with.
struct InterruptedNotice: View {
    let tab: DeviceTab
    let copy: InterruptedCopy

    var body: some View {
        HStack(spacing: 12) {
            GlyphView(.warning, size: 16, color: Palette.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text("A copy to this phone stopped part-way")
                    .font(.headline)
                Text("\(copy.displayPath) may be incomplete on the phone.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Keep") { tab.dismissInterruptedCopy(copy) }
            Button("Remove if Incomplete") { Task { await tab.cleanUpInterruptedCopy(copy) } }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Palette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .padding(.horizontal, Metrics.contentInset)
        .padding(.bottom, 8)
    }
}

struct BrowserFooter: View {
    let tab: DeviceTab
    let browser: BrowserModel

    var body: some View {
        HStack(spacing: 8) {
            Text(summary)
                .monospacedDigit()
            if browser.isSearching {
                ProgressView().controlSize(.mini)
                Text("Searching")
            }
            Spacer(minLength: 8)
            if let storage = browser.currentStorage {
                Text("\(ByteFormat.size(storage.free)) free of \(ByteFormat.size(storage.capacity))")
                    .monospacedDigit()
                CapacityBar(fraction: storage.usedFraction)
                    .frame(width: 64)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, Metrics.contentInset)
        .frame(height: 28)
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        let count = browser.rows.count
        let selected = browser.selection.count
        var text = browser.searchResults != nil ? ByteFormat.count(count, "match", "matches") : ByteFormat.count(count, "item")
        if selected > 0 {
            let bytes = browser.selectedObjects.filter { !$0.isFolder }.reduce(UInt64(0)) { $0 + $1.size }
            text += ", \(selected.formatted()) selected"
            if bytes > 0 { text += " (\(ByteFormat.size(bytes)))" }
        }
        return text
    }
}
