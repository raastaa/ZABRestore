import Foundation
import Darwin
import Security

struct StoreReply: Decodable, Sendable {
    let kind: String
    let id: Int64?
    let items: [StorePurchase]?
    let more: Bool?
    let total: Int?
    let error: String?
}

// Exactly one ephemeral helper. The Swift process does not read Keychain or speak HTTP.
// Main actor serializes launch and shutdown. Only one background exchange may run.
final class StoreProcess: @unchecked Sendable {
    private let worker = Process()
    private let input = Pipe()
    private let output = Pipe()
    let folder: URL
    var running: Bool { worker.isRunning }

    init(testMode: Bool = false) throws {
        let fm = FileManager.default
        let root = Bundle.main.bundleURL
        let binary = root.appendingPathComponent("Contents/Helpers/ZABPurchases")
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        var code: SecStaticCode?
        guard binary.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/ZABPurchases").path,
              fm.isExecutableFile(atPath: binary.path),
              let expected = Bundle.main.object(forInfoDictionaryKey: "ZABHelperSHA256") as? String,
              try PackageInspector.digest(binary) == expected,
              SecStaticCodeCreateWithPath(root as CFURL, SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else {
            throw RestoreError("Не удалось проверить подпись приложения или контрольную сумму модуля покупок.")
        }
        let runtime = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("io.github.raastaa.ZABRestore.Runtime", isDirectory: true)
        try fm.createDirectory(at: runtime, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try runtime.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .volumeIsLocalKey])
        guard attrs.isSymbolicLink == false, attrs.isDirectory == true, attrs.volumeIsLocal == true else {
            throw RestoreError("Для подготовки нужна локальная папка кэша.")
        }
        folder = fm.temporaryDirectory.appendingPathComponent("ZABSession-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        worker.executableURL = binary
        worker.arguments = testMode ? ["--self-test"] : []
        worker.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": runtime.path,
                              "TMPDIR": folder.path, "LANG": "en_US.UTF-8", "GOTRACEBACK": "none"]
        worker.currentDirectoryURL = folder
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        do {
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw RestoreError("Не удалось создать приватный канал.")
            }
            try worker.run()
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    // Read exactly one bounded JSON response. Never display raw stderr, unrecognized messages or paths.
    func exchange(_ message: Data?) throws -> StoreReply {
        if let message {
            guard message.count <= 30000, running else { throw RestoreError("Сеанс закрыт.") }
            try input.fileHandleForWriting.write(contentsOf: message)
        }
        var frame = Data()
        let fd = output.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0, frame.count + count <= 512 * 1024 else { break }
            frame.append(contentsOf: buffer.prefix(count))
            if let i = frame.firstIndex(of: 10) {
                guard i == frame.count - 1 else { break }
                return try JSONDecoder().decode(StoreReply.self, from: frame)
            }
        }
        throw RestoreError("Модуль завершил работу.")
    }

    func close() {
        if worker.isRunning { worker.terminate() }
        try? input.fileHandleForWriting.close()
        let directory = folder
        let process = worker
        DispatchQueue.global(qos: .utility).async {
            for _ in 0..<30 where process.isRunning { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
