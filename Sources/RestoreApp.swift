import SwiftUI
import AppKit
import Darwin

@main struct RestoreApp: App {
    @StateObject private var work = Workspace()
    @StateObject private var store = StoreSession()

    init() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-usb"]) {
            do {
                try DirectUSB.check()
                Darwin.exit(0)
            } catch { Darwin.exit(1) }
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-store"]) {
            do {
                let connection = try StoreProcess(testMode: true)
                let reply = try connection.exchange(nil)
                connection.close()
                Darwin.exit(reply.kind == "offline" ? 0 : 1)
            } catch { Darwin.exit(1) }
        }
    }

    var body: some Scene {
        Window("ZAB Restore", id: "main") {
            Desk().environmentObject(work).environmentObject(store)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in store.stop() }
                .onDisappear { store.stop() }
                .frame(minWidth: 960, minHeight: 650)
                .tint(Color.accentSea)
        }
        .defaultSize(width: 1110, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Добавить IPA…") { work.navigate(.ipa); work.pickPackages() }
                    .keyboardShortcut("o").disabled(work.isBusy || store.busy || work.pending != nil)
                Button("Найти iPhone") { work.scan() }
                    .keyboardShortcut("r").disabled(work.isBusy || store.busy || work.pending != nil)
            }
        }
    }
}

extension Color {
    static let accentSea = Color(red: 0.02, green: 0.48, blue: 0.51)
    static let mintLight = Color(red: 0.42, green: 0.92, blue: 0.79)
    static let ink = Color(red: 0.065, green: 0.116, blue: 0.175)
    static let panel = Color(nsColor: .controlBackgroundColor)
}

extension View {
    func surface(_ padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.primary.opacity(0.09)))
    }
}

struct Desk: View {
    @EnvironmentObject var store: StoreSession
    @EnvironmentObject var work: Workspace
    @State private var confirmClear = false
    var body: some View {
        HStack(spacing: 0) {
            rail.frame(width: 210).disabled(work.isBusy)
            VStack(spacing: 0) {
                HStack {
                    Text(work.page.rawValue).font(.system(size: 25, weight: .semibold))
                    Spacer()
                    if work.page == .move {
                        Button { work.scan() } label: {
                            Label(work.scanned ? "Обновить устройства" : "Найти iPhone", systemImage: "arrow.clockwise")
                        }
                    }
                    if work.page == .move || work.page == .ipa {
                        Button { work.pickPackages() } label: {
                            Label("Добавить IPA", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }
                }.controlSize(.large).padding(.bottom, 20).disabled(work.isBusy)
                Group {
                    switch work.page {
                    case .move: CompareView()
                    case .ipa: PackagesView()
                    case .shop: PurchasesView()
                    case .safety: SafetyView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .disabled(work.isBusy)
                if work.isBusy {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(work.busy).lineLimit(1)
                        Spacer()
                        if work.installing {
                            Button(work.stopping ? "Останавливаю…" : "Остановить после текущего") { work.requestStop() }
                                .disabled(work.stopping)
                        }
                    }.padding(.top, 14)
                }
            }.padding(26)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert(item: $work.notice) { info in
            Alert(title: Text(info.title), message: Text(info.message), dismissButton: .default(Text("Понятно")))
        }
        .sheet(isPresented: Binding(get: { work.pending != nil }, set: { if !$0 { work.pending = nil } })) {
            if let batch = work.pending { Review(batch: batch) }
        }
        .confirmationDialog("Очистить списки и очередь?", isPresented: $confirmClear) {
            Button("Очистить сеанс", role: .destructive) { store.stop(); work.reset() }
        } message: { Text("Файлы на диске и приложения на iPhone сохранятся.") }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.ink).frame(width: 38, height: 38)
                    .background(Color.mintLight, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 1) {
                    Text("ZAB").font(.system(size: 19, weight: .heavy, design: .rounded))
                    Text("RESTORE").tracking(2).font(.system(size: 10, weight: .medium))
                }
            }.padding(.leading, 8).padding(.vertical, 26)
            ForEach(Page.allCases) { value in
                Button { work.navigate(value) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: value.icon).frame(width: 20)
                        Text(value.rawValue).font(.system(size: 13, weight: .medium))
                        Spacer()
                        if value == .ipa && !work.packages.isEmpty {
                            Text("\(work.packages.count)").monospacedDigit().font(.callout)
                        }
                    }
                    .padding(.horizontal, 12).frame(height: 40)
                    .background(work.page == value ? Color.white.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(store.busy && value != .shop)
                    .foregroundColor(work.page == value ? .mintLight : .white.opacity(0.85))
            }
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Label(store.active ? "Сеанс покупок" : "Локальный сеанс", systemImage: "lock.fill").foregroundColor(.mintLight).font(.headline)
                Text(store.active ? "Заверши сеанс после загрузки." : "Без входа в ZAB и отправки отчётов.").font(.callout).foregroundColor(.white.opacity(0.75))
                Button { confirmClear = true } label: { Text("Очистить сеанс").underline() }.buttonStyle(.plain)
            }.padding(10)
        }
        .padding(.horizontal, 12).padding(.vertical, 18).frame(maxHeight: .infinity)
        .foregroundColor(.white).background(Color.ink.ignoresSafeArea())
    }
}

struct DeviceMenu: View {
    @EnvironmentObject var work: Workspace
    let slot: Slot
    var body: some View {
        Menu("Выбрать") {
            ForEach(work.phones) { device in
                Button("\(device.name) · \(device.model) · …\(device.id.suffix(6))") { work.read(device, as: slot) }
            }
            Button("Найти iPhone по USB") { work.scan() }
            Divider()
            Button("Открыть Info.plist или JSON…") { work.load(slot) }
        }
        .fixedSize()
    }
}

struct PhoneCard: View {
    @EnvironmentObject var work: Workspace
    let slot: Slot
    var snapshot: Snapshot? { slot == .old ? work.old : work.new }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(slot.rawValue, systemImage: slot == .old ? "iphone" : "iphone.gen3")
                    .font(.headline)
                Spacer()
                DeviceMenu(slot: slot)
            }
            if let snap = snapshot {
                HStack {
                    Text(snap.title).font(.title3.bold()).lineLimit(1).truncationMode(.middle)
                    if let device = snap.phone {
                        Text("…\(device.id.suffix(6))").font(.caption.monospaced()).foregroundColor(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    Text("Приложений · \(snap.apps.count)").foregroundColor(.secondary)
                    Spacer()
                    Button("Экспорт") { work.export(snap.apps, name: slot == .old ? "old" : "new") }
                    Button { work.clear(slot) } label: { Image(systemName: "xmark") }
                        .help("Убрать список из сеанса")
                }.font(.callout)
            } else {
                Text(slot == .old ? "Что нужно перенести" : "Куда устанавливать")
                    .font(.title3.weight(.medium))
                Text(slot == .old ? "iPhone, копия Finder или список JSON" : "Для установки нужен iPhone по USB")
                    .font(.callout).foregroundColor(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }.frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading).surface()
    }
}

struct QuietPanel: View {
    let icon: String
    let title: String
    let message: String
    let action: String
    let perform: () -> Void
    var body: some View {
        VStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 38, weight: .medium)).foregroundColor(.accentSea)
            Text(title).font(.title2.bold())
            Text(message).multilineTextAlignment(.center).foregroundColor(.secondary)
                .lineSpacing(3).frame(maxWidth: 445).fixedSize(horizontal: false, vertical: true)
            Button(action, action: perform).controlSize(.large)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).surface()
    }
}

struct CompareView: View {
    @EnvironmentObject var work: Workspace
    @State private var onlyMissing = true
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                PhoneCard(slot: .old)
                Image(systemName: "arrow.right").foregroundColor(.secondary)
                PhoneCard(slot: .new)
            }
            if let old = work.old {
                let difference = work.diff
                let rows = onlyMissing && work.new != nil ? difference.missing.map(\.app) : old.apps
                let shown = rows.filter { Difference.search(work.query, $0.name, $0.bundleID) }
                let known = work.new?.index ?? [:]
                let files = Dictionary(grouping: work.packages) { $0.bundleID.lowercased() }
                HStack {
                    if work.new != nil {
                        Toggle("Не хватает · \(difference.missing.count)", isOn: $onlyMissing).toggleStyle(.checkbox)
                        Text("Уже есть · \(difference.common)").foregroundColor(.secondary)
                    } else { Text("Список со старого iPhone").font(.headline) }
                    Spacer()
                    TextField("Название или Bundle ID", text: $work.query).frame(width: 200)
                }
                if shown.isEmpty {
                    QuietPanel(icon: "checklist", title: work.query.isEmpty ? "Список пуст" : "Совпадений нет",
                               message: work.query.isEmpty ? "Сравнение учитывает идентификатор приложения. Установленные версии не заменяются." : "Попробуй другое название или идентификатор.",
                               action: "Показать всё") { onlyMissing = false; work.query = "" }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(shown) { app in
                                appRow(app, present: known[app.bundleID.lowercased()], files: files[app.bundleID.lowercased()] ?? [])
                                Divider()
                            }
                        }
                    }.surface(10)
                }
                if work.new != nil {
                    HStack {
                        Button("Сохранить список…") { work.export(difference.missing.map(\.app), name: "missing") }
                            .disabled(difference.missing.isEmpty)
                        Button("К покупкам Apple") { work.purchases(difference.missing.filter { $0.packages.isEmpty }.map(\.app)) }
                        Spacer()
                        Button("Выбрать подходящие IPA") { work.selectMissing() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!difference.missing.contains(where: { $0.packages.count == 1 }))
                    }
                }
            } else {
                QuietPanel(icon: "rectangle.connected.to.line.below",
                           title: work.phones.isEmpty ? "Начни со старого iPhone" : "Выбери устройство сверху",
                           message: "Подключи телефон, разблокируй его и подтверди доверие к своему Mac. Два телефона можно подключать по очереди. Для сравнения подойдёт и список из копии Finder.",
                           action: work.phones.isEmpty ? "Найти iPhone по USB" : "Открыть список из файла") {
                    if work.phones.isEmpty { work.scan() } else { work.load(.old) }
                }
                Text("Установить по USB можно и без старого телефона. Открой «Мои IPA» для готовых файлов или «Покупки Apple» для загрузки.")
                    .foregroundColor(.secondary).font(.callout)
            }
        }
    }

    private func appRow(_ app: AppEntry, present: AppEntry?, files: [LocalPackage]) -> some View {
        HStack(spacing: 12) {
            Image(systemName: present != nil ? "checkmark.circle.fill" : "square.dashed")
                .foregroundColor(present != nil ? .accentSea : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).lineLimit(1)
                Text(app.bundleID).font(.caption.monospaced()).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            Text(app.version).foregroundColor(.secondary).lineLimit(1)
            if present != nil { Text("Установлено").foregroundColor(.accentSea) }
            else if !files.isEmpty {
                Button(files.count == 1 ? "Есть IPA" : "Версий · \(files.count)") {
                    work.navigate(.ipa); work.query = app.bundleID
                }
            } else { Button("Найти в покупках") { work.purchases([app]) } }
        }.padding(.vertical, 10).padding(.horizontal, 6)
    }
}
