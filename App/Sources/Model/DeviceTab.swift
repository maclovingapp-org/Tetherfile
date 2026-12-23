import Foundation
import Observation
import TetherfileCore

/// One connected phone or tablet: its state, its session and its browser.
@MainActor
@Observable
final class DeviceTab: Identifiable {
    enum Status: Equatable {
        case connecting
        case ready
        /// Connected, but the phone shows no storage until it is unlocked.
        case locked
        case chargingOnly
        case busy(holders: [String])
        case failed(String)
        /// Unplugged while transfers were running.
        case unplugged
        /// Disconnected safely by the person.
        case ejected

        var label: String {
            switch self {
            case .connecting: "Connecting"
            case .ready: "Connected"
            case .locked: "Locked"
            case .chargingOnly: "Charging only"
            case .busy: "In use elsewhere"
            case .failed: "Can't open"
            case .unplugged: "Disconnected"
            case .ejected: "Safe to unplug"
            }
        }
    }

    nonisolated let id: DeviceID
    var descriptor: DeviceDescriptor
    var status: Status = .connecting
    private(set) var session: DeviceSession?
    private(set) var storages: [StorageInfo] = []
    let browser: BrowserModel
    var interruptedCount = 0
    /// Copies to this phone that stopped part-way last time (shown as a notice).
    var interruptedCopies: [InterruptedCopy] = []

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored var connectTask: Task<Void, Never>?
    @ObservationIgnored var removalTask: Task<Void, Never>?
    @ObservationIgnored private var lockWatch: Task<Void, Never>?

    init(descriptor: DeviceDescriptor, app: AppModel) {
        id = descriptor.id
        self.descriptor = descriptor
        self.app = app
        browser = BrowserModel()
        browser.tab = self
    }

    var name: String { descriptor.displayName }

    /// The ticket's second line: the model when the phone has a personal name.
    var subtitle: String {
        let model = descriptor.model
        if descriptor.friendlyName != nil, !model.isEmpty, model != name { return model }
        return descriptor.manufacturer
    }

    var isTablet: Bool { descriptor.model.localizedCaseInsensitiveContains("tab") || descriptor.model.localizedCaseInsensitiveContains("pad") }

    var totalCapacity: UInt64 { storages.reduce(0) { $0 + $1.capacity } }
    var totalUsed: UInt64 { storages.reduce(0) { $0 + $1.used } }
    var usedFraction: Double { totalCapacity == 0 ? 0 : Double(totalUsed) / Double(totalCapacity) }

    func attach(_ session: DeviceSession) {
        self.session = session
        descriptor = session.descriptor
    }

    func detachSession() {
        session = nil
        lockWatch?.cancel()
        browser.reset()
    }

    func didLoseConnection() {
        lockWatch?.cancel()
        session = nil
        if status != .ejected { status = .unplugged }
        browser.reset()
    }

    /// Reads the storages. None means the phone is locked: Tetherfile looks again every 1.5 s until it
    /// unlocks (only while this page is showing; MTP has no reliable unlock event on every phone).
    func loadStorages() async {
        guard let session else { return }
        do {
            let found = try await session.storages(refresh: true)
            storages = found
            if found.isEmpty {
                status = .locked
                watchForUnlock()
            } else {
                lockWatch?.cancel()
                status = .ready
                browser.start(with: found)
            }
        } catch DeviceError.locked {
            status = .locked
            watchForUnlock()
        } catch {
            if !session.isConnected { status = .unplugged } else { status = .failed((error as? LocalizedError)?.errorDescription ?? "The phone didn't answer.") }
        }
    }

    /// Updates free space after changes, without disturbing the browser.
    func refreshStorages() async {
        guard let session, status == .ready, let found = try? await session.storages(refresh: true), !found.isEmpty else { return }
        storages = found
        browser.storages = found
    }

    private func watchForUnlock() {
        guard lockWatch == nil || lockWatch?.isCancelled == true else { return }
        lockWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, self.status == .locked, let session = self.session else { return }
                if let found = try? await session.storages(refresh: true), !found.isEmpty {
                    self.lockWatch = nil
                    await self.loadStorages()
                    return
                }
            }
        }
    }

    func dismissInterruptedCopy(_ copy: InterruptedCopy) {
        app?.queue.interrupted.remove(copy.id)
        interruptedCopies.removeAll { $0.id == copy.id }
    }

    /// Checks an interrupted copy on the phone and removes it if it is incomplete.
    func cleanUpInterruptedCopy(_ copy: InterruptedCopy) async {
        guard let session else { return }
        do {
            let folder = try await session.resolveFolder(storageID: copy.storageID, path: copy.folderPath)
            let items = try await session.children(of: folder, refresh: true)
            if let file = items.first(where: { $0.name == copy.name }), file.size != copy.expectedSize {
                try await session.delete([file])
                browser.didChange(folder)
            }
            dismissInterruptedCopy(copy)
        } catch {
            app?.alert = AppAlert(title: "Couldn't check the file", message: (error as? LocalizedError)?.errorDescription ?? "The phone didn't answer.")
        }
    }
}
