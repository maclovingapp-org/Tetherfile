import AppKit
import TetherfileCore
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// A phone item dragged inside Tetherfile (to another phone's folder).
    static let tetherfileObject = NSPasteboard.PasteboardType("com.macloving.tetherfile.object")
}

/// What a dragged phone item is, for the promise writer and for drops inside the app.
struct PromiseInfo: Codable, Sendable {
    var deviceID: DeviceID
    var object: ObjectInfo
    var folderPath: [String]
}

/// A file promise for one phone item: Finder gets the file when the copy has finished and been checked.
final class PhoneFilePromise: NSFilePromiseProvider {
    var info: PromiseInfo? { userInfo as? PromiseInfo }

    convenience init(info: PromiseInfo, delegate: NSFilePromiseProviderDelegate) {
        let type: String = info.object.isFolder
            ? UTType.folder.identifier
            : (UTType(filenameExtension: info.object.fileExtension)?.identifier ?? UTType.data.identifier)
        self.init(fileType: type, delegate: delegate)
        userInfo = info
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.tetherfileObject]
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .tetherfileObject ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .tetherfileObject, let info { return try? JSONEncoder().encode(info) }
        return super.pasteboardPropertyList(forType: type)
    }
}

/// Writes promised files by queueing a download to exactly where Finder asked.
final class PromiseWriter: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()
    nonisolated(unsafe) weak var app: AppModel?

    init(app: AppModel) {
        self.app = app
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? PromiseInfo)?.object.name ?? "File"
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let info = filePromiseProvider.userInfo as? PromiseInfo else {
            completionHandler(DeviceError.notFound)
            return
        }
        let done = Completion(completionHandler)
        Task { @MainActor [weak self] in
            guard let app = self?.app, let session = app.tab(info.deviceID)?.session else {
                done.call(DeviceError.disconnected)
                return
            }
            app.queue.download([info.object], from: session, folderPath: info.folderPath, to: .exact(url)) { result in
                // Finder shows the file only once this is called: after the copy is complete and checked.
                if case let .failure(error) = result { done.call(error) } else { done.call(nil) }
            }
            app.showTransfers = true
        }
    }

    final class Completion: @unchecked Sendable {
        private let handler: ((any Error)?) -> Void
        init(_ handler: @escaping ((any Error)?) -> Void) { self.handler = handler }
        func call(_ error: (any Error)?) { handler(error) }
    }
}

/// Shared by the list and the grid: what a drop onto the browser does.
@MainActor
enum BrowserDrop {
    /// Files from Finder go to the phone; phone items from another phone are copied across.
    static func accept(_ pasteboard: NSPasteboard, onto folder: ObjectInfo?, app: AppModel, browser: BrowserModel) -> Bool {
        let target = folder.map { FolderRef(storageID: $0.storageID, folderID: $0.id) }
        if let items = pasteboard.pasteboardItems?.compactMap({ $0.data(forType: .tetherfileObject) }), !items.isEmpty {
            let infos = items.compactMap { try? JSONDecoder().decode(PromiseInfo.self, from: $0) }
            guard let first = infos.first, first.deviceID != browser.tab?.id else { return false }
            app.copyPhoneItems(PhoneClipboard(deviceID: first.deviceID, objects: infos.map(\.object), folderPath: first.folderPath), into: browser, folder: target)
            return true
        }
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        app.upload(urls, to: target, in: browser)
        return true
    }

    static func canAccept(_ info: any NSDraggingInfo, browser: BrowserModel) -> Bool {
        let pasteboard = info.draggingPasteboard
        if let data = pasteboard.pasteboardItems?.first?.data(forType: .tetherfileObject),
           let decoded = try? JSONDecoder().decode(PromiseInfo.self, from: data) {
            return decoded.deviceID != browser.tab?.id && browser.searchResults == nil
        }
        return browser.searchResults == nil && pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
}

/// Context menu items shared by the list and the grid.
@MainActor
enum BrowserMenu {
    static func build(_ menu: NSMenu, app: AppModel, browser: BrowserModel, target: AnyObject) {
        menu.removeAllItems()
        let selected = browser.selectedObjects
        func add(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            menu.addItem(item)
        }
        if selected.isEmpty {
            add("New Folder", #selector(BrowserActions.newFolder), key: "n", modifiers: [.command, .shift], enabled: browser.searchResults == nil)
            add("Paste", #selector(BrowserActions.paste), key: "v", enabled: app.canPaste)
            menu.addItem(.separator())
            add("Copy Files to Phone…", #selector(BrowserActions.uploadFiles), key: "u", modifiers: [.command, .shift])
            add("Refresh", #selector(BrowserActions.refresh), key: "r")
            return
        }
        if selected.count == 1, let only = selected.first, only.isFolder {
            add("Open", #selector(BrowserActions.openSelection), key: "\u{F701}")
        }
        if browser.searchResults != nil, selected.count == 1 {
            add("Show in Folder", #selector(BrowserActions.revealInFolder))
        }
        add("Quick Look", #selector(BrowserActions.quickLook), key: "y", enabled: selected.contains { !$0.isFolder })
        menu.addItem(.separator())
        add("Copy to Mac…", #selector(BrowserActions.copyToMac), key: "d", modifiers: [.command, .shift])
        add("Copy to Downloads", #selector(BrowserActions.copyToDownloads))
        add("Copy", #selector(BrowserActions.copyItems), key: "c")
        menu.addItem(.separator())
        add("Rename", #selector(BrowserActions.rename), enabled: selected.count == 1 && browser.searchResults == nil)
        add(selected.count == 1 ? "Delete…" : "Delete \(selected.count.formatted()) Items…", #selector(BrowserActions.delete), key: "\u{8}")
    }
}

/// The actions behind context menus and keys in the list and grid.
@MainActor
@objc protocol BrowserActions {
    func newFolder()
    func paste()
    func uploadFiles()
    func refresh()
    func openSelection()
    func revealInFolder()
    func quickLook()
    func copyToMac()
    func copyToDownloads()
    func copyItems()
    func rename()
    func delete()
}

/// The shared implementation of `BrowserActions`.
@MainActor
class BrowserActionTarget: NSObject, BrowserActions {
    let app: AppModel
    let browser: BrowserModel
    weak var undoSource: NSResponder?

    init(app: AppModel, browser: BrowserModel) {
        self.app = app
        self.browser = browser
    }

    private var undoManager: UndoManager? { undoSource?.undoManager }

    func newFolder() { Task { _ = await browser.newFolder(undoManager: undoManager) } }
    func paste() { app.paste() }
    func uploadFiles() { app.uploadChoosingFiles() }
    func refresh() { browser.refresh() }
    func openSelection() {
        let selected = browser.selectedObjects
        if selected.count == 1, let only = selected.first, only.isFolder { browser.open(only) } else { app.quickLookSelection() }
    }
    func revealInFolder() {
        guard let only = browser.selectedObjects.first, let entry = browser.searchEntry(for: only.id) else { return }
        browser.reveal(entry)
    }
    func quickLook() { app.quickLookSelection() }
    func copyToMac() { app.copySelectionToMacChoosingFolder() }
    func copyToDownloads() { app.copyToMac(browser.selectedObjects, from: browser, into: app.downloadsFolder()) }
    func copyItems() { app.copySelection() }
    func rename() { browser.renameRequest += 1 }
    func delete() { app.confirmDeleteSelection() }
}
