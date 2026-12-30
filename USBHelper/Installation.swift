import Foundation

// The installation proxy on a trusted iPhone exchanges length-prefixed plists.
// Only Browse, Lookup and Install are used. There is no upgrade, remove or signing path.
final class Installation {
    private let stream: USBStream
    init(_ stream: USBStream) { self.stream = stream }

    private func send(_ command: [String: Any]) throws {
        let body = try PropertyListSerialization.data(fromPropertyList: command, format: .xml, options: 0)
        guard !body.isEmpty, body.count <= 8 * 1024 * 1024 else { throw USBFault.invalid }
        let prefix = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        try stream.write(prefix + body)
    }

    private func receive() throws -> [String: Any] {
        let prefix = try stream.read(4)
        guard prefix.count == 4 else { throw USBFault.response }
        let size = prefix.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...16 * 1024 * 1024).contains(size) else { throw USBFault.response }
        let bytes = try stream.read(size)
        guard bytes.count == size,
              let value = try? PropertyListSerialization.propertyList(from: bytes, format: nil),
              let reply = value as? [String: Any] else { throw USBFault.response }
        if reply["Error"] != nil || reply["ErrorDescription"] != nil || reply["ErrorDetail"] != nil {
            switch reply["Error"] as? String {
            case "DeviceOSVersionTooLow", "DeviceFamilyNotSupported", "IncorrectArchitecture", "MissingRequiredArchitecture":
                throw USBFault.incompatible
            case "ApplicationVerificationFailed", "ApplicationSignatureInvalid", "ApplicationForbidden", "InstallProhibited", "PackageInspectionFailed", "SINFNotFound", "MissingBundleExecutable":
                throw USBFault.denied
            case "NotEnoughFreeSpace", "NoSpaceLeftOnDevice", "InsufficientStorage":
                throw USBFault.space
            case "AlreadyInstalled", "ApplicationAlreadyInstalled":
                throw USBFault.existing
            case "DeviceLocked", "PasswordProtected":
                throw USBFault.trust
            default: throw USBFault.install
            }
        }
        return reply
    }

    private func label(_ value: Any?, max: Int, fallback: String) -> String {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= max,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return fallback }
        return text
    }

    func inventory() throws -> [AppEntry] {
        defer { stream.close() }
        let attributes = ["CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName", "CFBundleVersion", "CFBundleShortVersionString"]
        try send(["Command": "Browse", "ClientOptions": ["ApplicationType": "User", "ReturnAttributes": attributes] as [String: Any]])
        var results = [AppEntry]()
        var reported: Int?
        for _ in 0...10000 {
            let page = try receive()
            guard let status = page["Status"] as? String, status == "BrowsingApplications" || status == "Complete"
            else { throw USBFault.response }
            if let count = (page["Total"] ?? page["TotalAmount"]) as? Int {
                guard (0...10000).contains(count), reported == nil || reported == count else { throw USBFault.response }
                reported = count
            }
            if let raw = page["CurrentList"] {
                guard let rows = raw as? [[String: Any]], rows.count + results.count <= 10000,
                      (page["CurrentAmount"] as? Int ?? rows.count) == rows.count,
                      (rows.isEmpty || (page["CurrentIndex"] as? Int ?? results.count) == results.count) else { throw USBFault.response }
                for row in rows {
                    guard let bundle = row["CFBundleIdentifier"] as? String, !bundle.isEmpty, bundle.utf8.count <= 255,
                          bundle.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { throw USBFault.response }
                    let name = label(row["CFBundleDisplayName"] ?? row["CFBundleName"], max: 512, fallback: bundle)
                    let version = label(row["CFBundleShortVersionString"] ?? row["CFBundleVersion"], max: 128, fallback: "")
                    results.append(AppEntry(name: name, bundleID: bundle, version: version))
                }
            } else if status != "Complete" || (page["CurrentAmount"] as? Int ?? 0) != 0 {
                throw USBFault.response
            }
            if status == "Complete" {
                guard reported == nil || reported == results.count else { throw USBFault.response }
                return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
        throw USBFault.response
    }

    // A final targeted lookup after the potentially long transfer avoids
    // replacing an app installed while the file was in flight.
    func requireAbsent(_ bundle: String) throws {
        defer { stream.close() }
        guard PackageInspector.validBundleID(bundle) else { throw USBFault.invalid }
        try send(["Command": "Lookup", "ClientOptions": ["BundleIDs": [bundle], "ReturnAttributes": ["CFBundleIdentifier"]]])
        for _ in 0..<8 {
            let reply = try receive()
            if let match = reply["LookupResult"] as? [String: Any] {
                guard match.isEmpty else { throw USBFault.existing }
                return
            }
            if reply["Status"] as? String == "Complete" { break }
        }
        throw USBFault.response
    }

    func install(path: String, options: [String: Any]) throws {
        defer { stream.close() }
        guard let bundle = options["CFBundleIdentifier"] as? String, PackageInspector.validBundleID(bundle),
              path.hasPrefix("PublicStaging/ZAB-"), path.hasSuffix(".ipa"),
              UUID(uuidString: String(path.dropFirst("PublicStaging/ZAB-".count).dropLast(4))) != nil,
              Set(options.keys).isSubset(of: ["CFBundleIdentifier", "ApplicationSINF", "iTunesMetadata"]) else {
            throw USBFault.invalid
        }
        try send(["Command": "Install", "PackagePath": path, "ClientOptions": options])
        for _ in 0..<4096 {
            let progress = try receive()
            guard let status = progress["Status"] as? String, !status.isEmpty else { throw USBFault.response }
            if status == "Complete" { return }
            if status == "Error" || status == "Failed" { throw USBFault.install }
        }
        throw USBFault.response
    }
}
