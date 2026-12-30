// Added in this fork. Run via test_homebrew_pins.py with a synthetic prefix and executable.
// Modified by oldwinter to cover external pins and confirmed dependency retries.
// Modified by oldwinter to exercise app update selection, cancellation and forced removal.
// Modified by oldwinter to cover retries, cached results, unhide and Stop during a pin change.
// Modified by oldwinter to cover overlapping queue actions, refresh cancellation and uninstall warnings.
// Modified by oldwinter to drive both pages against the same suspended child processes.
// Modified by oldwinter to exercise temporary pins across sources and release queued installations individually.
// Modified by oldwinter to interleave installation changes, dependency retry and progressive scans.
// Modified by oldwinter to put queued app fixtures on disk and model successful rack removal.
// Modified by oldwinter to supply the offline Browse catalog and a separate receipt fixture.
// Modified by oldwinter to retire the fake Formula rack on genuine retry success.
import Combine
import Foundation

let home = ProcessInfo.processInfo.environment["HOME"]!
func isOSArm() -> Bool { true }
func printOS(_ message: String) {}
extension String { var sortKey: String { self } }
enum CurrentPage { case homebrew, updater, sparkle, appStore, applications; var title: String { "Brew" } }
enum Arch { case universal }
typealias NSImage = Int
struct SUAppcastItem { let displayVersionString = "2", versionString = "2" }
struct UserDefaults {
    static let standard = Self()
    func object(forKey key: String) -> Any? { false }
}
@MainActor class UpdaterFixture: ObservableObject {
    var updatesBySource: [UpdateSource: [UpdateableApp]] = [:]
    var hiddenUpdates: [UpdateableApp] = []
    var scanningSources: Set<UpdateSource> = []
    var ignoredApps: [String: [String: String?]] = [:]
    var observeOtherSource: ((Int, Int, Double) -> Void)?
    var failStore = false
    var pauseStore = false
    var storeGate: CheckedContinuation<Void, Never>?
    var pauseRefresh = false
    var refreshGate: CheckedContinuation<Void, Never>?
    var isScanning = false
    var currentScanTask: Task<Void, Never>?
    var hiddenApps: [String: UpdateSource] = [:]
    let showAutoUpdatesInHomebrew = true
    var includeSparklePreReleases = false
    var checkAppStore = false, checkSparkle = false, checkHomebrew = true, debugLogging = false
    var lastScanDate: Date?
    var refreshed = 0
    func refreshApps(updatedApp: AppInfo) async {
        refreshed += 1
        if pauseRefresh { await withCheckedContinuation { refreshGate = $0 } }
    }
}
enum Pearcleaner { static func flushBundleCaches(for apps: [AppInfo]) { fatalError("Unexpected disk reload") } }
struct FolderSettingsManager { static let shared = Self(); let folderPaths = [String]() }
func loadAppsAsync(folderPaths: [String], useStreaming: Bool) async { fatalError("Unexpected disk reload") }

@MainActor enum VersionProbe {
    static var paused = false
    static var gate: CheckedContinuation<Void, Never>?
    static var checked: [HomebrewPackageID] = []
    static var version = "2"
    static var apiBuild: String?
    static func result() async -> String {
        let answer = version
        if paused { await withCheckedContinuation { gate = $0 } }
        return answer
    }
    static func resume() {
        paused = false
        gate!.resume()
        gate = nil
    }
}
final class AppState {
    static let shared = AppState()
    var sortedApps: [AppInfo] = []
}
@MainActor final class GlobalConsoleManager {
    static let shared = GlobalConsoleManager()
    var log = ""
    func appendOutput(_ output: String, source: String) { log += output }
}
@MainActor enum AppStoreUpdateChecker {
    static var offers: [UpdateableApp]?
    static var pause = false
    static var gate: CheckedContinuation<Void, Never>?
    static var current = Set<URL>()
    static var checks = 0
    static func checkForUpdates(apps: [AppInfo], onCurrent: (@Sendable (URL) -> Void)? = nil) async -> [UpdateableApp] {
        checks += 1
        for app in apps where current.contains(app.path) { onCurrent?(app.path) }
        if pause { await withCheckedContinuation { gate = $0 } }
        return offers!
    }
}
@MainActor enum SparkleUpdateChecker {
    static var checks = 0
    static var duringCheck: (() -> Void)?
    static var pause = false
    static var gate: CheckedContinuation<[UpdateableApp], Never>?
    static var current = Set<URL>()
    static var offers: [UpdateableApp]?
    static func checkForUpdates(apps: [AppInfo], includePreReleases: Bool, onCurrent: (@Sendable (URL) -> Void)? = nil) async -> [UpdateableApp] {
        for app in apps where current.contains(app.path) { onCurrent?(app.path) }
        checks += 1
        if pause { return await withCheckedContinuation { gate = $0 } }
        await Task.yield()
        duringCheck?()
        return offers ?? [offer(apps[0])]
    }
    static func offer(_ app: AppInfo, source: UpdateSource = .sparkle) -> UpdateableApp {
        UpdateableApp(appInfo: app, availableVersion: "2", availableBuildNumber: nil, source: source,
                      adamID: source == .appStore ? 1 : nil, appStoreURL: nil, releaseTitle: nil, releaseDescription: nil,
                      releaseNotesLink: nil, releaseDate: nil, isPreRelease: false, isIOSApp: false,
                      foundInRegion: nil, appcastItem: nil)
    }
}
struct UpdaterDebugLogger {
    static let shared = Self()
    func log(_ page: CurrentPage, _ message: String) {}
    func generateDebugReport() -> String { "" }
}
struct KeychainPasswordManager {
    static let shared = Self()
    func invalidateCache() { fatalError() }
}
extension HomebrewController {
    func loadMinimalPackageMetadata(cask: Bool) async throws -> [(String, String?, String?, String?, String?)] {
        if cask && home.hasSuffix("/browse") { return [("sample", "Catalog", nil, "99.0", nil)] }
        try Data().write(to: URL(fileURLWithPath: cask ? "metadata-cask" : "metadata-formula"))
        return []
    }

    func getOutdatedPackagesHybrid(formulae: [InstalledPackage], casks: [InstalledPackage], onCurrent: ((HomebrewPackageID) -> Void)? = nil) async -> [HomebrewOutdatedPackage] {
        await MainActor.run { VersionProbe.checked += (formulae + casks).map(\.id) }
        let version = await VersionProbe.result()
        if let build = await VersionProbe.apiBuild, let id = casks.first?.id {
            return await compareCore(casks, latestVersions: [id: (version, build)], onCurrent: onCurrent).outdated
        }
        if version.isEmpty { return [] } // Unavailable lookup
        if version == "current" {
            casks.forEach { onCurrent?($0.id) }
            return []
        }
        return (formulae + casks).map { HomebrewOutdatedPackage(id: $0.id, installedVersion: "1", availableVersion: version) }
    }
}

@main @MainActor
struct HomebrewPinTests {
    static let files = FileManager.default
    static let formula = HomebrewPackageID(name: "sample", isCask: false)
    static let cask = HomebrewPackageID(name: "vendor/apps/sample", isCask: true)
    static let caskPin = "var/homebrew/pinned_casks/sample"
    static let formulaPin = "var/homebrew/pinned/sample"

    static func commands() -> String {
        (try? String(contentsOfFile: "commands")) ?? ""
    }

    // Both the login shell and brew point back to this fixture, with no system tools on PATH.
    static func child(_ args: [String]) throws {
        if args == ["-ilc", "/usr/bin/env"] {
            if files.fileExists(atPath: "gate-shell") {
                try files.moveItem(atPath: "gate-shell", toPath: "gate-shell-active")
                while files.fileExists(atPath: "gate-shell-active") { usleep(5_000) }
            }
            return
        }
        let line = args.joined(separator: " ") + "\n"
        try (commands() + line).write(toFile: "commands", atomically: true, encoding: .utf8)
        let isCask = args.contains("--cask")
        let marker = isCask ? caskPin : formulaPin
        // Hold only the first invocation. A duplicate reaches this executable
        // and records its arguments while the original child is still running.
        let gate = "gate-\(args[0])"
        if (isCask || files.fileExists(atPath: "gate-formula")) && files.fileExists(atPath: gate) {
            try files.moveItem(atPath: gate, toPath: gate + "-active")
            while files.fileExists(atPath: gate + "-active") { usleep(5_000) }
        }
        if files.fileExists(atPath: "noop-\(args[0])") { return }
        if args.contains("--zap"), files.fileExists(atPath: marker) {
            // The native command can drop the pin *before* the failing removal.
            try files.removeItem(atPath: marker)
            exit(23)
        }
        if files.fileExists(atPath: "reject-\(args[0])") { exit(23) }
        if (args.first == "upgrade" && files.fileExists(atPath: isCask ? "hold-cask" : "hold-formula")) ||
            args == ["-v"] || (args.first == "update" && files.fileExists(atPath: "hold-update")) {
            sleep(5)
            exit(26)
        }
        if args.first == "uninstall", files.fileExists(atPath: "error-uninstall") {
            FileHandle.standardError.write(Data("Error: removal failed\n".utf8))
            return
        }
        if args.first == "uninstall", let message = try? Data(contentsOf: URL(fileURLWithPath: "uninstall-stderr")) {
            FileHandle.standardError.write(message)
        }
        if files.fileExists(atPath: "warn-\(args[0])") {
            FileHandle.standardError.write(Data("Warning: Error reporting is disabled\n".utf8))
        }
        switch args.first {
        case "update": return
        case "pin":
            try files.createSymbolicLink(atPath: marker, withDestinationPath: isCask
                ? "../../../Caskroom/sample/1,42" : "../../../Cellar/sample/1")
        case "unpin":
            guard files.fileExists(atPath: marker) else { exit(23) }
            try files.removeItem(atPath: marker)
        case "upgrade", "uninstall":
            // Ignoring dependencies does not override a Homebrew pin.
            if files.fileExists(atPath: marker) { exit(23) }
        default: exit(24)
        }
        if files.fileExists(atPath: "interrupt-\(args[0])") { exit(25) }
        if args.first == "uninstall" {
            let replace = files.fileExists(atPath: "replace-rack")
            if replace || files.fileExists(atPath: "remove-rack") {
                let rack = isCask ? "Caskroom/sample" : "Cellar/sample"
                try files.moveItem(atPath: rack, toPath: "retired")
                if replace { try files.copyItem(atPath: "retired", toPath: rack) }
            }
        }
    }

    static func sampleApp(cask: String?, name: String = "sample", auto: Bool? = nil, wrapped: Bool = false, id: UUID = UUID(),
                          store: Bool = false, build: String? = nil, version: String = "1", identifier: String? = nil,
                          displayName: String = "Sample") -> AppInfo {
        let path = URL(fileURLWithPath: home + "/\(name).app", isDirectory: true)
        let bundleID = identifier ?? "invalid.example.\(name)"
        if !home.hasSuffix("/files") || name == "sample" {
            let plist = path.appendingPathComponent("Contents/Info.plist")
            try! files.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": bundleID, "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version,
                        "CFBundleVersion": build ?? "1", "SUFeedURL": "https://example.invalid/feed"]
            try! PropertyListEncoder().encode(info).write(to: plist)
        }
        return AppInfo(
            id: id, path: path, bundleIdentifier: bundleID,
            appName: displayName, appVersion: version, appBuildNumber: build, appIcon: nil, webApp: false, wrapped: wrapped,
            system: false, arch: .universal, cask: cask, steam: false, hasSparkle: !store, isAppStore: store,
            adamID: nil, autoUpdates: auto, bundleSize: 0, lipoSavings: nil, fileSize: [:], fileIcon: [:],
            creationDate: nil, contentChangeDate: nil, lastUsedDate: nil, dateAdded: nil, entitlements: nil, teamIdentifier: nil
        )
    }

    static func waitForCommand(_ expected: String) async throws {
        for _ in 0..<400 {
            if commands() == expected { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        fatalError("Expected \(expected.debugDescription), got \(commands().debugDescription)")
    }

    static func checkQueue(_ first: UpdateableApp, _ offer: UpdateableApp, expect: (Bool, String) -> Void) async throws {
        let updater = UpdateManager()
        let log = GlobalConsoleManager.shared
        let brew = HomebrewController.shared
        let other = SparkleUpdateChecker.offer(sampleApp(cask: nil))
        try Data().write(to: URL(fileURLWithPath: "hold-cask"))
        try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
        updater.updatesBySource[.homebrew] = [offer]
        let solo = Task { await updater.updateApp(offer) }
        try await waitForCommand("upgrade --cask vendor/apps/sample\n")
        log.log = ""
        await updater.updateSelectedApps()
        expect(updater.totalUpdateCount == 0 && updater.toolbarDisabled() && log.log.isEmpty,
               "busyOnly disables Update All without an empty batch")
        try files.removeItem(atPath: formulaPin)
        updater.updatesBySource[.homebrew]?.append(first)
        log.log = ""
        await updater.updateSelectedApps()
        expect(updater.toolbarDisabled() && log.log.isEmpty && commands() == "upgrade --cask vendor/apps/sample\n",
               "busyPeer skips the whole occupied source \(commands().debugDescription)")
        updater.updatesBySource[.homebrew]?.removeAll { $0.id == first.id }
        brew.cancelOperation()
        await solo.value
        expect(updater.totalUpdateCount == 1 && !updater.toolbarDisabled() && !updater.detailDisabled(offer),
               "Stop releases a single reservation")
        for path in ["commands", "hold-cask"] { try files.removeItem(atPath: path) }

        let firstCommand = "upgrade --formula sample\n"
        try Data().write(to: URL(fileURLWithPath: "hold-formula"))
        updater.updatesBySource[.homebrew] = [first, offer]
        let single = Task { await updater.updateApp(first) }
        try await waitForCommand(firstCommand)
        let active = updater.updatesBySource[.homebrew]!.first!
        expect(updater.detailDisabled(offer) && updater.toolbarDisabled() && updater.totalUpdateCount == 0,
               "single reserves Homebrew including its idle peer")
        await updater.updateApp(offer)
        expect(commands() == firstCommand, "single blocks another Homebrew detail action")
        updater.updatesBySource[.homebrew] = [active, offer]
        updater.updatesBySource[.sparkle] = [other]
        expect(!updater.detailDisabled(other) && !updater.toolbarDisabled() && updater.totalUpdateCount == 1,
               "other source remains available")
        var observed: (Int, Int, Double)?
        updater.observeOtherSource = { observed = ($0, $1, $2) }
        await updater.updateSelectedApps()
        expect(observed?.0 == 1 && observed?.1 == 0 && observed?.2 == 0 && commands() == firstCommand,
               "mixed batch counts only its own work \(String(describing: observed)) \(commands().debugDescription)")
        updater.updatesBySource[.homebrew] = [active, offer]
        await updater.updateAll(source: .homebrew)
        expect(commands() == firstCommand, "source queue respects single ownership")
        brew.cancelOperation()
        await single.value
        try files.removeItem(atPath: "commands")

        updater.updatesBySource = [.homebrew: [first, offer]]
        let batch = Task { await updater.updateSelectedApps() }
        try await waitForCommand(firstCommand)
        expect(updater.detailDisabled(offer) && updater.toolbarDisabled() && updater.totalAppsToUpdate == 2 &&
               updater.completedAppsCount == 0 && updater.updateAllProgress == 0, "overlapDetail disables the queued row")
        await updater.updateApp(offer)
        brew.cancelOperation()
        await batch.value
        expect(commands() == firstCommand && !updater.detailDisabled(offer) && updater.totalUpdateCount == 2,
               "Stop releases the batch without launching the peer")
        for path in ["commands", "hold-formula"] { try files.removeItem(atPath: path) }
    }

    static func checkRefreshAndRetry(expect: (Bool, String) -> Void) async throws {
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        let brew = HomebrewController.shared
        for stage in ["update", "version"] {
            if stage == "update" { try Data().write(to: URL(fileURLWithPath: "hold-update")) }
            let refresh = Task { await manager.loadAvailablePackages(appState: .shared, forceRefresh: true) }
            let expected = stage == "update" ? "update -v\n" : "update -v\n-v\n"
            try await waitForCommand(expected)
            brew.cancelOperation()
            let message = await refresh.value
            expect(message == nil && manager.brewVersion == "5.1.12" && manager.pinSupport == .typed &&
                   !manager.isLoadingAvailablePackages && commands() == expected && !files.fileExists(atPath: "metadata-cask") &&
                   !files.fileExists(atPath: "metadata-formula"), "Stop during \(stage) preserves capability and stops refresh")
            if stage == "update" { try files.removeItem(atPath: "hold-update") }
            try files.removeItem(atPath: "commands")
        }
        for id in [formula, cask] {
            let pin = id.isCask ? caskPin : formulaPin
            if !id.isCask { try files.createSymbolicLink(atPath: pin, withDestinationPath: "../../../Cellar/sample/1") }
            let item = "\(id.kindFlag) \(id.fullName)"
            let retry = (id.isCask ? "" : "unpin \(item)\n") + "uninstall \(item) --ignore-dependencies\n"
            for marker in ["error-uninstall", "warn-uninstall"] {
                try Data().write(to: URL(fileURLWithPath: marker))
                if marker == "warn-uninstall" { try Data().write(to: URL(fileURLWithPath: "remove-rack")) }
                var failed = false
                do { try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed) }
                catch HomebrewError.commandFailed { failed = true }
                let realError = marker == "error-uninstall"
                expect(failed == realError && brew.isPinned(id) == (realError && !id.isCask) &&
                       commands() == retry + (realError && !id.isCask ? "pin \(item)\n" : ""), "\(marker) \(commands().debugDescription)")
                if !realError {
                    precondition(brew.installationIsAbsent(id))
                    try files.moveItem(atPath: "retired", toPath: id.isCask ? "Caskroom/sample" : "Cellar/sample")
                    try files.removeItem(atPath: "remove-rack")
                }
                for path in [marker, "commands"] { try files.removeItem(atPath: path) }
            }
            if brew.isPinned(id) { try files.removeItem(atPath: pin) }
        }
    }

    static func hold(_ name: String) throws {
        try Data().write(to: URL(fileURLWithPath: "gate-" + name))
    }

    static func waitForChild(_ name: String) async throws {
        for _ in 0..<400 {
            if files.fileExists(atPath: "gate-\(name)-active") { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        fatalError("Missing child \(name): \(commands())")
    }

    static func checkCrossPage(_ app: AppInfo, _ offer: UpdateableApp, expect: (Bool, String) -> Void) async throws {
        let updater = UpdateManager()
        updater.observePins()
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        let brew = HomebrewController.shared
        let upgrade = "upgrade --cask vendor/apps/sample\n"
        let prefix = "unpin --cask vendor/apps/sample\n" + upgrade
        func rescan() async {
            let apps = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: false)
            await updater.publish(.homebrew, apps)
        }

        let stale = SparkleUpdateChecker.offer(sampleApp(cask: nil))
        let store = SparkleUpdateChecker.offer(app, source: .appStore)
        let current = SparkleUpdateChecker.offer(app, source: .current)
        let independent = sampleApp(cask: nil, name: "other")
        var launches = 0
        updater.observeOtherSource = { _, _, _ in launches += 1 }
        AppState.shared.sortedApps = [app, independent]
        defer { AppState.shared.sortedApps = [] }
        func checkOtherSources(_ phase: String) async {
            let before = launches
            for row in [stale, store, current] { await updater.publish(row.source, [row]) }
            expect([stale, store, current].allSatisfy { updater.updatesBySource[$0.source]?.isEmpty == true } &&
                   updater.detailDisabled(stale) && updater.detailDisabled(store) && updater.toolbarDisabled() &&
                   updater.totalUpdateCount == 0, "no dual-source offers or Current during \(phase)")
            // Replay a stale selection and a queued action even if the view removed them.
            var retry = stale
            retry.status = .failed("transient")
            updater.updatesBySource[.sparkle] = [retry]
            updater.updatesBySource[.appStore] = [store]
            expect(updater.totalUpdateCount == 0, "cached retry excluded during \(phase)")
            await updater.updateApp(retry)
            await updater.updateApp(stale)
            await updater.updateApp(store)
            await updater.updateAll(source: .sparkle)
            await updater.updateSelectedApps()
            let rechecked = await updater.recheckUpdate(for: stale)
            expect(launches == before && rechecked == nil, "no alternate installer or recheck during \(phase)")
        }

        try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
        try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "../../../Caskroom/sample/1,42")
        await manager.refreshSpecificPackages([formula, cask])
        updater.updatesBySource = [.sparkle: [stale], .current: [current]]
        try hold("upgrade")
        try hold("pin")
        var updaterNotified = false
        let appObservation = updater.objectWillChange.sink { updaterNotified = true }
        defer { appObservation.cancel() }
        precondition(manager.upgrades.begin([cask], outdated: manager.outdatedPackagesMap) == [cask])
        expect(updaterNotified, "Brew reservation notifies the Updater before a command starts")
        let installed = Task {
            defer { manager.upgrades.finish(cask) }
            try await manager.upgradePackage(cask, temporarilyUnpin: true)
        }
        try await waitForChild("upgrade")
        precondition(commands() == prefix && !brew.isPinned(cask) && brew.isPinned(formula))
        expect(updater.updatesBySource[.sparkle]?.isEmpty == true && updater.updatesBySource[.current]?.isEmpty == true,
               "temporary unpin retires cached rows after adoption")
        await rescan()
        expect(updater.toolbarDisabled() && updater.detailDisabled(offer) && updater.totalUpdateCount == 0,
               "Brew reservation survives a scan during temporary unpin")
        await updater.updateSelectedApps()
        expect(commands() == prefix, "Brew to Updater \(commands().debugDescription)")
        await checkOtherSources("upgrade")
        AppState.shared.sortedApps = [] // loadAppsAsync clears its index until the scan completes.
        await checkOtherSources("library reload")
        AppState.shared.sortedApps = [app, independent]
        let other = SparkleUpdateChecker.offer(independent)
        await updater.publish(.sparkle, [stale, other])
        expect(!updater.detailDisabled(other) && updater.totalUpdateCount == 1, "independent update remains actionable")
        let before = launches
        await updater.updateSelectedApps()
        expect(launches == before + 1, "only the independent installer starts")
        updater.updatesBySource = [:]
        brew.cancelOperation()
        try await waitForChild("pin")
        try files.removeItem(atPath: "gate-upgrade-active")
        await rescan()
        await updater.updateAll(source: .homebrew)
        expect(commands() == prefix + "pin --cask vendor/apps/sample\n" && updater.toolbarDisabled(),
               "Stop holds reservation through pin restore \(commands().debugDescription)")
        await checkOtherSources("Stop restoration")
        try files.removeItem(atPath: "gate-pin-active")
        do { try await installed.value; preconditionFailure("Cancelled upgrade reported success") }
        catch is CancellationError {}
        expect(brew.isPinned(cask) && brew.isPinned(formula) && !manager.upgrades.isBusy(cask) &&
               updater.totalUpdateCount == 0 && manager.outdatedPackagesMap[cask] != nil, "Stop restores and releases")

        expect(updater.detailDisabled(stale), "restored disk pin blocks a stale detail action")
        try files.removeItem(atPath: "commands")
        try files.removeItem(atPath: caskPin)
        // The pin disappeared outside Browse after confirmation, before the command started.
        try await manager.upgradePackage(cask, temporarilyUnpin: true)
        expect(commands() == upgrade && !brew.isPinned(cask) && manager.installedPackage(for: cask)?.isPinned == false &&
               brew.isPinned(formula), "external unpin stays unpinned \(commands().debugDescription)")
        try files.removeItem(atPath: "commands")
        await updater.publish(.sparkle, [stale])
        expect(!updater.detailDisabled(stale) && updater.totalUpdateCount == 1, "unpinned app can return")
        updater.updatesBySource = [:]
        await manager.refreshSpecificPackages([cask])
        await rescan()
        try hold("upgrade")
        let active = updater.updatesBySource[.homebrew]!.first!
        var brewNotified = false
        let brewObservation = manager.objectWillChange.sink { brewNotified = true }
        defer { brewObservation.cancel() }
        let single = Task { await updater.updateApp(active) }
        try await waitForChild("upgrade")
        expect(brewNotified && manager.upgrades.inProgress.contains(cask), "Updater reservation notifies Brew rows")
        await manager.refreshSpecificPackages([cask])
        expect(manager.upgrades.isBusy(cask) && !manager.canUpgradeInBatch(cask) &&
               !manager.upgrades.isBusy(formula), "Updater disables both Brew lists after refresh, only for its target")
        let duplicate = manager.startBatchUpgrade([formula, cask])
        _ = await duplicate?.value
        expect(duplicate == nil && commands() == upgrade, "Updater to Brew \(commands().debugDescription)")
        brew.cancelOperation()
        await single.value
        try files.removeItem(atPath: "gate-upgrade-active")
        expect(manager.canUpgradeInBatch(cask) && updater.totalUpdateCount == 1 && !updater.detailDisabled(active),
               "Updater Stop releases both pages")

        try files.removeItem(atPath: "commands")
        try Data().write(to: URL(fileURLWithPath: "reject-upgrade"))
        await updater.updateSelectedApps()
        try files.removeItem(atPath: "reject-upgrade")
        expect(commands() == upgrade && manager.canUpgradeInBatch(cask) && updater.totalUpdateCount == 1 &&
               manager.outdatedPackagesMap[cask] != nil, "failed batch leaves both pages retryable")
        manager.hasLoadedInstalledPackages = true
        await updater.updateSelectedApps()
        expect(commands() == upgrade + upgrade && updater.totalUpdateCount == 0 &&
               manager.outdatedPackagesMap[cask] == nil && !manager.upgrades.isBusy(cask),
               "successful Updater retry retires Brew offer")
        expect(!manager.hasLoadedInstalledPackages, "Browse will reload installed versions after an Updater success")
        await manager.refreshSpecificPackages([cask])
        await rescan()
        let retry = manager.startBatchUpgrade([cask])!
        let message = await retry.value
        expect(message == nil && updater.totalUpdateCount == 0 && !manager.upgrades.isBusy(cask) &&
               brew.isPinned(formula) && commands() == upgrade + upgrade + upgrade,
               "successful Brew retry retires Updater offer")
        for path in [formulaPin, "commands"] { try files.removeItem(atPath: path) }
    }

    static func checkMixedBatch(_ offer: UpdateableApp, expect: (Bool, String) -> Void) async throws {
        let manager = HomebrewManager()
        let store = SparkleUpdateChecker.offer(sampleApp(cask: nil, name: "other"), source: .appStore)
        for outcome in ["success", "failure", "Stop"] {
            let updater = UpdateManager()
            await manager.refreshSpecificPackages([cask])
            updater.updatesBySource = [.homebrew: [offer], .appStore: [store]]
            updater.pauseStore = true
            updater.pauseRefresh = outcome == "success"
            if outcome == "failure" { try Data().write(to: URL(fileURLWithPath: "reject-upgrade")) }
            try hold("upgrade")
            let batch = Task { await updater.updateSelectedApps() }
            try await waitForChild("upgrade")
            precondition(manager.upgrades.isBusy(cask) && updater.updatesBySource[.homebrew]?.first?.status == .downloading)
            if outcome == "Stop" { HomebrewController.shared.cancelOperation() }
            try files.removeItem(atPath: "gate-upgrade-active")
            if updater.pauseRefresh {
                for _ in 0..<400 {
                    if updater.refreshGate != nil { break }
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                precondition(updater.refreshGate != nil)
                expect(manager.upgrades.isBusy(cask) && manager.prepareUninstall(cask) == nil,
                       "Brew remains reserved until the app refresh finishes")
                updater.pauseRefresh = false // Only hold the Brew refresh, not the following Store completion.
                updater.refreshGate?.resume()
            }
            for _ in 0..<400 {
                if updater.storeGate != nil && !manager.upgrades.isBusy(cask) { break }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            let status = updater.updatesBySource[.homebrew]?.first?.status
            switch outcome {
            case "success": precondition(status == nil)
            case "Stop": precondition(status == .idle)
            default: guard case .failed? = status else { fatalError("Missing failed offer") }
            }
            precondition(updater.storeGate != nil && updater.isUpdatingAll && updater.totalAppsToUpdate == 2)
            expect(!manager.upgrades.isBusy(cask) && manager.prepareUninstall(cask) != nil &&
                   (status == nil || !updater.detailDisabled(offer)),
                   "Brew releases before Store finishes after \(outcome)")
            let reclaimed = manager.upgrades.startCommand(cask, upgrading: false)
            updater.storeGate?.resume()
            await batch.value
            expect(reclaimed && manager.upgrades.isBusy(cask), "Store completion preserves a later claim after \(outcome)")
            if reclaimed { manager.upgrades.endCommand(cask) }
            expect(!manager.upgrades.isBusy(cask) && !updater.isUpdatingAll &&
                   commands() == "upgrade --cask vendor/apps/sample\n", "mixed batch settles after \(outcome)")
            if outcome == "failure" { try files.removeItem(atPath: "reject-upgrade") }
            try files.removeItem(atPath: "commands")
        }
    }

    static func checkRemovedQueueEntry(expect: (Bool, String) -> Void) async throws {
        let manager = HomebrewManager()
        defer { AppState.shared.sortedApps = [] }
        for route in ["source", "selected", "Stop", "pair refresh"] {
            let names = route == "pair refresh" ? ["alpha", "gamma"] : ["alpha", "beta", "gamma"]
            let ids = names.map { HomebrewPackageID(name: $0, isCask: true) }
            let apps = names.map { sampleApp(cask: $0, name: $0) }
            for name in names {
                let folder = "Caskroom/\(name)/.metadata/1/123/Casks"
                try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try Data().write(to: URL(fileURLWithPath: "\(folder)/\(name).rb"))
                try writeReceipt("Caskroom/\(name)/.metadata", tap: "homebrew/cask")
            }
            await manager.refreshSpecificPackages(ids)
            let offers = await HomebrewUpdateChecker.checkForUpdates(apps: apps, includeFormulae: false)
            let updater = UpdateManager()
            updater.updatesBySource[.homebrew] = ids.map { id in offers.first { $0.homebrewPackageID == id }! }
            try hold("upgrade")
            let batch = Task {
                if route == "source" { await updater.updateAll(source: .homebrew) }
                else { await updater.updateSelectedApps() }
            }
            try await waitForChild("upgrade")
            precondition(ids.allSatisfy(manager.upgrades.isBusy))
            if route == "pair refresh" {
                AppState.shared.sortedApps = apps
                await updater.scanForUpdates()
                expect(updater.totalAppsToUpdate == 2 && updater.completedAppsCount == 0 &&
                       updater.updatesBySource[.homebrew]?.map(\.status) == [.downloading, .idle],
                       "full refresh preserves both running and queued Casks at 0/2")
            } else {
                try files.removeItem(atPath: "Caskroom/beta")
                await manager.refreshSpecificPackages(ids)
                precondition(manager.installedPackage(for: ids[1]) == nil)
            }
            if route == "Stop" { HomebrewController.shared.cancelOperation() }
            if route != "Stop" { try hold("upgrade") }
            try files.removeItem(atPath: "gate-upgrade-active")
            if route != "Stop" {
                try await waitForChild("upgrade")
                expect(ids.filter(manager.upgrades.isBusy) == [ids.last!], "only gamma remains reserved in \(route)")
                if route == "pair refresh" {
                    expect(updater.completedAppsCount == 1 && updater.updateAllProgress == 0.5, "gamma runs at 1/2")
                }
                try files.removeItem(atPath: "gate-upgrade-active")
            }
            await batch.value
            let expected = "upgrade --cask alpha\n" + (route == "Stop" ? "" : "upgrade --cask gamma\n")
            expect(commands() == expected && !ids.contains(where: manager.upgrades.isBusy) &&
                   updater.totalUpdateCount == (route == "Stop" ? 2 : 0), "Cask queue \(route) \(commands().debugDescription)")
            for path in ["Caskroom/alpha", "Caskroom/gamma", "commands"] { try files.removeItem(atPath: path) }
        }
    }

    static func checkLaunchBoundary(_ offer: UpdateableApp, expect: (Bool, String) -> Void) async throws {
        let brew = HomebrewController.shared
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        func pin() throws {
            try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "../../../Caskroom/sample/1,42")
        }
        for route in ["Browse", "batch", "Updater", "selected", "zap", "external unpin", "formula"] {
            GlobalConsoleManager.shared.log = ""
            if route == "external unpin" { try pin() }
            await manager.refreshSpecificPackages([cask, formula])
            let updater = UpdateManager()
            updater.updatesBySource[.homebrew] = [offer]
            try hold("shell")
            let task = Task {
                switch route {
                case "Browse": try? await manager.upgradePackage(cask)
                case "batch": _ = await manager.startBatchUpgrade([cask])!.value
                case "Updater": await updater.updateApp(offer)
                case "selected": await updater.updateSelectedApps()
                case "zap": try? await NativeRemoval().zap(cask)
                case "external unpin": try? await manager.upgradePackage(cask, temporarilyUnpin: true)
                default: _ = try? await brew.runUninstallCommand(["uninstall", "--formula", "--force", "sample"], package: "sample")
                }
            }
            try await waitForChild("shell")
            precondition(commands().isEmpty)
            if route == "external unpin" { try files.removeItem(atPath: caskPin) } else { try pin() }
            try files.removeItem(atPath: "gate-shell-active")
            await task.value
            let expected = route == "formula" ? "uninstall --formula --force sample\n" : ""
            expect(commands() == expected && brew.isPinned(cask) == (route != "external unpin") &&
                   !manager.upgrades.isBusy(cask) && !brew.isOperationRunning,
                   "login shell \(route) \(commands().debugDescription)")
            if route == "selected" {
                expect(!GlobalConsoleManager.shared.log.contains("Failed to update") && updater.totalUpdateCount == 0,
                       "pin before launch skips the update")
            }
            for path in [caskPin, "commands"] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
        }
        let updater = UpdateManager()
        updater.updatesBySource[.homebrew] = [offer]
        GlobalConsoleManager.shared.log = ""
        try hold("upgrade")
        let batch = Task { await updater.updateSelectedApps() }
        try await waitForChild("upgrade")
        try pin()
        try files.removeItem(atPath: "gate-upgrade-active")
        await batch.value
        expect(commands() == "upgrade --cask vendor/apps/sample\n" && GlobalConsoleManager.shared.log.contains("Failed to update") &&
               updater.updatesBySource[.homebrew]?.isEmpty == true && updater.totalUpdateCount == 0,
               "pin after launch preserves the error without a retry offer")
        for path in [caskPin, "commands"] { try files.removeItem(atPath: path) }
    }

    static func checkScanOverlap(_ app: AppInfo, expect: (Bool, String) -> Void) async throws {
        let manager = HomebrewManager()
        await manager.refreshSpecificPackages([cask])
        let updater = UpdateManager()
        updater.observePins()
        AppState.shared.sortedApps = [app]
        defer { AppState.shared.sortedApps = []; VersionProbe.version = "2" }

        func startScan(_ sources: Set<UpdateSource>?) async throws -> Task<Void, Never> {
            VersionProbe.paused = true
            let scan = Task { await updater.scanForUpdates(sources: sources) }
            for _ in 0..<400 {
                if VersionProbe.gate != nil { return scan }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            fatalError("Expected a suspended version check")
        }
        let old = try await startScan(nil)
        try await manager.upgradePackage(cask)
        VersionProbe.resume()
        await old.value
        await updater.updateSelectedApps()
        expect(commands() == "upgrade --cask vendor/apps/sample\n" && updater.totalUpdateCount == 0,
               "late scan cannot dispatch a completed Browse update twice: \(commands().debugDescription)")
        try files.removeItem(atPath: "commands")

        VersionProbe.version = "3"
        for lateFailure in [false, true] {
            await updater.scanForUpdates()
            let offer = updater.updatesBySource[.homebrew]!.first!
            expect(offer.availableVersion == "3" && offer.status == .idle, "fresh scan finds a later release")
            try hold("upgrade")
            try Data().write(to: URL(fileURLWithPath: "reject-upgrade"))
            let batch = Task { await updater.updateSelectedApps() }
            try await waitForChild("upgrade")
            let scan = try await startScan(lateFailure ? [.homebrew] : nil)
            func running() -> Bool {
                let row = updater.updatesBySource[.homebrew]?.first
                return row?.id == offer.id && row?.status == .downloading && updater.updateAllProgress == 0
            }
            expect(running(), "scan keeps active progress while the checker waits")
            if lateFailure {
                VersionProbe.resume()
                await scan.value
                expect(running(), "scan keeps the active row after its result arrives")
            }
            try files.removeItem(atPath: "gate-upgrade-active")
            await batch.value
            if !lateFailure { VersionProbe.resume(); await scan.value }
            let rows = updater.updatesBySource[.homebrew] ?? []
            let failed = rows.filter { if case .failed = $0.status { return true }; return false }
            expect(rows.count == 1 && failed.first?.id == offer.id && updater.totalUpdateCount == 1,
                   "failure survives overlapping scan, failure last: \(lateFailure)")
            for path in ["commands", "reject-upgrade"] { try files.removeItem(atPath: path) }
        }
    }

    static func pinSample() throws {
        try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "../../../Caskroom/sample/1,42")
    }

    static func checkMetadataSwap(_ offer: UpdateableApp, _ peer: UpdateableApp, expect: (Bool, String) -> Void) async throws {
        let root = "Caskroom/sample"
        let upgrade = "upgrade --cask vendor/apps/sample\n"
        for route in ["pinned", "Updater", "Browse", "replacement", "removed", "Updater removal", "Browse removal"] {
            let pinned = ["pinned", "replacement", "removed"].contains(route)
            if pinned { try pinSample() }
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            let updater = UpdateManager()
            updater.observePins()
            updater.updatesBySource = [.homebrew: [offer, peer]]
            await manager.refreshSpecificPackages([cask, formula])
            try hold("upgrade")
            let task = Task<String?, Never> {
                if route.hasPrefix("Updater") { await updater.updateSelectedApps(); return nil }
                if route.hasPrefix("Browse") { return await manager.startBatchUpgrade([cask, formula])!.value }
                do { try await manager.upgradePackage(cask, temporarilyUnpin: true); return nil }
                catch { return error.localizedDescription }
            }
            try await waitForChild("upgrade")
            let path = route.hasSuffix("removal") || (pinned && route != "pinned") ? root : root + "/.metadata/1,42"
            try files.moveItem(atPath: path, toPath: "held")
            if route == "replacement" { try files.copyItem(atPath: "held", toPath: path) }
            await manager.refreshSpecificPackages([cask])
            let nextVersion = root + "/.metadata/2,42"
            if path != root { try files.moveItem(atPath: "held", toPath: nextVersion) }
            try files.removeItem(atPath: "gate-upgrade-active")
            let message = await task.value
            if path == root {
                if pinned {
                    expect(message?.contains("Pin version") == true && !commands().contains("\npin ") &&
                           !HomebrewController.shared.isPinned(cask), "B1 unsafe restoration warns for \(route)")
                } else {
                    expect(commands() == upgrade + "upgrade --formula sample\n" &&
                           (route != "Updater removal" || updater.totalUpdateCount == 0), "B1 continue after \(route)")
                }
                if route == "replacement" { try files.removeItem(atPath: path) }
                try files.moveItem(atPath: "held", toPath: path)
            } else if pinned {
                expect(message == nil && HomebrewController.shared.isPinned(cask) &&
                       commands() == "unpin --cask vendor/apps/sample\n" + upgrade + "pin --cask vendor/apps/sample\n",
                       "B1 metadata gap keeps pin responsibility \(commands().debugDescription)")
            } else {
                expect(message == nil && commands() == upgrade + "upgrade --formula sample\n" &&
                       (route != "Updater" || updater.totalUpdateCount == 0), "B1 metadata gap \(route) \(commands().debugDescription)")
            }
            if path != root { try files.moveItem(atPath: nextVersion, toPath: path) }
            precondition(!manager.upgrades.isBusy(cask))
            for path in [caskPin, "commands"] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
        }
    }

    static func checkSharedApp(_ offer: UpdateableApp, expect: (Bool, String) -> Void) async throws {
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        await manager.refreshSpecificPackages([cask])
        let app = offer.appInfo
        let sparkle = SparkleUpdateChecker.offer(sampleApp(cask: nil))
        let store = SparkleUpdateChecker.offer(app, source: .appStore)
        let other = SparkleUpdateChecker.offer(sampleApp(cask: "other/tap/sample", name: "other"))
        AppState.shared.sortedApps = [app, other.appInfo]
        defer { AppState.shared.sortedApps = [] }
        for route in ["pin", "upgrade", "uninstall", "mixed"] {
            let updater = UpdateManager()
            updater.observePins()
            updater.lastScanDate = Date()
            updater.updatesBySource = [.homebrew: [offer], .sparkle: [sparkle, other], .appStore: [store]]
            var launches = 0
            updater.observeOtherSource = { _, _, _ in launches += 1 }
            let gate = route == "mixed" ? "upgrade" : route
            try hold(gate)
            let task = Task {
                switch route {
                case "mixed": await updater.updateSelectedApps()
                case "pin": try await manager.setPinned(true, for: cask)
                case "upgrade": try await manager.upgradePackage(cask)
                default:
                    let request = manager.prepareUninstall(cask)!
                    try Data().write(to: URL(fileURLWithPath: "remove-rack"))
                    let task = manager.startUninstall(request) { try await NativeRemoval().zap($0) } completion: { _ in }
                    await task!.value
                }
            }
            try await waitForChild(gate)
            expect(updater.detailDisabled(sparkle) && updater.detailDisabled(store) &&
                   !updater.detailDisabled(other) && updater.totalUpdateCount == 1, "B2 only another tap available during \(route)")
            await updater.updateApp(sparkle)
            await updater.updateApp(store)
            if route != "mixed" { await updater.updateSelectedApps() }
            try files.removeItem(atPath: "gate-\(gate)-active")
            try await task.value
            expect(launches == 1, "B2 independent dispatch only during \(route), launches \(launches)")
            if gate == "uninstall" {
                try files.moveItem(atPath: "retired", toPath: "Caskroom/sample")
                try files.removeItem(atPath: "remove-rack")
            }
            if gate == "upgrade" || gate == "uninstall" {
                await updater.updateApp(store)
                expect(updater.updatesBySource[.sparkle] == [other] && updater.updatesBySource[.appStore]?.isEmpty == true &&
                       updater.lastScanDate == nil && launches == 1, "B2 retire same installation after \(route)")
            }
            if gate == "upgrade" {
                var newer = SparkleUpdateChecker.offer(app)
                newer.availableVersion = "3"
                await updater.publish(.sparkle, [newer])
                expect(updater.totalUpdateCount == 1, "B2 fresh offer allowed after \(route)")
            }
            if route == "pin" { try files.removeItem(atPath: caskPin) }
            try files.removeItem(atPath: "commands")
            await manager.refreshSpecificPackages([cask])
        }
    }

    static func checkProgressiveScan(expect: (Bool, String) -> Void) async throws {
        let app = sampleApp(cask: "sample", auto: true)
        AppState.shared.sortedApps = [app]
        SparkleUpdateChecker.pause = true
        defer { AppState.shared.sortedApps = []; SparkleUpdateChecker.pause = false }
        for route in ["unpin", "failure first", "scan first"] {
            let updater = UpdateManager()
            updater.observePins()
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            if route == "unpin" { try pinSample() }
            await manager.refreshSpecificPackages([cask])
            let scan = Task { await updater.scanForUpdates(sources: [.homebrew, .sparkle]) }
            for _ in 0..<400 {
                if SparkleUpdateChecker.gate != nil && updater.updatesBySource[.homebrew] != nil { break }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            let gate = SparkleUpdateChecker.gate!
            SparkleUpdateChecker.gate = nil
            if route == "unpin" {
                try await manager.setPinned(false, for: cask)
                gate.resume(returning: [])
                await scan.value
                expect(updater.lastScanDate == nil && updater.updatesBySource[.current]?.isEmpty == true,
                       "B3 invalidation survives scan, no false Current")
                await updater.scanIfNeeded()
                expect(updater.totalUpdateCount == 1 && updater.lastScanDate != nil, "B3 revisit discovers unpinned cask")
            } else {
                let live = updater.updatesBySource[.homebrew]!.first!
                try hold("upgrade")
                try Data().write(to: URL(fileURLWithPath: "reject-upgrade"))
                let updating = Task { await updater.updateApp(live) }
                try await waitForChild("upgrade")
                if route == "failure first" {
                    try files.removeItem(atPath: "gate-upgrade-active")
                    await updating.value
                }
                gate.resume(returning: [SparkleUpdateChecker.offer(app)])
                await scan.value
                if route == "scan first" {
                    expect(updater.updatesBySource[.homebrew]?.first?.status == .downloading, "B4 live row retained")
                    try files.removeItem(atPath: "gate-upgrade-active")
                    await updating.value
                }
                let failed = updater.updatesBySource[.homebrew]?.first
                if let failed, case .failed = failed.status { expect(failed.id == live.id && !updater.detailDisabled(failed), "B4 retry \(route)") }
                else { expect(false, "B4 missing failure \(route)") }
                try files.removeItem(atPath: "reject-upgrade")
            }
            try files.removeItem(atPath: "commands")
        }
    }

    static func checkRetryBoundary(expect: (Bool, String) -> Void) async throws {
        let brew = HomebrewController.shared
        let updater = UpdateManager()
        updater.observePins()
        let sparkle = SparkleUpdateChecker.offer(sampleApp(cask: "sample"))
        for route in ["external unpin", "replaced keg"] {
            if route == "external unpin" {
                try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
            }
            try hold("shell")
            let task = Task { try await brew.uninstallPackage(formula, ignoreDependencies: true, pinSupport: .typed) }
            try await waitForChild("shell")
            if route == "external unpin" {
                try files.removeItem(atPath: formulaPin)
            } else {
                try files.moveItem(atPath: "Cellar/sample/1", toPath: "old-keg")
                try files.createDirectory(atPath: "Cellar/sample/1", withIntermediateDirectories: false)
            }
            try files.removeItem(atPath: "gate-shell-active")
            if case .success = await task.result { expect(false, "B5 unexpected formula success \(route)") }
            expect(commands().isEmpty && !brew.isPinned(formula), "B5 no dispatch after formula \(route)")
            if route == "replaced keg" {
                try files.removeItem(atPath: "Cellar/sample/1")
                try files.moveItem(atPath: "old-keg", toPath: "Cellar/sample/1")
            }
            for path in ["commands", formulaPin] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
        }
        for route in ["external unpin", "replacement", "new pin", "failure", "Stop", "restore replacement"] {
            let removeOnly = route == "replacement" || route == "new pin"
            let pauseShell = removeOnly || route == "external unpin"
            // Only a Formula dependency retry can temporarily lift a pin.
            let target = removeOnly ? cask : formula
            if !removeOnly {
                try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
                try Data().write(to: URL(fileURLWithPath: "gate-formula"))
            }
            let manager = HomebrewManager()
            await manager.refreshSpecificPackages([target])
            let request = manager.prepareUninstall(target)!
            try hold(pauseShell ? "shell" : "uninstall")
            var failure: Error?
            let retry = manager.startUninstall(request) { id in
                try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed) {
                    manager.isCurrentUninstall(request)
                }
            } completion: { outcome in
                if case .failure(let error) = outcome { failure = error }
            }
            if pauseShell {
                try await waitForChild("shell")
                if route == "replacement" { manager.removeInstalledPackage(target) }
                else if route == "new pin" { try pinSample() }
                else { try files.removeItem(atPath: formulaPin) }
                try files.removeItem(atPath: "gate-shell-active")
            } else {
                try await waitForChild("uninstall")
                expect(!brew.isPinned(target) && HomebrewOperations.shared.temporaryPins[target] != nil &&
                       !updater.detailDisabled(sparkle), "B5 protected through \(route)")
                if route == "restore replacement" { try hold("shell") }
                if route == "Stop" { brew.cancelOperation() }
                try Data().write(to: URL(fileURLWithPath: "reject-uninstall"))
                try files.removeItem(atPath: "gate-uninstall-active")
                if route == "restore replacement" {
                    try await waitForChild("shell")
                    manager.removeInstalledPackage(target)
                    try files.removeItem(atPath: "gate-shell-active")
                }
            }
            await retry!.value
            if failure == nil { expect(false, "B5 unexpected success \(route)") }
            if route == "restore replacement" {
                expect(failure?.localizedDescription.contains("Pin version") == true, "B5 restoration warning reaches the caller")
            }
            let restored = route == "failure" || route == "Stop"
            let expected = pauseShell ? "" : "unpin --formula sample\nuninstall --formula sample --ignore-dependencies\n" +
                (restored ? "pin --formula sample\n" : "")
            expect(commands() == expected && brew.isPinned(target) == (restored || route == "new pin") &&
                   HomebrewOperations.shared.temporaryPins[target] == nil, "B5 \(route) \(commands().debugDescription)")
            for path in ["commands", "reject-uninstall", caskPin, formulaPin, "gate-formula"] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
        }
    }

    static func checkUpdater() async throws {
        let app = sampleApp(cask: "sample")
        func scan() async -> [UpdateableApp] {
            await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: true)
        }
        func pinCask() throws {
            try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "../../../Caskroom/sample/1,42")
        }
        let updater = UpdateManager()
        let offers = await scan()
        precondition(Set(offers.compactMap(\.homebrewPackageID)) == [formula, cask])
        let offer = offers.first { $0.homebrewPackageID == cask }!
        try pinCask()
        let visible = await scan()
        await updater.publish(.homebrew, visible)
        guard visible.compactMap(\.homebrewPackageID) == [formula], updater.totalUpdateCount == 1 else {
            print("Pinned cask, same-name formula, badge \(updater.totalUpdateCount)")
            await updater.updateSelectedApps()
            print("Remaining statuses \(updater.updatesBySource[.homebrew]?.map(\.status) ?? [])")
            exit(1)
        }
        let current = UpdateableApp(appInfo: app, availableVersion: "1", availableBuildNumber: nil, source: .current,
                                   adamID: nil, appStoreURL: nil, releaseTitle: nil, releaseDescription: nil,
                                   releaseNotesLink: nil, releaseDate: nil, isPreRelease: false, isIOSApp: false,
                                   foundInRegion: nil, appcastItem: nil)
        await updater.publish(.current, [current])
        precondition(updater.updatesBySource[.current]?.isEmpty == true, "Pinned is not up to date")
        for route in ["single", "source", "all"] {
            updater.updatesBySource[.homebrew] = [offer]
            if route == "single" { await updater.updateApp(offer) }
            if route == "source" { await updater.updateAll(source: .homebrew) }
            if route == "all" { await updater.updateSelectedApps() }
            precondition(updater.totalUpdateCount == 0 && !updater.isUpdatingAll && updater.totalAppsToUpdate == 0)
            precondition(commands().isEmpty && updater.refreshed == 0, "Executed an externally pinned update")
        }
        do { try await NativeRemoval().zap(cask); preconditionFailure("Pinned zap") }
        catch HomebrewError.commandFailed(let message) { precondition(message.contains("Unpin version")) }
        precondition(commands().isEmpty && files.fileExists(atPath: caskPin))
        updater.updatesBySource[.homebrew] = offers
        await updater.updateSelectedApps()
        precondition(commands() == "upgrade --formula sample\n" && updater.totalUpdateCount == 0)
        try files.removeItem(atPath: caskPin)
        try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
        let onlyCask = await scan()
        precondition(onlyCask.compactMap(\.homebrewPackageID) == [cask])
        await updater.publish(.homebrew, onlyCask)
        await updater.updateAll(source: .homebrew)
        precondition(commands() == "upgrade --formula sample\nupgrade --cask vendor/apps/sample\n")
        precondition(updater.totalUpdateCount == 0 && updater.refreshed == 1 && files.fileExists(atPath: formulaPin))
        try files.removeItem(atPath: formulaPin)
        try files.removeItem(atPath: "commands")
        print("App updater scan, badge, current category, single, both queues and pinned zap passed")

        var failures = [String]()
        func expect(_ ok: Bool, _ label: String) {
            if !ok { failures.append(label) }
            print("\(ok ? "PASS" : "FAIL") \(label)")
        }
        let console = GlobalConsoleManager.shared
        let command = "upgrade --cask vendor/apps/sample\n"
        for route in ["single", "source", "selected"] {
            updater.updatesBySource[.homebrew] = [offer]
            try Data().write(to: URL(fileURLWithPath: "reject-upgrade"))
            console.log = ""
            await updater.updateSelectedApps()
            expect(!console.log.contains("All selected updates completed"), "no success after failure")
            try files.removeItem(atPath: "reject-upgrade")
            guard case .failed? = updater.updatesBySource[.homebrew]?.first?.status else { fatalError("Missing failure") }
            precondition(commands() == command && updater.totalUpdateCount == 1)
            switch route {
            case "single": await updater.updateApp(offer)
            case "source": await updater.updateAll(source: .homebrew)
            default: await updater.updateSelectedApps()
            }
            expect(commands() == command + command && updater.totalUpdateCount == 0, "retry \(route) \(commands().debugDescription)")
            try files.removeItem(atPath: "commands")
        }
        for status in [UpdateStatus.checking, .downloading, .extracting, .installing, .verifying, .completed] {
            var active = offer
            active.status = status
            updater.updatesBySource[.homebrew] = [active]
            await updater.updateApp(offer)
            await updater.updateSelectedApps()
            await updater.updateAll(source: .homebrew)
        }
        updater.updatesBySource[.homebrew] = []
        await updater.updateApp(offer)
        expect(commands().isEmpty, "no duplicate, completed or removed upgrades")

        let first = offers.first { $0.homebrewPackageID == formula }!
        try await checkQueue(first, offer, expect: expect)
        try await checkRefreshAndRetry(expect: expect)
        try await checkCrossPage(app, offer, expect: expect)
        try await checkMixedBatch(offer, expect: expect)
        try await checkRemovedQueueEntry(expect: expect)
        try await checkScanOverlap(app, expect: expect)
        try await checkLaunchBoundary(offer, expect: expect)
        try await checkMetadataSwap(offer, first, expect: expect)
        try await checkSharedApp(offer, expect: expect)
        try await checkProgressiveScan(expect: expect)
        try await checkRetryBoundary(expect: expect)
        try Data().write(to: URL(fileURLWithPath: "hold-formula"))
        for route in ["stop only", "selected", "brew"] {
            console.log = ""
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            await manager.refreshSpecificPackages([formula, cask])
            updater.updatesBySource[.homebrew] = [first, offer]
            let task = route == "brew" ? manager.startBatchUpgrade([formula, cask])! :
                Task<String?, Never> { await updater.updateSelectedApps(); return nil }
            try await waitForCommand("upgrade --formula sample\n")
            if route == "stop only" {
                await updater.updateSelectedApps()
                await updater.updateApp(first)
                precondition(commands() == "upgrade --formula sample\n", "Duplicate launch during update")
            }
            if route != "stop only" {
                try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
            }
            HomebrewController.shared.cancelOperation()
            let message = await task.value
            expect(commands() == "upgrade --formula sample\n" && message == nil &&
                   !console.log.contains("All selected updates completed"), "Stop \(route) \(commands().debugDescription)")
            if route == "stop only" {
                expect(updater.updatesBySource[.homebrew]?.map(\.status) == [.idle, .idle], "cancelled update stays retryable")
            } else if route == "selected" {
                expect(updater.updatesBySource[.homebrew]?.map(\.id) == [offer.id] &&
                       !updater.isUpdatingAll && updater.totalAppsToUpdate == 0, "Stop preserves next offer")
            } else {
                expect(manager.installedPackage(for: formula)?.isPinned == true &&
                       !manager.upgrades.isBusy(cask), "Stop publishes pin and releases reservations")
            }
            if route != "stop only" { try files.removeItem(atPath: formulaPin) }
            try files.removeItem(atPath: "commands")
        }
        try files.removeItem(atPath: "hold-formula")

        try pinCask()
        console.log = ""
        let skipped = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: false)
        expect(skipped.isEmpty && !console.log.contains("All Homebrew packages are up to date"), "pin-only scan")
        var failed = offer
        failed.status = .failed("transient")
        updater.updatesBySource = [.homebrew: [failed], .current: [current]]
        await updater.updateSelectedApps()
        expect(commands().isEmpty && updater.totalUpdateCount == 0, "a failed offer cannot bypass an external pin")
        for route in ["cache", "first load"] {
            updater.updatesBySource = [.homebrew: [offer, first], .current: [current]]
            updater.lastScanDate = Date()
            if route == "cache" {
                await visitUpdater(updater)
            } else {
                updater.observePins()
                let manager = HomebrewManager()
                await manager.loadInstalledPackages()
                while manager.isLoadingOutdated { await Task.yield() }
                precondition(manager.installedPackage(for: cask)?.isPinned == true)
            }
            expect(updater.totalUpdateCount == 1 && updater.updatesBySource[.homebrew]?.map(\.id) == [first.id] &&
                   updater.updatesBySource[.current]?.isEmpty == true, "\(route) badge \(updater.totalUpdateCount)")
        }

        AppState.shared.sortedApps = [app]
        let stale = SparkleUpdateChecker.offer(sampleApp(cask: nil))
        for route in ["adopted", "during check", "unpinned"] {
            updater.updatesBySource = [.current: [SparkleUpdateChecker.offer(stale.appInfo, source: .current)]]
            updater.hiddenUpdates = [stale]
            SparkleUpdateChecker.checks = 0
            if route != "adopted" { try files.removeItem(atPath: caskPin) }
            SparkleUpdateChecker.duringCheck = route == "during check" ? { try! pinCask() } : nil
            await updater.unhideApp(stale)
            expect(updater.hiddenUpdates.isEmpty && updater.totalUpdateCount == (route == "unpinned" ? 1 : 0) &&
                   (route == "unpinned" || updater.updatesBySource[.current]?.isEmpty == true) &&
                   SparkleUpdateChecker.checks == (route == "adopted" ? 0 : 1), "unhide \(route) badge \(updater.totalUpdateCount)")
        }
        AppState.shared.sortedApps = []
        precondition(commands().isEmpty)
        guard failures.isEmpty else { print("Failed checks: \(failures)"); exit(1) }
    }

    static func checkDependencyRetry(_ manager: HomebrewManager) async throws {
        let brew = HomebrewController.shared
        for (id, peer) in [(cask, formula), (formula, cask)] {
            let old = commands()
            do {
                try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .unknown)
                preconditionFailure("Unknown pin support")
            } catch HomebrewError.commandFailed(let message) {
                precondition(message.contains("Homebrew") && commands() == old)
            }
            let item = "\(id.kindFlag) \(id.fullName)"
            let retry = "unpin \(item)\nuninstall \(item) --ignore-dependencies\n"
            if id.isCask {
                do {
                    try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .formulaOnly)
                    preconditionFailure("Legacy cask unpin")
                } catch HomebrewError.commandFailed {}
                precondition(commands() == old && brew.isPinned(id) && brew.isPinned(peer))
                continue
            }
            for mode in ["reject-uninstall", "interrupt-unpin"] {
                try Data().write(to: URL(fileURLWithPath: mode))
                let previous = commands()
                do {
                    try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed)
                    preconditionFailure("Expected retry failure")
                } catch HomebrewError.commandFailed {}
                let attempted = mode == "interrupt-unpin" ? "unpin \(item)\n" : retry
                precondition(commands() == previous + attempted + "pin \(item)\n")
                precondition(brew.isPinned(id) && brew.isPinned(peer))
                try files.removeItem(atPath: mode)
            }
            let previous = commands()
            try Data().write(to: URL(fileURLWithPath: "remove-rack"))
            try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed)
            precondition(commands() == previous + retry)
            precondition(!brew.isPinned(id) && brew.isPinned(peer))
            precondition(brew.installationIsAbsent(id))
            try files.moveItem(atPath: "retired", toPath: "Cellar/sample")
            try files.removeItem(atPath: "remove-rack")
            try await manager.setPinned(true, for: id)
        }

        // A second failure must be visible and published to the row, even when the unlink succeeded.
        for mode in ["reject-uninstall", "reject-pin"] { try Data().write(to: URL(fileURLWithPath: mode)) }
        let request = manager.prepareUninstall(formula)!
        let failure = manager.startUninstall(request) { id in
            try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed) {
                manager.isCurrentUninstall(request)
            }
        } completion: { result in
            guard case .failure(let error) = result else { preconditionFailure("False success") }
            precondition(error.localizedDescription.contains("uninstall --formula") && error.localizedDescription.contains("pin --formula"))
        }
        await failure!.value
        precondition(manager.installedPackage(for: formula)?.isPinned == false && brew.isPinned(cask))
        for mode in ["reject-uninstall", "reject-pin"] { try files.removeItem(atPath: mode) }
        try await manager.setPinned(true, for: formula)
    }

    static func main() async throws {
        alarm(15)
        guard ProcessInfo.processInfo.environment["PATH"] == home,
              home.hasPrefix("/tmp/brew-pins-"), files.changeCurrentDirectoryPath(home) else { exit(2) }
        guard CommandLine.arguments.count == 1 else { return try child(Array(CommandLine.arguments.dropFirst())) }
        for path in ["Caskroom/sample/.metadata/1,42/123/Casks", "Caskroom/sample/1,42",
                     "Cellar/sample/1", "var/homebrew/pinned_casks", "var/homebrew/pinned"] {
            try files.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        try Data().write(to: URL(fileURLWithPath: "Caskroom/sample/.metadata/1,42/123/Casks/sample.rb"))
        try Data(#"{"tap":"vendor/apps"}"#.utf8).write(to: URL(fileURLWithPath: "Caskroom/sample/.metadata/INSTALL_RECEIPT.json"))
        try writeReceipt("Cellar/sample/1", tap: "homebrew/core")
        if home.hasSuffix("/recovery") { return try await checkRecovery() }
        if home.hasSuffix("/browse") { return try await checkBrowse() }
        if home.hasSuffix("/edges") { return try await checkBoundaries() }
        if home.hasSuffix("/queue") { return try await checkQueuedDrivers() }
        if home.hasSuffix("/files") { return try await checkFileRemoval() }
        if home.hasSuffix("/receipts") { return try await checkReceipts() }
        if home.hasSuffix("/adoption") { return try await checkAdoption() }
        if home.hasSuffix("/ownership") { return try await checkOwnership() }
        try await checkUpdater()
        for message in ["brew upgrade --cask 1password: Exit status 1", "Error: Invalid cask token: vendor/apps/sample"] {
            precondition(homebrewErrorDetail(HomebrewError.commandFailed(message)) == message)
        }
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        let ids = [cask, formula]
        try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "../../../Caskroom/sample/1,42")
        await manager.refreshSpecificPackages(ids)
        let scanned = manager.installedPackage(for: cask)?.isPinned == true
        precondition(manager.installedPackage(for: formula)?.isPinned == false)
        precondition(!files.fileExists(atPath: "commands"))
        try await manager.setPinned(false, for: cask)
        try Data().write(to: URL(fileURLWithPath: "warn-pin"))
        try await manager.setPinned(true, for: formula)
        try files.removeItem(atPath: "warn-pin")
        let history = commands()
        print("Live cask pin detected: \(scanned), commands: \(history.debugDescription)")
        guard scanned && history == "unpin --cask vendor/apps/sample\npin --formula sample\n" else { exit(1) }

        // A same-name formula, an ordinary file and a dangling link are not cask pins.
        for kind in ["absent", "file", "broken"] {
            if kind == "file" { try Data().write(to: URL(fileURLWithPath: caskPin)) }
            if kind == "broken" { try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "missing") }
            await manager.refreshSpecificPackages(ids)
            precondition(manager.installedPackage(for: cask)?.isPinned == false)
            precondition(manager.installedPackage(for: formula)?.isPinned == true)
            if kind != "absent" { try files.removeItem(atPath: caskPin) }
        }
        for version in ["", "Unknown", "5.1", "5..12", "5.1.12-dev", "5.1.11", "5.1.9", "4.6.19"] {
            manager.brewVersion = version
            precondition(manager.startPinChange(true, for: cask) == nil)
            precondition(manager.startPinChange(false, for: cask) == nil)
        }
        precondition(commands() == history, "Scan or unsupported cask started a command")
        try await manager.setPinned(false, for: formula)
        try await manager.setPinned(true, for: formula)
        precondition(commands() == history + "unpin sample\npin sample\n")

        manager.brewVersion = "5.10.0"
        for mode in ["reject-pin", "noop-pin"] {
            try Data().write(to: URL(fileURLWithPath: mode))
            let before = commands()
            do { try await manager.setPinned(true, for: cask); preconditionFailure("False pin success") }
            catch HomebrewError.commandFailed {}
            precondition(commands() == before + "pin --cask vendor/apps/sample\n", "Retried an ambiguous pin")
            precondition(manager.installedPackage(for: cask)?.isPinned == false)
            try files.removeItem(atPath: mode)
        }

        // The disk guard also protects the updater and batches queued before an external pin.
        try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "../../../Caskroom/sample/1,42")
        let before = commands()
        do { try await manager.upgradePackage(cask); preconditionFailure("Ignored external pin") }
        catch HomebrewError.commandFailed {}
        precondition(manager.installedPackage(for: cask)?.isPinned == true, "A rejected update left the pin stale")
        precondition(manager.beginBatchUpgrade(ids).isEmpty)
        await manager.refreshSpecificPackages(ids)
        precondition(commands() == before && manager.outdatedPackagesMap[cask] != nil)
        precondition(manager.installedPackage(for: cask)?.isPinned == true)
        manager.brewVersion = "5.1.11"
        do { try await manager.upgradePackage(cask, temporarilyUnpin: true); preconditionFailure("Old brew") }
        catch is CancellationError {}
        precondition(commands() == before)

        manager.brewVersion = "5.1.12"
        try await checkDependencyRetry(manager)
        for mode in ["noop-unpin", "interrupt-unpin", "reject-upgrade", "success"] {
            try Data().write(to: URL(fileURLWithPath: mode))
            let previous = commands()
            do {
                try await manager.upgradePackage(cask, temporarilyUnpin: true)
                precondition(mode == "success")
            } catch HomebrewError.commandFailed { precondition(mode != "success") }
            var expected = "unpin --cask vendor/apps/sample\n"
            if !mode.hasSuffix("unpin") { expected += "upgrade --cask vendor/apps/sample\n" }
            if mode != "noop-unpin" { expected += "pin --cask vendor/apps/sample\n" }
            precondition(commands() == previous + expected, "Unexpected command sequence for \(mode)")
            precondition((manager.outdatedPackagesMap[cask] == nil) == (mode == "success"))
            precondition(manager.installedPackage(for: cask)?.isPinned == true)
            precondition(files.fileExists(atPath: caskPin) && files.fileExists(atPath: formulaPin))
            try files.removeItem(atPath: mode)
        }
        try await manager.setPinned(false, for: formula)
        precondition(commands().hasSuffix("unpin --formula sample\n") && files.fileExists(atPath: caskPin))

        // A successful upgrade retires the old offer even if restoring the pin fails.
        await manager.refreshSpecificPackages(ids)
        try Data().write(to: URL(fileURLWithPath: "reject-pin"))
        do {
            try await manager.upgradePackage(cask, temporarilyUnpin: true)
            preconditionFailure("Lost the cask re-pin error")
        } catch {
            precondition(error.localizedDescription.contains("pin --cask vendor/apps/sample"))
        }
        precondition(manager.outdatedPackagesMap[cask] == nil && manager.outdatedPackagesMap[formula] != nil)
        precondition(manager.installedPackage(for: cask)?.isPinned == false && !manager.upgrades.isBusy(cask))
        print("Cask pin markers, version gates, typed commands, failures and upgrade recovery passed")
    }
}
