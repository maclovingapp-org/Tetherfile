#if DEBUG
import AppKit
import MaclovingOnboarding
import SwiftUI
import TetherfileCore

/// Development builds only: control the fixture phones (plug, unplug, lock, pull the cable), and record a
/// real phone's tree as a fixture.
struct DebugCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandMenu("Debug") {
            if let fixture = model.fixture {
                ForEach(fixture.deviceIDs, id: \.self) { id in
                    let name = fixture.descriptor(id)?.displayName ?? id.raw
                    Menu(name) {
                        Button(fixture.isPresent(id) ? "Unplug" : "Plug In") {
                            if fixture.isPresent(id) { fixture.unplug(id) } else { fixture.plug(id) }
                        }
                        Button("Lock") { fixture.lock(id); fixture.unplug(id); fixture.plug(id) }
                        Button("Unlock") { fixture.unlock(id) }
                        Button("Set to Charging Only") { fixture.setChargingOnly(id) }
                        Button("Choose File Transfer") { fixture.chooseFileTransfer(id) }
                        Button("Held by Another App (3 tries)") { fixture.holdByAnotherApp(id, attempts: 3); fixture.unplug(id); fixture.plug(id) }
                        Button("Pull Cable After 200 MB") { fixture.pullCable(id, afterBytes: 200_000_000) }
                    }
                }
            } else {
                Text("Not in fixture mode (launch with -fixture Sample)")
            }
            Divider()
            Button("Record Session from Current Phone…") { recordSession() }
                .disabled(model.selectedTab?.session == nil || model.fixture != nil)
        }
    }

    private func recordSession() {
        guard let session = model.selectedTab?.session else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Recorded \(session.descriptor.displayName).json"
        panel.message = "Saves file and folder names, sizes and dates (never contents) for development."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await SessionRecorder.record(session).write(to: url)
            } catch {
                model.alert = AppAlert(title: "Couldn't record", message: error.localizedDescription)
            }
        }
    }
}

/// Launch arguments for automated checks in the running app, without touching the mouse or keyboard:
///   -snapshot <dir>              renders every main surface offscreen, light and dark, two sizes
///   -journeys <file>             runs the acceptance journeys against the fixture and writes a report
///   -onboarding-snapshots <dir>  renders the onboarding pages (activates the app: run under the screen lock)
@MainActor
enum DebugAutomation {
    static func runIfRequested(model: AppModel, delegate: AppDelegate) {
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        if let directory = value("-onboarding-snapshots") {
            let url = URL(fileURLWithPath: directory, isDirectory: true)
            let written = (try? MaclovingOnboarding.writeSnapshots(style: Onboarding.style, to: url) { Onboarding.pages() }) ?? []
            print("Wrote \(written.count) onboarding snapshots")
            NSApp.terminate(nil)
        }
        if let directory = value("-snapshot") {
            Task {
                await Snapshots(model: model, folder: URL(fileURLWithPath: directory, isDirectory: true)).run()
                NSApp.terminate(nil)
            }
        }
        if let report = value("-journeys") {
            Task {
                let text = await Journeys(model: model).run()
                try? text.write(toFile: report, atomically: true, encoding: .utf8)
                print(text)
                NSApp.terminate(nil)
            }
        }
    }
}

extension DebugAutomation {
    /// `-launch-report <file>`: writes the time from process start to the main window's first appearance.
    static func windowAppeared() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-launch-report"), index + 1 < arguments.count else { return }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        let elapsed = Date().timeIntervalSince1970 - started
        try? String(format: "%.3f", elapsed).write(toFile: arguments[index + 1], atomically: true, encoding: .utf8)
    }
}

/// Waits for a condition on the main actor, up to a time limit.
@MainActor
func until(_ seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return true
}

/// Renders surfaces into PNGs offscreen (no window is shown, focus is never taken).
@MainActor
struct Snapshots {
    let model: AppModel
    let folder: URL

    func render(_ name: String, size: CGSize, settle: Double = 0.6, @ViewBuilder _ content: () -> some View) async {
        for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: content().environment(model))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.isReleasedWhenClosed = false
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .seconds(settle))
            host.layoutSubtreeIfNeeded()
            host.display()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(label).png"))
            }
            window.contentView = nil
            window.close()
        }
    }

    func run() async {
        guard let fixture = model.fixture else { return }
        let phone = DeviceID("fixture-phone-a"), tablet = DeviceID("fixture-tablet-b"), old = DeviceID("fixture-phone-c")
        let normal = CGSize(width: 1180, height: 760), small = CGSize(width: Metrics.minWindow.width, height: Metrics.minWindow.height)

        // Nothing plugged in.
        fixture.unplug(phone)
        _ = await until { model.tabs.isEmpty }
        await render("01-no-phone", size: normal) { MainWindow() }

        // A phone, browsing the camera roll of 5,000 photos.
        fixture.plug(phone)
        _ = await until { model.tab(phone)?.status == .ready }
        guard let tab = model.tab(phone) else { return }
        _ = await until { !tab.browser.places.isEmpty }
        if let camera = tab.browser.places.first(where: { $0.name == "Camera" }) { tab.browser.go(to: camera.location) }
        _ = await until(30) { tab.browser.loadState == .loaded }
        tab.browser.sortKey = .date
        tab.browser.ascending = false
        tab.browser.selection = Set(tab.browser.rows.prefix(3).map(\.id))
        model.showTransfers = false
        await render("02-browse-list", size: normal, settle: 2.5) { MainWindow() }
        await render("03-browse-list-small", size: small, settle: 1.5) { MainWindow() }
        model.settings.viewMode = .icons
        await render("04-browse-icons", size: normal, settle: 2.5) { MainWindow() }
        model.settings.viewMode = .list

        // Transfers running, one asking about a name clash.
        let scratch = model.folders.caches.appendingPathComponent("SnapshotDownloads", isDirectory: true)
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        tab.browser.go(to: Location(storageID: 0x0001_0001, trail: []))
        _ = await until { tab.browser.loadState == .loaded }
        if let session = tab.session {
            let movies = try? await session.resolveFolder(storageID: 0x0001_0001, path: ["Movies"])
            let downloads = try? await session.resolveFolder(storageID: 0x0001_0001, path: ["Download"])
            if let movies, let items = try? await session.children(of: movies) {
                model.queue.download(items, from: session, folderPath: ["Movies"], to: .folder(scratch))
            }
            if let downloads, let items = try? await session.children(of: downloads), let note = items.first(where: { $0.name == "Packing list.txt" }) {
                try? Data("old".utf8).write(to: scratch.appendingPathComponent(note.name))
                model.queue.defaultConflictChoice = .ask
                model.queue.download([note], from: session, folderPath: ["Download"], to: .folder(scratch))
            }
            let documents = try? await session.resolveFolder(storageID: 0x0001_0001, path: ["Documents"])
            if let documents, let items = try? await session.children(of: documents), let archive = items.first(where: { $0.name == "Notes archive" }) {
                model.queue.download([archive], from: session, folderPath: ["Documents"], to: .folder(scratch))
            }
        }
        model.showTransfers = true
        try? await Task.sleep(for: .seconds(2.5))
        if let first = model.queue.items.first { model.queue.pause(first) }
        await render("05-transfers", size: normal, settle: 1.5) { MainWindow() }
        await render("06-transfers-small", size: small, settle: 1) { MainWindow() }
        for item in model.queue.items { model.queue.cancel(item) }
        _ = await until { model.queue.items.allSatisfy { $0.state.isFinished } }
        model.queue.clearFinished()
        model.queue.defaultConflictChoice = model.settings.conflictChoice

        // Import Photos.
        let importing = ImportModel(tab: tab, folders: model.folders)
        await importing.scan()
        await render("07-import", size: CGSize(width: 820, height: 580), settle: 3) { ImportSheet(importing: importing) }

        // Settings.
        await render("08-settings", size: Metrics.settingsSize) { SettingsView() }

        // The tablet, with an SD card.
        fixture.plug(tablet)
        _ = await until { model.tab(tablet)?.status == .ready }
        model.selectedTabID = tablet
        if let tabletTab = model.tab(tablet), let sd = tabletTab.browser.storages.first(where: { $0.kind == .removable }) {
            tabletTab.browser.open(storage: sd)
            _ = await until { tabletTab.browser.loadState == .loaded }
        }
        await render("09-tablet-sd-card", size: normal, settle: 1.5) { MainWindow() }

        // States that need the person.
        fixture.plug(old)
        _ = await until { model.tab(old)?.status == .chargingOnly }
        model.selectedTabID = old
        await render("10-charging-only", size: normal) { MainWindow() }
        fixture.unplug(tablet)
        fixture.holdByAnotherApp(tablet, attempts: -1)
        fixture.plug(tablet)
        _ = await until(15) { if case .busy = model.tab(tablet)?.status { true } else { false } }
        model.selectedTabID = tablet
        await render("11-busy", size: normal) { MainWindow() }
        fixture.release(tablet)
        fixture.unplug(phone)
        fixture.lock(phone)
        _ = await until { model.tab(phone) == nil }
        fixture.plug(phone)
        _ = await until { model.tab(phone)?.status == .locked }
        model.selectedTabID = phone
        await render("12-locked", size: normal) { MainWindow() }
        fixture.unlock(phone)
        _ = await until { model.tab(phone)?.status == .ready }
        try? FileManager.default.removeItem(at: scratch)
    }
}

/// The build prompt's acceptance journeys, run in the app against the fixture. Writes a plain report.
@MainActor
struct Journeys {
    let model: AppModel

    /// Stops anything a failed step left running, so the next journey starts clean.
    private func settle() async {
        for item in model.queue.items where !item.state.isFinished { model.queue.cancel(item) }
        _ = await until(30) { model.queue.items.allSatisfy { $0.state.isFinished } }
        model.queue.clearFinished()
    }

    func run() async -> String {
        var lines: [String] = ["Tetherfile acceptance journeys (fixture), \(Date().formatted())"]
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": \(detail)")")
            AppModel.log.notice("journey \(name, privacy: .public): \(ok ? "PASS" : "FAIL", privacy: .public)")
        }
        guard let fixture = model.fixture else { return "Not in fixture mode." }
        let phone = DeviceID("fixture-phone-a"), tablet = DeviceID("fixture-tablet-b")
        let scratch = model.folders.caches.appendingPathComponent("Journeys", isDirectory: true)
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        model.queue.defaultConflictChoice = .ask

        // 1. Connect, unlock prompt, browse both storages.
        fixture.unplug(phone)
        _ = await until { model.tab(phone) == nil }
        fixture.lock(phone)
        let plugged = Date()
        fixture.plug(phone)
        let appeared = await until(2) { model.tab(phone) != nil }
        check("1a phone appears within 2 s", appeared, String(format: "%.2f s", Date().timeIntervalSince(plugged)))
        check("1b locked phone shows the unlock page", await until { model.tab(phone)?.status == .locked })
        fixture.unlock(phone)
        check("1c unlocking opens it", await until(5) { model.tab(phone)?.status == .ready })
        fixture.plug(tablet)
        let tabletReady = await until { model.tab(tablet)?.status == .ready }
        let storages = model.tab(tablet)?.browser.storages.map(\.displayName) ?? []
        check("1d tablet with internal storage and SD card", tabletReady && storages == ["Internal storage", "SD card"], storages.joined(separator: ", "))
        if let browser = model.tab(tablet)?.browser, let sd = browser.storages.last {
            browser.open(storage: sd)
            check("1e SD card lists", await until { browser.loadState == .loaded && !browser.rows.isEmpty }, ByteFormat.count(browser.rows.count, "item"))
        }

        // Large folder listing.
        if let browser = model.tab(phone)?.browser, let camera = browser.places.first(where: { $0.name == "Camera" }) ?? nil {
            let start = Date()
            browser.go(to: camera.location)
            let listed = await until(30) { browser.loadState == .loaded && browser.rows.count == 5000 }
            check("5,000-photo folder lists", listed, String(format: "%.2f s", Date().timeIntervalSince(start)))
        }

        guard let session = model.tab(phone)?.session else { return lines.joined(separator: "\n") }

        // 3. A tree of 3,000 files each way, one cancelled halfway, conflicts resolved.
        if let documents = try? await session.resolveFolder(storageID: 0x0001_0001, path: ["Documents"]),
           let archive = try? await session.children(of: documents).first(where: { $0.name == "Notes archive" }) {
            let down = model.queue.download([archive], from: session, folderPath: ["Documents"], to: .folder(scratch))[0]
            _ = await until(120) { down.doneFiles >= 1500 || down.state.isFinished }
            model.queue.cancel(down)
            _ = await until { down.state.isFinished }
            check("3a cancel halfway", down.state == .cancelled, down.summary ?? "")
            model.queue.retry(down)
            _ = await until(300) { down.state.isFinished }
            check("3b retry finishes the rest", down.state == .done && down.doneFiles == 3000, "\(down.doneFiles) files")
            let again = model.queue.download([archive], from: session, folderPath: ["Documents"], to: .folder(scratch))[0]
            _ = await until(60) { again.state == .needsDecision || again.state.isFinished }
            check("3c clash asks", again.state == .needsDecision, again.conflict?.name ?? "")
            model.queue.resolve(again, with: .keepBoth, applyToAll: true)
            _ = await until(300) { again.state.isFinished }
            check("3d keep both for all", again.state == .done && again.doneFiles == 3000)
            if let browser = model.tab(phone)?.browser {
                browser.go(to: Location(storageID: 0x0001_0001, trail: []))
                _ = await until { browser.loadState == .loaded }
                model.upload([scratch.appendingPathComponent("Notes archive")], in: browser)
                let up = model.queue.items.last!
                let started = Date()
                _ = await until(600) { up.state.isFinished || up.state == .needsDecision }
                check("3e 6,000 small files to the phone", up.state == .done && up.doneFiles == 6000,
                      "\(up.doneFiles) files in \(Int(Date().timeIntervalSince(started))) s")
            }
        }

        await settle()

        // 4. Import twice: the second run finds only the new ones.
        let library = scratch.appendingPathComponent("Pictures", isDirectory: true)
        if let tab = model.tab(phone) {
            let first = ImportModel(tab: tab, folders: model.folders)
            try? first.ledger.forgetAll()
            await first.scan()
            first.enabledFolders = Set(first.folders.filter { $0.name == "Screenshots" }.map(\.folder))
            let count = first.visible.count
            first.start(queue: model.queue, destination: library, layout: .yearAndDay)
            let item = model.queue.items.last!
            _ = await until(120) { item.state.isFinished }
            check("4a first import", item.state == .done && item.doneFiles == count, "\(item.doneFiles) of \(count)")
            let shot = scratch.appendingPathComponent("Screenshot_20261113_120000.png")
            try? Data(repeating: 7, count: 2048).write(to: shot)
            if let screenshots = first.folders.first(where: { $0.name == "Screenshots" }) {
                model.queue.upload([shot], to: screenshots.folder, folderPath: screenshots.path, storageName: "Internal storage", session: session)
                let up = model.queue.items.last!
                _ = await until { up.state.isFinished }
            }
            let second = ImportModel(tab: tab, folders: model.folders)
            await second.scan()
            second.enabledFolders = Set(second.folders.filter { $0.name == "Screenshots" }.map(\.folder))
            check("4b second import finds only the new one", second.visible.map(\.object.name) == ["Screenshot_20261113_120000.png"], second.visible.map(\.object.name).joined(separator: ", "))
        }

        await settle()

        // 5. Pull the cable mid-copy; plug in again; the state is truthful.
        if let movies = try? await session.resolveFolder(storageID: 0x0001_0001, path: ["Movies"]),
           let toast = try? await session.children(of: movies).first(where: { $0.name == "Birthday toast.mp4" }) {
            fixture.pullCable(phone, afterBytes: 150_000_000)
            let item = model.queue.download([toast], from: session, folderPath: ["Movies"], to: .folder(scratch))[0]
            _ = await until(60) { item.state.isFinished }
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: scratch.path))?.filter { $0.contains("Birthday") } ?? []
            check("5a cable pulled: copy stopped, nothing partial kept", item.state == .failed("The phone was disconnected.") && leftovers.isEmpty, leftovers.joined(separator: ", "))
            check("5b tab says disconnected", model.tab(phone)?.status == .unplugged)
            fixture.plug(phone)
            _ = await until { model.tab(phone)?.status == .ready }
            model.queue.retry(item)
            _ = await until(120) { item.state.isFinished }
            let size = (try? FileManager.default.attributesOfItem(atPath: scratch.appendingPathComponent(toast.name).path)[.size] as? NSNumber)?.uint64Value
            check("5c after plugging in again, retry completes", item.state == .done && size == toast.size)
        }
        check("5d two devices at once", model.tabs.filter { $0.status == .ready }.count == 2)
        await settle()

        // Device states and everyday actions.
        let old = DeviceID("fixture-phone-c")
        fixture.plug(old)
        check("6a charging-only page", await until { model.tab(old)?.status == .chargingOnly })
        fixture.chooseFileTransfer(old)
        check("6b choosing File transfer connects", await until(10) { model.tab(old)?.status == .ready })
        fixture.unplug(old)
        check("6c unplugged with nothing running: tab closes", await until(10) { model.tab(old) == nil })
        fixture.unplug(tablet)
        _ = await until { model.tab(tablet) == nil }
        fixture.holdByAnotherApp(tablet, attempts: 2)
        fixture.plug(tablet)
        check("6d held twice by another app: retried automatically", await until(15) { model.tab(tablet)?.status == .ready })
        fixture.unplug(tablet)
        _ = await until { model.tab(tablet) == nil }
        fixture.holdByAnotherApp(tablet, attempts: -1)
        fixture.plug(tablet)
        check("6e held by another app: explained", await until(15) { if case .busy = model.tab(tablet)?.status { true } else { false } })
        fixture.release(tablet)
        if let busy = model.tab(tablet) { model.connect(busy) }
        check("6f Try Again after release", await until(10) { model.tab(tablet)?.status == .ready })
        if let tab = model.tab(phone) {
            let browser = tab.browser
            browser.go(to: Location(storageID: 0x0001_0001, trail: []))
            _ = await until { browser.loadState == .loaded }
            // Grouped per run-loop pass, as the window's undo manager is.
            let undo = UndoManager()
            AppModel.log.notice("journey step: new folder")
            let made = await browser.newFolder(undoManager: undo)
            check("6g New Folder", await until { browser.rows.contains { $0.id == made?.id } })
            if let made {
                AppModel.log.notice("journey step: rename")
                await browser.rename(made, to: "Trip photos", undoManager: undo)
                check("6h Rename", await until { browser.rows.contains { $0.name == "Trip photos" } })
                try? await Task.sleep(for: .milliseconds(200))
                AppModel.log.notice("journey step: undo (can undo: \(undo.canUndo, privacy: .public))")
                if undo.canUndo { undo.undo() }
                check("6i Undo Rename", await until { browser.rows.contains { $0.name == "New Folder" } && !browser.rows.contains { $0.name == "Trip photos" } })
                if let renamedBack = browser.rows.first(where: { $0.name == "New Folder" }) {
                    AppModel.log.notice("journey step: delete")
                    await browser.delete([renamedBack])
                    check("6j Delete", await until { !browser.rows.contains { $0.name == "New Folder" } })
                }
            }
            let searchStart = Date()
            browser.searchText = "Packing"
            let firstHit = await until(60) { browser.searchResults?.contains { $0.object.name == "Packing list.txt" } == true }
            let firstHitTime = Date().timeIntervalSince(searchStart)
            let finished = await until(120) { !browser.isSearching }
            check("6k search through the whole phone", firstHit && finished,
                  String(format: "first match after %.1f s, whole phone searched after %.1f s", firstHitTime, Date().timeIntervalSince(searchStart)))
            browser.searchText = ""
            model.eject(tab)
            check("6l Disconnect: safe to unplug", await until(10) { tab.status == .ejected && tab.session == nil })
            fixture.unplug(phone)
            check("6m unplugged after Disconnect: tab closes", await until(10) { model.tab(phone) == nil })
        }
        try? FileManager.default.removeItem(at: scratch)
        model.queue.defaultConflictChoice = model.settings.conflictChoice
        return lines.joined(separator: "\n")
    }
}
#endif
