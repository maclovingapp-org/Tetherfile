import AppKit
import Foundation
import Observation
import os
import TetherfileCore

/// The app's state: connected devices (one tab each), the transfer queue and settings.
@MainActor
@Observable
final class AppModel {
    enum Mode {
        case usb
        /// Debug builds, tests and screenshots: a recorded session, never a real phone.
        case fixture(RecordedSession)
    }

    let transport: any DeviceTransport
    /// Set in fixture mode, for the Debug menu's plug, unplug and lock controls.
    let fixture: FixtureTransport?
    let folders: AppFolders
    let queue: TransferQueue
    let thumbnails: ThumbnailStore
    let settings: AppSettings

    private(set) var tabs: [DeviceTab] = []
    var selectedTabID: DeviceID?
    var showTransfers: Bool {
        didSet { UserDefaults.standard.set(showTransfers, forKey: SettingsKey.transfersOpen) }
    }
    /// The Import Photos sheet, for the device it was opened on.
    var importing: ImportModel?
    var alert: AppAlert?
    /// Phone items copied with Copy, for Paste.
    var clipboard: PhoneClipboard?
    @ObservationIgnored var clipboardChangeCount = -1
    let previews: PreviewFetcher

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceObserver: NSObjectProtocol?
    static let log = Logger(subsystem: "com.macloving.tetherfile", category: "app")

    init(mode: Mode, folders: AppFolders = .standard) {
        self.folders = folders
        settings = AppSettings()
        let interrupted = InterruptedCopies(url: folders.partialFiles)
        let removed = interrupted.removeLeftoverMacPartials()
        if removed > 0 { Self.log.info("Removed \(removed, privacy: .public) partial download(s) left by an earlier crash") }
        switch mode {
        case .usb:
            transport = LibMTPTransport()
            fixture = nil
        case let .fixture(session):
            let store = folders.caches.appendingPathComponent("FixturePhones", isDirectory: true)
            try? FileManager.default.removeItem(at: store)
            let fixture = FixtureTransport(session: session, contentStore: store)
            transport = fixture
            self.fixture = fixture
        }
        thumbnails = ThumbnailStore(folder: folders.thumbnails)
        previews = PreviewFetcher(folder: folders.previews)
        showTransfers = UserDefaults.standard.object(forKey: SettingsKey.transfersOpen) as? Bool ?? true
        let resolver = SessionResolver()
        queue = TransferQueue(interrupted: interrupted) { resolver.resolve?($0) }
        resolver.resolve = { [weak self] id in self?.tab(id)?.session }
        queue.defaultConflictChoice = settings.conflictChoice
    }

    func start() {
        guard eventTask == nil else { return }
        let stream = transport.events()
        eventTask = Task { [weak self] in
            for await event in stream {
                self?.handle(event)
            }
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // An app that may have been holding a phone quit: try the busy ones again.
            Task { @MainActor in self?.retryBusyDevices() }
        }
    }

    func tab(_ id: DeviceID) -> DeviceTab? { tabs.first { $0.id == id } }

    var selectedTab: DeviceTab? {
        if let selectedTabID, let tab = tab(selectedTabID) { return tab }
        return tabs.first
    }

    var currentBrowser: BrowserModel? {
        guard let tab = selectedTab, tab.status == .ready else { return nil }
        return tab.browser
    }

    // MARK: - Device events

    private func handle(_ event: DeviceEvent) {
        switch event {
        case let .attached(descriptor, availability):
            let tab: DeviceTab
            if let existing = self.tab(descriptor.id) {
                tab = existing
                tab.descriptor = descriptor
            } else {
                tab = DeviceTab(descriptor: descriptor, app: self)
                tabs.append(tab)
                if selectedTabID == nil || self.tab(selectedTabID!) == nil { selectedTabID = tab.id }
            }
            tab.removalTask?.cancel()
            if availability == .chargingOnly {
                tab.status = .chargingOnly
            } else {
                connect(tab)
            }
        case let .detached(id):
            guard let tab = tab(id) else { return }
            tab.connectTask?.cancel()
            tab.session?.worker.markDisconnected()
            let interrupted = queue.unfinished(for: id).filter { !$0.state.isFinished }
            queue.deviceDisconnected(id)
            let wasEjected = tab.status == .ejected
            tab.didLoseConnection()
            if wasEjected || interrupted.isEmpty {
                // Phones reconnect briefly when switching USB mode; give it a moment before closing the tab.
                tab.removalTask = Task { [weak self, weak tab] in
                    try? await Task.sleep(for: .seconds(wasEjected ? 0.2 : 2.5))
                    guard !Task.isCancelled, let self, let tab, tab.status == .unplugged || tab.status == .ejected else { return }
                    self.closeTab(tab)
                }
            } else {
                tab.status = .unplugged
                tab.interruptedCount = interrupted.count
            }
        }
    }

    func closeTab(_ tab: DeviceTab) {
        guard tab.session == nil || tab.status != .ready else { return }
        tabs.removeAll { $0.id == tab.id }
        if selectedTabID == tab.id { selectedTabID = tabs.first?.id }
    }

    /// Opens the device. A phone held by another app (often macOS's camera import service, which grabs a
    /// phone the moment it appears) is retried a few times before Tetherfile asks the person for help.
    func connect(_ tab: DeviceTab) {
        tab.connectTask?.cancel()
        tab.status = .connecting
        let id = tab.id
        let transport = self.transport
        tab.connectTask = Task { [weak self, weak tab] in
            let delays: [Double] = [0, 0.6, 1.2, 2.4]
            var lastError: (any Error)?
            for delay in delays {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                if Task.isCancelled { return }
                do {
                    let session = try await DeviceSession.open(id, using: transport)
                    guard let self, let tab, !Task.isCancelled else {
                        await session.close()
                        return
                    }
                    tab.attach(session)
                    await tab.loadStorages()
                    self.offerInterruptedCopies(for: tab)
                    return
                } catch DeviceError.busy {
                    lastError = DeviceError.busy
                    continue
                } catch {
                    lastError = error
                    break
                }
            }
            guard let tab, !Task.isCancelled else { return }
            switch lastError as? DeviceError {
            case .busy: tab.status = .busy(holders: PhoneHolders.running())
            case .noFileTransferMode: tab.status = .chargingOnly
            case .disconnected: tab.status = .unplugged
            default:
                tab.status = .failed((lastError as? LocalizedError)?.errorDescription ?? "Tetherfile couldn't open the phone.")
            }
        }
    }

    private func retryBusyDevices() {
        for tab in tabs {
            if case .busy = tab.status { connect(tab) }
        }
    }

    /// Ends the session so the phone can be unplugged. Unfinished transfers are paused first.
    func eject(_ tab: DeviceTab) {
        for item in queue.unfinished(for: tab.id) { queue.pause(item) }
        Task {
            // Let a running chunk finish so nothing is cut mid-write.
            for _ in 0..<50 where queue.unfinished(for: tab.id).contains(where: { $0.state.isActive }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            await tab.session?.close()
            tab.detachSession()
            tab.status = .ejected
        }
    }

    /// After a reconnect: copies to this phone that stopped while it was unreachable.
    private func offerInterruptedCopies(for tab: DeviceTab) {
        let copies = queue.interrupted.copies(for: tab.descriptor.persistentKey)
        tab.interruptedCopies = copies
    }

    // MARK: - Transfers

    func downloadsFolder() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    }

    func selectNextTab(_ step: Int) {
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex { $0.id == selectedTab?.id } ?? 0
        selectedTabID = tabs[(index + step + tabs.count) % tabs.count].id
    }
}

/// What the person sees when something needs their attention.
struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// Apps known to hold Android phones over USB, found among the running apps (no permission needed).
enum PhoneHolders {
    private static let bundleIDs: [String: String] = [
        "com.apple.Image_Capture": "Image Capture",
        "com.apple.Photos": "Photos",
        "com.apple.Preview": "Preview",
        "com.google.android.mtpviewer": "Android File Transfer",
        "com.google.android.mtpagent": "Android File Transfer Agent",
    ]
    private static let names = ["Android File Transfer", "OpenMTP", "MacDroid", "Smart Switch", "HandShaker", "Dr.Fone", "SyncMate"]

    static func running() -> [String] {
        var found: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier, let name = bundleIDs[id] {
                found.append(name)
            } else if let name = app.localizedName, names.contains(where: { name.localizedCaseInsensitiveContains($0) }) {
                found.append(name)
            }
        }
        return Array(Set(found)).sorted()
    }
}

/// Lets the transfer queue find a phone's current session (set once the model exists).
@MainActor
final class SessionResolver {
    var resolve: ((DeviceID) -> DeviceSession?)?
}
