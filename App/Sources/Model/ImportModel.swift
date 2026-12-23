import Foundation
import Observation
import TetherfileCore

/// The Import Photos sheet: finds the camera folders, shows what's new since the last import, and queues the copy.
@MainActor
@Observable
final class ImportModel: Identifiable {
    enum Phase: Equatable {
        case scanning
        case ready
        case failed(String)
    }

    let id = UUID()
    let tab: DeviceTab
    let ledger: ImportLedger
    private(set) var phase: Phase = .scanning
    private(set) var folders: [CameraFolder] = []
    var enabledFolders: Set<FolderRef> = []
    private(set) var candidates: [ImportCandidate] = []
    /// Show everything, not only what's new.
    var includeImported = false

    init(tab: DeviceTab, folders: AppFolders) {
        self.tab = tab
        ledger = ImportLedger(folders: folders, deviceKey: tab.descriptor.persistentKey)
    }

    var lastImport: Date? { ledger.lastImport }

    var historyProblem: String? {
        switch ledger.problem {
        case .newerFormat?: "This phone's import history was saved by a newer Tetherfile, so everything shows as new and the history is left as it is."
        case .damaged?: "This phone's import history was damaged, so it was set aside and everything shows as new."
        case nil: nil
        }
    }

    var visible: [ImportCandidate] {
        candidates.filter { enabledFolders.contains(folderRef(of: $0)) && (includeImported || $0.isNew) }
    }

    private func folderRef(of candidate: ImportCandidate) -> FolderRef {
        FolderRef(storageID: candidate.object.storageID, folderID: candidate.object.parentID == 0 ? .storageRoot : candidate.object.parentID)
    }

    func count(in folder: CameraFolder, newOnly: Bool) -> Int {
        candidates.filter { folderRef(of: $0) == folder.folder && (!newOnly || $0.isNew) }.count
    }

    var visibleBytes: UInt64 { visible.reduce(0) { $0 + $1.object.size } }

    func scan() async {
        guard let session = tab.session else {
            phase = .failed("The phone isn't connected.")
            return
        }
        phase = .scanning
        do {
            folders = try await PhotoScanner.cameraFolders(in: session)
            candidates = try await PhotoScanner.candidates(in: folders, session: session, ledger: ledger, refresh: true)
            // Folders with photos in them are on; DCIM itself only when it holds files directly.
            enabledFolders = Set(folders.filter { count(in: $0, newOnly: false) > 0 }.map(\.folder))
            phase = .ready
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? "The phone didn't answer.")
        }
    }

    /// Queues the import. Returns false when there's nothing to copy.
    @discardableResult
    func start(queue: TransferQueue, destination: URL, layout: ImportLayout) -> Bool {
        guard let session = tab.session, !visible.isEmpty else { return false }
        queue.importPhotos(visible.map { ($0.object, $0.folderPath) }, from: session, to: destination, layout: layout, ledger: ledger)
        return true
    }

    func forgetHistory() {
        try? ledger.forgetAll()
        candidates = candidates.map { var c = $0; c.isNew = true; return c }
    }
}
