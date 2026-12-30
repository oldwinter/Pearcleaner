#!/bin/bash
# Added by oldwinter. Replay Sparkle's check callbacks without starting an updater.
set -euo pipefail
cd "$(dirname "$0")/../.."
src=Pearcleaner/Logic/AppsUpdater
work=$(mktemp -d "${TMPDIR:-/tmp}/pear-current.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/home"
export HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work"
{
    sed -n '/^enum UpdateSource:/,/^}$/p
            /^enum UpdateStatus:/,/^}$/p
            /^struct UpdateableApp:/,/^}$/p' "$src/Models.swift"
    sed -n '/^extension Version {/,/^}$/p
            /^extension SUAppcastItem {/,/^}$/p
            /^private enum SparkleUpdateResult {/,/^}$/p
            /^private class SparkleCheckerOperation:/,/^    }$/p
            /^    private func finish(/,/^    }$/p
            /^    private func createUpdate(/,/^    }$/p
            /^    func showUpdateFound(/,/^    }$/p
            /^    func showUpdateNotFoundWithError(/,/^    }$/p
            /^    func showUpdaterError(/,/^    }$/p
            /^    private func extractResultFromNoUpdateError(/,/^    }$/p
            /^    private func processResult(/,/^    }$/p
            /^    func allowedChannels(/,/^}$/p' "$src/SparkleUpdateChecker.swift"
    sed -n '/^class SparkleUpdateDriver:/,/^}$/p' "$src/SparkleUpdateDriver.swift"
    cat "$src/SparkleUpdateOperation.swift"
    echo
    cat <<'SWIFT'
import Foundation
struct AppInfo {
    let path: URL, appVersion: String, appBuildNumber: String?
    let appName = "Fixture", bundleIdentifier = "org.example.fixture"
}
struct HomebrewPackageID: Hashable {}
protocol SPUUserDriver {}
protocol SPUUpdaterDelegate {}
extension SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {}
}
enum SPUUpdateCheck { case updates, updatesInBackground }
struct SPUUpdatePermissionRequest {}
struct SUUpdatePermissionResponse { let automaticUpdateChecks: Bool, sendSystemProfile: Bool }
struct SPUDownloadData {}
final class SPUUpdater {
    static var starts = 0, acknowledgements = 0
    weak var driver: SparkleUpdateDriver?
    init() {}
    init(hostBundle: Bundle, applicationBundle: Bundle, userDriver: SPUUserDriver, delegate: SPUUpdaterDelegate) {
        driver = userDriver as? SparkleUpdateDriver
    }
    func start() throws { Self.starts += 1 }
    func checkForUpdates() {
        driver?.showUpdateNotFoundWithError(URLError(.resourceUnavailable)) { Self.acknowledgements += 1 }
    }
}
enum UpdaterDebugLogger { static let shared = SparkleUpdateChecker.logger }
struct GlobalConsoleManager {
    static let shared = Self()
    func appendOutput(_ text: String, source: String) {}
}
enum CurrentPage { case updater; var title: String { "" } }
struct SPUUserUpdateState {}
enum SPUUserUpdateChoice { case dismiss, install }
enum SPUNoUpdateFoundReason: Int32 { case unknown, onLatestVersion, onNewerThanLatestVersion, systemIsTooOld }
enum SUError: Int { case noUpdateError }
let SUSparkleErrorDomain = "fixture", SPULatestAppcastItemFoundKey = "item", SPUNoUpdateFoundReasonKey = "reason"
struct SUStandardVersionComparator {
    static let `default` = Self()
    func compareVersion(_ a: String, toVersion b: String) -> ComparisonResult { a.compare(b, options: .numeric) }
}
struct SUAppcast { let items: [SUAppcastItem] }
final class SUAppcastItem {
    static let sentinel = SUAppcastItem("", "")
    static func empty() -> SUAppcastItem { sentinel }
    let displayVersionString, versionString: String
    var channel, minimumSystemVersion, maximumSystemVersion, title, itemDescription, dateString: String?
    var fileURL = URL(string: "https://example.invalid/app.zip"), releaseNotesURL, fullReleaseNotesURL: URL?
    var isMacOsUpdate = true, minimumOperatingSystemVersionIsOK = true, maximumOperatingSystemVersionIsOK = true
    var isDeltaUpdate = false, isInformationOnlyUpdate = false
    var deltaUpdates: [String: SUAppcastItem]?, propertiesDictionary: [AnyHashable: Any] = [:]
    init(_ name: String?, _ build: String) { displayVersionString = name ?? build; versionString = build }
}
struct SparkleUpdateChecker {
    static func feedURL(from bundle: Bundle) -> URL? { URL(string: "https://example.invalid/feed") }
    static let currentMacOSVersion = Version(versionNumber: "13.0", buildNumber: nil)
    static let logger = Self()
    enum Source { case sparkle }
    func log(_ source: Source, _ text: String) {}
}
extension SparkleCheckerOperation {
    private func logSparkleCallback(_ result: SparkleUpdateResult) {}
    private func formatNoUpdateReason(_ reason: SPUNoUpdateFoundReason) -> String { "" }
}

@main struct Check {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory
        let updater = SPUUpdater()
        let equal = SUAppcastItem("1.0", "100"), newer = SUAppcastItem("1.1", "110")
        var failures = 0
        func run(_ label: String, _ items: [SUAppcastItem]?, _ current: Bool = false,
                 local: String? = "1.0", build: String = "100", allowBeta: Bool = false,
                 latest: SUAppcastItem? = nil, reason: SPUNoUpdateFoundReason = .onLatestVersion,
                 drift: [String: String] = [:], error: Bool = false, upgrade: Bool = false,
                 reload: Bool = false, late: Bool = false) throws {
            let path = root.appendingPathComponent(UUID().uuidString + ".app")
            let plist = path.appendingPathComponent("Contents/Info.plist")
            try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            let appInfo = AppInfo(path: path, appVersion: local ?? "", appBuildNumber: build)
            var info = ["CFBundleIdentifier": appInfo.bundleIdentifier, "CFBundleVersion": build, "CFBundlePackageType": "APPL"]
            info["CFBundleShortVersionString"] = local
            try PropertyListEncoder().encode(info).write(to: plist)
            let bundle = Bundle(url: path)!
            var completed = 0, updates = 0, hits: [URL] = []
            let operation = SparkleCheckerOperation(appInfo: appInfo, bundle: bundle,
                feedURL: URL(string: "https://example.invalid/feed")!, includePreReleases: allowBeta,
                currentMacOSVersion: Version(versionNumber: "13.0", buildNumber: nil)) {
                completed += 1
                if $0?.appcastItem === newer { updates += 1 }
            }
            let onCurrent: ((URL) -> Void)? = { hits.append($0) }
SWIFT
    sed -n '/^                operation.onNoUpdate = /,/^                }$/p' "$src/SparkleUpdateChecker.swift"
    cat <<'SWIFT'
            if let items {
                let feed = SUAppcast(items: items)
                operation.updater(updater, didFinishLoading: feed)
                if !items.isEmpty {
                    for _ in 1...3 { _ = operation.bestValidUpdate(in: feed, for: updater) }
                }
                if reload { operation.updater(updater, didFinishLoading: SUAppcast(items: [])) }
            }
            if !drift.isEmpty {
                try PropertyListEncoder().encode(info.merging(drift) { $1 }).write(to: plist, options: .atomic)
            }
            var payload: [String: Any] = [SPUNoUpdateFoundReasonKey: NSNumber(value: reason.rawValue)]
            payload[SPULatestAppcastItemFoundKey] = latest
            let result = NSError(domain: SUSparkleErrorDomain, code: SUError.noUpdateError.rawValue, userInfo: payload)
            if error { operation.showUpdaterError(URLError(.timedOut)) {} }
            else if upgrade { operation.showUpdateFound(with: newer, state: SPUUserUpdateState()) { _ in } }
            else { operation.showUpdateNotFoundWithError(result) {} }
            if late { operation.showUpdateNotFoundWithError(result) {} }
            let ok = hits == (current ? [path] : []) && completed == 1 && updates == (upgrade ? 1 : 0)
            print(ok ? "PASS" : "FAIL", label)
            if !ok { failures += 1 }
        }
        try run("same", [equal], true)
        try run("ahead", [equal], true, local: "2.0", build: "200")
        try run("same build only", [SUAppcastItem(nil, "1024")], true, local: nil, build: "1024")
        try run("ahead build only", [SUAppcastItem(nil, "1023")], true, local: nil, build: "1024")
        try run("empty", [])
        try run("no load or item", nil)
        try run("direct item", nil, true, latest: equal)
        try run("direct ahead", nil, true, build: "101", latest: equal, reason: .onNewerThanLatestVersion)
        try run("direct unproven", nil, latest: newer)
        try run("latest contradicts feed", [equal], latest: newer)
        try run("reloaded empty", [equal], reload: true)
        try run("unknown", [equal], reason: .unknown)
        try run("OS reason", [equal], reason: .systemIsTooOld)
        try run("timeout", [equal], error: true)
        try run("late after timeout", [equal], latest: equal, error: true, late: true)
        try run("late after current", [equal], true, latest: equal, late: true)
        try run("upgrade", [equal, newer], upgrade: true)
        try run("conflicting feed", [equal, newer])
        try run("unreadable candidate", [equal, SUAppcastItem("unknown", "101")])
        try run("other application", [equal], drift: ["CFBundleIdentifier": "org.example.other"])
        try run("other build", [equal], drift: ["CFBundleVersion": "101"])
        try run("other release", [equal], drift: ["CFBundleShortVersionString": "1.1"])
        try run("unrecognized local", [equal], local: "unknown")
        try run("ambiguous remote release", [equal], local: nil, build: "1024")
        try run("same raw build, higher release", [SUAppcastItem("1.1", "100 ")], build: "100 ")
        for build in ["", "r100", " 99", "99..1", "99x", "99\n"] {
            try run("invalid build \(build.debugDescription)", [SUAppcastItem("1.0", build)])
        }
        for (name, build) in [("unknown", "100"), ("1.1", "100"), ("1.1", "99"), ("0.9", "101"), ("1.0-rc1", "99")] {
            try run("unconfirmed \(name)/\(build)", [SUAppcastItem(name, build)])
        }
        func modified(_ change: (SUAppcastItem) -> Void) -> SUAppcastItem {
            let item = SUAppcastItem("1.0", "100")
            change(item)
            return item
        }
        try run("no download", [modified { $0.fileURL = nil }])
        try run("information only", [modified { $0.isInformationOnlyUpdate = true }])
        try run("delta", [modified { $0.isDeltaUpdate = true }])
        try run("not macOS", [modified { $0.isMacOsUpdate = false }])
        try run("invalid bound", [modified { $0.minimumSystemVersion = "macOS 10" }])
        try run("OS too old", [modified { $0.minimumSystemVersion = "14" }])
        try run("OS too new", [modified { $0.maximumSystemVersion = "12" }])
        try run("SDK rejected", [modified { $0.minimumOperatingSystemVersionIsOK = false }])
        try run("beta disabled", [modified { $0.channel = "beta" }])
        try run("beta allowed", [modified { $0.channel = "beta" }], true, allowBeta: true)
        try run("unknown channel", [modified { $0.channel = "custom" }], allowBeta: true)
        try run("stable with filtered beta", [equal, modified { $0.channel = "beta" }], true)
        // The loaded feed precedes the three selection passes. A filtered
        // announcement can still contradict an otherwise current release.
        let announcements: [(String, (SUAppcastItem) -> Void)] = [
            ("web", { item in item.fileURL = nil }),
            ("information", { item in item.isInformationOnlyUpdate = true }),
            ("invalid minimum", { item in item.minimumSystemVersion = "macOS 99.0" }),
            ("invalid maximum", { item in
                item.maximumSystemVersion = "invalid"
                item.maximumOperatingSystemVersionIsOK = false
            })
        ]
        for (kind, change) in announcements {
            let high = SUAppcastItem("2.0", "200"), low = SUAppcastItem("0.9", "90")
            change(high)
            change(low)
            try run("newer \(kind)", [equal, high])
            try run("newer \(kind) first", [high, equal])
            try run("older \(kind) only", [low])
            try run("older \(kind) with valid current", [low, equal], true)
            try run("older \(kind) with installed ahead", [equal, low], true, local: "3.0", build: "300")
        }
        let preview = SUAppcastItem("2.0-rc1", "200")
        preview.fileURL = nil
        try run("filtered preview announcement", [preview, equal], true)
        try run("enabled preview announcement", [preview, equal], allowBeta: true)
        let announcement = SUAppcastItem("2.0", "200")
        announcement.isInformationOnlyUpdate = true
        announcement.channel = "beta"
        try run("disabled beta announcement", [equal, announcement], true)
        try run("enabled beta announcement", [equal, announcement], allowBeta: true)
        announcement.channel = "custom"
        try run("unsubscribed announcement", [equal, announcement], true, allowBeta: true)
        announcement.channel = nil
        announcement.isMacOsUpdate = false
        try run("other platform announcement", [equal, announcement], true)
        announcement.isMacOsUpdate = true
        announcement.isDeltaUpdate = true
        try run("delta announcement", [equal, announcement], true)
        let rebuild = SUAppcastItem("1.0", "101")
        rebuild.fileURL = nil
        try run("newer build, web only", [rebuild, equal])
        let build = SUAppcastItem(nil, "101")
        build.isInformationOnlyUpdate = true
        try run("build-only announcement", [SUAppcastItem(nil, "100"), build], local: nil)
        // Exercise the production operation and driver. The framework boundary
        // above returns a terminal no-update callback synchronously, without UI.
        let queue = OperationQueue()
        for mode in ["no offer", "cached removal", "missing"] {
            let path = root.appendingPathComponent(UUID().uuidString + ".app")
            let plist = path.appendingPathComponent("Contents/Info.plist")
            let app = AppInfo(path: path, appVersion: "1.0", appBuildNumber: "100")
            let info = ["CFBundleIdentifier": app.bundleIdentifier, "CFBundleVersion": "100", "CFBundlePackageType": "APPL"]
            if mode != "missing" {
                try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
                try PropertyListEncoder().encode(info).write(to: plist)
            }
            let warm = Bundle(url: path)
            if mode == "cached removal" { try FileManager.default.removeItem(at: path) }
            let offer = UpdateableApp(appInfo: app, availableVersion: "1.1", availableBuildNumber: nil,
                source: .sparkle, adamID: nil, appStoreURL: nil, releaseTitle: nil, releaseDescription: nil,
                releaseNotesLink: nil, releaseDate: nil, isPreRelease: false, isIOSApp: false, foundInRegion: nil,
                appcastItem: newer)
            var completions: [Bool] = []
            SPUUpdater.starts = 0
            SPUUpdater.acknowledgements = 0
            let operation = SparkleUpdateOperation(app: offer, includePreReleases: false, canStart: { true },
                progressCallback: { _, _ in fatalError("Unexpected progress") },
                completionCallback: { ok, error in completions.append(!ok && error != nil) })
            queue.addOperation(operation)
            for _ in 0..<200 where !operation.isFinished { try await Task.sleep(nanoseconds: 5_000_000) }
            withExtendedLifetime(warm) {}
            let expected = mode == "no offer" ? 1 : 0
            let ok = operation.isFinished && completions == [true] && SPUUpdater.starts == expected &&
                SPUUpdater.acknowledgements == expected
            print(ok ? "PASS" : "FAIL", "F5 driver", mode, "starts", SPUUpdater.starts, "callbacks", completions.count)
            if !ok { failures += 1 }
        }
        if failures != 0 { exit(1) }
    }
}
SWIFT
} > "$work/Check.swift"
/usr/bin/swiftc -j 1 -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -enable-bare-slash-regex \
    "$src/VersionComparison.swift" "$work/Check.swift" -o "$work/check"
"$work/check"
