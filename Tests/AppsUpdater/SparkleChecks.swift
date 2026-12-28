// Added by oldwinter. Synthetic Sparkle inputs for Tests/AppsUpdater/run.sh.
import Foundation

struct AppInfo: Hashable {
    let bundleIdentifier = "org.example.fixture"
    let appName = "Fixture"
    let appVersion: String
    let appBuildNumber: String?
}
struct HomebrewPackageID: Hashable {}
protocol SPUUserDriver {}
protocol SPUUpdaterDelegate {}
struct SPUUpdater {}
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
    var minimumOperatingSystemVersionIsOK = true
    var maximumOperatingSystemVersionIsOK = true
    let isMajorUpgrade: Bool
    var fileURL: URL?
    var title, dateString, itemDescription: String?
    var releaseNotesURL, fullReleaseNotesURL: URL?
    var isDeltaUpdate = false
    var isInformationOnlyUpdate = false
    var deltaUpdates: [String: SUAppcastItem]?

    init(_ display: String, _ build: String, channel: String? = nil, minimum: String? = nil, major: Bool = false) {
        displayVersionString = display
        versionString = build
        self.channel = channel
        minimumSystemVersion = minimum
        isMajorUpgrade = major
        fileURL = URL(string: "https://example.invalid/\(build).zip")
    }
}

struct SparkleUpdateChecker {
    static let logger = Self()
    static let currentMacOSVersion = Version(versionNumber: "13.0", buildNumber: nil)
    enum Source { case sparkle }
    func log(_ source: Source, _ text: String) {}
}

struct FixtureDriver {
    let logger = SparkleUpdateChecker.logger
    let cachedAppcastItem: SUAppcastItem?
    var includePreReleases = false
    var progressCallback: (Double, UpdateStatus) -> Void = { _, _ in }
    var completionCallback: (Bool, Error?) -> Void = { _, _ in }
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
    static func main() {
        alarm(10)
        var failures = 0
        func check(_ ok: Bool, _ message: String) {
            if !ok { print("FAIL \(message)"); failures += 1 }
        }
        func checker(_ installed: String = "1.0", prereleases: Bool = false,
                     completion: @escaping (UpdateableApp?) -> Void = { _ in }) -> SparkleCheckerOperation {
            SparkleCheckerOperation(appInfo: AppInfo(appVersion: installed, appBuildNumber: "100"),
                                    bundle: .main, feedURL: URL(string: "https://example.invalid/feed")!,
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
                if choice !== empty, let build = Int(choice.versionString), build > 100 { return choice }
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
            let installer = FixtureDriver(cachedAppcastItem: offer?.appcastItem)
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
            let installer = FixtureDriver(cachedAppcastItem: SUAppcastItem("1.2", "120"))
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

        // A resumed callback may arrive without a fresh selection pass.
        var resumed = FixtureDriver(cachedAppcastItem: major)
        var choices: [SPUUserUpdateChoice] = []
        var failuresReported = 0
        resumed.completionCallback = { success, error in
            if !success && error != nil { failuresReported += 1 }
        }
        resumed.showUpdateFound(with: notice, state: SPUUserUpdateState()) { choices.append($0) }
        check(choices == [.dismiss] && failuresReported == 1, "information-only callback must release the queue")
        let valid = FixtureDriver(cachedAppcastItem: major)
        valid.showUpdateFound(with: major, state: SPUUserUpdateState()) { choices.append($0) }
        check(choices.last == .install, "valid callback remains installable")

        // Sparkle can ask again with other filters, including major upgrades.
        let first = checker()
        check(first.bestValidUpdate(in: regular, for: updater) === empty, "must explicitly reject current version")
        check(first.bestValidUpdate(in: mixed, for: updater) === major, "empty first pass lost major upgrade")
        check(first.offer(major)?.availableBuildNumber == "200", "missing major upgrade callback")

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
        check(checker("Unknown").bestValidUpdate(in: mixed, for: updater) === empty, "unknown installed release")
        let tooOld = SUAppcastItem("4.0", "400")
        tooOld.maximumOperatingSystemVersionIsOK = false
        let tooNew = SUAppcastItem("5.0", "500", minimum: "14")
        tooNew.minimumOperatingSystemVersionIsOK = false
        check(stable.bestValidUpdate(in: SUAppcast(items: [tooNew]), for: updater) === tooNew,
              "OS diagnostic selection lost the latest release")
        for incompatible in [tooOld, tooNew, SUAppcastItem("6.0", "600", minimum: "bad")] {
            _ = stable.bestValidUpdate(in: SUAppcast(items: [incompatible]), for: updater)
            check(stable.offer(incompatible) == nil, "incompatible OS callback")
        }
        check(stable.offer(rebuild)?.availableBuildNumber == "101", "lost compatible rebuild")
        let optedIn = checker(prereleases: true)
        check(optedIn.bestValidUpdate(in: SUAppcast(items: [preview, beta]), for: updater) === beta &&
              optedIn.offer(beta)?.isPreRelease == true, "opted-in beta channel")
        check(optedIn.bestValidUpdate(in: SUAppcast(items: [preview]), for: updater) === preview &&
              optedIn.offer(preview)?.isPreRelease == true, "opted-in release candidate")

        let delta = SUAppcastItem("2.0", "200", major: true)
        delta.isDeltaUpdate = true
        delta.fileURL = URL(string: "https://example.invalid/100-200.delta")
        check(next.offer(delta) == nil, "unrelated delta with the same versions")
        major.deltaUpdates = ["100": delta]
        check(next.offer(delta)?.appcastItem === major, "offer must retain the top-level item for a delta")
        check(checker().bestValidUpdate(in: SUAppcast(items: [delta, minor]), for: updater) === minor,
              "returned a delta directly")

        var driver = FixtureDriver(cachedAppcastItem: major)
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
        var betaDriver = FixtureDriver(cachedAppcastItem: beta)
        check(betaDriver.bestValidUpdate(in: SUAppcast(items: [beta]), for: updater) === empty, "beta now disabled")
        betaDriver.includePreReleases = true
        check(betaDriver.bestValidUpdate(in: SUAppcast(items: [beta]), for: updater) === beta, "beta enabled")
        var completed = false
        var acknowledged = false
        driver.completionCallback = { success, error in completed = !success && error != nil }
        driver.showUpdateNotFoundWithError(URLError(.resourceUnavailable)) { acknowledged = true }
        check(completed && acknowledged, "unavailable selection holds the update queue")
        guard failures == 0 else { exit(1) }
        print("PASS Sparkle filtered selections, callbacks and install revalidation")
    }
}
