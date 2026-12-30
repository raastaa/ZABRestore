import Foundation

struct Phone: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let model: String

    static func validID(_ id: String) -> Bool {
        let pieces = id.split(separator: "-", omittingEmptySubsequences: false)
        let lengths = pieces.map { $0.utf8.count }
        return (lengths == [8, 16] || lengths == [40]) && id.contains(where: { $0 != "-" && $0 != "0" }) &&
            pieces.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isHexDigit } }
    }
    var valid: Bool {
        Self.validID(id) && model.hasPrefix("iPhone") && model.utf8.count <= 40 &&
            !name.isEmpty && name.utf8.count <= 512 &&
            (name + model).rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
}

// Only fixed errors cross the process boundary. Neither system diagnostics,
// device IDs nor paths from the phone are interpolated into error messages.
enum USBFault: String, Codable, Error, LocalizedError {
    case unsupported, disconnected, trust, service, response, device, transfer, install
    case storage, existing, invalid, space, denied, incompatible, timeout, signature

    var errorDescription: String? {
        switch self {
        case .unsupported: return "В этой версии macOS недоступен системный модуль MobileDevice. Проверь обновления macOS."
        case .disconnected: return "Выбранный iPhone не найден по USB. Проверь кабель и выбери телефон заново."
        case .trust: return "Разблокируй iPhone. Открой его в Finder, подтверди доверие на Mac и iPhone и повтори поиск."
        case .service: return "iPhone не открыл службу установки. Разблокируй его и проверь доверие в Finder."
        case .response: return "Не удалось подтвердить ответ iPhone. Перед повтором обнови список приложений."
        case .device: return "Не удалось однозначно определить iPhone. Подключи только нужный телефон и повтори поиск."
        case .transfer: return "Передача IPA прервалась. Проверь USB-кабель, свободное место и состояние iPhone."
        case .install: return "iOS не подтвердила установку. Проверь аккаунт покупки, совместимость приложения и подпись IPA."
        case .storage: return "Не получилось прочитать временную копию IPA. Проверь свободное место на Mac."
        case .existing: return "Приложение уже есть на iPhone. Установка поверх него отключена."
        case .invalid: return "Копия IPA изменилась или не прошла проверку. Добавь исходный пакет заново."
        case .space: return "На iPhone не хватает места для установки."
        case .denied: return "iOS отклонила установку. Проверь лицензию, подпись приложения и ограничения устройства."
        case .incompatible: return "Приложение несовместимо с этим iPhone или его версией iOS."
        case .timeout: return "iPhone не ответил вовремя. Проверь результат на телефоне перед повтором."
        case .signature: return "Не удалось проверить подпись программы или контрольную сумму USB-модуля."
        }
    }
}

struct USBRequest: Codable {
    enum Action: String, Codable { case check, devices, inventory, install }
    let action: Action
    var target: String? = nil
    var bundle: String? = nil
    var digest: String? = nil

    func validate() throws {
        if action == .inventory || action == .install {
            guard let target, Phone.validID(target) else { throw USBFault.device }
        } else if target != nil { throw USBFault.invalid }
        if action == .install {
            guard let digest, digest.utf8.count == 64, digest.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  let bundle, PackageInspector.validBundleID(bundle) else { throw USBFault.invalid }
        } else if bundle != nil || digest != nil { throw USBFault.invalid }
    }
}

struct USBResult: Codable {
    let action: USBRequest.Action
    var target: String? = nil
    var phones: [Phone]? = nil
    var apps: [AppEntry]? = nil
    var installedBundle: String? = nil
    var failure: USBFault? = nil

    func verified(for request: USBRequest) throws -> USBResult {
        try request.validate()
        guard action == request.action, target == request.target else { throw USBFault.device }
        if let failure { throw failure }
        guard (phones != nil) == (action == .devices), (apps != nil) == (action == .inventory),
              installedBundle == request.bundle else { throw USBFault.response }
        if let phones {
            guard phones.count <= 128, phones.allSatisfy({ $0.valid }),
                  Set(phones.map { $0.id.lowercased() }).count == phones.count else { throw USBFault.device }
        }
        if let apps {
            guard apps.count <= 10000, apps.allSatisfy({ !$0.bundleID.isEmpty && $0.bundleID.utf8.count <= 255 &&
                $0.name.utf8.count <= 512 && $0.version.utf8.count <= 128 }) else { throw USBFault.response }
        }
        return self
    }
}
