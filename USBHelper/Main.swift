import Foundation
import Darwin

@main enum USBHelper {
    private static func run(_ request: USBRequest) throws -> USBResult {
        try request.validate()
        switch request.action {
        case .check:
            try MobileDevice.check()
            return USBResult(action: .check)
        case .devices:
            return USBResult(action: .devices, phones: try MobileDevice.devices())
        case .inventory, .install:
            guard let target = request.target else { throw USBFault.device }
            return try MobileDevice.withPhone(target) { connection in
                guard connection.phone.id == target else { throw USBFault.device }
                func proxy() throws -> Installation {
                    try Installation(connection.service("com.apple.mobile.installation_proxy"))
                }
                if request.action == .inventory {
                    return USBResult(action: .inventory, target: target, apps: try proxy().inventory())
                }
                let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                let url = cwd.appendingPathComponent("Package.ipa")
                guard cwd.lastPathComponent.hasPrefix("ZABRestore-"),
                      let expected = request.bundle, let digest = request.digest,
                      let info = try? PackageInspector.inspect(url), info.sha256 == digest, info.bundleID == expected,
                      let options = try? PackageInspector.installationOptions(url, expected: expected) else { throw USBFault.invalid }

                let channel = try connection.service("com.apple.afc")
                try Staging(channel).upload(url, digest: digest) { path in
                    try proxy().requireAbsent(expected)
                    try proxy().install(path: path, options: options)
                }
                return USBResult(action: .install, target: target, installedBundle: expected)
            }
        }
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        _ = umask(0o077)
        let parent = getppid()
        guard CommandLine.arguments.count == 1, parent > 1 else { Darwin.exit(2) }
        // Quit if the app goes away while MobileDevice blocks in a system call.
        DispatchQueue.global().async {
            for _ in 0..<620 {
                sleep(1)
                if getppid() != parent { Darwin.exit(3) }
            }
            Darwin.exit(4)
        }
        do {
            let line = try FileHandle.standardInput.read(upToCount: 2049) ?? Data()
            guard line.count <= 2048 else { Darwin.exit(2) }
            let request = try JSONDecoder().decode(USBRequest.self, from: line)
            let reply: USBResult
            do { reply = try run(request) }
            catch { reply = USBResult(action: request.action, target: request.target, failure: error as? USBFault ?? .response) }
            let data = try JSONEncoder().encode(reply)
            guard data.count <= 16 * 1024 * 1024 else { Darwin.exit(2) }
            try FileHandle.standardOutput.write(contentsOf: data)
        } catch { Darwin.exit(2) }
    }
}
