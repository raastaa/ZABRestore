import SwiftUI

// Shared explicit target selection. The first scan never selects a phone,
// even if only one is connected. A file snapshot is not a USB destination.
struct USBTargetBar: View {
    @EnvironmentObject var work: Workspace
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "cable.connector").font(.title2).foregroundColor(.accentSea)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                if let device = work.new?.phone {
                    HStack(spacing: 6) {
                        Text(verbatim: device.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text("…\(device.id.suffix(6))").font(.callout.monospaced()).fixedSize()
                    }
                    Text("Установка по USB · \(device.model)").font(.callout).foregroundColor(.secondary).lineLimit(1)
                } else {
                    Text("Установка по USB").font(.headline)
                    Text(work.phones.isEmpty
                         ? "Подключи iPhone кабелем, разблокируй и подтверди доверие к Mac."
                         : "Выбери iPhone для установки. Сверь последние шесть знаков номера.")
                        .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 2)
            if work.phones.isEmpty {
                Button("Найти iPhone") { work.scan() }
            } else {
                Button { work.scan() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Обновить список iPhone").accessibilityLabel("Обновить список iPhone")
                Menu(work.new?.phone == nil ? "Выбрать iPhone" : "Сменить iPhone") {
                    ForEach(work.phones) { device in
                        Button("\(device.name) · \(device.model) · …\(device.id.suffix(6))") {
                            work.read(device, as: .new)
                        }
                        .disabled(device.sameDevice(as: work.old?.phone))
                    }
                    if work.old?.phone != nil {
                        Divider()
                        Text("Старый iPhone исключён из выбора.")
                    }
                }.fixedSize()
            }
        }.controlSize(.large).surface(12)
    }
}

struct PackagesView: View {
    @EnvironmentObject var work: Workspace
    var body: some View {
        let shown = work.packages.filter { Difference.search(work.query, $0.name, $0.bundleID) }
        let present = work.new?.index ?? [:]
        VStack(alignment: .leading, spacing: 14) {
            USBTargetBar()
            if work.packages.isEmpty {
                QuietPanel(icon: "archivebox", title: "Добавь свои файлы IPA",
                           message: "Можно выбрать несколько файлов. ZAB Restore прочитает название, версию, Bundle ID и минимальную iOS. При установке ещё раз проверит SHA-256.",
                           action: "Выбрать файлы…") { work.pickPackages() }
            } else {
                HStack {
                    TextField("Поиск по имени или Bundle ID", text: $work.query).frame(maxWidth: 270)
                    Spacer()
                    Text("Выбрано · \(work.selected.count)").monospacedDigit()
                    Button("Снять выбор") { work.clearSelection() }.disabled(work.selected.isEmpty)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { item in
                            PackageRow(item: item, installed: present[item.bundleID.lowercased()] != nil)
                            Divider()
                        }
                        if shown.isEmpty { Text("Совпадений нет").foregroundColor(.secondary).padding() }
                    }
                }.surface(10)
            }
            if !work.report.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(work.report.enumerated()), id: \.offset) { _, row in
                            Text(row).font(.callout)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 70).surface(8)
            }
            HStack {
                Text("Совпадение SHA-256 подтверждает неизменность файла. Издателя оно не проверяет.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Сохранить комплект…") { work.savePackages() }
                    .disabled(work.selected.isEmpty)
                Button("Установить по USB…") { work.prepare() }
                    .controlSize(.large).buttonStyle(.borderedProminent)
                    .disabled(work.selected.isEmpty || work.new?.phone == nil)
                    .help("Проверить выбранные IPA и подтвердить установку на указанный iPhone")
            }
        }
    }
}

struct PackageRow: View {
    @EnvironmentObject var work: Workspace
    let item: LocalPackage
    let installed: Bool
    @State private var detail = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("", isOn: Binding(get: { work.selected.contains(item.id) }, set: { _ in work.toggle(item) }))
                .labelsHidden().toggleStyle(.checkbox)
                .accessibilityLabel("Выбрать \(item.name)")
                .help(installed ? "Можно сохранить IPA в комплект. Повторная установка отключена." : "Выбрать IPA")
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.name).font(.headline).lineLimit(1)
                    Text(item.version).foregroundColor(.secondary).lineLimit(1)
                    Spacer()
                    if installed { Text("Уже есть · только в комплект").foregroundColor(.accentSea) }
                    else if let os = item.minimumOS { Text("iOS \(os)+").foregroundColor(.secondary) }
                    Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                        .font(.callout).monospacedDigit().foregroundColor(.secondary)
                }
                Text(item.bundleID).font(.caption.monospaced()).foregroundColor(.secondary).textSelection(.enabled)
                if detail {
                    Text(item.url.lastPathComponent).font(.callout).lineLimit(2)
                    Text("SHA-256  " + item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            Button { detail.toggle() } label: { Image(systemName: "info.circle") }.help("Показать файл и SHA-256")
            Button { work.remove(item) } label: { Image(systemName: "xmark") }.help("Убрать из сеанса, оставить на диске")
        }.padding(.horizontal, 6).padding(.vertical, 11)
    }
}

struct Review: View {
    @EnvironmentObject var work: Workspace
    let batch: Batch
    @State private var acknowledged = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Установка по USB").font(.title.bold())
            HStack {
                Label("\(batch.destination.name) · \(batch.destination.model)", systemImage: "iphone.gen3")
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Text("…\(batch.destination.id.suffix(6))").font(.headline.monospaced()).fixedSize()
            }
            if batch.failedCount > 0 || batch.skipCount > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    if batch.failedCount > 0 {
                        Text("Не удалось скачать или проверить · \(batch.failedCount). Подробности в журнале покупок.")
                    }
                    if batch.skipCount > 0 {
                        Text("Пропущено · \(batch.skipCount). Уже установлены или выбрано несколько версий.")
                    }
                }.font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(batch.packages) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(item.name)  ·  \(item.version)").font(.headline)
                            Text(item.bundleID).foregroundColor(.secondary)
                            Text("SHA-256  " + item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 235).surface(12)
            Text("ZAB Restore отправит проверенные копии IPA по кабелю. Оставь iPhone подключённым и разблокированным. Уже установленные приложения пропускаются. При ошибке очередь остановится.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Я проверил устройство и доверяю источнику этих IPA", isOn: $acknowledged)
            HStack {
                Button("Отмена") { work.pending = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Установить · \(batch.packages.count)") { work.run(batch) }
                    .disabled(!acknowledged).buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }.padding(26).frame(width: 585)
    }
}

struct ConfiguratorView: View {
    @EnvironmentObject var work: Workspace
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Вход в программе Apple", systemImage: "apple.logo").font(.title2.bold())
                    Text("В этом режиме вход выполняется в отдельной программе Apple Configurator. ZAB Restore не получает пароль или код. Имена из списка ниже нужно найти там вручную.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Открыть Apple Configurator") { work.openApple() }
                            .buttonStyle(.borderedProminent)
                        Link("В Mac App Store ↗", destination: URL(string: "https://apps.apple.com/app/id1037126344")!)
                    }.controlSize(.large)
                }.frame(maxWidth: .infinity, alignment: .leading).surface()
                if !work.shoppingList.isEmpty {
                    HStack {
                        Text("Что искать · \(work.shoppingList.count)").font(.headline)
                        Spacer()
                        Button("Сохранить список…") { work.export(work.shoppingList, name: "purchases") }
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(work.shoppingList) { entry in
                                HStack {
                                    Text(entry.name).font(.headline)
                                    Spacer()
                                    Text(entry.bundleID).font(.caption.monospaced()).foregroundColor(.secondary)
                                }.textSelection(.enabled)
                            }
                        }
                    }.frame(maxHeight: 165).surface(12)
                }
                VStack(alignment: .leading, spacing: 18) {
                    step(1, "Подключи новый iPhone", "Открой Configurator на своём Mac и выбери нужный iPhone. Для установки не используй Prepare или Erase.")
                    step(2, "Account → Sign In", "Войди в тот аккаунт, с которого получал приложение. Он должен использоваться для покупок на iPhone.")
                    step(3, "Actions → Add → Apps", "Найди нужные названия, выбери приложения и нажми Add Apps. Если программа исчезла из покупок, Apple может не предоставить её повторно.")
                    step(4, "Проверь результат", "Вернись в «Сравнение» и повторно выбери новый iPhone, чтобы перечитать список. Открой нужные приложения на телефоне до сброса старого.")
                }.frame(maxWidth: .infinity, alignment: .leading).surface()
            }
        }
    }

    private func step(_ n: Int, _ name: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).foregroundColor(.accentSea)
                .frame(width: 26, height: 26).background(Color.accentSea.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.headline)
                Text(text).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SafetyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                info("hand.raised.fill", "Твои данные", "Сравнение файлов и установка по USB не требуют ввода пароля в ZAB Restore. Для автоматической загрузки ты по желанию вводишь данные в ZAB Restore. Отдельный модуль ipatool использует их для входа в Apple без сохранения пароля, кода или сеанса на диске.")
                info("internaldrive", "Файлы на Mac", "Список можно сохранить вручную. Для сравнения достаточно файла Info.plist из копии Finder. Не публикуй его. Для установки создаётся временная копия одного IPA. После операции она удаляется. При аварийном закрытии копия может остаться.")
                info("cable.connector", "Работа с телефоном", "ZAB Restore читает список приложений и отправляет выбранные IPA прямо по USB. Для установки Apple Configurator не нужен. Программа не запрашивает резервную копию, доступ к фото или сообщениям. Подтверждай доверие только на своём Mac.")
                info("network", "Подключения к сети", "Модуль покупок до входа получает служебные компоненты Apple и Unicorn с files.pythonhosted.org и оставляет их в кэше. Затем клиент работает с серверами Apple. IPA может содержать адрес аккаунта. Не публикуй его. Для локального сравнения используй файлы вне облачных папок.")
                info("checkmark.shield", "Границы проверки", "Название, версия и Bundle ID взяты из метаданных пакета. Их недостаточно для проверки подлинности банка. Используй только собственные проверенные IPA. Установка зависит от iOS и лицензии, данные и входы приложений не переносятся.")
            }
        }
    }
    private func info(_ icon: String, _ heading: String, _ message: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundColor(.accentSea).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(heading).font(.headline)
                Text(message).lineSpacing(2).fixedSize(horizontal: false, vertical: true).foregroundColor(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).surface()
    }
}
