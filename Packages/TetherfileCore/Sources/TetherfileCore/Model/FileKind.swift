import Foundation

/// A coarse file type, from the name alone (MTP format codes are unreliable across phones).
public enum FileKind: String, Sendable, Codable, CaseIterable {
    case folder, image, video, audio, document, archive, package, other

    public init(name: String, isFolder: Bool) {
        if isFolder { self = .folder; return }
        let ext = (name as NSString).pathExtension.lowercased()
        self = FileKind.byExtension[ext] ?? .other
    }

    /// Photos and videos: what Import Photos looks for and what gets thumbnails.
    public var isMedia: Bool { self == .image || self == .video }

    public var label: String {
        switch self {
        case .folder: "Folder"
        case .image: "Image"
        case .video: "Video"
        case .audio: "Audio"
        case .document: "Document"
        case .archive: "Archive"
        case .package: "App package"
        case .other: "File"
        }
    }

    private static let byExtension: [String: FileKind] = {
        var map: [String: FileKind] = [:]
        for ext in ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "dng", "raw", "bmp", "tif", "tiff", "avif"] { map[ext] = .image }
        for ext in ["mp4", "mov", "m4v", "3gp", "3g2", "mkv", "webm", "avi"] { map[ext] = .video }
        for ext in ["mp3", "m4a", "aac", "flac", "ogg", "opus", "wav", "amr", "mid", "midi"] { map[ext] = .audio }
        for ext in ["pdf", "txt", "md", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "rtf", "csv", "epub", "json", "xml", "html", "vcf", "ics"] { map[ext] = .document }
        for ext in ["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz"] { map[ext] = .archive }
        for ext in ["apk", "apks", "xapk", "aab", "obb"] { map[ext] = .package }
        return map
    }()
}
