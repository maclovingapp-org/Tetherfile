import AppKit
import Foundation
import Observation
import TetherfileCore

/// Where the browser is: a storage and the folders below its top.
struct Location: Hashable {
    var storageID: UInt32
    var trail: [PathComponent]

    var folder: FolderRef { trail.last?.folder ?? .root(storageID) }
    var names: [String] { trail.map(\.name) }
}

enum SortKey: String, CaseIterable, Identifiable {
    case name, date, size, kind
    var id: String { rawValue }
    var label: String {
        switch self {
        case .name: "Name"
        case .date: "Date Modified"
        case .size: "Size"
        case .kind: "Kind"
        }
    }
}

enum ViewMode: String {
    case list, icons
}

/// A shortcut in the sidebar to a well-known folder, when the phone has it.
struct Place: Identifiable, Hashable {
    var name: String
    var glyph: Glyph
    var location: Location
    var id: String { "\(location.storageID)/\(location.names.joined(separator: "/"))" }
}

/// The file browser for one device.
@MainActor
@Observable
final class BrowserModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    @ObservationIgnored weak var tab: DeviceTab?
    var storages: [StorageInfo] = []
    private(set) var location: Location?
    private(set) var items: [ObjectInfo] = []
    private(set) var loadState: LoadState = .idle
    /// Shown while a big transfer holds the phone and a listing is waiting its turn.
    private(set) var waitingForPhone = false
    var sortKey: SortKey = .name { didSet { resort() } }
    var ascending = true { didSet { resort() } }
    private(set) var displayed: [ObjectInfo] = []
    var selection: Set<ObjectID> = []
    private(set) var places: [Place] = []

    var searchText = "" { didSet { if searchText != oldValue { scheduleSearch() } } }
    private(set) var searchResults: [DeviceSession.WalkEntry]?
    private(set) var isSearching = false
    /// Set by a menu command so the search field takes focus.
    var focusSearchRequest = 0
    /// Set by a menu command so the list starts editing the selected name.
    var renameRequest = 0

    private var back: [Location] = []
    private var forward: [Location] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    var session: DeviceSession? { tab?.session }
    var showHidden: Bool { UserDefaults.standard.bool(forKey: SettingsKey.showHiddenFiles) }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var canGoUp: Bool { !(location?.trail.isEmpty ?? true) }
    var currentStorage: StorageInfo? { storages.first { $0.id == location?.storageID } }

    var selectedObjects: [ObjectInfo] {
        if let searchResults { return searchResults.map(\.object).filter { selection.contains($0.id) } }
        return displayed.filter { selection.contains($0.id) }
    }

    /// What the list shows: the folder, or search results.
    var rows: [ObjectInfo] {
        if let searchResults { return searchResults.map(\.object) }
        return displayed
    }

    func searchEntry(for id: ObjectID) -> DeviceSession.WalkEntry? {
        searchResults?.first { $0.object.id == id }
    }

    func reset() {
        loadTask?.cancel()
        searchTask?.cancel()
        location = nil
        items = []
        displayed = []
        selection = []
        searchResults = nil
        loadState = .idle
        back = []
        forward = []
        places = []
    }

    func start(with storages: [StorageInfo]) {
        self.storages = storages
        if let location, storages.contains(where: { $0.id == location.storageID }) {
            reload()
        } else if let first = storages.first {
            go(to: Location(storageID: first.id, trail: []), remember: false)
        }
        Task { await findPlaces() }
    }

    // MARK: - Navigation

    func go(to destination: Location, remember: Bool = true) {
        if remember, let location, location != destination {
            back.append(location)
            forward.removeAll()
        }
        location = destination
        selection = []
        if !searchText.isEmpty { searchText = "" }
        searchResults = nil
        reload()
    }

    func open(storage: StorageInfo) {
        go(to: Location(storageID: storage.id, trail: []))
    }

    func open(_ object: ObjectInfo) {
        guard object.isFolder else { return }
        if let entry = searchEntry(for: object.id), let location {
            // A search result: its trail is relative to the folder searched.
            let ref = FolderRef(storageID: object.storageID, folderID: object.id)
            go(to: Location(storageID: location.storageID, trail: location.trail + entry.trail + [PathComponent(folder: ref, name: object.name)]))
            return
        }
        guard var next = location else { return }
        next.trail.append(PathComponent(folder: FolderRef(storageID: object.storageID, folderID: object.id), name: object.name))
        go(to: next)
    }

    /// Shows a search result's folder with the item selected.
    func reveal(_ entry: DeviceSession.WalkEntry) {
        guard let location else { return }
        go(to: Location(storageID: location.storageID, trail: location.trail + entry.trail))
        selection = [entry.object.id]
    }

    func goToTrail(count: Int) {
        guard var next = location, count <= next.trail.count else { return }
        next.trail = Array(next.trail.prefix(count))
        go(to: next)
    }

    func goBack() {
        guard let previous = back.popLast(), let location else { return }
        forward.append(location)
        self.location = previous
        selection = []
        searchResults = nil
        reload()
    }

    func goForward() {
        guard let next = forward.popLast(), let location else { return }
        back.append(location)
        self.location = next
        selection = []
        searchResults = nil
        reload()
    }

    func goUp() {
        guard let location, !location.trail.isEmpty else { return }
        let child = location.trail.last?.folder.folderID
        goToTrail(count: location.trail.count - 1)
        if let child { selection = [child] }
    }

    // MARK: - Loading

    func reload(refresh: Bool = false) {
        guard let session, let location else { return }
        loadTask?.cancel()
        let folder = location.folder
        if !refresh, let cached = session.cachedChildren(of: folder) {
            apply(cached)
            loadState = .loaded
            return
        }
        loadState = .loading
        waitingForPhone = false
        loadTask = Task { [weak self] in
            // If the phone is busy with a transfer chunk, say so after a moment rather than look stuck.
            let waiting = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.8))
                if !Task.isCancelled { self?.waitingForPhone = true }
            }
            defer { waiting.cancel() }
            do {
                let items = try await session.children(of: folder, refresh: refresh)
                guard let self, !Task.isCancelled, self.location?.folder == folder else { return }
                self.apply(items)
                self.loadState = .loaded
                self.waitingForPhone = false
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.waitingForPhone = false
                if !session.isConnected { return }
                if let deviceError = error as? DeviceError, deviceError == .notFound, location.trail.count > 0 {
                    self.goToTrail(count: location.trail.count - 1)
                    return
                }
                self.loadState = .failed((error as? LocalizedError)?.errorDescription ?? "The phone didn't answer.")
            }
        }
    }

    func refresh() {
        guard let session else { return }
        session.invalidateAll()
        reload(refresh: true)
        Task { await tab?.refreshStorages() }
        if !searchText.isEmpty { scheduleSearch() }
    }

    /// Something in `folder` changed through Tetherfile: list it again if it's showing.
    func didChange(_ folder: FolderRef) {
        session?.invalidate(folder)
        if location?.folder == folder { reload(refresh: true) }
        Task { await tab?.refreshStorages() }
    }

    private func apply(_ items: [ObjectInfo]) {
        self.items = items
        resort()
        selection = selection.filter { id in displayed.contains { $0.id == id } }
    }

    private func resort() {
        let visible = showHidden ? items : items.filter { !$0.isHidden }
        displayed = visible.sorted(by: comparator)
    }

    func hiddenSettingChanged() { resort() }

    private var comparator: (ObjectInfo, ObjectInfo) -> Bool {
        let key = sortKey, ascending = ascending
        return { a, b in
            // Folders first, like Finder's option, which phones' folders-heavy trees read best with.
            if a.isFolder != b.isFolder { return a.isFolder }
            let order: ComparisonResult = switch key {
            case .name: a.name.localizedStandardCompare(b.name)
            case .date: (a.modified ?? .distantPast).compare(b.modified ?? .distantPast)
            case .size: a.size == b.size ? .orderedSame : (a.size < b.size ? .orderedAscending : .orderedDescending)
            case .kind: a.kind.label.localizedStandardCompare(b.kind.label)
            }
            if order == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    // MARK: - Search

    private func scheduleSearch() {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let session, let location else {
            searchResults = nil
            isSearching = false
            return
        }
        isSearching = true
        let hidden = showHidden
        searchTask = Task { [weak self] in
            // Wait for typing to pause, so every keystroke doesn't walk the phone.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.searchResults = []
            self?.selection = []
            var batch: [DeviceSession.WalkEntry] = []
            var lastFlush = Date()
            do {
                for try await entry in session.search(query, in: location.folder, includeHidden: hidden) {
                    batch.append(entry)
                    if Date().timeIntervalSince(lastFlush) > 0.15 {
                        self?.searchResults?.append(contentsOf: batch)
                        batch.removeAll()
                        lastFlush = Date()
                    }
                }
            } catch {}
            guard !Task.isCancelled else { return }
            self?.searchResults?.append(contentsOf: batch)
            self?.isSearching = false
        }
    }

    // MARK: - Places

    private func findPlaces() async {
        guard let session else { return }
        var found: [Place] = []
        let wanted: [(String, String, Glyph)] = [
            ("DCIM", "Camera", .camera), ("Download", "Downloads", .toMac), ("Pictures", "Pictures", .image),
            ("Movies", "Movies", .video), ("Music", "Music", .audio), ("Documents", "Documents", .document),
        ]
        for storage in storages {
            guard let top = try? await session.children(of: .root(storage.id)) else { continue }
            for (folderName, label, glyph) in wanted {
                guard let folder = top.first(where: { $0.isFolder && $0.name.caseInsensitiveCompare(folderName) == .orderedSame }) else { continue }
                var trail = [PathComponent(folder: FolderRef(storageID: storage.id, folderID: folder.id), name: folder.name)]
                if folderName == "DCIM", let camera = try? await session.children(of: trail[0].folder).first(where: { $0.isFolder && $0.name.caseInsensitiveCompare("Camera") == .orderedSame }) {
                    trail.append(PathComponent(folder: FolderRef(storageID: storage.id, folderID: camera.id), name: camera.name))
                }
                let suffix = storages.count > 1 && storage.kind == .removable ? " (SD card)" : ""
                found.append(Place(name: label + suffix, glyph: glyph, location: Location(storageID: storage.id, trail: trail)))
            }
        }
        places = found
    }

    // MARK: - Changes

    func newFolder(undoManager: UndoManager?) async -> ObjectInfo? {
        guard let session, let location else { return nil }
        let taken = Set(items.map { $0.name.lowercased() })
        let name = UniqueName.make("New Folder") { taken.contains($0.lowercased()) }
        do {
            let made = try await session.makeFolder(named: name, in: location.folder)
            didChange(location.folder)
            selection = [made.id]
            undoManager?.registerUndo(withTarget: self) { model in
                Task { @MainActor in await model.deleteIfEmpty(made, in: location.folder) }
            }
            undoManager?.setActionName("New Folder")
            return made
        } catch {
            report(error, doing: "make a new folder")
            return nil
        }
    }

    private func deleteIfEmpty(_ folder: ObjectInfo, in parent: FolderRef) async {
        guard let session else { return }
        let contents = (try? await session.children(of: FolderRef(storageID: folder.storageID, folderID: folder.id), refresh: true)) ?? [ObjectInfo]()
        guard contents.isEmpty else {
            tab?.app?.alert = AppAlert(title: "Can't undo New Folder", message: "“\(folder.name)” isn't empty any more.")
            return
        }
        try? await session.delete([folder])
        didChange(parent)
    }

    func rename(_ object: ObjectInfo, to newName: String, undoManager: UndoManager?) async {
        guard let session, newName != object.name, !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let parent = DeviceSession.parentFolder(of: object)
        do {
            try await session.rename(object, to: newName)
            didChange(parent)
            var renamed = object
            renamed.name = (try? DeviceSession.validated(newName)) ?? newName
            undoManager?.registerUndo(withTarget: self) { model in
                Task { @MainActor in await model.rename(renamed, to: object.name, undoManager: undoManager) }
            }
            undoManager?.setActionName("Rename")
        } catch {
            report(error, doing: "rename “\(object.name)”")
        }
    }

    /// Deletes for good, after the caller has confirmed with the count.
    func delete(_ objects: [ObjectInfo]) async {
        guard let session, !objects.isEmpty else { return }
        do {
            try await session.delete(objects)
        } catch {
            report(error, doing: "delete everything")
        }
        let parents = Set(objects.map(DeviceSession.parentFolder(of:)))
        parents.forEach(didChange)
        selection = []
        if !searchText.isEmpty { scheduleSearch() }
    }

    private func report(_ error: any Error, doing what: String) {
        guard session?.isConnected ?? false else { return }
        tab?.app?.alert = AppAlert(title: "Couldn't \(what)", message: (error as? LocalizedError)?.errorDescription ?? "The phone didn't answer.")
    }
}
