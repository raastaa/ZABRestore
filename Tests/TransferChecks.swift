import Foundation

func runTransferChecks() throws {
    enum Failure: Error { case unexpected(String) }
    func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure.unexpected(message) }
    }
    func reject(_ message: String, _ body: () throws -> Void) throws {
        do { try body() } catch { return }
        throw Failure.unexpected(message)
    }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
    defer { try? FileManager.default.removeItem(at: file) }
    // Fixtures in this suite only model files already inspected. No USB access.
    try Data("abc".utf8).write(to: file)
    let hash = try PackageInspector.digest(file)
    try require(hash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "Digest")
    let phone = Phone(id: "00008030-00123456789ABCDE", name: "Test", model: "iPhone")
    let item = LocalPackage(url: file, name: "Demo", bundleID: "org.demo.app", version: "1",
                            minimumOS: nil, sha256: hash, bytes: 3)
    let sameTitle = AppEntry(name: "Demo", bundleID: "org.demo.other", version: "3")
    let desired = AppEntry(name: "Исходное", bundleID: "org.demo.App", version: "1")
    let target = Snapshot(title: "Test", apps: [sameTitle], phone: phone)
    let source = Snapshot(title: "Test", apps: [sameTitle, desired], phone: nil)
    let diff = Difference(old: source, new: target, packages: [item])
    try require(diff.missing.first?.packages == [item] && diff.common == 1, "Bundle identifier matching")
    try require(Difference.search("исход", desired.name, desired.bundleID), "Russian search")
    let batch = try Batch(source: source, target: target, packages: [item])
    try require(batch.destination == phone, "Destination")
    try reject("Same device") { _ = try Batch(source: target, target: target, packages: [item]) }
    try reject("File instead of phone") { _ = try Batch(source: nil, target: source, packages: [item]) }
    try reject("Ambiguous package") { _ = try Batch(source: source, target: target, packages: [item, item]) }
    try reject("Empty queue") { _ = try Batch(source: nil, target: target, packages: []) }
    try reject("Existing app") {
        let exists = Snapshot(title: "Test", apps: [desired], phone: phone)
        _ = try Batch(source: nil, target: exists, packages: [item])
    }
    let automatic = try Batch.downloads(source: nil, target: target, saved: [item], requested: 2)
    try require(automatic.packages == [item] && automatic.failedCount == 1 && automatic.skipCount == 0, "Automatic queue")
    let second = LocalPackage(url: file, name: "Two", bundleID: "org.demo.two", version: "1",
                              minimumOS: nil, sha256: hash, bytes: 3)
    let already = Snapshot(title: "Test", apps: [desired], phone: phone)
    try reject("All already installed") { _ = try Batch.downloads(source: nil, target: already, saved: [item], requested: 1) }
    try reject("Duplicate downloads") { _ = try Batch.downloads(source: nil, target: target, saved: [item, item], requested: 2) }
    try reject("No USB device") { _ = try Batch.downloads(source: nil, target: source, saved: [item], requested: 1) }
    let duplicates = try Batch.downloads(source: nil, target: target, saved: [item, second, item], requested: 4)
    try require(duplicates.packages == [second] && duplicates.failedCount == 1 && duplicates.skipCount == 2, "Skip ambiguous versions")
    let existing = try Batch.downloads(source: nil, target: already, saved: [item, second], requested: 2)
    try require(existing.packages == [second] && existing.skipCount == 1, "Exclude existing app")
    try reject("Same USB phone with a different identifier case") {
        let upper = Phone(id: phone.id.lowercased(), name: "Other name", model: phone.model)
        _ = try Batch.downloads(source: Snapshot(title: "old", apps: [], phone: upper), target: target, saved: [item], requested: 1)
    }
    var staged: URL?
    var live: [AppEntry] = []
    let outcome = try Transfer.install(item, destination: phone, list: { _ in live }, send: { url, chosen in
        try require(chosen == phone && url != file, "Staging")
        staged = url
        live.append(desired)
    })
    try require(outcome == .installed, "Verify new app")
    guard let staged else { throw Failure.unexpected("No copy made") }
    try require(!FileManager.default.fileExists(atPath: staged.path), "Remove temporary copy")
    var writes = 0
    let skip = try Transfer.install(item, destination: phone, list: { _ in live }, send: { _, _ in writes += 1 })
    try require(skip == .present && writes == 0, "No overwrite")
    var reads = 0
    var submissions = 0
    var delays = [TimeInterval]()
    let delayed = try Transfer.install(item, destination: phone, list: { _ in
        reads += 1
        return reads == 4 ? [desired] : []
    }, wait: { delays.append($0) }, send: { _, _ in submissions += 1 })
    try require(delayed == .installed && submissions == 1 && delays == [1, 2], "Retry reads only")
    reads = 0
    let stale = try Transfer.install(item, destination: phone, list: { _ in reads += 1; return [] },
                                     wait: { _ in }, send: { _, _ in submissions += 1 })
    try require(stale == .notConfirmed && reads == 4 && submissions == 2, "Bounded check after send")
    reads = 0
    let disconnected = try Transfer.install(item, destination: phone, list: { _ in
        reads += 1
        if reads > 1 { throw Failure.unexpected("Device lost") }
        return []
    }, wait: { _ in }, send: { _, _ in submissions += 1 })
    try require(disconnected == .notConfirmed && reads == 2 && submissions == 3, "Stop on disconnect")
    try reject("Inventory unavailable") {
        _ = try Transfer.install(item, destination: phone, list: { _ in throw Failure.unexpected("Device lost") },
                                 send: { _, _ in writes += 1 })
    }
    let archive = try Archive.save([item], into: FileManager.default.temporaryDirectory)
    defer { try? FileManager.default.removeItem(at: archive) }
    let copies = try Inventory.read(archive.appendingPathComponent("apps.json"))
    let sums = try String(contentsOf: archive.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
    let copyHash = try PackageInspector.digest(archive.appendingPathComponent("01-org.demo.app.ipa"))
    try require(copies.map { $0.bundleID } == ["org.demo.app"] && sums.hasPrefix(hash) && hash == copyHash, "Private export")
    try Data("xyz".utf8).write(to: file)
    try reject("Changed after selection") {
        _ = try Transfer.install(item, destination: phone, list: { _ in [] }, send: { _, _ in writes += 1 })
    }
    try require(writes == 0, "Failed check must prevent installation")
    let old = try Inventory.read(URL(fileURLWithPath: "Samples/old.json"))
    let new = try Inventory.read(URL(fileURLWithPath: "Samples/new.json"))
    try require(old.count == 4 && new.count == 2, "Demo lists")
}
