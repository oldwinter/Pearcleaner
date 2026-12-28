//
//  Conditions.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 4/15/24.
//  Modified by oldwinter to retain exact bundle IDs and share system folder exclusions.
//  Modified by oldwinter to protect shared Shortcuts, printing and QuickLook data.
//

import Foundation

struct Condition: Codable {
    // Keep the existing normalized key for the orphan scanner.
    let exactBundleIdentifier: String?
    var bundle_id: String
    var include: [String]
    var exclude: [String]
    var includeForce: [URL]?
    var excludeForce: [URL]?

    init(bundle_id: String, include: [String], exclude: [String], includeForce: [String]? = nil, excludeForce: [String]? = nil) {
        self.exactBundleIdentifier = bundle_id.lowercased()
        self.bundle_id = bundle_id.pearFormat()
        self.include = include.map { $0.pearFormat() }
        self.exclude = exclude.map { $0.pearFormat() }
        self.includeForce = includeForce?.compactMap { path in
            if let url = URL(string: path), FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            return nil
        }
        self.excludeForce = excludeForce?.compactMap { path in
            if let url = URL(string: path), FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            return nil
        }
    }
}

struct SkipCondition {
    var skipPrefix: [String]
    var allowPrefixes: [String]
    var skipPaths: [String]
}



// Conditions for some apps that need to include/exclude certain files/folders when names are more complicated
var conditions: [Condition] = [
    Condition(
        bundle_id: "com.apple.dt.xcode",
        include: ["com.apple.dt", "xcode", "simulator"],
        exclude: ["com.robotsandpencils.xcodesapp", "com.xcodesorg.xcodesapp", "com.oneminutegames.xcodecleaner", "io.hyperapp.xcodecleaner", "available-xcodes", "xcodes", "cleaner for xcode"],
        includeForce: ["\(home)/Library/Containers/com.apple.iphonesimulator.ShareExtension"]
    ),
    Condition(
        bundle_id: "com.robotsandpencils.xcodesapp",
        include: [],
        exclude: ["com.apple.dt.xcode", "com.oneminutegames.xcodecleaner", "io.hyperapp.xcodecleaner"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.xcodesorg.xcodesapp",
        include: [],
        exclude: ["com.apple.dt.xcode", "com.oneminutegames.xcodecleaner", "io.hyperapp.xcodecleaner"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "io.hyperapp.xcodecleaner",
        include: [],
        exclude: ["com.robotsandpencils.xcodesapp", "com.oneminutegames.xcodecleaner", "com.apple.dt.xcode", "xcodes.json"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "us.zoom.xos",
        include: ["zoom"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.brave.browser",
        include: ["brave"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.okta.mobile",
        include: ["okta"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.google.chrome",
        include: ["google", "chrome"],
        exclude: ["iterm", "chromefeaturestate", "monochrome"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.microsoft.edgemac",
        include: [],
        exclude: ["vscode", "rdc", "appcenter", "office", "oneauth"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.microsoft.teams2",
        include: [],
        exclude: ["office"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "org.mozilla.firefox",
        include: ["firefox"],
        exclude: ["thunderbird"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "org.mozilla.thunderbird",
        include: [],
        exclude: ["firefox"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "org.mozilla.firefox.nightly",
        include: ["mozilla", "firefox"],
        exclude: ["thunderbird"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.logi.optionsplus",
        include: ["logi", "logipluginservice"],
        exclude: ["login", "logic"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.microsoft.VSCode",
        include: ["vscode"],
        exclude: ["vscodeinsiders", "insiders"],
        includeForce: ["\(home)/Library/Application Support/Code/"]
    ),
    Condition(
        bundle_id: "com.microsoft.VSCodeInsiders",
        include: ["vscodeinsiders", "insiders"],
        exclude: [],
        includeForce: ["\(home)/Library/Application Support/Code - Insiders/"]
    ),
    Condition(
        bundle_id: "com.facebook.archon.developerid",
        include: ["archon.loginhelper"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "eu.exelban.stats",
        include: [],
        exclude: ["video"],
        includeForce: nil
    ),
    Condition(
        bundle_id: "me.mhaeuser.BatteryToolkit",
        include: ["memhaeuser"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "jetbrains",
        include: ["jcef"],
        exclude: [],
        includeForce: ["\(home)/Library/Application Support/JetBrains/", "\(home)/Library/Caches/JetBrains/", "\(home)/Library/Logs/JetBrains/"]
    ),
    Condition(
        bundle_id: "company.thebrowser.Browser",
        include: ["firestore"],
        exclude: [],
        includeForce: ["\(home)/Library/Application Support/Arc/", "\(home)/Library/Caches/Arc/"]
    ),
    Condition(
        bundle_id: "com.1password.1password",
        include: ["waveboxapp", "sidekick"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.now.gg.BlueStacks",
        include: ["bst_boost_interprocess"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.electron.sdm",
        include: ["strongdm"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.github.githubclient",
        include: ["comgithubelectron"],
        exclude: [],
        includeForce: nil
    ),
    Condition(
        bundle_id: "com.native-instruments.nativeaccess",
        include: ["comnative", "nativeinstruments"],
        exclude: [],
        includeForce: nil
    ),
]



// Skip some system files/folders
let skipConditions: [SkipCondition] = [
    SkipCondition(
        skipPrefix: ["mobiledocuments", "reminders", "dsstore", "comapplepasswordmanager"],
        allowPrefixes: ["comappleconfigurator", "comappledt", "comappleiwork", "comapplesfsymbols", "comappletestflight", "comapplesharedfilelist", "comapplelssharedfilelist"],
        skipPaths: ["\(home)/.Trash", "/Library/SystemExtensions", "/System/Volumes/Preboot/Cryptexes/App/System/Library/CoreServices/PasswordManagerBrowserExtensionHelper.app/Contents/MacOS/PasswordManagerBrowserExtensionHelper", "\(home)/Library/Application Support/Chromium/NativeMessagingHosts/com.apple.passwordmanager.json", "\(home)/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.apple.passwordmanager.json"]
    )
]


// Shared by Application Support enumeration and the targeted uninstall policy.
let appSupportExclusions: Set<String> = [
    "MobileSync", ".DS_Store", "Xcode", "SyncServices", "networkserviceproxy", "DiskImages",
    "CallHistoryTransactions", "App Store", "CloudDocs", "icdd", "iCloud", "Instruments",
    "AddressBook", "FaceTime", "AskPermission", "CallHistoryDB",
]

// Library subdirectories that should be excluded from deep (depth=2) search
// These are macOS system directories that never contain third-party app files
let skipDeepSearch: Set<String> = [
    // Core System
    "Apple", "Audio", "Bluetooth", "ColorSync", "Components", "CoreAnalytics",
    "CoreMediaIO", "DirectoryServices", "Filesystems", "GPUBundles", "Graphics",
    "KernelCollections", "OSAnalytics", "OpenDirectory", "Sandbox", "Security",
    "SystemExtensions", "SystemMigration", "SystemProfiler", "StagedDriverExtensions",
    "StagedExtensions", "StartupItems",

    // User Data & System Services (should not be searched)
    "Accessibility", "Accounts", "AppleMediaServices", "Assistant", "Assistants",
    "Autosave Information", "Biome", "Calendars", "CallServices", "CloudStorage",
    "Contacts", "Cookies", "DataAccess", "DataDeliveryServices", "DoNotDisturb",
    "DuetExpertCenter", "Finance", "FinanceBackup", "FrontBoard", "GameKit",
    "GroupContainersAlias", "HomeKit", "IdentityServices", "IntelligencePlatform",
    "Intents", "KeyboardServices", "LanguageModeling", "LockdownMode", "Mail",
    "MediaAnalysis", "Messages", "Metadata", "Mobile Documents", "MobileDevice",
    "News", "Passes", "PersonalizationPortrait", "Photos", "PrivateCloudCompute",
    "Reminders", "ResponseKit", "Safari", "SafariSafeBrowsing", "SafariSandboxBroker",
    "ScreenRecordings", "StatusKit", "Suggestions", "SyncedPreferences", "Translation",
    "UnifiedAssetFramework", "Weather", "homeenergyd", "studentd",

    // Development/System Tools
    "Developer", "Perl", "Ruby", "Java", "Python", "Catacomb", "InstallerSandboxes",
    "Trial", "Updates", "Staging", "ContainerManager", "Daemon Containers",

    // Additional System Directories
    "ColorPickers", "Colors", "Compositions", "Contextual Menu Items", "Documentation",
    "DriverExtensions", "Favorites", "FontCollections", "Fonts", "Image Capture",
    "Input Methods", "Jupyter", "Keyboard", "Keyboard Layouts", "Keychains",
    "Managed Preferences", "PDF Services", "Printers", "QuickLook", "Receipts",
    "Screen Savers", "ScriptingAdditions", "Scripts", "Sharing", "Shortcuts",
    "Sounds", "Speech", "Spelling", "Spotlight", "User Pictures", "User Template",
    "Video", "WebServer", "Workflows",

    // Apple service bundles (com.apple.*)
    "com.apple.AppleMediaServices", "com.apple.WatchListKit", "com.apple.aiml.instrumentation",
    "com.apple.appleaccountd", "com.apple.bluetooth.services.cloud", "com.apple.bluetoothuser",
    "com.apple.familycircled", "com.apple.iTunesCloud", "com.apple.internal.ck"
]


// These system identifiers can appear without a corresponding installed app.
// Keep punctuation and the Library root intact: pearFormat() erases both boundaries.
enum ProtectedSystemData {
    private static let libraries = [(home + "/Library/").lowercased(), "/library/"]

    static func contains(_ path: String) -> Bool {
        let path = path.lowercased()
        guard let root = libraries.first(where: path.hasPrefix) else { return false }
        let parts = path.dropFirst(root.count).split(separator: "/", maxSplits: 2)
        guard parts.count >= 2 else { return false }
        let name = parts[1]
        switch parts[0] {
        case "preferences":
            if name == "org.cups.printingprefs" || name == "org.cups.printingprefs.plist" { return true }
            let prefix = "org.cups.printingprefs."
            guard name == "byhost", parts.count == 3,
                  parts[2].hasPrefix(prefix), parts[2].hasSuffix(".plist") else { return false }
            return UUID(uuidString: String(parts[2].dropFirst(prefix.count).dropLast(".plist".count))) != nil
        case "application scripts":
            return isShortcutsGroup(name)
        case "group containers", "containers", "caches":
            if parts[0] == "group containers" && isShortcutsGroup(name) { return true }
            if name == "com.apple.quicklook.thumbnailcache" || name == "com.apple.quicklook.thumbnailsagent" {
                return true
            }
            let prefix = "com.apple.quicklook.thumbnailsagent-"
            let suffix = name.dropFirst(prefix.count)
            return name.hasPrefix(prefix) && !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
        default:
            return false
        }
    }

    private static func isShortcutsGroup(_ name: Substring) -> Bool {
        name == "group.is.workflow.my" || name == "group.is.workflow.shortcuts"
    }

    // Only inspect surviving orphan candidates and saved associations. Read a
    // link's spelling without walking its target (which may be on another volume).
    static func allowsOrphan(_ url: URL) -> Bool {
        let path = url.path
        guard !contains(path) else { return false }
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        guard info.st_mode & S_IFMT == S_IFLNK else { return true }
        guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return false }
        let target = URL(fileURLWithPath: link, isDirectory: false, relativeTo: url.deletingLastPathComponent())
        return !contains(target.standardized.path)
    }
}

// Skip files/folders during orphaned file search
let skipReverse = ["apple", "temporary", "btserver", "proapps", "scripteditor", "ilife", "livefsd", "siritoday", "addressbook", "animoji", "appstore", "askpermission", "callhistory", "clouddocs", "diskimages", "dock", "facetime", "fileprovider", "instruments", "knowledge", "mobilesync", "syncservices", "homeenergyd", "icloud", "icdd", "networkserviceproxy", "familycircle", "geoservices", "installation", "passkit", "sharedimagecache", "desktop", "mbuseragent", "swiftpm", "baseband", "coresimulator", "photoslegacyupgrade", "photosupgrade", "siritts", "ipod", "globalpreferences", "apmanalytics", "apmexperiment", "avatarcache", "byhost", "contextstoreagent", "mobilemeaccounts", "mobiledocuments", "mobile", "intentbuilderc", "loginwindow", "momc", "replayd", "sharedfilelistd", "clang", "audiocomponent", "csexattrcryptoservice", "livetranscriptionagent", "sandboxhelper", "statuskitagent", "betaenrollmentd", "contentlinkingd", "diagnosticextensionsd", "gamed", "heard", "homed", "itunescloudd", "lldb", "mds", "mediaanalysisd", "metrickitd", "mobiletimerd", "proactived", "ptpcamerad", "studentd", "talagent", "watchlistd", "apptranslocation", "xcrun", "ds_store", "caches", "crashreporter", "trash", "pearcleaner", "amsdatamigratortool", "arfilecache", "assistant", "chromium", "cloudkit", "webkit", "databases", "diagnostic", "cache", "gamekit", "homebrew", "logi", "microsoft", "mozilla", "sync", "google", "sentinel", "hexnode", "sentry", "tvappservices", "reminders", "pbs", "notarytool", "differentialprivacy", "storeassetd", "webpush", "storedownloadd", "fsck", "crash", "python", "discrecording", "photossearch", "pylint", "jamf", "scopedbookmarkagent", "anonymous", "identifier", "isolated", "nobackup", "privacypreservingmeasurement", "symbols", "stickersd", "privatecloudcomputed", "tipsd", "controlcenter", "contactsd", "staticcheck", "index", "segment", "sparkle", "summaryevents", "launchdarkly", "identityservicesd", "embeddedbinaryvalidationutility", "comalienator88", "aaprofilepicture", "minilauncher", "jna", "automator", "locationaccessstored", "spotlight", "cef"]
