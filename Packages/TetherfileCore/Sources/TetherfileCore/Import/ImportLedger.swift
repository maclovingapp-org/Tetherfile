import Foundation
import Synchronization

/// Remembers which photos and videos were already imported from a phone, so the next import offers only
/// what is new. One small file per phone in Application Support. Nothing about the photos is kept except
/// this key: folder path, name, size and date.
public final class ImportLedger: Sendable {
    public static let format = 1

    private struct Payload: Codable {
        var keys: Set<String> = []
        var lastImport: Date?
    }

    public let url: URL
    private let state: Mutex<Payload>
    /// Set when the history file couldn't be used (newer format, or damaged and moved aside).
    public let problem: VersionedFile.Problem?

    public init(url: URL) {
        self.url = url
        do {
            state = Mutex((try VersionedFile.read(Payload.self, from: url, format: Self.format)) ?? Payload())
            problem = nil
        } catch let problem as VersionedFile.Problem {
            state = Mutex(Payload())
            self.problem = problem
        } catch {
            state = Mutex(Payload())
            problem = nil
        }
    }

    public convenience init(folders: AppFolders, deviceKey: String) {
        self.init(url: folders.importHistory.appendingPathComponent("\(deviceKey).json"))
    }

    public static func key(for object: ObjectInfo, folderPath: [String]) -> String {
        let date = object.modified.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
        return "\(object.storageID)/\((folderPath + [object.name]).joined(separator: "/"))|\(object.size)|\(date)"
    }

    public func contains(_ key: String) -> Bool { state.withLock { $0.keys.contains(key) } }
    public var count: Int { state.withLock { $0.keys.count } }
    public var lastImport: Date? { state.withLock { $0.lastImport } }

    public func insert(_ key: String) {
        state.withLock { _ = $0.keys.insert(key) }
    }

    /// Writes the history to disk (atomically). A history from a newer Tetherfile is never overwritten.
    public func save(markingImport: Bool = false) throws {
        if case .newerFormat = problem { return }
        let payload = state.withLock { payload in
            if markingImport { payload.lastImport = Date() }
            return payload
        }
        try VersionedFile.write(payload, to: url, format: Self.format)
    }

    public func forgetAll() throws {
        state.withLock { $0 = Payload() }
        try? FileManager.default.removeItem(at: url)
    }
}
