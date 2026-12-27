// Exercise the actual finder through both entry points. No uninstall code is linked.
import Foundation

@main
struct UninstallGuards {
    struct Scenario {
        let app: AppInfo
        let owned: [String]
        let target: String

        init(_ name: String, _ id: String, _ owned: [String] = [], path: String? = nil,
             entitlements: [String]? = nil, wrapped: Bool = false, steam: Bool = false) {
            target = path ?? "Applications/\(name).app"
            let bundle = wrapped ? target + "/Wrapper/Inner.app" : target
            app = AppInfo(path: fixture.appendingPathComponent(bundle), bundleIdentifier: id, appName: name,
                          entitlements: entitlements, teamIdentifier: "TEAM123456", wrapped: wrapped, steam: steam)
            self.owned = owned
        }
    }

    static func main() async throws {
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { print("Timed out"); exit(1) }
        let fm = Foundation.FileManager.default
        try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: fixture) }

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

        let byHost = "00000000-0000-0000-0000-000000000000.plist"
        let recent = "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
        let verified = "Library/Containers/" + UUID().uuidString
        let unrelated = "Library/Containers/" + UUID().uuidString
        let scenarios = [
            Scenario("Pixelmator Pro Creator Studio", "com.apple.pixelmator", [
                "Library/Preferences/com.apple.pixelmator.plist", "Library/Preferences/com.apple.pixelmator.helper.plist",
                "Library/Preferences/ByHost/com.apple.pixelmator.\(byHost)", "\(recent)/com.apple.pixelmator.sfl3",
                "Library/Containers/com.apple.pixelmator", "Library/Group Containers/group.com.apple.pixelmator",
                "Library/Saved Application State/com.apple.pixelmator.savedState", "Library/Caches/com.apple.pixelmator",
                "Library/Application Support/com.apple.pixelmator", verified,
                "Library/Application Support/CrashReporter/Pixelmator Pro Creator Studio_1234.plist"
            ], entitlements: ["group.com.apple.pixelmator"]),
            Scenario("OpenSCAD", "org.openscad.OpenSCAD", [
                "Library/Preferences/org.openscad.OpenSCAD.plist", "Library/Application Support/OpenSCAD",
                "Library/Application Support/OpenSCAD.ini", "Library/Caches/OpenSCAD.db", ".config/OpenSCAD"
            ], path: "Documents/Tools/OpenSCAD.app"),
            Scenario("Editor", "com.acme.Editor", [
                "Library/Preferences/com.acme.Editor.plist", "Library/Application Support/Acme/Editor",
                "Library/Containers/com.acme.Editor", "Library/Group Containers/TEAM123456.EditorGroup",
                "Library/Application Scripts/TEAM123456.com.acme.Editor", "Library/Caches/org.sparkle-project.Sparkle/Editor",
                "Library/LaunchAgents/com.acme.Editor.plist", "Library/Logs/com.acme.Editor.log",
                "Cache/com.acme.Editor", "Temp/com.acme.Editor"
            ], entitlements: ["Updater", "Preferences", "TEAM123456.EditorGroup"]),
            Scenario("Google Chrome", "com.google.Chrome", ["Library/Application Support/Google/Chrome"]),
            Scenario("Firefox", "org.mozilla.firefox", ["Library/Application Support/Firefox", "Library/Containers/org.mozilla.firefox"]),
            Scenario("Firefox Nightly", "org.mozilla.firefox.nightly", [
                "Library/Containers/org.mozilla.firefox.nightly", "Library/Preferences/org.mozilla.firefox.nightly.plist"
            ]),
            Scenario("Apple Utility", "com.apple"),
            Scenario("Arc", "company.thebrowser.Browser", ["Library/Application Support/Arc"]),
            Scenario("3D", "com.acme.3D", ["Library/Preferences/com.acme.3D.plist"]),
            Scenario("Visual Studio Code", "com.microsoft.VSCode", ["Library/Application Support/Code"]),
            Scenario("Microsoft Edge", "com.microsoft.edgemac", ["Library/Preferences/com.microsoft.edgemac.plist"],
                     path: "Applications/Office.app"),
            Scenario("mpv", "io.mpv", [
                "Library/Saved Application State/io.mpv.savedState", "Library/HTTPStorages/io.mpv.binarycookies",
                "Library/Preferences/ByHost/io.mpv.\(byHost)", "\(recent)/io.mpv.sfl3"
            ]),
            Scenario("Xcode", "com.apple.dt.Xcode", ["Library/Containers/com.apple.iphonesimulator.ShareExtension"]),
            // These flatten to another rule's ID or match an existing skip prefix.
            Scenario("Different App", "com.apple.dtx.code"),
            Scenario("Password Utility", "com.apple.passwordmanager.Agent"),
            Scenario("Wrapped", "com.acme.Wrapped", wrapped: true),
            Scenario("Plain", "com.acme.Plain", path: "Wrapper Tools/Plain.app"),
            Scenario("Space Game", "com.acme.SpaceGame", [
                "Desktop/Space Game.app", "Library/Application Support/Steam/steamapps/common/Space Game",
                "Library/Application Support/Steam/steamapps/appmanifest_123.acf"
            ], steam: true)
        ]

        let protectedFiles = [
            "Library/Preferences/com.apple.dock.plist", "Library/Preferences/com.apple.finder.plist",
            "Library/Preferences/ByHost/com.apple.controlcenter.1234.plist", "Library/Preferences/com.apple.pixelmatorOther.plist",
            "Library/Preferences/net.other.Editor.plist", "Library/Preferences/com.acme.EditorPlus.plist",
            "Library/Preferences/com.google.Drive.plist", "Library/Preferences/com.google.Chrome.canary.plist",
            "Library/Preferences/com.apple.passwordmanager.Agent.plist",
            "Library/Preferences/com.acme.Editor.helper.plist", "Library/Preferences/ByHost/io.mpv.other.plist",
            "Library/LaunchAgents/com.apple.dock.plist", "Library/LaunchAgents/com.apple.pixelmatorOther.plist",
            "Library/LaunchAgents/com.acme.EditorPlus.plist", "Library/LaunchAgents/net.other.Editor.plist",
            "Library/LaunchAgents/com.google.keystone.agent.plist", "Library/Logs/com.apple.pixelmatorOther.log",
            "Library/Logs/com.apple.finder", "Library/Logs/net.other.Editor.log", "Library/Logs/com.acme.EditorPlus",
            "Library/Logs/DiagnosticReports/EditorPlus_1234.plist", "Library/Keychains/Editor.keychain-db",
            "Library/Mail/V10/Pixelmator-receipt.emlx", "Library/Photos/Pixelmator-edit.pxd", "Library/Safari/Bookmarks.plist",
            "Library/CloudStorage/Drive/OpenSCAD", "Library/Mobile Documents/com~apple~CloudDocs/Documents/OpenSCAD",
            "Documents/OpenSCAD/model.scad", "Documents/Tools/OpenSCAD.scad", "Documents/Archive/models/OpenSCAD",
            "Desktop/OpenSCAD.scad", "Downloads/OpenSCAD.zip", "Pictures/OpenSCAD.png", "Movies/OpenSCAD.mov",
            "Music/OpenSCAD.wav", "OpenSCAD/model.scad", "Projects/OpenSCAD/part.scad", "Dropbox/OpenSCAD/design.scad",
            "Sync/deep/nested/OpenSCAD.scad", "Google Drive/tax.pdf", "Projects/Library/Preferences/com.acme.Editor.plist",
            "Library/Application Support/Steam/steamapps/appmanifest_999.acf"
        ]
        let protectedDirs = [
            "Library/Containers/com.apple.Safari", "Library/Group Containers/group.com.apple.notes",
            "Library/Containers/com.apple.Notes/Pixelmator Pro Creator Studio", "Library/Caches/com.apple.Safari",
            "Library/HTTPStorages/com.apple.Notes", "Library/WebKit/com.apple.Safari", "Library/Containers/com.acme.EditorPlus",
            "Library/Group Containers/TEAM123456.Unrelated", "Library/Group Containers/TEAM123456.EditorGroupOther",
            "Library/Application Scripts/TEAM123456.Other", "Library/Saved Application State/com.apple.finder.savedState",
            "Library/Preferences/ByHost", "Library/Application Support/Acme/Other", "Library/Application Support/Other/Preferences",
            "Library/Application Support/Google/Drive", "Library/Application Support/Google", "Library/Application Support/Office",
            "Library/Application Support/OtherApp/Chrome", "Library/Application Support/OtherApp/Editor",
            "Library/Application Support/OtherApp/Updater", "Library/Application Support/com.apple.Safari/Editor",
            "Library/Application Support/Documents/OpenSCAD", "Library/Caches/OtherApp/Updater",
            "Library/Application Support/Updater", "Library/Application Support/Editor.app", "Library/Application Support/CloudDocs",
            "Library/Application Support/Code - Insiders", "Library/Google", "Library/Mozilla", "Library/Logs/Google Drive",
            "Library/PreferencePanes/EditorPlus.prefPane", "Library/Services/TextEditor.workflow",
            "Library/Internet Plug-Ins/EditorPlus.plugin", "Library/Developer/Xcode/Editor.xcworkspace",
            "Library/Unknown/com.acme.Editor", "Library/Unknown/Editor.app/Contents/Editor", ".Trash/Editor",
            "Applications/Pixelmator Pro Creator Studio Beta.app", "Applications/Editor Plus.app", "Applications/TextEditor.app",
            "Applications/Google Drive.app", "Applications/Google Chrome Canary.app", "Applications/The Unarchiver.app",
            "Applications/Visual Studio Code - Insiders.app", "Custom/Editor", "Custom/Editor/OtherEditor.app",
            "Archive", "OpenSCAD", "Documents/OpenSCAD", "Projects/OpenSCAD", "Dropbox/OpenSCAD", "Work/OpenSCAD-models",
            ".config/Editor", ".config/Editor/Other.app", "Library/Application Support/Editor.ini",
            "Library/Application Support/Editor.app/Contents/Editor", "Library/Containers/com.google.Chrome.canary",
            "Google Drive", ".config/google-drive", ".config/my-editor", "Cache/com.apple.pixelmatorOther", "Cache/com.apple.Safari",
            "Cache/com.acme.EditorPlus", "Cache/net.other.Editor", "Cache/com.google.Drive", "Temp/com.apple.Notes", unrelated
        ]
        for name in protectedDirs { try directory(name) }
        for name in protectedFiles { try file(name) }
        for item in scenarios {
            let contents = item.app.path.appendingPathComponent("Contents")
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            try plist(["CFBundleIdentifier": item.app.bundleIdentifier, "CFBundlePackageType": "APPL"],
                      at: contents.appendingPathComponent("Info.plist"))
            precondition(Bundle(url: item.app.path)?.bundleIdentifier == item.app.bundleIdentifier)
            for name in item.owned {
                if ["plist", "sfl3", "ini", "db", "log", "binarycookies", "acf"].contains(url(name).pathExtension) {
                    try file(name)
                } else {
                    try directory(name)
                }
            }
        }
        try directory("Applications/Space Game.app/Contents/MacOS")
        try Data("steam://run/123".utf8).write(to: url("Applications/Space Game.app/Contents/MacOS/run.sh"))
        try directory("Desktop/Space Game.app/Contents/MacOS")
        try Data("steam://run/123".utf8).write(to: url("Desktop/Space Game.app/Contents/MacOS/run.sh"))
        for (name, owner) in [(verified, "com.apple.pixelmator"), (unrelated, "com.apple.Notes")] {
            try plist(["MCMMetadataIdentifier": owner], at: url(name + "/.com.apple.containermanagerd.metadata.plist"))
        }
        let link = "Library/Caches/OpenSCAD"
        try fm.createSymbolicLink(at: url(link), withDestinationURL: url("Documents/OpenSCAD"))
        FolderSettingsManager.shared.fileFolderPathsApps = ["Editor.helper"]

        // Construct Locations only after populating the tree. The production helper expands
        // third-party support folders and excludes system folders from that expansion.
        let locations = Locations()
        let manualPaths = locations.apps.paths.filter { $0 == home || $0.hasPrefix(home + "/") }
        precondition(manualPaths.contains(home + "/Library/Application Support/OtherApp"))
        precondition(!manualPaths.contains(home + "/Library/Application Support/CloudDocs"))
        precondition(!manualPaths.contains(home + "/Library/Application Support/com.apple.Safari"))
        precondition(!manualPaths.contains(home + "/Documents/Tools") && !manualPaths.contains(home + "/Custom/Editor"))

        // Validate global roots as path strings only. Never enumerate the machine's
        // system folders or send their contents to the GUI or CLI test doubles.
        let editor = scenarios.first { $0.app.bundleIdentifier == "com.acme.Editor" }!.app
        let apple = scenarios.first { $0.app.bundleIdentifier == "com.apple" }!.app
        let editorPolicy = AppFileOwnership(app: editor, locations: locations, settings: .shared)
        let vendorPolicy = AppFileOwnership(app: apple, locations: locations, settings: .shared)
        let systemCases = [
            ("/Library/LaunchDaemons", ".plist"), ("/Library/PrivilegedHelperTools", ""),
            ("/Library/Logs", ".log"), ("/Library/Extensions", ".kext"),
            ("/Library/Internet Plug-Ins", ".plugin"), ("/private/var/db/receipts", ".bom")
        ]
        for (root, ext) in systemCases {
            precondition(locations.apps.paths.contains(root))
            func candidate(_ id: String) -> URL {
                URL(fileURLWithPath: root + "/" + id + ext, isDirectory: false).standardizedFileURL
            }
            precondition(editorPolicy.allows(candidate("com.acme.Editor"), verifiedContainers: []), root)
            precondition(!editorPolicy.allows(candidate("com.acme.EditorPlus"), verifiedContainers: []), root)
            precondition(!editorPolicy.allows(candidate("net.other.Editor"), verifiedContainers: []), root)
            precondition(!vendorPolicy.allows(candidate("com.apple.dock"), verifiedContainers: []), root)
        }

        var failures = 0, comparisons = 0
        let allPaths = protectedFiles + protectedDirs + scenarios.flatMap { $0.owned + [$0.target] } + [link]
        for item in scenarios {
            let app = item.app
            let expected = Set((item.owned + [item.target]).map { url($0).path })
            for level in SearchSensitivityLevel.allCases {
                for source in ["scan", "index", "combined"] {
                    comparisons += 1
                    locations.apps.paths = source == "index" ? [] : manualPaths
                    NSMetadataQuery.hits = source == "scan" ? [] : allPaths.map(url)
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
                    let paths = Set(cli.map(\.path))
                    if Set(state.selectedItems.map(\.path)) != paths || Set(state.appInfo!.fileSize.keys.map(\.path)) != paths {
                        print("FAIL \(label) GUI and CLI differ")
                        failures += 1
                    }
                    // The strict Spotlight query asks only for exact names. Verified containers
                    // and explicit rule paths can also arrive independently of Spotlight.
                    let required = source == "index" && level == .strict
                        ? expected.filter { [app.appName, app.bundleIdentifier].contains(($0 as NSString).lastPathComponent)
                            || $0 == url(item.target).path || $0 == url(verified).path }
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
        print("PASS: \(comparisons) GUI and CLI discovery comparisons, \(systemCases.count) system directory policies")
    }
}
