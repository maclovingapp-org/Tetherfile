import AppKit
import Foundation
import ImageIO
import Observation
import os
import TetherfileCore

// MARK: - Settings

/// The person's choices, kept in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    var conflictChoice: ConflictChoice {
        didSet { UserDefaults.standard.set(conflictChoice.rawValue, forKey: SettingsKey.conflictChoice) }
    }
    var showHiddenFiles: Bool {
        didSet { UserDefaults.standard.set(showHiddenFiles, forKey: SettingsKey.showHiddenFiles) }
    }
    var importLayout: ImportLayout {
        didSet { UserDefaults.standard.set(importLayout.rawValue, forKey: SettingsKey.importLayout) }
    }
    var viewMode: ViewMode {
        didSet { UserDefaults.standard.set(viewMode.rawValue, forKey: SettingsKey.viewMode) }
    }
    var textSize: Int {
        didSet { UserDefaults.standard.set(textSize, forKey: SettingsKey.textSize) }
    }
    /// A folder the person chose for imports (nil: Pictures › Tetherfile).
    private(set) var importFolder: URL?

    init() {
        let defaults = UserDefaults.standard
        conflictChoice = defaults.string(forKey: SettingsKey.conflictChoice).flatMap(ConflictChoice.init(rawValue:)) ?? .ask
        showHiddenFiles = defaults.bool(forKey: SettingsKey.showHiddenFiles)
        importLayout = defaults.string(forKey: SettingsKey.importLayout).flatMap(ImportLayout.init(rawValue:)) ?? .yearAndDay
        viewMode = defaults.string(forKey: SettingsKey.viewMode).flatMap(ViewMode.init(rawValue:)) ?? .list
        textSize = defaults.integer(forKey: SettingsKey.textSize)
        if let data = defaults.data(forKey: SettingsKey.importFolderBookmark) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: .withoutUI, bookmarkDataIsStale: &stale) {
                importFolder = url
                if stale { setImportFolder(url) }
            }
        }
    }

    /// The real home folder, read from the user database (stays right even if the app is sandboxed again).
    static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return URL(fileURLWithPath: String(cString: dir), isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var defaultImportFolder: URL {
        realHome.appendingPathComponent("Pictures", isDirectory: true).appendingPathComponent("Tetherfile", isDirectory: true)
    }

    var effectiveImportFolder: URL { importFolder ?? Self.defaultImportFolder }

    func setImportFolder(_ url: URL?) {
        guard let url else {
            importFolder = nil
            UserDefaults.standard.removeObject(forKey: SettingsKey.importFolderBookmark)
            return
        }
        // A plain bookmark: it follows the folder if it's renamed or moved (no sandbox, so no security scope).
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: SettingsKey.importFolderBookmark)
        }
        importFolder = url
    }
}

// MARK: - Thumbnails

/// Thumbnails from the phone, in memory and on disk (in Caches, clearable in Settings). Requests for rows
/// that scrolled away are cancelled; the newest requests are served first.
@MainActor
final class ThumbnailStore {
    private let memory = NSCache<NSString, NSImage>()
    private var inflight: [String: Task<NSImage?, Never>] = [:]
    let folder: URL

    init(folder: URL) {
        self.folder = folder
        memory.countLimit = 1500
    }

    static func key(_ object: ObjectInfo, device: String) -> String {
        let stamp = Int(object.modified?.timeIntervalSince1970 ?? 0)
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in "\(device)|\(object.storageID)|\(object.name)|\(object.size)|\(stamp)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3
        }
        return String(hash, radix: 16)
    }

    func cached(_ object: ObjectInfo, device: String) -> NSImage? {
        memory.object(forKey: Self.key(object, device: device) as NSString)
    }

    /// The thumbnail, or nil when the phone has none. Cancel the calling task to drop the request.
    func thumbnail(for object: ObjectInfo, session: DeviceSession, pixelSize: CGFloat) async -> NSImage? {
        guard object.kind.isMedia, session.capabilities.thumbnails else { return nil }
        let device = session.descriptor.persistentKey
        let key = Self.key(object, device: device)
        if let image = memory.object(forKey: key as NSString) { return image }
        if let running = inflight[key] { return await running.value }
        let file = folder.appendingPathComponent(device, isDirectory: true).appendingPathComponent(key + ".jpg")
        let task = Task<NSImage?, Never> {
            if let image = await Self.decode(contentsOf: file, pixelSize: pixelSize) { return image }
            guard !Task.isCancelled, let data = try? await session.thumbnail(object), !data.isEmpty else { return nil }
            await Self.store(data, at: file)
            return await Self.decode(data: data, pixelSize: pixelSize)
        }
        inflight[key] = task
        let image = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        inflight[key] = nil
        if let image { memory.setObject(image, forKey: key as NSString) }
        return image
    }

    @concurrent
    private static func decode(contentsOf url: URL, pixelSize: CGFloat) async -> NSImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return await decode(data: data, pixelSize: pixelSize)
    }

    /// Decodes and scales off the main thread, so scrolling never waits on JPEG decoding.
    @concurrent
    private static func decode(data: Data, pixelSize: CGFloat) async -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    @concurrent
    private static func store(_ data: Data, at url: URL) async {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Bytes used by Tetherfile's caches, for Settings.
enum CacheSize {
    static func of(_ url: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: UInt64 = 0
        for case let file as URL in enumerator {
            total += UInt64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

// MARK: - Quick Look copies

/// Copies phone files to a temporary folder (in Caches, emptied on quit) so Quick Look can show them.
@MainActor
@Observable
final class PreviewFetcher {
    struct Fetch: Equatable {
        var name: String
        var fraction: Double
    }

    private(set) var fetching: Fetch?
    @ObservationIgnored private var task: Task<Void, Never>?
    let folder: URL

    init(folder: URL) { self.folder = folder }

    func cancel() {
        task?.cancel()
        task = nil
        fetching = nil
    }

    /// Fetches the files (in order) and calls `ready` with their local copies.
    func fetch(_ objects: [ObjectInfo], from session: DeviceSession, ready: @escaping @MainActor ([URL]) -> Void) {
        cancel()
        let files = objects.filter { !$0.isFolder }.prefix(50)
        guard !files.isEmpty else { return }
        let directory = folder.appendingPathComponent(session.descriptor.persistentKey, isDirectory: true)
        task = Task { [weak self] in
            var urls: [URL] = []
            for object in files {
                let url = directory.appendingPathComponent("\(object.storageID)-\(object.id)", isDirectory: true).appendingPathComponent(object.name)
                if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value, size == object.size {
                    urls.append(url)
                    continue
                }
                self?.fetching = Fetch(name: object.name, fraction: 0)
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try await Self.copy(object, from: session, to: url) { fraction in
                        Task { @MainActor in self?.fetching?.fraction = fraction }
                    }
                    urls.append(url)
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    if Task.isCancelled { return }
                }
                // Show the first file as soon as it's here.
                if urls.count == 1, !Task.isCancelled { ready(urls) }
            }
            guard !Task.isCancelled else { return }
            self?.fetching = nil
            if urls.count > 1 { ready(urls) }
        }
    }

    private static func copy(_ object: ObjectInfo, from session: DeviceSession, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let worker = session.worker
        let partial = session.capabilities.partialRead
        let cancelled = CancelFlag()
        try await withTaskCancellationHandler {
            try await worker.perform(.interactive) { connection in
                if partial {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    var offset: UInt64 = 0
                    while offset < object.size {
                        if cancelled.isSet { throw DeviceError.cancelled }
                        let data = try connection.read(object.id, offset: offset, length: UInt32(min(UInt64(4 << 20), object.size - offset)))
                        if data.isEmpty { throw DeviceError.sizeMismatch(expected: object.size, actual: offset) }
                        try handle.write(contentsOf: data)
                        offset += UInt64(data.count)
                        progress(Double(offset) / Double(max(1, object.size)))
                        worker.yieldToWaitingWork()
                    }
                } else {
                    try connection.download(object.id, to: url) { bytes in
                        progress(Double(bytes) / Double(max(1, object.size)))
                        return cancelled.isSet ? .stop : .proceed
                    }
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }

    func clear() {
        cancel()
        try? FileManager.default.removeItem(at: folder)
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
