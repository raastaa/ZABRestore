import Foundation

// Transport doubles keep CI isolated from phones, accounts, and Apple services.
private struct USBTestError: Error {
    let detail: String
    init(_ detail: String) { self.detail = detail }
}

private final class Wire: USBStream {
    var input = Data()
    var sent = [Data]()
    var closed = false

    func write(_ data: Data) throws {
        guard !closed else { throw USBFault.disconnected }
        sent.append(data)
    }
    func read(_ count: Int) throws -> Data {
        guard !closed, input.count >= count else { throw USBFault.disconnected }
        let data = Data(input.prefix(count))
        input.removeFirst(count)
        return data
    }
    func close() { closed = true }
    func reply(_ value: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        input.append(withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) })
        input.append(data)
    }
    func ack(_ sequence: UInt64, _ op: UInt64 = 1, _ status: UInt64 = 0) {
        input.append(Data("CFA6LPAA".utf8))
        for word in [48, 48, sequence, op, status] {
            input.append(withUnsafeBytes(of: word.littleEndian) { Data($0) })
        }
    }
    func command() throws -> [String: Any] {
        guard sent.count == 1, let msg = sent.first, msg.count > 4,
              msg.prefix(4).reduce(0, { ($0 << 8) | Int($1) }) == msg.count - 4,
              let dict = try PropertyListSerialization.propertyList(from: Data(msg.dropFirst(4)), format: nil) as? [String: Any]
        else { throw USBTestError("Unexpected request") }
        return dict
    }
}

func runUSBChecks() throws {
    func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw USBTestError(why) }
    }
    func reject(_ fault: USBFault, _ work: () throws -> Void) throws {
        do { try work() }
        catch let actual as USBFault where actual == fault {
            try check(!actual.localizedDescription.contains("PRIVATE"), "Device diagnostics leaked")
            return
        }
        throw USBTestError("Expected fault " + fault.rawValue)
    }

    let a = "00008103-00123456789abcde"
    let b = String(repeating: "f", count: 40)
    let phone = Phone(id: a, name: "Мой телефон", model: "iPhone14,8")
    let request = USBRequest(action: .inventory, target: a)
    try check(phone.valid && Phone.validID(b), "Supported device IDs")
    for id in [String(repeating: "0", count: 40), "0xAB", "", "--device", a + "\n", b + "1", "../" + a] {
        try reject(.device) { try USBRequest(action: .inventory, target: id).validate() }
    }
    try reject(.device) { _ = try USBResult(action: .inventory, target: b, apps: []).verified(for: request) }
    try reject(.device) { _ = try USBResult(action: .devices, phones: [phone, phone]).verified(for: .init(action: .devices)) }
    try reject(.device) { _ = try USBResult(action: .devices, phones: [Phone(id: b, name: "Я", model: "iPad7,4")]).verified(for: .init(action: .devices)) }
    try reject(.response) { _ = try USBResult(action: .inventory, target: a).verified(for: request) }
    try reject(.invalid) { try USBRequest(action: .install, target: a, bundle: "../x", digest: "bad").validate() }
    try reject(.invalid) { try USBRequest(action: .devices, target: b).validate() }
    let bundle = "org.demo.test"
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let pending = USBRequest(action: .install, target: a, bundle: bundle, digest: digest)
    try reject(.response) {
        _ = try USBResult(action: .install, target: a, installedBundle: "wrong.app").verified(for: pending)
    }

    let list = Wire()
    try list.reply(["Status": "BrowsingApplications", "CurrentIndex": 0, "CurrentAmount": 1, "Total": 2,
                    "CurrentList": [["CFBundleIdentifier": bundle, "CFBundleName": "А", "CFBundleVersion": "5", "Account": "PRIVATE"]]])
    try list.reply(["Status": "BrowsingApplications", "CurrentIndex": 1, "CurrentAmount": 1, "Total": 2,
                    "CurrentList": [["CFBundleIdentifier": "org.demo.two"]]])
    try list.reply(["Status": "Complete"])
    let apps = try Installation(list).inventory()
    try check(apps.count == 2 && apps.contains(AppEntry(name: "А", bundleID: bundle, version: "5")), "USB list pages")
    let browse = try list.command()
    try check(browse["Command"] as? String == "Browse" && list.closed, "List operation")
    try check(!(String(decoding: try Inventory.export(apps), as: UTF8.self)).contains("PRIVATE"), "Unexpected exported device fields")
    let fresh = Wire()
    try fresh.reply(["Status": "Complete"])
    try check(try Installation(fresh).inventory().isEmpty, "Fresh phone")
    let partial = Wire()
    try partial.reply(["Status": "Complete", "Total": 5, "CurrentList": []])
    try reject(.response) { _ = try Installation(partial).inventory() }
    let malformed = Wire()
    malformed.input = Data([255, 255, 255, 255])
    try reject(.response) { _ = try Installation(malformed).inventory() }
    let busy = Wire()
    try busy.reply(["Status": "Complete", "LookupResult": [bundle: ["CFBundleIdentifier": bundle]]])
    try reject(.existing) { try Installation(busy).requireAbsent(bundle) }
    let absent = Wire()
    try absent.reply(["Status": "Complete", "LookupResult": [String: String]()])
    try Installation(absent).requireAbsent(bundle)
    try check(try absent.command()["Command"] as? String == "Lookup", "Fresh lookup")
    let unknown = Wire()
    try unknown.reply(["Status": "Complete"])
    try reject(.response) { try Installation(unknown).requireAbsent(bundle) }

    let proxy = Wire()
    let path = "PublicStaging/ZAB-" + UUID().uuidString + ".ipa"
    let data = Data([8, 7, 6])
    let options: [String: Any] = ["CFBundleIdentifier": bundle, "ApplicationSINF": data, "iTunesMetadata": data]
    try proxy.reply(["Status": "Installing", "PercentComplete": 72])
    try proxy.reply(["Status": "Complete"])
    try Installation(proxy).install(path: path, options: options)
    let command = try proxy.command()
    let attached = command["ClientOptions"] as? [String: Any]
    try check(command["Command"] as? String == "Install" && command["PackagePath"] as? String == path &&
              attached?["ApplicationSINF"] as? Data == data && attached?["iTunesMetadata"] as? Data == data, "Original Store records")
    try reject(.invalid) { try Installation(Wire()).install(path: "../file.ipa", options: options) }
    let denied = Wire()
    try denied.reply(["Status": "Complete", "Error": "ApplicationVerificationFailed", "ErrorDescription": "PRIVATE"])
    try reject(.denied) { try Installation(denied).install(path: path, options: options) }
    let unfinished = Wire()
    try unfinished.reply(["Status": "Installing"])
    try reject(.disconnected) { try Installation(unfinished).install(path: path, options: options) }

    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("abc".utf8).write(to: file)
    func mock() -> Wire {
        let w = Wire()
        w.ack(1, 1, 16)  // PublicStaging already exists
        w.ack(2, 14, 77) // open
        w.ack(3)          // write
        w.ack(4)          // close
        w.ack(5)          // remove exactly the staged file
        return w
    }
    var submitted = 0
    let upload = mock()
    try Staging(upload).upload(file, digest: digest) { destination in
        submitted += 1
        try check(destination.hasPrefix("PublicStaging/ZAB-") && destination.hasSuffix(".ipa"), "Private staging path")
    }
    try check(upload.closed && upload.sent.count == 6 && upload.sent[3] == Data("abc".utf8), "Transfer and cleanup")
    try check(upload.sent[2].prefix(8) == Data("CFA6LPAA".utf8) && upload.sent[2][8] == 51 && upload.sent[2][16] == 48 &&
              upload.sent[2][32] == 16 && upload.sent[2][40] == 77 && upload.sent[5][32] == 8 &&
              upload.sent[5].dropFirst(40) == upload.sent[1].dropFirst(48), "Framing and unique removal")
    let corrupt = mock()
    try reject(.invalid) { try Staging(corrupt).upload(file, digest: "changed") { _ in submitted += 1 } }
    try check(corrupt.sent.last?[32] == 8, "Cleanup on digest mismatch")
    let full = Wire()
    full.ack(1)
    full.ack(2, 14, 1)
    full.ack(3, 1, 18)
    full.ack(4)
    full.ack(5)
    try reject(.space) { try Staging(full).upload(file, digest: digest) { _ in submitted += 1 } }
    let unexpected = Wire()
    unexpected.ack(9)
    try reject(.transfer) { try Staging(unexpected).upload(file, digest: digest) { _ in submitted += 1 } }
    try check(submitted == 1, "No install before a successful transfer")
}
