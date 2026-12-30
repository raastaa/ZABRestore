import Foundation
#if os(macOS)
import Darwin
import Security
#endif

struct Phone: Identifiable, Hashable, Sendable {
    let id: String      // cfgutil ECID, not the phone's UDID
    let name: String
    let model: String
}

enum Configurator {
    private enum Failure: LocalizedError {
        case missing, untrusted, unsupported, file, target, process, timeout, oversized, response, install

        var errorDescription: String? {
            switch self {
            case .missing: return "Установи Apple Configurator из Mac App Store в папку «Программы»."
            case .untrusted: return "Не удалось подтвердить подпись Apple Configurator и его утилиты. Переустанови приложение из Mac App Store."
            case .unsupported: return "Для подключения iPhone нужен Mac с Apple Configurator."
            case .file: return "Выбери доступный файл .ipa на этом Mac."
            case .target: return "Не удалось подтвердить выбранный iPhone. Обнови список устройств."
            case .process: return "Не удалось выполнить команду Apple Configurator. Разблокируй iPhone и проверь подключение и доверие к Mac."
            case .timeout: return "Apple Configurator не ответил вовремя. Проверь состояние iPhone перед повтором."
            case .oversized: return "Ответ Apple Configurator превышает допустимый размер."
            case .response: return "Не удалось прочитать ответ Apple Configurator. Проверь подключение и версию программы."
            case .install: return "Apple Configurator не подтвердил установку. Проверь iPhone, совместимость IPA и аккаунт покупки."
            }
        }
    }

    private static let limit = 8 * 1024 * 1024

    static func devices() throws -> [Phone] {
        try parseDevices(run(["list"], seconds: 15))
    }

    static func inventory(_ phone: Phone) throws -> [AppEntry] {
        let ecid = try checkedID(phone.id)
        let data = try run(["-e", ecid, "get", "installedApps"], seconds: 45)
        let result = try response(data, command: "get", ecid: ecid)
        guard let payload = try? JSONSerialization.data(withJSONObject: result) else { throw Failure.response }
        do { return try Inventory.fromDevice(payload, ecid: ecid) }
        catch { throw Failure.response }
    }

    static func install(_ url: URL, on phone: Phone) throws {
        let ecid = try checkedID(phone.id)
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
              url.pathExtension.lowercased() == "ipa", url.path.hasPrefix("/"),
              !url.path.utf8.contains(0),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0,
              FileManager.default.isReadableFile(atPath: url.path) else { throw Failure.file }
        do {
            let data = try run(["-e", ecid, "install-app", url.path], seconds: 240)
            _ = try response(data, command: "install-app", ecid: ecid)
        } catch Failure.process { throw Failure.install }
    }

    private static func checkedID(_ raw: String) throws -> String {
        let digits = raw.hasPrefix("0x") || raw.hasPrefix("0X") ? raw.dropFirst(2) : raw[...]
        guard (1...16).contains(digits.utf8.count),
              digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let number = UInt64(digits, radix: 16), number > 0 else { throw Failure.target }
        return "0x" + String(number, radix: 16, uppercase: true)
    }

    private static func label(_ value: Any?, fallback: String) -> String {
        guard let input = value as? String else { return fallback }
        let readable = String(input.prefix(96).unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        return readable.isEmpty ? fallback : readable
    }

    static func parseDevices(_ data: Data) throws -> [Phone] {
        let result = try response(data, command: "list")
        guard let output = result["Output"] as? [String: Any] else { throw Failure.response }
        var phones: [Phone] = []
        var seen = Set<String>()
        for (key, value) in output where key != "Errors" && key != "Error" {
            guard let row = value as? [String: Any] else { throw Failure.response }
            let id = try checkedID(key)
            if let reported = row["ECID"] as? String, try checkedID(reported) != id { throw Failure.target }
            guard seen.insert(id).inserted else { throw Failure.target }
            let model = label(row["deviceType"], fallback: "iPhone")
            guard model.lowercased().hasPrefix("iphone") else { continue }
            phones.append(Phone(id: id, name: label(row["name"], fallback: model), model: model))
        }
        return phones.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    // cfgutil 2.20 may return a successful exit code alongside per-device errors.
    // Never pass diagnostics to the UI, since they may contain device identifiers.
    static func response(_ data: Data, command: String, ecid: String? = nil) throws -> [String: Any] {
        guard data.count <= limit else { throw Failure.oversized }
        let records: [[String: Any]]
        if let single = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            records = [single]
        } else {
            let lines = data.split(separator: 10, maxSplits: 256)
            guard lines.count <= 256 else { throw Failure.response }
            records = try lines.map { line in
                guard let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
                    throw Failure.response
                }
                return record
            }
        }
        var final: [String: Any]?
        for obj in records {
            let output = obj["Output"] as? [String: Any]
            for key in ["Errors", "Error"] {
                if hasErrors(obj[key]) || hasErrors(output?[key]) { throw Failure.process }
            }
            if obj["Type"] as? String == "Error" { throw Failure.process }
            if obj["Type"] as? String == "Progress" { continue }
            let reportedCommand = obj["Command"] as? String ?? command
            let aliases = ["get-property": "get", "list-devices": "list"]
            guard final == nil, (obj["Type"] as? String ?? "CommandOutput") == "CommandOutput",
                  (aliases[reportedCommand] ?? reportedCommand) == command else { throw Failure.response }
            if let ecid {
                let expected = try checkedID(ecid)
                let targets = obj["Devices"] as? [String] ?? []
                let keys = output?.keys.filter { $0 != "Errors" && $0 != "Error" } ?? []
                let reported = try Set((targets + keys).map(checkedID))
                guard reported == [expected] else { throw Failure.target }
            }
            final = obj
        }
        guard let final else { throw Failure.response }
        return final
    }

    private static func hasErrors(_ raw: Any?) -> Bool {
        guard let raw, !(raw is NSNull) else { return false }
        if let items = raw as? [String: Any] { return items.values.contains(where: hasErrors) }
        if let items = raw as? [Any] { return items.contains(where: hasErrors) }
        if let text = raw as? String { return !text.isEmpty }
        return true
    }

    static func appURL() throws -> URL {
        #if os(macOS)
        let fm = FileManager.default
        for name in ["Apple Configurator.app", "Apple Configurator 2.app"] {
            let app = URL(fileURLWithPath: "/Applications", isDirectory: true).appendingPathComponent(name, isDirectory: true)
            guard fm.fileExists(atPath: app.path) else { continue }
            let tool = app.appendingPathComponent("Contents/MacOS/cfgutil")
            // Check the signed bundle, including its sealed nested code, then the
            // precise executable we will launch. Never use PATH or an alias.
            let signer = "(anchor apple or (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists))"
            guard tool.resolvingSymlinksInPath().path == tool.path, fm.isExecutableFile(atPath: tool.path),
                  validSignature(app, requirement: signer + #" and identifier "com.apple.configurator.ui""#),
                  validSignature(tool, requirement: signer) else { throw Failure.untrusted }
            return app
        }
        throw Failure.missing
        #else
        throw Failure.unsupported
        #endif
    }

    #if os(macOS)
    private static func validSignature(_ url: URL, requirement: String) -> Bool {
        var code: SecStaticCode?
        var rule: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let noFlags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, noFlags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, noFlags, &rule) == errSecSuccess,
              let rule else { return false }
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }
    #endif

    private static func run(_ arguments: [String], seconds: TimeInterval) throws -> Data {
        #if os(macOS)
        let process = Process()
        process.executableURL = try appURL().appendingPathComponent("Contents/MacOS/cfgutil")
        process.arguments = ["--format", "JSON"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
                               "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        let reader = pipe.fileHandleForReading
        let fd = reader.fileDescriptor
        defer { try? reader.close() }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.process }
        do { try process.run() } catch { throw Failure.process }
        defer {
            if process.isRunning {
                process.terminate()
                for _ in 0..<10 where process.isRunning { Thread.sleep(forTimeInterval: 0.025) }
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var data = Data()
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled { throw CancellationError() }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if count > 0 {
                guard data.count <= limit - count else { throw Failure.oversized }
                data.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count < 0 && errno != EAGAIN && errno != EINTR { throw Failure.process }
            if count == 0 && !process.isRunning {
                guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.process }
                return data
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw Failure.timeout
        #else
        throw Failure.unsupported
        #endif
    }
}
