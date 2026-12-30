import Foundation

@main enum TestRunner {
    static func main() throws {
        try runInventoryChecks()
        print("OK • inventory")
        try runUSBChecks()
        print("OK • USB targeting, transfer and installation")
        try runPackageChecks()
        print("OK • package inspection")
        try runPurchaseCatalogChecks()
        print("OK • purchase catalog")
        try runTransferChecks()
        print("OK • migration and installation policy")
    }
}
