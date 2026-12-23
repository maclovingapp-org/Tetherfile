import Foundation

/// A device's identity for this run of the app. The real transport builds it from the USB serial number
/// (stable across plugs) and falls back to the bus location when a phone hides its serial.
public struct DeviceID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public var description: String { raw }
}

/// What the Mac knows about a connected phone or tablet.
public struct DeviceDescriptor: Hashable, Sendable, Codable {
    public var id: DeviceID
    public var vendorID: UInt16
    public var productID: UInt16
    public var manufacturer: String
    public var model: String
    /// The name the person gave the phone ("Sam's Pixel"), when the phone reports one.
    public var friendlyName: String?
    /// USB serial number. Used to recognise the same phone again (import history, partial files).
    public var serial: String?

    public init(
        id: DeviceID, vendorID: UInt16, productID: UInt16, manufacturer: String, model: String,
        friendlyName: String? = nil, serial: String? = nil
    ) {
        self.id = id
        self.vendorID = vendorID
        self.productID = productID
        self.manufacturer = manufacturer
        self.model = model
        self.friendlyName = friendlyName
        self.serial = serial
    }

    /// The name shown on the device's ticket.
    public var displayName: String {
        if let friendlyName, !friendlyName.trimmingCharacters(in: .whitespaces).isEmpty { return friendlyName }
        if model.isEmpty { return manufacturer.isEmpty ? "Phone" : manufacturer }
        return model
    }

    /// A stable key for this phone across connections, safe to use in file names.
    public var persistentKey: String {
        let base = serial.flatMap { $0.isEmpty ? nil : $0 } ?? "\(vendorID)-\(productID)-\(model)"
        return base.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
    }
}

/// How a USB device presents itself when it is plugged in.
public enum DeviceAvailability: String, Sendable, Codable, Hashable {
    /// It offers file transfer (MTP). Tetherfile can open it.
    case fileTransfer
    /// An Android phone that is set to "Charging only" (or "No data transfer"): it has no MTP interface.
    case chargingOnly
}

public enum StorageKind: String, Sendable, Codable, Hashable {
    case `internal`
    case removable
    case other
}

public struct StorageInfo: Hashable, Sendable, Codable, Identifiable {
    public var id: UInt32
    public var name: String
    public var kind: StorageKind
    public var capacity: UInt64
    public var free: UInt64

    public init(id: UInt32, name: String, kind: StorageKind, capacity: UInt64, free: UInt64) {
        self.id = id
        self.name = name
        self.kind = kind
        self.capacity = capacity
        self.free = free
    }

    public var used: UInt64 { capacity > free ? capacity - free : 0 }
    public var usedFraction: Double { capacity == 0 ? 0 : Double(used) / Double(capacity) }

    /// "Internal storage" or "SD card", the way people name them, rather than the phone's own label.
    public var displayName: String {
        switch kind {
        case .internal: "Internal storage"
        case .removable: "SD card"
        case .other: name.isEmpty ? "Storage" : name
        }
    }
}

public typealias ObjectID = UInt32

public extension ObjectID {
    /// The parent value meaning "the top of a storage" when listing.
    static let storageRoot: ObjectID = 0xFFFF_FFFF
}

/// One file or folder on the phone.
public struct ObjectInfo: Hashable, Sendable, Codable, Identifiable {
    public var id: ObjectID
    public var parentID: ObjectID
    public var storageID: UInt32
    public var name: String
    public var size: UInt64
    public var modified: Date?
    public var isFolder: Bool

    public init(
        id: ObjectID, parentID: ObjectID, storageID: UInt32, name: String, size: UInt64, modified: Date?, isFolder: Bool
    ) {
        self.id = id
        self.parentID = parentID
        self.storageID = storageID
        self.name = name
        self.size = size
        self.modified = modified
        self.isFolder = isFolder
    }

    public var kind: FileKind { FileKind(name: name, isFolder: isFolder) }
    public var isHidden: Bool { name.hasPrefix(".") }
    public var fileExtension: String { (name as NSString).pathExtension.lowercased() }
}

/// A folder on the phone: a storage and a folder in it (`.storageRoot` for the top).
public struct FolderRef: Hashable, Sendable, Codable {
    public var storageID: UInt32
    public var folderID: ObjectID

    public init(storageID: UInt32, folderID: ObjectID) {
        self.storageID = storageID
        self.folderID = folderID
    }

    public static func root(_ storageID: UInt32) -> FolderRef { FolderRef(storageID: storageID, folderID: .storageRoot) }
    public var isRoot: Bool { folderID == .storageRoot }
}

/// One step of a path on the phone, for the path bar.
public struct PathComponent: Hashable, Sendable, Codable {
    public var folder: FolderRef
    public var name: String

    public init(folder: FolderRef, name: String) {
        self.folder = folder
        self.name = name
    }
}
