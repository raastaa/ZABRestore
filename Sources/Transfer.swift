import Foundation

struct RestoreError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Phone {
    func sameDevice(as other: Phone?) -> Bool {
        guard let other else { return false }
        return id.caseInsensitiveCompare(other.id) == .orderedSame
    }
}

struct Snapshot {
    let title: String
    let apps: [AppEntry]
    let phone: Phone?
    var index: [String: AppEntry] {
        Dictionary(apps.map { ($0.bundleID.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    }
}

struct Missing: Identifiable {
    let app: AppEntry
    let packages: [LocalPackage]
    var id: String { app.bundleID.lowercased() }
}

struct Difference {
    let common: Int
    let missing: [Missing]

    init(old: Snapshot?, new: Snapshot?, packages: [LocalPackage]) {
        let byID = Dictionary(grouping: packages) { $0.bundleID.lowercased() }
        let present = new?.index ?? [:]
        let apps = old?.apps ?? []
        common = apps.filter { present[$0.bundleID.lowercased()] != nil }.count
        missing = apps.compactMap { app in
            let key = app.bundleID.lowercased()
            if present[key] != nil { return nil }
            return Missing(app: app, packages: byID[key] ?? [])
        }
    }

    static func search(_ query: String, _ name: String, _ identifier: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || name.localizedCaseInsensitiveContains(term)
            || identifier.localizedCaseInsensitiveContains(term)
    }
}

struct Batch {
    let destination: Phone
    let packages: [LocalPackage]
    private(set) var failedCount = 0
    private(set) var skipCount = 0

    // The combined action must never inherit another selection from the library.
    // If two downloads declare the same bundle, leave both for manual review.
    static func downloads(source: Snapshot?, target: Snapshot?, saved: [LocalPackage], requested: Int) throws -> Batch {
        guard (1...20).contains(requested), !saved.isEmpty, saved.count <= requested else {
            throw RestoreError("Нет проверенных загрузок для установки. Открой журнал в «Покупках Apple».")
        }
        guard let target, target.phone != nil else {
            throw RestoreError("Подключи и выбери iPhone по USB. Файлы уже добавлены в «Мои IPA».")
        }
        let installed = target.index
        let groups = Dictionary(grouping: saved) { $0.bundleID.lowercased() }
        let eligible = saved.filter { item in
            let key = item.bundleID.lowercased()
            return installed[key] == nil && groups[key]?.count == 1
        }
        guard !eligible.isEmpty else {
            throw RestoreError("Сохранено \(saved.count) из \(requested). Для каждого загруженного приложения уже есть версия на iPhone или несколько IPA с одинаковым Bundle ID. Проверь файлы в «Мои IPA».")
        }
        var batch = try Batch(source: source, target: target, packages: eligible)
        batch.failedCount = requested - saved.count
        batch.skipCount = saved.count - eligible.count
        return batch
    }

    init(source: Snapshot?, target: Snapshot?, packages: [LocalPackage]) throws {
        guard let target, let device = target.phone else {
            throw RestoreError("Подключи iPhone к Mac кабелем и выбери его для установки.")
        }
        guard !device.sameDevice(as: source?.phone) else {
            throw RestoreError("Для установки выбери другой iPhone.")
        }
        guard !packages.isEmpty, packages.count <= 50 else {
            throw RestoreError("Выбери от 1 до 50 приложений.")
        }
        let installed = target.index
        var ids = Set<String>()
        for package in packages {
            let key = package.bundleID.lowercased()
            guard ids.insert(key).inserted else {
                throw RestoreError("Выбрано несколько версий одного приложения. Оставь одну.")
            }
            guard installed[key] == nil else {
                throw RestoreError("На новом iPhone уже есть выбранное приложение. Установка поверх него отключена.")
            }
        }
        self.destination = device
        self.packages = packages
    }
}

// Only a private, verified IPA copy enters the USB transport. No Store session is passed.
enum Transfer {
    static func withCopy<T>(_ item: LocalPackage, perform: (URL) throws -> T) throws -> T {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ZABRestore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("Package.ipa")
        let attrs = try item.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isSymbolicLink == false, attrs.isRegularFile == true,
              Int64(attrs.fileSize ?? -1) == item.bytes else {
            throw RestoreError("Исходный файл изменился. Добавь его заново.")
        }
        try fm.copyItem(at: item.url, to: copy)
        let copied = try copy.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard copied.isRegularFile == true, copied.isSymbolicLink == false,
              try PackageInspector.digest(copy) == item.sha256 else {
            throw RestoreError("Файл изменился после выбора. Установка остановлена.")
        }
        return try perform(copy)
    }

    enum Outcome: Equatable {
        case installed, present, notConfirmed
    }

    static func install(_ item: LocalPackage, destination: Phone,
                        list: (Phone) throws -> [AppEntry] = DirectUSB.inventory,
                        wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                        send: ((URL, Phone) throws -> Void)? = nil) throws -> Outcome {
        func present() throws -> Bool {
            try list(destination).contains { $0.bundleID.caseInsensitiveCompare(item.bundleID) == .orderedSame }
        }
        return try withCopy(item) { url in
            if try present() { return .present }
            if let send {
                try send(url, destination)
            } else {
                try DirectUSB.install(url, on: destination, expected: item)
            }
            // iOS may need time to register the app. Retry only the read, never the installation.
            for delay in [0.0, 1.0, 2.0] {
                if delay > 0 { wait(delay) }
                guard let visible = try? present() else { return .notConfirmed }
                if visible { return .installed }
            }
            return .notConfirmed
        }
    }
}

// A separate, explicit action to keep a private set of already acquired IPAs.
// Folder and leaf names come from this program, never from untrusted ZIP paths.
enum Archive {
    static func save(_ items: [LocalPackage], into parent: URL) throws -> URL {
        guard parent.isFileURL, (parent.host ?? "").isEmpty || parent.host == "localhost",
              !items.isEmpty, items.count <= 50 else { throw RestoreError("Выбери локальную папку и от 1 до 50 IPA.") }
        let fm = FileManager.default
        let folder = parent.appendingPathComponent("ZABRestore-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var created = [URL]()
        var committed = false
        defer {
            if !committed {
                for path in created { try? fm.removeItem(at: path) }
                // Never remove unrelated files a user may have placed there.
                if (try? fm.contentsOfDirectory(atPath: folder.path).isEmpty) == true { try? fm.removeItem(at: folder) }
            }
        }
        var sums = ""
        var apps = [AppEntry]()
        for (index, item) in items.enumerated() {
            let leaf = String(format: "%02d-", index + 1) + String(item.bundleID.prefix(145)) + ".ipa"
            guard !leaf.contains("/"), !leaf.contains("\\"), !leaf.utf8.contains(0) else {
                throw RestoreError("Неверное имя пакета.")
            }
            let target = folder.appendingPathComponent(leaf)
            try Transfer.withCopy(item) { verified in
                try fm.copyItem(at: verified, to: target)
                created.append(target)
                guard try PackageInspector.digest(target) == item.sha256 else {
                    throw RestoreError("Копия не прошла проверку. Повтори экспорт на локальный диск.")
                }
            }
            sums += item.sha256 + "  " + leaf + "\n"
            apps.append(AppEntry(name: item.name, bundleID: item.bundleID, version: item.version))
        }
        let a = folder.appendingPathComponent("SHA256SUMS")
        try Data(sums.utf8).write(to: a, options: .withoutOverwriting)
        created.append(a)
        let b = folder.appendingPathComponent("apps.json")
        try Inventory.export(apps).write(to: b, options: .withoutOverwriting)
        committed = true
        return folder
    }
}
