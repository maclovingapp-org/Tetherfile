import Foundation

/// Where devices come from. The app uses libmtp over USB (`LibMTPTransport`); tests, screenshots and
/// development without a phone use `FixtureTransport`, which replays a recorded session.
///
/// The transport only finds and opens devices. Everything after that goes through `DeviceConnection`,
/// one operation at a time, on that device's `DeviceWorker` thread.
public protocol DeviceTransport: AnyObject, Sendable {
    /// Plug and unplug events. The stream starts with an `.attached` event for every device already present.
    func events() -> AsyncStream<DeviceEvent>
    /// Opens a device. Runs on the device's worker thread, so it may block.
    func open(_ id: DeviceID) throws -> any DeviceConnection
}

public enum DeviceEvent: Sendable, Equatable {
    case attached(DeviceDescriptor, DeviceAvailability)
    case detached(DeviceID)
}

/// What a device can do beyond the basics.
public struct DeviceCapabilities: Sendable, Hashable, Codable {
    /// Read part of a file (GetPartialObject64). Lets downloads pause, resume, and give way to browsing.
    public var partialRead: Bool
    /// The phone returns thumbnails for photos.
    public var thumbnails: Bool

    public init(partialRead: Bool, thumbnails: Bool) {
        self.partialRead = partialRead
        self.thumbnails = thumbnails
    }
}

/// Returned from a progress callback: carry on, or stop the transfer now.
public enum TransferDirective: Sendable {
    case proceed
    case stop
}

/// An open MTP session. Every method blocks and must run on the device's worker thread only.
public protocol DeviceConnection: AnyObject, Sendable {
    var descriptor: DeviceDescriptor { get }
    var capabilities: DeviceCapabilities { get }

    func storages() throws -> [StorageInfo]
    func children(storageID: UInt32, parent: ObjectID) throws -> [ObjectInfo]
    func info(_ id: ObjectID) throws -> ObjectInfo

    /// Reads `length` bytes from `offset`. Only when `capabilities.partialRead`.
    func read(_ id: ObjectID, offset: UInt64, length: UInt32) throws -> Data
    /// Downloads a whole file to `url` (created or truncated). `progress` gets the bytes written so far.
    func download(_ id: ObjectID, to url: URL, progress: (UInt64) -> TransferDirective) throws
    /// Sends a file into `parent` (`.storageRoot` for the top of the storage) and returns the new object.
    func upload(
        from url: URL, name: String, size: UInt64, modified: Date?, storageID: UInt32, parent: ObjectID,
        progress: (UInt64) -> TransferDirective
    ) throws -> ObjectInfo
    func makeFolder(named name: String, storageID: UInt32, parent: ObjectID) throws -> ObjectInfo
    func rename(_ id: ObjectID, to name: String) throws
    /// Deletes a file, or a folder with everything in it. Permanent.
    func delete(_ id: ObjectID) throws
    /// The phone's own thumbnail (usually a small JPEG), or nil when it has none.
    func thumbnail(_ id: ObjectID) throws -> Data?
    /// Ends the session and releases the USB interface. Safe to call twice.
    func close()
}

/// Everything that can go wrong talking to a phone, in terms the interface can explain.
public enum DeviceError: Error, Sendable, Equatable {
    /// The cable was pulled, the phone rebooted, or the session died.
    case disconnected
    /// Another app (or macOS's camera import service) holds the USB interface.
    case busy
    /// The phone is set to "Charging only".
    case noFileTransferMode
    /// The phone is locked, so it shows no storage.
    case locked
    case notFound
    case cancelled
    case paused
    case phoneFull
    case macFull
    case sizeMismatch(expected: UInt64, actual: UInt64)
    case nameNotAllowed(String)
    case unsupported(String)
    case failed(String)
}

extension DeviceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .disconnected: "The phone was disconnected."
        case .busy: "Another app is using the phone."
        case .noFileTransferMode: "The phone is set to charging only."
        case .locked: "The phone is locked."
        case .notFound: "The file is no longer on the phone."
        case .cancelled: "Cancelled."
        case .paused: "Paused."
        case .phoneFull: "There isn't enough space on the phone."
        case .macFull: "There isn't enough space on this Mac."
        case let .sizeMismatch(expected, actual):
            "The copy is incomplete (\(ByteFormat.size(actual)) of \(ByteFormat.size(expected)))."
        case let .nameNotAllowed(name): "The phone doesn't allow the name “\(name)”."
        case let .unsupported(what): "The phone doesn't support \(what)."
        case let .failed(message): message
        }
    }
}
