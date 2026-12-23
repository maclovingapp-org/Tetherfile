import Foundation
import Synchronization

/// A copy to the phone that stopped part-way while the phone was unreachable, so Tetherfile couldn't check
/// or remove what the phone kept. Shown the next time that phone connects, with an offer to delete it.
public struct InterruptedCopy: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var deviceKey: String
    public var storageID: UInt32
    /// Folder names from the top of the storage to the file's folder.
    public var folderPath: [String]
    public var name: String
    public var expectedSize: UInt64
    public var date: Date

    public init(deviceKey: String, storageID: UInt32, folderPath: [String], name: String, expectedSize: UInt64, date: Date = Date()) {
        id = UUID()
        self.deviceKey = deviceKey
        self.storageID = storageID
        self.folderPath = folderPath
        self.name = name
        self.expectedSize = expectedSize
        self.date = date
    }

    public var displayPath: String { (folderPath + [name]).joined(separator: " › ") }
}

/// The interrupted copies to the phone, kept in a small file so they survive a quit, and the partial
/// downloads on the Mac that a crash may have left behind.
public final class InterruptedCopies: Sendable {
    private struct Payload: Codable {
        var copies: [InterruptedCopy] = []
        var macPartials: [String] = []
    }

    private let url: URL
    private let state: Mutex<Payload>
    public static let format = 1

    public init(url: URL) {
        self.url = url
        let loaded = (try? VersionedFile.read(Payload.self, from: url, format: Self.format)) ?? nil
        state = Mutex(loaded ?? Payload())
    }

    public func copies(for deviceKey: String) -> [InterruptedCopy] {
        state.withLock { $0.copies.filter { $0.deviceKey == deviceKey } }
    }

    public var all: [InterruptedCopy] { state.withLock { $0.copies } }

    public func add(_ copy: InterruptedCopy) {
        state.withLock { $0.copies.append(copy) }
        save()
    }

    public func remove(_ id: UUID) {
        state.withLock { $0.copies.removeAll { $0.id == id } }
        save()
    }

    /// Notes a partial download on the Mac before it starts (large files only), so a crash leaves a record.
    public func registerMacPartial(_ url: URL) {
        state.withLock { $0.macPartials.append(url.path) }
        save()
    }

    public func unregisterMacPartial(_ url: URL) {
        let changed = state.withLock { payload in
            let before = payload.macPartials.count
            payload.macPartials.removeAll { $0 == url.path }
            return payload.macPartials.count != before
        }
        if changed { save() }
    }

    /// Deletes partial downloads left by a crash or force quit. Returns how many were removed.
    @discardableResult
    public func removeLeftoverMacPartials() -> Int {
        let paths = state.withLock { payload in
            defer { payload.macPartials.removeAll() }
            return payload.macPartials
        }
        var removed = 0
        for path in paths where path.hasSuffix(TransferQueue.partialSuffix) {
            if (try? FileManager.default.removeItem(atPath: path)) != nil { removed += 1 }
        }
        save()
        return removed
    }

    private func save() {
        let payload = state.withLock { $0 }
        try? VersionedFile.write(payload, to: url, format: Self.format)
    }
}
