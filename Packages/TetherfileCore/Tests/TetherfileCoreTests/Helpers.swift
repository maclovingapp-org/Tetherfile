import Foundation
import Testing
@testable import TetherfileCore

/// A fresh temporary folder, removed when the test ends (call `cleanup`).
struct Scratch {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("tetherfile-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func folder(_ name: String) throws -> URL {
        let folder = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    func cleanup() { try? FileManager.default.removeItem(at: url) }
}

let phoneA = DeviceID("fixture-phone-a")
let tabletB = DeviceID("fixture-tablet-b")
let phoneC = DeviceID("fixture-phone-c")

/// The bundled sample session with instant timing (tests don't wait for a pretend USB cable).
func sampleTransport(_ scratch: Scratch, adjust: (inout RecordedSession) -> Void = { _ in }) throws -> FixtureTransport {
    var session = try RecordedSession.bundled("Sample")
    for index in session.devices.indices { session.devices[index].timing = .instant }
    adjust(&session)
    return FixtureTransport(session: session, contentStore: scratch.url.appendingPathComponent("phone-store"))
}

func child(_ name: String, in folder: FolderRef, _ session: DeviceSession) async throws -> ObjectInfo {
    let items = try await session.children(of: folder)
    return try #require(items.first { $0.name == name }, "no \(name)")
}

func folderRef(_ path: [String], _ session: DeviceSession, storage: UInt32 = 0x0001_0001) async throws -> FolderRef {
    try await session.resolveFolder(storageID: storage, path: path)
}

@MainActor
func waitUntilFinished(_ item: TransferItem, timeout: Double = 60) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !item.state.isFinished && item.state != .needsDecision && item.state != .paused {
        if Date() > deadline { Issue.record("timed out in state \(item.state)"); return }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
func waitFor(_ condition: () -> Bool, timeout: Double = 30) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { Issue.record("timed out"); return }
        try await Task.sleep(for: .milliseconds(5))
    }
}

func sha256(_ url: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
    process.arguments = ["-a", "256", url.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
}

func partFiles(under url: URL) -> [String] {
    var found: [String] = []
    let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
    while let next = enumerator?.nextObject() as? URL {
        if next.lastPathComponent.hasSuffix(TransferQueue.partialSuffix) { found.append(next.path) }
    }
    return found
}

func makeTree(at root: URL, folders: Int, filesPerFolder: Int) throws -> Int {
    var count = 0
    for f in 1...folders {
        let dir = root.appendingPathComponent(String(format: "Album %02d", f), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...filesPerFolder {
            let data = FixtureContent.bytes(seed: UInt64(f * 10_000 + i), offset: 0, count: 200 + (i * 37) % 3000)
            try data.write(to: dir.appendingPathComponent(String(format: "item-%04d.dat", i)))
            count += 1
        }
    }
    return count
}
