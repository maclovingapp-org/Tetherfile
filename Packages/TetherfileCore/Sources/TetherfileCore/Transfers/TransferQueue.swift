import Foundation
import Observation
import Synchronization

/// The transfer queue: copies in both directions, one at a time per phone (MTP allows one operation at a
/// time), several phones in parallel. Progress comes from bytes actually moved; speed is measured.
///
/// Safety rules:
/// - A download is written to a hidden `.name.tetherfile-part` file, its size checked against the phone's,
///   and only then renamed to its real name. Cancelled or failed downloads leave nothing behind.
/// - An upload's size on the phone is checked after it lands. If it stops part-way, Tetherfile removes
///   what the phone kept; if the phone is gone, it remembers the file and reports it on the next connection.
@MainActor
@Observable
public final class TransferQueue {
    public nonisolated static let partialSuffix = ".tetherfile-part"

    public private(set) var items: [TransferItem] = []
    /// The rule for name clashes, from Settings.
    public var defaultConflictChoice: ConflictChoice = .ask
    /// Bytes per read when the phone supports partial reads. Between chunks, browsing gets a turn.
    public var chunkSize: UInt32 = 8 << 20

    @ObservationIgnored private var runners: [DeviceID: Task<Void, Never>] = [:]
    @ObservationIgnored private let sessionFor: @MainActor (DeviceID) -> DeviceSession?
    @ObservationIgnored public let interrupted: InterruptedCopies
    /// Per item bookkeeping that the interface doesn't need to watch.
    @ObservationIgnored private var books: [UUID: Books] = [:]

    private struct Books {
        var sessionToken: ObjectIdentifier?
        var doneKeys: Set<String> = []
        var oneTimeChoice: ConflictChoice?
        var keptPartial: URL?
        var importSinceSave = 0
    }

    private struct ConflictPending: Error {}

    public init(interrupted: InterruptedCopies, sessionFor: @escaping @MainActor (DeviceID) -> DeviceSession?) {
        self.interrupted = interrupted
        self.sessionFor = sessionFor
    }

    // MARK: - Adding transfers

    /// Copies files and folders from the phone to the Mac, one queue row per item.
    @discardableResult
    public func download(
        _ objects: [ObjectInfo], from session: DeviceSession, folderPath: [String], to destination: DownloadDestination,
        completion: (@MainActor (Result<URL?, any Error>) -> Void)? = nil
    ) -> [TransferItem] {
        let label: String = switch destination {
        case let .folder(url): url.lastPathComponent
        case let .exact(url): url.deletingLastPathComponent().lastPathComponent
        case let .photoImport(root, _, _): root.lastPathComponent
        }
        let added = objects.map { object in
            let item = TransferItem(
                direction: .toMac, deviceID: session.id, deviceName: session.descriptor.displayName, title: object.name,
                isFolder: object.isFolder, destinationLabel: label,
                work: .download(DownloadWork(sourceFolderPath: folderPath, storageID: object.storageID, roots: [object], destination: destination))
            )
            item.completion = completion
            return item
        }
        append(added)
        return added
    }

    /// Imports chosen photos and videos as one queue row.
    @discardableResult
    public func importPhotos(
        _ files: [(object: ObjectInfo, folderPath: [String])], from session: DeviceSession, to root: URL,
        layout: ImportLayout, ledger: ImportLedger
    ) -> TransferItem? {
        guard let first = files.first else { return nil }
        let planned = files.map { PlannedDownload(object: $0.object, relativeDirectory: [], phoneFolderPath: $0.folderPath) }
        let item = TransferItem(
            direction: .toMac, deviceID: session.id, deviceName: session.descriptor.displayName,
            title: ByteFormat.count(files.count, "photo or video", "photos and videos"), isFolder: false,
            destinationLabel: root.lastPathComponent, isImport: true,
            work: .download(DownloadWork(sourceFolderPath: [], storageID: first.object.storageID, roots: files.map(\.object),
                                         destination: .photoImport(root: root, layout: layout, ledger: ledger), planned: planned))
        )
        append([item])
        return item
    }

    /// Copies files and folders from the Mac into a folder on the phone, one queue row per item.
    @discardableResult
    public func upload(_ urls: [URL], to folder: FolderRef, folderPath: [String], storageName: String, session: DeviceSession) -> [TransferItem] {
        let label = ([storageName] + folderPath).joined(separator: " › ")
        let added = urls.map { url in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let work = UploadWork(source: url, destination: folder, destinationPath: folderPath)
            work.holdsSecurityScope = url.startAccessingSecurityScopedResource()
            return TransferItem(
                direction: .toPhone, deviceID: session.id, deviceName: session.descriptor.displayName,
                title: url.lastPathComponent, isFolder: isDirectory, destinationLabel: label, work: .upload(work)
            )
        }
        append(added)
        return added
    }

    private func append(_ added: [TransferItem]) {
        for item in added { books[item.id] = Books() }
        items.append(contentsOf: added)
        Set(added.map(\.deviceID)).forEach(kick)
    }

    // MARK: - Control

    public func pause(_ item: TransferItem) {
        switch item.state {
        case .queued, .needsDecision:
            item.state = .paused
            item.conflict = nil
        case .running, .preparing:
            item.control.ask(.pause)
        default: break
        }
    }

    public func resume(_ item: TransferItem) {
        guard item.state == .paused else { return }
        item.state = .queued
        kick(item.deviceID)
    }

    public func cancel(_ item: TransferItem) {
        if item.state.isActive {
            item.control.ask(.cancel)
        } else if !item.state.isFinished {
            finishCancelled(item)
        }
    }

    public func retry(_ item: TransferItem) {
        guard item.canRetry else { return }
        item.failedFiles = []
        item.summary = nil
        item.state = .queued
        kick(item.deviceID)
    }

    /// Answers a name clash. With `applyToAll`, the choice covers the rest of this transfer.
    public func resolve(_ item: TransferItem, with choice: ConflictChoice, applyToAll: Bool) {
        guard item.state == .needsDecision, choice != .ask else { return }
        if applyToAll { item.conflictOverride = choice } else { books[item.id]?.oneTimeChoice = choice }
        item.conflict = nil
        item.state = .queued
        kick(item.deviceID)
    }

    public func pauseAll() { items.filter(\.canPause).forEach(pause) }
    public func resumeAll() { items.filter(\.canResume).forEach(resume) }

    public func remove(_ item: TransferItem) {
        guard item.state.isFinished else { return }
        releaseScope(item)
        items.removeAll { $0.id == item.id }
        books[item.id] = nil
    }

    public func clearFinished() {
        for item in items where item.state.isFinished {
            releaseScope(item)
            books[item.id] = nil
        }
        items.removeAll { $0.state.isFinished }
    }

    public var activeItems: [TransferItem] { items.filter { !$0.state.isFinished } }
    public var hasUnfinishedWork: Bool { items.contains { !$0.state.isFinished && $0.state != .paused } }

    public func unfinished(for device: DeviceID) -> [TransferItem] {
        items.filter { $0.deviceID == device && !$0.state.isFinished }
    }

    /// The phone went away: everything waiting for it stops, truthfully marked, and can be retried later.
    public func deviceDisconnected(_ id: DeviceID) {
        for item in items where item.deviceID == id && !item.state.isFinished && !item.state.isActive {
            fail(item, with: DeviceError.disconnected)
        }
    }

    // MARK: - Running

    private func kick(_ device: DeviceID) {
        guard runners[device] == nil else { return }
        runners[device] = Task { [weak self] in
            await self?.drain(device)
        }
    }

    private func drain(_ device: DeviceID) async {
        while let item = items.first(where: { $0.deviceID == device && $0.state == .queued }) {
            await run(item)
        }
        runners[device] = nil
    }

    private func run(_ item: TransferItem) async {
        guard let session = sessionFor(item.deviceID), session.isConnected else {
            fail(item, with: DeviceError.disconnected)
            return
        }
        item.control.clear()
        item.conflict = nil
        do {
            switch item.work {
            case let .download(work): try await runDownload(item, work, session)
            case let .upload(work): try await runUpload(item, work, session)
            }
            finishDone(item)
        } catch is ConflictPending {
            item.state = .needsDecision
            item.bytesPerSecond = 0
            item.secondsRemaining = nil
        } catch let error as DeviceError where error == .paused {
            item.state = .paused
            item.bytesPerSecond = 0
            item.secondsRemaining = nil
            item.meter.restart(total: item.doneBytes)
        } catch let error as DeviceError where error == .cancelled {
            finishCancelled(item)
        } catch is CancellationError {
            finishCancelled(item)
        } catch {
            fail(item, with: error)
        }
    }

    private func checkStop(_ item: TransferItem) throws {
        if let stop = item.control.stopError { throw stop }
    }

    // MARK: - Downloads

    private func runDownload(_ item: TransferItem, _ work: DownloadWork, _ session: DeviceSession) async throws {
        item.state = .preparing
        let token = ObjectIdentifier(session)
        let previous = books[item.id]?.sessionToken
        if previous != token {
            if previous != nil {
                // A new connection: the phone may number its files differently now, so find them again by name.
                try await refind(work, in: session)
                if !work.isPrePlanned { work.files = nil }
            }
            books[item.id]?.sessionToken = token
        }
        if work.files == nil {
            work.files = try await planDownload(item, work, session)
        }
        var files = work.files ?? []
        let doneKeys = books[item.id]?.doneKeys ?? []
        for index in files.indices where doneKeys.contains(Self.key(files[index])) { files[index].done = true }
        work.files = files

        item.totalFiles = files.count
        item.totalBytes = files.reduce(0) { $0 + $1.object.size }
        let completed = files.filter(\.done).reduce(UInt64(0)) { $0 + $1.object.size }
        item.completedBytes = completed
        item.doneBytes = completed

        let remaining = item.totalBytes - completed
        if let free = Self.freeSpace(at: Self.rootURL(of: work.destination)), free < remaining {
            throw DeviceError.macFull
        }
        if case let .folder(base) = work.destination, work.roots.count == 1, let root = work.roots.first {
            item.resultURL = base.appendingPathComponent(root.name, isDirectory: root.isFolder)
        } else if case let .exact(url) = work.destination {
            item.resultURL = url
        } else if case let .photoImport(root, _, _) = work.destination {
            item.resultURL = root
        }
        try createDirectories(for: work)

        item.state = .running
        item.meter.restart(total: item.doneBytes)
        for index in files.indices where !(work.files?[index].done ?? true) {
            try checkStop(item)
            let planned = files[index]
            item.currentFileName = planned.object.name
            let outcome = try await downloadOne(item, planned, work: work, session: session)
            if case let .failed(name) = outcome {
                item.failedFiles.append(name)
                continue
            }
            work.files?[index].done = true
            books[item.id]?.doneKeys.insert(Self.key(planned))
            item.completedBytes += planned.object.size
            item.doneBytes = item.completedBytes
            if outcome == .copied { item.doneFiles += 1 } else { item.skippedFiles += 1 }
            if case let .photoImport(_, _, ledger) = work.destination {
                ledger.insert(ImportLedger.key(for: planned.object, folderPath: planned.phoneFolderPath))
                books[item.id]?.importSinceSave += 1
                if (books[item.id]?.importSinceSave ?? 0) >= 25 {
                    try? ledger.save()
                    books[item.id]?.importSinceSave = 0
                }
            }
        }
        item.currentFileName = nil
        if case let .photoImport(_, _, ledger) = work.destination { try? ledger.save(markingImport: true) }
    }

    private enum FileOutcome: Equatable {
        case copied
        case skipped
        case failed(String)
    }

    private static func key(_ planned: PlannedDownload) -> String {
        (planned.relativeDirectory + [planned.object.name]).joined(separator: "/")
    }

    private func planDownload(_ item: TransferItem, _ work: DownloadWork, _ session: DeviceSession) async throws -> [PlannedDownload] {
        var planned: [PlannedDownload] = []
        for root in work.roots {
            if root.isFolder {
                planned.append(PlannedDownload(object: root, relativeDirectory: [], phoneFolderPath: work.sourceFolderPath))
                try await session.walk(FolderRef(storageID: root.storageID, folderID: root.id)) { entry in
                    try self.checkStop(item)
                    planned.append(PlannedDownload(
                        object: entry.object, relativeDirectory: [root.name] + entry.relativeDirectory,
                        phoneFolderPath: work.sourceFolderPath + [root.name] + entry.relativeDirectory
                    ))
                    item.totalFiles = planned.count(where: { !$0.object.isFolder })
                    return true
                }
            } else {
                planned.append(PlannedDownload(object: root, relativeDirectory: [], phoneFolderPath: work.sourceFolderPath))
            }
        }
        // Folders are made up front (so empty ones arrive too); only files are queued.
        work.folderEntries = planned.filter(\.object.isFolder).map { $0.relativeDirectory + [$0.object.name] }
        return planned.filter { !$0.object.isFolder }
    }

    /// After a reconnect the phone may number its files differently, so the selection is found again by name.
    private func refind(_ work: DownloadWork, in session: DeviceSession) async throws {
        if work.isPrePlanned, var files = work.files {
            var folders: [[String]: [ObjectInfo]] = [:]
            for index in files.indices {
                let path = files[index].phoneFolderPath
                if folders[path] == nil {
                    let folder = try await session.resolveFolder(storageID: work.storageID, path: path)
                    folders[path] = try await session.children(of: folder, refresh: true)
                }
                guard let match = folders[path]?.first(where: { $0.name == files[index].object.name }) else {
                    throw DeviceError.notFound
                }
                files[index].object = match
            }
            work.files = files
            return
        }
        let folder = try await session.resolveFolder(storageID: work.storageID, path: work.sourceFolderPath)
        let listing = try await session.children(of: folder, refresh: true)
        work.roots = try work.roots.map { root in
            guard let match = listing.first(where: { $0.name == root.name && $0.isFolder == root.isFolder }) else {
                throw DeviceError.notFound
            }
            return match
        }
    }

    private func createDirectories(for work: DownloadWork) throws {
        guard let base = Self.folderBase(of: work.destination) else { return }
        for path in work.folderEntries {
            let url = Self.macURL(base: base, relative: path, rename: work.destination)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func downloadOne(
        _ item: TransferItem, _ planned: PlannedDownload, work: DownloadWork, session: DeviceSession
    ) async throws -> FileOutcome {
        let object = planned.object
        let fm = FileManager.default
        // Where the bytes land first.
        let stagingDirectory: URL
        var target: URL?
        switch work.destination {
        case .folder, .exact:
            let base = Self.folderBase(of: work.destination)!
            let directory = Self.macURL(base: base, relative: planned.relativeDirectory, rename: work.destination)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            var name = object.name
            if case let .exact(url) = work.destination, planned.relativeDirectory.isEmpty { name = url.lastPathComponent }
            guard let chosen = try targetForClash(item, directory: directory, name: name, incomingSize: object.size) else {
                return .skipped
            }
            target = chosen
            stagingDirectory = directory
        case let .photoImport(root, _, _):
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            stagingDirectory = root
        }

        let part = stagingDirectory.appendingPathComponent(".\(object.name)\(Self.partialSuffix)")
        var resumeFrom: UInt64 = 0
        if books[item.id]?.keptPartial == part, session.capabilities.partialRead,
           let size = (try? fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.uint64Value, size <= object.size {
            resumeFrom = size
        } else {
            try? fm.removeItem(at: part)
        }
        books[item.id]?.keptPartial = nil
        let tracked = object.size > 8 << 20
        if tracked { interrupted.registerMacPartial(part) }

        let relay = ProgressRelay { [weak item] bytes in
            Task { @MainActor in item?.reportFileBytes(bytes) }
        }
        let control = item.control
        let chunk = UInt64(chunkSize)
        let worker = session.worker
        let startOffset = resumeFrom
        do {
            if session.capabilities.partialRead {
                try await worker.perform(.transfer) { connection in
                    if !FileManager.default.fileExists(atPath: part.path) {
                        FileManager.default.createFile(atPath: part.path, contents: nil)
                    }
                    let handle = try FileHandle(forWritingTo: part)
                    defer { try? handle.close() }
                    try handle.truncate(atOffset: startOffset)
                    try handle.seek(toOffset: startOffset)
                    var offset = startOffset
                    relay.report(offset, force: true)
                    while offset < object.size {
                        if let stop = control.stopError { throw stop }
                        let length = UInt32(min(chunk, object.size - offset))
                        let data = try connection.read(object.id, offset: offset, length: length)
                        guard !data.isEmpty else { throw DeviceError.sizeMismatch(expected: object.size, actual: offset) }
                        try handle.write(contentsOf: data)
                        offset += UInt64(data.count)
                        relay.report(offset)
                        worker.yieldToWaitingWork()
                    }
                    relay.report(offset, force: true)
                }
            } else {
                try await worker.perform(.transfer) { connection in
                    do {
                        try connection.download(object.id, to: part) { bytes in
                            relay.report(bytes)
                            return control.stopError == nil ? .proceed : .stop
                        }
                    } catch {
                        throw control.stopError ?? error
                    }
                    if let stop = control.stopError { throw stop }
                }
            }
            let written = (try fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.uint64Value ?? 0
            guard written == object.size else { throw DeviceError.sizeMismatch(expected: object.size, actual: written) }
        } catch let error as DeviceError where error == .paused && session.capabilities.partialRead {
            books[item.id]?.keptPartial = part
            throw error
        } catch {
            try? fm.removeItem(at: part)
            if tracked { interrupted.unregisterMacPartial(part) }
            if let deviceError = error as? DeviceError, case .nameNotAllowed = deviceError { return .failed(object.name) }
            throw error
        }

        // The bytes are all here and checked. Now give the file its real name.
        if case let .photoImport(root, layout, _) = work.destination {
            let date = PhotoDates.captureDate(of: part, kind: object.kind) ?? object.modified ?? Date()
            let directory = root.appending(path: layout.relativePath(for: date), directoryHint: .isDirectory)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let existing = directory.appendingPathComponent(object.name)
            if let size = (try? fm.attributesOfItem(atPath: existing.path)[.size] as? NSNumber)?.uint64Value, size == object.size {
                // Already imported (an earlier run, or by hand): keep the one that's there.
                try? fm.removeItem(at: part)
                if tracked { interrupted.unregisterMacPartial(part) }
                return .skipped
            }
            target = directory.appendingPathComponent(UniqueName.make(object.name) { fm.fileExists(atPath: directory.appendingPathComponent($0).path) })
        }
        guard let target else { return .skipped }
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: part)
        } else {
            try fm.moveItem(at: part, to: target)
        }
        if tracked { interrupted.unregisterMacPartial(part) }
        if let modified = object.modified {
            try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
        }
        return .copied
    }

    /// Applies the name-clash rule. Returns where to write, or nil to skip; throws to ask the person.
    private func targetForClash(_ item: TransferItem, directory: URL, name: String, incomingSize: UInt64) throws -> URL? {
        let fm = FileManager.default
        let url = directory.appendingPathComponent(name)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return url }
        let choice = books[item.id]?.oneTimeChoice ?? item.conflictOverride ?? defaultConflictChoice
        switch choice {
        case .ask:
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value
            item.conflict = TransferConflict(name: name, existingSize: size, incomingSize: incomingSize, place: directory.lastPathComponent)
            throw ConflictPending()
        case .skip:
            books[item.id]?.oneTimeChoice = nil
            return nil
        case .replace where !isDirectory.boolValue:
            books[item.id]?.oneTimeChoice = nil
            return url
        case .replace, .keepBoth:
            books[item.id]?.oneTimeChoice = nil
            return directory.appendingPathComponent(UniqueName.make(name) { fm.fileExists(atPath: directory.appendingPathComponent($0).path) })
        }
    }

    // MARK: - Uploads

    private func runUpload(_ item: TransferItem, _ work: UploadWork, _ session: DeviceSession) async throws {
        item.state = .preparing
        let token = ObjectIdentifier(session)
        if books[item.id]?.sessionToken != token {
            if books[item.id]?.sessionToken != nil {
                work.destination = try await session.resolveFolder(storageID: work.storageID, path: work.destinationPath)
            }
            work.folderIDs = ["": work.destination.folderID]
            books[item.id]?.sessionToken = token
        }
        if work.files == nil {
            let control = item.control
            let plan = try await Self.planUpload(source: work.source, control: control)
            work.files = plan.files
            work.emptyDirectories = plan.emptyDirectories
        }
        let files = work.files ?? []
        item.totalFiles = files.count
        item.totalBytes = files.reduce(0) { $0 + $1.size }
        let completed = files.filter(\.done).reduce(UInt64(0)) { $0 + $1.size }
        item.completedBytes = completed
        item.doneBytes = completed

        let storages = try await session.storages(refresh: true)
        if let storage = storages.first(where: { $0.id == work.storageID }), storage.free < item.totalBytes - completed {
            throw DeviceError.phoneFull
        }
        for directory in work.emptyDirectories { _ = try await ensureFolder(directory, work: work, session: session) }

        item.state = .running
        item.meter.restart(total: item.doneBytes)
        for index in files.indices where !(work.files?[index].done ?? true) {
            try checkStop(item)
            let planned = files[index]
            item.currentFileName = planned.url.lastPathComponent
            let outcome = try await uploadOne(item, planned, work: work, session: session)
            if case let .failed(name) = outcome {
                item.failedFiles.append(name)
                continue
            }
            work.files?[index].done = true
            item.completedBytes += planned.size
            item.doneBytes = item.completedBytes
            if outcome == .copied { item.doneFiles += 1 } else { item.skippedFiles += 1 }
        }
        item.currentFileName = nil
    }

    /// Lists a Mac file or folder tree to send (off the main actor: a folder can hold many thousands of files).
    @concurrent
    private static func planUpload(source: URL, control: TransferControl) async throws -> (files: [PlannedUpload], emptyDirectories: [[String]]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
        let values = try source.resourceValues(forKeys: Set(keys))
        guard values.isDirectory == true else {
            return ([PlannedUpload(url: source, relativeDirectory: [], size: UInt64(values.fileSize ?? 0), modified: values.contentModificationDate)], [])
        }
        var planned: [PlannedUpload] = []
        var directories: [[String]] = [[source.lastPathComponent]]
        let base = source.standardizedFileURL.pathComponents.count
        let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        while let url = enumerator?.nextObject() as? URL {
            if let stop = control.stopError { throw stop }
            let components = Array(url.standardizedFileURL.pathComponents.dropFirst(base))
            guard let name = components.last, name != ".DS_Store" else { continue }
            let resource = try? url.resourceValues(forKeys: Set(keys))
            if resource?.isSymbolicLink == true { continue }
            let relative = [source.lastPathComponent] + components.dropLast()
            if resource?.isDirectory == true {
                directories.append(relative + [name])
            } else {
                planned.append(PlannedUpload(url: url, relativeDirectory: relative, size: UInt64(resource?.fileSize ?? 0), modified: resource?.contentModificationDate))
            }
        }
        let withFiles = Set(planned.map(\.relativeDirectory))
        let empty = directories.filter { directory in !withFiles.contains { $0.starts(with: directory) } }
        return (planned, empty)
    }

    /// Finds or makes the folder for `relative` (folder names under the destination) and returns its ID.
    private func ensureFolder(_ relative: [String], work: UploadWork, session: DeviceSession) async throws -> ObjectID {
        let key = relative.joined(separator: "/")
        if let known = work.folderIDs[key] { return known }
        let parentID = try await ensureFolder(Array(relative.dropLast()), work: work, session: session)
        let parent = FolderRef(storageID: work.storageID, folderID: parentID)
        let name = relative.last!
        let listing = try await session.children(of: parent, lane: .transfer)
        if let existing = listing.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            guard existing.isFolder else {
                throw DeviceError.failed("A file named “\(name)” is in the way on the phone.")
            }
            work.folderIDs[key] = existing.id
            return existing.id
        }
        let made = try await session.makeFolder(named: name, in: parent)
        work.folderIDs[key] = made.id
        return made.id
    }

    private func uploadOne(_ item: TransferItem, _ planned: PlannedUpload, work: UploadWork, session: DeviceSession) async throws -> FileOutcome {
        let parentID = try await ensureFolder(planned.relativeDirectory, work: work, session: session)
        let parent = FolderRef(storageID: work.storageID, folderID: parentID)
        let listing = try await session.children(of: parent, lane: .transfer)
        var name = planned.url.lastPathComponent
        var replaced: ObjectInfo?
        if let existing = listing.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            let choice = books[item.id]?.oneTimeChoice ?? item.conflictOverride ?? defaultConflictChoice
            switch choice {
            case .ask:
                item.conflict = TransferConflict(
                    name: existing.name, existingSize: existing.isFolder ? nil : existing.size, incomingSize: planned.size,
                    place: (work.destinationPath + planned.relativeDirectory).last ?? item.destinationLabel
                )
                throw ConflictPending()
            case .skip:
                books[item.id]?.oneTimeChoice = nil
                return .skipped
            case .replace where !existing.isFolder:
                books[item.id]?.oneTimeChoice = nil
                // The phone has no bin: the old file stays until the new one is there in full.
                replaced = existing
                let taken = Set(listing.map { $0.name.lowercased() })
                name = UniqueName.make(Self.replacementName(for: name)) { taken.contains($0.lowercased()) }
            case .replace, .keepBoth:
                books[item.id]?.oneTimeChoice = nil
                let taken = Set(listing.map { $0.name.lowercased() })
                name = UniqueName.make(name) { taken.contains($0.lowercased()) }
            }
        }

        let relay = ProgressRelay { [weak item] bytes in
            Task { @MainActor in item?.reportFileBytes(bytes) }
        }
        let control = item.control
        let interrupted = self.interrupted
        let deviceKey = session.descriptor.persistentKey
        let folderPath = work.destinationPath + planned.relativeDirectory
        let uploadName = name
        let wantedName = planned.url.lastPathComponent
        let oldFile = replaced
        do {
            var made = try await session.worker.perform(.transfer) { connection in
                do {
                    let made = try connection.upload(
                        from: planned.url, name: uploadName, size: planned.size, modified: planned.modified,
                        storageID: parent.storageID, parent: parent.folderID
                    ) { bytes in
                        relay.report(bytes)
                        return control.stopError == nil ? .proceed : .stop
                    }
                    if let stop = control.stopError {
                        // It finished as the stop arrived: keep the complete file.
                        if made.size == planned.size { return made }
                        throw stop
                    }
                    guard made.size == planned.size else {
                        try? connection.delete(made.id)
                        throw DeviceError.sizeMismatch(expected: planned.size, actual: made.size)
                    }
                    return made
                } catch {
                    let reason = control.stopError ?? error
                    // Don't leave half a file on the phone.
                    do {
                        let siblings = try connection.children(storageID: parent.storageID, parent: parent.folderID)
                        if let partial = siblings.first(where: { $0.name == uploadName && $0.size != planned.size }) {
                            try connection.delete(partial.id)
                        }
                    } catch {
                        interrupted.add(InterruptedCopy(
                            deviceKey: deviceKey, storageID: parent.storageID, folderPath: folderPath, name: uploadName, expectedSize: planned.size
                        ))
                        throw DeviceError.disconnected
                    }
                    throw reason
                }
            }
            relay.report(planned.size, force: true)
            if let oldFile {
                let uploaded = made
                made = try await session.worker.perform(.transfer) { connection in
                    try Self.finishReplacing(oldFile, with: uploaded, named: wantedName, in: parent, connection)
                }
                session.noteRemoved(oldFile.id, in: parent)
            }
            session.noteAdded(made, in: parent)
            return .copied
        } catch let error as DeviceError {
            session.invalidate(parent)
            if case .nameNotAllowed = error { return .failed(planned.url.lastPathComponent) }
            throw error
        } catch {
            session.invalidate(parent)
            throw error
        }
    }

    /// "Photo.jpg" is copied as "Photo (new copy).jpg" while the old one is still there.
    nonisolated static func replacementName(for name: String) -> String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "\(name) (new copy)" : "\((name as NSString).deletingPathExtension) (new copy).\(ext)"
    }

    /// Runs once the new file is on the phone in full: deletes the old one, then gives the new one its name.
    /// Whatever goes wrong, at least one complete file stays on the phone.
    nonisolated static func finishReplacing(
        _ old: ObjectInfo, with new: ObjectInfo, named name: String, in parent: FolderRef, _ connection: any DeviceConnection
    ) throws -> ObjectInfo {
        do {
            try connection.delete(old.id)
        } catch {
            // Remove the new copy only when the phone confirms the old file is still there.
            let siblings = try connection.children(storageID: parent.storageID, parent: parent.folderID)
            if siblings.contains(where: { $0.id == old.id }) {
                try? connection.delete(new.id)
                throw error
            }
        }
        do {
            try connection.rename(new.id, to: name)
        } catch DeviceError.disconnected {
            throw DeviceError.disconnected
        } catch {
            throw DeviceError.failed("The new copy is on the phone as “\(new.name)”, because the phone wouldn't rename it.")
        }
        var renamed = new
        renamed.name = name
        return renamed
    }

    // MARK: - Finishing

    private func finishDone(_ item: TransferItem) {
        item.state = .done
        item.bytesPerSecond = 0
        item.secondsRemaining = nil
        item.currentFileName = nil
        var parts: [String] = []
        if item.isImport {
            parts.append(ByteFormat.count(item.doneFiles, "photo or video", "photos and videos") + " imported")
            if item.skippedFiles > 0 { parts.append("\(item.skippedFiles.formatted()) already on the Mac") }
        } else if item.isFolder || item.totalFiles > 1 {
            parts.append(ByteFormat.count(item.doneFiles, "file"))
            if item.skippedFiles > 0 { parts.append("\(item.skippedFiles.formatted()) skipped") }
        } else if item.skippedFiles > 0 {
            parts.append("Skipped")
        }
        if !item.failedFiles.isEmpty {
            parts.append("\(item.failedFiles.count.formatted()) couldn't be copied")
            item.state = .failed(parts.joined(separator: ", "))
            item.summary = "Not copied: " + item.failedFiles.prefix(3).joined(separator: ", ") + (item.failedFiles.count > 3 ? "…" : "")
            item.completion?(.failure(DeviceError.failed(parts.joined(separator: ", "))))
            item.completion = nil
            return
        }
        item.summary = parts.isEmpty ? nil : parts.joined(separator: ", ")
        releaseScope(item)
        item.completion?(.success(item.resultURL))
        item.completion = nil
    }

    private func finishCancelled(_ item: TransferItem) {
        if let kept = books[item.id]?.keptPartial {
            try? FileManager.default.removeItem(at: kept)
            interrupted.unregisterMacPartial(kept)
            books[item.id]?.keptPartial = nil
        }
        item.state = .cancelled
        item.conflict = nil
        item.bytesPerSecond = 0
        item.secondsRemaining = nil
        item.currentFileName = nil
        if item.totalFiles > 1, item.doneFiles > 0 {
            item.summary = "Cancelled after \(item.doneFiles.formatted()) of \(ByteFormat.count(item.totalFiles, "file"))"
        } else {
            item.summary = nil
        }
        item.completion?(.failure(DeviceError.cancelled))
        item.completion = nil
    }

    private func fail(_ item: TransferItem, with error: any Error) {
        if let kept = books[item.id]?.keptPartial {
            try? FileManager.default.removeItem(at: kept)
            interrupted.unregisterMacPartial(kept)
            books[item.id]?.keptPartial = nil
        }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        item.state = .failed(message)
        item.conflict = nil
        item.bytesPerSecond = 0
        item.secondsRemaining = nil
        item.currentFileName = nil
        if item.totalFiles > 1 {
            item.summary = "\(item.doneFiles.formatted()) of \(ByteFormat.count(item.totalFiles, "file")) copied"
        }
        item.completion?(.failure(error))
        item.completion = nil
    }

    private func releaseScope(_ item: TransferItem) {
        if case let .upload(work) = item.work, work.holdsSecurityScope {
            work.source.stopAccessingSecurityScopedResource()
            work.holdsSecurityScope = false
        }
    }

    // MARK: - Paths

    private static func folderBase(of destination: DownloadDestination) -> URL? {
        switch destination {
        case let .folder(url): url
        case let .exact(url): url.deletingLastPathComponent()
        case .photoImport: nil
        }
    }

    private static func rootURL(of destination: DownloadDestination) -> URL {
        switch destination {
        case let .folder(url): url
        case let .exact(url): url.deletingLastPathComponent()
        case let .photoImport(root, _, _): root
        }
    }

    /// The Mac path for a relative path; a file promise renames the top folder to the name Finder chose.
    private static func macURL(base: URL, relative: [String], rename destination: DownloadDestination) -> URL {
        var components = relative
        if case let .exact(url) = destination, !components.isEmpty { components[0] = url.lastPathComponent }
        return components.reduce(base) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    static func freeSpace(at url: URL) -> UInt64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        guard let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return UInt64(max(0, free))
    }
}

extension TransferItem {
    /// Progress from the worker thread (throttled): the current file's bytes so far.
    func reportFileBytes(_ bytes: UInt64) {
        guard state == .running else { return }
        doneBytes = min(totalBytes, completedBytes + bytes)
        meter.record(total: doneBytes, at: ProcessInfo.processInfo.systemUptime)
        bytesPerSecond = meter.bytesPerSecond
        secondsRemaining = meter.secondsRemaining(totalBytes > doneBytes ? totalBytes - doneBytes : 0)
    }
}

/// Passes progress from the worker thread to the main actor at most ten times a second.
final class ProgressRelay: Sendable {
    private let last = Mutex<TimeInterval>(0)
    private let post: @Sendable (UInt64) -> Void

    init(post: @escaping @Sendable (UInt64) -> Void) {
        self.post = post
    }

    func report(_ bytes: UInt64, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let due = last.withLock { last in
            guard force || now - last >= 0.1 else { return false }
            last = now
            return true
        }
        if due { post(bytes) }
    }
}
