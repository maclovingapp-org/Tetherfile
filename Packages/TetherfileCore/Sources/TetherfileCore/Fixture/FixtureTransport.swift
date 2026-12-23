import Foundation
import Synchronization

/// Replays a `RecordedSession` as if the phones in it were plugged in: the same identity, storages and file
/// tree, with the recorded timing. Uploads are kept (in `contentStore`) so they can be copied back and
/// compared. Used for tests, screenshots and development without a phone. It never touches a real device.
///
/// Scenario controls (`plug`, `unplug`, `unlock`, `pullCable`, `chooseFileTransfer`, `release`) stand in
/// for what a person does with a real phone.
public final class FixtureTransport: DeviceTransport, Sendable {
    struct Node {
        var info: ObjectInfo
        var children: [ObjectID] = []
        /// Content of an uploaded file (nil: generated from the seed).
        var storedFile: URL?
        var seed: UInt64
    }

    struct Phone {
        var device: RecordedDevice
        var nodes: [ObjectID: Node]
        var roots: [UInt32: [ObjectID]]
        var storages: [StorageInfo]
        var nextID: ObjectID
        var present: Bool
        var availability: DeviceAvailability
        var locked: Bool
        var unlockAt: Date?
        var busyLeft: Int?
        var connectionGeneration: UInt32 = 0
        /// Bytes left before the cable "comes out" (nil: never).
        var cableBudget: UInt64?
    }

    private let phones: Mutex<[DeviceID: Phone]>
    private let order: [DeviceID]
    private let listeners = Mutex<[UUID: AsyncStream<DeviceEvent>.Continuation]>([:])
    public let contentStore: URL

    public init(session: RecordedSession, contentStore: URL) {
        self.contentStore = contentStore
        try? FileManager.default.createDirectory(at: contentStore, withIntermediateDirectories: true)
        var phones: [DeviceID: Phone] = [:]
        for device in session.devices {
            phones[device.descriptor.id] = Self.build(device)
        }
        self.phones = Mutex(phones)
        order = session.devices.map(\.descriptor.id)
    }

    // MARK: - DeviceTransport

    public func events() -> AsyncStream<DeviceEvent> {
        let (stream, continuation) = AsyncStream<DeviceEvent>.makeStream()
        let id = UUID()
        let present: [(DeviceDescriptor, DeviceAvailability)] = phones.withLock { phones in
            order.compactMap { key in phones[key].flatMap { $0.present ? ($0.device.descriptor, $0.availability) : nil } }
        }
        for (descriptor, availability) in present { continuation.yield(.attached(descriptor, availability)) }
        listeners.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.listeners.withLock { $0[id] = nil } }
        return stream
    }

    public func open(_ id: DeviceID) throws -> any DeviceConnection {
        let (descriptor, capabilities, generation, renumber, delay): (DeviceDescriptor, DeviceCapabilities, UInt32, Bool, Double) = try phones.withLock { phones in
            guard var phone = phones[id], phone.present else { throw DeviceError.disconnected }
            guard phone.availability == .fileTransfer else { throw DeviceError.noFileTransferMode }
            if let left = phone.busyLeft {
                if left != 0 {
                    if left > 0 { phone.busyLeft = left - 1 }
                    phones[id] = phone
                    throw DeviceError.busy
                }
                phone.busyLeft = nil
            }
            if phone.locked, let after = phone.device.unlockAfter, phone.unlockAt == nil {
                phone.unlockAt = Date().addingTimeInterval(after)
            }
            phone.connectionGeneration += 1
            phones[id] = phone
            return (phone.device.descriptor, phone.device.capabilities, phone.connectionGeneration, phone.device.renumberOnReconnect, phone.device.timing.operation)
        }
        if delay > 0 { Thread.sleep(forTimeInterval: delay * 5) }
        return FixtureConnection(transport: self, id: id, descriptor: descriptor, capabilities: capabilities,
                                 idOffset: renumber ? (generation - 1) &* 0x0100_0000 : 0)
    }

    // MARK: - Scenario controls

    public var deviceIDs: [DeviceID] { order }

    public func descriptor(_ id: DeviceID) -> DeviceDescriptor? { phones.withLock { $0[id]?.device.descriptor } }
    public func isPresent(_ id: DeviceID) -> Bool { phones.withLock { $0[id]?.present ?? false } }

    public func plug(_ id: DeviceID) {
        let event: DeviceEvent? = phones.withLock { phones in
            guard var phone = phones[id], !phone.present else { return nil }
            phone.present = true
            phone.cableBudget = nil
            phones[id] = phone
            return .attached(phone.device.descriptor, phone.availability)
        }
        if let event { broadcast(event) }
    }

    public func unplug(_ id: DeviceID) {
        let wasPresent = phones.withLock { phones in
            guard var phone = phones[id], phone.present else { return false }
            phone.present = false
            phones[id] = phone
            return true
        }
        if wasPresent { broadcast(.detached(id)) }
    }

    /// The person unlocks the phone.
    public func unlock(_ id: DeviceID) {
        phones.withLock { phones in
            phones[id]?.locked = false
            phones[id]?.unlockAt = nil
        }
    }

    /// The phone is locked again (its storages disappear until it is unlocked).
    public func lock(_ id: DeviceID) {
        phones.withLock { phones in
            phones[id]?.locked = true
            phones[id]?.unlockAt = nil
        }
    }

    /// The person picks "File transfer" in the phone's USB notification: the phone reconnects as MTP.
    public func chooseFileTransfer(_ id: DeviceID) {
        unplug(id)
        phones.withLock { $0[id]?.availability = .fileTransfer }
        plug(id)
    }

    public func setChargingOnly(_ id: DeviceID) {
        unplug(id)
        phones.withLock { $0[id]?.availability = .chargingOnly }
        plug(id)
    }

    /// Another app holds the phone for the next `attempts` opens (-1: until `release`).
    public func holdByAnotherApp(_ id: DeviceID, attempts: Int = -1) {
        phones.withLock { $0[id]?.busyLeft = attempts }
    }

    public func release(_ id: DeviceID) {
        phones.withLock { $0[id]?.busyLeft = nil }
    }

    /// The cable comes out after `bytes` more bytes have moved.
    public func pullCable(_ id: DeviceID, afterBytes bytes: UInt64) {
        phones.withLock { $0[id]?.cableBudget = bytes }
    }

    /// The tree as it is now (for tests): every object in a storage.
    public func objects(of id: DeviceID) -> [ObjectInfo] {
        phones.withLock { $0[id]?.nodes.values.map(\.info) ?? [] }
    }

    // MARK: - Used by FixtureConnection

    func broadcast(_ event: DeviceEvent) {
        let targets = listeners.withLock { Array($0.values) }
        targets.forEach { $0.yield(event) }
    }

    func withPhone<T>(_ id: DeviceID, _ body: (inout Phone) throws -> T) throws -> T {
        try phones.withLock { phones in
            guard var phone = phones[id], phone.present else { throw DeviceError.disconnected }
            defer { phones[id] = phone }
            return try body(&phone)
        }
    }

    /// Spends cable budget; pulls the cable when it runs out.
    func spend(_ id: DeviceID, bytes: UInt64) throws {
        let pulled: Bool = try withPhone(id) { phone in
            guard let budget = phone.cableBudget else { return false }
            if budget <= bytes {
                phone.cableBudget = 0
                return true
            }
            phone.cableBudget = budget - bytes
            return false
        }
        if pulled {
            unplug(id)
            throw DeviceError.disconnected
        }
    }

    func timing(_ id: DeviceID) -> RecordedTiming {
        phones.withLock { $0[id]?.device.timing ?? .instant }
    }

    // MARK: - Building the tree

    static func build(_ device: RecordedDevice) -> Phone {
        var nodes: [ObjectID: Node] = [:]
        var roots: [UInt32: [ObjectID]] = [:]
        var nextID: ObjectID = 1
        func add(_ info: ObjectInfo) {
            nodes[info.id] = Node(info: info, seed: FixtureContent.mix(UInt64(info.id) ^ UInt64(info.storageID) << 32))
            if info.parentID == 0 {
                roots[info.storageID, default: []].append(info.id)
            } else {
                nodes[info.parentID]?.children.append(info.id)
            }
            nextID = max(nextID, info.id + 1)
        }
        for object in device.objects {
            add(ObjectInfo(id: object.id, parentID: object.parent, storageID: object.storage, name: object.name,
                           size: object.folder == true ? 0 : (object.size ?? 0), modified: object.modified, isFolder: object.folder == true))
        }
        func folder(_ storage: UInt32, _ path: [String], date: Date) -> ObjectID {
            var parent: ObjectID = 0
            for name in path {
                let siblings = parent == 0 ? roots[storage] ?? [] : nodes[parent]?.children ?? []
                if let match = siblings.first(where: { nodes[$0]?.info.name == name && nodes[$0]?.info.isFolder == true }) {
                    parent = match
                } else {
                    let id = nextID
                    add(ObjectInfo(id: id, parentID: parent, storageID: storage, name: name, size: 0, modified: date, isFolder: true))
                    parent = id
                }
            }
            return parent
        }
        for generator in device.generators {
            let base = folder(generator.storage, generator.path, date: generator.start)
            let buckets = max(1, generator.subfolders ?? 1)
            var bucketIDs: [ObjectID] = []
            if generator.subfolders != nil {
                for bucket in 1...buckets {
                    let name = expand(generator.subfolderPattern ?? "Folder {n:2}", n: bucket, date: generator.start)
                    bucketIDs.append(folder(generator.storage, generator.path + [name], date: generator.start))
                }
            } else {
                bucketIDs = [base]
            }
            for index in 0..<generator.count {
                let n = index + 1
                let date = generator.start.addingTimeInterval(generator.step * Double(index))
                var pattern = generator.pattern, low = generator.sizeMin, high = generator.sizeMax
                if let alternate = generator.alternate, alternate.every > 0, n % alternate.every == 0 {
                    pattern = alternate.pattern
                    low = alternate.sizeMin
                    high = alternate.sizeMax
                }
                let random = FixtureContent.mix(UInt64(n) &* 0x2545_F491_4F6C_DD1D ^ UInt64(generator.count))
                let size = high > low ? low + random % (high - low) : low
                let parent = bucketIDs[index % bucketIDs.count]
                add(ObjectInfo(id: nextID, parentID: parent, storageID: generator.storage, name: expand(pattern, n: n, date: date),
                               size: size, modified: date, isFolder: false))
            }
        }
        return Phone(
            device: device, nodes: nodes, roots: roots, storages: device.storages, nextID: nextID,
            present: device.attachedAtStart, availability: device.availability,
            locked: device.startState == .locked, unlockAt: nil,
            busyLeft: device.startState == .busy ? (device.busyAttempts ?? -1) : nil
        )
    }

    static func expand(_ pattern: String, n: Int, date: Date) -> String {
        var out = pattern
        if let range = out.range(of: #"\{n(:\d+)?\}"#, options: .regularExpression) {
            let token = out[range]
            let width = Int(token.dropFirst(3).dropLast()) ?? 0
            out.replaceSubrange(range, with: String(format: "%0\(width)d", n))
        }
        if out.contains("{date}") {
            out = out.replacingOccurrences(of: "{date}", with: date.formatted(stampStyle))
        }
        return out
    }

    private static let stampStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        timeZone: TimeZone(identifier: "UTC")!, calendar: Calendar(identifier: .gregorian)
    )
}

/// An open session with a fixture phone.
final class FixtureConnection: DeviceConnection, @unchecked Sendable {
    let transport: FixtureTransport
    let id: DeviceID
    let descriptor: DeviceDescriptor
    let capabilities: DeviceCapabilities
    /// Recent Android versions number files differently on every connection; the fixture can too.
    let idOffset: UInt32
    private var closed = false

    init(transport: FixtureTransport, id: DeviceID, descriptor: DeviceDescriptor, capabilities: DeviceCapabilities, idOffset: UInt32) {
        self.transport = transport
        self.id = id
        self.descriptor = descriptor
        self.capabilities = capabilities
        self.idOffset = idOffset
    }

    private func outward(_ info: ObjectInfo) -> ObjectInfo {
        var copy = info
        copy.id &+= idOffset
        if copy.parentID != 0 { copy.parentID &+= idOffset }
        return copy
    }

    private func inward(_ id: ObjectID) -> ObjectID { id == .storageRoot || id == 0 ? id : id &- idOffset }

    private func check() throws {
        if closed { throw DeviceError.disconnected }
    }

    private func pause(_ seconds: Double) {
        if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
    }

    func storages() throws -> [StorageInfo] {
        try check()
        pause(transport.timing(id).operation)
        return try transport.withPhone(id) { phone in
            if phone.locked, let at = phone.unlockAt, at <= Date() {
                phone.locked = false
            }
            guard !phone.locked else { return [] }
            // Free space follows what is stored, so uploads and deletes show up.
            return phone.storages
        }
    }

    func children(storageID: UInt32, parent: ObjectID) throws -> [ObjectInfo] {
        try check()
        let local = inward(parent)
        let items: [ObjectInfo] = try transport.withPhone(id) { phone in
            guard !phone.locked else { throw DeviceError.locked }
            let ids = local == .storageRoot || local == 0 ? phone.roots[storageID] ?? [] : phone.nodes[local]?.children ?? []
            if local != .storageRoot, local != 0, phone.nodes[local] == nil { throw DeviceError.notFound }
            return ids.compactMap { phone.nodes[$0]?.info }
        }
        let timing = transport.timing(id)
        pause(timing.listBase + timing.listPerItem * Double(items.count))
        return items.map(outward)
    }

    func info(_ objectID: ObjectID) throws -> ObjectInfo {
        try check()
        pause(transport.timing(id).operation)
        let local = inward(objectID)
        return try transport.withPhone(id) { phone in
            guard let node = phone.nodes[local] else { throw DeviceError.notFound }
            return outward(node.info)
        }
    }

    private func node(_ objectID: ObjectID) throws -> FixtureTransport.Node {
        let local = inward(objectID)
        return try transport.withPhone(id) { phone in
            guard let node = phone.nodes[local] else { throw DeviceError.notFound }
            return node
        }
    }

    private func content(_ node: FixtureTransport.Node, offset: UInt64, count: Int) throws -> Data {
        if let stored = node.storedFile {
            let handle = try FileHandle(forReadingFrom: stored)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
        return FixtureContent.slice(seed: node.seed, name: node.info.name, size: node.info.size, date: node.info.modified, offset: offset, count: count)
    }

    private func throttle(_ bytes: Int) {
        let speed = transport.timing(id).bytesPerSecond
        if speed > 0 { pause(Double(bytes) / speed) }
    }

    func read(_ objectID: ObjectID, offset: UInt64, length: UInt32) throws -> Data {
        try check()
        let node = try node(objectID)
        guard offset <= node.info.size else { return Data() }
        let count = Int(min(UInt64(length), node.info.size - offset))
        let data = try content(node, offset: offset, count: count)
        throttle(count)
        try transport.spend(id, bytes: UInt64(count))
        return data
    }

    func download(_ objectID: ObjectID, to url: URL, progress: (UInt64) -> TransferDirective) throws {
        try check()
        let node = try node(objectID)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var offset: UInt64 = 0
        let step = 1 << 20
        while offset < node.info.size {
            let count = Int(min(UInt64(step), node.info.size - offset))
            let data = try content(node, offset: offset, count: count)
            throttle(count)
            try transport.spend(id, bytes: UInt64(count))
            try handle.write(contentsOf: data)
            offset += UInt64(count)
            if progress(offset) == .stop { throw DeviceError.cancelled }
        }
    }

    func upload(
        from url: URL, name: String, size: UInt64, modified: Date?, storageID: UInt32, parent: ObjectID,
        progress: (UInt64) -> TransferDirective
    ) throws -> ObjectInfo {
        try check()
        let localParent = inward(parent)
        let stored = transport.contentStore.appendingPathComponent(UUID().uuidString)
        // Make the object first, as a phone does, so an interrupted upload leaves a partial file behind.
        let objectID: ObjectID = try transport.withPhone(id) { phone in
            guard let storage = phone.storages.firstIndex(where: { $0.id == storageID }) else { throw DeviceError.notFound }
            guard phone.storages[storage].free >= size else { throw DeviceError.phoneFull }
            let newID = phone.nextID
            phone.nextID += 1
            let parentID: ObjectID = localParent == .storageRoot ? 0 : localParent
            let info = ObjectInfo(id: newID, parentID: parentID, storageID: storageID, name: name, size: 0, modified: modified ?? Date(), isFolder: false)
            phone.nodes[newID] = FixtureTransport.Node(info: info, storedFile: stored, seed: 0)
            if parentID == 0 { phone.roots[storageID, default: []].append(newID) } else { phone.nodes[parentID]?.children.append(newID) }
            return newID
        }
        FileManager.default.createFile(atPath: stored.path, contents: nil)
        let input = try FileHandle(forReadingFrom: url)
        let output = try FileHandle(forWritingTo: stored)
        defer {
            try? input.close()
            try? output.close()
        }
        var sent: UInt64 = 0
        func record() throws {
            try transport.withPhone(id) { phone in phone.nodes[objectID]?.info.size = sent }
        }
        while sent < size {
            let chunk = try input.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            throttle(chunk.count)
            do {
                try transport.spend(id, bytes: UInt64(chunk.count))
            } catch {
                throw error
            }
            try output.write(contentsOf: chunk)
            sent += UInt64(chunk.count)
            try record()
            if progress(sent) == .stop {
                throw DeviceError.cancelled
            }
        }
        return try transport.withPhone(id) { phone in
            if let storage = phone.storages.firstIndex(where: { $0.id == storageID }) {
                phone.storages[storage].free -= min(phone.storages[storage].free, sent)
            }
            guard let node = phone.nodes[objectID] else { throw DeviceError.notFound }
            return outward(node.info)
        }
    }

    func makeFolder(named name: String, storageID: UInt32, parent: ObjectID) throws -> ObjectInfo {
        try check()
        pause(transport.timing(id).operation)
        let localParent = inward(parent)
        return try transport.withPhone(id) { phone in
            let parentID: ObjectID = localParent == .storageRoot ? 0 : localParent
            let siblings = parentID == 0 ? phone.roots[storageID] ?? [] : phone.nodes[parentID]?.children ?? []
            if siblings.contains(where: { phone.nodes[$0]?.info.name.caseInsensitiveCompare(name) == .orderedSame }) {
                throw DeviceError.failed("“\(name)” already exists.")
            }
            let newID = phone.nextID
            phone.nextID += 1
            let info = ObjectInfo(id: newID, parentID: parentID, storageID: storageID, name: name, size: 0, modified: Date(), isFolder: true)
            phone.nodes[newID] = FixtureTransport.Node(info: info, seed: 0)
            if parentID == 0 { phone.roots[storageID, default: []].append(newID) } else { phone.nodes[parentID]?.children.append(newID) }
            return outward(info)
        }
    }

    func rename(_ objectID: ObjectID, to name: String) throws {
        try check()
        pause(transport.timing(id).operation)
        let local = inward(objectID)
        try transport.withPhone(id) { phone in
            guard let node = phone.nodes[local] else { throw DeviceError.notFound }
            let parent = node.info.parentID
            let siblings = parent == 0 ? phone.roots[node.info.storageID] ?? [] : phone.nodes[parent]?.children ?? []
            if siblings.contains(where: { $0 != local && phone.nodes[$0]?.info.name.caseInsensitiveCompare(name) == .orderedSame }) {
                throw DeviceError.failed("“\(name)” already exists.")
            }
            phone.nodes[local]?.info.name = name
        }
    }

    func delete(_ objectID: ObjectID) throws {
        try check()
        pause(transport.timing(id).operation)
        let local = inward(objectID)
        try transport.withPhone(id) { phone in
            guard let node = phone.nodes[local] else { throw DeviceError.notFound }
            var freed: UInt64 = 0
            var pending = [local]
            while let next = pending.popLast() {
                if let removed = phone.nodes.removeValue(forKey: next) {
                    freed += removed.info.size
                    pending.append(contentsOf: removed.children)
                    if let stored = removed.storedFile { try? FileManager.default.removeItem(at: stored) }
                }
            }
            if node.info.parentID == 0 {
                phone.roots[node.info.storageID]?.removeAll { $0 == local }
            } else {
                phone.nodes[node.info.parentID]?.children.removeAll { $0 == local }
            }
            if let storage = phone.storages.firstIndex(where: { $0.id == node.info.storageID }) {
                phone.storages[storage].free += freed
            }
        }
    }

    func thumbnail(_ objectID: ObjectID) throws -> Data? {
        try check()
        pause(transport.timing(id).thumbnail)
        let node = try node(objectID)
        guard node.info.kind == .image, node.storedFile == nil else { return nil }
        return FixtureContent.photo(seed: node.seed, width: 240, height: 180, date: nil)
    }

    func close() {
        closed = true
    }
}
