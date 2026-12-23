import Foundation
import Testing
@testable import TetherfileCore

/// The acceptance journeys from the build prompt, run against the recorded-session fixture.
@MainActor
@Suite(.serialized) struct TransferTests {
    final class Rig {
        let scratch: Scratch
        let transport: FixtureTransport
        var sessions: [DeviceID: DeviceSession] = [:]
        let queue: TransferQueue
        let mac: URL

        @MainActor init(adjust: (inout RecordedSession) -> Void = { _ in }) throws {
            scratch = try Scratch()
            transport = try sampleTransport(scratch, adjust: adjust)
            mac = try scratch.folder("Mac")
            let interrupted = InterruptedCopies(url: scratch.url.appendingPathComponent("interrupted.json"))
            let box = SessionBox()
            queue = TransferQueue(interrupted: interrupted) { box.sessions[$0] }
            self.box = box
        }

        let box: SessionBox

        @MainActor func open(_ id: DeviceID) async throws -> DeviceSession {
            let session = try await DeviceSession.open(id, using: transport)
            box.sessions[id] = session
            return session
        }

        deinit { scratch.cleanup() }
    }

    @MainActor final class SessionBox { var sessions: [DeviceID: DeviceSession] = [:] }

    @Test func singleFileArrivesWholeAndDated() async throws {
        let rig = try Rig()
        let phone = try await rig.open(phoneA)
        let downloads = try await folderRef(["Download"], phone)
        let pdf = try await child("Kitchen plan v3.pdf", in: downloads, phone)
        let item = try #require(rig.queue.download([pdf], from: phone, folderPath: ["Download"], to: .folder(rig.mac)).first)
        try await waitUntilFinished(item)
        #expect(item.state == .done)
        let url = rig.mac.appendingPathComponent("Kitchen plan v3.pdf")
        let data = try Data(contentsOf: url)
        #expect(UInt64(data.count) == pdf.size)
        let expected = try await phone.worker.perform { try $0.read(pdf.id, offset: 0, length: UInt32(pdf.size)) }
        #expect(data == expected)
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(modified == pdf.modified)
        #expect(partFiles(under: rig.mac).isEmpty)
    }

    /// Journey 3: a tree of 3,000 small files each way, one cancelled halfway, then conflicts resolved.
    @Test func threeThousandFilesEachWayWithCancelAndConflicts() async throws {
        let rig = try Rig()
        let phone = try await rig.open(phoneA)
        let documents = try await folderRef(["Documents"], phone)
        let archive = try await child("Notes archive", in: documents, phone)

        // Phone → Mac, cancelled part-way.
        let first = try #require(rig.queue.download([archive], from: phone, folderPath: ["Documents"], to: .folder(rig.mac)).first)
        try await waitFor({ first.doneFiles >= 1200 })
        rig.queue.cancel(first)
        try await waitUntilFinished(first)
        #expect(first.state == .cancelled)
        #expect(first.summary?.hasPrefix("Cancelled after") == true)
        #expect(partFiles(under: rig.mac).isEmpty)

        // Retry: picks up where it stopped and finishes.
        rig.queue.retry(first)
        try await waitUntilFinished(first)
        #expect(first.state == .done)
        #expect(first.totalFiles == 3000)
        let copied = FileManager.default.enumerator(at: rig.mac.appendingPathComponent("Notes archive"), includingPropertiesForKeys: nil)!
            .allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "txt" }
        #expect(copied.count == 3000)

        // Again: every file clashes. Ask, then Skip for all.
        let again = try #require(rig.queue.download([archive], from: phone, folderPath: ["Documents"], to: .folder(rig.mac)).first)
        try await waitUntilFinished(again)
        #expect(again.state == .needsDecision)
        #expect(again.conflict?.name == "Note 0001.txt")
        rig.queue.resolve(again, with: .skip, applyToAll: true)
        try await waitUntilFinished(again)
        #expect(again.state == .done)
        #expect(again.skippedFiles == 3000)

        // Mac → phone: send the copied tree back as a new folder, then compare file by file.
        let upload = try #require(rig.queue.upload([rig.mac.appendingPathComponent("Notes archive")], to: .root(0x0001_0001), folderPath: [], storageName: "Internal storage", session: phone).first)
        try await waitUntilFinished(upload)
        // "Notes archive" isn't at the top of the storage yet, so nothing clashes.
        #expect(upload.state == .done)
        #expect(upload.doneFiles == 3000)
        let sent = try await folderRef(["Notes archive", "Notebook 07"], phone)
        let sentFiles = try await phone.children(of: sent, refresh: true)
        #expect(sentFiles.count == 100)

        // Upload it again, cancel half way, then Keep Both for the rest.
        let second = try #require(rig.queue.upload([rig.mac.appendingPathComponent("Notes archive")], to: .root(0x0001_0001), folderPath: [], storageName: "Internal storage", session: phone).first)
        rig.queue.defaultConflictChoice = .keepBoth
        try await waitFor({ second.doneFiles >= 1500 })
        rig.queue.cancel(second)
        try await waitUntilFinished(second)
        #expect(second.state == .cancelled)
        let notebook = try await phone.children(of: try await folderRef(["Notes archive", "Notebook 01"], phone), refresh: true)
        #expect(notebook.contains { $0.name == "Note 0001 2.txt" })
        #expect(notebook.allSatisfy { $0.size > 0 })
    }

    /// Journey 2 (scaled down by default): a big video to the phone and back, compared by checksum.
    /// Set TETHERFILE_BIG=1 to run it with a real 6 GB file.
    @Test func bigVideoRoundTripMatches() async throws {
        let rig = try Rig()
        let phone = try await rig.open(phoneA)
        let big = ProcessInfo.processInfo.environment["TETHERFILE_BIG"] == "1"
        let size: UInt64 = big ? 6 * 1_073_741_824 + 12345 : 96 * 1_048_576 + 12345
        let source = rig.scratch.url.appendingPathComponent("Holiday.mp4")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        var written: UInt64 = 0
        while written < size {
            let count = Int(min(64 << 20, size - written))
            try handle.write(contentsOf: FixtureContent.bytes(seed: 7, offset: written, count: count))
            written += UInt64(count)
        }
        try handle.close()

        let movies = try await folderRef(["Movies"], phone)
        let up = try #require(rig.queue.upload([source], to: movies, folderPath: ["Movies"], storageName: "Internal storage", session: phone).first)
        try await waitUntilFinished(up, timeout: 600)
        #expect(up.state == .done)
        let onPhone = try await child("Holiday.mp4", in: movies, phone)
        #expect(onPhone.size == size)

        let back = try rig.scratch.folder("Back")
        let down = try #require(rig.queue.download([onPhone], from: phone, folderPath: ["Movies"], to: .folder(back)).first)
        try await waitUntilFinished(down, timeout: 600)
        #expect(down.state == .done)
        #expect(try sha256(back.appendingPathComponent("Holiday.mp4")) == (try sha256(source)))
    }

    @Test func pauseKeepsThePartAndResumesFromIt() async throws {
        let rig = try Rig { $0.devices[0].timing.bytesPerSecond = 300_000_000 }
        let phone = try await rig.open(phoneA)
        let movies = try await folderRef(["Movies"], phone)
        let toast = try await child("Birthday toast.mp4", in: movies, phone)
        let item = try #require(rig.queue.download([toast], from: phone, folderPath: ["Movies"], to: .folder(rig.mac)).first)
        try await waitFor({ item.doneBytes > 100_000_000 })
        rig.queue.pause(item)
        try await waitUntilFinished(item)
        #expect(item.state == .paused)
        let parts = partFiles(under: rig.mac)
        #expect(parts.count == 1)
        let kept = try FileManager.default.attributesOfItem(atPath: parts[0])[.size] as! NSNumber
        #expect(kept.uint64Value > 90_000_000)
        rig.queue.resume(item)
        try await waitUntilFinished(item)
        #expect(item.state == .done)
        #expect(partFiles(under: rig.mac).isEmpty)
        let data = try Data(contentsOf: rig.mac.appendingPathComponent("Birthday toast.mp4"))
        #expect(UInt64(data.count) == toast.size)
        let tail = try await phone.worker.perform { try $0.read(toast.id, offset: toast.size - 4096, length: 4096) }
        #expect(data.suffix(4096) == tail)
    }

    /// Journey 5: the cable comes out mid-copy. Nothing partial is left looking complete, and after
    /// plugging in again the copy can be retried and finishes.
    @Test func cablePulledMidDownloadThenRetried() async throws {
        let rig = try Rig { $0.devices[1].timing = .instant }
        rig.transport.plug(tabletB)
        let tablet = try await rig.open(tabletB)
        let sdMovies = try await folderRef(["Movies"], tablet, storage: 0x0002_0001)
        let video = try await child("Workshop recording.mp4", in: sdMovies, tablet)
        rig.transport.pullCable(tabletB, afterBytes: 700_000_000)
        let item = try #require(rig.queue.download([video], from: tablet, folderPath: ["Movies"], to: .folder(rig.mac)).first)
        try await waitUntilFinished(item, timeout: 120)
        #expect(item.state == .failed("The phone was disconnected."))
        #expect(partFiles(under: rig.mac).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.mac.appendingPathComponent("Workshop recording.mp4").path))
        #expect(!tablet.isConnected)

        // Plug in again: a new session, and this tablet numbers its files differently each time.
        rig.transport.plug(tabletB)
        _ = try await rig.open(tabletB)
        rig.queue.retry(item)
        try await waitUntilFinished(item, timeout: 120)
        #expect(item.state == .done)
        let size = try FileManager.default.attributesOfItem(atPath: rig.mac.appendingPathComponent("Workshop recording.mp4").path)[.size] as! NSNumber
        #expect(size.uint64Value == video.size)
    }

    @Test func cablePulledMidUploadIsRecordedForNextTime() async throws {
        let rig = try Rig()
        let phone = try await rig.open(phoneA)
        let source = rig.scratch.url.appendingPathComponent("Scan.pdf")
        try FixtureContent.bytes(seed: 3, offset: 0, count: 30 << 20).write(to: source)
        rig.transport.pullCable(phoneA, afterBytes: 10 << 20)
        let docs = try await folderRef(["Documents"], phone)
        let item = try #require(rig.queue.upload([source], to: docs, folderPath: ["Documents"], storageName: "Internal storage", session: phone).first)
        try await waitUntilFinished(item)
        #expect(item.state == .failed("The phone was disconnected."))
        let recorded = rig.queue.interrupted.copies(for: phone.descriptor.persistentKey)
        #expect(recorded.map(\.name) == ["Scan.pdf"])
        #expect(recorded.first?.folderPath == ["Documents"])
        // The phone really kept a partial file.
        let partial = rig.transport.objects(of: phoneA).first { $0.name == "Scan.pdf" }
        #expect(partial != nil && partial!.size < 30 << 20)
    }

    /// Uploads `data` over "Packing list.txt" in Download with Replace chosen.
    @MainActor private func replaceOnPhone(_ rig: Rig, _ phone: DeviceSession, bytes: Int) async throws -> TransferItem {
        let source = rig.scratch.url.appendingPathComponent("Packing list.txt")
        try FixtureContent.bytes(seed: 9, offset: 0, count: bytes).write(to: source)
        let downloads = try await folderRef(["Download"], phone)
        rig.queue.defaultConflictChoice = .replace
        let item = try #require(rig.queue.upload([source], to: downloads, folderPath: ["Download"], storageName: "Internal storage", session: phone).first)
        try await waitUntilFinished(item)
        return item
    }

    @Test func replaceOnThePhoneLeavesOnlyTheNewFile() async throws {
        let rig = try Rig()
        let phone = try await rig.open(phoneA)
        let item = try await replaceOnPhone(rig, phone, bytes: 5_000)
        #expect(item.state == .done)
        let lists = rig.transport.objects(of: phoneA).filter { $0.name.hasPrefix("Packing list") }
        #expect(lists.map(\.name) == ["Packing list.txt"])
        #expect(lists.first?.size == 5_000)
        let shown = try await phone.children(of: try await folderRef(["Download"], phone)).filter { $0.name.hasPrefix("Packing list") }
        #expect(shown.map(\.size) == [5_000])
    }

    @Test func cablePulledDuringReplaceKeepsTheOldFile() async throws {
        let rig = try Rig()
        let phone = try await rig.open(phoneA)
        let old = try await child("Packing list.txt", in: try await folderRef(["Download"], phone), phone)
        rig.transport.pullCable(phoneA, afterBytes: 10 << 20)
        let item = try await replaceOnPhone(rig, phone, bytes: 30 << 20)
        #expect(item.state == .failed("The phone was disconnected."))
        let kept = try #require(rig.transport.objects(of: phoneA).first { $0.name == "Packing list.txt" })
        #expect(kept.size == old.size)
        // The half-copied file is the one that gets cleared next time, never the old one.
        #expect(rig.queue.interrupted.copies(for: phone.descriptor.persistentKey).map(\.name) == ["Packing list (new copy).txt"])
    }

    @Test func cancellingReplaceKeepsTheOldFile() async throws {
        let rig = try Rig { $0.devices[0].timing.bytesPerSecond = 200_000_000 }
        let phone = try await rig.open(phoneA)
        let downloads = try await folderRef(["Download"], phone)
        let old = try await child("Packing list.txt", in: downloads, phone)
        let source = rig.scratch.url.appendingPathComponent("Packing list.txt")
        try FixtureContent.bytes(seed: 9, offset: 0, count: 120 << 20).write(to: source)
        rig.queue.defaultConflictChoice = .replace
        let item = try #require(rig.queue.upload([source], to: downloads, folderPath: ["Download"], storageName: "Internal storage", session: phone).first)
        try await waitFor({ item.doneBytes > 20 << 20 })
        rig.queue.cancel(item)
        try await waitUntilFinished(item)
        let lists = rig.transport.objects(of: phoneA).filter { $0.name.hasPrefix("Packing list") }
        #expect(lists.map(\.name) == ["Packing list.txt"])
        #expect(lists.first?.size == old.size)
    }

    @Test(arguments: [StubbornPhone.Refusal.delete, .deleteReportedWrongly, .rename])
    func aPhoneThatRefusesAStepStillHoldsACompleteFile(_ refusal: StubbornPhone.Refusal) throws {
        let parent = FolderRef(storageID: 1, folderID: 5)
        func file(_ id: ObjectID, _ name: String) -> ObjectInfo {
            ObjectInfo(id: id, parentID: 5, storageID: 1, name: name, size: 10, modified: nil, isFolder: false)
        }
        let old = file(1, "a.jpg"), new = file(2, "a (new copy).jpg")
        let phone = StubbornPhone(files: [old, new], refusal: refusal)
        func finish() throws -> ObjectInfo { try TransferQueue.finishReplacing(old, with: new, named: "a.jpg", in: parent, phone) }
        switch refusal {
        case .delete:
            #expect(throws: DeviceError.self) { try finish() }
            #expect(phone.files == [old])
        case .deleteReportedWrongly:
            #expect(try finish().name == "a.jpg")
            #expect(phone.files.map(\.id) == [2] && phone.files.first?.name == "a.jpg")
        case .rename:
            #expect(throws: DeviceError.self) { try finish() }
            #expect(phone.files == [new])
        }
    }

    @Test func cancelledUploadLeavesNothingOnThePhone() async throws {
        let rig = try Rig { $0.devices[0].timing.bytesPerSecond = 200_000_000 }
        let phone = try await rig.open(phoneA)
        let source = rig.scratch.url.appendingPathComponent("Archive.zip")
        try FixtureContent.bytes(seed: 4, offset: 0, count: 120 << 20).write(to: source)
        let docs = try await folderRef(["Documents"], phone)
        let item = try #require(rig.queue.upload([source], to: docs, folderPath: ["Documents"], storageName: "Internal storage", session: phone).first)
        try await waitFor({ item.doneBytes > 20 << 20 })
        rig.queue.cancel(item)
        try await waitUntilFinished(item)
        #expect(item.state == .cancelled)
        #expect(rig.transport.objects(of: phoneA).first { $0.name == "Archive.zip" } == nil)
    }

    @Test func replaceAndKeepBothOnTheMac() async throws {
        let rig = try Rig()
        let phone = try await rig.open(phoneA)
        let downloads = try await folderRef(["Download"], phone)
        let note = try await child("Packing list.txt", in: downloads, phone)
        try Data("old".utf8).write(to: rig.mac.appendingPathComponent("Packing list.txt"))

        rig.queue.defaultConflictChoice = .keepBoth
        let keep = rig.queue.download([note], from: phone, folderPath: ["Download"], to: .folder(rig.mac))[0]
        try await waitUntilFinished(keep)
        #expect(FileManager.default.fileExists(atPath: rig.mac.appendingPathComponent("Packing list 2.txt").path))

        rig.queue.defaultConflictChoice = .ask
        let replace = rig.queue.download([note], from: phone, folderPath: ["Download"], to: .folder(rig.mac))[0]
        try await waitUntilFinished(replace)
        #expect(replace.conflict?.existingSize == 3)
        rig.queue.resolve(replace, with: .replace, applyToAll: false)
        try await waitUntilFinished(replace)
        #expect(replace.state == .done)
        let size = try FileManager.default.attributesOfItem(atPath: rig.mac.appendingPathComponent("Packing list.txt").path)[.size] as! NSNumber
        #expect(size.uint64Value == note.size)
    }

    @Test func notEnoughSpaceOnThePhoneIsCaughtFirst() async throws {
        let rig = try Rig { $0.devices[0].storages[0].free = 1_000 }
        let phone = try await rig.open(phoneA)
        let source = rig.scratch.url.appendingPathComponent("Big.bin")
        try FixtureContent.bytes(seed: 5, offset: 0, count: 50_000).write(to: source)
        let item = rig.queue.upload([source], to: .root(0x0001_0001), folderPath: [], storageName: "Internal storage", session: phone)[0]
        try await waitUntilFinished(item)
        #expect(item.state == .failed("There isn't enough space on the phone."))
    }

    @Test func twoPhonesTransferAtOnce() async throws {
        let rig = try Rig { $0.devices[0].timing.bytesPerSecond = 100_000_000; $0.devices[1].timing.bytesPerSecond = 100_000_000 }
        rig.transport.plug(tabletB)
        let phone = try await rig.open(phoneA)
        let tablet = try await rig.open(tabletB)
        let toast = try await child("Birthday toast.mp4", in: try await folderRef(["Movies"], phone), phone)
        let zip = try await child("Sketch exports.zip", in: try await folderRef(["Download"], tablet), tablet)
        let a = rig.queue.download([toast], from: phone, folderPath: ["Movies"], to: .folder(rig.mac))[0]
        let b = rig.queue.download([zip], from: tablet, folderPath: ["Download"], to: .folder(rig.mac))[0]
        try await waitFor({ a.state == .running && b.state == .running })
        try await waitUntilFinished(a)
        try await waitUntilFinished(b)
        #expect(a.state == .done && b.state == .done)
    }
}

@MainActor
@Suite(.serialized) struct ImportTests {
    /// Journey 4: import twice; the second run finds only what's new.
    @Test func secondImportFindsOnlyNewPhotos() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch) { session in
            // A smaller camera roll keeps the test quick.
            session.devices[0].generators[0].count = 60
        }
        let session = try await DeviceSession.open(phoneA, using: transport)
        let box = TransferTests.SessionBox()
        box.sessions[phoneA] = session
        let queue = TransferQueue(interrupted: InterruptedCopies(url: scratch.url.appendingPathComponent("i.json"))) { box.sessions[$0] }
        let folders = AppFolders(support: try scratch.folder("Support"), caches: try scratch.folder("Caches"))
        let ledger = ImportLedger(folders: folders, deviceKey: session.descriptor.persistentKey)
        let library = try scratch.folder("Pictures")

        let cameraFolders = try await PhotoScanner.cameraFolders(in: session)
        #expect(cameraFolders.map { $0.path.joined(separator: "/") }.sorted() == ["DCIM", "DCIM/Camera", "Pictures/Screenshots"])
        let first = try await PhotoScanner.candidates(in: cameraFolders, session: session, ledger: ledger)
        #expect(first.count == 60 + 46)
        #expect(first.allSatisfy { $0.isNew })

        let item = try #require(queue.importPhotos(first.map { ($0.object, $0.folderPath) }, from: session, to: library, layout: .yearAndDay, ledger: ledger))
        try await waitUntilFinished(item, timeout: 120)
        #expect(item.state == .done)
        #expect(item.doneFiles == 106)
        // Dated folders from the photos' own dates.
        let newest = first.first { $0.object.kind == .image && $0.object.name.hasPrefix("PXL_") }!.object
        var calendar = Calendar.current
        calendar.timeZone = .current
        let expectedFolder = library.appending(path: ImportLayout.yearAndDay.relativePath(for: newest.modified!))
        #expect(FileManager.default.fileExists(atPath: expectedFolder.appendingPathComponent(newest.name).path))

        // New photos arrive on the phone.
        let camera = try await folderRef(["DCIM", "Camera"], session)
        let fresh = scratch.url.appendingPathComponent("PXL_20261113_101500.jpg")
        try FixtureContent.photo(seed: 99, width: 400, height: 300, date: Date())!.write(to: fresh)
        let up = queue.upload([fresh], to: camera, folderPath: ["DCIM", "Camera"], storageName: "Internal storage", session: session)[0]
        try await waitUntilFinished(up)

        let reloaded = ImportLedger(folders: folders, deviceKey: session.descriptor.persistentKey)
        let second = try await PhotoScanner.candidates(in: cameraFolders, session: session, ledger: reloaded, refresh: true)
        #expect(second.filter(\.isNew).map(\.object.name) == ["PXL_20261113_101500.jpg"])
        await session.close()
    }

    @Test func importSkipsFilesAlreadyOnTheMac() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch) { $0.devices[0].generators[0].count = 5 }
        let session = try await DeviceSession.open(phoneA, using: transport)
        let box = TransferTests.SessionBox()
        box.sessions[phoneA] = session
        let queue = TransferQueue(interrupted: InterruptedCopies(url: scratch.url.appendingPathComponent("i.json"))) { box.sessions[$0] }
        let library = try scratch.folder("Pictures")
        let folders = try await PhotoScanner.cameraFolders(in: session).filter { $0.name == "Camera" }
        let candidates = try await PhotoScanner.candidates(in: folders, session: session, ledger: ImportLedger(url: scratch.url.appendingPathComponent("a.json")))
        let one = queue.importPhotos(candidates.map { ($0.object, $0.folderPath) }, from: session, to: library, layout: .single, ledger: ImportLedger(url: scratch.url.appendingPathComponent("a.json")))!
        try await waitUntilFinished(one)
        // A forgotten history: the files are already there, so nothing is copied twice.
        let two = queue.importPhotos(candidates.map { ($0.object, $0.folderPath) }, from: session, to: library, layout: .single, ledger: ImportLedger(url: scratch.url.appendingPathComponent("b.json")))!
        try await waitUntilFinished(two)
        #expect(two.state == .done)
        #expect(two.skippedFiles == 5)
        #expect(two.doneFiles == 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: library.path).filter { !$0.hasPrefix(".") }
        #expect(names.count == 5)
        await session.close()
    }
}

/// A phone that refuses one step of replacing a file.
final class StubbornPhone: DeviceConnection, @unchecked Sendable {
    enum Refusal: Sendable { case delete, deleteReportedWrongly, rename }
    var files: [ObjectInfo]
    let refusal: Refusal
    init(files: [ObjectInfo], refusal: Refusal) { self.files = files; self.refusal = refusal }

    var descriptor: DeviceDescriptor { fatalError("not used") }
    var capabilities: DeviceCapabilities { fatalError("not used") }
    func storages() throws -> [StorageInfo] { [] }
    func children(storageID: UInt32, parent: ObjectID) throws -> [ObjectInfo] { files }
    func info(_ id: ObjectID) throws -> ObjectInfo { throw DeviceError.notFound }
    func read(_ id: ObjectID, offset: UInt64, length: UInt32) throws -> Data { throw DeviceError.notFound }
    func download(_ id: ObjectID, to url: URL, progress: (UInt64) -> TransferDirective) throws { throw DeviceError.notFound }
    func upload(
        from url: URL, name: String, size: UInt64, modified: Date?, storageID: UInt32, parent: ObjectID,
        progress: (UInt64) -> TransferDirective
    ) throws -> ObjectInfo { throw DeviceError.notFound }
    func makeFolder(named name: String, storageID: UInt32, parent: ObjectID) throws -> ObjectInfo { throw DeviceError.notFound }
    func rename(_ id: ObjectID, to name: String) throws {
        if refusal == .rename { throw DeviceError.failed("no") }
        for i in files.indices where files[i].id == id { files[i].name = name }
    }
    func delete(_ id: ObjectID) throws {
        if refusal == .delete, id == 1 { throw DeviceError.failed("no") }
        files.removeAll { $0.id == id }
        if refusal == .deleteReportedWrongly { throw DeviceError.failed("no") }
    }
    func thumbnail(_ id: ObjectID) throws -> Data? { nil }
    func close() {}
}
