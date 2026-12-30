import Foundation
import CryptoKit
import Compression
import Darwin

struct LocalPackage: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let bundleID: String
    let version: String
    let minimumOS: String?
    let sha256: String
    let bytes: Int64
}

/// Inspects the main Info.plist. USB installation also forwards original Store records.
/// Metadata and SHA-256
/// identify the selected file. Neither verifies the developer's signature.
enum PackageInspector {
    private static let maxDirectory = 32 * 1024 * 1024
    private static let maxPlist = 2 * 1024 * 1024

    private enum Failure: LocalizedError {
        case file, changed, archive, unsupported, app, metadata
        var errorDescription: String? {
            switch self {
            case .file: return "Выбери доступный локальный файл IPA без символических ссылок."
            case .changed: return "Файл изменился во время чтения. Выбери его заново."
            case .archive: return "Повреждённый архив IPA. Не удалось проверить его структуру или контрольную сумму Info.plist."
            case .unsupported: return "Формат IPA не поддерживается. Нужен обычный ZIP без шифрования и ZIP64, с Info.plist до 2 МБ."
            case .app: return "В IPA должен быть ровно один основной пакет Payload/Имя.app с файлом Info.plist."
            case .metadata: return "Не удалось проверить название, идентификатор или версию в Info.plist."
            }
        }
    }

    static func inspect(_ url: URL) throws -> LocalPackage {
        guard url.pathExtension.lowercased() == "ipa" else { throw Failure.file }
        return try withFile(url) { file in
            let entry = try mainEntry(file)
            let bytes = try readPlist(entry, in: file)
            var format = PropertyListSerialization.PropertyListFormat.binary
            guard let object = try? PropertyListSerialization.propertyList(from: bytes, options: [], format: &format),
                  format == .xml || format == .binary,
                  let plist = object as? [String: Any],
                  let bundle = plist["CFBundleIdentifier"] as? String, validBundleID(bundle),
                  let version = (plist["CFBundleShortVersionString"] ?? plist["CFBundleVersion"]) as? String,
                  !version.isEmpty, version.utf8.count <= 64,
                  version.utf8.allSatisfy({ asciiAlphanumeric($0) || [43, 45, 46, 95].contains($0) })
            else { throw Failure.metadata }
            if let kind = plist["CFBundlePackageType"], kind as? String != "APPL" { throw Failure.metadata }
            let display = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String)
            let name = (display ?? entry.fallbackName).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.utf8.count <= 512,
                  name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            else { throw Failure.metadata }
            var minimum: String?
            if let value = plist["MinimumOSVersion"] {
                guard let os = value as? String, os.utf8.count <= 20 else { throw Failure.metadata }
                let parts = os.split(separator: ".", omittingEmptySubsequences: false)
                guard (1...3).contains(parts.count),
                      parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && Int($0) != nil })
                else { throw Failure.metadata }
                minimum = os
            }
            return LocalPackage(url: url, name: name, bundleID: bundle, version: version, minimumOS: minimum,
                                sha256: try file.hash(), bytes: Int64(file.size))
        }
    }

    static func digest(_ url: URL) throws -> String {
        try withFile(url) { try $0.hash() }
    }

    private static func asciiAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    static func validBundleID(_ id: String) -> Bool {
        guard id.utf8.count <= 255, id.utf8.allSatisfy({ asciiAlphanumeric($0) || $0 == 45 || $0 == 46 })
        else { return false }
        let labels = id.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { $0.utf8.contains(where: asciiAlphanumeric) }
    }

    // Use one read-only descriptor for both inspection and the fingerprint.
    private static func withFile<T>(_ url: URL, _ action: (Reader) throws -> T) throws -> T {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost",
              url.path.hasPrefix("/"), !url.path.utf8.contains(0) else { throw Failure.file }
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { throw Failure.file }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              before.st_size >= 0 else { throw Failure.file }
        guard before.st_size <= Int64(UInt32.max) else { throw Failure.unsupported }
        let result = try action(Reader(handle: handle, size: Int(before.st_size)))
        var after = stat()
        guard fstat(fd, &after) == 0, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw Failure.changed }
        return result
    }

    private struct Reader {
        let handle: FileHandle
        let size: Int

        func read(_ offset: Int, _ count: Int) throws -> Data {
            guard offset >= 0, count >= 0, count <= size - offset else { throw Failure.archive }
            do {
                try handle.seek(toOffset: UInt64(offset))
                var result = Data(capacity: count)
                while result.count < count {
                    guard let next = try handle.read(upToCount: count - result.count), !next.isEmpty
                    else { throw Failure.changed }
                    result.append(next)
                }
                return result
            } catch let error as Failure { throw error }
            catch { throw Failure.file }
        }

        func hash() throws -> String {
            var state = SHA256()
            var position = 0
            while position < size {
                try Task.checkCancellation()
                let buffer = try read(position, min(size - position, 1024 * 1024))
                state.update(data: buffer)
                position += buffer.count
            }
            return state.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    private struct Entry {
        let offset: Int
        let name: Data
        let fallbackName: String
        let flags, method, crc, packed, unpacked: Int
        var end: Int
    }

    // Every fixed-width field is read only after bounding its containing header.
    // All arithmetic uses 64-bit Int, including the 32-bit ZIP sizes.
    private static func mainEntry(_ file: Reader) throws -> Entry {
        guard let entry = try selectedEntry(file, exact: nil) else { throw Failure.app }
        return entry
    }

    // An exact match may be absent, but may never be a duplicate, alias or directory.
    private static func selectedEntry(_ file: Reader, exact: String?) throws -> Entry? {
        guard file.size >= 22 else { throw Failure.archive }
        let tailOffset = max(0, file.size - 22 - 65535)
        let tail = try file.read(tailOffset, file.size - tailOffset)
        guard let e = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            tail.zip32($0) == 0x06054b50 && $0 + 22 + tail.zip16($0 + 20) == tail.count
        }) else { throw Failure.archive }
        let count = tail.zip16(e + 10)
        let size = tail.zip32(e + 12)
        let start = tail.zip32(e + 16)
        guard tail.zip32(e + 4) == 0, tail.zip16(e + 8) == count, count != 65535,
              size <= maxDirectory, start != Int(UInt32.max) else { throw Failure.unsupported }
        guard count > 0, size >= 46 * count, start + size == tailOffset + e else { throw Failure.archive }

        let directory = try file.read(start, size)
        var cursor = 0
        var offsets = Set<Int>()
        var root: String?
        var found: Entry?
        for _ in 0..<count {
            try Task.checkCancellation()
            let p = cursor
            guard p + 46 <= size, directory.zip32(p) == 0x02014b50 else { throw Failure.archive }
            let flags = directory.zip16(p + 8)
            let length = directory.zip16(p + 28)
            let offset = directory.zip32(p + 42)
            cursor = p + 46 + length + directory.zip16(p + 30) + directory.zip16(p + 32)
            guard flags & 0x2041 == 0, directory.zip16(p + 34) == 0,
                  directory.zip32(p + 20) != Int(UInt32.max), directory.zip32(p + 24) != Int(UInt32.max)
            else { throw Failure.unsupported }
            guard (1...4096).contains(length), cursor <= size,
                  offset + 30 <= start, offsets.insert(offset).inserted else { throw Failure.archive }
            let name = directory.subdata(in: (p + 46)..<(p + 46 + length))
            guard let path = String(data: name, encoding: .utf8),
                  !path.hasPrefix("/"), !path.contains("\\"), !path.contains("//"),
                  !name.contains(0) else { throw Failure.archive }
            let parts = path.split(separator: "/")
            guard !parts.contains("."), !parts.contains("..") else { throw Failure.archive }
            let fallback: String
            if let exact {
                guard path.caseInsensitiveCompare(exact) == .orderedSame else { continue }
                guard path.utf8.elementsEqual(exact.utf8), found == nil else { throw Failure.archive }
                fallback = ""
            } else {
                guard parts.count >= 2, parts[0].lowercased() == "payload", parts[1].lowercased().hasSuffix(".app")
                else { continue }
                guard parts[0] == "Payload", parts[1].hasSuffix(".app"), parts[1].count > 4 else { throw Failure.app }
                let folder = String(parts[1])
                if let root, !root.utf8.elementsEqual(folder.utf8) { throw Failure.app }
                root = folder
                guard parts.count == 3, parts[2].lowercased() == "info.plist" else { continue }
                guard parts[2] == "Info.plist", !path.hasSuffix("/"), found == nil else { throw Failure.app }
                fallback = String(folder.dropLast(4))
            }
            let mode = directory.zip16(p + 40) & 0xf000
            let method = directory.zip16(p + 10)
            let packed = directory.zip32(p + 20)
            let unpacked = directory.zip32(p + 24)
            guard mode == 0 || mode == 0x8000, directory.zip16(p + 38) & 0x10 == 0,
                  flags & ~0x080e == 0, method == 0 || method == 8,
                  (1...maxPlist).contains(packed), (1...maxPlist).contains(unpacked)
            else { throw Failure.unsupported }
            found = Entry(offset: offset, name: name, fallbackName: fallback,
                          flags: flags, method: method, crc: directory.zip32(p + 16),
                          packed: packed, unpacked: unpacked, end: start)
        }
        guard cursor == size else { throw Failure.archive }
        guard var selected = found else { return nil }
        if let next = offsets.lazy.filter({ $0 > selected.offset }).min() { selected.end = next }
        return selected
    }

    // Keep both records opaque. iOS, not this computer, validates the license.
    // Never extract a path supplied by an archive to the filesystem.
    static func installationOptions(_ url: URL, expected: String) throws -> [String: Any] {
        try withFile(url) { file in
            let entry = try mainEntry(file)
            let data = try readPlist(entry, in: file)
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let bundle = info["CFBundleIdentifier"] as? String, validBundleID(bundle), bundle == expected,
                  let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
                  executable.utf8.count <= 255, executable != ".", executable != "..",
                  !executable.contains("/"), !executable.contains("\\"), !executable.utf8.contains(0) else {
                throw Failure.metadata
            }
            var options: [String: Any] = ["CFBundleIdentifier": bundle]
            let record = "Payload/" + entry.fallbackName + ".app/SC_Info/" + executable + ".sinf"
            if let license = try selectedEntry(file, exact: record) {
                options["ApplicationSINF"] = try readPlist(license, in: file)
            }
            if let meta = try selectedEntry(file, exact: "iTunesMetadata.plist") {
                options["iTunesMetadata"] = try readPlist(meta, in: file)
            }
            return options
        }
    }

    private static func readPlist(_ entry: Entry, in file: Reader) throws -> Data {
        let p = entry.offset
        let header = try file.read(p, 30)
        let length = header.zip16(26)
        let body = p + 30 + length + header.zip16(28)
        let end = body + entry.packed
        guard header.zip32(0) == 0x04034b50, header.zip16(6) == entry.flags,
              header.zip16(8) == entry.method, length == entry.name.count, end <= entry.end,
              try file.read(p + 30, length) == entry.name else { throw Failure.archive }
        let descriptor = entry.flags & 8 != 0
        for (pos, expected) in [(14, entry.crc), (18, entry.packed), (22, entry.unpacked)] {
            let actual = header.zip32(pos)
            guard actual == expected || (descriptor && actual == 0) else { throw Failure.archive }
        }
        if descriptor {
            let data = try file.read(end, min(16, entry.end - end))
            guard data.count >= 12 else { throw Failure.archive }
            let i = data.zip32(0) == 0x08074b50 && data.count == 16 ? 4 : 0
            guard data.zip32(i) == entry.crc, data.zip32(i + 4) == entry.packed,
                  data.zip32(i + 8) == entry.unpacked else { throw Failure.archive }
        }
        let payload = try file.read(body, entry.packed)
        let plist = entry.method == 0 ? payload : try inflate(payload, count: entry.unpacked)
        guard plist.count == entry.unpacked, crc32(plist) == entry.crc else { throw Failure.archive }
        return plist
    }

    private static func inflate(_ payload: Data, count: Int) throws -> Data {
        // Apple's ZLIB decoder accepts raw RFC 1951 streams as used by ZIP.
        // Leave one spare byte so that oversized streams cannot be truncated to fit.
        var output = Data(count: count + 1)
        try payload.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            try output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
                guard let src = source.bindMemory(to: UInt8.self).baseAddress,
                      let dst = target.bindMemory(to: UInt8.self).baseAddress else { throw Failure.archive }
                let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
                defer { stream.deallocate() }
                guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
                else { throw Failure.archive }
                defer { compression_stream_destroy(stream) }
                stream.pointee.src_ptr = src
                stream.pointee.src_size = source.count
                stream.pointee.dst_ptr = dst
                stream.pointee.dst_size = target.count
                while true {
                    let remaining = stream.pointee.src_size + stream.pointee.dst_size
                    let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    if status == COMPRESSION_STATUS_END { break }
                    guard status == COMPRESSION_STATUS_OK, stream.pointee.dst_size > 0,
                          stream.pointee.src_size + stream.pointee.dst_size < remaining else { throw Failure.archive }
                }
                guard stream.pointee.src_size == 0, stream.pointee.dst_size == 1 else { throw Failure.archive }
            }
        }
        output.removeLast()
        return output
    }

    private static func crc32(_ data: Data) -> Int {
        var value = UInt32.max
        for byte in data {
            value ^= UInt32(byte)
            for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 1 ? 0xedb88320 : 0) }
        }
        return Int(~value)
    }
}

private extension Data {
    func zip16(_ i: Int) -> Int { Int(self[i]) | (Int(self[i + 1]) << 8) }
    func zip32(_ i: Int) -> Int { zip16(i) | (zip16(i + 2) << 16) }
}
