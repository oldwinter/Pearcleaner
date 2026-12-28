// Added by oldwinter. Only temporary bundles and in-process doubles are used.
import Foundation

@propertyWrapper struct AppStorage<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value, _ key: String) { self.wrappedValue = wrappedValue }
}
enum UserDefaults {
    static let standard = Defaults()
    struct Defaults {
        func object(forKey key: String) -> Any? {
            precondition(key == "settings.updater.loadOnStartup")
            return true // Signal completion inside this process. No updater is linked.
        }
    }
}

@MainActor final class AppState {
    static let shared = AppState()
    var firstBatch = [URL: AppInfo]()
    var sortedApps = [AppInfo]() {
        didSet {
            for app in sortedApps where app.arch == .empty { firstBatch[app.path] = app }
        }
    }
}

// Both nil and a result containing empty dictionaries occur without an index.
var metadata: [String: [String: Any]]?
func getMDLSMetadata(for paths: [String]) -> [String: [String: Any]]? {
    metadata?.filter { paths.contains($0.key) }
}

private let lock = NSLock()
private(set) var inspected = [String]()
private(set) var measured = [URL]()
func checkAppBundleArchitecture(at path: String) -> Arch {
    lock.withLock { inspected.append(path) }
    return .arm
}
func totalSizeOnDisk(for path: URL) -> Int64 {
    lock.withLock { measured.append(path) }
    return 123
}

extension Bundle { var name: String { "Pearcleaner" } }
extension URL { func localizedName() -> String { deletingPathExtension().lastPathComponent } }
typealias NSImage = String
func printOS(_ message: String) {}
func getEntitlements(for path: String) -> [String]? { nil }
func getTeamIdentifier(for path: String) -> String? { nil }
func getCaskInfo(for name: String, appPath: URL, bundleId: String) -> (caskName: String, autoUpdates: Bool)? { nil }
enum SteamAppInfoFetcher {
    static func checkForSteamGame(launcherPath: URL) -> AppInfo? { nil }
}
enum AppInfoUtils {
    static func fetchAppIcon(for path: URL, wrapped: Bool, md: Bool = false) -> NSImage? { nil }
    static func isWebApp(bundle: Bundle?) -> Bool { false }
    static func isWebApp(appPath: URL) -> Bool { false }
}
enum AppCategoryDetector {
    static func checkForSparkle(bundle: Bundle?, infoDict: [String: Any]?) -> Bool { false }
    static func checkForAppStore(bundle: Bundle?, path: URL, wrapped: Bool) -> Bool { false }
}
