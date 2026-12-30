import SwiftUI

@MainActor
struct PurchasesView: View {
    @EnvironmentObject var work: Workspace
    @EnvironmentObject var store: StoreSession

    private enum Tab: Hashable { case history, catalog, apple }
    private enum Scope: Hashable { case all, russian, wanted, picked }

    @State private var tab = Tab.history
    @State private var scope = Scope.all
    @State private var query = ""
    @State private var catalogQuery = ""
    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 14) {
                Picker("Режим покупок", selection: $tab) {
                    Text("Мои покупки").tag(Tab.history)
                    Text("Справочник РФ").tag(Tab.catalog)
                    Text("Apple Configurator").tag(Tab.apple)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.large)
                .frame(maxWidth: 500)
                .disabled(store.busy)
                Spacer(minLength: 0)
                if store.active || store.busy {
                    Button(store.busy ? "Остановить" : "Завершить сеанс") {
                        showLog = false
                        store.stop()
                    }
                    .help("Остановить ipatool и очистить данные сеанса. Файлы на диске останутся.")
                }
            }
            if tab != .apple && (!store.status.isEmpty || store.busy) {
                HStack(spacing: 8) {
                    if store.busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: "info.circle").foregroundColor(.accentSea) }
                    Text(verbatim: store.status)
                        .font(.callout).lineLimit(3).help(store.status)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            switch tab {
            case .history:
                switch store.phase {
                case .idle, .closed, .preparing: introduction
                case .login: PurchaseSignIn(asksForCode: false).id("login")
                case .code: PurchaseSignIn(asksForCode: true).id("code")
                case .ready: history
                }
            case .catalog: catalog
            case .apple: ConfiguratorView()
            }
        }
        .onChange(of: store.active) { active in
            if !active {
                showLog = false
                query = ""
                scope = .all
            }
        }
    }

    private var introduction: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.mintLight).frame(width: 48, height: 48)
                        .background(Color.ink, in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Загрузка из твоих покупок").font(.title2.bold())
                        Text("Выбери до 20 приложений. Apple решает, какие из них ещё можно скачать.")
                            .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
                note("clock", "Подготовка перед входом",
                     "ZAB Restore запустит отдельный процесс с неофициальной библиотекой ipatool. В первый раз он может долго загружать компоненты с серверов Apple и pythonhosted.org.")
                note("key", "Временный сеанс",
                     "Ты вводишь данные в ZAB Restore. Модуль ipatool передаёт их Apple. Пароль и код не записываются на диск. Кнопка завершения сеанса останавливает модуль и очищает сеанс.")
                note("cable.connector", "Сохранение на Mac и установка по USB",
                     "Файлы появятся в «Мои IPA». Они могут содержать данные аккаунта. Для установки выбери iPhone по кабелю и подтверди очередь после загрузки. Apple Configurator не требуется.")
                HStack(spacing: 14) {
                    Button(store.phase == .preparing ? "Идёт подготовка…" : "Подготовить вход") { store.start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.busy || store.active || store.phase == .preparing)
                    Button("Войти только в Apple Configurator") { tab = .apple }
                }.controlSize(.large)
            }
            .frame(maxWidth: .infinity, alignment: .leading).surface(20)
        }
    }

    private func note(_ icon: String, _ heading: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundColor(.accentSea).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(heading).font(.headline)
                Text(text).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func search(_ prompt: String, _ value: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(prompt, text: value).textFieldStyle(.plain).autocorrectionDisabled()
            if !value.wrappedValue.isEmpty {
                Button { value.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("Очистить поиск")
            }
        }
        .padding(.horizontal, 11).frame(height: 32)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12)))
    }

    private var catalog: some View {
        let key = catalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = PurchaseCatalog.entries.filter { key.isEmpty || $0.matches(key) || String($0.id) == key }
        let owned = Set(store.purchases.map { $0.id })
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                search("Название банка, приложения или App Store ID", $catalogQuery)
                Text("Найдено · \(entries.count)").foregroundColor(.secondary).monospacedDigit()
            }
            Text("Сравниваем по App Store ID с уже загруженными страницами покупок. Совпадение не гарантирует повторную загрузку.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if entries.isEmpty {
                empty("Совпадений нет", "Попробуй название банка или другое название приложения.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entries, id: \.id) { entry in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: entry.brand).font(.headline).lineLimit(1)
                                    Text(verbatim: entry.title).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(verbatim: String(entry.id)).font(.caption.monospaced())
                                    .foregroundColor(.secondary).textSelection(.enabled)
                                if owned.contains(entry.id) && store.phase == .ready {
                                    Button("Открыть в покупках") {
                                        scope = .all
                                        query = String(entry.id)
                                        tab = .history
                                    }
                                } else {
                                    Text(store.phase == .ready ? "Нет среди загруженных" : "Не сверено")
                                        .font(.callout).foregroundColor(.secondary)
                                }
                            }.padding(.vertical, 10)
                            Divider()
                        }
                    }.padding(.horizontal, 12)
                }.surface(0)
            }
            HStack {
                Button("К моим покупкам") { tab = .history }
                Spacer()
                if store.phase == .ready && store.hasMore { moreButton }
            }
        }
    }

    private var moreButton: some View {
        HStack {
            Button("Ещё покупки") { store.more() }
            Button("Загрузить всю историю") { store.loadAll() }
                .help("Читать по 100 покупок за запрос, максимум 10 000. Установочные файлы не скачиваются.")
        }.disabled(store.busy)
    }

    private var history: some View {
        let wanted = Set(work.shoppingList.map { $0.bundleID.lowercased() })
        let installed = work.new?.index ?? [:]
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let exactID = Int64(key)
        let items = store.purchases.filter { item in
            switch scope {
            case .all: break
            case .russian: guard item.brand != nil else { return false }
            case .wanted: guard wanted.contains(item.bundleID.lowercased()) else { return false }
            case .picked: guard store.selected.contains(item.id) else { return false }
            }
            if let exactID { return item.id == exactID }
            return key.isEmpty || item.matches(key)
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                search("Приложение или ID", $query)
                Picker("Фильтр списка", selection: $scope) {
                    Text("Все").tag(Scope.all)
                    Text("Из РФ").tag(Scope.russian)
                    if !wanted.isEmpty { Text("Нужные").tag(Scope.wanted) }
                    Text("Выбранные").tag(Scope.picked)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack {
                Text("Показано \(items.count) из \(store.purchases.count)").monospacedDigit()
                Spacer()
                if store.hasMore { moreButton }
            }.font(.callout).foregroundColor(.secondary)
            if items.isEmpty {
                empty(store.busy ? "Загружаю…" : "Здесь пока пусто",
                      store.hasMore ? "Смени фильтр или загрузи следующую страницу покупок." : "Проверь запрос и выбранный фильтр.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items, id: \.id) { item in
                            purchaseRow(item, installed: installed[item.bundleID.lowercased()] != nil,
                                        wanted: wanted.contains(item.bundleID.lowercased()))
                            Divider()
                        }
                    }.padding(.horizontal, 12)
                }.surface(0)
            }
            footer
        }
    }

    private func purchaseRow(_ item: StorePurchase, installed: Bool, wanted: Bool) -> some View {
        let checked = store.selected.contains(item.id)
        let blocked = store.busy || store.downloaded.contains(item.id) || (!checked && store.selected.count >= 20)
        return HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { store.selected.contains(item.id) }, set: { newValue in
                guard !store.busy, newValue != store.selected.contains(item.id),
                      !newValue || store.selected.count < 20 else { return }
                store.toggle(item)
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.name).font(.headline).lineLimit(1)
                    Text(verbatim: item.bundleID.isEmpty ? "ID " + String(item.id) : item.bundleID)
                        .font(.caption.monospaced()).foregroundColor(.secondary).lineLimit(1)
                }
            }
            .toggleStyle(.checkbox).disabled(blocked)
            .help("App Store ID " + String(item.id))
            Spacer(minLength: 4)
            if let brand = item.brand, brand != item.name {
                Text(verbatim: brand).font(.callout.weight(.medium)).foregroundColor(.accentSea).lineLimit(1)
            }
            if !item.version.isEmpty {
                Text(verbatim: item.version).font(.callout).monospacedDigit().lineLimit(1).foregroundColor(.secondary)
            }
            if store.downloaded.contains(item.id) {
                Label("Скачано", systemImage: "checkmark.circle.fill").foregroundColor(.accentSea)
            } else if installed {
                Label("Есть на новом", systemImage: "iphone").foregroundColor(.secondary)
            } else if wanted {
                Label("Нужно", systemImage: "bookmark.fill").foregroundColor(.accentSea)
            }
        }
        .padding(.vertical, 10).font(.callout)
    }

    private func empty(_ title: String, _ hint: String) -> some View {
        VStack(spacing: 7) {
            Text(title).font(.headline)
            Text(hint).foregroundColor(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).surface()
    }

    private var footer: some View {
        let unavailable = store.busy || work.isBusy || store.selected.isEmpty || store.selected.count > 20
        return VStack(alignment: .leading, spacing: 9) {
            USBTargetBar().disabled(store.busy)
            HStack(spacing: 12) {
                Text("Выбрано \(store.selected.count) из 20").monospacedDigit().font(.headline)
                if !store.selected.isEmpty {
                    Button("Снять выбор") {
                        let picked = store.purchases.filter { store.selected.contains($0.id) }
                        for item in picked { store.toggle(item) }
                    }.buttonStyle(.link).disabled(store.busy)
                }
                Spacer(minLength: 4)
                if !store.records.isEmpty {
                    Button("Журнал") { showLog = true }
                        .popover(isPresented: $showLog) { log }
                }
                if !store.downloaded.isEmpty {
                    Button("Мои IPA") { work.navigate(.ipa) }.disabled(store.busy)
                }
            }
            HStack(spacing: 10) {
                Text("В IPA могут быть данные аккаунта. Храни файлы в личной папке.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                Button("Скачать IPA…") { store.download(work) }
                    .disabled(unavailable)
                    .help("Сохранить на Mac без установки")
                Button("Скачать и установить…") {
                    if let device = work.new?.phone { store.download(work, installOn: device) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(unavailable || work.new?.phone == nil)
                .help("Выбери iPhone. После загрузки проверь файлы и подтверди установку по USB.")
            }.controlSize(.large)
        }
    }

    private var log: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Загрузка IPA").font(.headline)
                Spacer()
                Button("Закрыть") { showLog = false }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(store.records.enumerated()), id: \.offset) { record in
                        Text(verbatim: record.element)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.padding(16).frame(width: 404, height: 268)
    }
}

// Form state exists only while this stage is visible. Recreate native controls
// after submission so the previous values cannot be brought back via Undo.
@MainActor
private struct PurchaseSignIn: View {
    @EnvironmentObject var store: StoreSession
    let asksForCode: Bool

    private enum Input: Hashable { case account, secretEntry, code }
    @FocusState private var focus: Input?
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var generation = UUID()

    private var account: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var digits: String { code.filter { !$0.isWhitespace && $0 != "-" } }
    private var valid: Bool {
        guard store.active, !store.busy else { return false }
        if asksForCode { return digits.utf8.count == 6 && digits.utf8.allSatisfy { (48...57).contains($0) } }
        return !account.isEmpty && !password.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(asksForCode ? "Подтверди вход" : "Вход через ipatool", systemImage: "key.fill")
                    .font(.title2.bold())
                Text(asksForCode
                     ? "Введи шесть цифр с доверенного устройства только для входа, который ты начал сейчас."
                     : "Это форма ZAB Restore. Неофициальный модуль ipatool передаст данные Apple для получения истории покупок.")
                    .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    if asksForCode {
                        Text("Код подтверждения").font(.headline)
                        SecureField("6 цифр", text: $code).focused($focus, equals: .code)
                            .textContentType(nil).onSubmit { submit() }
                    } else {
                        Text("Аккаунт Apple").font(.headline)
                        TextField("Электронная почта", text: $email).focused($focus, equals: .account)
                            .textContentType(nil).onSubmit { focus = .secretEntry }
                        Text("Пароль").font(.headline).padding(.top, 4)
                        SecureField("Пароль аккаунта Apple", text: $password).focused($focus, equals: .secretEntry)
                            .textContentType(nil).onSubmit { submit() }
                    }
                }
                .textFieldStyle(.roundedBorder).autocorrectionDisabled().controlSize(.large)
                .disabled(store.busy).id(generation)
                Button(asksForCode ? "Подтвердить" : "Войти") { submit() }
                    .controlSize(.large).buttonStyle(.borderedProminent).disabled(!valid)
                Text("Пароль и код не сохраняются на диске. Для выхода нажми «Завершить сеанс».")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 450, alignment: .leading).surface(22)
            .frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .onAppear { focus = asksForCode ? .code : .account }
        .onChange(of: store.active) { if !$0 { clear() } }
        .onDisappear { clear() }
    }

    private func submit() {
        guard valid else { return }
        defer { clear() }
        if asksForCode { store.verify(digits) }
        else { store.login(account, password) }
    }

    private func clear() {
        focus = nil
        email = ""
        password = ""
        code = ""
        generation = UUID()
    }
}
