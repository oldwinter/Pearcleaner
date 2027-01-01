// Added by oldwinter for the maintenance fork. Exercise discovery only, with no removal code.
// Modified by oldwinter to cover Darwin caches and alternate paths to shared system files.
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
        // Keep the expected orphan outside ByHost clear of generic name exclusions like "cef".
        let host = "11111111-2222-4333-8444-555555555555"
        let shortcuts = ["group.is.workflow.my", "group.is.workflow.shortcuts", "group.is.workflow.my.app"]
        let workflow = [scripts, groups].flatMap { folder in shortcuts.map { folder + "/" + $0 } }
        let printing = ["\(prefs)/org.cups.PrintingPrefs", "\(prefs)/org.cups.PrintingPrefs.plist",
                        "\(prefs)/ByHost/ORG.CUPS.PrintingPrefs.\(host).plist"]
        let thumbnails = "com.apple.quicklook.ThumbnailsAgent"
        let cache = "com.apple.QuickLook.thumbnailcache"
        let darwin = String(darwinCT().0.dropFirst(home.count + 1).dropLast())
        let quickLook = ["\(containers)/\(thumbnails)", "\(caches)/\(thumbnails)-1",
                         "\(caches)/\(thumbnails)-1/\(cache)", "\(groups)/\(cache)",
                         "\(darwin)/\(cache)", "\(darwin)/\(thumbnails)", "\(darwin)/\(thumbnails)/\(cache)"]
        let alias = "\(caches)/LinkedGroup", relativeAlias = "\(caches)/RelativeGroup"
        let protected = workflow + printing + quickLook
        let orphans = [
            "\(scripts)/group.is.workflow.mytools", "\(scripts)/group.is.workflow.shortcuts.beta",
            "\(scripts)/group.is.workflow.other", "\(scripts)/group-is-workflow-my",
            "\(scripts)/group.is.workflow.my.app.beta", "\(scripts)/group.is.workflow.my.other.app",
            "\(scripts)/group.is.workflow.my.application", "\(caches)/group.is.workflow.my.app",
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
        // Keep even a failing saved-association check away from NSWorkspace's folder icon.
        for path in workflow where path.hasSuffix(".app") { try directory(path + "/Contents") }
        try fm.createSymbolicLink(at: url(alias), withDestinationURL: url(workflow[0]))
        try fm.createSymbolicLink(atPath: url(relativeAlias).path, withDestinationPath: "../Group Containers/\(shortcuts[1])")
        let unrelatedLink = "\(caches)/LinkedGone"
        try fm.createSymbolicLink(at: url(unrelatedLink), withDestinationURL: url(orphans[0]))
        let links = [
            "Workflow": "../Application Scripts/group.is.workflow.my.app",
            "Agent": url("\(darwin)/\(thumbnails)").path,
            "Indirect": "RelativeGroup", "ViaParent": "PrefsAlias/org.cups.PrintingPrefs.plist",
            "PrefsAlias": "../Preferences", "Broken": "Missing", "Loop": "Cycle", "Cycle": "Loop",
            "LinkedAgain": "LinkedGone"
        ]
        for (name, destination) in links {
            try fm.createSymbolicLink(atPath: url("\(caches)/\(name)").path, withDestinationPath: destination)
        }
        let parent = "\(caches)/PrefsAlias"
        let directOrphans = [unrelatedLink, "\(caches)/LinkedAgain", parent]
        let pref = url(printing[1]).path
        let privatePath = pref.hasPrefix("/private/") ? String(pref.dropFirst("/private".count)) : "/private" + pref
        let alternateHome = url("AlternateHome")
        try fm.createSymbolicLink(at: alternateHome, withDestinationURL: fixture)
        try fm.createSymbolicLink(atPath: url("\(caches)/Alternate").path, withDestinationPath: privatePath)
        let manualOrphan = "\(darwin)/org.example.QuickLookTool"
        try directory(manualOrphan)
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

        // Neither group containers nor the Darwin cache are default orphan roots.
        for manual in [false, true] {
            var expected = orphans.filter { manual || !$0.hasPrefix(groups + "/") } + directOrphans
            if manual {
                locations.reverse.paths += [url(groups).path, locations.cacheDir, url(parent).path]
                expected.append(manualOrphan)
                for path in orphans where (path as NSString).deletingLastPathComponent == prefs {
                    expected.append(parent + "/" + (path as NSString).lastPathComponent)
                }
            }
            let cli = ReversePathsSearcher(paths: locations.reverse.paths, exclusions: settings.fileFolderPathsZ,
                                           inventory: inventory, cacheDir: locations.cacheDir)
            check("CLI manual=\(manual)", try cli.reversePathsSearchCLI(), expected)
            for stream in [true, false] {
                let state = AppState()
                let gui = ReversePathsSearcher(appState: state, locations: locations, fsm: settings,
                                               sortedApps: [app], streamingMode: stream)
                await withCheckedContinuation { done in
                    state.scanFinished = { done.resume() }
                    gui.reversePathsSearch()
                }
                check("GUI stream=\(stream) manual=\(manual)", Array(state.zombieFile.fileSize.keys), expected)
            }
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
        let spoof = "Applications/Viewer.app"
        try directory(spoof + "/Contents")
        let viewer = AppInfo(path: url(spoof), bundleIdentifier: cache, appName: "Viewer")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": cache], format: .binary, options: 0)
            .write(to: viewer.path.appendingPathComponent("Contents/Info.plist"))
        await uninstall(viewer, "cache ID collision", [spoof])
        let nearNames = ["\(caches)/\(thumbnails)-backup", "\(containers)/\(cache)Tools",
                         "\(darwin)/\(thumbnails)-1a", "\(darwin)/Vendor/\(cache)",
                         "var/folders/ab/other/C/\(cache)", "Volumes/Other/\(darwin)/\(cache)"]
        for path in nearNames { try directory(path) }
        let linked = [orphans[0], unrelatedLink, "\(caches)/LinkedAgain", "\(parent)/org.cups.Elsewhere.plist"] + nearNames
        let unsafe = [alias, relativeAlias, "\(parent)/org.cups.PrintingPrefs.plist", "AlternateHome/" + printing[1]] +
            ["Indirect", "ViaParent", "Agent", "Workflow", "Loop", "Broken", "Alternate"].map { "\(caches)/" + $0 }
        ZombieFileStorage.shared.associations[app.path] = (protected + unsafe + linked).map(url) +
            [URL(fileURLWithPath: privatePath, isDirectory: false)]
        await uninstall(app, "saved associations", owned + [target], linked: linked)
        // These are spelling checks only. Never read the real Data volume or a user cache.
        let policy = ProtectedSystemData(cacheDir: locations.cacheDir, userHome: alternateHome.path)
        precondition(policy.contains(pref))
        let example = ProtectedSystemData(cacheDir: "/var/folders/ab/example/C/")
        precondition(example.contains("/private/var/folders/ab/example/C/\(cache)"))
        precondition(example.contains("/System/Volumes/Data/private/var/folders/ab/example/C/\(thumbnails)-2/\(cache)"))
        precondition(!example.contains("/var/folders/ab/unrelated/C/\(cache)"))
        precondition(!example.contains("/Volumes/Other/var/folders/ab/example/C/\(cache)"))
        for path in [privatePath, "/System/Volumes/Data" + pref, "/System/Volumes/Data/Library/Preferences/org.cups.PrintingPrefs.plist"] {
            if !policy.contains(path) {
                failures += 1
                print("FAIL platform alias for printing preferences")
            }
        }
        guard failures == 0 else { exit(1) }
        print("PASS system paths, near names, installed app, exclusions and uninstall associations")
    }
}
