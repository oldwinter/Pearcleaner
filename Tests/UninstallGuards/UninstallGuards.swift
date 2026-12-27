import Foundation

@main
struct UninstallGuards {
    static func main() async throws {
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { print("Timed out"); exit(1) }
        let fm = Foundation.FileManager.default
        try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: fixture) }

        let locations = Locations()
        locations.apps.paths.removeAll { $0 != home && !$0.hasPrefix(home + "/") }
        let manualPaths = locations.apps.paths
        precondition(manualPaths.contains(home + "/Documents"))
        precondition(!manualPaths.contains(home + "/Documents/Tools"))
        precondition(!manualPaths.contains(home + "/Custom/Editor"))

        func url(_ name: String) -> URL { fixture.appendingPathComponent(name) }
        func directory(_ name: String) throws {
            try fm.createDirectory(at: url(name), withIntermediateDirectories: true)
        }
        func file(_ name: String) throws {
            try directory((name as NSString).deletingLastPathComponent)
            try Data("fixture".utf8).write(to: url(name))
        }
        func plist(_ values: [String: String], at path: URL) throws {
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: path)
        }

        let pixel = AppInfo(path: url("Applications/Pixelmator Pro Creator Studio.app"),
                            bundleIdentifier: "com.apple.pixelmator", appName: "Pixelmator Pro Creator Studio",
                            entitlements: ["group.com.apple.pixelmator"], teamIdentifier: "TEAM123456")
        let cad = AppInfo(path: url("Documents/Tools/OpenSCAD.app"),
                          bundleIdentifier: "org.openscad.OpenSCAD", appName: "OpenSCAD")
        let editor = AppInfo(path: url("Applications/Editor.app"), bundleIdentifier: "com.acme.Editor",
                             appName: "Editor", entitlements: ["Preferences", "TEAM123456.EditorGroup"],
                             teamIdentifier: "TEAM123456")
        let browser = AppInfo(path: url("Applications/Google Chrome.app"), bundleIdentifier: "com.google.Chrome",
                              appName: "Google Chrome")

        let pixelFiles = ["Library/Preferences/com.apple.pixelmator.plist",
                          "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/com.apple.pixelmator.sfl3",
                          "Library/Preferences/com.apple.pixelmator.helper.plist",
                          "Library/Preferences/ByHost/com.apple.pixelmator.00000000-0000-0000-0000-000000000000.plist"]
        let pixelDirs = ["Library/Containers/com.apple.pixelmator", "Library/Group Containers/group.com.apple.pixelmator",
                         "Library/Saved Application State/com.apple.pixelmator.savedState",
                         "Library/Caches/com.apple.pixelmator",
                         "Library/Application Support/com.apple.pixelmator"]
        let cadFiles = ["Library/Preferences/org.openscad.OpenSCAD.plist"]
        let cadDirs = ["Library/Application Support/OpenSCAD", "Library/Application Support/Documents/OpenSCAD"]
        let editorFiles = ["Library/Preferences/com.acme.Editor.plist"]
        let editorDirs = ["Library/Application Support/Acme/Editor", "Library/Containers/com.acme.Editor",
                          "Library/Group Containers/TEAM123456.EditorGroup", "Library/Application Scripts/TEAM123456.com.acme.Editor"]
        let browserDirs = ["Library/Application Support/Google/Chrome"]
        let protectedFiles = ["Library/Preferences/com.apple.dock.plist", "Library/Preferences/com.apple.finder.plist",
                              "Library/Preferences/ByHost/com.apple.controlcenter.1234.plist",
                              "Library/Preferences/com.apple.pixelmatorOther.plist", "Library/Preferences/com.acme.Other.plist",
                              "Library/Preferences/net.other.Editor.plist", "Library/Preferences/com.acme.EditorPlus.plist",
                              "Library/Preferences/com.google.Drive.plist", "Library/Preferences/com.acme.Editor.ignored.plist",
                              "Documents/OpenSCAD/model.scad", "Documents/Tools/OpenSCAD.scad",
                              "Documents/Archive/models/OpenSCAD", "Desktop/OpenSCAD.scad", "Downloads/OpenSCAD.zip",
                              "Pictures/OpenSCAD.png", "Movies/OpenSCAD.mov", "Music/OpenSCAD.wav",
                              "Library/CloudStorage/Drive/OpenSCAD",
                              "Library/Mobile Documents/com~apple~CloudDocs/Documents/OpenSCAD"]
        let protectedDirs = ["Library/Containers/com.apple.Safari", "Library/Group Containers/group.com.apple.notes",
                             "Library/Containers/com.apple.Notes/Pixelmator Pro Creator Studio",
                             "Library/Caches/com.apple.Safari", "Library/HTTPStorages/com.apple.Notes",
                             "Library/Application Support/com.apple.Safari/Editor", "Library/WebKit/com.apple.Safari",
                             "Library/Containers/com.acme.EditorPlus", "Library/Group Containers/TEAM123456.Unrelated",
                             "Library/Group Containers/TEAM123456.EditorGroupOther", "Library/Application Scripts/TEAM123456.Other",
                             "Library/Saved Application State/com.apple.finder.savedState", "Library/Preferences/ByHost",
                             "Library/Application Support/Acme/Other", "Library/Application Support/Other/Preferences",
                             "Library/Application Support/Google/Drive", "Library/Application Support/Google",
                             "Custom/Editor", "Documents/OpenSCAD"]
        for name in pixelDirs + cadDirs + editorDirs + browserDirs + protectedDirs { try directory(name) }
        for name in pixelFiles + cadFiles + editorFiles + protectedFiles { try file(name) }
        FolderSettingsManager.shared.fileFolderPathsApps = ["Editor.ignored"]
        try fm.createSymbolicLink(at: url("OpenSCAD"), withDestinationURL: url("Documents/OpenSCAD"))

        let verified = "Library/Containers/" + UUID().uuidString
        let unrelated = "Library/Containers/" + UUID().uuidString
        for (name, owner) in [(verified, pixel.bundleIdentifier), (unrelated, "com.apple.Notes")] {
            try directory(name)
            try plist(["MCMMetadataIdentifier": owner], at: url(name + "/.com.apple.containermanagerd.metadata.plist"))
        }

        var failures = 0
        let scenarios = [(pixel, pixelFiles + pixelDirs + [verified]), (cad, cadFiles + cadDirs),
                         (editor, editorFiles + editorDirs), (browser, browserDirs)]
        let unowned = protectedFiles + protectedDirs + [unrelated, "OpenSCAD"]
        for (app, owned) in scenarios {
            try fm.createDirectory(at: app.path.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try plist(["CFBundleIdentifier": app.bundleIdentifier, "CFBundlePackageType": "APPL"],
                      at: app.path.appendingPathComponent("Contents/Info.plist"))
            precondition(Bundle(url: app.path)?.bundleIdentifier == app.bundleIdentifier)
            let expected = Set(owned.map { url($0).path } + [app.path.path])
            for level in SearchSensitivityLevel.allCases {
                for source in ["scan", "index", "combined"] {
                    locations.apps.paths = source == "index" ? [] : manualPaths
                    // A mock index can return metadata-only matches even for unrelated filenames.
                    NSMetadataQuery.hits = source == "scan" ? [] : (unowned + owned).map(url)
                    let cli = await _Concurrency.Task.detached {
                        AppPathFinder(appInfo: app, locations: locations, sensitivityOverride: level).findPathsCLI()
                    }.value
                    let state = AppState()
                    await withCheckedContinuation { done in
                        AppPathFinder(appInfo: app, locations: locations, appState: state, sensitivityOverride: level) {
                            done.resume()
                        }.findPaths()
                    }
                    let label = "\(app.appName) \(level) \(source)"
                    let selected = Set(state.selectedItems.map(\.path))
                    let listed = Set(state.appInfo!.fileSize.keys.map(\.path))
                    let paths = Set(cli.map(\.path))
                    if selected != paths || listed != paths {
                        print("FAIL \(label) GUI and CLI differ")
                        failures += 1
                    }
                    // Strict Spotlight already requires an exact display name or bundle ID.
                    let required = source == "index" && level == .strict
                        ? expected.filter { [app.appName, app.bundleIdentifier].contains(($0 as NSString).lastPathComponent)
                            || $0 == app.path.path || $0 == url(verified).path }
                        : expected
                    func relative(_ paths: Set<String>) -> [String] {
                        paths.map { String($0.dropFirst(home.count + 1)) }.sorted()
                    }
                    let extra = relative(paths.subtracting(expected))
                    let missing = relative(required.subtracting(paths))
                    if !extra.isEmpty || !missing.isEmpty {
                        print("FAIL \(label) extra \(extra), missing \(missing)")
                        failures += 1
                    }
                }
            }
        }
        if failures > 0 { print("\(failures) failed checks"); exit(1) }
        print("PASS: 36 GUI and CLI discovery comparisons across all sensitivities")
    }
}
