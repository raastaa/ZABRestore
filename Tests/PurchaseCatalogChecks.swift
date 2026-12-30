import Foundation

func runPurchaseCatalogChecks() throws {
    enum Problem: Error { case failed(String) }
    func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Problem.failed(message) }
    }
    let catalog = PurchaseCatalog.entries
    func ids(_ query: String) -> Set<Int64> {
        Set(catalog.filter { $0.matches(query) }.map(\.id))
    }

    try check(Set(catalog.map(\.id)).count == catalog.count, "Duplicate App Store ID")
    try check(catalog.allSatisfy { $0.id > 0 && !$0.title.isEmpty && !$0.brand.isEmpty }, "Incomplete hint")
    try check(ids("  \n").count == catalog.count, "Blank filter")
    try check(ids("---").isEmpty, "Empty normalized text should not match everything")
    try check(ids("ВКусняшки") == [6812868768], "VK nickname")
    try check(ids("VK  гуляем") == [6812868768], "VK and listing text")
    try check(ids("ВКОНТАКТЕ") == [564177498, 6812868768, 6801574428], "VK group")
    try check(ids("вк видео").contains(6836822446), "Video is separate")
    try check(ids("TeEnS") == [6836433658] && ids("тинс") == [6836433658], "Teens names")
    try check(ids("Макс") == [6739530834, 6836433658], "MAX group")
    try check(ids("БЮДЖЕТ-онлайн") == [6499320220, 6636482626], "Same title with different IDs")
    try check(ids("Учет онлайн") == [6473541769], "Letter yo")
    try check(ids("Сбер семейный") == [6769745089], "Two search terms")
    try check(ids("Делим вместе") == [6739035108] && ids("поровну") == [6739035108], "Alternate title")
    try check(ids("Tinkoff") == ids("Т банк") && ids("Tinkoff").contains(6827105501), "T-Bank spelling")
    try check(ids("id6755773033") == [6755773033], "Exact numeric card")
    try check(ids("vtb").contains(6749962031) && ids("alfa").contains(6755534634), "Bank aliases")
    try check(ids("sber kids").contains(6784657360), "Children's app")

    let data = Data(#"{"id":6812868768,"name":"Заметка","bundleID":"","version":"1.0.4"}"#.utf8)
    let record = try JSONDecoder().decode(StorePurchase.self, from: data)
    try check(record.brand == "ВКонтакте" && record.name == "Заметка" && record.bundleID.isEmpty,
              "Numeric lookup preserves the original fields")
    try check(record.matches("вкусняшки") && record.matches("6812868768") && record.matches("Заметка"),
              "Purchase search supports hints and original values")
    let encoded = try JSONEncoder().encode(record)
    let keys = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    try check(keys?.count == 4 && keys?["brand"] == nil, "Do not persist inferred fields")
    try check(try JSONDecoder().decode(StorePurchase.self, from: encoded) == record, "Purchase round trip")
    let unknown = StorePurchase(id: 9900000001, name: "Teens", bundleID: "org.example.demo", version: "3")
    try check(unknown.brand == nil && !unknown.matches("Макс"), "No association from title alone")
    try check(unknown.matches("org.example") && unknown.matches("Teens") && unknown.matches("9900000001"),
              "Unknown purchases remain searchable")
}
