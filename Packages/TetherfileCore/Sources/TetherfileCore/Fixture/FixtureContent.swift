import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// The contents of fixture files: made up on demand and always the same for the same file, so a copy can be
/// checked byte for byte. Photos are real JPEGs (a simple flat landscape with the date in its EXIF), padded to
/// the recorded size, so Quick Look, thumbnails and dated import all work as with a phone.
enum FixtureContent {
    /// Pseudo-random bytes (SplitMix64), addressable at any offset.
    static func bytes(seed: UInt64, offset: UInt64, count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var position = offset
            var written = 0
            while written < count {
                let block = position / 8
                var word = mix(seed &+ block &* 0x9E37_79B9_7F4A_7C15)
                let skip = Int(position % 8)
                let take = min(8 - skip, count - written)
                withUnsafeBytes(of: &word) { wordBytes in
                    (base + written).copyMemory(from: wordBytes.baseAddress! + skip, byteCount: take)
                }
                written += take
                position += UInt64(take)
            }
        }
        return data
    }

    static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private static let photoCache = Mutex<[UInt64: Data]>([:])

    /// The head of a fixture file: a real JPEG for photos, readable text for notes, nil for random bytes.
    static func head(seed: UInt64, name: String, size: UInt64, date: Date?) -> Data? {
        let kind = FileKind(name: name, isFolder: false)
        let ext = (name as NSString).pathExtension.lowercased()
        if kind == .image, ext == "jpg" || ext == "jpeg" {
            if let cached = photoCache.withLock({ $0[seed] }) { return cached }
            let jpeg = photo(seed: seed, width: 1200, height: 900, date: date) ?? Data()
            photoCache.withLock { cache in
                if cache.count > 24 { cache.removeAll() }
                cache[seed] = jpeg
            }
            return jpeg
        }
        if ext == "txt" || ext == "md" {
            return note(seed: seed, title: (name as NSString).deletingPathExtension, size: size)
        }
        return nil
    }

    /// `count` bytes from `offset` of a fixture file of `size` bytes.
    static func slice(seed: UInt64, name: String, size: UInt64, date: Date?, offset: UInt64, count: Int) -> Data {
        let head = head(seed: seed, name: name, size: size, date: date) ?? Data()
        var out = Data(capacity: count)
        if offset < UInt64(head.count) {
            let end = min(UInt64(head.count), offset + UInt64(count))
            out.append(head.subdata(in: Int(offset)..<Int(end)))
        }
        let remaining = count - out.count
        if remaining > 0 {
            out.append(bytes(seed: seed, offset: offset + UInt64(out.count), count: remaining))
        }
        return out
    }

    /// A small flat landscape: sky, a sun, two hills, a ground band. Colours from the seed.
    static func photo(seed: UInt64, width: Int, height: Int, date: Date?) -> Data? {
        let r = mix(seed)
        func channel(_ shift: UInt64, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            low + (high - low) * CGFloat((r >> shift) & 0xFF) / 255
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        let hueShift = channel(0, 0, 1)
        context.setFillColor(CGColor(srgbRed: 0.45 + 0.4 * hueShift, green: 0.70, blue: 0.86 - 0.3 * hueShift, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(CGColor(srgbRed: 1.0, green: channel(8, 0.72, 0.92), blue: channel(16, 0.35, 0.6), alpha: 1))
        let sun = h * channel(24, 0.10, 0.16)
        context.fillEllipse(in: CGRect(x: w * channel(32, 0.15, 0.8), y: h * channel(40, 0.55, 0.75), width: sun * 2, height: sun * 2))
        for (index, tone) in [(0, 0.42), (1, 0.30)] {
            let base = h * (index == 0 ? 0.34 : 0.22)
            let peak = h * channel(UInt64(48 + index * 8), 0.45, 0.62)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: base))
            path.addQuadCurve(to: CGPoint(x: w, y: base * 0.9), control: CGPoint(x: w * (index == 0 ? 0.3 : 0.7), y: peak))
            path.addLine(to: CGPoint(x: w, y: 0))
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(CGColor(srgbRed: 0.18 + tone * 0.3 * hueShift, green: 0.38 + tone * 0.6, blue: 0.30 + tone * 0.2, alpha: 1))
            context.fillPath()
        }
        context.setFillColor(CGColor(srgbRed: 0.86, green: 0.80, blue: 0.62, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.09))
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        if let date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: formatter.string(from: date)]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static let words = ["harbour", "ticket", "platform", "garden", "letter", "market", "window", "lantern", "river", "orchard",
                                "notebook", "kettle", "bicycle", "meadow", "station", "postcard", "pocket", "compass", "village", "bridge"]

    /// Plain sample text, sized to `size` (later bytes are padding the reader never needs).
    static func note(seed: UInt64, title: String, size: UInt64) -> Data {
        var text = "\(title)\n\n"
        var state = seed
        let target = Int(min(size, 4096))
        while text.utf8.count < target {
            var sentence: [String] = []
            for _ in 0..<(6 + Int(mix(state) % 6)) {
                state = mix(state)
                sentence.append(words[Int(state % UInt64(words.count))])
            }
            text += sentence.joined(separator: " ").capitalizedFirst + ".\n"
        }
        var data = Data(text.utf8.prefix(target))
        if UInt64(data.count) < size { data.append(Data(repeating: 0x20, count: Int(min(size, 65_536)) - data.count)) }
        return data
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
