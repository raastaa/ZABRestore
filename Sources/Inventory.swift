import Foundation

/// Only these three fields may leave the parser. Do not retain raw backup records.
struct AppEntry: Hashable, Identifiable, Codable, Sendable {
    var id: String { bundleID }
    let name: String
    let bundleID: String
    let version: String
}

enum Inventory {
    private typealias Fields = [String: Any]
    private static let maxRows = 10_000
    private static let jsonLimit = 16 * 1_024 * 1_024
    private static let plistLimit = 96 * 1_024 * 1_024 // Includes placeholder icons.
    private static let metadataLimit = 2 * 1_024 * 1_024

    private enum Failure: LocalizedError {
        case inaccessible, format, oversized, entries

        var errorDescription: String? {
            switch self {
            case .inaccessible:
                return "Выбери доступный локальный файл Info.plist или JSON со списком приложений."
            case .format:
                return "Не удалось разобрать список. Выбери Info.plist из резервной копии Finder или JSON со списком приложений."
            case .oversized:
                return "Список слишком большой. Допустимо до 10 000 записей, 96 МиБ для plist и 16 МиБ для JSON."
            case .entries:
                return "Не удалось распознать идентификаторы приложений в списке."
            }
        }
    }

    /// Read this file only. Never enumerate the backup folder, follow a URL from a
    /// record, or feed an archived object graph to NSKeyedUnarchiver.
    static func read(_ url: URL) throws -> [AppEntry] {
        guard url.isFileURL, ["", "localhost"].contains(url.host?.lowercased() ?? ""),
              url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
            throw Failure.inaccessible
        }
        let ext = url.pathExtension.lowercased()
        guard ext == "plist" || ext == "json" else { throw Failure.format }
        let limit = ext == "plist" ? plistLimit : jsonLimit
        var data = Data()
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.inaccessible }
            guard (info.fileSize ?? 0) <= limit else { throw Failure.oversized }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: 1_024 * 1_024), !chunk.isEmpty {
                guard chunk.count <= limit - data.count else { throw Failure.oversized }
                data.append(chunk)
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.inaccessible
        }

        var index = Index()
        if ext == "json" {
            guard let object = try? JSONSerialization.jsonObject(with: data),
                  let rows = (object as? [Any]) ?? ((object as? Fields)?["apps"] as? [Any]) else {
                throw Failure.format
            }
            try index.addList(rows)
        } else {
            guard let root = plist(data) else { throw Failure.format }
            let metadata = root["Applications"] as? Fields
            let installed = root["Installed Applications"] as? [Any]
            guard metadata != nil || installed != nil else { throw Failure.format }
            // Either collection may be incomplete. Prefer richer metadata, then
            // retain IDs that Finder reported without an iTunesMetadata record.
            if let metadata { try index.addMap(metadata, backup: true) }
            if let installed { try index.addList(installed) }
        }
        return try index.result()
    }

    static func export(_ apps: [AppEntry]) throws -> Data {
        guard apps.count <= maxRows else { throw Failure.oversized }
        var index = Index()
        for app in apps {
            index.insert(id: app.bundleID, values: ["name": app.name, "version": app.version])
        }
        let rows = try index.result().map {
            ["bundleID": $0.bundleID, "name": $0.name, "version": $0.version]
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= jsonLimit else { throw Failure.oversized }
        return data
    }

    private static func plist(_ data: Data) -> Fields? {
        guard let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        else { return nil }
        return value as? Fields
    }

    private static func details(_ value: Any?) -> Fields? {
        if let fields = value as? Fields { return fields }
        guard let bytes = value as? Data, !bytes.isEmpty, bytes.count <= metadataLimit else { return nil }
        return plist(bytes)
    }

    private static func validBundle(_ id: String) -> Bool {
        guard id.utf8.count <= 255, id.contains(".") else { return false }
        return id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            part.utf8.contains(where: { $0 != 45 }) && part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
            }
        }
    }

    // Ignore unexpected account-like text even inside a manually edited field.
    private static func field(_ source: Fields, _ keys: [String], version: Bool = false) -> String? {
        for key in keys {
            var value = source[key] as? String
            if version, let n = source[key] as? NSNumber, String(cString: n.objCType) != "c" {
                value = n.stringValue
            }
            guard let value, value.utf8.count <= (version ? 64 : 512) else { continue }
            let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, !s.contains("@"),
                  s.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
                  s.range(of: #"[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16}"#, options: .regularExpression) == nil
            else { continue }
            return s
        }
        return nil
    }

    private struct Index {
        var entries: [String: AppEntry] = [:]
        var hasRows = false

        mutating func addMap(_ records: Fields, backup: Bool) throws {
            guard records.count <= maxRows else { throw Failure.oversized }
            for (id, record) in records {
                var fields = details(record) ?? [:]
                if backup, let meta = details(fields["iTunesMetadata"]) {
                    fields.merge(meta) { outer, _ in outer }
                } else if !backup, let name = record as? String {
                    fields["name"] = name
                }
                insert(id: id, values: fields)
            }
        }

        mutating func addList(_ rows: [Any]) throws {
            guard rows.count <= maxRows else { throw Failure.oversized }
            for item in rows {
                let fields = item as? Fields ?? [:]
                let keys = ["bundleID", "bundleIdentifier", "CFBundleIdentifier", "bundleId", "identifier"]
                let id = (item as? String) ?? field(fields, keys) ?? ""
                insert(id: id, values: fields)
            }
        }

        mutating func insert(id: String, values: Fields) {
            hasRows = true
            guard validBundle(id) else { return }
            let key = id.lowercased()
            let old = entries[key]
            let name = field(values, ["itemName", "displayName", "CFBundleDisplayName", "bundleDisplayName",
                                      "name", "itunesName", "CFBundleName"])
            let version = field(values, ["bundleShortVersionString", "CFBundleShortVersionString", "shortVersionString",
                                         "version", "versionString", "bundleVersion", "CFBundleVersion"], version: true)
            let label = old.flatMap { $0.name == $0.bundleID ? nil : $0.name } ?? name ?? old?.bundleID ?? id
            let release = old.flatMap { $0.version.isEmpty ? nil : $0.version } ?? version ?? ""
            entries[key] = AppEntry(name: label, bundleID: old?.bundleID ?? id, version: release)
        }

        func result() throws -> [AppEntry] {
            guard entries.count <= maxRows else { throw Failure.oversized }
            if hasRows && entries.isEmpty { throw Failure.entries }
            return entries.values.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.bundleID < $1.bundleID : order == .orderedAscending
            }
        }
    }
}
