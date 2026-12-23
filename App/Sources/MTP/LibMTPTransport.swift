import CLibMTP
import Foundation
import IOKit
import IOKit.usb
import os
import Synchronization
import TetherfileCore

/// Real phones over USB: libmtp (MTP) on libusb, both LGPL and dynamically linked. Plug and unplug come from
/// IOKit notifications, so a phone appears as soon as macOS has enumerated it, with no polling.
///
/// libmtp could later be replaced by a Swift implementation on IOUSBHost behind the same `DeviceTransport`.
final class LibMTPTransport: DeviceTransport, @unchecked Sendable {
    private struct Known: @unchecked Sendable {
        var descriptor: DeviceDescriptor
        var availability: DeviceAvailability
        var raw: LIBMTP_raw_device_t?
    }

    private let state = Mutex<[DeviceID: Known]>([:])
    private let listeners = Mutex<[UUID: AsyncStream<DeviceEvent>.Continuation]>([:])
    private let queue = DispatchQueue(label: "com.macloving.tetherfile.usb")
    private var notificationPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pendingScan: DispatchWorkItem?
    static let log = Logger(subsystem: "com.macloving.tetherfile", category: "usb")

    init() {
        LIBMTP_Init()
        queue.async { self.startNotifications() }
    }

    // MARK: - DeviceTransport

    func events() -> AsyncStream<DeviceEvent> {
        let (stream, continuation) = AsyncStream<DeviceEvent>.makeStream()
        let id = UUID()
        let present = state.withLock { $0.values.map { ($0.descriptor, $0.availability) } }
        for (descriptor, availability) in present { continuation.yield(.attached(descriptor, availability)) }
        listeners.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.listeners.withLock { $0[id] = nil } }
        return stream
    }

    func open(_ id: DeviceID) throws -> any DeviceConnection {
        guard let known = state.withLock({ $0[id] }) else { throw DeviceError.disconnected }
        guard known.availability == .fileTransfer, var raw = known.raw else { throw DeviceError.noFileTransferMode }
        guard let device = LIBMTP_Open_Raw_Device_Uncached(&raw) else {
            // Tell "someone else has it" apart from other failures, so the interface can say what to do.
            if Self.interfaceIsHeldElsewhere(bus: raw.bus_location, address: raw.devnum) { throw DeviceError.busy }
            throw DeviceError.failed("Tetherfile couldn't start a file transfer session with the phone. Unplug it and plug it in again.")
        }
        LIBMTP_Clear_Errorstack(device)
        var descriptor = known.descriptor
        if let model = Self.take(LIBMTP_Get_Modelname(device)), !model.isEmpty { descriptor.model = model }
        if let maker = Self.take(LIBMTP_Get_Manufacturername(device)), !maker.isEmpty { descriptor.manufacturer = maker }
        if let friendly = Self.take(LIBMTP_Get_Friendlyname(device)), !friendly.isEmpty { descriptor.friendlyName = friendly }
        if let serial = Self.take(LIBMTP_Get_Serialnumber(device)), !serial.isEmpty { descriptor.serial = serial }
        let capabilities = DeviceCapabilities(
            partialRead: LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_GetPartialObject) != 0,
            thumbnails: true
        )
        return LibMTPConnection(transport: self, id: id, device: device, descriptor: descriptor, capabilities: capabilities)
    }

    func isPresent(_ id: DeviceID) -> Bool { state.withLock { $0[id] != nil } }

    // MARK: - Finding devices

    private func startNotifications() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notificationPort = port
        IONotificationPortSetDispatchQueue(port, queue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            // Drain the iterator (required to re-arm the notification), then rescan.
            while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
            guard let refcon else { return }
            Unmanaged<LibMTPTransport>.fromOpaque(refcon).takeUnretainedValue().scheduleScan()
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let matching = IOServiceMatching("IOUSBHostDevice")
            if IOServiceAddMatchingNotification(port, type, matching, callback, context, &iterator) == KERN_SUCCESS {
                while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
                iterators.append(iterator)
            }
        }
        scan()
    }

    /// Plugging a phone in fires several notifications as its interfaces appear; scan once they settle.
    private func scheduleScan() {
        pendingScan?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        pendingScan = work
        queue.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func scan() {
        let usb = Self.usbDevices()
        var rawList: UnsafeMutablePointer<LIBMTP_raw_device_t>?
        var count: Int32 = 0
        let result = LIBMTP_Detect_Raw_Devices(&rawList, &count)
        var raws: [LIBMTP_raw_device_t] = []
        if result == LIBMTP_ERROR_NONE, let rawList {
            raws = (0..<Int(count)).map { rawList[$0] }
        }
        // rawList is freed below, after its device entries' strings have been copied.

        var found: [DeviceID: Known] = [:]
        var mtpLocations = Set<String>()
        for raw in raws {
            let match = usb.first { $0.busNumber == raw.bus_location && $0.address == raw.devnum }
            let id = match?.deviceID ?? DeviceID("usb-\(raw.bus_location)-\(raw.devnum)")
            mtpLocations.insert(match?.locationKey ?? id.raw)
            let descriptor = DeviceDescriptor(
                id: id, vendorID: raw.device_entry.vendor_id, productID: raw.device_entry.product_id,
                manufacturer: match?.vendorName ?? raw.device_entry.vendor.map { String(cString: $0) } ?? "",
                model: match?.productName ?? raw.device_entry.product.map { String(cString: $0) } ?? "",
                serial: match?.serial
            )
            found[id] = Known(descriptor: descriptor, availability: .fileTransfer, raw: raw)
        }
        free(rawList)
        // An Android phone without a file-transfer interface is set to "Charging only".
        for device in usb where AndroidVendors.ids.contains(device.vendorID) && !mtpLocations.contains(device.locationKey) && !device.hasStillImageInterface {
            let descriptor = DeviceDescriptor(id: device.deviceID, vendorID: device.vendorID, productID: device.productID,
                                              manufacturer: device.vendorName ?? "", model: device.productName ?? "", serial: device.serial)
            found[device.deviceID] = Known(descriptor: descriptor, availability: .chargingOnly, raw: nil)
        }

        let (gone, added): ([DeviceID], [Known]) = state.withLock { known in
            let gone = known.keys.filter { key in found[key] == nil || found[key]?.availability != known[key]?.availability }
            let added = found.filter { key, value in known[key] == nil || known[key]?.availability != value.availability }.map(\.value)
            known = found
            return (gone, added)
        }
        for id in gone { broadcast(.detached(id)) }
        for device in added { broadcast(.attached(device.descriptor, device.availability)) }
        if !gone.isEmpty || !added.isEmpty {
            Self.log.info("USB scan: \(found.count, privacy: .public) device(s), \(added.count, privacy: .public) new, \(gone.count, privacy: .public) gone")
        }
    }

    private func broadcast(_ event: DeviceEvent) {
        let targets = listeners.withLock { Array($0.values) }
        targets.forEach { $0.yield(event) }
    }

    // MARK: - IOKit

    struct USBDevice {
        var vendorID: UInt16
        var productID: UInt16
        var locationID: UInt32
        var address: UInt8
        var vendorName: String?
        var productName: String?
        var serial: String?
        var hasStillImageInterface: Bool

        var busNumber: UInt32 { locationID >> 24 }
        var locationKey: String { "loc-\(String(locationID, radix: 16))" }
        var deviceID: DeviceID {
            if let serial, !serial.isEmpty { return DeviceID("\(String(vendorID, radix: 16))-\(serial)") }
            return DeviceID(locationKey)
        }
    }

    static func usbDevices() -> [USBDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var devices: [USBDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func number(_ key: String) -> Int? {
                (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
            }
            func text(_ key: String) -> String? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            }
            guard let vendor = number("idVendor"), let product = number("idProduct") else { continue }
            var stillImage = false
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS {
                while case let child = IOIteratorNext(children), child != 0 {
                    let cls = (IORegistryEntryCreateCFProperty(child, "bInterfaceClass" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
                    let name = IORegistryEntryCreateCFProperty(child, "USB Interface Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                    if cls == 6 || name?.uppercased().contains("MTP") == true { stillImage = true }
                    IOObjectRelease(child)
                }
                IOObjectRelease(children)
            }
            devices.append(USBDevice(
                vendorID: UInt16(vendor), productID: UInt16(product),
                locationID: UInt32(truncatingIfNeeded: number("locationID") ?? 0), address: UInt8(truncatingIfNeeded: number("USB Address") ?? 0),
                vendorName: text("USB Vendor Name") ?? text("kUSBVendorString"), productName: text("USB Product Name") ?? text("kUSBProductString"),
                serial: text("USB Serial Number") ?? text("kUSBSerialNumberString"), hasStillImageInterface: stillImage
            ))
        }
        return devices
    }

    /// Whether another process (often macOS's camera import service, ptpcamerad) has claimed the phone's
    /// file-transfer interface. Checked with libusb by trying to claim it ourselves, and released at once.
    static func interfaceIsHeldElsewhere(bus: UInt32, address: UInt8) -> Bool {
        var context: OpaquePointer?
        guard libusb_init(&context) == 0 else { return false }
        defer { libusb_exit(context) }
        var list: UnsafeMutablePointer<OpaquePointer?>?
        let count = libusb_get_device_list(context, &list)
        guard count > 0, let list else { return false }
        defer { libusb_free_device_list(list, 1) }
        for index in 0..<Int(count) {
            guard let device = list[index], UInt32(libusb_get_bus_number(device)) == bus, libusb_get_device_address(device) == address else { continue }
            var handle: OpaquePointer?
            let opened = libusb_open(device, &handle)
            if opened == LIBUSB_ERROR_ACCESS.rawValue || opened == LIBUSB_ERROR_BUSY.rawValue { return true }
            guard opened == 0, let handle else { return false }
            defer { libusb_close(handle) }
            var config: UnsafeMutablePointer<libusb_config_descriptor>?
            guard libusb_get_active_config_descriptor(device, &config) == 0, let config else { return false }
            defer { libusb_free_config_descriptor(config) }
            for i in 0..<Int(config.pointee.bNumInterfaces) {
                let interface = config.pointee.interface[i]
                guard interface.num_altsetting > 0 else { continue }
                let alt = interface.altsetting[0]
                guard alt.bInterfaceClass == 6 || alt.bInterfaceClass == 0xFF else { continue }
                let claim = libusb_claim_interface(handle, Int32(alt.bInterfaceNumber))
                if claim == 0 {
                    libusb_release_interface(handle, Int32(alt.bInterfaceNumber))
                } else if claim == LIBUSB_ERROR_ACCESS.rawValue || claim == LIBUSB_ERROR_BUSY.rawValue {
                    return true
                }
            }
        }
        return false
    }

    /// Copies and frees a string libmtp allocated.
    static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }
}

/// USB vendor IDs of Android phone and tablet makers, to recognise a phone set to "Charging only".
enum AndroidVendors {
    static let ids: Set<UInt16> = [
        0x18D1, // Google
        0x04E8, // Samsung
        0x22B8, // Motorola
        0x1004, // LG
        0x0BB4, // HTC
        0x0FCE, // Sony
        0x2717, // Xiaomi
        0x2A70, // OnePlus
        0x12D1, // Huawei
        0x339B, // Honor
        0x22D9, // OPPO and realme
        0x2D95, // vivo
        0x0B05, // ASUS
        0x17EF, // Lenovo
        0x2E04, // HMD (Nokia)
        0x19D2, // ZTE
        0x2970, // Nothing
        0x2AE5, // Fairphone
        0x1BBB, // TCL and Alcatel
        0x04DD, // Sharp
        0x0482, // Kyocera
        0x2916, // Yota
        0x1949, // Amazon
    ]
}

/// One open libmtp session. Used only on the device's worker thread.
final class LibMTPConnection: DeviceConnection, @unchecked Sendable {
    let descriptor: DeviceDescriptor
    let capabilities: DeviceCapabilities
    private weak var transport: LibMTPTransport?
    private let id: DeviceID
    private var device: UnsafeMutablePointer<LIBMTP_mtpdevice_t>?

    init(transport: LibMTPTransport, id: DeviceID, device: UnsafeMutablePointer<LIBMTP_mtpdevice_t>, descriptor: DeviceDescriptor, capabilities: DeviceCapabilities) {
        self.transport = transport
        self.id = id
        self.device = device
        self.descriptor = descriptor
        self.capabilities = capabilities
    }

    deinit { close() }

    private func open() throws -> UnsafeMutablePointer<LIBMTP_mtpdevice_t> {
        guard let device else { throw DeviceError.disconnected }
        return device
    }

    /// Turns libmtp's error stack into a `DeviceError`, and clears it.
    private func failure(_ device: UnsafeMutablePointer<LIBMTP_mtpdevice_t>, _ what: String) -> DeviceError {
        defer { LIBMTP_Clear_Errorstack(device) }
        if transport?.isPresent(id) == false { return .disconnected }
        var error = LIBMTP_Get_Errorstack(device)
        var texts: [String] = []
        while let current = error {
            switch current.pointee.errornumber {
            case LIBMTP_ERROR_NO_DEVICE_ATTACHED, LIBMTP_ERROR_USB_LAYER: return .disconnected
            case LIBMTP_ERROR_CANCELLED: return .cancelled
            case LIBMTP_ERROR_STORAGE_FULL: return .phoneFull
            default: break
            }
            if let text = current.pointee.error_text { texts.append(String(cString: text)) }
            error = current.pointee.next
        }
        LibMTPTransport.log.error("\(what, privacy: .public) failed: \(texts.joined(separator: "; "), privacy: .private)")
        return .failed("The phone couldn't \(what).")
    }

    private static func object(_ file: UnsafeMutablePointer<LIBMTP_file_t>) -> ObjectInfo {
        let f = file.pointee
        return ObjectInfo(
            id: f.item_id, parentID: f.parent_id, storageID: f.storage_id,
            name: f.filename.map { String(cString: $0) } ?? "",
            size: f.filesize, modified: f.modificationdate > 0 ? Date(timeIntervalSince1970: TimeInterval(f.modificationdate)) : nil,
            isFolder: f.filetype == LIBMTP_FILETYPE_FOLDER
        )
    }

    func storages() throws -> [StorageInfo] {
        let device = try open()
        if LIBMTP_Get_Storage(device, Int32(LIBMTP_STORAGE_SORTBY_NOTSORTED)) != 0 {
            // A locked phone answers with no storage at all, or with an error.
            if transport?.isPresent(id) == false { throw DeviceError.disconnected }
            LIBMTP_Clear_Errorstack(device)
            return []
        }
        var result: [StorageInfo] = []
        var storage = device.pointee.storage
        while let current = storage {
            let s = current.pointee
            // PTP storage types: 1 fixed ROM, 2 removable ROM, 3 fixed RAM, 4 removable RAM.
            let kind: StorageKind = switch s.StorageType {
            case 2, 4: .removable
            case 1, 3: .internal
            default: .other
            }
            let name = s.StorageDescription.map { String(cString: $0) } ?? ""
            let removableByName = name.localizedCaseInsensitiveContains("sd") || name.localizedCaseInsensitiveContains("card")
            result.append(StorageInfo(id: s.id, name: name, kind: kind == .other && removableByName ? .removable : kind,
                                      capacity: s.MaxCapacity, free: s.FreeSpaceInBytes))
            storage = s.next
        }
        return result
    }

    func children(storageID: UInt32, parent: ObjectID) throws -> [ObjectInfo] {
        let device = try open()
        LIBMTP_Clear_Errorstack(device)
        var items: [ObjectInfo] = []
        var file = LIBMTP_Get_Files_And_Folders(device, storageID, parent)
        if file == nil, LIBMTP_Get_Errorstack(device) != nil { throw failure(device, "list this folder") }
        while let current = file {
            items.append(Self.object(current))
            file = current.pointee.next
            LIBMTP_destroy_file_t(current)
        }
        return items
    }

    func info(_ objectID: ObjectID) throws -> ObjectInfo {
        let device = try open()
        guard let file = LIBMTP_Get_Filemetadata(device, objectID) else {
            let error = failure(device, "read this file's details")
            throw error == .failed("The phone couldn't read this file's details.") ? DeviceError.notFound : error
        }
        defer { LIBMTP_destroy_file_t(file) }
        return Self.object(file)
    }

    func read(_ objectID: ObjectID, offset: UInt64, length: UInt32) throws -> Data {
        let device = try open()
        var buffer: UnsafeMutablePointer<UInt8>?
        var size: UInt32 = 0
        guard LIBMTP_GetPartialObject(device, objectID, offset, length, &buffer, &size) == 0 else {
            free(buffer)
            throw failure(device, "send this file")
        }
        defer { free(buffer) }
        guard let buffer else { return Data() }
        return Data(bytes: buffer, count: Int(size))
    }

    final class ProgressBox {
        let handler: (UInt64) -> TransferDirective
        init(_ handler: @escaping (UInt64) -> TransferDirective) { self.handler = handler }
    }

    private static let progressCallback: LIBMTP_progressfunc_t = { sent, _, data in
        guard let data else { return 0 }
        let box = Unmanaged<ProgressBox>.fromOpaque(data).takeUnretainedValue()
        return box.handler(sent) == .stop ? 1 : 0
    }

    func download(_ objectID: ObjectID, to url: URL, progress: (UInt64) -> TransferDirective) throws {
        let device = try open()
        try withoutActuallyEscaping(progress) { handler in
            let box = ProgressBox(handler)
            let result = url.withUnsafeFileSystemRepresentation { path in
                LIBMTP_Get_File_To_File(device, objectID, path, Self.progressCallback, Unmanaged.passUnretained(box).toOpaque())
            }
            if result != 0 { throw failure(device, "send this file") }
        }
    }

    func upload(
        from url: URL, name: String, size: UInt64, modified: Date?, storageID: UInt32, parent: ObjectID,
        progress: (UInt64) -> TransferDirective
    ) throws -> ObjectInfo {
        let device = try open()
        guard let file = LIBMTP_new_file_t() else { throw DeviceError.failed("Out of memory.") }
        defer { LIBMTP_destroy_file_t(file) }
        file.pointee.filename = strdup(name)
        file.pointee.filesize = size
        file.pointee.filetype = LIBMTP_FILETYPE_UNKNOWN
        file.pointee.parent_id = parent == .storageRoot ? 0 : parent
        file.pointee.storage_id = storageID
        file.pointee.modificationdate = time_t(modified?.timeIntervalSince1970 ?? Date().timeIntervalSince1970)
        try withoutActuallyEscaping(progress) { handler in
            let box = ProgressBox(handler)
            let result = url.withUnsafeFileSystemRepresentation { path in
                LIBMTP_Send_File_From_File(device, path, file, Self.progressCallback, Unmanaged.passUnretained(box).toOpaque())
            }
            if result != 0 { throw failure(device, "receive this file") }
        }
        // Ask the phone what it stored, so the size check uses the phone's own answer.
        return try info(file.pointee.item_id)
    }

    func makeFolder(named name: String, storageID: UInt32, parent: ObjectID) throws -> ObjectInfo {
        let device = try open()
        let newID = name.withCString { pointer in
            LIBMTP_Create_Folder(device, UnsafeMutablePointer(mutating: pointer), parent == .storageRoot ? 0 : parent, storageID)
        }
        guard newID != 0 else { throw failure(device, "make this folder") }
        return try info(newID)
    }

    func rename(_ objectID: ObjectID, to name: String) throws {
        let device = try open()
        let result = name.withCString { LIBMTP_Set_Object_Filename(device, objectID, UnsafeMutablePointer(mutating: $0)) }
        if result != 0 { throw failure(device, "rename this item") }
    }

    func delete(_ objectID: ObjectID) throws {
        let device = try open()
        if LIBMTP_Delete_Object(device, objectID) != 0 { throw failure(device, "delete this item") }
    }

    func thumbnail(_ objectID: ObjectID) throws -> Data? {
        let device = try open()
        var buffer: UnsafeMutablePointer<UInt8>?
        var size: UInt32 = 0
        guard LIBMTP_Get_Thumbnail(device, objectID, &buffer, &size) == 0, let buffer, size > 0 else {
            free(buffer)
            if transport?.isPresent(id) == false { throw DeviceError.disconnected }
            LIBMTP_Clear_Errorstack(device)
            return nil
        }
        defer { free(buffer) }
        return Data(bytes: buffer, count: Int(size))
    }

    func close() {
        if let device {
            LIBMTP_Release_Device(device)
            self.device = nil
        }
    }
}
