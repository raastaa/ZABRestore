import Foundation

/// Store records retain their original metadata. The optional hint comes only
/// from the numeric App Store ID, never from a title or bundle-name guess.
struct StorePurchase: Codable, Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let bundleID: String
    let version: String

    var brand: String? { PurchaseCatalog.byID[id]?.brand }

    func matches(_ search: String) -> Bool {
        PurchaseCatalog.matches(search, id: id, additional: [name, bundleID, version])
    }
}

struct CatalogEntry: Identifiable, Sendable {
    let id: Int64
    let brand: String
    let title: String

    func matches(_ search: String) -> Bool {
        PurchaseCatalog.matches(search, id: id, additional: [brand, title])
    }
}

/// A small offline index of historical listing names, not an allowlist.
/// Sources and scope are documented in CATALOG.md. No URLs or app packages.
enum PurchaseCatalog {
    static let entries: [CatalogEntry] = [
        .init(id: 492224193, brand: "СберБанк Онлайн", title: "СберБанк Онлайн"),
        .init(id: 1631810724, brand: "СберБанк Онлайн", title: "СБОЛ"),
        .init(id: 6473541769, brand: "СберБанк Онлайн", title: "Учёт Онлайн"),
        .init(id: 6478108541, brand: "СберБанк Онлайн", title: "Умный Онлайн"),
        .init(id: 6499320220, brand: "СберБанк Онлайн", title: "Бюджет Онлайн"),
        .init(id: 6636482626, brand: "СберБанк Онлайн", title: "Бюджет Онлайн"),
        .init(id: 6742457200, brand: "СберБанк Онлайн", title: "Активы Онлайн"),
        .init(id: 6749261529, brand: "СберБанк Онлайн", title: "Финансы Онлайн"),
        .init(id: 6769745089, brand: "СберБанк Онлайн", title: "Семейный Онлайн"),

        .init(id: 564177498, brand: "ВКонтакте", title: "ВКонтакте"),
        .init(id: 6812868768, brand: "ВКонтакте", title: "Вкусняшка: гуляем вместе"),
        .init(id: 6801574428, brand: "ВКонтакте", title: "Во дворе"),
        .init(id: 6447614666, brand: "VK Видео", title: "VK Видео"),
        .init(id: 6836822446, brand: "VK Видео", title: "WatchFlow"),
        .init(id: 1054372220, brand: "VK Музыка", title: "VK Музыка"),
        .init(id: 6805045741, brand: "VK Музыка", title: "Аудиотропа"),
        .init(id: 6739530834, brand: "MAX", title: "MAX"),
        .init(id: 6836433658, brand: "MAX", title: "Teens"),

        .init(id: 455652438, brand: "Т-Банк", title: "Тинькофф"),
        .init(id: 6476151601, brand: "Т-Банк", title: "Т-Старт"),
        .init(id: 6743628763, brand: "Т-Банк", title: "Freelance Case"),
        .init(id: 6748913132, brand: "Т-Банк", title: "EasyCatch Sounder"),
        .init(id: 6751124587, brand: "Т-Банк", title: "VibroGym App"),
        .init(id: 6751548294, brand: "Т-Банк", title: "Clanstrix"),
        .init(id: 6753805477, brand: "Т-Банк", title: "The Birds Voices"),
        .init(id: 6755181069, brand: "Т-Банк", title: "Spotluma"),
        .init(id: 6756064549, brand: "Т-Банк", title: "Craftersy"),
        .init(id: 6760469916, brand: "Т-Банк", title: "Drive Transit App"),
        .init(id: 6774629936, brand: "Т-Банк", title: "Toastmas"),
        .init(id: 6778332772, brand: "Т-Банк", title: "Air Pilot Log"),
        .init(id: 6785551921, brand: "Т-Банк", title: "K8CHEN PRO"),
        .init(id: 6827105501, brand: "Т-Банк", title: "Strata Archeology"),

        .init(id: 472951966, brand: "ВТБ", title: "ВТБ Онлайн"),
        .init(id: 1621707689, brand: "ВТБ", title: "Прайм Баланс Юником"),
        .init(id: 6749962031, brand: "ВТБ", title: "Сириус"),
        .init(id: 6755773033, brand: "ВТБ", title: "Алтай"),

        .init(id: 353127685, brand: "Альфа-Банк", title: "Альфа-Банк"),
        .init(id: 1633409806, brand: "Альфа-Банк", title: "Деньги пришли"),
        .init(id: 6444695749, brand: "Альфа-Банк", title: "Деньги всем"),
        .init(id: 6739035108, brand: "Альфа-Банк", title: "Поровну"),
        .init(id: 6746730236, brand: "Альфа-Банк", title: "Kluch"),
        .init(id: 6755510943, brand: "Альфа-Банк", title: "А-Интерьер"),
        .init(id: 6755534634, brand: "Альфа-Банк", title: "Альфото"),
        .init(id: 6764576497, brand: "Альфа-Банк", title: "Холдер"),
        .init(id: 6832936660, brand: "Альфа-Банк", title: "Арена. Шпионский детектив"),
        .init(id: 6755696667, brand: "Альфа-Банк", title: "Life Compass: Цели и Баланс"),

        .init(id: 1406492297, brand: "Газпромбанк", title: "Газпромбанк"),
        .init(id: 6482298042, brand: "Газпромбанк", title: "Спутник по вопросам"),
        .init(id: 6648796739, brand: "Газпромбанк", title: "В балансе"),
        .init(id: 6755891115, brand: "Газпромбанк", title: "Цифровой сейф"),
        .init(id: 6756115455, brand: "Газпромбанк", title: "GiftMate"),

        .init(id: 899985834, brand: "СберБизнес", title: "СберБизнес"),
        .init(id: 1641287030, brand: "СберБизнес", title: "Поддержка Бизнеса"),
        .init(id: 6497877442, brand: "СберБизнес", title: "Бизнес-трекер"),
        .init(id: 6739614208, brand: "СберБизнес", title: "Бизнес-паспорт"),
        .init(id: 6744931917, brand: "СберБизнес", title: "Бизнес-поток"),
        .init(id: 6755140000, brand: "СберБизнес", title: "Firma"),
        .init(id: 6762198617, brand: "СберБизнес", title: "AI dente"),
        .init(id: 6743345077, brand: "СберKids", title: "KID5"),
        .init(id: 6752469817, brand: "СберKids", title: "Пулп"),
        .init(id: 6760183578, brand: "СберKids", title: "Smart Quiz"),
        .init(id: 6784657360, brand: "СберKids", title: "BookTracker: Reading Room"),
        .init(id: 6789069556, brand: "СберKids", title: "SpeakaBoo"),

        .init(id: 417281773, brand: "Авито", title: "Авито: объявления"),
        .init(id: 6769063290, brand: "Авито", title: "PatrolKit"),
        .init(id: 6786287240, brand: "Авито", title: "Anero: ваш онлайн-помощник"),
        .init(id: 1367959794, brand: "Госуслуги", title: "Госуслуги"),
        .init(id: 1566096745, brand: "Госключ", title: "Госключ"),
        .init(id: 407804998, brand: "Ozon", title: "Ozon"),
        .init(id: 597880187, brand: "Wildberries", title: "Wildberries"),
        .init(id: 481627348, brand: "2ГИС", title: "2ГИС"),
        .init(id: 313877526, brand: "Яндекс Карты", title: "Яндекс Карты и Навигатор"),
        .init(id: 472650686, brand: "Яндекс Go", title: "Яндекс Go"),
        .init(id: 520797969, brand: "Яндекс Музыка", title: "Яндекс Музыка")
    ]

    fileprivate static let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })

    private static let brands: [String: [String]] = [
        "СберБанк Онлайн": ["Сбер Онлайн", "Sber", "Sberbank Online", "Sber Online"],
        "СберБизнес": ["Sber Business", "Сбербанк Бизнес Онлайн"],
        "СберKids": ["Сбер Кидс", "SberKids"],
        "ВКонтакте": ["ВК", "VK", "VKontakte"],
        "VK Видео": ["ВК Видео", "VK Video"],
        "VK Музыка": ["ВК Музыка", "VK Music"],
        "MAX": ["Макс", "Мах", "Мессенджер Макс"],
        "Т-Банк": ["Тинькофф", "Тинькоф", "Tinkoff", "T-Bank", "T-Банк"],
        "ВТБ": ["ВТБ Онлайн", "ВТБ24", "VTB", "VTB Online"],
        "Альфа-Банк": ["Alfa Bank", "Alpha Bank"],
        "Газпромбанк": ["Газпром", "ГПБ", "Gazprombank", "GPB"],
        "Авито": ["Avito"],
        "Госуслуги": ["Gosuslugi", "Госы"],
        "Госключ": ["Goskey"],
        "Ozon": ["Озон"],
        "Wildberries": ["ВБ", "WB", "Вайлдберриз", "Вайлдберис"],
        "2ГИС": ["2GIS", "ДубльГИС"],
        "Яндекс Карты": ["Yandex Maps"],
        "Яндекс Go": ["Яндекс Го", "Яндекс Такси", "Yandex Go"],
        "Яндекс Музыка": ["Yandex Music"]
    ]

    private static let otherNames: [Int64: [String]] = [
        1631810724: ["SBOL"],
        6499320220: ["Budget Online in Your Pocket"],
        6812868768: ["Вкусняшки", "Vkusnyashka", "Vkusnyashki", "com.hvosty.app"],
        6836433658: ["Тинс", "Тинз", "Чаты и войс для игр и друзей", "ru.teens.app"],
        6476151601: ["T-Start"],
        6753805477: ["TBirds"],
        6785551921: ["8PRO"],
        6827105501: ["Страта", "Strata Archaeology"],
        6739035108: ["Делим вместе"],
        6746730236: ["Ключ"],
        6755696667: ["Лайф Компас"],
        6762198617: ["Al dente"]
    ]

    private static func key(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "ё", with: "е").filter { $0.isLetter || $0.isNumber }
    }

    private static let hints = byID.mapValues { entry in
        let aliases = (brands[entry.brand] ?? []) + (otherNames[entry.id] ?? [])
        return ([entry.brand, entry.title] + aliases).map(key)
    }

    fileprivate static func matches(_ search: String, id: Int64, additional: [String]) -> Bool {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return true }
        let query = key(text)
        guard !query.isEmpty else { return false }
        let fields = (hints[id] ?? []) + additional.map(key) + ["id" + String(id)]
        if fields.contains(where: { $0.contains(query) }) { return true }
        // A short brand like "Т Банк" must not match every unrelated bank
        // whose title happens to contain the letter "т".
        let words = text.split(whereSeparator: { $0.isWhitespace }).map { key(String($0)) }
        guard words.count > 1, words.allSatisfy({ $0.count > 1 }) else { return false }
        return words.allSatisfy { word in fields.contains { $0.contains(word) } }
    }
}
