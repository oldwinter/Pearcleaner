// Added by oldwinter. Exercise both phases of getSortedApps, including the actual main-actor updates.
import Foundation

private func app(_ root: URL, _ name: String, _ info: [String: Any]) throws -> URL {
    let url = root.appendingPathComponent(name + ".app", isDirectory: true)
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return url
}

@main @MainActor enum Regression {
    static var failures = 0
    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            print("FAIL \(message)")
            failures += 1
        }
    }

    static func stream(_ roots: [String]) async -> [AppInfo] {
        let state = AppState.shared
        state.sortedApps = []
        state.firstBatch = [:]
        let signals = NotificationCenter.default.notifications(named: .init("AllAppsFullyLoaded"))
        let start = inspected.count
        check(getSortedApps(paths: roots, useStreaming: true).isEmpty, "results must arrive asynchronously")
        for await _ in signals { break }
        let apps = state.sortedApps
        check(inspected.count - start == apps.count, "expensive inspections occur only once per app")
        check(apps.allSatisfy { $0.arch == .arm && ($0.wrapped || $0.steam || state.firstBatch[$0.path]?.id == $0.id) },
              "upgrades preserve the streamed rows")
        check(apps.map { $0.appName.sortKey } == apps.map { $0.appName.sortKey }.sorted(), "sorted rows")
        return apps
    }

    static func checkCachedBundle(in root: URL) throws {
        let path = try app(root, "Installing", ["CFBundleName": "Installing"])
        guard let cached = Bundle(url: path) else { throw CocoaError(.fileReadUnknown) }
        check(cached.infoDictionary?["CFBundleIdentifier"] == nil, "start with an incomplete bundle")
        _ = try app(root, "Installing", ["CFBundleIdentifier": "org.example.installing",
            "CFBundleName": "Installing", "CFBundleShortVersionString": " \n", "CFBundleVersion": "37"])
        let recovered = withExtendedLifetime(cached) {
            MetadataAppInfoFetcher.getAppInfoMini(fromMetadata: [:], atPath: path)
        }
        check(recovered?.appVersion == "37" && recovered?.bundleIdentifier == "org.example.installing",
              "recover missing fields from the current plist despite a primed cache")

        for hasID in [false, true] {
            let name = hasID ? "HasID" : "NameOnly"
            let id = "org.example." + name
            var info = ["CFBundleName": name]
            if hasID { info["CFBundleIdentifier"] = id }
            let url = try app(root, name, info)
            guard let primed = Bundle(url: url) else { throw CocoaError(.fileReadUnknown) }
            check(primed.infoDictionary?["CFBundleVersion"] == nil, "prime without build")
            _ = try app(root, name, ["CFBundleIdentifier": id, "CFBundleShortVersionString": "2.1",
                "CFBundleVersion": "72", "SUFeedURL": "https://example.invalid/feed.xml"])
            let full = withExtendedLifetime(primed) {
                MetadataAppInfoFetcher.getAppInfoMini(fromMetadata: [:], atPath: url)
                    .map { MetadataAppInfoFetcher.upgradeToFullAppInfo(mini: $0) }
            }
            check(full?.appVersion == "2.1" && full?.appBuildNumber == "72", "\(name) upgraded build")
            check(full?.hasSparkle == true, "\(name) upgraded Sparkle detection")
            let direct = withExtendedLifetime(primed) { AppInfoFetcher.getAppInfo(atPath: url) }
            check(direct?.appVersion == "2.1" && direct?.appBuildNumber == "72" && direct?.hasSparkle == true,
                  "\(name) direct full load")
        }
    }

    static func checkCask(_ item: AppInfo?, _ route: String) {
        guard let item, item.cask == "fixture" else { check(false, "\(route) missing cask"); return }
        // The hybrid check takes the higher release, then compares builds only on a tie.
        let installed = Version(versionNumber: "2.1.0", buildNumber: nil)
        let release = Version(versionNumber: item.appVersion, buildNumber: nil)
        let available = Version(versionNumber: "2.2.0", buildNumber: nil)
        check(available > (release > installed ? release : installed), "\(route) build masked 2.2.0")
        check(item.appVersion.isEmpty && item.appBuildNumber == "1024", "\(route) separate cask build")
    }

    static func checkSpecialBundles(in home: URL) async throws {
        let root = home.appendingPathComponent("Special")
        let outer = root.appendingPathComponent("Mobile.app")
        let wrapper = outer.appendingPathComponent("Wrapper")
        _ = try app(wrapper, "Inner", ["CFBundleIdentifier": "org.example.mobile", "CFBundleVersion": "12"])
        try Data().write(to: wrapper.appendingPathComponent("iTunesMetadata.plist"))
        let ambiguous = root.appendingPathComponent("Ambiguous.app/Wrapper")
        _ = try app(ambiguous, "First", ["CFBundleIdentifier": "org.example.first"])
        _ = try app(ambiguous, "Second", ["CFBundleIdentifier": "org.example.second"])
        let link = root.appendingPathComponent("Linked.app/Wrapper")
        try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link.appendingPathComponent("Alias.app"),
                                                  withDestinationURL: wrapper.appendingPathComponent("Inner.app"))
        let launcher = try app(root, "Game", ["CFBundleName": "Game"])
        let game = home.appendingPathComponent("Library/Application Support/Steam/steamapps/common/Game")
        _ = try app(game, "Game", ["CFBundleIdentifier": "org.example.game"])
        for fields in [[:], ["kMDItemFSName": "Mobile.app"]] as [[String: Any]] {
            metadata = [outer.path: fields, launcher.path: [:],
                        ambiguous.deletingLastPathComponent().path: [:], link.deletingLastPathComponent().path: [:]]
            let rows = await stream([root.path])
            check(rows.count == 1 && rows.first?.bundleIdentifier == "org.example.mobile"
                  && rows.first?.wrapped == true && rows.first?.isAppStore == true,
                  "single wrapped payload, no inferred identity from a matching Steam folder")
        }
        metadata = nil
        let legacy = await stream([root.path])
        check(legacy.count == 2, "ambiguous and linked wrapper payloads are not identified")
        check(legacy.contains { $0.steam && $0.bundleIdentifier == "org.example.game" },
              "preserve existing Steam fallback when there is no metadata item")
        check(legacy.contains { $0.wrapped && $0.isAppStore }, "preserve wrapper flags")
    }

    static func main() async throws {
        alarm(15)
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath() == home.resolvingSymlinksInPath()
        else { print("Expected a temporary home"); exit(2) }
        let root = home.appendingPathComponent("Applications")
        let missing = home.appendingPathComponent("NotMounted").path
        let info: [String: Any] = [
            "CFBundleIdentifier": "org.example.editor", "CFBundleDisplayName": "Bundle Editor",
            "CFBundleName": "Editor", "CFBundleShortVersionString": "2.1", "CFBundleVersion": "72"
        ]
        let editor = try app(root, "Editor", info)
        let duplicate = try app(root, "Other/Editor", info)
        let unknown = try app(root, "NoVersion", ["CFBundleIdentifier": "org.example.unknown"])
        let build = try app(root, "Build", ["CFBundleIdentifier": "org.example.build",
            "CFBundleShortVersionString": "", "CFBundleVersion": "42", "CFBundleName": "Build Only"])
        let protected = try app(root, "Pearcleaner", info)
        _ = try app(root, "Safari", info)
        _ = try app(root, "Utilities/Utility", info)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Alias.app"), withDestinationURL: editor)
        let roots = [root.path, missing]
        let expected: Set<URL> = [editor, duplicate, unknown, build]
        metadata = Dictionary(uniqueKeysWithValues: expected.map { ($0.path, [:]) })
        let unindexed = await stream(roots)
        print("Empty metadata dictionaries: \(unindexed.count)/\(expected.count) apps")
        check(Set(unindexed.map(\.path)) == expected, "every metadata dictionary empty")

        let date = Date(timeIntervalSince1970: 1234)
        let indexed: [String: Any] = ["kMDItemCFBundleIdentifier": "org.example.indexed",
            "kMDItemDisplayName": "Indexed.app", "kMDItemLogicalSize": Int64(999), "kMDItemLastUsedDate": date]
        metadata = [editor.path: [:], duplicate.path: indexed,
                    unknown.path: ["kMDItemFSName": "NoVersion.app"], protected.path: indexed]
        let measuredBefore = measured.count
        let mixed = await stream(roots)
        check(Set(mixed.map(\.path)) == expected, "mixed metadata, duplicates, protected paths and symlinks")
        let rows = AppState.shared.firstBatch
        check(rows[editor]?.bundleIdentifier == "org.example.editor" && rows[editor]?.appName == "Bundle Editor"
              && rows[editor]?.appVersion == "2.1", "empty metadata recovers bundle identity, name and version")
        check(rows[unknown]?.appVersion == "" && rows[unknown]?.appName == "NoVersion", "version is optional")
        check(rows[build]?.appVersion == "42", "missing path in metadata and empty short version")
        check(rows[duplicate]?.bundleIdentifier == "org.example.indexed" && rows[duplicate]?.appName == "Indexed"
              && rows[duplicate]?.bundleSize == 999 && rows[duplicate]?.lastUsedDate == date,
              "valid metadata takes priority")
        check(!measured.dropFirst(measuredBefore).contains(duplicate) && rows[editor]?.bundleSize == 123,
              "size fallback only if needed")
        check(mixed.first { $0.path == editor }?.appBuildNumber == "72", "separate build number after upgrade")

        metadata = nil
        let offline = await stream(roots)
        check(Set(offline.map(\.path)) == expected, "no metadata response")
        check(offline.filter { $0.bundleIdentifier == "org.example.editor" }.count == 2, "same ID at two paths")
        check(offline.first { $0.path == build }?.appVersion == "42", "streamed build without short version")
        try checkCachedBundle(in: home.appendingPathComponent("Cache"))
        try await checkSpecialBundles(in: home)

        let casks = home.appendingPathComponent("Casks")
        let cask = try app(casks, "Fixture", ["CFBundleIdentifier": "org.example.cask",
            "CFBundleShortVersionString": " \t\n", "CFBundleVersion": "1024"])
        metadata = [cask.path: ["kMDItemCFBundleIdentifier": "org.example.cask",
                               "kMDItemDisplayName": "Fixture.app", "kMDItemLogicalSize": Int64(999)]]
        checkCask(await stream([casks.path]).first, "indexed")
        metadata = nil
        checkCask(await stream([casks.path]).first, "unindexed")

        let invalidRoot = home.appendingPathComponent("Broken")
        for value in ["", " \n", "org.example.bad id", 42, ["invalid"]] as [Any] {
            let partial = ["kMDItemCFBundleIdentifier": value, "kMDItemDisplayName": " \n",
                           "kMDItemLastUsedDate": date] as [String: Any]
            let mini = MetadataAppInfoFetcher.getAppInfoMini(fromMetadata: partial, atPath: editor)
            check(mini?.bundleIdentifier == "org.example.editor" && mini?.appName == "Bundle Editor"
                  && mini?.lastUsedDate == date, "partial metadata \(String(reflecting: value))")
            let bad = try app(invalidRoot, UUID().uuidString, ["CFBundleIdentifier": value,
                "CFBundleName": "Unknown", "CFBundleShortVersionString": "1.0"])
            check(MetadataAppInfoFetcher.getAppInfoMini(fromMetadata: partial, atPath: bad) == nil,
                  "no fabricated identity for \(String(reflecting: value))")
        }
        let malformed = try app(invalidRoot, "MissingID", ["CFBundleName": "Missing"])
        check(MetadataAppInfoFetcher.getAppInfoMini(fromMetadata: [:], atPath: malformed) == nil, "missing ID")
        for name in ["Corrupt", "Absent"] {
            let url = invalidRoot.appendingPathComponent(name + ".app")
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            if name == "Corrupt" { try Data([0xff, 0x00]).write(to: contents.appendingPathComponent("Info.plist")) }
            check(MetadataAppInfoFetcher.getAppInfoMini(fromMetadata: indexed, atPath: url) == nil,
                  "\(name) plist with a stale indexed ID")
        }
        check(await stream([invalidRoot.path]).isEmpty, "unidentified entries excluded from streaming")
        checkCask(getSortedApps(paths: [casks.path]).first, "full")
        let newer = try app(casks, "Newer", ["CFBundleIdentifier": "org.example.cask",
            "CFBundleShortVersionString": "2.3.0", "CFBundleVersion": "1024"])
        let release = AppInfoFetcher.getAppInfo(atPath: newer)
        check(release?.appVersion == "2.3.0" && release?.appBuildNumber == "1024",
              "a real release remains separate from the cask build")
        check(getSortedApps(paths: [invalidRoot.path]).isEmpty, "unidentified entries excluded from full mode")
        let full = getSortedApps(paths: roots)
        check(Set(full.map(\.path)) == expected && full.first { $0.path == build }?.appVersion == "42",
              "full load without an index uses the build")

        // The independent, stricter inventory must still fail closed even with good apps present.
        let optional = home.appendingPathComponent("Optional").path
        let inventory = try OrphanInventory(roots: [root.path, optional], userApplications: optional)
        check(inventory.apps.count == 8, "complete inventory retains protected apps, duplicates and linked app")
        for extra in [invalidRoot.path, missing] {
            do {
                _ = try OrphanInventory(roots: [root.path, extra], userApplications: optional)
                check(false, "accepted incomplete inventory")
            } catch is OrphanInventory.Failure {}
        }
        guard failures == 0 else { exit(1) }
        print("PASS offline inventory, streaming, full load and completeness checks")
    }
}
