import AppKit
import Foundation
import Quartz
import TetherfileCore
import UniformTypeIdentifiers

/// The commands behind menus, buttons, keys and drags.
extension AppModel {
    // MARK: - To the Mac

    func copyToMac(_ objects: [ObjectInfo], from browser: BrowserModel, into folder: URL) {
        guard let session = browser.session, let location = browser.location, !objects.isEmpty else { return }
        // Search results can come from different folders: queue each with its own folder path.
        var byFolder: [[String]: [ObjectInfo]] = [:]
        for object in objects {
            let path = browser.searchEntry(for: object.id).map { location.names + $0.relativeDirectory } ?? location.names
            byFolder[path, default: []].append(object)
        }
        for (path, group) in byFolder {
            queue.download(group, from: session, folderPath: path, to: .folder(folder))
        }
        showTransfers = true
    }

    func copySelectionToMacChoosingFolder() {
        guard let browser = currentBrowser, !browser.selectedObjects.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.message = "Choose where to copy \(ByteFormat.count(browser.selectedObjects.count, "item")) from \(selectedTab?.name ?? "the phone")."
        panel.directoryURL = downloadsFolder()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        copyToMac(browser.selectedObjects, from: browser, into: url)
    }

    // MARK: - To the phone

    func upload(_ urls: [URL], to folder: FolderRef? = nil, in browser: BrowserModel) {
        guard let session = browser.session, let location = browser.location, !urls.isEmpty else { return }
        var target = location.folder
        var path = location.names
        if let folder, folder != location.folder, let object = browser.rows.first(where: { $0.id == folder.folderID }) {
            target = folder
            path = location.names + [object.name]
        }
        let items = queue.upload(urls, to: target, folderPath: path, storageName: browser.currentStorage?.displayName ?? "Phone", session: session)
        showTransfers = true
        watch(items, refreshing: target, in: browser)
    }

    func uploadChoosingFiles() {
        guard let browser = currentBrowser else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Copy to Phone"
        panel.message = "Choose files or folders to copy to \(browser.location.map { ([browser.currentStorage?.displayName ?? ""] + $0.names).joined(separator: " › ") } ?? "the phone")."
        guard panel.runModal() == .OK else { return }
        upload(panel.urls, in: browser)
    }

    /// Lists the folder again as each copy to the phone finishes.
    private func watch(_ items: [TransferItem], refreshing folder: FolderRef, in browser: BrowserModel) {
        Task { [weak browser] in
            var pending = items
            while !pending.isEmpty {
                try? await Task.sleep(for: .milliseconds(400))
                let finished = pending.filter { $0.state.isFinished }
                if !finished.isEmpty { browser?.didChange(folder) }
                pending.removeAll { $0.state.isFinished }
            }
        }
    }

    // MARK: - Clipboard

    /// Copy: phone items go on Tetherfile's own clipboard (to paste into another folder or phone), and their
    /// names on the general pasteboard as text.
    func copySelection() {
        guard let browser = currentBrowser, let tab = selectedTab, let location = browser.location else { return }
        let objects = browser.selectedObjects
        guard !objects.isEmpty else { return }
        clipboard = PhoneClipboard(deviceID: tab.id, objects: objects, folderPath: location.names)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(objects.map(\.name).joined(separator: "\n"), forType: .string)
        clipboardChangeCount = pasteboard.changeCount
    }

    var canPaste: Bool {
        guard currentBrowser != nil else { return false }
        if clipboard != nil, NSPasteboard.general.changeCount == clipboardChangeCount { return true }
        return NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    /// Paste: files copied in Finder go to the phone; items copied from a phone are copied here through a
    /// temporary folder on the Mac.
    func paste() {
        guard let browser = currentBrowser else { return }
        let pasteboard = NSPasteboard.general
        if let clipboard, pasteboard.changeCount == clipboardChangeCount {
            copyPhoneItems(clipboard, into: browser, folder: nil)
            return
        }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        upload(urls, in: browser)
    }

    /// Copies phone items to another folder or phone, through a temporary folder on the Mac.
    func copyPhoneItems(_ clip: PhoneClipboard, into browser: BrowserModel, folder: FolderRef?) {
        guard let source = tab(clip.deviceID)?.session else {
            alert = AppAlert(title: "Can't paste", message: "The phone these items were copied from isn't connected any more.")
            return
        }
        let staging = folders.caches.appendingPathComponent("Staging", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let downloads = queue.download(clip.objects, from: source, folderPath: clip.folderPath, to: .folder(staging))
        showTransfers = true
        Task { [weak self, weak browser] in
            while downloads.contains(where: { !$0.state.isFinished }) { try? await Task.sleep(for: .milliseconds(300)) }
            guard let self, let browser else { return }
            let ready = downloads.filter { $0.state == .done }.compactMap(\.resultURL)
            if !ready.isEmpty { self.upload(ready, to: folder, in: browser) }
            // The staged copies go once the uploads have read them.
            let uploads = self.queue.items.suffix(ready.count)
            while uploads.contains(where: { !$0.state.isFinished }) { try? await Task.sleep(for: .milliseconds(300)) }
            try? FileManager.default.removeItem(at: staging)
        }
    }

    // MARK: - Delete

    /// Asks first, with the count: deleting on a phone is permanent.
    func confirmDeleteSelection() {
        guard let browser = currentBrowser, let tab = selectedTab else { return }
        let objects = browser.selectedObjects
        guard !objects.isEmpty else { return }
        let alert = NSAlert()
        let folders = objects.filter(\.isFolder).count
        if objects.count == 1, let only = objects.first {
            alert.messageText = "Delete “\(only.name)” from \(tab.name)?"
        } else {
            alert.messageText = "Delete \(ByteFormat.count(objects.count, "item")) from \(tab.name)?"
        }
        var info = "Deleting on the phone is permanent. Nothing goes to a bin."
        if folders > 0 { info += folders == 1 && objects.count == 1 ? " Everything in the folder is deleted too." : " Everything in the folders is deleted too." }
        alert.informativeText = info
        alert.alertStyle = .warning
        let delete = alert.addButton(withTitle: objects.count == 1 ? "Delete" : "Delete \(objects.count.formatted())")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        delete.keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await browser.delete(objects) }
    }

    // MARK: - Quick Look

    func quickLookSelection() {
        guard let browser = currentBrowser, let session = browser.session else { return }
        let files = browser.selectedObjects.filter { !$0.isFolder }
        guard !files.isEmpty else { return }
        previews.fetch(files, from: session) { urls in
            QuickLookController.shared.show(urls)
        }
    }

    // MARK: - Import Photos

    func beginImport() {
        guard let tab = selectedTab, tab.status == .ready else { return }
        let model = ImportModel(tab: tab, folders: folders)
        importing = model
        Task { await model.scan() }
    }
}

/// Items copied from a phone, waiting to be pasted.
struct PhoneClipboard {
    var deviceID: DeviceID
    var objects: [ObjectInfo]
    var folderPath: [String]
}

/// Shows local copies of phone files in Quick Look. The app delegate takes control of the panel.
@MainActor
final class QuickLookController: NSObject, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookController()
    private(set) var urls: [URL] = []

    func show(_ urls: [URL]) {
        self.urls = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls[index] as NSURL
    }
}
