import Foundation
import ImageIO

/// How imported photos are arranged on the Mac.
public enum ImportLayout: String, Sendable, Codable, CaseIterable, Identifiable {
    /// 2026/2026-11-13
    case yearAndDay
    /// 2026/11
    case yearAndMonth
    /// Everything in one folder.
    case single

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .yearAndDay: "Year, then day (2026/2026-11-13)"
        case .yearAndMonth: "Year, then month (2026/11)"
        case .single: "One folder"
        }
    }

    public func relativePath(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = String(format: "%04d", parts.year ?? 0)
        let month = String(format: "%02d", parts.month ?? 0)
        let day = String(format: "%02d", parts.day ?? 0)
        switch self {
        case .yearAndDay: return "\(year)/\(year)-\(month)-\(day)"
        case .yearAndMonth: return "\(year)/\(month)"
        case .single: return ""
        }
    }
}

/// A folder on the phone where the camera or the system saves photos.
public struct CameraFolder: Sendable, Hashable, Identifiable {
    public var folder: FolderRef
    /// Names from the top of the storage ("DCIM", "Camera").
    public var path: [String]
    public var storageName: String

    public var id: FolderRef { folder }
    public var name: String { path.last ?? "DCIM" }
}

/// A photo or video found by Import Photos.
public struct ImportCandidate: Sendable, Hashable, Identifiable {
    public var object: ObjectInfo
    public var folderPath: [String]
    public var isNew: Bool

    public var id: String { "\(object.storageID)/\(object.id)" }
}

/// Finds the camera folders on a phone and what's new in them since the last import.
public enum PhotoScanner {
    /// DCIM and every folder in it, plus Pictures/Screenshots, on every storage.
    public static func cameraFolders(in session: DeviceSession) async throws -> [CameraFolder] {
        var found: [CameraFolder] = []
        for storage in try await session.storages() {
            let root = FolderRef.root(storage.id)
            let top = try await session.children(of: root)
            if let dcim = top.first(where: { $0.isFolder && $0.name.caseInsensitiveCompare("DCIM") == .orderedSame }) {
                let dcimRef = FolderRef(storageID: storage.id, folderID: dcim.id)
                found.append(CameraFolder(folder: dcimRef, path: [dcim.name], storageName: storage.displayName))
                for sub in try await session.children(of: dcimRef) where sub.isFolder && !sub.isHidden {
                    found.append(CameraFolder(folder: FolderRef(storageID: storage.id, folderID: sub.id), path: [dcim.name, sub.name], storageName: storage.displayName))
                }
            }
            if let pictures = top.first(where: { $0.isFolder && $0.name.caseInsensitiveCompare("Pictures") == .orderedSame }) {
                let picturesRef = FolderRef(storageID: storage.id, folderID: pictures.id)
                if let shots = try await session.children(of: picturesRef).first(where: { $0.isFolder && $0.name.caseInsensitiveCompare("Screenshots") == .orderedSame }) {
                    found.append(CameraFolder(folder: FolderRef(storageID: storage.id, folderID: shots.id), path: [pictures.name, shots.name], storageName: storage.displayName))
                }
            }
        }
        return found
    }

    /// The photos and videos directly in the given folders (DCIM itself is listed without its subfolders,
    /// which have their own entries), each marked new or already imported. Newest first.
    public static func candidates(in folders: [CameraFolder], session: DeviceSession, ledger: ImportLedger, refresh: Bool = false) async throws -> [ImportCandidate] {
        var result: [ImportCandidate] = []
        for folder in folders {
            try Task.checkCancellation()
            for object in try await session.children(of: folder.folder, refresh: refresh) where !object.isFolder && !object.isHidden && object.kind.isMedia {
                let key = ImportLedger.key(for: object, folderPath: folder.path)
                result.append(ImportCandidate(object: object, folderPath: folder.path, isNew: !ledger.contains(key)))
            }
        }
        return result.sorted { ($0.object.modified ?? .distantPast) > ($1.object.modified ?? .distantPast) }
    }
}

/// When a photo or video was taken, read from the file itself when it says, so dated folders follow the
/// camera rather than the copy.
public enum PhotoDates {
    public static func captureDate(of url: URL, kind: FileKind) -> Date? {
        guard kind == .image,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        guard let text = (exif?[kCGImagePropertyExifDateTimeOriginal] ?? tiff?[kCGImagePropertyTIFFDateTime]) as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.timeZone = .current
        return formatter.date(from: text)
    }
}
