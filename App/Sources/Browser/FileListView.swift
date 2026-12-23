import AppKit
import SwiftUI
import TetherfileCore

/// The folder as a list (NSTableView): fast with thousands of rows, type-to-select, sortable columns,
/// file-promise drags to Finder and drops from Finder.
struct FileListView: NSViewRepresentable {
    let app: AppModel
    let browser: BrowserModel

    func makeCoordinator() -> FileListCoordinator {
        FileListCoordinator(app: app, browser: browser)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        // Reading these here makes SwiftUI call back when they change.
        let rows = browser.rows
        let selection = browser.selection
        let searching = browser.searchResults != nil
        let rename = browser.renameRequest
        let sort = (browser.sortKey, browser.ascending)
        let textSize = app.settings.textSize
        context.coordinator.update(rows: rows, selection: selection, searching: searching, renameRequest: rename, sort: sort, textSize: textSize)
    }
}

@MainActor
final class FileListCoordinator: BrowserActionTarget, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    private var tableView: FileTableView!
    private var rows: [ObjectInfo] = []
    private var applyingSelection = false
    private var lastRenameRequest = 0
    private var lastTextSize = -1
    private var searching = false
    private let promises: PromiseWriter
    private var editing: ObjectInfo?

    override init(app: AppModel, browser: BrowserModel) {
        promises = PromiseWriter(app: app)
        super.init(app: app, browser: browser)
    }

    func makeView() -> NSScrollView {
        let table = FileTableView()
        table.coordinator = self
        undoSource = table
        table.dataSource = self
        table.delegate = self
        table.style = .inset
        table.backgroundColor = .controlBackgroundColor
        table.gridStyleMask = []
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = true
        table.allowsTypeSelect = true
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.setAccessibilityLabel("Files")
        table.registerForDraggedTypes([.fileURL, .tetherfileObject])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        // The name column takes whatever the others leave, so Size and Kind stay visible at the smallest window.
        for (id, title, width, min) in [("name", "Name", 190.0, 120.0), ("where", "Where", 180.0, 100.0), ("date", "Date Modified", 196.0, 150.0),
                                        ("size", "Size", 78.0, 60.0), ("kind", "Kind", 86.0, 64.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = min
            if id != "where" {
                column.sortDescriptorPrototype = NSSortDescriptor(key: id == "date" ? "date" : id, ascending: id == "name" || id == "kind")
            }
            column.headerCell.alignment = id == "size" ? .right : .left
            table.addTableColumn(column)
        }
        table.tableColumns[1].isHidden = true

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        // Columns that don't fit (a narrow window, the transfers panel open) stay reachable by scrolling sideways.
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        tableView = table
        applyRowHeight()
        return scroll
    }

    func update(rows newRows: [ObjectInfo], selection: Set<ObjectID>, searching: Bool, renameRequest: Int, sort: (SortKey, Bool), textSize: Int) {
        if textSize != lastTextSize {
            lastTextSize = textSize
            applyRowHeight()
            tableView.reloadData()
        }
        if searching != self.searching {
            self.searching = searching
            tableView.tableColumns[1].isHidden = !searching
        }
        if newRows != rows {
            rows = newRows
            tableView.reloadData()
        }
        let descriptor = NSSortDescriptor(key: sort.0.rawValue, ascending: sort.1)
        if tableView.sortDescriptors.first != descriptor {
            applyingSelection = true
            tableView.sortDescriptors = [descriptor]
            applyingSelection = false
        }
        let indexes = IndexSet(rows.indices.filter { selection.contains(rows[$0].id) })
        if indexes != tableView.selectedRowIndexes {
            applyingSelection = true
            tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            if let first = indexes.first { tableView.scrollRowToVisible(first) }
            applyingSelection = false
        }
        if renameRequest != lastRenameRequest {
            lastRenameRequest = renameRequest
            beginRename()
        }
    }

    private func applyRowHeight() {
        tableView.rowHeight = (Metrics.rowHeight * Typeface.scale).rounded()
    }

    // MARK: Data

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn?.identifier.rawValue, row < rows.count else { return nil }
        let object = rows[row]
        if column == "name" {
            let cell = (tableView.makeView(withIdentifier: NameCell.identifier, owner: nil) as? NameCell) ?? NameCell()
            cell.configure(object, app: app, session: browser.session)
            cell.textField?.delegate = self
            return cell
        }
        let cell = (tableView.makeView(withIdentifier: TextCell.identifier, owner: nil) as? TextCell) ?? TextCell()
        switch column {
        case "where":
            let entry = browser.searchEntry(for: object.id)
            let path = entry.map { (browser.location?.names ?? []) + $0.relativeDirectory } ?? []
            cell.configure(path.isEmpty ? (browser.currentStorage?.displayName ?? "") : path.joined(separator: " › "), alignment: .left)
        case "date":
            cell.configure(object.modified?.formatted(date: .abbreviated, time: .shortened) ?? "–", alignment: .left)
        case "size":
            cell.configure(object.isFolder ? "–" : ByteFormat.size(object.size), alignment: .right, tabular: true)
        default:
            cell.configure(object.kind.label, alignment: .left)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == "name" && row < rows.count ? rows[row].name : nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection else { return }
        browser.selection = Set(tableView.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil })
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !applyingSelection, let descriptor = tableView.sortDescriptors.first, let key = descriptor.key.flatMap(SortKey.init(rawValue:)) else { return }
        if browser.sortKey != key { browser.sortKey = key }
        if browser.ascending != descriptor.ascending { browser.ascending = descriptor.ascending }
    }

    @objc func doubleClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count else { return }
        let object = rows[row]
        if object.isFolder { browser.open(object) } else { app.quickLookSelection() }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        let clicked = tableView.clickedRow
        if clicked >= 0, clicked < rows.count, !tableView.selectedRowIndexes.contains(clicked) {
            tableView.selectRowIndexes([clicked], byExtendingSelection: false)
        } else if clicked < 0 {
            tableView.deselectAll(nil)
        }
        BrowserMenu.build(menu, app: app, browser: browser, target: self)
    }

    // MARK: Rename

    private func beginRename() {
        guard browser.searchResults == nil, tableView.selectedRowIndexes.count == 1, let row = tableView.selectedRowIndexes.first,
              let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCell, let field = cell.textField else { return }
        editing = rows[row]
        tableView.scrollRowToVisible(row)
        field.isEditable = true
        field.isSelectable = true
        tableView.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let name = field.stringValue as NSString
            let ext = name.pathExtension
            let length = editing?.isFolder == false && !ext.isEmpty ? name.length - ext.count - 1 : name.length
            editor.selectedRange = NSRange(location: 0, length: max(0, length))
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let object = editing else { return }
        field.isEditable = false
        field.isSelectable = false
        editing = nil
        let movement = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
        let newName = field.stringValue
        tableView.window?.makeFirstResponder(tableView)
        if movement == .cancel || newName == object.name {
            field.stringValue = object.name
            return
        }
        Task { await browser.rename(object, to: newName, undoManager: tableView.undoManager) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)), let object = editing {
            (control as? NSTextField)?.stringValue = object.name
            control.window?.makeFirstResponder(tableView)
            return true
        }
        return false
    }

    // MARK: Drag out (file promises)

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard row < rows.count, let tab = browser.tab, let location = browser.location, browser.session != nil else { return nil }
        let object = rows[row]
        let path = browser.searchEntry(for: object.id).map { location.names + $0.relativeDirectory } ?? location.names
        return PhoneFilePromise(info: PromiseInfo(deviceID: tab.id, object: object, folderPath: path), delegate: promises)
    }

    // MARK: Drop in

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        if info.draggingSource as? NSTableView === tableView { return [] }
        guard BrowserDrop.canAccept(info, browser: browser) else { return [] }
        if operation == .on, row < rows.count, rows[row].isFolder { return .copy }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let folder = row >= 0 && row < rows.count && rows[row].isFolder ? rows[row] : nil
        return BrowserDrop.accept(info.draggingPasteboard, onto: folder, app: app, browser: browser)
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36 where flags.isEmpty, 76 where flags.isEmpty: // Return, Enter
            rename()
            return true
        case 49 where flags.isEmpty: // Space
            quickLook()
            return true
        case 125 where flags == [.command, .numericPad, .function] || flags == .command:
            openSelection()
            return true
        case 126 where flags == [.command, .numericPad, .function] || flags == .command:
            browser.goUp()
            return true
        default:
            return false
        }
    }
}

/// The table, with Tetherfile's keys and Quick Look's Space.
final class FileTableView: NSTableView {
    weak var coordinator: FileListCoordinator?

    override func keyDown(with event: NSEvent) {
        if coordinator?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }
}

// MARK: - Rows and cells

final class NameCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("NameCell")
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var thumbnailTask: Task<Void, Never>?
    private var object: ObjectInfo?

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 2
        icon.layer?.masksToBounds = true
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        label.isEditable = false
        label.isSelectable = false
        label.focusRingType = .exterior
        label.drawsBackground = false
        imageView = icon
        textField = label
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @MainActor
    func configure(_ object: ObjectInfo, app: AppModel, session: DeviceSession?) {
        thumbnailTask?.cancel()
        self.object = object
        label.stringValue = object.name
        label.font = Typeface.listFont()
        label.textColor = .labelColor
        label.isEditable = false
        updateColors()
        let device = session?.descriptor.persistentKey ?? ""
        if object.kind.isMedia, let cached = app.thumbnails.cached(object, device: device) {
            icon.image = cached
            return
        }
        icon.image = FileIcon.image(for: object)
        guard object.kind.isMedia, let session else { return }
        thumbnailTask = Task { [weak self] in
            let image = await app.thumbnails.thumbnail(for: object, session: session, pixelSize: 64)
            guard let self, !Task.isCancelled, self.object?.id == object.id, let image else { return }
            self.icon.image = image
        }
    }

    private func updateColors() {
        setAccessibilityLabel(object.map { "\($0.name), \($0.kind.label)" })
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }
}

final class TextCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TextCell")
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        textField = label
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @MainActor
    func configure(_ text: String, alignment: NSTextAlignment, tabular: Bool = false) {
        label.stringValue = text
        label.alignment = alignment
        label.font = Typeface.listFont(tabular: tabular)
        label.textColor = .secondaryLabelColor
    }
}
