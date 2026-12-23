import Foundation
import Observation
import Synchronization

public enum TransferDirection: String, Sendable, Codable {
    case toMac
    case toPhone
}

/// What happens when a file with the same name is already there.
public enum ConflictChoice: String, Sendable, Codable, CaseIterable, Identifiable {
    case ask
    case keepBoth
    case replace
    case skip

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ask: "Ask each time"
        case .keepBoth: "Keep both"
        case .replace: "Replace"
        case .skip: "Skip"
        }
    }
}

/// A name clash waiting for the person to decide.
public struct TransferConflict: Sendable, Equatable {
    public var name: String
    public var existingSize: UInt64?
    public var incomingSize: UInt64
    /// Where the clash is, for the question ("in Downloads", "in DCIM › Camera").
    public var place: String
}

/// How a download is placed on the Mac.
public enum DownloadDestination: Sendable {
    /// Into this folder, with the name rules (conflicts, folders merged).
    case folder(URL)
    /// Exactly here (a file promise: Finder chose the place and name).
    case exact(URL)
    /// Photo import: dated folders under `root`, already-imported files recorded in `ledger`.
    case photoImport(root: URL, layout: ImportLayout, ledger: ImportLedger)
}

/// Lets the worker thread see a pause or cancel as soon as it is asked for.
final class TransferControl: Sendable {
    enum Request: Sendable { case none, pause, cancel }
    private let request = Mutex(Request.none)

    var current: Request { request.withLock { $0 } }
    func ask(_ value: Request) { request.withLock { $0 = value } }
    func clear() { request.withLock { $0 = .none } }

    /// The error a transfer throws to stop, or nil to carry on.
    var stopError: DeviceError? {
        switch current {
        case .none: nil
        case .pause: .paused
        case .cancel: .cancelled
        }
    }
}

/// One row in the transfer queue: a file or folder (with everything in it) going one way, or one photo
/// import. Folders of thousands of files stay one row with a file count.
@MainActor
@Observable
public final class TransferItem: Identifiable {
    public enum State: Equatable, Sendable {
        case queued
        case preparing
        case running
        case paused
        case needsDecision
        case done
        case failed(String)
        case cancelled

        public var isFinished: Bool {
            switch self {
            case .done, .failed, .cancelled: true
            default: false
            }
        }

        public var isActive: Bool { self == .running || self == .preparing }
    }

    public nonisolated let id = UUID()
    public let direction: TransferDirection
    public let deviceID: DeviceID
    public let deviceName: String
    /// The file or folder name, or "Photos" for an import.
    public let title: String
    public let isFolder: Bool
    /// Where it goes, in words ("Downloads", "Internal storage › DCIM").
    public let destinationLabel: String
    public let isImport: Bool

    public internal(set) var state: State = .queued
    public internal(set) var totalBytes: UInt64 = 0
    public internal(set) var doneBytes: UInt64 = 0
    public internal(set) var totalFiles = 0
    public internal(set) var doneFiles = 0
    public internal(set) var skippedFiles = 0
    public internal(set) var failedFiles: [String] = []
    public internal(set) var bytesPerSecond: Double = 0
    public internal(set) var secondsRemaining: Double?
    public internal(set) var currentFileName: String?
    public internal(set) var conflict: TransferConflict?
    /// For downloads: the file or folder made on the Mac (for Show in Finder).
    public internal(set) var resultURL: URL?
    /// A short account of how it ended ("Cancelled after 1,204 of 3,000 files").
    public internal(set) var summary: String?

    var work: TransferWork
    /// Bytes of the files already finished (the running file's bytes are added on top).
    @ObservationIgnored var completedBytes: UInt64 = 0
    @ObservationIgnored let control = TransferControl()
    @ObservationIgnored var meter = SpeedMeter()
    /// Applies to the rest of this transfer once the person picks "Apply to all".
    var conflictOverride: ConflictChoice?
    /// Called once, when the item finishes (file promises wait for this).
    var completion: (@MainActor (Result<URL?, any Error>) -> Void)?

    init(
        direction: TransferDirection, deviceID: DeviceID, deviceName: String, title: String, isFolder: Bool,
        destinationLabel: String, isImport: Bool = false, work: TransferWork
    ) {
        self.direction = direction
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.title = title
        self.isFolder = isFolder
        self.destinationLabel = destinationLabel
        self.isImport = isImport
        self.work = work
    }

    public var fractionDone: Double {
        guard totalBytes > 0 else { return state == .done ? 1 : 0 }
        return min(1, Double(doneBytes) / Double(totalBytes))
    }

    public var canPause: Bool { state == .queued || state.isActive || state == .needsDecision }
    public var canResume: Bool { state == .paused }
    public var canCancel: Bool { !state.isFinished }
    public var canRetry: Bool {
        if case .failed = state { return true }
        return state == .cancelled
    }
}

/// The plan behind a transfer item.
enum TransferWork {
    case download(DownloadWork)
    case upload(UploadWork)
}

/// A file on the phone that is to be copied, and where it sits relative to the transfer's top folder.
struct PlannedDownload {
    var object: ObjectInfo
    var relativeDirectory: [String]
    /// The folder path on the phone from the top of the storage (for import history and re-finding it).
    var phoneFolderPath: [String]
    var done = false
}

final class DownloadWork {
    /// Folder names from the top of the storage to the folder holding `roots`.
    let sourceFolderPath: [String]
    let storageID: UInt32
    /// The selected files and folders (one for a normal row, many for an import).
    var roots: [ObjectInfo]
    let destination: DownloadDestination
    var files: [PlannedDownload]?
    /// Folders inside the selection (relative paths), made on the Mac even when empty.
    var folderEntries: [[String]] = []
    /// Set for imports: the files are chosen up front, not found by walking.
    let isPrePlanned: Bool

    init(sourceFolderPath: [String], storageID: UInt32, roots: [ObjectInfo], destination: DownloadDestination, planned: [PlannedDownload]? = nil) {
        self.sourceFolderPath = sourceFolderPath
        self.storageID = storageID
        self.roots = roots
        self.destination = destination
        files = planned
        isPrePlanned = planned != nil
    }
}

struct PlannedUpload {
    var url: URL
    var relativeDirectory: [String]
    var size: UInt64
    var modified: Date?
    var done = false
}

final class UploadWork {
    let source: URL
    /// Where it goes: folder names from the top of the storage (to find it again after a reconnect).
    let destinationPath: [String]
    let storageID: UInt32
    var destination: FolderRef
    var files: [PlannedUpload]?
    var emptyDirectories: [[String]] = []
    /// Folders made or found on the phone, by relative path ("" is the destination itself).
    var folderIDs: [String: ObjectID] = [:]
    var holdsSecurityScope = false

    init(source: URL, destination: FolderRef, destinationPath: [String]) {
        self.source = source
        self.destination = destination
        self.destinationPath = destinationPath
        storageID = destination.storageID
    }
}
