import AppKit
import SwiftUI
import TetherfileCore
import UniformTypeIdentifiers

/// Every symbol Tetherfile uses, by role, mapped to SF Symbols. The same action uses the same symbol in the
/// top bar, menus, inspector and onboarding. `AppTests` checks that each one exists on macOS 26.
enum Glyph: CaseIterable {
    case folder, file, image, video, audio, document, archive, package
    case back, forward, chevronRight, chevronDown, up
    case search, list, grid, sort, newFolder, trash, rename, eject
    case toMac, toPhone, pause, play, close, retry, refresh
    case phone, tablet, sdCard, storage, camera, warning, check, lock, cable, gear, plus, reveal, eye, info
    case transfers, busy

    var symbolName: String {
        switch self {
        case .folder: "folder"
        case .file: "doc"
        case .image: "photo"
        case .video: "film"
        case .audio: "music.note"
        case .document: "doc.text"
        case .archive: "archivebox"
        case .package: "shippingbox"
        case .back: "chevron.left"
        case .forward: "chevron.right"
        case .chevronRight: "chevron.right"
        case .chevronDown: "chevron.down"
        case .up: "chevron.up"
        case .search: "magnifyingglass"
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        case .sort: "arrow.up.arrow.down"
        case .newFolder: "folder.badge.plus"
        case .trash: "trash"
        case .rename: "pencil"
        case .eject: "eject"
        case .toMac: "arrow.down.circle"
        case .toPhone: "arrow.up.circle"
        case .pause: "pause.fill"
        case .play: "play.fill"
        case .close: "xmark"
        case .retry, .refresh: "arrow.clockwise"
        case .phone: "smartphone"
        case .tablet: "ipad.landscape"
        case .sdCard: "sdcard"
        case .storage: "internaldrive"
        case .camera: "camera"
        case .warning: "exclamationmark.triangle.fill"
        case .check: "checkmark.circle.fill"
        case .lock: "lock.fill"
        case .cable: "cable.connector"
        case .gear: "gearshape"
        case .plus: "plus"
        case .reveal: "arrow.right.circle"
        case .eye: "eye"
        case .info: "info.circle"
        case .transfers: "arrow.down.to.line"
        case .busy: "hand.raised.fill"
        }
    }

    static func forKind(_ kind: FileKind) -> Glyph {
        switch kind {
        case .folder: .folder
        case .image: .image
        case .video: .video
        case .audio: .audio
        case .document: .document
        case .archive: .archive
        case .package: .package
        case .other: .file
        }
    }

    /// The symbol as an AppKit image (template, so it takes the label colour and selection automatically).
    func image(size: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) ?? NSImage()
        image.isTemplate = true
        return image
    }
}

/// An SF Symbol at a given point size. Decorative: callers give the surrounding control its label.
struct GlyphView: View {
    let glyph: Glyph
    var size: CGFloat
    var color: Color?

    init(_ glyph: Glyph, size: CGFloat = Metrics.sidebarSymbolSize, color: Color? = nil) {
        self.glyph = glyph
        self.size = size
        self.color = color
    }

    var body: some View {
        Image(systemName: glyph.symbolName)
            .font(.system(size: size))
            .foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
            .accessibilityHidden(true)
    }
}

/// The file-type icon Finder shows for a phone file (folders get the folder icon).
@MainActor
enum FileIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(for object: ObjectInfo) -> NSImage {
        let key = object.isFolder ? "/folder" : (object.name as NSString).pathExtension.lowercased()
        if let cached = cache[key] { return cached }
        let type: UTType = object.isFolder ? .folder : (UTType(filenameExtension: key) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        cache[key] = image
        return image
    }
}
