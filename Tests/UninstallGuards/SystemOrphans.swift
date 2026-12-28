// Added by oldwinter for the maintenance fork. Exercise discovery only, with no removal code.
import Foundation

// As in the CLI fixture, replace signing and AlinFoundation's file type check.
func getEntitlements(for path: String) -> [String]? { ["group.example.installed"] }
func isSupportedFileType(at path: String) -> Bool { true }
extension URL { func containerNameByUUID() -> String { "" } }

@main
struct SystemOrphans {
    static func main() async throws {
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { print("Timed out"); exit(1) }
        let fm = Foundation.FileManager.default
        try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: fixture) }
        func url(_ path: String) -> URL { fixture.appendingPathComponent(path) }
        func directory(_ path: String) throws {
            try fm.createDirectory(at: url(path), withIntermediateDirectories: true)
        }
        let scripts = "Library/Application Scripts", groups = "Library/Group Containers"
        let prefs = "Library/Preferences", caches = "Library/Caches", containers = "Library/Containers"
        let host = UUID().uuidString
        let shortcuts = ["group.is.workflow.my", "group.is.workflow.shortcuts"]
        let workflow = [scripts, groups].flatMap { folder in shortcuts.map { folder + "/" + $0 } }
        let printing = ["\(prefs)/org.cups.PrintingPrefs", "\(prefs)/org.cups.PrintingPrefs.plist",
                        "\(prefs)/ByHost/ORG.CUPS.PrintingPrefs.\(host).plist"]
        let thumbnails = "com.apple.quicklook.ThumbnailsAgent"
        let cache = "com.apple.QuickLook.thumbnailcache"
        let quickLook = ["\(containers)/\(thumbnails)", "\(caches)/\(thumbnails)-1",
                         "\(caches)/\(thumbnails)-1/\(cache)", "\(groups)/\(cache)"]
        let alias = "\(caches)/LinkedGroup", relativeAlias = "\(caches)/RelativeGroup"
        let protected = workflow + printing + quickLook
        let orphans = [
            "\(scripts)/group.is.workflow.mytools", "\(scripts)/group.is.workflow.shortcuts.beta",
            "\(scripts)/group.is.workflow.other", "\(scripts)/group-is-workflow-my",
            "\(groups)/group.is.workflow.myapp", "\(caches)/group.is.workflow.my",
            "\(prefs)/org.cups.PrintingPrefsPlus.plist", "\(prefs)/org.cups.Elsewhere.plist",
            "\(prefs)/ByHost/org.cups.PrintingPrefs.other.plist", "\(prefs)/org-cups-PrintingPrefs.plist",
            "\(prefs)/org.cups.PrintingPrefs.helper.plist", "\(prefs)/org.cups.PrintingPrefs.\(host).plist",
            "\(caches)/org.cups.PrintingPrefs.plist", "\(containers)/org.example.ThumbnailsAgent"
        ]
        let owned = ["\(scripts)/group.example.installed", "\(prefs)/org.example.Studio.plist", "\(caches)/Studio"]
        let excluded = "\(prefs)/org.example.KeepMe.plist"
        for path in protected + orphans + owned + [excluded] {
            if path.hasSuffix(".plist") {
                try directory((path as NSString).deletingLastPathComponent)
                try Data("test".utf8).write(to: url(path))
            } else {
                try directory(path)
            }
        }
        try fm.createSymbolicLink(at: url(alias), withDestinationURL: url(workflow[0]))
        try fm.createSymbolicLink(atPath: url(relativeAlias).path, withDestinationPath: "../Group Containers/\(shortcuts[1])")
        let unrelatedLink = "\(caches)/LinkedGone"
        try fm.createSymbolicLink(at: url(unrelatedLink), withDestinationURL: url(orphans[0]))
        try directory("Applications/Studio.app/Contents")
        let app = AppInfo(path: url("Applications/Studio.app"), bundleIdentifier: "org.example.Studio",
                          appName: "Studio", entitlements: getEntitlements(for: "Studio"))
        let info = ["CFBundleIdentifier": app.bundleIdentifier, "CFBundleName": app.appName]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.path.appendingPathComponent("Contents/Info.plist"))
        let inventory = try OrphanInventory(roots: [url("Applications").path], userApplications: url("Applications").path)
        let settings = FolderSettingsManager.shared
        settings.fileFolderPathsZ = ["KeepMe"]
        let locations = Locations()
        locations.apps.paths = locations.apps.paths.filter { $0.hasPrefix(home + "/") }
        locations.reverse.paths = Locations.orphanPaths.filter { $0.hasPrefix(home + "/") }
        var failures = 0
        func check(_ label: String, _ actual: [URL], _ expected: [String]) {
            let result = Set(actual.map { String($0.path.dropFirst(home.count + 1)) })
            let extra = result.subtracting(expected).sorted(), missing = Set(expected).subtracting(result).sorted()
            if !extra.isEmpty || !missing.isEmpty {
                failures += 1
                print("FAIL \(label) extra \(extra), missing \(missing)")
            }
        }

        // Group Containers is a targeted uninstall root, not a default orphan root.
        // Also exercise it as an explicit search location without changing production scope.
        for includeGroups in [false, true] {
            if includeGroups { locations.reverse.paths.append(url(groups).path) }
            let expected = orphans.filter { includeGroups || !$0.hasPrefix(groups + "/") } + [unrelatedLink]
            let cli = ReversePathsSearcher(paths: locations.reverse.paths, exclusions: settings.fileFolderPathsZ,
                                           inventory: inventory)
            check("CLI groups=\(includeGroups)", try cli.reversePathsSearchCLI(), expected)
            let state = AppState()
            let gui = ReversePathsSearcher(appState: state, locations: locations, fsm: settings, sortedApps: [app])
            await withCheckedContinuation { done in gui.reversePathsSearch { done.resume() } }
            check("GUI groups=\(includeGroups)", Array(state.zombieFile.fileSize.keys), expected)
        }

        // Exercise normal discovery, including unrelated metadata results. A matching group
        // entitlement or saved association must not turn shared system data into app data.
        NSMetadataQuery.injectedNegatives = protected.map(url)
        let target = "Applications/Studio.app"
        func uninstall(_ candidate: AppInfo, _ label: String, _ expected: [String], linked: [String] = []) async {
            let cli = await _Concurrency.Task.detached {
                AppPathFinder(appInfo: candidate, locations: locations, sensitivityOverride: .deep).findPathsCLI()
            }.value
            check("uninstall CLI \(label)", Array(cli), expected)
            let state = AppState()
            await withCheckedContinuation { done in
                AppPathFinder(appInfo: candidate, locations: locations, appState: state, sensitivityOverride: .deep) {
                    done.resume()
                }.findPaths()
            }
            check("uninstall GUI \(label)", Array(state.selectedItems), expected + linked)
        }
        await uninstall(app, "unrelated", owned + [target])
        var shared = app
        shared.entitlements = (app.entitlements ?? []) + shortcuts
        await uninstall(shared, "shared groups", owned + [target])
        let nearNames = ["\(caches)/\(thumbnails)-backup", "\(containers)/\(cache)Tools"]
        for path in nearNames { try directory(path) }
        let linked = [orphans[0], unrelatedLink] + nearNames
        ZombieFileStorage.shared.associations[app.path] = (protected + [alias, relativeAlias] + linked).map(url)
        await uninstall(app, "saved associations", owned + [target], linked: linked)
        guard failures == 0 else { exit(1) }
        print("PASS system paths, near names, installed app, exclusions and uninstall associations")
    }
}
