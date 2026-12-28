// Synthetic home and service doubles for running the production AppPathFinder with macOS CLT.
// Modified by oldwinter to exercise orphan discovery and saved associations in the same home.
// Modified by oldwinter to model the user cache and wait for batched GUI updates.
import SwiftUI

let fixture = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
let home = fixture.path

#if SYNTHETIC_DISCOVERY
@propertyWrapper struct AppStorage<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value, _ key: String) { self.wrappedValue = wrappedValue }
}

enum FileManager {
    static let `default` = FixtureFileManager()
}

final class FixtureFileManager: Foundation.FileManager, @unchecked Sendable {
    var scanEnabled = true
    override var homeDirectoryForCurrentUser: URL { fixture }
    override func urls(for directory: SearchPathDirectory, in domainMask: SearchPathDomainMask) -> [URL] {
        precondition(directory == .libraryDirectory)
        return [fixture.appendingPathComponent("Library")]
    }
    override func containerURL(forSecurityApplicationGroupIdentifier id: String) -> URL? { nil }
    override func contentsOfDirectory(atPath path: String) throws -> [String] {
        precondition(path == home || path.hasPrefix(home + "/"))
        precondition(path != home + "/Library/Caches/LinkCo", "Followed a vendor alias into Projects")
        return scanEnabled ? try super.contentsOfDirectory(atPath: path) : []
    }
    override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?,
                                      options mask: DirectoryEnumerationOptions = []) throws -> [URL] {
        precondition(url.path.hasPrefix(home + "/"))
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}

// Evaluate the production query on synthetic filenames and paths before posting results.
final class NSMetadataQuery: NSObject {
    static var hits: [URL] = []
    static var returnedPaths: Set<String> = []
    static var injectedNegatives: [URL] = []
    var predicate: NSPredicate?
    var searchScopes: [Any] = []
    private(set) var results: [Any] = []
    func start() {
        let scopes = searchScopes.compactMap { ($0 as? URL)?.path }
        precondition(scopes.contains(home + "/Library/Preferences"))
        precondition(scopes.allSatisfy { $0.hasPrefix(home + "/Library/") || $0 == home + "/.config" })
        let matches = Self.hits.filter { url in
            scopes.contains { url.path.hasPrefix($0 + "/") } &&
                predicate!.evaluate(with: ["kMDItemDisplayName": url.lastPathComponent, "kMDItemPath": url.path])
        }
        Self.returnedPaths = Set(matches.map(\.path))
        results = (matches + Self.injectedNegatives).compactMap(NSMetadataItem.init)
        _ = Timer.scheduledTimer(withTimeInterval: 0.001, repeats: false) { _ in
            NotificationCenter.default.post(name: .NSMetadataQueryDidFinishGathering, object: self)
        }
    }
    func stop() {}
    func disableUpdates() {}
}

struct NSMetadataItem {
    let url: URL
    init?(url: URL) { self.url = url }
    func value(forAttribute key: String) -> Any? {
        key == (kMDItemPath as String) ? url.path : nil
    }
}

#if !SYSTEM_ORPHANS
// Only change the test runner's scheduling priority on hosts throttling background work.
func Task(priority: TaskPriority, operation: @escaping () async -> Void) {
    _Concurrency.Task(priority: .userInitiated, operation: operation)
}
#endif
#endif

struct AppInfo {
    let path: URL
    let bundleIdentifier: String
    let appName: String
    var entitlements: [String]? = nil
    var teamIdentifier: String? = nil
    var webApp = false, wrapped = false, steam = false
    var appIcon: NSImage?
    var fileSize: [URL: Int64] = [:]
    var fileIcon: [URL: NSImage?] = [:]
    var arch = ""
}

final class AppState {
    var zombieFile = ZombieFile.empty
    var appInfo: AppInfo?
    var selectedItems: Set<URL> = []
    var progressStep = 0
    var scanFinished: (() -> Void)?
    var showProgress = false {
        didSet { if !showProgress { scanFinished?() } }
    }
}

struct ZombieFile {
    static let empty = ZombieFile()
    var fileSize: [URL: Int64] = [:]
    var fileIcon: [URL: NSImage?] = [:]
}

final class FolderSettingsManager {
    static let shared = FolderSettingsManager()
    var fileFolderPathsApps: [String] = []
    var fileFolderPathsZ: [String] = []
    var folderPaths = [home + "/Applications", home + "/Documents/Tools", home + "/Custom/Editor", home + "/.config/EDITOR/"]
}

struct ZombieFileStorage {
    static var shared = ZombieFileStorage()
    var associations: [URL: [URL]] = [:]
    func getAssociatedFiles(for path: URL) -> [URL] { associations[path] ?? [] }
}

@MainActor struct GlobalConsoleManager {
    static let shared = GlobalConsoleManager()
    func appendOutput(_ message: String, source: String) {}
}
enum CurrentPage { case applications, orphans; var title: String { "" } }
func printOS(_ message: String) {}
func updateOnMain(_ work: @escaping () -> Void) { DispatchQueue.main.async(execute: work) }
func createOptimalChunks(from paths: [URL]) -> [[URL]] { [paths] }
func checkAppBundleArchitecture(at path: String) -> String { "" }
func getIconForFileOrFolderNS(atPath path: URL) -> NSImage? { nil }
func totalSizeOnDisk(for path: URL) -> Int64 { 0 }
func darwinCT() -> (String, String) {
    #if SYSTEM_ORPHANS
    return (home + "/var/folders/ab/current/C/", home + "/Temp")
    #else
    return (home + "/Cache", home + "/Temp")
    #endif
}
