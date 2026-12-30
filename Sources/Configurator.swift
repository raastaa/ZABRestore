import Foundation
#if os(macOS)
import Darwin
import Security
#endif

// Optional standalone route for users who prefer to sign in only with Apple.
enum Configurator {
    private enum Failure: LocalizedError {
        case missing, untrusted, unsupported
        var errorDescription: String? {
            switch self {
            case .missing: return "Для этого способа входа установи Apple Configurator из Mac App Store. Для установки IPA по USB он не нужен."
            case .untrusted: return "Не удалось подтвердить подпись Apple Configurator."
            case .unsupported: return "Для открытия Apple Configurator нужен Mac."
            }
        }
    }

    static func appURL() throws -> URL {
        #if os(macOS)
        let fm = FileManager.default
        for name in ["Apple Configurator.app", "Apple Configurator 2.app"] {
            let app = URL(fileURLWithPath: "/Applications", isDirectory: true).appendingPathComponent(name, isDirectory: true)
            guard fm.fileExists(atPath: app.path) else { continue }
            let signer = "(anchor apple or (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists))"
            guard app.resolvingSymlinksInPath().path == app.path,
                  validSignature(app, requirement: signer + #" and identifier "com.apple.configurator.ui""#)
            else { throw Failure.untrusted }
            return app
        }
        throw Failure.missing
        #else
        throw Failure.unsupported
        #endif
    }

    #if os(macOS)
    private static func validSignature(_ url: URL, requirement: String) -> Bool {
        var code: SecStaticCode?
        var rule: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let noFlags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, noFlags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, noFlags, &rule) == errSecSuccess,
              let rule else { return false }
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }
    #endif

}
