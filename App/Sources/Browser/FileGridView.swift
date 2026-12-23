import AppKit
import SwiftUI
import TetherfileCore

/// The folder as icons (NSCollectionView): thumbnails stream in for the visible items only.
struct FileGridView: NSViewRepresentable {
    let app: AppModel
    let browser: BrowserModel

    func makeCoordinator() -> FileGridCoordinator {
        FileGridCoordinator(app: app, browser: browser)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let rows = browser.rows
        let selection = browser.selection
        let textSize = app.settings.textSize
        _ = browser.renameRequest
        context.coordinator.update(rows: rows, selection: selection, textSize: textSize)
    }
}

@MainActor
final class FileGridCoordinator: BrowserActionTarget, NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate {
    private var collectionView: FileCollectionView!
    private var rows: [ObjectInfo] = []
    private var applyingSelection = false
    private var lastTextSize = -1
    private let promises: PromiseWriter
    private var typed = ""
    private var typedAt = Date.distantPast

    override init(app: AppModel, browser: BrowserModel) {
        promises = PromiseWriter(app: app)
        super.init(app: app, browser: browser)
    }

    func makeView() -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 12, left: Metrics.contentInset, bottom: 12, right: Metrics.contentInset)
        let view = FileCollectionView()
        view.coordinator = self
        undoSource = view
        view.collectionViewLayout = layout
        view.dataSource = self
        view.delegate = self
        view.isSelectable = true
        view.allowsMultipleSelection = true
        view.backgroundColors = [.controlBackgroundColor]
        view.register(GridItem.self, forItemWithIdentifier: GridItem.identifier)
        view.registerForDraggedTypes([.fileURL, .tetherfileObject])
        view.setDraggingSourceOperationMask(.copy, forLocal: false)
        view.setDraggingSourceOperationMask(.copy, forLocal: true)
        view.setAccessibilityLabel("Files")
        let menu = NSMenu()
        menu.delegate = self
        view.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        collectionView = view
        applyItemSize()
        return scroll
    }

    private func applyItemSize() {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let scale = Typeface.scale
        layout.itemSize = NSSize(width: (Metrics.gridItem * scale).rounded(), height: (Metrics.gridItem * scale + 22 * scale).rounded())
    }

    func update(rows newRows: [ObjectInfo], selection: Set<ObjectID>, textSize: Int) {
        if textSize != lastTextSize {
            lastTextSize = textSize
            applyItemSize()
        }
        if newRows != rows {
            rows = newRows
            collectionView.reloadData()
        }
        let paths = Set(rows.indices.filter { selection.contains(rows[$0].id) }.map { IndexPath(item: $0, section: 0) })
        if paths != collectionView.selectionIndexPaths {
            applyingSelection = true
            collectionView.selectionIndexPaths = paths
            if let first = paths.min() { collectionView.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge) }
            applyingSelection = false
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GridItem.identifier, for: indexPath)
        if let grid = item as? GridItem, indexPath.item < rows.count {
            grid.configure(rows[indexPath.item], app: app, session: browser.session)
            grid.onDoubleClick = { [weak self] object in
                guard let self else { return }
                if object.isFolder { self.browser.open(object) } else { self.app.quickLookSelection() }
            }
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { syncSelection() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { syncSelection() }

    private func syncSelection() {
        guard !applyingSelection else { return }
        browser.selection = Set(collectionView.selectionIndexPaths.compactMap { $0.item < rows.count ? rows[$0.item].id : nil })
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        BrowserMenu.build(menu, app: app, browser: browser, target: self)
    }

    // MARK: Drag and drop

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard indexPath.item < rows.count, let tab = browser.tab, let location = browser.location else { return nil }
        let object = rows[indexPath.item]
        let path = browser.searchEntry(for: object.id).map { location.names + $0.relativeDirectory } ?? location.names
        return PhoneFilePromise(info: PromiseInfo(deviceID: tab.id, object: object, folderPath: path), delegate: promises)
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: any NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        if info.draggingSource as? NSCollectionView === collectionView { return [] }
        guard BrowserDrop.canAccept(info, browser: browser) else { return [] }
        let index = proposedIndexPath.pointee.item
        if dropOperation.pointee == .on, index < rows.count, rows[index].isFolder { return .copy }
        dropOperation.pointee = .before
        return .copy
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let folder = dropOperation == .on && indexPath.item < rows.count && rows[indexPath.item].isFolder ? rows[indexPath.item] : nil
        return BrowserDrop.accept(info.draggingPasteboard, onto: folder, app: app, browser: browser)
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        switch event.keyCode {
        case 49 where flags.isEmpty:
            quickLook()
            return true
        case 36 where flags.isEmpty, 76 where flags.isEmpty:
            openSelection()
            return true
        case 125 where flags == .command:
            openSelection()
            return true
        case 126 where flags == .command:
            browser.goUp()
            return true
        default:
            break
        }
        // Type-to-select, as in the list.
        guard flags.isEmpty || flags == .shift, let characters = event.characters, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.punctuationCharacters).union(.whitespaces).contains($0) }) else { return false }
        if Date().timeIntervalSince(typedAt) > 1 { typed = "" }
        typed += characters
        typedAt = Date()
        if let match = rows.firstIndex(where: { $0.name.range(of: typed, options: [.caseInsensitive, .anchored, .diacriticInsensitive]) != nil }) {
            browser.selection = [rows[match].id]
        }
        return true
    }
}

final class FileCollectionView: NSCollectionView {
    weak var coordinator: FileGridCoordinator?

    override func keyDown(with event: NSEvent) {
        if coordinator?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }
}

/// An icon: the thumbnail (or glyph) in a rounded slot, the name under it.
final class GridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("GridItem")
    private let slot = NSView()
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var thumbnailTask: Task<Void, Never>?
    private var object: ObjectInfo?
    var onDoubleClick: ((ObjectInfo) -> Void)?

    override func loadView() {
        let root = GridItemView()
        root.item = self
        view = root
        slot.wantsLayer = true
        slot.layer?.cornerRadius = Metrics.cardRadius
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 4
        icon.layer?.masksToBounds = true
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byCharWrapping
        label.cell?.truncatesLastVisibleLine = true
        for view in [slot, icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            slot.topAnchor.constraint(equalTo: root.topAnchor, constant: 2),
            slot.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            slot.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            slot.heightAnchor.constraint(equalTo: slot.widthAnchor, multiplier: 0.78),
            icon.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
            icon.widthAnchor.constraint(equalTo: slot.widthAnchor, multiplier: 0.82),
            icon.heightAnchor.constraint(equalTo: slot.heightAnchor, multiplier: 0.82),
            label.topAnchor.constraint(equalTo: slot.bottomAnchor, constant: 4),
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
        ])
    }

    @MainActor
    func configure(_ object: ObjectInfo, app: AppModel, session: DeviceSession?) {
        thumbnailTask?.cancel()
        self.object = object
        label.stringValue = object.name
        label.font = Typeface.listSecondaryFont()
        view.setAccessibilityLabel("\(object.name), \(object.kind.label)")
        view.setAccessibilityRole(.cell)
        updateAppearance()
        let device = session?.descriptor.persistentKey ?? ""
        if object.kind.isMedia, let cached = app.thumbnails.cached(object, device: device) {
            showThumbnail(cached)
            return
        }
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.image = FileIcon.image(for: object)
        guard object.kind.isMedia, let session else { return }
        thumbnailTask = Task { [weak self] in
            let image = await app.thumbnails.thumbnail(for: object, session: session, pixelSize: 220)
            guard let self, !Task.isCancelled, self.object?.id == object.id, let image else { return }
            self.showThumbnail(image)
        }
    }

    private func showThumbnail(_ image: NSImage) {
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.image = image
    }

    override var isSelected: Bool {
        didSet { updateAppearance() }
    }

    private func updateAppearance() {
        let focused = collectionView?.window?.firstResponder === collectionView
        // The system selection: the accent colour when the list is focused, grey when it isn't.
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            slot.layer?.backgroundColor = isSelected
                ? (focused ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25) : NSColor.unemphasizedSelectedContentBackgroundColor).cgColor
                : NSColor.clear.cgColor
            slot.layer?.borderColor = NSColor.selectedContentBackgroundColor.cgColor
        }
        slot.layer?.borderWidth = isSelected && focused ? 2 : 0
        label.textColor = .labelColor
        view.setAccessibilitySelected(isSelected)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateAppearance()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }

    fileprivate func doubleClicked() {
        if let object { onDoubleClick?(object) }
    }
}

final class GridItemView: NSView {
    weak var item: GridItem?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 { item?.doubleClicked() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        item?.isSelected = item?.isSelected ?? false
    }
}
