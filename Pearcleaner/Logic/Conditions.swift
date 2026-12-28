//
//  Conditions.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 4/15/24.
//  Modified by oldwinter to retain exact bundle IDs and share system folder exclusions.
//  Modified by oldwinter to protect Shortcuts, printing and Quick Look data across local aliases.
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


// Keep punctuation and directory boundaries intact. These system identifiers
// can appear even when no Shortcuts or Quick Look app is in the inventory.
struct ProtectedSystemData {
    // CLI discovery does not initialize Locations or start its getconf process.
    static let userCacheDirectory: String = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let size = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, Int(PATH_MAX))
        return size > 0 && size <= buffer.count ? String(cString: buffer) : ""
    }()

    private let libraries: [String]
    private let cache: String?
    private let roots: [String]
    private var checkedParents: [String: String] = [:]

    init(cacheDir: String, userHome: String = home) {
        let realHome = URL(fileURLWithPath: userHome, isDirectory: true).resolvingSymlinksInPath().path
        let homes = Set([Self.platformPath(userHome), Self.platformPath(realHome)])
        libraries = homes.map { $0.lowercased() + "/library/" } + ["/library/"]
        let directory = Self.platformPath(cacheDir)
        let cacheRoots = directory.hasPrefix("/") && directory != "/" ? [directory] : []
        cache = cacheRoots.first.map { $0.lowercased() + "/" }
        roots = Array(homes) + ["/Library", "/Users/Shared/Library"] + cacheRoots
    }

    // Only fold known aliases at the start of an absolute path. A similarly
    // named folder on another volume is not an alias for the startup volume.
    private static func platformPath(_ path: String) -> String {
        var result = path[...]
        let data = "/System/Volumes/Data"
        if result.hasPrefix(data + "/") { result = result.dropFirst(data.count) }
        if result.hasPrefix("/private/var/") || result.hasPrefix("/private/tmp/") {
            result = result.dropFirst("/private".count)
        }
        while result.last == "/" && result.count > 1 { result = result.dropLast() }
        return String(result)
    }

    func contains(_ path: String) -> Bool {
        let path = Self.platformPath(path).lowercased()
        if let cache, path.hasPrefix(cache) {
            return Self.isQuickLook(path.dropFirst(cache.count).prefix { $0 != "/" })
        }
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
        case "application scripts", "group containers":
            if ["group.is.workflow.my", "group.is.workflow.my.app", "group.is.workflow.shortcuts"].contains(name) {
                return true
            }
            return parts[0] == "group containers" && Self.isQuickLook(name)
        case "containers", "caches":
            return Self.isQuickLook(name)
        default:
            return false
        }
    }

    private static func isQuickLook(_ name: Substring) -> Bool {
        if name == "com.apple.quicklook.thumbnailcache" || name == "com.apple.quicklook.thumbnailsagent" {
            return true
        }
        let prefix = "com.apple.quicklook.thumbnailsagent-"
        guard name.hasPrefix(prefix) else { return false }
        let suffix = name.dropFirst(prefix.count)
        return !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // Cache parent checks for one scan only. Non-links need just one lstat
    // after their parent is known. Saved associations use the same checks.
    mutating func allowsOrphan(_ url: URL) -> Bool {
        let path = url.path
        guard !contains(path), let split = path.lastIndex(of: "/") else { return false }
        let parent = String(path[..<split])
        guard let checked = checkedParents[parent] ?? localPath(parent) else { return false }
        checkedParents[parent] = checked
        let entry = checked + String(path[split...])
        guard checked == parent || !contains(entry) else { return false }
        var info = stat()
        guard lstat(entry, &info) == 0 else { return false }
        return info.st_mode & S_IFMT != S_IFLNK || localPath(entry) != nil
    }

    // Inspect components in filesystem order, including ".." after a link.
    // Never follow a destination outside the known roots. Broken links,
    // cycles and inaccessible components cannot establish a safe candidate.
    private func localPath(_ original: String) -> String? {
        var path = Self.platformPath(original)
        follow: for _ in 0...8 {
            guard let root = roots.first(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return nil }
            var current = root
            let parts = path.dropFirst(root.count).split(separator: "/")
            for (index, part) in parts.enumerated() {
                if part == "." { continue }
                if part == ".." {
                    guard current != root else { return nil }
                    current = (current as NSString).deletingLastPathComponent
                    continue
                }
                let next = current + "/" + String(part)
                var info = stat()
                guard !contains(next), lstat(next, &info) == 0 else { return nil }
                if info.st_mode & S_IFMT == S_IFLNK {
                    guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: next) else { return nil }
                    let target = link.hasPrefix("/") ? link : current + "/" + link
                    path = Self.platformPath(target + "/" + parts.dropFirst(index + 1).joined(separator: "/"))
                    continue follow
                }
                current = next
            }
            return current
        }
        return nil
    }
}

// Skip files/folders during orphaned file search
let skipReverse = ["apple", "temporary", "btserver", "proapps", "scripteditor", "ilife", "livefsd", "siritoday", "addressbook", "animoji", "appstore", "askpermission", "callhistory", "clouddocs", "diskimages", "dock", "facetime", "fileprovider", "instruments", "knowledge", "mobilesync", "syncservices", "homeenergyd", "icloud", "icdd", "networkserviceproxy", "familycircle", "geoservices", "installation", "passkit", "sharedimagecache", "desktop", "mbuseragent", "swiftpm", "baseband", "coresimulator", "photoslegacyupgrade", "photosupgrade", "siritts", "ipod", "globalpreferences", "apmanalytics", "apmexperiment", "avatarcache", "byhost", "contextstoreagent", "mobilemeaccounts", "mobiledocuments", "mobile", "intentbuilderc", "loginwindow", "momc", "replayd", "sharedfilelistd", "clang", "audiocomponent", "csexattrcryptoservice", "livetranscriptionagent", "sandboxhelper", "statuskitagent", "betaenrollmentd", "contentlinkingd", "diagnosticextensionsd", "gamed", "heard", "homed", "itunescloudd", "lldb", "mds", "mediaanalysisd", "metrickitd", "mobiletimerd", "proactived", "ptpcamerad", "studentd", "talagent", "watchlistd", "apptranslocation", "xcrun", "ds_store", "caches", "crashreporter", "trash", "pearcleaner", "amsdatamigratortool", "arfilecache", "assistant", "chromium", "cloudkit", "webkit", "databases", "diagnostic", "cache", "gamekit", "homebrew", "logi", "microsoft", "mozilla", "sync", "google", "sentinel", "hexnode", "sentry", "tvappservices", "reminders", "pbs", "notarytool", "differentialprivacy", "storeassetd", "webpush", "storedownloadd", "fsck", "crash", "python", "discrecording", "photossearch", "pylint", "jamf", "scopedbookmarkagent", "anonymous", "identifier", "isolated", "nobackup", "privacypreservingmeasurement", "symbols", "stickersd", "privatecloudcomputed", "tipsd", "controlcenter", "contactsd", "staticcheck", "index", "segment", "sparkle", "summaryevents", "launchdarkly", "identityservicesd", "embeddedbinaryvalidationutility", "comalienator88", "aaprofilepicture", "minilauncher", "jna", "automator", "locationaccessstored", "spotlight", "cef"]
