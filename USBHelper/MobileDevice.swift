import Foundation
import CoreFoundation
import Darwin

// Used by the single-operation USB helper only. The main app imposes a time
// limit on the helper, including synchronous calls into MobileDevice.
private typealias Handle = UnsafeRawPointer

private struct USBAPI {
    typealias DeviceCall = @convention(c) (Handle) -> Int32
    typealias DeviceList = @convention(c) () -> Unmanaged<CFArray>?
    typealias CopyID = @convention(c) (Handle) -> Unmanaged<CFString>?
    typealias CopyValue = @convention(c) (Handle, CFString?, CFString) -> Unmanaged<CFTypeRef>?
    typealias Start = @convention(c) (Handle, CFString, CFDictionary?, UnsafeMutablePointer<Handle?>) -> Int32
    typealias Send = @convention(c) (Handle, UnsafeRawPointer, Int) -> Int
    typealias Receive = @convention(c) (Handle, UnsafeMutableRawPointer, Int) -> Int
    typealias Invalidate = @convention(c) (Handle) -> Void

    let devices: DeviceList
    let identifier: CopyID
    let interface: DeviceCall
    let connect: DeviceCall
    let paired: DeviceCall
    let validate: DeviceCall
    let start: DeviceCall
    let value: CopyValue
    let stop: DeviceCall
    let disconnect: DeviceCall
    let openService: Start
    let send: Send
    let receive: Receive
    let invalidate: Invalidate

    init() throws {
        // Keep the framework loaded until process exit. No PATH lookup,
        // bundled framework, user-selected library or fallback transport.
        let flags = RTLD_NOW | RTLD_LOCAL | RTLD_FIRST
        guard let library = dlopen("/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice", flags)
                ?? dlopen("/Library/Apple/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice", flags)
        else { throw USBFault.unsupported }
        func required<F>(_ symbol: String) throws -> F {
            guard let address = dlsym(library, symbol) else { throw USBFault.unsupported }
            return unsafeBitCast(address, to: F.self)
        }
        devices = try required("AMDCreateDeviceList")
        identifier = try required("AMDeviceCopyDeviceIdentifier")
        interface = try required("AMDeviceGetInterfaceType")
        connect = try required("AMDeviceConnect")
        paired = try required("AMDeviceIsPaired")
        validate = try required("AMDeviceValidatePairing")
        start = try required("AMDeviceStartSession")
        value = try required("AMDeviceCopyValue")
        stop = try required("AMDeviceStopSession")
        disconnect = try required("AMDeviceDisconnect")
        openService = try required("AMDeviceSecureStartService")
        send = try required("AMDServiceConnectionSend")
        receive = try required("AMDServiceConnectionReceive")
        invalidate = try required("AMDServiceConnectionInvalidate")
    }

    func usbID(_ device: Handle) -> String? {
        guard interface(device) == 1, let id = identifier(device)?.takeRetainedValue() else { return nil }
        return MobileDevice.canonical(id as String)
    }

    func field(_ device: Handle, _ key: String) -> String? {
        value(device, nil, key as CFString)?.takeRetainedValue() as? String
    }
}

enum MobileDevice {
    private static let symbols = Result { try USBAPI() }

    static func check() throws { _ = try symbols.get() }

    fileprivate static func canonical(_ text: String) -> String? {
        let raw = Array(text.utf8)
        guard raw.count == 40 || raw.count == 24 || (raw.count == 25 && raw[8] == 45) else { return nil }
        var hex = raw
        if hex.count == 25 { hex.remove(at: 8) }
        guard hex.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              hex.contains(where: { $0 != 48 }) else { return nil }
        if hex.count == 24 { hex.insert(45, at: 8) }
        return String(decoding: hex, as: UTF8.self).lowercased()
    }

    // Handles in the CFArray are borrowed. Keep it alive through the last
    // service teardown and disconnect, including on errors.
    private static func discover<T>(_ body: (USBAPI, [String: Handle]) throws -> T) throws -> T {
        let api = try symbols.get()
        guard let list = api.devices()?.takeRetainedValue() else { return try body(api, [:]) }
        return try withExtendedLifetime(list) {
            let count = CFArrayGetCount(list)
            guard count <= 256 else { throw USBFault.device }
            var attached = [String: Handle]()
            for index in 0..<count {
                guard let device = CFArrayGetValueAtIndex(list, index),
                      let id = api.usbID(device) else { continue }
                guard attached[id] == nil else { throw USBFault.device }
                attached[id] = device
            }
            return try body(api, attached)
        }
    }

    static func devices() throws -> [Phone] {
        try discover { api, attached in
            var phones = [Phone]()
            var problem: USBFault?
            for (id, device) in attached {
                do {
                    let phone = try session(api, device, id) { $0.phone }
                    phones.append(phone)
                } catch USBFault.incompatible {
                    continue // iPad, Apple TV or a different product family
                } catch let error as USBFault {
                    problem = error
                }
            }
            if phones.isEmpty, let problem { throw problem }
            return phones.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        }
    }

    static func withPhone<T>(_ id: String, body: (ConnectedPhone) throws -> T) throws -> T {
        guard let target = canonical(id) else { throw USBFault.device }
        return try discover { api, attached in
            guard let device = attached[target] else { throw USBFault.disconnected }
            return try session(api, device, target, body)
        }
    }

    private static func session<T>(_ api: USBAPI, _ device: Handle, _ id: String,
                                   _ body: (ConnectedPhone) throws -> T) throws -> T {
        guard api.usbID(device) == id, api.connect(device) == 0 else { throw USBFault.disconnected }
        defer { _ = api.disconnect(device) }
        guard api.paired(device) == 1, api.validate(device) == 0,
              api.start(device) == 0 else { throw USBFault.trust }
        defer { _ = api.stop(device) }
        guard api.usbID(device) == id, let serial = api.field(device, "UniqueDeviceID"),
              canonical(serial) == id else { throw USBFault.device }
        guard let model = api.field(device, "ProductType"), model.hasPrefix("iPhone"),
              (7...32).contains(model.utf8.count), model.dropFirst(6).allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "," })
        else { throw USBFault.incompatible }
        let name = String((api.field(device, "DeviceName") ?? "").unicodeScalars.prefix(96).filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        let phone = Phone(id: id, name: name.isEmpty ? model : name, model: model)
        let connection = ConnectedPhone(phone, api, device)
        defer { connection.finish() }
        return try body(connection)
    }
}

final class ConnectedPhone {
    let phone: Phone
    private let api: USBAPI
    private var device: Handle?
    private var channels = [ServiceStream]()

    fileprivate init(_ phone: Phone, _ api: USBAPI, _ device: Handle) {
        self.phone = phone
        self.api = api
        self.device = device
    }

    func service(_ name: String) throws -> USBStream {
        guard name == "com.apple.afc" || name == "com.apple.mobile.installation_proxy" else {
            throw USBFault.denied
        }
        guard let device, api.usbID(device) == phone.id else { throw USBFault.disconnected }
        var result: Handle?
        guard api.openService(device, name as CFString, nil, &result) == 0,
              let result else { throw USBFault.service }
        let stream = ServiceStream(result, api)
        channels.append(stream)
        guard api.usbID(device) == phone.id else {
            stream.close()
            throw USBFault.disconnected
        }
        return stream
    }

    fileprivate func finish() {
        device = nil
        for channel in channels { channel.close() }
        channels.removeAll()
    }
}

private final class ServiceStream: USBStream {
    private var connection: Handle?
    private let api: USBAPI
    private static let limit = 16 * 1024 * 1024
    private static let chunk = 64 * 1024

    init(_ connection: Handle, _ api: USBAPI) {
        self.connection = connection
        self.api = api
    }

    func write(_ data: Data) throws {
        guard let connection else { throw USBFault.disconnected }
        guard data.count <= Self.limit else { throw USBFault.invalid }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let size = min(Self.chunk, raw.count - offset)
                let n = api.send(connection, base.advanced(by: offset), size)
                guard n > 0, n <= size else { throw USBFault.disconnected }
                offset += n
            }
        }
    }

    func read(_ count: Int) throws -> Data {
        guard let connection else { throw USBFault.disconnected }
        guard (0...Self.limit).contains(count) else { throw USBFault.response }
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < count {
                let size = min(Self.chunk, count - offset)
                let n = api.receive(connection, base.advanced(by: offset), size)
                guard n > 0, n <= size else { throw USBFault.disconnected }
                offset += n
            }
        }
        return data
    }

    func close() {
        guard let connection else { return }
        self.connection = nil
        api.invalidate(connection)
        Unmanaged<CFTypeRef>.fromOpaque(connection).release()
    }

    deinit { close() }
}
