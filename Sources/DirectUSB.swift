import Foundation
#if os(macOS)
import Darwin
import Security
#endif

// A single-use process keeps MobileDevice and the purchase session isolated.
// Requests are sent in a pipe. No UDID, account information or path in argv.
enum DirectUSB {
    static func check() throws { _ = try run(.init(action: .check), timeout: 20) }

    static func devices() throws -> [Phone] {
        let result = try run(.init(action: .devices), timeout: 30)
        guard let phones = result.phones else { throw USBFault.response }
        return phones
    }

    static func inventory(_ phone: Phone) throws -> [AppEntry] {
        guard phone.valid else { throw USBFault.device }
        let result = try run(.init(action: .inventory, target: phone.id), timeout: 60)
        guard let apps = result.apps else { throw USBFault.response }
        return apps
    }

    static func install(_ url: URL, on phone: Phone, expected: LocalPackage) throws {
        guard phone.valid, url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
              url.lastPathComponent == "Package.ipa", url.deletingLastPathComponent().lastPathComponent.hasPrefix("ZABRestore-"),
              let flags = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              flags.isRegularFile == true, flags.isSymbolicLink == false,
              Int64(flags.fileSize ?? 0) == expected.bytes, expected.bytes > 0 else { throw USBFault.invalid }
        _ = try run(.init(action: .install, target: phone.id, bundle: expected.bundleID, digest: expected.sha256),
                    folder: url.deletingLastPathComponent(), timeout: 600)
    }

    private static func run(_ request: USBRequest, folder: URL? = nil, timeout: TimeInterval) throws -> USBResult {
        try request.validate()
        #if os(macOS)
        let root = Bundle.main.bundleURL
        let helper = root.appendingPathComponent("Contents/Helpers/ZABUSB")
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        var signature: SecStaticCode?
        guard helper.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/ZABUSB").path,
              FileManager.default.isExecutableFile(atPath: helper.path),
              let expected = Bundle.main.object(forInfoDictionaryKey: "ZABUSBSHA256") as? String,
              try PackageInspector.digest(helper) == expected,
              SecStaticCodeCreateWithPath(root as CFURL, SecCSFlags(rawValue: 0), &signature) == errSecSuccess,
              let signature, SecStaticCodeCheckValidity(signature, flags, nil) == errSecSuccess else { throw USBFault.signature }

        let data = try JSONEncoder().encode(request)
        guard data.count <= 2048 else { throw USBFault.invalid }
        let process = Process()
        let output = Pipe()
        let input = Pipe()
        process.executableURL = helper
        process.arguments = []
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
                               "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.currentDirectoryURL = folder ?? URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        defer { try? reader.close(); try? writer.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw USBFault.service }
        do { try process.run() } catch { throw USBFault.service }
        defer {
            if process.isRunning {
                process.terminate()
                for _ in 0..<10 where process.isRunning { Thread.sleep(forTimeInterval: 0.025) }
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }
        do { try writer.write(contentsOf: data); try writer.close() } catch { throw USBFault.service }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var answer = Data()
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if count > 0 {
                guard answer.count + count <= 16 * 1024 * 1024 else { throw USBFault.response }
                answer.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count < 0 && errno != EAGAIN && errno != EINTR { throw USBFault.response }
            if count == 0 && !process.isRunning {
                guard process.terminationReason == .exit, process.terminationStatus == 0,
                      let result = try? JSONDecoder().decode(USBResult.self, from: answer) else { throw USBFault.response }
                return try result.verified(for: request)
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw USBFault.timeout
        #else
        throw USBFault.unsupported
        #endif
    }
}
