import Foundation

@main enum TestRunner {
    static func main() throws {
        try runInventoryChecks()
        print("OK • inventory")
        try runConfiguratorChecks()
        print("OK • cfgutil responses")
        try runPackageChecks()
        print("OK • package inspection")
        try runTransferChecks()
        print("OK • migration and installation policy")
    }
}
