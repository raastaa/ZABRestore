#!/usr/bin/env python3
"""Local source guard. Does not build, run, upload or modify the application."""

import plistlib
import re
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
MODULES = {
    "AppKit", "Compression", "CryptoKit", "Darwin", "Foundation",
    "Security", "SwiftUI", "UniformTypeIdentifiers",
}
STORE = re.compile(r'"https://apps\.apple\.com/(?:[a-z]{2}/)?app/(?:apple-configurator/)?id1037126344(?:\?mt=12)?"')
RULES = {
    "сетевой API": (
        r"\b(?:NS)?(?:URLSession|URLConnection|URLRequest|URLProtocol|NetService)\w*"
        r"|\b(?:NWConnection|NWListener|NWBrowser|NWPathMonitor|CFHTTP|CFSocket|CFStreamCreatePairWithSocket|"
        r"WKWebView|WebView|AsyncImage|WebSocket|CKContainer|NSUbiquitousKeyValueStore)\w*"
        r"|\b(?:socket|connect|getaddrinfo|gethostbyname|sendto|recvfrom|bind|listen)\s*\("
    ),
    "внешняя ссылка": r"(?i)\b(?:https?|wss?|s?ftp|mailto|ssh|smb|itms-apps):|\.openURL\b",
    "учётные данные": (
        r"(?i)\b(?:securefield|nssecuretextfield|urlcredential|secauthorization|secitem|"
        r"seckeychain|asauthorization|nshttpcookie|httpcookiestorage|keychain)\w*"
        r"|\b(?:var|let|func|case)\s+\w*(?:password|passwd|passcode|authcode|onetimecode|"
        r"appleid|appleaccount|usertoken|authtoken|credential|secretkey|loginemail|twofactor)\w*"
        r"|\.(?:password|newpassword|onetimecode)\b"
    ),
    "телеметрия или запись в журнал": (
        r"(?i)\b(?:firebase|crashlytics|sentrysdk|appcenter|amplitude|mixpanel|"
        r"telemetry|analytics|appmetrica|posthog|oslog|logger)\w*|\b(?:nslog|print|debugPrint|dump)\s*\("
    ),
    "оболочка или сторонний код": (
        r"\b(?:NSTask|NSAppleScript|NSUserAppleScriptTask|OSAScript|JSContext|NSClassFromString|"
        r"NSXPCConnection|SMAppService|LSOpen\w*|AuthorizationExecuteWithPrivileges)\b"
        r"|\bsystem\s*\((?!\s*size\s*:)"  # SwiftUI Font.system(size: ...) is a font.
        r"|\b(?:popen|exec[lv]\w*|posix_spawn\w*|fork|dlopen|dlsym)\s*\("
        r"|/(?:usr/)?bin/(?:sh|zsh|bash|env|curl|python\w*|osascript|open)\b"
        r"|@(?:_silgen_name|_cdecl)\b"
    ),
    "другой способ запуска": r"\bNSWorkspace\b|\.(?:launchPath|launchApplication|openApplication)\b",
}

# Guard the only two process boundaries. A change here requires human review.
OPEN_APP = re.compile(
    r"try\s+Configurator\.appURL\(\)\s*}\)\s*\{\s*url\s+in\s+"
    r"(NSWorkspace\.shared\.openApplication\(at:\s*url,\s*configuration:\s*\.init\(\)\))"
)
RUN = re.compile(r"(?<![.\w])run\s*\(([^)]*)\)")
EXPECTED = [
    '["list"],seconds:15',
    '["-e",ecid,"get","installedApps"],seconds:45',
    '["-e",ecid,"install-app",url.path],seconds:240',
]


def line_at(text, match):
    return text.count("\n", 0, match.start()) + 1


def check_swift(name, text):
    """Return locations only. A finding may itself contain sensitive data."""
    findings = []
    if name == "Workspace.swift":
        text = OPEN_APP.sub(lambda m: m.group(0).replace(m.group(1), ""), text)
    if name == "PurchaseViews.swift":
        for literal in ('SecureField("6 цифр", text: $code)', 'SecureField("Пароль аккаунта Apple", text: $password)',
                        '@State private var password = ""', 'case account, secretEntry, code'):
            if text.count(literal) != 1:
                findings.append("проверь временные поля входа")
            text = text.replace(literal, "")
    if name == "StoreProcess.swift":
        for literal in ("private let worker = Process()", "worker.executableURL = binary", 'worker.arguments = testMode ? ["--self-test"] : []',
                        'root.appendingPathComponent("Contents/Helpers/ZABPurchases")',
                        "try PackageInspector.digest(binary) == expected", "SecStaticCodeCheckValidity(code, flags, nil)",
                        "worker.standardInput = input", "worker.standardError = FileHandle.nullDevice", "try worker.run()"):
            if text.count(literal) != 1:
                findings.append("изменился запуск модуля покупок")
            text = text.replace(literal, "")
        text = text.replace("does not read Keychain or speak HTTP", "")
    if name in {"StoreSession.swift", "PurchaseViews.swift", "StoreProcess.swift"}:
        if re.search(r"UserDefaults|@AppStorage|@SceneStorage|NSPasteboard|NSUbiquitous|NSKeyedArchiver|write\(to:|\.environment\[", text):
            findings.append("обнаружен канал сохранения данных входа")
    text = STORE.sub('""', text)
    for reason, pattern in RULES.items():
        for matched in re.finditer(pattern, text):
            findings.append(f"{line_at(text, matched)} · {reason}")
    for matched in re.finditer(r"\bimport\s+(\w+)", text):
        if matched.group(1) not in MODULES:
            findings.append(f"{line_at(text, matched)} · проверь импорт модуля")

    if name == "Configurator.swift":
        compact = re.sub(r"\s+", "", text)
        permitted = (
            "letprocess=Process()",
            'process.executableURL=tryappURL().appendingPathComponent("Contents/MacOS/cfgutil")',
            'process.arguments=["--format","JSON"]+arguments',
            "tryprocess.run()",
            "SecStaticCodeCheckValidity(code,flags,rule)==errSecSuccess",
            "validSignature(tool,requirement:signer)",
        )
        if not all(compact.count(fragment) == 1 for fragment in permitted):
            findings.append("изменился запуск или контроль подписи Apple Configurator")
        invocations = [re.sub(r"\s+", "", value) for value in RUN.findall(text)]
        if sorted(v for v in invocations if not v.startswith("_arguments:")) != sorted(EXPECTED):
            findings.append("изменился набор вызовов cfgutil")
        # Allow only the declarations above, not an additional launcher.
        text = re.sub(r"\blet\s+process\s*=\s*Process\(\)", "", text, count=1)
        text = re.sub(r"process\.(?:executableURL|arguments)\s*=", "", text, count=2)
    for matched in re.finditer(r"\bProcess\b|\.(?:executableURL|arguments)\s*=", text):
        findings.append(f"{line_at(text, matched)} · запуск дополнительного процесса")
    return findings


def check_config(path, text):
    if path.suffix in (".plist", ".entitlements"):
        obj = plistlib.loads(text.encode("utf-8"))
        checks = {
            "com.apple.security.network.client", "com.apple.security.network.server",
            "com.apple.security.cs.disable-library-validation", "keychain-access-groups",
            "NSLocalNetworkUsageDescription", "NSBonjourServices", "NSAppTransportSecurity",
            "NSAppleEventsUsageDescription", "SUFeedURL",
        }
        return [f"проверь ключ {key}" for key in sorted(checks) if obj.get(key)]
    flags = r"PBXShellScriptBuildPhase|XCRemoteSwiftPackageReference|DYLD_INSERT_LIBRARIES|NSAllowsArbitraryLoads|ENABLE_OUTGOING_NETWORK_CONNECTIONS\s*=\s*YES"
    return [f"{line_at(text, m)} · проверь параметры сборки Xcode" for m in re.finditer(flags, text)]


def main():
    sources = ROOT / "Sources"
    if sources.is_symlink() or not sources.is_dir():
        print("Не найдена локальная папка Sources.", file=sys.stderr)
        return 1
    paths = sorted(sources.rglob("*"))
    swift = [p for p in paths if p.suffix == ".swift"]
    configs = sorted(set(ROOT.glob("*.xcodeproj/project.pbxproj")) |
                     set(ROOT.glob("*.xcconfig")) | set(ROOT.glob("*.entitlements")) |
                     set(ROOT.glob("Resources/*.entitlements")) | set(ROOT.glob("Resources/Info.plist")))
    errors = []
    for name in ("Configurator.swift", "Inventory.swift", "Transfer.swift", "PackageInspector.swift",
                 "Workspace.swift", "RestoreApp.swift", "LibraryViews.swift", "StoreProcess.swift",
                 "StoreSession.swift", "PurchaseTransfer.swift", "PurchaseViews.swift", "PurchaseCatalog.swift"):
        if sources / name not in swift:
            errors.append(f"нет обязательного файла Sources/{name}")
    for path in paths + configs:
        label = path.relative_to(ROOT)
        if path.is_symlink() or path.resolve() != path:
            errors.append(f"{label} · символическая ссылка")
            continue
        if path.is_dir() or path.name == ".DS_Store":
            continue
        if path not in swift and path not in configs:
            errors.append(f"{label} · неожиданный файл среди исходников")
            continue
        try:
            text = path.read_text(encoding="utf-8")
            issues = check_swift(str(path.relative_to(sources)), text) if path in swift else check_config(path, text)
            errors.extend(f"{label} · {issue}" for issue in issues)
        except (OSError, ValueError, plistlib.InvalidFileException):
            errors.append(f"{label} · файл не удалось проверить")
    helper = ROOT / "PurchaseHelper"
    go_sources = {p.name for p in helper.glob("*.go") if not p.name.endswith("_test.go")}
    if go_sources != {"main.go", "network.go", "receipt.go"}:
        errors.append("изменился набор файлов модуля покупок")
    client = (helper / "main.go").read_text(encoding="utf8")
    network = (helper / "network.go").read_text(encoding="utf8")
    for literal in ('if k == "account"', "clear(v)", 'logged.Account.Password = ""', "transientCookies{jar}",
                    "s.owned[id]", "s.store.OwnedApps(", "s.store.Download(", "restrictNetwork()"):
        if literal not in client:
            errors.append("проверь обработку покупок")
    if re.search(r'\.Purchase\(|\.AccountInfo\(|(os|ioutil)\.WriteFile|os\.Setenv|\b(log|fmt)\.\w+|os/exec|keychain\.New|persistent-cookiejar|InsecureSkipVerify', client+network):
        errors.append("проверь запись секретов, сеть и автоматические покупки")
    if network.count("https://files.pythonhosted.org/") != 2 or "t.Proxy = appleOnly" not in network:
        errors.append("проверь сетевую политику")
    print(f"Проверено файлов Swift — {len(swift)}, файлов конфигурации — {len(configs)}.")
    for message in errors:
        print(message, file=sys.stderr)
    if errors:
        print("Требуется ручная проверка.", file=sys.stderr)
        return 1
    print("В проверенных файлах совпадений с запрещёнными шаблонами нет. Исполняемые файлы не проверялись.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
