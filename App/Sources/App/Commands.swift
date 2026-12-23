import AppKit
import SwiftUI
import TetherfileCore

/// Every command in the menu bar, with its shortcut. Buttons and keys in the window call the same model methods.
struct TetherfileCommands: Commands {
    let model: AppModel
    @Environment(\.undoManager) private var undoManager

    private var browser: BrowserModel? { model.currentBrowser }
    private var hasSelection: Bool { !(browser?.selectedObjects.isEmpty ?? true) }
    private var singleSelection: ObjectInfo? {
        guard let selected = browser?.selectedObjects, selected.count == 1 else { return nil }
        return selected.first
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Folder") { Task { _ = await browser?.newFolder(undoManager: NSApp.keyWindow?.undoManager) } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(browser == nil || browser?.searchResults != nil)
            Divider()
            Button("Copy to Mac…") { model.copySelectionToMacChoosingFolder() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!hasSelection)
            Button("Copy Files to Phone…") { model.uploadChoosingFiles() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(browser == nil)
            Button("Import Photos…") { model.beginImport() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(model.selectedTab?.status != .ready)
            Divider()
            Button("Quick Look") { model.quickLookSelection() }
                .keyboardShortcut("y")
                .disabled(!(browser?.selectedObjects.contains { !$0.isFolder } ?? false))
            Divider()
            Button("Disconnect Phone") { if let tab = model.selectedTab { model.eject(tab) } }
                .keyboardShortcut("e")
                .disabled(model.selectedTab?.status != .ready && model.selectedTab?.status != .locked)
        }

        CommandGroup(replacing: .pasteboard) {
            Button("Copy") { model.copySelection() }
                .keyboardShortcut("c")
                .disabled(!hasSelection || NSApp.keyWindow?.firstResponder is NSText)
            Button("Paste") { model.paste() }
                .keyboardShortcut("v")
                .disabled(!model.canPaste || NSApp.keyWindow?.firstResponder is NSText)
            Button("Rename") { browser?.renameRequest += 1 }
                .disabled(singleSelection == nil || browser?.searchResults != nil)
            Button("Delete…") { model.confirmDeleteSelection() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!hasSelection)
            Button("Select All") {
                if let field = NSApp.keyWindow?.firstResponder as? NSText {
                    field.selectAll(nil)
                } else if let browser {
                    browser.selection = Set(browser.rows.map(\.id))
                }
            }
            .keyboardShortcut("a")
        }

        CommandGroup(after: .textEditing) {
            Button("Find in This Folder") { browser?.focusSearchRequest += 1 }
                .keyboardShortcut("f")
                .disabled(browser == nil)
        }

        CommandGroup(before: .toolbar) {
            Picker("View", selection: Binding(get: { model.settings.viewMode }, set: { model.settings.viewMode = $0 })) {
                Text("as List").tag(ViewMode.list).keyboardShortcut("1")
                Text("as Icons").tag(ViewMode.icons).keyboardShortcut("2")
            }
            .pickerStyle(.inline)
            Menu("Sort By") {
                ForEach(SortKey.allCases) { key in
                    Button(key.label + (browser?.sortKey == key ? (browser?.ascending == true ? " ↑" : " ↓") : "")) {
                        guard let browser else { return }
                        if browser.sortKey == key { browser.ascending.toggle() } else { browser.sortKey = key; browser.ascending = key == .name || key == .kind }
                    }
                }
            }
            .disabled(browser == nil)
            Toggle("Show Hidden Files", isOn: Binding(get: { model.settings.showHiddenFiles }, set: {
                model.settings.showHiddenFiles = $0
                model.tabs.forEach { $0.browser.hiddenSettingChanged() }
            }))
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Divider()
            Toggle("Show Transfers", isOn: Binding(get: { model.showTransfers }, set: { model.showTransfers = $0 }))
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Refresh") { browser?.refresh() }
                .keyboardShortcut("r")
                .disabled(browser == nil)
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { browser?.goBack() }
                .keyboardShortcut("[")
                .disabled(!(browser?.canGoBack ?? false))
            Button("Forward") { browser?.goForward() }
                .keyboardShortcut("]")
                .disabled(!(browser?.canGoForward ?? false))
            Button("Enclosing Folder") { browser?.goUp() }
                .keyboardShortcut(.upArrow)
                .disabled(!(browser?.canGoUp ?? false))
            Button("Open") {
                if let folder = singleSelection, folder.isFolder { browser?.open(folder) } else { model.quickLookSelection() }
            }
            .keyboardShortcut(.downArrow)
            .disabled(singleSelection == nil)
            Divider()
            ForEach(browser?.storages ?? []) { storage in
                Button(storage.displayName) { browser?.open(storage: storage) }
            }
            if let places = browser?.places, !places.isEmpty {
                Divider()
                ForEach(places) { place in
                    Button(place.name) { browser?.go(to: place.location) }
                }
            }
            Divider()
            Button("Next Phone") { model.selectNextTab(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(model.tabs.count < 2)
            Button("Previous Phone") { model.selectNextTab(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(model.tabs.count < 2)
        }

        CommandMenu("Transfers") {
            Button("Pause All") { model.queue.pauseAll() }
                .disabled(!model.queue.items.contains { $0.canPause })
            Button("Resume All") { model.queue.resumeAll() }
                .disabled(!model.queue.items.contains { $0.canResume })
            Button("Retry Failed") { model.queue.items.filter { if case .failed = $0.state { return true } else { return false } }.forEach(model.queue.retry) }
                .disabled(!model.queue.items.contains { if case .failed = $0.state { return true } else { return false } })
            Divider()
            Button("Clear Finished") { model.queue.clearFinished() }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(!model.queue.items.contains { $0.state.isFinished })
        }

        #if DEBUG
        DebugCommands(model: model)
        #endif
    }
}
