import Foundation

enum PurchaseTransfer {
    static func receive(_ purchase: StorePurchase, from folder: URL, into destination: URL) throws -> LocalPackage {
        guard purchase.id > 0 else { throw RestoreError("Неправильный номер приложения.") }
        let source = folder.appendingPathComponent("\(purchase.id).ipa")
        defer { try? FileManager.default.removeItem(at: source) }
        let package = try PackageInspector.inspect(source)
        guard purchase.bundleID.isEmpty || purchase.bundleID.caseInsensitiveCompare(package.bundleID) == .orderedSame else {
            throw RestoreError("Bundle ID не совпал с покупкой. Файл не сохранён.")
        }
        try Task.checkCancellation()
        let name = String(package.bundleID.prefix(130)) + "-\(purchase.id).ipa"
        let target = destination.appendingPathComponent(name)
        let fm = FileManager.default
        try fm.copyItem(at: source, to: target)
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            guard try PackageInspector.digest(target) == package.sha256 else {
                throw RestoreError("Не совпала контрольная сумма IPA.")
            }
            try Task.checkCancellation()
            return LocalPackage(url: target, name: package.name, bundleID: package.bundleID, version: package.version,
                                minimumOS: package.minimumOS, sha256: package.sha256, bytes: package.bytes)
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
    }
}
