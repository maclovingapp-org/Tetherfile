import Foundation
import Synchronization

/// One open phone: its worker, its storages and a cache of folder listings.
///
/// MTP is slow at listing (a folder of 5,000 photos can take seconds), so listings are cached and
/// reused until something in that folder changes through Tetherfile, or the person refreshes.
public final class DeviceSession: Sendable {
    public let id: DeviceID
    public let descriptor: DeviceDescriptor
    public let capabilities: DeviceCapabilities
    public let worker: DeviceWorker

    private struct Cache: ~Copyable {
        var listings: [FolderRef: [ObjectInfo]] = [:]
        var storages: [StorageInfo]?
    }

    private let cache = Mutex(Cache())

    private init(id: DeviceID, descriptor: DeviceDescriptor, capabilities: DeviceCapabilities, worker: DeviceWorker) {
        self.id = id
        self.descriptor = descriptor
        self.capabilities = capabilities
        self.worker = worker
    }

    /// Opens a device on a new worker thread.
    public static func open(_ id: DeviceID, using transport: any DeviceTransport) async throws -> DeviceSession {
        let worker = DeviceWorker(name: id.raw)
        do {
            let (descriptor, capabilities) = try await worker.open(id, using: transport)
            return DeviceSession(id: id, descriptor: descriptor, capabilities: capabilities, worker: worker)
        } catch {
            await worker.close()
            throw error
        }
    }

    public var isConnected: Bool { worker.deadError == nil }

    // MARK: - Storages and listings

    public func storages(refresh: Bool = false) async throws -> [StorageInfo] {
        if !refresh, let cached = cache.withLock({ $0.storages }) { return cached }
        let storages = try await worker.perform(.interactive) { try $0.storages() }
        cache.withLock { $0.storages = storages }
        return storages
    }

    /// The cached listing of a folder, if there is one (for showing something at once while refreshing).
    public func cachedChildren(of folder: FolderRef) -> [ObjectInfo]? {
        cache.withLock { $0.listings[folder] }
    }

    public func children(of folder: FolderRef, refresh: Bool = false, lane: DeviceWorker.Lane = .interactive) async throws -> [ObjectInfo] {
        if !refresh, let cached = cachedChildren(of: folder) { return cached }
        let items = try await worker.perform(lane) { try $0.children(storageID: folder.storageID, parent: folder.folderID) }
        cache.withLock { $0.listings[folder] = items }
        return items
    }

    /// Forgets a folder's listing (and the storages' free space), so the next look asks the phone again.
    public func invalidate(_ folder: FolderRef) {
        cache.withLock {
            $0.listings[folder] = nil
            $0.storages = nil
        }
    }

    /// Records an item Tetherfile just made in `folder`, without listing the folder again (MTP listing is
    /// slow; re-listing after each of thousands of uploads would dominate the copy).
    public func noteAdded(_ object: ObjectInfo, in folder: FolderRef) {
        cache.withLock { cache in
            guard var items = cache.listings[folder] else { return }
            items.removeAll { $0.id == object.id }
            items.append(object)
            cache.listings[folder] = items
            cache.storages = nil
        }
    }

    /// Records an item Tetherfile just deleted from `folder`.
    public func noteRemoved(_ id: ObjectID, in folder: FolderRef) {
        cache.withLock { cache in
            cache.listings[folder]?.removeAll { $0.id == id }
            cache.storages = nil
        }
    }

    public func invalidateAll() {
        cache.withLock {
            $0.listings.removeAll()
            $0.storages = nil
        }
    }

    /// Finds a folder by its names from the top of a storage (used after a reconnect, when IDs may change).
    public func resolveFolder(storageID: UInt32, path: [String]) async throws -> FolderRef {
        var folder = FolderRef.root(storageID)
        for name in path {
            let items = try await children(of: folder, refresh: true)
            guard let match = items.first(where: { $0.isFolder && $0.name == name }) else { throw DeviceError.notFound }
            folder = FolderRef(storageID: storageID, folderID: match.id)
        }
        return folder
    }

    // MARK: - Walking folder trees

    /// One item found while walking a tree: where it is, relative to the folder the walk started in.
    public struct WalkEntry: Sendable {
        public var object: ObjectInfo
        /// Folder names from the starting folder down to the item's parent.
        public var relativeDirectory: [String]
        /// The path components from the starting folder to the item's parent (for navigating to it).
        public var trail: [PathComponent]
    }

    /// Visits every file and folder under `folder`, depth first, folders before their contents.
    /// `visit` returns false to stop early. Cancellable.
    public func walk(
        _ folder: FolderRef, lane: DeviceWorker.Lane = .interactive, includeHidden: Bool = true,
        visit: (WalkEntry) async throws -> Bool
    ) async throws {
        var stack: [(FolderRef, [String], [PathComponent])] = [(folder, [], [])]
        while let (current, relative, trail) = stack.popLast() {
            try Task.checkCancellation()
            let items = try await children(of: current, lane: lane)
            var subfolders: [(FolderRef, [String], [PathComponent])] = []
            for item in items.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                if !includeHidden, item.isHidden { continue }
                guard try await visit(WalkEntry(object: item, relativeDirectory: relative, trail: trail)) else { return }
                if item.isFolder {
                    let ref = FolderRef(storageID: item.storageID, folderID: item.id)
                    subfolders.append((ref, relative + [item.name], trail + [PathComponent(folder: ref, name: item.name)]))
                }
            }
            stack.append(contentsOf: subfolders.reversed())
        }
    }

    /// Searches file and folder names under `folder` (case and accent insensitive). Results stream in as
    /// folders are listed; cancel the task to stop.
    public func search(_ query: String, in folder: FolderRef, includeHidden: Bool) -> AsyncThrowingStream<WalkEntry, any Error> {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !needle.isEmpty else { continuation.finish(); return }
                    try await walk(folder, includeHidden: includeHidden) { entry in
                        if entry.object.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                            continuation.yield(entry)
                        }
                        return true
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Changes

    public func makeFolder(named name: String, in folder: FolderRef) async throws -> ObjectInfo {
        let name = try Self.validated(name)
        let created = try await worker.perform(.interactive) {
            try $0.makeFolder(named: name, storageID: folder.storageID, parent: folder.folderID)
        }
        if cachedChildren(of: folder) != nil { noteAdded(created, in: folder) } else { invalidate(folder) }
        return created
    }

    public func rename(_ object: ObjectInfo, to newName: String) async throws {
        let name = try Self.validated(newName)
        try await worker.perform(.interactive) { try $0.rename(object.id, to: name) }
        invalidate(Self.parentFolder(of: object))
    }

    /// Deletes items for good (MTP has no bin). Reports progress after each item.
    public func delete(_ objects: [ObjectInfo], progress: @Sendable (Int) -> Void = { _ in }) async throws {
        for (index, object) in objects.enumerated() {
            try Task.checkCancellation()
            try await worker.perform(.interactive) { try $0.delete(object.id) }
            let parent = Self.parentFolder(of: object)
            if cachedChildren(of: parent) != nil { noteRemoved(object.id, in: parent) } else { invalidate(parent) }
            if object.isFolder { dropCachedTree(under: object) }
            progress(index + 1)
        }
    }

    public func thumbnail(_ object: ObjectInfo) async throws -> Data? {
        guard capabilities.thumbnails else { return nil }
        return try await worker.perform(.thumbnail) { try $0.thumbnail(object.id) }
    }

    public func info(_ id: ObjectID) async throws -> ObjectInfo {
        try await worker.perform(.interactive) { try $0.info(id) }
    }

    /// Ends the MTP session so the phone can be unplugged safely.
    public func close() async {
        await worker.close()
    }

    // MARK: - Helpers

    public static func parentFolder(of object: ObjectInfo) -> FolderRef {
        FolderRef(storageID: object.storageID, folderID: object.parentID == 0 ? .storageRoot : object.parentID)
    }

    /// Names the phone's file system will accept (Android uses FAT-style rules on SD cards).
    public static func validated(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
              trimmed.rangeOfCharacter(from: forbidden) == nil,
              trimmed.utf8.count <= 255 else { throw DeviceError.nameNotAllowed(name) }
        return trimmed
    }

    private func dropCachedTree(under folder: ObjectInfo) {
        cache.withLock { cache in
            var pending = [FolderRef(storageID: folder.storageID, folderID: folder.id)]
            while let ref = pending.popLast() {
                if let items = cache.listings.removeValue(forKey: ref) {
                    pending.append(contentsOf: items.filter(\.isFolder).map { FolderRef(storageID: $0.storageID, folderID: $0.id) })
                }
            }
        }
    }
}
