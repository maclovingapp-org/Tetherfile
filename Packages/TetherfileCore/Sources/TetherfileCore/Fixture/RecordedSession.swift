import Foundation

/// A recorded phone session: what one or more phones reported (identity, storages, the file tree, how fast
/// they answered), replayed by `FixtureTransport`. Recorded from a real phone with Debug › Record Session
/// (names, sizes and dates only, never file contents), or written by hand with generators for large trees.
public struct RecordedSession: Codable, Sendable {
    public static let currentFormat = 1

    public var format: Int
    public var note: String?
    public var devices: [RecordedDevice]

    public init(note: String? = nil, devices: [RecordedDevice]) {
        format = Self.currentFormat
        self.note = note
        self.devices = devices
    }

    public static func load(from url: URL) throws -> RecordedSession {
        let session = try JSONDecoder.tetherfile.decode(RecordedSession.self, from: Data(contentsOf: url))
        guard session.format <= currentFormat else { throw VersionedFile.Problem.newerFormat(session.format) }
        return session
    }

    /// A session shipped with the app (Debug builds, tests, screenshots).
    public static func bundled(_ name: String) throws -> RecordedSession {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw DeviceError.failed("No fixture named \(name).")
        }
        return try load(from: url)
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder.tetherfile
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

public struct RecordedDevice: Codable, Sendable {
    public enum StartState: String, Codable, Sendable {
        case ready
        /// Opens, but shows no storage until unlocked (`unlockAfter`, or `FixtureTransport.unlock`).
        case locked
        /// Another app holds the USB interface for `busyAttempts` opens (or until released).
        case busy
    }

    public var descriptor: DeviceDescriptor
    public var availability: DeviceAvailability
    public var startState: StartState
    public var unlockAfter: Double?
    public var busyAttempts: Int?
    public var attachedAtStart: Bool
    /// Number files differently on every connection, as recent Android versions do.
    public var renumberOnReconnect: Bool
    public var capabilities: DeviceCapabilities
    public var storages: [StorageInfo]
    public var objects: [RecordedObject]
    public var generators: [RecordedGenerator]
    public var timing: RecordedTiming

    public init(
        descriptor: DeviceDescriptor, availability: DeviceAvailability = .fileTransfer, startState: StartState = .ready,
        unlockAfter: Double? = nil, busyAttempts: Int? = nil, attachedAtStart: Bool = true, renumberOnReconnect: Bool = false,
        capabilities: DeviceCapabilities = DeviceCapabilities(partialRead: true, thumbnails: true),
        storages: [StorageInfo], objects: [RecordedObject] = [], generators: [RecordedGenerator] = [], timing: RecordedTiming = .instant
    ) {
        self.descriptor = descriptor
        self.availability = availability
        self.startState = startState
        self.unlockAfter = unlockAfter
        self.busyAttempts = busyAttempts
        self.attachedAtStart = attachedAtStart
        self.renumberOnReconnect = renumberOnReconnect
        self.capabilities = capabilities
        self.storages = storages
        self.objects = objects
        self.generators = generators
        self.timing = timing
    }

    enum CodingKeys: String, CodingKey {
        case descriptor, availability, startState, unlockAfter, busyAttempts, attachedAtStart, renumberOnReconnect
        case capabilities, storages, objects, generators, timing
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        descriptor = try c.decode(DeviceDescriptor.self, forKey: .descriptor)
        availability = try c.decodeIfPresent(DeviceAvailability.self, forKey: .availability) ?? .fileTransfer
        startState = try c.decodeIfPresent(StartState.self, forKey: .startState) ?? .ready
        unlockAfter = try c.decodeIfPresent(Double.self, forKey: .unlockAfter)
        busyAttempts = try c.decodeIfPresent(Int.self, forKey: .busyAttempts)
        attachedAtStart = try c.decodeIfPresent(Bool.self, forKey: .attachedAtStart) ?? true
        renumberOnReconnect = try c.decodeIfPresent(Bool.self, forKey: .renumberOnReconnect) ?? false
        capabilities = try c.decodeIfPresent(DeviceCapabilities.self, forKey: .capabilities) ?? DeviceCapabilities(partialRead: true, thumbnails: true)
        storages = try c.decode([StorageInfo].self, forKey: .storages)
        objects = try c.decodeIfPresent([RecordedObject].self, forKey: .objects) ?? []
        generators = try c.decodeIfPresent([RecordedGenerator].self, forKey: .generators) ?? []
        timing = try c.decodeIfPresent(RecordedTiming.self, forKey: .timing) ?? .instant
    }
}

/// One recorded file or folder. `parent` 0 means the top of the storage.
public struct RecordedObject: Codable, Sendable {
    public var id: ObjectID
    public var parent: ObjectID
    public var storage: UInt32
    public var name: String
    public var size: UInt64?
    public var modified: Date?
    public var folder: Bool?

    public init(id: ObjectID, parent: ObjectID, storage: UInt32, name: String, size: UInt64? = nil, modified: Date? = nil, folder: Bool? = nil) {
        self.id = id
        self.parent = parent
        self.storage = storage
        self.name = name
        self.size = size
        self.modified = modified
        self.folder = folder
    }
}

/// Makes many files at once, for large folders that would be tedious to record: "5,000 photos in DCIM/Camera".
///
/// Pattern tokens: `{n}` or `{n:4}` (a counter, zero padded), `{date}` (yyyyMMdd_HHmmss of the file's date).
public struct RecordedGenerator: Codable, Sendable {
    public var storage: UInt32
    /// Folder names from the top of the storage; missing folders are made.
    public var path: [String]
    public var pattern: String
    public var count: Int
    public var sizeMin: UInt64
    public var sizeMax: UInt64
    public var start: Date
    /// Seconds between files' dates (negative to go back in time).
    public var step: Double
    /// Every `every`-th file uses this pattern and size instead (videos among photos).
    public var alternate: Alternate?
    /// Spread the files over this many subfolders, named by `subfolderPattern`.
    public var subfolders: Int?
    public var subfolderPattern: String?

    public struct Alternate: Codable, Sendable {
        public var every: Int
        public var pattern: String
        public var sizeMin: UInt64
        public var sizeMax: UInt64
    }

    public init(
        storage: UInt32, path: [String], pattern: String, count: Int, sizeMin: UInt64, sizeMax: UInt64, start: Date, step: Double,
        alternate: Alternate? = nil, subfolders: Int? = nil, subfolderPattern: String? = nil
    ) {
        self.storage = storage
        self.path = path
        self.pattern = pattern
        self.count = count
        self.sizeMin = sizeMin
        self.sizeMax = sizeMax
        self.start = start
        self.step = step
        self.alternate = alternate
        self.subfolders = subfolders
        self.subfolderPattern = subfolderPattern
    }
}

/// How fast the recorded phone answered. Zero means instant (tests).
public struct RecordedTiming: Codable, Sendable {
    /// Seconds for any listing, plus per item listed.
    public var listBase: Double
    public var listPerItem: Double
    /// Seconds for other operations (make folder, rename, delete, info).
    public var operation: Double
    public var thumbnail: Double
    /// Transfer speed; 0 for unlimited.
    public var bytesPerSecond: Double

    public init(listBase: Double, listPerItem: Double, operation: Double, thumbnail: Double, bytesPerSecond: Double) {
        self.listBase = listBase
        self.listPerItem = listPerItem
        self.operation = operation
        self.thumbnail = thumbnail
        self.bytesPerSecond = bytesPerSecond
    }

    public static let instant = RecordedTiming(listBase: 0, listPerItem: 0, operation: 0, thumbnail: 0, bytesPerSecond: 0)
    /// Roughly a modern phone over USB 2.
    public static let typicalPhone = RecordedTiming(listBase: 0.04, listPerItem: 0.0002, operation: 0.02, thumbnail: 0.012, bytesPerSecond: 38_000_000)
}

/// Records a real phone's tree (names, sizes, dates; never contents) as a fixture, for development and
/// bug reports. Started only by the person, from the Debug menu in development builds.
public enum SessionRecorder {
    public static func record(_ session: DeviceSession, limit: Int = 50_000) async throws -> RecordedSession {
        var objects: [RecordedObject] = []
        let storages = try await session.storages(refresh: true)
        storageLoop: for storage in storages {
            var stop = false
            try await session.walk(.root(storage.id), lane: .interactive) { entry in
                let o = entry.object
                objects.append(RecordedObject(
                    id: o.id, parent: o.parentID, storage: o.storageID, name: o.name,
                    size: o.isFolder ? nil : o.size, modified: o.modified, folder: o.isFolder ? true : nil
                ))
                if objects.count >= limit { stop = true }
                return !stop
            }
            if stop { break storageLoop }
        }
        let device = RecordedDevice(
            descriptor: session.descriptor, capabilities: session.capabilities, storages: storages,
            objects: objects, timing: .typicalPhone
        )
        return RecordedSession(note: "Recorded from \(session.descriptor.displayName)", devices: [device])
    }
}
