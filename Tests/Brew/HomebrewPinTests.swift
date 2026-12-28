// Added in this fork. Run via test_homebrew_pins.py with a synthetic prefix and executable.
// Modified by oldwinter to cover external pins and confirmed dependency retries.
// Modified by oldwinter to exercise app update selection, cancellation and forced removal.
import Foundation

let home = ProcessInfo.processInfo.environment["HOME"]!
func isOSArm() -> Bool { true }
func printOS(_ message: String) {}
extension String { var sortKey: String { self } }
enum CurrentPage { case homebrew, updater; var title: String { "Brew" } }
enum Arch { case universal }
typealias NSImage = Int
struct SUAppcastItem {}
@MainActor final class UpdateManager {
    var updatesBySource: [UpdateSource: [UpdateableApp]] = [:]
    var hiddenUpdates: [UpdateableApp] = []
    var scanningSources: Set<UpdateSource> = []
    var ignoredApps: [String: [String: String?]] = [:]
    var totalAppsToUpdate = 0
    var isUpdatingAll = false
    var lastScanDate: Date?
    var refreshed = 0
    func refreshApps(updatedApp: AppInfo) async { refreshed += 1 }
}
struct AppState {
    static let shared = Self()
    let sortedApps: [(appName: String, cask: String?)] = []
}
struct GlobalConsoleManager {
    static let shared = Self()
    func appendOutput(_ output: String, source: String) {}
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
    func getOutdatedPackagesHybrid(formulae: [InstalledPackage], casks: [InstalledPackage]) async -> [HomebrewOutdatedPackage] {
        (formulae + casks).map { HomebrewOutdatedPackage(id: $0.id, installedVersion: "1", availableVersion: "2") }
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
        if args == ["-ilc", "/usr/bin/env"] { return }
        let line = args.joined(separator: " ") + "\n"
        try (commands() + line).write(toFile: "commands", atomically: true, encoding: .utf8)
        let isCask = args.contains("--cask")
        let marker = isCask ? caskPin : formulaPin
        if files.fileExists(atPath: "noop-\(args[0])") { return }
        if args.contains("--zap"), files.fileExists(atPath: marker) {
            // The native command can drop the pin *before* the failing removal.
            try files.removeItem(atPath: marker)
            exit(23)
        }
        if files.fileExists(atPath: "reject-\(args[0])") { exit(23) }
        if files.fileExists(atPath: "warn-\(args[0])") {
            FileHandle.standardError.write(Data("Warning: Error reporting is disabled\n".utf8))
        }
        switch args.first {
        case "pin":
            try files.createSymbolicLink(atPath: marker, withDestinationPath: isCask
                ? "../../../Caskroom/sample/1,42" : "../../../Cellar/sample/1")
        case "unpin": try files.removeItem(atPath: marker)
        case "upgrade", "uninstall":
            // Ignoring dependencies does not override a Homebrew pin.
            if files.fileExists(atPath: marker) { exit(23) }
        default: exit(24)
        }
        if files.fileExists(atPath: "interrupt-\(args[0])") { exit(25) }
    }

    static func checkUpdater() async throws {
        let app = AppInfo(
            id: UUID(), path: URL(fileURLWithPath: home + "/sample.app"), bundleIdentifier: "invalid.example.sample",
            appName: "Sample", appVersion: "1", appBuildNumber: nil, appIcon: nil, webApp: false, wrapped: false,
            system: false, arch: .universal, cask: "sample", steam: false, hasSparkle: true, isAppStore: false,
            adamID: nil, autoUpdates: nil, bundleSize: 0, lipoSavings: nil, fileSize: [:], fileIcon: [:],
            creationDate: nil, contentChangeDate: nil, lastUsedDate: nil, dateAdded: nil, entitlements: nil, teamIdentifier: nil
        )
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
                precondition(commands() == old && brew.isPinned(peer))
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
            try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed)
            precondition(commands() == previous + retry)
            precondition(!brew.isPinned(id) && brew.isPinned(peer))
            try await manager.setPinned(true, for: id)
        }

        // A second failure must be visible and published to the row, even when the unlink succeeded.
        for mode in ["reject-uninstall", "reject-pin"] { try Data().write(to: URL(fileURLWithPath: mode)) }
        let request = manager.prepareUninstall(cask)!
        let failure = manager.startUninstall(request) { id in
            try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed) {
                manager.isCurrentUninstall(request)
            }
        } completion: { result in
            guard case .failure(let error) = result else { preconditionFailure("False success") }
            precondition(error.localizedDescription.contains("uninstall --cask") && error.localizedDescription.contains("pin --cask"))
        }
        await failure!.value
        precondition(manager.installedPackage(for: cask)?.isPinned == false && brew.isPinned(formula))
        for mode in ["reject-uninstall", "reject-pin"] { try files.removeItem(atPath: mode) }
        try await manager.setPinned(true, for: cask)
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
