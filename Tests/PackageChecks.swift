import Foundation

private struct PackageCheckFailure: Error, CustomStringConvertible {
    let description: String
}

func runPackageChecks() throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("demo.IPA")

    func check(_ result: Bool, _ message: String) throws {
        if !result { throw PackageCheckFailure(description: message) }
    }

    func rejected(_ url: URL, _ message: String) throws {
        do { _ = try PackageInspector.inspect(url) }
        catch let error as LocalizedError where error.errorDescription != nil { return }
        throw PackageCheckFailure(description: message)
    }

    func invalid(_ data: Data, _ message: String) throws {
        try data.write(to: file)
        try rejected(file, message)
    }

    // Generated offline with Python's zipfile + plistlib. These tiny ZIP fixtures
    // contain only synthetic metadata and no executables or user data.
    let stored = Data(base64Encoded: """
    UEsDBBQAAAAAAAAAIVycv8YiiwAAAIsAAAAbAAAAUGF5bG9hZC9UZXN0LmFwcC9JbmZvLnBsaXN0YnBsaXN0MDDTAQIDBAUG
    XxASQ0ZCdW5kbGVJZGVudGlmaWVyXENGQnVuZGxlTmFtZV8QD0NGQnVuZGxlVmVyc2lvbl8QFG9yZy5leGFtcGxlLnRlc3Qt
    YXBwVkJ1bmRsZVI0NAgPJDFDWmEAAAAAAAABAQAAAAAAAAAHAAAAAAAAAAAAAAAAAAAAZFBLAQIUAxQAAAAAAAAAIVycv8Yi
    iwAAAIsAAAAbAAAAAAAAAAAAAACAAQAAAABQYXlsb2FkL1Rlc3QuYXBwL0luZm8ucGxpc3RQSwUGAAAAAAEAAQBJAAAAxAAA
    AAcAZml4dHVyZQ==
    """, options: .ignoreUnknownCharacters)!
    let deflated = Data(base64Encoded: """
    UEsDBBQACAAIAAAAIVwAAAAAAAAAAAAAAAApAAAAUGF5bG9hZC9UZXN0LmFwcC9KZXQuZnJhbWV3b3JrL0luZm8ucGxpc3RL
    LK0AAFBLBwi4DMK6BQAAAAMAAABQSwMEFAAIAAgAAAAhXAAAAAAAAAAAAAAAABsAAABQYXlsb2FkL1Rlc3QuYXBwL0luZm8u
    cGxpc3R1kd1qg0AQha/rU2z3XidCCqVsDIkmINhkQVPopejWLPFnWTdNvGwfpe/Q90jeqGsMlJp6O+d8Zw4zZHoscvTOZM2r
    coJta4QRK5Mq5WU2wZtoaT7iqWOQe2/tRq90gUTOa4XoZh74LsImwEyInAF4kYdo4IcR0hkAixVGeKuUeAI4HA5W3LqspCpa
    Yw1UVoJJ1QQ6zNSAlaoU6zVd+p86epryRDnGHdmxxnGX832Z5szjtcjjZhUXjEAraL1WUtd2Tl+n7/PH+ZPAddBD/ZSVir9x
    JvtkJTOLHeOi7aqYrqZrD6X8t7lThggaJ7s4Y1EjbsAZpcEQFm4rqV66k4QXR58e6wPaQ/iVvGHGfeCZl7zYF+twgLAfrNEv
    Q6D7CoHLzxzjB1BLBwgFLmKwJQEAAEoCAABQSwMEFAAIAAgAAAAhXAAAAAAAAAAAAAAAABQAAABpVHVuZXNNZXRhZGF0YS5w
    bGlzdEssrQAAUEsHCLgMwroFAAAAAwAAAFBLAQIUAxQACAAIAAAAIVy4DMK6BQAAAAMAAAApAAAAAAAAAAAAAACAAQAAAABQ
    YXlsb2FkL1Rlc3QuYXBwL0pldC5mcmFtZXdvcmsvSW5mby5wbGlzdFBLAQIUAxQACAAIAAAAIVwFLmKwJQEAAEoCAAAbAAAA
    AAAAAAAAAACAAVwAAABQYXlsb2FkL1Rlc3QuYXBwL0luZm8ucGxpc3RQSwECFAMUAAgACAAAACFcuAzCugUAAAADAAAAFAAA
    AAAAAAAAAAAAgAHKAQAAaVR1bmVzTWV0YWRhdGEucGxpc3RQSwUGAAAAAAMAAwDiAAAAEQIAAAcAZml4dHVyZQ==
    """, options: .ignoreUnknownCharacters)!

    // Opaque test bytes, with distinct executable and folder names.
    let purchase = Data(base64Encoded: """
    UEsDBBQAAAAIAAAAIQCzsWjrZgAAAIgAAAAbAAAAUGF5bG9hZC9NYWluLmFwcC9JbmZvLnBsaXN0SyrIySwuMTC4zMjEzMLKFi8g5Ozm
    VJqXkpPqWpGaXFqSmJSTiiTomZKaV5KZlplaFC/ADxMMSy0qzszPC/UvyUgtis0vStdLSc3N1ytJLS4JNObgV7H0DoxnAANGRgjNwM6A
    ChIBUEsDBBQAAAAIAAAAIQA90gyGCwAAAAkAAAAjAAAAUGF5bG9hZC9NYWluLmFwcC9TQ19JbmZvL090aGVyLnNpbmZLy6woKS1K1TUE
    AFBLAwQUAAAACAAAACEAh4MFHwsAAAAJAAAAFAAAAGlUdW5lc01ldGFkYXRhLnBsaXN0S8usKCktStU1AgBQSwECFAMUAAAACAAAACEA
    s7Fo62YAAACIAAAAGwAAAAAAAAAAAAAAgAEAAAAAUGF5bG9hZC9NYWluLmFwcC9JbmZvLnBsaXN0UEsBAhQDFAAAAAgAAAAhAD3SDIYL
    AAAACQAAACMAAAAAAAAAAAAAAIABnwAAAFBheWxvYWQvTWFpbi5hcHAvU0NfSW5mby9PdGhlci5zaW5mUEsBAhQDFAAAAAgAAAAhAIeD
    BR8LAAAACQAAABQAAAAAAAAAAAAAAIAB6wAAAGlUdW5lc01ldGFkYXRhLnBsaXN0UEsFBgAAAAADAAMA3AAAACgBAAAAAA==
    """, options: .ignoreUnknownCharacters)!
    try purchase.write(to: file)
    let options = try PackageInspector.installationOptions(file, expected: "org.demo.test")
    try check(options["ApplicationSINF"] as? Data == Data("fixture-1".utf8) &&
              options["iTunesMetadata"] as? Data == Data("fixture-2".utf8), "Forward original Store records")
    try check(try Data(contentsOf: file) == purchase, "IPA modified")
    func rejectOptions(_ expected: String) throws {
        do { _ = try PackageInspector.installationOptions(file, expected: expected) } catch { return }
        throw PackageCheckFailure(description: "Invalid USB records accepted")
    }
    try rejectOptions("org.demo.wrong")
    let ambiguous = Data(base64Encoded: """
    UEsDBBQAAAAIAAAAIQCzsWjrZgAAAIgAAAAbAAAAUGF5bG9hZC9NYWluLmFwcC9JbmZvLnBsaXN0SyrIySwuMTC4zMjEzMLKFi8g5Ozm
    VJqXkpPqWpGaXFqSmJSTiiTomZKaV5KZlplaFC/ADxMMSy0qzszPC/UvyUgtis0vStdLSc3N1ytJLS4JNObgV7H0DoxnAANGRgjNwM6A
    ChIBUEsDBBQAAAAIAAAAIQA90gyGCwAAAAkAAAAjAAAAUGF5bG9hZC9NYWluLmFwcC9TQ19JbmZvL090aGVyLnNpbmZLy6woKS1K1TUE
    AFBLAwQUAAAACAAAACEAh4MFHwsAAAAJAAAAFAAAAGlUdW5lc01ldGFkYXRhLnBsaXN0S8usKCktStU1AgBQSwMEFAAAAAgAAAAhAGUN
    P00HAAAABQAAABQAAABpdHVuZXNtZXRhZGF0YS5wbGlzdEutKClKBABQSwECFAMUAAAACAAAACEAs7Fo62YAAACIAAAAGwAAAAAAAAAA
    AAAAgAEAAAAAUGF5bG9hZC9NYWluLmFwcC9JbmZvLnBsaXN0UEsBAhQDFAAAAAgAAAAhAD3SDIYLAAAACQAAACMAAAAAAAAAAAAAAIAB
    nwAAAFBheWxvYWQvTWFpbi5hcHAvU0NfSW5mby9PdGhlci5zaW5mUEsBAhQDFAAAAAgAAAAhAIeDBR8LAAAACQAAABQAAAAAAAAAAAAA
    AIAB6wAAAGlUdW5lc01ldGFkYXRhLnBsaXN0UEsBAhQDFAAAAAgAAAAhAGUNP00HAAAABQAAABQAAAAAAAAAAAAAAIABKAEAAGl0dW5l
    c21ldGFkYXRhLnBsaXN0UEsFBgAAAAAEAAQAHgEAAGEBAAAAAA==
    """, options: .ignoreUnknownCharacters)!
    try ambiguous.write(to: file)
    try rejectOptions("org.demo.test")

    try stored.write(to: file)
    let a = try PackageInspector.inspect(file)
    try check(a.id == file.path && a.url == file && a.name == "Bundle", "Stored / fallback name")
    try check(a.bundleID == "org.example.test-app" && a.version == "44" && a.minimumOS == nil, "Binary metadata")
    try check(a.bytes == Int64(stored.count), "Package size")
    try check(a.sha256 == "f0a899a6cf6c85cded20726c12adb92d4088cdde1cf8b9fd8d5971b4ba74c05e", "Stored SHA-256")

    let imports = folder.appendingPathComponent("downloads")
    try fm.createDirectory(at: imports, withIntermediateDirectories: false)
    let incoming = folder.appendingPathComponent("6812868768.ipa")
    let mismatch = StorePurchase(id: 6812868768, name: "Demo", bundleID: "org.example.wrong", version: "44")
    try stored.write(to: incoming)
    do {
        _ = try PurchaseTransfer.receive(mismatch, from: folder, into: imports)
        throw PackageCheckFailure(description: "Unexpected purchase imported")
    } catch is RestoreError {}
    try check(!fm.fileExists(atPath: incoming.path), "Remove rejected download")
    try stored.write(to: incoming)
    let match = StorePurchase(id: 6812868768, name: "Demo", bundleID: a.bundleID, version: "44")
    let imported = try PurchaseTransfer.receive(match, from: folder, into: imports)
    try check(imported.sha256 == a.sha256 && !fm.fileExists(atPath: incoming.path), "Save verified purchase")
    try check(try PackageInspector.inspect(imported.url).bundleID == a.bundleID, "Reimport purchase")

    try deflated.write(to: file)
    let b = try PackageInspector.inspect(file)
    try check(b.name == "Тест" && b.version == "4.0.1" && b.minimumOS == "15.0", "DEFLATE / data descriptor / XML")
    try check(b.sha256 == "3aacc60cbf097780e4c102aa29edca3968940626f4502b7754962cfe8edf6a66", "DEFLATE SHA-256")
    try check(try PackageInspector.digest(file) == b.sha256 && a.sha256 != b.sha256, "Recheck after replacement")
    let shortcut = folder.appendingPathComponent("link.ipa")
    try fm.createSymbolicLink(at: shortcut, withDestinationURL: file)
    try rejected(shortcut, "Symbolic link")
    let wrong = folder.appendingPathComponent("file.zip")
    try stored.write(to: wrong)
    try rejected(wrong, "Unexpected extension")
    try rejected(URL(string: "https://example.invalid/demo.ipa")!, "Non-file URL")

    try invalid(Data(), "Empty archive")
    try invalid(Data(stored.dropLast()), "Truncated archive")
    try invalid(Data(base64Encoded: """
    UEsDBBQAAAAIAAAAIVycv8YiaAAAAIsAAAAbAAAAUGF5bG9hZC9UZXN0LmFwcC9JbmZvLnBsaXN0SyrIySwuMTC4zMjEzMLK
    Fi8g5OzmVJqXkpPqmZKaV5KZlplaFAMT8kvMTY0X4Idxw1KLijPz8+IFRPKL0vVSKxJzC3JS9UpSi0t0EwsKwiCKgkxMOPhV
    DJ2jEhnAgJERQjOwM6CCFABQSwMEFAAAAAgAAAAhXJy/xiJoAAAAiwAAABoAAABQYXlsb2FkL1R3by5hcHAvSW5mby5wbGlz
    dEsqyMksLjEwuMzIxMzCyhYvIOTs5lSal5KT6pmSmleSmZaZWhQDE/JLzE2NF+CHccNSi4oz8/PiBUTyi9L1UisScwtyUvVK
    UotLdBMLCsIgioJMTDj4VQydoxIZwICREUIzsDOgghQAUEsBAhQDFAAAAAgAAAAhXJy/xiJoAAAAiwAAABsAAAAAAAAAAAAA
    AIABAAAAAFBheWxvYWQvVGVzdC5hcHAvSW5mby5wbGlzdFBLAQIUAxQAAAAIAAAAIVycv8YiaAAAAIsAAAAaAAAAAAAAAAAA
    AACAAaEAAABQYXlsb2FkL1R3by5hcHAvSW5mby5wbGlzdFBLBQYAAAAAAgACAJEAAABBAQAABwBmaXh0dXJl
    """, options: .ignoreUnknownCharacters)!, "Multiple main apps")
    try invalid(Data(base64Encoded: """
    UEsDBBQAAAAIAAAAIVycv8YiaAAAAIsAAAAmAAAAUGF5bG9hZC9UZXN0LmFwcC9OZXN0ZWQuYXBwL0luZm8ucGxpc3RLKsjJ
    LC4xMLjMyMTMwsoWLyDk7OZUmpeSk+qZkppXkpmWmVoUAxPyS8xNjRfgh3HDUouKM/Pz4gVE8ovS9VIrEnMLclL1SlKLS3QT
    CwrCIIqCTEw4+FUMnaMSGcCAkRFCM7AzoIIUAFBLAQIUAxQAAAAIAAAAIVycv8YiaAAAAIsAAAAmAAAAAAAAAAAAAACAAQAA
    AABQYXlsb2FkL1Rlc3QuYXBwL05lc3RlZC5hcHAvSW5mby5wbGlzdFBLBQYAAAAAAQABAFQAAACsAAAABwBmaXh0dXJl
    """, options: .ignoreUnknownCharacters)!, "Nested Info.plist only")
    try invalid(Data(base64Encoded: """
    UEsDBBQAAAAIAAAAIVzOfLyiXQAAAIEAAAAbAAAAUGF5bG9hZC9UZXN0LmFwcC9JbmZvLnBsaXN0SyrIySwuMTC4zMjEzMLK
    Fi8g5OzmVJqXkpPqmZKaV5KZlplaFAMT8kvMTY0X4Idxw1KLijPz82KS83P19FIrEnMLgGIQqSATEw5+FUPngHAGMGBkhNAM
    7AyoIAoAUEsBAhQDFAAAAAgAAAAhXM58vKJdAAAAgQAAABsAAAAAAAAAAAAAAIABAAAAAFBheWxvYWQvVGVzdC5hcHAvSW5m
    by5wbGlzdFBLBQYAAAAAAQABAEkAAACWAAAABwBmaXh0dXJl
    """, options: .ignoreUnknownCharacters)!, "Invalid bundle identifier")

    let central = 196
    var corrupt = stored
    corrupt[57] ^= 1
    try invalid(corrupt, "CRC mismatch")
    corrupt = stored
    corrupt[30] ^= 1
    try invalid(corrupt, "Wrong local header name")
    corrupt = stored
    corrupt[central + 8] |= 1
    try invalid(corrupt, "Encrypted entry")
    corrupt = stored
    corrupt[central + 27] = 0x7f
    try invalid(corrupt, "Oversized uncompressed plist")
    corrupt = stored
    corrupt[central + 45] = 0x7f
    try invalid(corrupt, "Out-of-range offset")
    corrupt = stored
    corrupt[central + 41] = 0xa0
    try invalid(corrupt, "Symlink in archive")
    corrupt = stored
    corrupt.replaceSubrange((central + 46)..<(central + 49), with: Data("../".utf8))
    try invalid(corrupt, "Parent path in directory")
    corrupt = deflated
    corrupt[442 + 4] ^= 1
    try invalid(corrupt, "Incorrect data descriptor")
    corrupt = deflated
    corrupt[442 - 4] ^= 0xff
    try invalid(corrupt, "Corrupted DEFLATE payload")

    try Data(repeating: 0x5a, count: 2 * 1024 * 1024 + 101).write(to: file)
    try check(try PackageInspector.digest(file) == "a5285b8dababde021d8042f0eb1f5b916b14c62b94612ad295d9a3d80768c121", "Streaming SHA-256")
}
