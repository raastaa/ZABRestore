import Foundation

private struct InventoryCheckFailed: Error, CustomStringConvertible {
    let description: String
}

func runInventoryChecks() throws {
    func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw InventoryCheckFailed(description: message) }
    }
    func mustFail(_ message: String, action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw InventoryCheckFailed(description: message)
    }
    func plist(_ object: Any, _ format: PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: format, options: 0)
    }
    func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent("InventoryChecks-" + UUID().uuidString)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: scratch) }
    let info = scratch.appendingPathComponent("Info.plist")
    let file = scratch.appendingPathComponent("apps.json")
    let testMail = "ignore@example.invalid"
    let testUDID = "00112233-0011223344556677"
    let nested = try plist(["itemName": "Банк", "bundleShortVersionString": "1.22",
                            "bundleVersion": "55042", "appleId": testMail])
    let sample: [String: Any] = [
        "Unique Identifier": testUDID, "Device Name": "Private Phone",
        "Installed Applications": ["test.bank", "test.basic", "TEST.BASIC", "bad/id", "test.broken"],
        "Applications": [
            "test.bank": ["iTunesMetadata": nested, "PlaceholderIcon": Data([0, 1])],
            "test.broken": ["iTunesMetadata": Data([1, 2, 3])],
            "test.extra": ["iTunesMetadata": ["itemName": "Extra", "bundleVersion": "4"]]
        ] as [String: Any]
    ]
    let bank = AppEntry(name: "Банк", bundleID: "test.bank", version: "1.22")
    let original = try plist(sample, .xml)
    try original.write(to: info)
    let backup = try Inventory.read(info)
    try check(backup.count == 4 && backup.contains(bank), "Finder metadata and duplicate IDs")
    try check(backup.contains(AppEntry(name: "Extra", bundleID: "test.extra", version: "4")), "Embedded metadata")
    try check(backup.contains(AppEntry(name: "test.broken", bundleID: "test.broken", version: "")), "Partial plist")
    try check(try Data(contentsOf: info) == original, "Source file changed")

    try plist(["Installed Applications": ["test.basic"]]).write(to: info)
    try check(try Inventory.read(info).first?.bundleID == "test.basic", "List-only backup")
    try plist(["Applications": ["test.bank": ["iTunesMetadata": nested]]]).write(to: info)
    try check(try Inventory.read(info) == [bank], "Map-only backup")
    try plist(["Device Name": "Private Phone"]).write(to: info)
    try mustFail("Unrelated plist accepted") { _ = try Inventory.read(info) }

    let exported = try Inventory.export(backup + [bank])
    let text = String(decoding: exported, as: UTF8.self)
    try check(![testMail, testUDID, "Private Phone"].contains(where: { text.contains($0) }), "Private metadata leaked")
    let rows = try JSONSerialization.jsonObject(with: exported) as? [[String: String]]
    try check(rows?.allSatisfy { Set($0.keys) == Set(["name", "bundleID", "version"]) } == true, "Unexpected keys")
    try exported.write(to: file)
    try check(try Inventory.read(file) == backup, "JSON round trip")
    let link = scratch.appendingPathComponent("linked.json")
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    try mustFail("Followed a symlink") { _ = try Inventory.read(link) }
    try json([["bundleID": "test.z", "name": "Zed"], ["bundleID": "test.a", "name": "Alpha"],
              ["bundleID": "test.secret", "name": testMail, "version": testUDID]]).write(to: file)
    let manual = try Inventory.read(file)
    try check(manual.first?.name == "Alpha", "Sort by name")
    try check(manual.contains(AppEntry(name: "test.secret", bundleID: "test.secret", version: "")), "Private fields")
    try json([["bundleID": "../bad"]]).write(to: file)
    try mustFail("Malformed identifiers accepted") { _ = try Inventory.read(file) }
    try json(Array(repeating: "test.app", count: 10_001)).write(to: file)
    try mustFail("Row limit ignored") { _ = try Inventory.read(file) }
    try mustFail("Directory accepted") { _ = try Inventory.read(scratch) }
    try mustFail("Remote URL accepted") { _ = try Inventory.read(URL(string: "https://example.invalid/file.json")!) }
}
