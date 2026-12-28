// Modified in the maintenance fork to check GUI startup, settings access and scan errors.
// Modified by oldwinter to simulate a diagnostic during JSON previews and isolate the cache root.
// No real defaults, GUI, helper or trash.
import SwiftUI

let home = ProcessInfo.processInfo.environment["ORPHAN_FIXTURE"]!
private let fixtureCacheDir = home + "/var/folders/ab/current/C/"

// The CLI asks Darwin for this path without constructing GUI Locations.
extension ProtectedSystemData {
    static func confstr(_ name: Int32, _ buffer: UnsafeMutablePointer<CChar>, _ length: Int) -> Int {
        precondition(name == _CS_DARWIN_USER_CACHE_DIR)
        return strlcpy(buffer, fixtureCacheDir, length) + 1
    }
}

// Inject a real Cocoa permission error without changing permissions on disk.
extension ReversePathsSearcher {
    enum FileManager {
        static let `default` = FixtureManager()
    }
    final class FixtureManager: Foundation.FileManager, @unchecked Sendable {
        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            if path == home + "/Optional" && ProcessInfo.processInfo.environment["SETTINGS"] == "denied" {
                throw CocoaError(.fileReadNoPermission)
            }
            let entries = try super.contentsOfDirectory(atPath: path)
            // The scanner filters this link before reporting. Check the real estimator separately.
            if entries.contains("MissingTarget") {
                let link = URL(fileURLWithPath: path).appendingPathComponent("MissingTarget")
                precondition(totalSizeOnDisk(for: link) == 0, "Unavailable sizes must count as zero")
            }
            return entries
        }
    }
}

enum UserDefaults {
    static let standard = MockDefaults()
    struct MockDefaults {
        func persistentDomain(forName domain: String) -> [String: Any]? {
            precondition(domain == "com.alienator88.Pearcleaner")
            precondition(URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent ==
                         ProcessInfo.processInfo.environment["INVOKED_AS"])
            if ProcessInfo.processInfo.environment["SETTINGS"] == "noisy" {
                printOS("Fixture diagnostic")
            }
            switch ProcessInfo.processInfo.environment["SETTINGS"] {
            case "no-scan", "pass-through": fatalError("Unexpected orphan scan")
            case "empty": return ["settings.folders.apps": [String]()]
            case "invalid": return ["settings.folders.zombie": "broken"]
            case "missing": return nil
            default:
                return [
                    "settings.folders.apps": [home + "/Extra"],
                    "settings.folders.zombie": [home + "/Library/Application Support/Excluded", "KeepMe"]
                ]
            }
        }
    }
}

struct Locations {
    static let orphanPaths = [home + "/Library/Application Support", home + "/Optional"]
    let cacheDir = fixtureCacheDir
    struct Category { let paths = orphanPaths }
    let reverse = Category()
    init() { fatalError("GUI locations initialized") }
}
struct FolderSettingsManager {
    static let userApplications = home + "/User/Applications"
    static let defaultAppPaths = [home + "/Applications", userApplications]
    let fileFolderPathsZ: [String] = []
    init() { fatalError("Writing preferences manager initialized") }
}

// Any Spotlight result would omit the second, nested app. The CLI must be
// independent of the index, including when an incomplete response is nonempty.
func getMDLSMetadata(for paths: [String]) -> [String: [String: Any]]? {
    [home + "/Applications/Signal.app": ["kMDItemCFBundleIdentifier": "org.example.Live"]]
}
func getEntitlements(for appPath: String) -> [String]? { ["group.shared.fixture"] }
func isSupportedFileType(at: String) -> Bool { true }
extension URL { func containerNameByUUID() -> String { "" } }
func printOS(_ s: String) { print(s) }
func moveFilesToTrashCLI(at paths: [URL]) -> Bool {
    for path in paths { print("MOCK TRASH\t" + path.path) }
    return true
}
struct HelperToolManager {
    static var shared: Self { fatalError("Helper accessed") }
    var isHelperToolInstalled: Bool { fatalError() }
    enum Action { case install, uninstall }
    func manageHelperTool(action: Action) async { fatalError() }
}
func runSUCommand(_ command: String, skipHelperCheck: Bool) async throws -> (Bool, String) { fatalError() }

// Other subcommands and GUI dependencies only need to type-check.
struct PearcleanerApp: App {
    static func main() {
        precondition(ProcessInfo.processInfo.environment["SETTINGS"] == "pass-through",
                     "Orphan CLI fell through to the GUI")
        print("Normal launch path")
    }
    init() { fatalError("GUI initialized") }
    var body: some Scene { WindowGroup { EmptyView() } }
}
struct AppInfo {
    let appName: String
    let bundleIdentifier: String
    let entitlements: [String]?
    let path: URL
}
class AppState {
    var showProgress = false
    var zombieFile = ZombieFile()
}
struct ZombieFile {
    static let empty = ZombieFile()
    var fileSize = [URL: Int64]()
    var fileIcon = [URL: NSImage?]()
}
enum CurrentPage { case orphans; var title: String { "" } }
struct GlobalConsoleManager {
    static let shared = Self()
    @MainActor func appendOutput(_ output: String, source: String) {}
}
func getIconForFileOrFolderNS(atPath: URL) -> NSImage? { nil }
func killApp(appId: String) async { fatalError() }
struct KeychainPasswordManager {
    static var shared: Self { fatalError() }
    func retrievePassword() -> String? { fatalError() }
    func savePassword(_ password: String) { fatalError() }
}
struct AppInfoFetcher { static func getAppInfo(atPath: URL) -> AppInfo? { fatalError() } }
struct AppPathFinder {
    let appInfo: AppInfo
    let locations: Locations
    func findPathsCLI() -> Set<URL> { fatalError() }
}
