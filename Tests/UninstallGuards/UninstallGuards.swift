// Exercise the actual finder through both entry points. No uninstall code is linked.
import Foundation

@main
struct UninstallGuards {
    struct Scenario {
        let app: AppInfo
        let owned: [String]
        let target: String
        let bundleName: String

        init(_ name: String, _ id: String, _ owned: [String] = [], path: String? = nil,
             bundleName: String? = nil, entitlements: [String]? = nil, webApp: Bool = false,
             wrapped: Bool = false, steam: Bool = false) {
            target = path ?? "Applications/\(name).app"
            self.bundleName = bundleName ?? name
            let bundle = wrapped ? target + "/Wrapper/Inner.app" : target
            app = AppInfo(path: fixture.appendingPathComponent(bundle), bundleIdentifier: id, appName: name,
                          entitlements: entitlements, teamIdentifier: "TEAM123456", webApp: webApp, wrapped: wrapped, steam: steam)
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
        let webID = "com.apple.Safari.WebApp." + UUID().uuidString
        let webContainer = "Library/Containers/" + UUID().uuidString
        let safariID = "com.apple.Safari.WebApp." + UUID().uuidString
        let chromeID = "com.google.Chrome.app.Profile1-abc"
        let safariHost = "group.com.apple.Safari"
        let chromeHost = "EQHXZ8M8AV.com.google.Chrome"
        let reporter = "Library/Application Support/CrashReporter"
        let diagnostics = "Library/Logs/DiagnosticReports"
        let timestamp = "2026-12-27-143022"
        let reportID = "8A1B2C3D-4E5F-6789-ABCD-EF0123456789"
        let scenarios = [
            Scenario("Apple", "com.apple", path: "Applications/Vendor/Apple.app"),
            Scenario("Adobe", "com.adobe.Adobe"),
            Scenario("Caches", "com.thirdparty.caches"),
            Scenario("Pixelmator Pro Creator Studio", "com.apple.pixelmator", [
                "Library/Preferences/com.apple.pixelmator.plist", "Library/Preferences/com.apple.pixelmator.helper.plist",
                "Library/Preferences/ByHost/com.apple.pixelmator.\(byHost)", "\(recent)/com.apple.pixelmator.sfl3",
                "Library/Containers/com.apple.pixelmator", "Library/Group Containers/group.com.apple.pixelmator",
                "Library/Saved Application State/com.apple.pixelmator.savedState", "Library/Caches/com.apple.pixelmator",
                "Library/Application Support/com.apple.pixelmator", verified,
                "\(reporter)/Pixelmator Pro Creator Studio_\(reportID).plist",
                "\(diagnostics)/Pixelmator Pro Creator Studio-\(timestamp).ips",
                "\(diagnostics)/Pixelmator Pro Creator Studio_\(timestamp)_Test-Mac.crash",
                "\(diagnostics)/com.apple.pixelmator-\(timestamp).ips"
            ], entitlements: ["group.com.apple.pixelmator"]),
            Scenario("OpenSCAD", "org.openscad.OpenSCAD", [
                "Library/Preferences/org.openscad.OpenSCAD.plist", "Library/Application Support/OpenSCAD",
                "Library/Application Support/OpenSCAD.ini", "Library/Caches/OpenSCAD.db", ".config/OpenSCAD"
            ], path: "Documents/Tools/OpenSCAD.app"),
            // The Finder name can differ from the bundle name, or be used as
            // the display name when app metadata falls back to the filename.
            Scenario("Editor", "com.acme.Editor", [
                "Library/Preferences/com.acme.Editor.plist", "Library/Application Support/Acme/Editor",
                "Library/Containers/com.acme.Editor", "Library/Group Containers/TEAM123456.EditorGroup",
                "Library/Application Scripts/TEAM123456.com.acme.Editor", "Library/Caches/org.sparkle-project.Sparkle/Editor",
                "Library/LaunchAgents/com.acme.Editor.plist", "Library/Logs/com.acme.Editor.log",
                "Library/PreferencePanes/com.acme.Editor.prefPane", "Library/Services/com.acme.Editor.workflow",
                "Cache/com.acme.Editor", "Temp/com.acme.Editor", "Library/Caches/Acme/Editor",
                "\(reporter)/Editor_\(reportID).plist", "\(diagnostics)/Editor_\(timestamp)_Test-Mac.crash"
            ], path: "Applications/Renamed/Slack.app", entitlements: ["Updater", "Preferences", "TEAM123456.EditorGroup"]),
            Scenario("Slack", "com.acme.Writer", ["\(diagnostics)/com.acme.Writer-\(timestamp).ips"],
                     path: "Applications/Work/Slack.app", bundleName: "Writer"),
            Scenario("Google Chrome", "com.google.Chrome", [
                "Library/Application Support/Google/Chrome", "Library/Caches/Google/Chrome"
            ]),
            Scenario("Slack", webID, [webContainer, "Library/Containers/\(webID)"], webApp: true),
            Scenario("Safari", safariID, ["Library/Group Containers/\(safariID)", "Library/Group Containers/group.\(safariID)"],
                     entitlements: [safariHost], webApp: true),
            Scenario("Google", chromeID, ["Library/Group Containers/TEAM123456.\(chromeID)", "Library/Application Scripts/group.\(chromeID)"],
                     path: "Applications/Web/Google.app", entitlements: [chromeHost], webApp: true),
            Scenario("Com", "com.apple"),
            Scenario("Org", "org.vendor"),
            Scenario("Net", "net.io"),
            Scenario("Google", "com.google"),
            Scenario("Obsidian", "md.obsidian", [
                "Library/Preferences/md.obsidian.plist", "Library/Containers/md.obsidian", "Library/Group Containers/group.md.obsidian"
            ]),
            Scenario("Notion", "notion.id", [
                "Library/Application Support/notion.id", "Library/Preferences/notion.id.plist",
                "Library/Containers/notion.id", "Library/Caches/notion.id", "Library/Saved Application State/notion.id.savedState"
            ]),
            Scenario("My Editor", "com.acme.my_editor", [
                "Library/Preferences/com.acme.my_editor.plist", "Library/Containers/com.acme.my_editor",
                "Library/Caches/com.acme.my_editor", "Library/Saved Application State/com.acme.my_editor.savedState"
            ]),
            Scenario("Spotify", "com.spotify.client", [
                "Library/Caches/com.spotify.client", "Library/Application Support/Spotify/com.spotify.client"
            ]),
            Scenario("Figma", "com.figma.Desktop", [
                "Library/Application Support/com.figma.Desktop", "Library/Application Support/Figma/com.figma.Desktop"
            ]),
            Scenario("Link Tester", "org.linkco.tester", ["Library/Preferences/org.linkco.tester.plist"]),
            Scenario("Steam", "com.acme.steamgame", steam: true),
            Scenario("MobileSync", "com.thirdparty.mobilesync"),
            Scenario("CloudDocs", "com.thirdparty.clouddocs"),
            Scenario("AddressBook", "com.thirdparty.addressbook"),
            Scenario("Apple", "com.thirdparty.apple"),
            Scenario("Dock", "com.thirdparty.dock"),
            Scenario("Knowledge", "com.thirdparty.knowledge"),
            Scenario("FileProvider", "com.thirdparty.fileprovider"),
            Scenario("Shared Lists", "com.apple.sharedfilelist"),
            Scenario("Realm", "com.thirdparty.realm"),
            Scenario("Analysis", "com.crashreporter.analysis"),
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
            "\(reporter)/Pixelmator Pro Creator Studio_1234.plist", "\(reporter)/Editor_\(timestamp)_Host.crash",
            "\(reporter)/Editor_8A1B2C3D-4E5F-6789-ABCD-EF012345678X.plist", "\(reporter)/Editor-\(timestamp).ips",
            "\(reporter)/Analysis.plist", "\(reporter)/Slack_\(reportID).plist",
            "\(diagnostics)/Editor_\(reportID).plist", "\(diagnostics)/EditorPlus-\(timestamp).ips",
            "\(diagnostics)/Editor-2026-02-30-143022.ips", "\(diagnostics)/Editor-2026-12-27-246000.ips",
            "\(diagnostics)/Editor-12026-12-27-143022.ips", "\(diagnostics)/Editor_\(timestamp)_Host_extra.crash",
            "\(diagnostics)/Editor-\(timestamp)-extra.ips", "\(diagnostics)/Editor_\(timestamp)_.crash",
            "\(diagnostics)/Editor_\(timestamp).crash", "\(diagnostics)/Editor_\(timestamp)_Host.crash.bak",
            "\(diagnostics)/Slack-\(timestamp).ips", "\(diagnostics)/Slack_\(timestamp)_Test-Mac.crash",
            "Library/Preferences/com.apple.plist", "Library/Preferences/com.google.plist", "Library/Preferences/org.vendor.plist", "Library/Preferences/net.io.plist",
            "Library/Preferences/notion.id.helper.plist", "Library/Preferences/md.obsidian.helper.plist",
            "Library/Preferences/com.acme.myeditor.plist", "Library/Preferences/com.acme.my_editor2.plist",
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
            "Library/Group Containers/\(safariHost)", "Library/Group Containers/\(chromeHost)",
            "Library/Application Scripts/\(safariHost)", "Library/Application Scripts/\(chromeHost)",
            "Library/Group Containers/com.apple", "Library/Group Containers/com.google", "Library/Application Support/Adobe", "Library/Caches/Adobe", "Library/Application Support/Caches", "Library/Application Support/Com", "Library/Caches/Google",
            "Library/Application Support/Steam/steamapps/common/Steam",
            "Library/Application Support/Notion", "Library/Application Support/Obsidian", "Library/Caches/mpv",
            "Library/Application Support/Slack", "Library/Caches/Slack", "Library/Logs/Slack", ".config/Slack",
            "Library/Containers/\(webID).helper", "Library/Application Support/Steam",
            "Library/Application Support/Steam/steamapps/common/OtherGame",
            "Library/Application Support/MobileSync", "Library/Application Support/MobileSync/Backup",
            "Library/Application Support/AddressBook", "Library/Application Support/Apple", "Library/Application Support/Dock",
            "Library/Application Support/Knowledge", "Library/Application Support/FileProvider",
            "Library/Application Support/com.apple.sharedfilelist", "Library/Caches/Realm", "Library/Caches/Google/Drive",
            "Library/Caches/Acme/EditorPlus", "Library/Application Support/Spotify", "Library/Application Support/Figma",
            "Library/Application Support/Spotify/OtherApp", "Library/Application Support/Figma/OtherApp",
            "Projects/LinkCo/org.linkco.tester",
            "\(diagnostics)/Editor-\(timestamp).ips",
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
            try plist(["CFBundleIdentifier": item.app.bundleIdentifier, "CFBundlePackageType": "APPL", "CFBundleName": item.bundleName],
                      at: contents.appendingPathComponent("Info.plist"))
            precondition(Bundle(url: item.app.path)?.bundleIdentifier == item.app.bundleIdentifier)
            for name in item.owned {
                if ["plist", "sfl3", "ini", "db", "log", "binarycookies", "acf", "ips", "crash"].contains(url(name).pathExtension) {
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
        for (name, owner) in [(verified, "com.apple.pixelmator"), (unrelated, "com.apple.Notes"), (webContainer, webID)] {
            try plist(["MCMMetadataIdentifier": owner], at: url(name + "/.com.apple.containermanagerd.metadata.plist"))
        }
        let link = "Library/Caches/OpenSCAD"
        try fm.createSymbolicLink(at: url(link), withDestinationURL: url("Documents/OpenSCAD"))
        try fm.createSymbolicLink(at: url("Library/Caches/LinkCo"), withDestinationURL: url("Projects/LinkCo"))
        // Symlinked custom app folder pointing into a Library directory must still protect that target.
        let linkedAppRoot = url("LinkedCustomApps")
        try fm.createSymbolicLink(at: linkedAppRoot, withDestinationURL: url("Library/Application Support/OpenSCAD"))
        let symlinkedAppFolderCheck = AppFileOwnership(
            app: scenarios.first { $0.app.appName == "OpenSCAD" }!.app,
            locations: Locations(),
            settings: {
                let s = FolderSettingsManager.shared
                s.folderPaths.append(linkedAppRoot.path)
                return s
            }()
        )
        precondition(!symlinkedAppFolderCheck.allows(url("Library/Application Support/OpenSCAD"), verifiedContainers: []),
                     "Symlinked custom app folder must protect its resolved target")
        FolderSettingsManager.shared.folderPaths.removeAll { $0 == linkedAppRoot.path }
        // Associated zombie file recreated as a symlink to ~/Documents must be rejected by ownership safety guard.
        let editorOwnerCheck = AppFileOwnership(
            app: scenarios.first { $0.app.bundleIdentifier == "com.acme.Editor" }!.app,
            locations: Locations(),
            settings: .shared
        )
        precondition(!editorOwnerCheck.allowsAssociatedZombieFile(url(link)),
                     "Associated zombie file pointing via symlink to ~/Documents must be rejected")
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
        let appleApp = scenarios.first { $0.app.appName == "Apple" }!.app
        let applePolicy = AppFileOwnership(app: appleApp, locations: locations, settings: .shared)
        for path in ["/Library/Application Support/Apple", "/Users/Shared/Library/Application Support/Apple"] {
            if applePolicy.allows(URL(fileURLWithPath: path, isDirectory: true), verifiedContainers: []) {
                print("FAIL selected shared directory \(path)")
                failures += 1
            }
        }
        for path in ["/Library/Application Support/acme", "/Library/Caches/acme", "/Library/PreferencePanes", "/Library/Services"] {
            if editorPolicy.directory(at: path) != nil {
                print("FAIL registered unreachable directory \(path)")
                failures += 1
            }
        }
        locations.apps.paths = manualPaths
        let negatives = (protectedFiles + protectedDirs + [link, "Library/Caches/LinkCo/org.linkco.tester"]).map(url)
        let index = negatives + scenarios.flatMap { $0.owned.map(url) + [url($0.target)] }
        let independent = Set([verified, webContainer, "Library/Application Support/Code", "Library/Application Support/Arc",
                               "Library/Containers/com.apple.iphonesimulator.ShareExtension"].map { url($0).path })
        for item in scenarios {
            let app = item.app
            let expected = Set((item.owned + [item.target]).map { url($0).path })
            for level in SearchSensitivityLevel.allCases {
                for source in ["scan", "index", "combined", "injected negatives"] {
                    comparisons += 1
                    FileManager.default.scanEnabled = source != "index"
                    NSMetadataQuery.hits = source == "index" || source == "combined" ? index : []
                    NSMetadataQuery.injectedNegatives = source == "injected negatives" ? negatives : []
                    let cli = await _Concurrency.Task.detached {
                        AppPathFinder(appInfo: app, locations: locations, sensitivityOverride: level).findPathsCLI()
                    }.value
                    let state = AppState()
                    await withCheckedContinuation { done in
                        AppPathFinder(appInfo: app, locations: locations, appState: state, sensitivityOverride: level) {
                            done.resume()
                        }.findPaths()
                    }
                    let label = "\(app.appName) (\(app.bundleIdentifier)) \(level) \(source)"
                    let paths = Set(cli.map(\.path))
                    func relative(_ paths: Set<String>) -> [String] {
                        paths.map { String($0.dropFirst(home.count + 1)) }.sorted()
                    }
                    let selected = Set(state.selectedItems.map(\.path))
                    let displayed = Set(state.appInfo!.fileSize.keys.map(\.path))
                    if selected != paths || displayed != paths {
                        print("FAIL \(label) GUI selection diff \(relative(selected.symmetricDifference(paths))), list diff \(relative(displayed.symmetricDifference(paths)))")
                        failures += 1
                    }
                    // Web apps skip the directory walk. Only verified containers and exact
                    // rule paths can arrive independently of the selected discovery source.
                    let indexed = NSMetadataQuery.returnedPaths
                    if source == "index" {
                        precondition(!indexed.contains { !$0.hasPrefix(home + "/Library/") && !$0.hasPrefix(home + "/.config/") })
                        if app.bundleIdentifier == webID {
                            precondition(indexed.contains(url("Library/Application Support/Slack").path))
                            precondition(indexed.contains(url("Library/Containers/\(webID)").path))
                        }
                        if app.bundleIdentifier == chromeID || app.bundleIdentifier == safariID {
                            let host = app.bundleIdentifier == chromeID ? chromeHost : safariHost
                            precondition(indexed.contains(url("Library/Group Containers/\(host)").path) == (level != .strict))
                            if level != .strict {
                                precondition(item.owned.allSatisfy { indexed.contains(url($0).path) })
                            }
                        }
                        if app.appName == "Google Chrome" {
                            precondition(indexed.contains(url("Library/Caches/Google/Chrome").path) == (level == .deep))
                        }
                    }
                    let required = source == "index" || app.webApp
                        ? expected.filter { indexed.contains($0) || independent.contains($0) || $0 == url(item.target).path }
                        : expected
                    let extra = relative(paths.subtracting(required))
                    let missing = relative(required.subtracting(paths))
                    if !extra.isEmpty || !missing.isEmpty {
                        print("FAIL \(label) extra \(extra), missing \(missing)")
                        failures += 1
                    }
                }
            }
        }
        if failures > 0 { print("\(failures) failed checks"); exit(1) }
        print("PASS: \(comparisons) GUI and CLI discovery comparisons, \(systemCases.count) system directory policies, 2 shared roots and 4 unavailable roots")
    }
}
