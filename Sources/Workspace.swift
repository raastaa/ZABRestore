import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case move = "Сравнение"
    case ipa = "Мои IPA"
    case shop = "Покупки Apple"
    case safety = "Приватность"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .move: return "iphone.gen3"
        case .ipa: return "square.stack.3d.up"
        case .shop: return "bag"
        case .safety: return "hand.raised"
        }
    }
}

enum Slot: String {
    case old = "Старый iPhone"
    case new = "Новый iPhone"
}

struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

@MainActor final class Workspace: ObservableObject {
    @Published var page: Page = .move
    @Published private(set) var old: Snapshot?
    @Published private(set) var new: Snapshot?
    @Published private(set) var phones: [Phone] = []
    @Published private(set) var packages: [LocalPackage] = []
    @Published private(set) var selected: Set<String> = []
    @Published var notice: Notice?
    @Published var query = ""
    @Published private(set) var busy = ""
    @Published private(set) var report: [String] = []
    @Published private(set) var installing = false
    @Published private(set) var stopping = false
    @Published private(set) var scanned = false
    @Published var pending: Batch?
    @Published var shoppingList: [AppEntry] = []

    var diff: Difference { Difference(old: old, new: new, packages: packages) }
    var isBusy: Bool { !busy.isEmpty }
    var chosen: [LocalPackage] { packages.filter { selected.contains($0.id) } }

    func navigate(_ value: Page) { query = ""; page = value }

    private func show(_ error: Error, _ title: String = "Не получилось") {
        notice = Notice(title: title, message: (error as? LocalizedError)?.errorDescription
                        ?? "Проверь доступ к файлу, подключение iPhone и повтори попытку.")
    }

    private func work<T: Sendable>(_ title: String, operation: @escaping @Sendable () throws -> T,
                                   done: @escaping @MainActor (T) -> Void) {
        guard !isBusy else { return }
        busy = title
        Task {
            defer { busy = "" }
            do { let value = try await Task.detached(priority: .userInitiated, operation: operation).value
                done(value)
            } catch { show(error) }
        }
    }

    func scan() {
        guard !isBusy, pending == nil else { return }
        let previous = new
        // A failed or empty rescan must not leave an old destination active.
        if let device = previous?.phone {
            new = Snapshot(title: device.name + " · отключён", apps: previous?.apps ?? [], phone: nil)
        }
        phones = []
        scanned = false
        work("Ищу устройства по USB…", operation: { try DirectUSB.devices() }) { list in
            self.scanned = true
            self.phones = list
            if let device = previous?.phone, list.contains(device) {
                self.new = previous
            }
            if list.isEmpty {
                self.notice = Notice(title: "Нет подключённых устройств", message: "Подключи iPhone кабелем с передачей данных, разблокируй его и подтверди доверие к своему Mac. Затем повтори поиск.")
            }
        }
    }

    func read(_ device: Phone, as slot: Slot) {
        guard !isBusy, pending == nil, phones.contains(device) else { return }
        if device.sameDevice(as: (slot == .new ? old : new)?.phone) {
            notice = Notice(title: "Этот iPhone уже выбран", message: "Для сравнения нужны два разных устройства. Можно подключать их по очереди.")
            return
        }
        // Do not fall back to an earlier phone when reading a new target fails.
        if slot == .new { new = nil }
        work("Читаю список приложений по USB…", operation: { try DirectUSB.inventory(device) }) { items in
            let snapshot = Snapshot(title: device.name, apps: items, phone: device)
            if slot == .new && self.page != .move {
                self.new = snapshot
                self.report = []
            } else {
                self.set(snapshot, as: slot)
            }
        }
    }

    private func set(_ value: Snapshot?, as slot: Slot) {
        if slot == .old { old = value } else { new = value }
        selected.removeAll()
        shoppingList.removeAll()
        report.removeAll()
        query = ""
    }

    func clear(_ slot: Slot) { set(nil, as: slot) }

    func load(_ slot: Slot) {
        let panel = NSOpenPanel()
        panel.title = slot.rawValue + " · список приложений"
        panel.message = "Выбери экспортированный JSON или Info.plist из папки локальной копии Finder."
        panel.allowedContentTypes = [.json, .propertyList]
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        work("Читаю локальный список…", operation: { try Inventory.read(url) }) { entries in
            self.set(Snapshot(title: url.lastPathComponent, apps: entries, phone: nil), as: slot)
        }
    }

    func export(_ items: [AppEntry], name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = name + ".json"
        panel.message = "В файле будут названия, идентификаторы и версии приложений. Сохраняй список в локальную папку."
        guard panel.runModal() == .OK, let path = panel.url else { return }
        do { try Inventory.export(items).write(to: path, options: .atomic) }
        catch { show(error, "Не удалось сохранить список") }
    }

    func pickPackages() {
        let panel = NSOpenPanel()
        panel.title = "Выбери свои установочные файлы"
        panel.message = "Только IPA из доверенных источников. Подлинность издателя по имени файла определить нельзя."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        if let ipa = UTType(filenameExtension: "ipa") { panel.allowedContentTypes = [ipa] }
        if panel.runModal() == .OK { inspect(panel.urls) }
    }

    func inspect(_ urls: [URL]) {
        guard !isBusy, !urls.isEmpty else { return }
        guard urls.count <= 50 else {
            notice = Notice(title: "Слишком много файлов", message: "За один раз можно добавить до 50 IPA.")
            return
        }
        report = []
        busy = "Читаю пакеты…"
        Task {
            var errors = [String]()
            for (position, url) in urls.enumerated() {
                busy = "Проверяю IPA · \(position + 1) из \(urls.count)"
                do {
                    let item = try await Task.detached(priority: .userInitiated) { try PackageInspector.inspect(url) }.value
                    packages.removeAll { $0.id == item.id }
                    selected.remove(item.id)
                    if !packages.contains(where: { $0.sha256 == item.sha256 }) { packages.append(item) }
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription ?? "Не удалось прочитать файл."
                    errors.append("Файл №\(position + 1) · \(message)")
                }
            }
            busy = ""
            if !errors.isEmpty {
                notice = Notice(title: "Пропущено файлов · \(errors.count)", message: errors.prefix(4).joined(separator: "\n"))
            }
        }
    }

    func acceptPurchase(_ item: LocalPackage) {
        // Library imports never start an installation on their own.
        packages.removeAll { $0.id == item.id }
        selected.remove(item.id)
        packages.append(item)
    }

    func toggle(_ item: LocalPackage) {
        if selected.remove(item.id) != nil { return }
        for other in packages where item.bundleID.caseInsensitiveCompare(other.bundleID) == .orderedSame {
            selected.remove(other.id)
        }
        selected.insert(item.id)
    }
    func remove(_ item: LocalPackage) { packages.removeAll { $0.id == item.id }; selected.remove(item.id) }
    func selectMissing() {
        selected = Set(diff.missing.filter { $0.packages.count == 1 }.prefix(50).map { $0.packages[0].id })
        navigate(.ipa)
    }
    func clearSelection() { selected.removeAll() }

    func savePackages() {
        let items = chosen
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "Сохранить комплект IPA"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Выбери локальную папку. В копиях IPA могут быть сведения об аккаунте. Не публикуй эти файлы."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        work("Сохраняю и сверяю файлы…", operation: { try Archive.save(items, into: parent) }) { folder in
            self.notice = Notice(title: "Комплект сохранён", message: "В папке " + folder.lastPathComponent + " находятся IPA, список apps.json и суммы SHA256SUMS.")
        }
    }

    func prepare() {
        guard !isBusy, pending == nil else { return }
        do { pending = try Batch(source: old, target: new, packages: chosen) }
        catch { show(error, "Проверь выбор") }
    }

    // Called only after the user opted in before downloading. No automatic
    // switch to a newly connected phone. Review the current batch once.
    func reviewDownloads(_ saved: [LocalPackage], requested: Int, on device: Phone) {
        guard !isBusy, pending == nil, !saved.isEmpty else { return }
        navigate(.ipa)
        selected = []
        report = []
        guard new?.phone == device, saved.allSatisfy({ packages.contains($0) }) else {
            notice = Notice(title: "Выбор изменился", message: "Проверь iPhone и файлы в «Мои IPA». Установка не началась.")
            return
        }
        new = nil
        work("Проверяю выбранный iPhone перед установкой…", operation: {
            try DirectUSB.inventory(device)
        }) { items in
            let target = Snapshot(title: device.name, apps: items, phone: device)
            self.new = target
            do {
                let batch = try Batch.downloads(source: self.old, target: target, saved: saved, requested: requested)
                self.selected = Set(batch.packages.map(\.id))
                self.pending = batch
            } catch {
                self.show(error, "Установка не началась")
            }
        }
    }

    func run(_ batch: Batch) {
        guard pending?.destination == batch.destination, pending?.packages == batch.packages else { return }
        pending = nil
        guard !isBusy, new?.phone == batch.destination, batch.packages == chosen,
              !batch.destination.sameDevice(as: old?.phone) else {
            notice = Notice(title: "Очередь изменилась", message: "Проверь iPhone и выбери IPA заново.")
            return
        }
        report = []
        installing = true
        stopping = false
        busy = "Подготовка…"
        Task {
            defer { busy = ""; stopping = false; installing = false }
            var unconfirmed = false
            for (i, item) in batch.packages.enumerated() {
                if stopping { report.append("Очередь остановлена."); break }
                busy = "Установка по USB · \(i + 1) из \(batch.packages.count) · \(item.name)"
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try Transfer.install(item, destination: batch.destination)
                    }.value
                    switch result {
                    case .installed: report.append("\(item.name) · есть на iPhone")
                    case .present: report.append("\(item.name) · пропущено, уже есть")
                    case .notConfirmed:
                        report.append("\(item.name) · команда выполнена, проверь iPhone")
                        unconfirmed = true
                    }
                    selected.remove(item.id)
                } catch {
                    let reason = (error as? LocalizedError)?.errorDescription ?? "Проверь подключение, файл и свободное место."
                    report.append("\(item.name) · \(reason)")
                    report.append("Остаток очереди остановлен.")
                    unconfirmed = true
                    break
                }
                if unconfirmed { report.append("Проверь устройство перед продолжением."); break }
            }
            busy = "Обновляю список…"
            let device = batch.destination
            if let list = try? await Task.detached(operation: { try DirectUSB.inventory(device) }).value {
                new = Snapshot(title: device.name, apps: list, phone: device)
            } else {
                new = nil
                report.append("Выбери новый iPhone заново.")
            }
            notice = Notice(title: unconfirmed || stopping ? "Проверь результат" : "Очередь завершена",
                            message: report.suffix(6).joined(separator: "\n"))
        }
    }

    func requestStop() { stopping = true }

    func purchases(_ items: [AppEntry]) {
        shoppingList = items
        navigate(.shop)
    }

    func openApple() {
        work("Проверяю Apple Configurator…", operation: { try Configurator.appURL() }) { url in
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
                if error != nil {
                    Task { @MainActor in
                        self.notice = Notice(title: "Не удалось открыть Configurator", message: "Открой программу Apple из папки «Программы».")
                    }
                }
            }
        }
    }

    func reset() {
        guard !isBusy else { return }
        old = nil; new = nil; phones = []; packages = []; scanned = false; pending = nil
        report = []; shoppingList = []; selected = []; navigate(.move)
    }
}
