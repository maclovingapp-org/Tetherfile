import Foundation
import Testing
@testable import TetherfileCore

@Suite struct NamingTests {
    @Test func keepBothNamesFollowFinder() {
        var taken: Set<String> = ["IMG_0001.jpg"]
        #expect(UniqueName.make("IMG_0001.jpg") { taken.contains($0) } == "IMG_0001 2.jpg")
        taken.insert("IMG_0001 2.jpg")
        #expect(UniqueName.make("IMG_0001.jpg") { taken.contains($0) } == "IMG_0001 3.jpg")
        #expect(UniqueName.make("IMG_0001 2.jpg") { taken.contains($0) } == "IMG_0001 3.jpg")
        #expect(UniqueName.make("Notes") { $0 == "Notes" } == "Notes 2")
        #expect(UniqueName.make("free.txt") { _ in false } == "free.txt")
    }

    @Test func phoneNamesAreValidated() throws {
        #expect(try DeviceSession.validated("  Holiday  ") == "Holiday")
        #expect(throws: DeviceError.self) { try DeviceSession.validated("a/b") }
        #expect(throws: DeviceError.self) { try DeviceSession.validated("   ") }
        #expect(throws: DeviceError.self) { try DeviceSession.validated("..") }
        #expect(throws: DeviceError.self) { try DeviceSession.validated(String(repeating: "x", count: 256)) }
    }

    @Test func kindsComeFromExtensions() {
        #expect(FileKind(name: "PXL_1.JPG", isFolder: false) == .image)
        #expect(FileKind(name: "clip.mp4", isFolder: false) == .video)
        #expect(FileKind(name: "app.apk", isFolder: false) == .package)
        #expect(FileKind(name: "x", isFolder: true) == .folder)
        #expect(FileKind(name: "README", isFolder: false) == .other)
    }
}

@Suite struct MeterTests {
    @Test func speedSettlesOnSteadyRate() {
        var meter = SpeedMeter(window: 0.5, smoothing: 0.5)
        var total: UInt64 = 0
        for step in 0...40 {
            total += 5_000_000 // 5 MB every 0.1 s = 50 MB/s
            meter.record(total: total, at: Double(step) * 0.1)
        }
        #expect(abs(meter.bytesPerSecond - 50_000_000) < 2_000_000)
        let left = meter.secondsRemaining(100_000_000)!
        #expect(abs(left - 2) < 0.1)
    }

    @Test func remainingTimeWords() {
        #expect(ByteFormat.remaining(8.2) == "9 s left")
        #expect(ByteFormat.remaining(185) == "About 3 min left")
        #expect(ByteFormat.remaining(4800) == "About 1 h 20 min left")
        #expect(ByteFormat.speed(0) == "–")
    }
}

@Suite struct StorageFileTests {
    @Test func newerFormatIsRefusedAndKept() throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let url = scratch.url.appendingPathComponent("history.json")
        try Data(#"{"format": 9, "payload": {"keys": []}}"#.utf8).write(to: url)
        let ledger = ImportLedger(url: url)
        #expect(ledger.problem == .newerFormat(9))
        ledger.insert("x")
        try ledger.save()
        #expect(try String(contentsOf: url, encoding: .utf8).contains("\"format\": 9"))
    }

    @Test func damagedFileIsMovedAside() throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let url = scratch.url.appendingPathComponent("history.json")
        try Data("{not json".utf8).write(to: url)
        let ledger = ImportLedger(url: url)
        guard case let .damaged(aside) = ledger.problem else { Issue.record("not reported"); return }
        #expect(FileManager.default.fileExists(atPath: aside.path))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        ledger.insert("a")
        try ledger.save()
        #expect(ImportLedger(url: url).contains("a"))
    }

    @Test func importLayouts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 15))!
        #expect(ImportLayout.yearAndDay.relativePath(for: date, calendar: calendar) == "2026/2026-11-07")
        #expect(ImportLayout.yearAndMonth.relativePath(for: date, calendar: calendar) == "2026/11")
        #expect(ImportLayout.single.relativePath(for: date, calendar: calendar) == "")
    }
}

@Suite struct FixtureTests {
    @Test func generatedContentIsAddressable() {
        let whole = FixtureContent.bytes(seed: 42, offset: 0, count: 100)
        let middle = FixtureContent.bytes(seed: 42, offset: 13, count: 50)
        #expect(whole.subdata(in: 13..<63) == middle)
    }

    @Test func samplePhoneHasItsTree() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch)
        var events = transport.events().makeAsyncIterator()
        let first = await events.next()
        guard case let .attached(descriptor, availability) = first else { Issue.record("no attach"); return }
        #expect(descriptor.displayName == "Maya’s phone")
        #expect(availability == .fileTransfer)
        let session = try await DeviceSession.open(phoneA, using: transport)
        let storages = try await session.storages()
        #expect(storages.map(\.displayName) == ["Internal storage"])
        let camera = try await folderRef(["DCIM", "Camera"], session)
        let photos = try await session.children(of: camera)
        #expect(photos.count == 5000)
        #expect(photos.filter { $0.kind == .video }.count == 5000 / 14)
        let movie = try await child("Coast walk, full length.mp4", in: try await folderRef(["Movies"], session), session)
        #expect(movie.size > 4 << 30)
        await session.close()
    }

    @Test func photosAreRealJPEGsWithDates() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch)
        let session = try await DeviceSession.open(phoneA, using: transport)
        let camera = try await folderRef(["DCIM", "Camera"], session)
        let photo = try #require(try await session.children(of: camera).first { $0.kind == .image })
        let head = try await session.worker.perform { try $0.read(photo.id, offset: 0, length: 4) }
        #expect(Array(head.prefix(3)) == [0xFF, 0xD8, 0xFF])
        let thumb = try #require(try await session.thumbnail(photo))
        #expect(Array(thumb.prefix(2)) == [0xFF, 0xD8])
        await session.close()
    }

    @Test func readsBeyondFourGigabytes() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch)
        let session = try await DeviceSession.open(phoneA, using: transport)
        let movie = try await child("Coast walk, full length.mp4", in: try await folderRef(["Movies"], session), session)
        let offset = movie.size - 1000
        let tail = try await session.worker.perform { try $0.read(movie.id, offset: offset, length: 4096) }
        #expect(tail.count == 1000)
        #expect(tail == FixtureContent.bytes(seed: FixtureContent.mix(UInt64(movie.id) ^ UInt64(movie.storageID) << 32), offset: offset, count: 1000))
        await session.close()
    }

    @Test func lockedPhoneShowsStorageOnceUnlocked() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch) { $0.devices[0].startState = .locked }
        let session = try await DeviceSession.open(phoneA, using: transport)
        #expect(try await session.storages(refresh: true).isEmpty)
        transport.unlock(phoneA)
        #expect(try await session.storages(refresh: true).count == 1)
        await session.close()
    }

    @Test func busyPhoneOpensAfterRelease() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch)
        transport.holdByAnotherApp(phoneA, attempts: 2)
        await #expect(throws: DeviceError.busy) { _ = try await DeviceSession.open(phoneA, using: transport) }
        await #expect(throws: DeviceError.busy) { _ = try await DeviceSession.open(phoneA, using: transport) }
        let session = try await DeviceSession.open(phoneA, using: transport)
        #expect(session.isConnected)
        await session.close()
    }

    @Test func chargingOnlyPhoneIsReportedThenSwitches() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch)
        var events = transport.events().makeAsyncIterator()
        _ = await events.next() // phone A
        transport.plug(phoneC)
        #expect(await events.next() == .attached(transport.descriptor(phoneC)!, .chargingOnly))
        await #expect(throws: DeviceError.noFileTransferMode) { _ = try await DeviceSession.open(phoneC, using: transport) }
        transport.chooseFileTransfer(phoneC)
        #expect(await events.next() == .detached(phoneC))
        #expect(await events.next() == .attached(transport.descriptor(phoneC)!, .fileTransfer))
        let session = try await DeviceSession.open(phoneC, using: transport)
        await session.close()
    }
}

@Suite struct WorkerTests {
    /// While a long transfer runs, browsing gets a turn between chunks instead of waiting for the whole file.
    @Test func browsingGetsATurnDuringATransfer() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch) { $0.devices[0].timing.bytesPerSecond = 400_000_000 }
        let session = try await DeviceSession.open(phoneA, using: transport)
        let movie = try await child("Coast walk, full length.mp4", in: try await folderRef(["Movies"], session), session)
        let worker = session.worker
        let started = Date()
        let transfer = Task {
            try await worker.perform(.transfer) { connection in
                var offset: UInt64 = 0
                for _ in 0..<40 { // 40 × 8 MB at 400 MB/s ≈ 0.8 s
                    _ = try connection.read(movie.id, offset: offset, length: 8 << 20)
                    offset += 8 << 20
                    worker.yieldToWaitingWork()
                }
                return Date()
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        let listed = try await session.children(of: .root(0x0001_0001), refresh: true)
        let listedAt = Date()
        let transferEnded = try await transfer.value
        #expect(!listed.isEmpty)
        #expect(listedAt < transferEnded)
        #expect(listedAt.timeIntervalSince(started) < 0.5)
        await session.close()
    }

    @Test func cancelledQueuedWorkNeverRuns() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch)
        let session = try await DeviceSession.open(phoneA, using: transport)
        let worker = session.worker
        let blocker = Task { try await worker.perform(.transfer) { _ in Thread.sleep(forTimeInterval: 0.3); return 1 } }
        try await Task.sleep(for: .milliseconds(50))
        let queued = Task { try await worker.perform(.thumbnail) { _ in 2 } }
        queued.cancel()
        await #expect(throws: CancellationError.self) { _ = try await queued.value }
        #expect(try await blocker.value == 1)
        await session.close()
    }

    @Test func unplugFailsWaitingWork() async throws {
        let scratch = try Scratch()
        defer { scratch.cleanup() }
        let transport = try sampleTransport(scratch)
        let session = try await DeviceSession.open(phoneA, using: transport)
        transport.unplug(phoneA)
        await #expect(throws: DeviceError.disconnected) { _ = try await session.storages(refresh: true) }
        #expect(!session.isConnected)
        await #expect(throws: DeviceError.disconnected) { _ = try await session.children(of: .root(0x0001_0001), refresh: true) }
    }
}
