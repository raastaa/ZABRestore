import Foundation

// Fixtures only. Running the test suite never launches Configurator or pairs a phone.
func runConfiguratorChecks() throws {
    enum Problem: Error { case failed(String) }
    func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Problem.failed(message) }
    }
    func reject(_ message: String, _ action: () throws -> Void) throws {
        do { try action() } catch {
            try check(!error.localizedDescription.contains("PRIVATE"), "Leaked device diagnostics")
            return
        }
        throw Problem.failed(message)
    }

    let sample = Data("""
    {
      "Command": "list", "Type": "CommandOutput", "Devices": ["0x1234","0xC","0xBB"],
      "Output": {
        "0x1234": {"ECID":"0x1234","deviceType":"iPhone14,8","name":" Телефон 2 ","UDID":"PRIVATE"},
        "0xC": {"name":"Телефон 1","deviceType":"iPhone16,2"},
        "0xBB": {"name":"Планшет","deviceType":"iPad7,4"},
        "Errors": {"0x1234":{}}
      }
    }
    """.utf8)
    let phones = try Configurator.parseDevices(sample)
    try check(phones == [Phone(id: "0xC", name: "Телефон 1", model: "iPhone16,2"),
                         Phone(id: "0x1234", name: "Телефон 2", model: "iPhone14,8")], "Device listing")
    let none = try Configurator.parseDevices(Data(#"{"Output":{"Errors":{}},"Devices":[]}"#.utf8))
    try check(none.isEmpty, "Empty device list")

    let stream = Data("""
    {"Type":"Progress","Percent":5}
    {"Type":"CommandOutput","Command":"get","Output":{"Errors":{"0xDE":{}},"0x00de":{"installedApps":[{"bundleIdentifier":"com.example.app","displayName":"Пример"}]}},"Devices":["0xDE"]}
    """.utf8)
    let envelope = try Configurator.response(stream, command: "get", ecid: "0xDE")
    let apps = try Inventory.fromDevice(JSONSerialization.data(withJSONObject: envelope), ecid: "0xDE")
    try check(apps.count == 1 && apps.first?.name == "Пример", "Progress and inventory")
    let install = Data(#"{"Type":"CommandOutput","Command":"install-app","Output":{},"Devices":["0xC"]}"#.utf8)
    _ = try Configurator.response(install, command: "install-app", ecid: "0xC")
    try reject("Wrong destination") {
        _ = try Configurator.response(install, command: "install-app", ecid: "0xD")
    }
    try reject("Wrong command") {
        _ = try Configurator.response(install, command: "get", ecid: "0xC")
    }
    try reject("Multiple targets") {
        let many = Data(#"{"Type":"CommandOutput","Devices":["0xC","0xD"]}"#.utf8)
        _ = try Configurator.response(many, command: "install-app", ecid: "0xC")
    }
    for invalid in [
        #"{"Type":"Error","Message":"PRIVATE","Output":{}}"#,
        #"{"Type":"Progress"}"#,
        #"{"Output":{"Errors":{"0xC":{"Description":"PRIVATE"}}}}"#,
        #"{"Errors":{"0xC":"PRIVATE"},"Output":{}}"#,
        #"{"Output":{"0xC":{"ECID":"0xD"}}}"#,
        #"{"Output":{"0xC":{},"0x0c":{}}}"#,
        #"{"Output":{"--foreach":{}}}"#,
        #"{"Output":{"0x0":{}}}"#,
        #"{"Output":{"0x123456789ABCDEF01":{}}}"#,
        "PRIVATE"
    ] {
        try reject("Invalid cfgutil output accepted") {
            _ = try Configurator.parseDevices(Data(invalid.utf8))
        }
    }
    try reject("Output limit") {
        _ = try Configurator.parseDevices(Data(repeating: 32, count: 8 * 1024 * 1024 + 1))
    }
    try reject("Bogus identifier") {
        _ = try Configurator.inventory(Phone(id: "--foreach", name: "PRIVATE", model: "iPhone"))
    }
    try reject("Remote package") {
        guard let url = URL(string: "https://example.invalid/PRIVATE.ipa") else { return }
        try Configurator.install(url, on: phones[0])
    }
    #if !os(macOS)
    try reject("Non-macOS execution") { _ = try Configurator.devices() }
    #endif
}
