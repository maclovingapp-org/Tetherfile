import SwiftUI
import TetherfileCore

/// The main window: a translucent frame with the phones, storage and places in an always-visible sidebar, and the
/// selected phone in one opaque rounded container. Each screen draws its own top bar inside the container.
struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            AppSidebar()
                .frame(width: Metrics.sidebarWidth)
            ContentContainer {
                VStack(spacing: 0) {
                    Group {
                        if let tab = model.selectedTab {
                            DeviceView(tab: tab)
                                .id(tab.id)
                        } else {
                            NoDevicePage()
                        }
                    }
                }
            }
            .padding([.top, .trailing, .bottom], Metrics.containerMargin)
        }
        .ignoresSafeArea()
        .containerBackground(for: .window) { WindowMaterial() }
        .sheet(item: $model.importing) { importing in
            ImportSheet(importing: importing)
        }
        .alert(model.alert?.title ?? "", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: {
            Text(model.alert?.message ?? "")
        }
        .overlay(alignment: .bottomTrailing) {
            if let fetch = model.previews.fetching {
                PreviewFetchBadge(fetch: fetch) { model.previews.cancel() }
                    .padding(Metrics.containerMargin + Metrics.contentInset)
            }
        }
    }
}

// MARK: - Screen scaffold

/// One screen inside the container: its top bar, then its content, with the transfers inspector beside the
/// content when it's open. The inspector's width is reserved in the layout, never laid over the content.
struct Screen<Bar: View, Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var bar: Bar
    @ViewBuilder var content: Content

    var body: some View {
        let showInspector = model.showTransfers && !model.queue.items.isEmpty
        VStack(spacing: 0) {
            TopBar { bar }
            HStack(spacing: Metrics.inspectorGutter) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showInspector {
                    InspectorPanel { TransfersInspector() }
                        .padding([.trailing, .bottom], Metrics.containerMargin)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(Motion.respecting(Motion.standard), value: showInspector)
        }
    }
}

/// The transfers button in the top bar: shows and hides the transfers inspector, with the number in progress.
struct TransfersToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let active = model.queue.activeItems.count
        if !model.queue.items.isEmpty {
            BarGroup {
                Button {
                    model.showTransfers.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: Glyph.transfers.symbolName)
                            .font(.system(size: 14, weight: .medium))
                        if active > 0 {
                            Text(active.formatted())
                                .monospacedDigit()
                        }
                    }
                }
                .buttonStyle(BarButtonStyle(isOn: model.showTransfers))
                .help("Show or hide transfers (⌥⌘T)")
                .accessibilityLabel(model.showTransfers ? "Hide transfers" : "Show transfers")
                .accessibilityValue(active > 0 ? "\(active) in progress" : "")
            }
        }
    }
}

// MARK: - Sidebar

/// Phones, then the selected phone's storage and places. Always visible, drawn directly (no List), with Import
/// Photos and Disconnect pinned at the bottom.
struct AppSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SidebarHeading(title: "Phones")
                if model.tabs.isEmpty {
                    Text("No phone connected")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, Metrics.sidebarRowPadding)
                        .frame(height: Metrics.sidebarRowHeight)
                }
                ForEach(model.tabs) { tab in
                    PhoneRow(tab: tab, isSelected: model.selectedTab?.id == tab.id)
                }
                if let tab = model.selectedTab, tab.status == .ready {
                    StorageSection(browser: tab.browser)
                }
            }
            .padding(.horizontal, Metrics.sidebarInset)
            .padding(.top, Metrics.trafficLightsInset)
            .padding(.bottom, Metrics.sidebarInset)
        }
        .scrollIndicators(.automatic)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let tab = model.selectedTab, tab.status == .ready {
                SidebarActions(tab: tab)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }
}

private struct PhoneRow: View {
    @Environment(AppModel.self) private var model
    let tab: DeviceTab
    let isSelected: Bool

    var body: some View {
        SidebarRow(glyph: tab.isTablet ? .tablet : .phone, title: tab.name, isSelected: isSelected,
                   tint: tab.status == .ready || tab.status == .connecting ? nil : statusColor) {
            model.selectedTabID = tab.id
        } trailing: {
            if tab.status == .ready, tab.totalCapacity > 0 {
                Text("\(Int((tab.usedFraction * 100).rounded()))%")
            } else if tab.status != .ready {
                Text(tab.status.label)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }
        }
        .help(tab.status == .ready ? "\(tab.name), \(tab.subtitle)" : "\(tab.name): \(tab.status.label)")
        .accessibilityValue(tab.status == .ready ? "\(Int((tab.usedFraction * 100).rounded())) percent of storage used" : tab.status.label)
        .contextMenu {
            if closable {
                Button("Close \(tab.name)") { model.closeTab(tab) }
            }
            if tab.status == .ready || tab.status == .locked {
                Button("Disconnect") { model.eject(tab) }
            }
        }
    }

    private var closable: Bool {
        switch tab.status {
        case .unplugged, .ejected, .failed, .chargingOnly: true
        default: false
        }
    }

    private var statusColor: Color {
        switch tab.status {
        case .ready, .ejected, .connecting: Palette.secondaryLabel
        case .locked, .chargingOnly, .busy: Palette.warning
        case .failed, .unplugged: Palette.danger
        }
    }
}

private struct StorageSection: View {
    let browser: BrowserModel

    var body: some View {
        if !browser.storages.isEmpty {
            SidebarHeading(title: "Storage")
            ForEach(browser.storages) { storage in
                SidebarRow(glyph: storage.kind == .removable ? .sdCard : .storage, title: storage.displayName,
                           isSelected: browser.location?.storageID == storage.id && browser.location?.trail.isEmpty == true) {
                    browser.open(storage: storage)
                } trailing: {
                    Text(ByteFormat.size(storage.free))
                }
                .help("\(storage.displayName): \(ByteFormat.size(storage.free)) free of \(ByteFormat.size(storage.capacity))")
                .accessibilityValue("\(ByteFormat.size(storage.free)) free")
            }
        }
        if !browser.places.isEmpty {
            SidebarHeading(title: "Places")
            ForEach(browser.places) { place in
                SidebarRow(glyph: place.glyph, title: place.name, isSelected: browser.location == place.location) {
                    browser.go(to: place.location)
                }
            }
        }
    }
}

/// The selected phone's two actions, pinned below the scrolling sidebar.
private struct SidebarActions: View {
    @Environment(AppModel.self) private var model
    let tab: DeviceTab

    var body: some View {
        VStack(spacing: 8) {
            Button {
                model.beginImport()
            } label: {
                Label("Import Photos", systemImage: Glyph.camera.symbolName)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .help("Copy new photos and videos to the Mac (⇧⌘I)")
            Button {
                model.eject(tab)
            } label: {
                Label("Disconnect", systemImage: Glyph.eject.symbolName)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .help("End the session so the phone can be unplugged safely (⌘E)")
        }
        .padding(Metrics.sidebarInset)
    }
}

// MARK: - Quick Look fetch

struct PreviewFetchBadge: View {
    let fetch: PreviewFetcher.Fetch
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            GlyphView(.eye, size: 16, color: Palette.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Getting “\(fetch.name)” for Quick Look")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ProgressView(value: fetch.fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 220)
            }
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(14)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
