import AppKit
import SwiftUI

enum PurchasePhase { case idle, preparing, login, code, ready, closed }

@MainActor final class StoreSession: ObservableObject {
    @Published private(set) var phase = PurchasePhase.idle
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var purchases = [StorePurchase]()
    @Published private(set) var selected = Set<Int64>()
    @Published private(set) var downloaded = Set<Int64>()
    @Published private(set) var hasMore = false
    @Published private(set) var records = [String]()
    private var client: StoreProcess?
    private var deadline: Task<Void, Never>?
    private var importing: Task<LocalPackage, Error>?
    var active: Bool { client != nil }
    private var known = Set<Int64>()
    private var scanToEnd = false

    func start() {
        guard !busy, !active else { return }
        do {
            client = try StoreProcess()
            phase = .preparing
            status = "Готовлю компоненты. При первом запуске это может занять несколько минут."
            request(nil, seconds: 1200)
        } catch {
            close("Не удалось запустить или проверить модуль покупок. Проверь сборку и доступ к локальному кэшу.")
        }
    }

    private func frame(_ fields: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: fields), data.count <= 29999 else { return nil }
        data.append(10)
        return data
    }

    func login(_ email: String, _ password: String) {
        guard !busy, phase == .login else { return }
        guard email.utf8.count <= 320, password.utf8.count <= 4096, !email.isEmpty, !password.isEmpty,
              let data = frame(["op": "login", "email": email, "password": password]) else {
            status = "Проверь адрес и пароль."
            return
        }
        status = "Выполняю вход и запрашиваю первую страницу у Apple…"
        request(data, seconds: 300)
    }

    func verify(_ code: String) {
        guard !busy, phase == .code, code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }),
              let data = frame(["op": "code", "code": code]) else { return }
        status = "Проверяю код и читаю покупки…"
        request(data, seconds: 300)
    }

    func loadAll() {
        guard !busy, hasMore, phase == .ready else { return }
        scanToEnd = true
        more()
    }

    func more() {
        guard phase == .ready, !busy, hasMore, let data = frame(["op": "page"]) else { return }
        status = "Читаю покупки · уже получено \(purchases.count)…"
        request(data, seconds: 240)
    }

    private func expire(_ seconds: UInt64) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            self?.close("Время ожидания истекло. Сеанс закрыт.")
        }
    }

    private func request(_ data: Data?, seconds: UInt64) {
        guard let connection = client, !busy else { return }
        busy = true
        expire(seconds)
        // Avoid retaining sign-in data in the session model or task results.
        let job = Task.detached(priority: .userInitiated) { try connection.exchange(data) }
        Task {
            do {
                let reply = try await job.value
                guard client === connection else { return }
                busy = false
                switch (phase, reply.kind) {
                case (.preparing, "login"):
                    phase = .login
                    status = "Компоненты готовы. Введи данные аккаунта, с которого получал приложения."
                    expire(890)
                case (.login, "code"):
                    phase = .code
                    status = "Apple запросила код. На ввод есть три минуты."
                    expire(175)
                case (.login, "page"), (.code, "page"), (.ready, "page"):
                    let entries = reply.items ?? []
                    guard entries.count <= 100, purchases.count + entries.count <= 10000 else {
                        close("Превышен размер списка.")
                        return
                    }
                    for p in entries where p.id > 0 && known.insert(p.id).inserted { purchases.append(p) }
                    phase = .ready
                    hasMore = reply.more == true
                    status = "Покупок iPhone · \(purchases.count) из \(reply.total ?? purchases.count)" +
                        (hasMore ? ". Если приложения нет, загрузи ещё." : ".")
                    expire(890)
                    if scanToEnd && hasMore && !entries.isEmpty {
                        more()
                    } else {
                        scanToEnd = false
                    }
                case (_, "failure"): close(Self.describe(reply.error))
                default: close("Получен неожиданный ответ. Сеанс закрыт.")
                }
            } catch {
                if client === connection { close("Связь с модулем прервалась. Запусти сеанс заново.") }
            }
        }
    }

    func toggle(_ item: StorePurchase) {
        guard phase == .ready, !busy, known.contains(item.id), !downloaded.contains(item.id) else { return }
        if selected.remove(item.id) == nil && selected.count < 20 { selected.insert(item.id) }
    }

    func download(_ work: Workspace, installOn target: Phone? = nil) {
        guard phase == .ready, !busy, !work.isBusy, work.pending == nil, let connection = client,
              target == nil || target == work.new?.phone else { return }
        let batch = purchases.filter { selected.contains($0.id) && !downloaded.contains($0.id) }
        guard (1...20).contains(batch.count) else { return }
        let panel = NSOpenPanel()
        panel.title = "Сохранить выбранные IPA"
        panel.message = "Новая личная папка для \(batch.count) IPA. В них может быть адрес аккаунта. Выбери диск Mac вне облачных папок."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let parent = panel.url, client === connection, !busy, !work.isBusy,
              work.pending == nil, target == nil || target == work.new?.phone else { return }
        let folder = parent.appendingPathComponent("ZAB-IPA-" + UUID().uuidString.prefix(8), isDirectory: true)
        do {
            let v = try parent.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey, .isSymbolicLinkKey])
            guard parent.isFileURL, v.volumeIsLocal == true, v.isUbiquitousItem != true, v.isSymbolicLink != true else {
                status = "Выбери локальную папку вне iCloud Drive."
                return
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { status = "Не удалось создать локальную папку."; return }
        busy = true
        records = []
        Task {
            var saved = [LocalPackage]()
            for (i, item) in batch.enumerated() {
                guard client === connection, let data = frame(["op": "download", "id": item.id]) else { return }
                status = "Загрузка \(i + 1) из \(batch.count) · \(item.name)"
                expire(1590)
                do {
                    let reply = try await Task.detached { try connection.exchange(data) }.value
                    guard client === connection else { return }
                    if reply.kind == "failure" {
                        let reason = Self.describe(reply.error)
                        if reply.error == "expired" || reply.error == "state" { close(reason); return }
                        records.append("\(item.name) · " + reason)
                        continue
                    }
                    guard reply.kind == "download", reply.id == item.id else { close("Ответ не совпал с выбором."); return }
                    status = "Проверяю пакет · \(item.name)"
                    let copy = Task.detached(priority: .userInitiated) {
                        try PurchaseTransfer.receive(item, from: connection.folder, into: folder)
                    }
                    importing = copy
                    let package = try await copy.value
                    guard client === connection else { return }
                    importing = nil
                    work.acceptPurchase(package)
                    downloaded.insert(item.id)
                    selected.remove(item.id)
                    records.append("\(item.name) · сохранено · \(package.url.lastPathComponent)")
                    saved.append(package)
                } catch {
                    guard client === connection else { return }
                    importing = nil
                    if !connection.running { close("Сеанс завершён. Уже сохранённые IPA остались на Mac."); return }
                    records.append("\(item.name) · не удалось проверить или сохранить пакет.")
                }
            }
            guard client === connection else { return }
            busy = false
            expire(890)
            let result = saved.isEmpty ? "" : "Папка \(folder.lastPathComponent). Файлы добавлены в «Мои IPA»."
            status = "Сохранено \(saved.count) из \(batch.count). " + result + (saved.count < batch.count ? " Подробнее в журнале." : "")
            if let target, !saved.isEmpty {
                work.reviewDownloads(saved, requested: batch.count, on: target)
            }
        }
    }

    func stop() { close("Сеанс закрыт. Сохранённые IPA остаются на диске.") }

    private func close(_ reason: String) {
        deadline?.cancel()
        deadline = nil
        importing?.cancel()
        importing = nil
        client?.close()
        client = nil
        purchases = []
        known.removeAll()
        scanToEnd = false
        selected = []
        downloaded = []
        records = []
        hasMore = false
        busy = false
        phase = .closed
        status = reason
    }

    private static func describe(_ key: String?) -> String {
        switch key {
        case "runtime": return "Не удалось получить или проверить зависимость с files.pythonhosted.org. Данные входа не запрашивались."
        case "prepare": return "Служебные компоненты Apple недоступны. Проверь сеть и свободное место. Можно использовать вкладку Apple Configurator."
        case "credentials", "input": return "Проверь данные входа. Не повторяй много попыток подряд."
        case "code": return "Apple отклонила код или срок его действия истёк."
        case "expired": return "Apple завершила сеанс. Для продолжения войди заново."
        case "login": return "Войти не удалось. Возможны ограничения Apple или сети. Попробуй Apple Configurator."
        case "history": return "Не удалось получить список покупок iPhone. Сеанс закрыт."
        case "license", "unowned": return "Нет доступной лицензии. Новая покупка не оформлялась."
        case "storage": return "Не удалось сохранить файл. Проверь диск."
        case "mismatch": return "Сведения о пакете не совпали с покупкой."
        case "download": return "Не удалось скачать. Проверь сеть и доступность этой версии у Apple."
        default: return "Сеанс остановлен. Проверь состояние модуля."
        }
    }
}
