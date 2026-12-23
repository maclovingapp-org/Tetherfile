import Foundation

/// Sizes, speeds and times in the words the interface uses.
public enum ByteFormat {
    public static func size(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(clamping: bytes))
    }

    public static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "–" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    /// "8 s left", "About 3 min left", "About 1 h 20 min left".
    public static func remaining(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "" }
        if seconds < 60 { return "\(max(1, Int(seconds.rounded(.up)))) s left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "About \(minutes) min left" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "About \(hours) h left" : "About \(hours) h \(rest) min left"
    }

    public static func count(_ value: Int, _ singular: String, _ plural: String? = nil) -> String {
        let formatted = value.formatted(.number)
        return "\(formatted) \(value == 1 ? singular : (plural ?? singular + "s"))"
    }
}

/// Measures transfer speed from real progress: an exponentially weighted average over short windows,
/// so the number settles quickly and doesn't jump with every chunk.
public struct SpeedMeter: Sendable {
    private var windowStart: TimeInterval?
    private var windowBytes: UInt64 = 0
    private var lastTotal: UInt64 = 0
    public private(set) var bytesPerSecond: Double = 0
    public let window: TimeInterval
    public let smoothing: Double

    public init(window: TimeInterval = 0.5, smoothing: Double = 0.35) {
        self.window = window
        self.smoothing = smoothing
    }

    /// Records the running total of bytes moved at time `now` (seconds, any monotonic clock).
    public mutating func record(total: UInt64, at now: TimeInterval) {
        if total < lastTotal { lastTotal = total }
        windowBytes += total - lastTotal
        lastTotal = total
        guard let start = windowStart else { windowStart = now; return }
        let elapsed = now - start
        guard elapsed >= window else { return }
        let sample = Double(windowBytes) / elapsed
        bytesPerSecond = bytesPerSecond == 0 ? sample : bytesPerSecond + smoothing * (sample - bytesPerSecond)
        windowStart = now
        windowBytes = 0
    }

    /// Starts over (after a pause), keeping the last speed as the first guess.
    public mutating func restart(total: UInt64) {
        windowStart = nil
        windowBytes = 0
        lastTotal = total
    }

    public func secondsRemaining(_ bytesLeft: UInt64) -> Double? {
        guard bytesPerSecond > 1 else { return nil }
        return Double(bytesLeft) / bytesPerSecond
    }
}

/// Names for "Keep both", Finder style: "IMG_0001 2.jpg", "IMG_0001 3.jpg"…
public enum UniqueName {
    public static func make(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        var stem = ext.isEmpty ? name : ns.deletingPathExtension
        var start = 2
        // "Photo 2" taken again → "Photo 3", not "Photo 2 2".
        if let space = stem.lastIndex(of: " "), let number = Int(stem[stem.index(after: space)...]), number >= 2 {
            stem = String(stem[..<space])
            start = number + 1
        }
        var n = start
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !isTaken(candidate) { return candidate }
            n += 1
        }
    }
}

/// Small JSON files written atomically, with a format version. A file from a newer Tetherfile is refused
/// (never overwritten); a damaged file is moved aside and reported.
public enum VersionedFile {
    public enum Problem: Error, Equatable, Sendable {
        case newerFormat(Int)
        case damaged(movedTo: URL)
    }

    struct Envelope<Payload: Codable>: Codable {
        var format: Int
        var payload: Payload
    }

    private struct FormatOnly: Codable { var format: Int }

    public static func read<Payload: Codable>(_ type: Payload.Type, from url: URL, format: Int) throws -> Payload? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let header = try? JSONDecoder().decode(FormatOnly.self, from: data), header.format > format {
            throw Problem.newerFormat(header.format)
        }
        do {
            return try JSONDecoder.tetherfile.decode(Envelope<Payload>.self, from: data).payload
        } catch {
            let aside = url.deletingPathExtension()
                .appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            throw Problem.damaged(movedTo: aside)
        }
    }

    public static func write<Payload: Codable>(_ payload: Payload, to url: URL, format: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.tetherfile.encode(Envelope(format: format, payload: payload))
        try data.write(to: url, options: .atomic)
    }
}

public extension JSONEncoder {
    static var tetherfile: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

public extension JSONDecoder {
    static var tetherfile: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Where Tetherfile keeps its own files. Tests pass their own folder.
public struct AppFolders: Sendable {
    public var support: URL
    public var caches: URL

    public init(support: URL, caches: URL) {
        self.support = support
        self.caches = caches
    }

    public static var standard: AppFolders {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tetherfile", isDirectory: true)
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.macloving.tetherfile", isDirectory: true)
        return AppFolders(support: support, caches: caches)
    }

    public var importHistory: URL { support.appendingPathComponent("ImportHistory", isDirectory: true) }
    public var partialFiles: URL { support.appendingPathComponent("InterruptedCopies.json") }
    public var thumbnails: URL { caches.appendingPathComponent("Thumbnails", isDirectory: true) }
    public var previews: URL { caches.appendingPathComponent("Previews", isDirectory: true) }
}
