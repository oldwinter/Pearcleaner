// Added by oldwinter. Synthetic Sparkle inputs for Tests/AppsUpdater/run.sh.
import Foundation

struct AppInfo: Hashable {
    let path: URL
    let bundleIdentifier = "org.example.fixture"
    let appName = "Fixture"
    let appVersion: String
    let appBuildNumber: String?
}
struct HomebrewPackageID: Hashable {}
protocol SPUUserDriver {}
protocol SPUUpdaterDelegate {}
enum SPUUpdateCheck { case updates, updatesInBackground }
extension SPUUpdaterDelegate {
    // Sparkle does nothing when a delegate omits this optional method.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor check: SPUUpdateCheck, error: Error?) {}
}
struct SPUUpdater {
    init() {}
    init(hostBundle: Bundle, applicationBundle: Bundle, userDriver: SPUUserDriver, delegate: SPUUpdaterDelegate) {
        fatalError("tests must not start an updater")
    }
    func start() throws { fatalError() }
    func checkForUpdates() { fatalError() }
}
struct SPUUpdatePermissionRequest {}
struct SUUpdatePermissionResponse {
    let automaticUpdateChecks: Bool
    let sendSystemProfile: Bool
}
struct SPUDownloadData {}
struct SUStandardVersionComparator {
    static let `default` = Self()
    func compareVersion(_ lhs: String, toVersion rhs: String) -> ComparisonResult {
        // Replay the Sparkle 2.8.0 results for these boundary cases. Numeric
        // string ordering alone would reject blank builds before our guard.
        switch (lhs, rhs) {
        case ("   ", "0"), ("", "r100"), ("   ", "r100"), ("110", "r100"), ("100 ", "100"):
            return .orderedDescending
        default:
            return lhs.compare(rhs, options: .numeric)
        }
    }
}
struct SPUUserUpdateState {}
enum SPUUserUpdateChoice { case install, dismiss }
enum SPUNoUpdateFoundReason { case unknown }
struct SUAppcast { let items: [SUAppcastItem] }

final class SUAppcastItem {
    static let sentinel = SUAppcastItem("", "")
    static func empty() -> SUAppcastItem { sentinel }

    let displayVersionString: String
    let versionString: String
    let channel: String?
    let minimumSystemVersion: String?
    var maximumSystemVersion: String?
    var isMacOsUpdate = true
    var minimumOperatingSystemVersionIsOK = true
    var maximumOperatingSystemVersionIsOK = true
    let isMajorUpgrade: Bool
    var fileURL: URL?
    var title, dateString, itemDescription: String?
    var releaseNotesURL, fullReleaseNotesURL: URL?
    var isDeltaUpdate = false
    var isInformationOnlyUpdate = false
    var deltaUpdates: [String: SUAppcastItem]?
    var propertiesDictionary: [AnyHashable: Any] = [:]

    init(_ display: String?, _ build: String, channel: String? = nil, minimum: String? = nil, major: Bool = false) {
        // Sparkle 2.8.0 copies versionString when shortVersionString is absent.
        displayVersionString = display ?? build
        versionString = build
        self.channel = channel
        minimumSystemVersion = minimum
        isMajorUpgrade = major
        fileURL = URL(string: "https://example.invalid/\(build).zip")
    }
}

struct SparkleUpdateChecker {
    static let logger = Self()
    static func feedURL(from bundle: Bundle) -> URL? { URL(string: "https://example.invalid/feed") }
    static let currentMacOSVersion = Version(versionNumber: "13.0", buildNumber: nil)
    enum Source { case sparkle }
    func log(_ source: Source, _ text: String) {}
}

enum UpdaterDebugLogger {
    static let shared = SparkleUpdateChecker.logger
}

struct GlobalConsoleManager {
    static let shared = Self()
    func appendOutput(_ text: String, source: String) {}
}

enum CurrentPage {
    case updater
    var title: String { "" }
}

extension SparkleCheckerOperation {
    private func logSparkleCallback(_ result: SparkleUpdateResult) {}
    private func formatNoUpdateReason(_ reason: SPUNoUpdateFoundReason) -> String { "" }

    func offer(_ item: SUAppcastItem) -> UpdateableApp? {
        createUpdate(from: item, includePreReleases: includePreReleases)
    }
}

@main
struct SparkleChecks {
    static func main() throws {
        alarm(10)
        var failures = 0
        func check(_ ok: Bool, _ message: String) {
            if !ok { print("FAIL \(message)"); failures += 1 }
        }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        let plist = path.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        func writeInstalled(_ display: String?, _ build: String?) throws {
            var info = ["CFBundleIdentifier": "org.example.fixture", "CFBundlePackageType": "APPL"]
            info["CFBundleShortVersionString"] = display
            info["CFBundleVersion"] = build
            try PropertyListEncoder().encode(info).write(to: plist, options: .atomic)
        }
        try writeInstalled("1.0", "100")
        guard let bundle = Bundle(url: path) else { throw CocoaError(.fileReadCorruptFile) }
        _ = bundle.infoDictionary // Prime the cache before replacing the plist on disk.
        let sample = AppInfo(path: path, appVersion: "1.0", appBuildNumber: "100")
        func installDriver(_ item: SUAppcastItem?, app: AppInfo? = nil, prereleases: Bool = false,
                           completion: @escaping (Bool, Error?) -> Void = { _, _ in }) -> SparkleUpdateDriver {
            SparkleUpdateDriver(appInfo: app ?? sample,
                                includePreReleases: prereleases, cachedAppcastItem: item,
                                progressCallback: { _, _ in }, completionCallback: completion)
        }
        func checker(_ app: AppInfo? = nil, prereleases: Bool = false,
                     completion: @escaping (UpdateableApp?) -> Void = { _ in }) -> SparkleCheckerOperation {
            SparkleCheckerOperation(appInfo: app ?? sample,
                                    bundle: bundle, feedURL: URL(string: "https://example.invalid/feed")!,
                                    includePreReleases: prereleases,
                                    currentMacOSVersion: SparkleUpdateChecker.currentMacOSVersion, completion: completion)
        }
        let updater = SPUUpdater()
        let current = SUAppcastItem("1.0", "100")
        let rebuild = SUAppcastItem("1.0", "101")
        let minor = SUAppcastItem("1.1", "110")
        let major = SUAppcastItem("2.0", "200", major: true)
        let beta = SUAppcastItem("3.0", "300", channel: "beta")
        let preview = SUAppcastItem("3.0-rc1", "301")
        let mixed = SUAppcast(items: [major, current])
        let regular = SUAppcast(items: mixed.items.filter { !$0.isMajorUpgrade })
        let empty = SUAppcastItem.empty()

        // Sparkle 2.8.0 tries compatible regular items first. Once it finds
        // a newer build it stops, even if the check callback drops the offer.
        func select(_ items: [SUAppcastItem], using pick: (SUAppcast, SPUUpdater) -> SUAppcastItem?) -> SUAppcastItem? {
            let compatible = items.filter { $0.minimumOperatingSystemVersionIsOK && $0.maximumOperatingSystemVersionIsOK }
            for pass in [compatible.filter { !$0.isMajorUpgrade }, compatible] where !pass.isEmpty {
                guard let choice = pick(SUAppcast(items: pass), updater) else {
                    check(false, "unexpected handoff to Sparkle's default selector")
                    return nil
                }
                if choice !== empty, SUStandardVersionComparator.default.compareVersion(
                    choice.versionString, toVersion: "100") == .orderedDescending { return choice }
            }
            return nil
        }

        func checkOffer(_ items: [SUAppcastItem], expected: SUAppcastItem?, _ label: String) {
            var offer: UpdateableApp?
            let operation = checker { offer = $0 }
            let choice = select(items, using: operation.bestValidUpdate)
            if let choice {
                operation.showUpdateFound(with: choice, state: SPUUserUpdateState()) { _ in }
            }
            check(choice === expected && offer?.appcastItem === expected, "\(label) check")
            let installer = installDriver(offer?.appcastItem)
            let live = select(items, using: installer.bestValidUpdate)
            check(live === expected, "\(label) install")
        }

        // Sparkle accepts an empty minimum and can rank a text prefix below
        // the numeric host OS. Exercise items that survived its OS filter.
        let fallback = SUAppcastItem("1.1", "110", minimum: "13.0")
        for minimum in ["", "  ", "bad", "macOS 15.0", "12beta", "v12.1", "12..0"] {
            let malformed = SUAppcastItem("1.2", "120", minimum: minimum)
            let label = "minimum \(minimum.debugDescription)"
            checkOffer([malformed, fallback], expected: fallback, label)
            checkOffer([malformed, major], expected: major, "\(label) with major upgrade")
            checkOffer([malformed], expected: nil, "\(label) alone")
            let installer = installDriver(SUAppcastItem("1.2", "120"))
            check(select([malformed], using: installer.bestValidUpdate) == nil, "\(label) changed after check")
        }
        checkOffer([minor, major], expected: minor, "missing minimum and regular update")
        let notice = SUAppcastItem("2.0", "200")
        notice.isInformationOnlyUpdate = true
        checkOffer([notice, fallback], expected: fallback, "information-only with enclosure")
        checkOffer([notice], expected: nil, "information-only")
        let noDownload = SUAppcastItem("3.0", "300")
        noDownload.fileURL = nil
        checkOffer([noDownload, fallback], expected: fallback, "missing download")

        // A resume bypasses selection entirely. A normal install supplies the
        // freshly filtered parent, which may advertise different deltas.
        func checkCallback(_ cached: SUAppcastItem?, _ item: SUAppcastItem, live: SUAppcastItem? = nil,
                           app: AppInfo? = nil, prereleases: Bool = false, install: Bool = false, _ label: String) {
            var choices: [SPUUserUpdateChoice] = []
            var completions: [Bool] = []
            let driver = installDriver(cached, app: app, prereleases: prereleases) { success, error in
                check(success == (error == nil), "\(label) completion error")
                completions.append(success)
            }
            if let live, app == nil {
                check(select([live], using: driver.bestValidUpdate) === live, "\(label) selection")
            } else if let live {
                // Force the callback even for stale or malformed builds that
                // the SDK might reject after asking for a selection.
                let selection = driver.bestValidUpdate(in: SUAppcast(items: [live]), for: updater)
                check(selection === live, "\(label) selection")
            }
            driver.showUpdateFound(with: item, state: SPUUserUpdateState()) { choices.append($0) }
            check(choices == [install ? .install : .dismiss], "\(label) choice")
            check(completions == (install ? [] : [false]), "\(label) initial completion")
            if install {
                driver.showReady { choices.append($0) }
                check(choices == [.install, .install], "\(label) ready")
                var acknowledged = false
                driver.showUpdateInstalledAndRelaunched(false) { acknowledged = true }
                check(acknowledged, "\(label) success acknowledgement")
            } else {
                driver.showReady { choices.append($0) }
                check(choices == [.dismiss, .dismiss], "\(label) late ready callback")
            }
            driver.dismissUpdateInstallation()
            driver.updater(updater, didFinishUpdateCycleFor: .updates, error: nil)
            driver.updater(updater, didFinishUpdateCycleFor: .updates, error: URLError(.cancelled))
            check(completions == [install], "\(label) single completion")
        }
        checkCallback(major, notice, "information-only callback must release the queue")
        checkCallback(nil, major, "missing selection")
        checkCallback(major, minor, "older staged release")
        checkCallback(minor, major, "unrequested higher release")
        checkCallback(major, SUAppcastItem("2.0", "201"), "different build")
        checkCallback(major, SUAppcastItem("2.0", "200", channel: "release"), "different channel")
        let relocated = SUAppcastItem("2.0", "200")
        relocated.fileURL = URL(string: "https://example.invalid/another.zip")
        checkCallback(major, relocated, "different URL")
        checkCallback(beta, beta, "beta now disabled")
        checkCallback(preview, preview, "prerelease display")
        checkCallback(beta, beta, prereleases: true, install: true, "opted-in beta")
        checkCallback(major, SUAppcastItem("2.0", "200", minimum: "15"), "stale minimum OS flag")
        let expired = SUAppcastItem("2.0", "200")
        expired.maximumSystemVersion = "12.9"
        checkCallback(major, expired, "stale maximum OS flag")
        let nonMac = SUAppcastItem("2.0", "200")
        nonMac.isMacOsUpdate = false
        checkCallback(major, nonMac, "non-macOS download")
        let compatible = SUAppcastItem("2.0", "200", minimum: "13.0")
        compatible.maximumSystemVersion = "13"
        checkCallback(major, compatible, install: true, "compatible resumed release")
        checkCallback(major, compatible, live: compatible, install: true, "normal major upgrade")
        checkCallback(rebuild, rebuild, install: true, "same display newer build")
        checkCallback(current, current, "already installed")
        checkCallback(rebuild, rebuild, live: rebuild, install: true, "normal rebuild")
        try writeInstalled("2.0", "200")
        checkCallback(major, major, "target updated while queued")
        try writeInstalled("1.0", "201")
        checkCallback(major, major, "older build despite newer display")
        try writeInstalled("3.0", "100")
        checkCallback(major, major, "older display despite newer build")

        // Keep the inventory's empty release separate from the SDK's display
        // fallback. Exercise both callbacks even if the checker rejects the item.
        func checkVersion(_ short: String?, _ build: String?, _ item: SUAppcastItem, install: Bool,
                          inventory: AppInfo? = nil, competing: [SUAppcastItem] = [], _ label: String) throws {
            try writeInstalled(short, build)
            #if HAS_BUNDLE_VERSION
            let info = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: plist))
            let fields = bundleVersion(info)
            let expected = short?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmed = build?.trimmingCharacters(in: .whitespacesAndNewlines)
            check(fields.version == expected && fields.build == (trimmed == "" ? nil : trimmed), "\(label) inventory fields")
            let app = inventory ?? AppInfo(path: path, appVersion: fields.version, appBuildNumber: fields.build)
            #else
            // The original metadata loader puts a lone build in appVersion.
            let display = short ?? ""
            let app = inventory ?? AppInfo(path: path, appVersion: display.isEmpty ? build ?? "" : display,
                                           appBuildNumber: display.isEmpty ? nil : build)
            #endif
            var offer: UpdateableApp?
            let operation = checker(app) { offer = $0 }
            let choice = operation.bestValidUpdate(in: SUAppcast(items: competing + [item]), for: updater)
            check(choice === (install ? item : empty), "\(label) selection")
            if choice === item {
                operation.showUpdateFound(with: item, state: SPUUserUpdateState()) { _ in }
            }
            check(offer?.appcastItem === (install ? item : nil), "\(label) offer")
            let cached = offer?.appcastItem ?? item
            checkCallback(cached, item, live: item, app: app, install: install, "\(label) normal")
            checkCallback(cached, item, app: app, install: install, "\(label) resume")
        }
        let nextBuild = SUAppcastItem(nil, "1025")
        for short: String? in [nil, "", " \t\n"] {
            try checkVersion(short, "1024", nextBuild, install: true, "build-only \(String(describing: short))")
        }
        try checkVersion(nil, "1024", SUAppcastItem("", "1025"), install: true, "empty remote short version")
        for build in ["", "1024", "1023", "1025..1", "1025x"] {
            try checkVersion(nil, "1024", SUAppcastItem(nil, build), install: false, "ineligible build \(build)")
        }
        try checkVersion(nil, nil, nextBuild, install: false, "missing installed build")
        try checkVersion(nil, "10..24", nextBuild, install: false, "invalid installed build")
        try checkVersion("Unknown", "1024", nextBuild, install: false, "unknown release")
        try checkVersion(nil, "1024", SUAppcastItem("2026.1", "500"), install: false, "lower separate build")
        try checkVersion(nil, "1024", SUAppcastItem("2026.1", "1025"), install: false, "ambiguous release")
        let legacy = AppInfo(path: path, appVersion: "1024", appBuildNumber: nil)
        try checkVersion(nil, "1024", SUAppcastItem("2026.1", "1025"), install: false,
                         inventory: legacy, "cached build in release field")
        let masked = SUAppcast(items: [SUAppcastItem("2026.1", "500"), nextBuild])
        let legacyCheck = checker(legacy)
        check(legacyCheck.bestValidUpdate(in: masked, for: updater) === nextBuild &&
              legacyCheck.offer(nextBuild)?.appcastItem === nextBuild, "older build masked the actual upgrade")
        let buildOnly = AppInfo(path: path, appVersion: "", appBuildNumber: "1024")
        let newest = SUAppcastItem(nil, "1026")
        let versions = SUAppcast(items: [nextBuild, SUAppcastItem("2026.1", "3000"), newest])
        check(checker(buildOnly).bestValidUpdate(in: versions, for: updater) === newest, "rank comparable builds only")
        for build: String? in [nil, "", " \t\n"] {
            try checkVersion("1.0", build, major, install: false, "unavailable build \(String(describing: build))")
        }
        for (installed, remote) in [("0", "   "), ("r100", ""), ("r100", "   ")] {
            let blank = SUAppcastItem("2.0", remote)
            blank.fileURL = major.fileURL
            let label = "blank remote build \(remote.debugDescription) over \(installed)"
            try checkVersion("1.0", installed, blank, install: false, label)
            try checkVersion("1.0", installed, minor, install: true, competing: [blank], "\(label) fallback")
        }
        let trailing = SUAppcastItem("1.1", "100 ")
        trailing.fileURL = minor.fileURL
        try checkVersion("1.0", "100", trailing, install: true, "raw remote build")
        try checkVersion("1.0", "100 ", trailing, install: false, "unchanged raw build")
        try checkVersion("1.0", "100 ", SUAppcastItem("1.0.5", "105"), install: true,
                         competing: [trailing], "unchanged raw build must not mask 105")
        check(Version(sparkleBundle: bundle)?.buildNumber == "100 ", "preserve the on-disk build")
        try checkVersion("2.0", "200", minor, install: false, inventory: sample, "stale lower inventory")
        let ahead = AppInfo(path: path, appVersion: "2.0", appBuildNumber: "200")
        try checkVersion("1.0", "100", minor, install: true, inventory: ahead, "stale higher inventory")
        checkOffer([SUAppcastItem("1.2", "100"), minor], expected: minor, "unchanged build must not hide an upgrade")
        for display in ["1.0", "1.1", "0.9"] {
            try checkVersion("1.0", "1024", SUAppcastItem(display, "1025"), install: display != "0.9",
                             "normal release \(display)")
        }
        try writeInstalled("1.0", "100")

        // Sparkle can ask again with other filters, including major upgrades.
        let first = checker()
        check(first.bestValidUpdate(in: regular, for: updater) === empty, "must explicitly reject current version")
        try writeInstalled("2.0", "200")
        check(first.bestValidUpdate(in: mixed, for: updater) === major, "empty first pass lost major upgrade")
        check(first.offer(major)?.availableBuildNumber == "200", "missing major upgrade callback")
        check(checker().bestValidUpdate(in: mixed, for: updater) === empty, "next check reused a stale snapshot")
        checkCallback(major, major, live: major, "updated between check and install")
        checkCallback(major, major, "updated between check and resume")
        try writeInstalled("1.0", "100")

        let next = checker()
        check(next.bestValidUpdate(in: SUAppcast(items: [minor]), for: updater) === minor, "normal release")
        check(next.bestValidUpdate(in: mixed, for: updater) === major, "reused a different slice's result")
        check(next.bestValidUpdate(in: regular, for: updater) === empty, "returned item outside current slice")
        check(next.offer(minor)?.availableVersion == "1.1", "lost earlier winning callback")
        check(next.offer(major)?.availableVersion == "2.0", "lost later winning callback")
        check(next.offer(rebuild) == nil && next.offer(SUAppcastItem("1.1", "111")) == nil, "unselected callback")

        let rejected = [current, SUAppcastItem("0.9", "900"), SUAppcastItem("Unknown", "999"), beta, preview]
        let stable = checker()
        check(stable.bestValidUpdate(in: SUAppcast(items: rejected + [rebuild]), for: updater) === rebuild,
              "build, channel, prerelease or downgrade")
        check(stable.offer(beta) == nil && stable.offer(preview) == nil, "rejected callback")
        let unknown = AppInfo(path: path, appVersion: "Unknown", appBuildNumber: "100")
        try writeInstalled("Unknown", "100")
        check(checker(unknown).bestValidUpdate(in: mixed, for: updater) === empty, "unknown installed release")
        try writeInstalled("1.0", "100")
        let tooOld = SUAppcastItem("4.0", "400")
        tooOld.maximumOperatingSystemVersionIsOK = false
        let tooNew = SUAppcastItem("5.0", "500", minimum: "14")
        tooNew.minimumOperatingSystemVersionIsOK = false
        check(stable.bestValidUpdate(in: SUAppcast(items: [tooNew]), for: updater) === tooNew,
              "OS diagnostic selection lost the latest release")
        for incompatible in [tooOld, tooNew, SUAppcastItem("6.0", "600", minimum: "bad")] {
            _ = stable.bestValidUpdate(in: SUAppcast(items: [incompatible]), for: updater)
            check(stable.offer(incompatible) == nil, "incompatible OS callback")
            checkCallback(incompatible, incompatible, "incompatible OS \(incompatible.versionString)")
        }
        check(stable.offer(rebuild)?.availableBuildNumber == "101", "lost compatible rebuild")
        let optedIn = checker(prereleases: true)
        check(optedIn.bestValidUpdate(in: SUAppcast(items: [preview, beta]), for: updater) === beta &&
              optedIn.offer(beta)?.isPreRelease == true, "opted-in beta channel")
        check(optedIn.bestValidUpdate(in: SUAppcast(items: [preview]), for: updater) === preview &&
              optedIn.offer(preview)?.isPreRelease == true, "opted-in release candidate")

        func deltaItem(_ display: String?, build: String = "200", from source: String = "100",
                       channel: String? = nil) -> SUAppcastItem {
            let item = SUAppcastItem(display, build, channel: channel, major: true)
            item.isDeltaUpdate = true
            item.fileURL = URL(string: "https://example.invalid/100-200.delta")
            item.propertiesDictionary["enclosure"] = ["sparkle:version": build, "sparkle:deltaFrom": source]
            item.propertiesDictionary["sparkle:shortVersionString"] = display
            return item
        }
        func checkDownload(_ parent: SUAppcastItem, _ callback: SUAppcastItem, install: Bool = false, _ label: String) {
            var offer: UpdateableApp?
            let operation = checker { offer = $0 }
            check(select([parent], using: operation.bestValidUpdate) === parent, "\(label) parent selection")
            operation.showUpdateFound(with: callback, state: SPUUserUpdateState()) { _ in }
            if install {
                check(offer?.appcastItem === parent && offer?.availableVersion == "2.0" &&
                      offer?.availableBuildNumber == parent.versionString && offer?.isPreRelease == false,
                      "\(label) show stable parent release")
            } else {
                check(offer == nil, "\(label) reject offer")
            }
            // Exercise both install paths even if the check failed.
            let cached = offer?.appcastItem ?? parent
            checkCallback(cached, callback, live: parent, install: install, "\(label) normal")
            checkCallback(cached, callback, install: install, "\(label) resume")
        }

        // Sparkle resolves each enclosure relative to the feed response URL.
        // A profile query or redirect can change that base between requests.
        let checkFeed = URL(string: "https://example.invalid/feed/appcast.xml?osVersion=13")!
        let installFeed = URL(string: "https://example.invalid/feed/appcast.xml")!
        let fullPath = "downloads/App.zip?build=200"
        let deltaPath = "downloads/App.delta?build=200"
        func enclosure(_ path: String, _ feed: URL, delta: Bool = false) -> SUAppcastItem {
            let item = delta ? deltaItem("2.0") : SUAppcastItem("2.0", "200")
            item.fileURL = URL(string: path, relativeTo: feed)!
            return item
        }
        let checked = enclosure(fullPath, checkFeed)
        let live = enclosure(fullPath, installFeed)
        checked.deltaUpdates = ["100": enclosure(deltaPath, checkFeed, delta: true)]
        let liveDelta = enclosure(deltaPath, installFeed, delta: true)
        live.deltaUpdates = ["100": liveDelta]
        checkCallback(checked, live, live: live, install: true, "relative full download across feed requests")
        checkCallback(checked, liveDelta, live: live, install: true, "relative delta after parent refresh")
        for path in ["/feed/\(fullPath)", "../feed/\(fullPath)", "//example.invalid/feed/\(fullPath)",
                     "https://example.invalid/feed/\(fullPath)"] {
            checkDownload(checked, enclosure(path, installFeed), install: true, "equivalent download \(path)")
        }

        // Round-trip the actual Foundation URL, including its original base.
        let priorFeed = URL(string: "https://example.invalid/feed/appcast.xml?run=2")!
        for callback in [enclosure(fullPath, priorFeed), enclosure(deltaPath, priorFeed, delta: true)] {
            let original = callback.fileURL!
            let data = try NSKeyedArchiver.archivedData(withRootObject: original as NSURL, requiringSecureCoding: true)
            callback.fileURL = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSURL.self, from: data) as URL?
            check(callback.fileURL?.baseURL == priorFeed, "archived feed base")
            checkDownload(checked, callback, install: true, "archived download \(original.relativeString)")
        }

        for base in ["https://other.invalid/feed/", "https://example.invalid/other/",
                     "https://example.invalid:8443/feed/", "http://example.invalid/feed/"] {
            let feed = URL(string: base + "appcast.xml")!
            let changed = enclosure(fullPath, feed)
            check(select([changed], using: installDriver(checked).bestValidUpdate) == nil, "changed parent \(base)")
            checkDownload(checked, changed, "changed full download \(base)")
            checkDownload(checked, enclosure(deltaPath, feed, delta: true), "changed delta download \(base)")
        }
        let changedQuery = enclosure("downloads/App.zip?build=201", installFeed)
        check(select([changedQuery], using: installDriver(checked).bestValidUpdate) == nil, "changed parent query")
        checkDownload(checked, changedQuery, "changed download query")
        checkDownload(checked, enclosure("downloads/App.delta?build=201", installFeed, delta: true),
                      "changed delta query")

        // Only the main enclosure carries the short version in older feeds.
        // Sparkle 2.8.0 displays the delta's own build in that case.
        let legacyRelease = SUAppcastItem("2.0", "200")
        legacyRelease.propertiesDictionary["enclosure"] = ["sparkle:version": "200", "sparkle:shortVersionString": "2.0"]
        let legacyDelta = deltaItem(nil)
        checkDownload(legacyRelease, legacyDelta, "unlisted legacy delta")
        legacyRelease.deltaUpdates = ["100": legacyDelta]
        checkDownload(legacyRelease, legacyDelta, install: true, "legacy enclosure delta")
        checkDownload(legacyRelease, deltaItem(nil, from: "99"), "same URL but different delta source")
        try writeInstalled("1.0", "100 ")
        let spacedDelta = deltaItem(nil, from: "100 ")
        let spacedRelease = SUAppcastItem("2.0", "200")
        spacedRelease.deltaUpdates = ["100": legacyDelta, "100 ": spacedDelta]
        checkDownload(spacedRelease, spacedDelta, install: true, "delta for exact on-disk build")
        checkDownload(spacedRelease, legacyDelta, "delta for trimmed build")
        try writeInstalled("1.0", "100")
        let wrongDownload = deltaItem(nil)
        wrongDownload.fileURL = URL(string: "https://example.invalid/other.delta")
        checkDownload(legacyRelease, wrongDownload, "wrong delta download")
        checkDownload(legacyRelease, SUAppcastItem(nil, "200"), "no display fallback for full download")
        let explicitBuild = deltaItem(nil)
        explicitBuild.propertiesDictionary["enclosure"] = ["sparkle:version": "200", "sparkle:deltaFrom": "100",
                                                           "sparkle:shortVersionString": "200"]
        checkDownload(legacyRelease, explicitBuild, "explicit delta short version is not a fallback")
        legacyRelease.deltaUpdates = ["100": explicitBuild]
        checkDownload(legacyRelease, legacyDelta, "callback omits conflicting listed short version")
        for invalid in [deltaItem("2.1"), deltaItem("200"), deltaItem(nil, build: "201")] {
            legacyRelease.deltaUpdates = ["100": invalid]
            checkDownload(legacyRelease, invalid, "conflicting delta \(invalid.displayVersionString)")
        }

        // A fallback build can look like an alpha tag on a stable release.
        for build in ["200a", "20260401a", "200.0a9f"] {
            let release = SUAppcastItem("2.0", build)
            release.propertiesDictionary["enclosure"] = ["sparkle:version": build, "sparkle:shortVersionString": "2.0"]
            let patch = deltaItem(nil, build: build)
            check(patch.isPreRelease && !release.isPreRelease, "\(build) resembles a prerelease only on the delta")
            checkDownload(release, patch, "\(build) unlisted delta")
            release.deltaUpdates = ["100": patch]
            checkDownload(release, deltaItem(nil, build: build), install: true, "\(build) stable legacy delta")
        }
        let stableParent = SUAppcastItem("2.0", "200a")
        for mismatch in [deltaItem(nil, build: "200a", channel: "release"), deltaItem("2.0-beta", build: "200a")] {
            stableParent.deltaUpdates = ["100": mismatch]
            checkDownload(stableParent, mismatch, "conflicting delta channel or short version")
        }
        let patch = deltaItem(nil, build: "200a")
        let prerelease = SUAppcastItem("2.0-rc1", "200a")
        prerelease.deltaUpdates = ["100": patch]
        checkOffer([prerelease], expected: nil, "prerelease parent")
        checkCallback(prerelease, patch, "resumed prerelease parent")
        checkCallback(prerelease, patch, live: prerelease, prereleases: true, install: true, "opted-in parent")
        stableParent.deltaUpdates = ["100": patch]
        try writeInstalled("1.0", "101")
        checkCallback(stableParent, patch, live: stableParent, "changed delta source at install")
        checkCallback(stableParent, patch, "changed delta source at resume")
        try writeInstalled("1.0", "100")

        let padded = SUAppcastItem("2.0", " 200")
        padded.fileURL = legacyRelease.fileURL
        padded.propertiesDictionary["enclosure"] = ["sparkle:version": " 200", "sparkle:shortVersionString": "2.0"]
        checkOffer([padded, minor], expected: minor, "padded build cannot hide another offer")
        try checkVersion("1.0", "100", padded, install: false, "padded enclosure build")

        // Sparkle 2 item-level short versions apply to both enclosures.
        major.propertiesDictionary["sparkle:shortVersionString"] = "2.0"
        let delta = deltaItem("2.0")
        check(next.offer(delta) == nil, "unrelated delta with the same versions")
        checkCallback(major, delta, "unlisted delta")
        major.deltaUpdates = ["99": delta]
        checkCallback(major, delta, "delta for a different installed build")
        checkDownload(major, delta, "delta listed only for a different build")
        major.deltaUpdates = ["100": delta]
        checkDownload(major, deltaItem("2.0"), install: true, "item-level short version")
        checkDownload(major, legacyDelta, "fallback does not match listed delta")
        check(next.offer(delta)?.appcastItem === major, "offer must retain the top-level item for a delta")
        checkCallback(major, delta, install: true, "resumed matching delta")
        let refreshed = SUAppcastItem("2.0", "200", major: true)
        checkCallback(major, delta, live: refreshed, "removed delta")
        checkCallback(refreshed, delta, live: major, install: true, "newly listed delta")
        refreshed.minimumOperatingSystemVersionIsOK = false
        refreshed.deltaUpdates = ["100": delta]
        checkCallback(refreshed, delta, "incompatible delta parent")
        delta.maximumOperatingSystemVersionIsOK = false
        checkCallback(major, delta, "incompatible delta")
        delta.maximumOperatingSystemVersionIsOK = true
        check(checker().bestValidUpdate(in: SUAppcast(items: [delta, minor]), for: updater) === minor,
              "returned a delta directly")

        var completions: [Bool] = []
        let driver = installDriver(major) { success, error in completions.append(!success && error != nil) }
        check(driver.bestValidUpdate(in: regular, for: updater) === empty, "installed from a stale slice")
        let fresh = SUAppcastItem("2.0", "200", major: true)
        check(driver.bestValidUpdate(in: SUAppcast(items: [fresh]), for: updater) === fresh, "must return live item")
        let other = SUAppcastItem("2.0", "200", channel: "beta")
        check(driver.bestValidUpdate(in: SUAppcast(items: [other]), for: updater) === empty, "substituted channel")
        fresh.fileURL = URL(string: "https://example.invalid/changed.zip")
        check(driver.bestValidUpdate(in: SUAppcast(items: [fresh]), for: updater) === empty, "changed download")
        fresh.fileURL = major.fileURL
        fresh.isInformationOnlyUpdate = true
        check(driver.bestValidUpdate(in: SUAppcast(items: [fresh]), for: updater) === empty, "information-only install")
        let betaDriver = installDriver(beta)
        check(betaDriver.bestValidUpdate(in: SUAppcast(items: [beta]), for: updater) === empty, "beta now disabled")
        let enabled = installDriver(beta, prereleases: true)
        check(enabled.bestValidUpdate(in: SUAppcast(items: [beta]), for: updater) === beta, "beta enabled")
        var acknowledged = false
        driver.showUpdateNotFoundWithError(URLError(.resourceUnavailable)) { acknowledged = true }
        driver.dismissUpdateInstallation()
        driver.updater(updater, didFinishUpdateCycleFor: .updates, error: URLError(.resourceUnavailable))
        check(completions == [true] && acknowledged, "unavailable selection holds the update queue")

        // Sparkle 2.8.0 bypasses showUpdaterError on cancellation. Also
        // simulate a deferral error (normally limited to silent installs).
        for code in [4007, 4008] {
            let error = NSError(domain: "SUSparkleErrorDomain", code: code)
            var results: [Int] = []
            let operation = installDriver(major) { success, failure in
                results.append(success ? 0 : (failure as NSError?)?.code ?? -1)
            }
            operation.showUpdateFound(with: major, state: SPUUserUpdateState()) {
                check($0 == .install, "valid update before authorization")
            }
            operation.dismissUpdateInstallation()
            operation.updater(updater, didFinishUpdateCycleFor: .updatesInBackground, error: error)
            operation.updater(updater, didFinishUpdateCycleFor: .updates, error: nil)
            check(results.isEmpty, "premature completion on dismissal or unrelated cycle")
            operation.updater(updater, didFinishUpdateCycleFor: .updates, error: error)
            check(results == [code], "authorization \(code) did not finish")
            var errorAcknowledged = false
            operation.showUpdaterError(error) { errorAcknowledged = true }
            check(errorAcknowledged && results == [code], "duplicate completion for \(code)")
        }
        guard failures == 0 else { exit(1) }
        print("PASS Sparkle filtered selections, callbacks and install revalidation")
    }
}
