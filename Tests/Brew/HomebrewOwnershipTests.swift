// Added by oldwinter for isolated installation ownership and scan interleavings.
// Compiled alongside HomebrewPinTests.swift. No system installer is linked.
import Foundation

@MainActor struct AppStoreUpdater {
    let owner: UpdateManager
    init(_ owner: UpdateManager) { self.owner = owner }
    func updateApp(adamID: UInt64, appPath: URL, isIOSApp: Bool, progress: (Double, String) -> Void) async throws {
        owner.observeOtherSource?(owner.totalAppsToUpdate, owner.completedAppsCount, owner.updateAllProgress)
        if owner.pauseStore { await withCheckedContinuation { owner.storeGate = $0 } }
        progress(1, "Completed")
    }
}

final class SparkleUpdateOperation: Operation, @unchecked Sendable {
    let complete: (Bool, Error?) -> Void
    init(app: UpdateableApp, includePreReleases: Bool, progressCallback: @escaping (Double, UpdateStatus) -> Void,
         completionCallback: @escaping (Bool, Error?) -> Void) {
        complete = completionCallback
    }
}

@MainActor final class UpdateQueue {
    static let shared = UpdateQueue()
    var pause = false
    var pending: SparkleUpdateOperation?
    func containsOperation(for identifier: String) -> Bool { pending != nil }
    func addOperation(_ operation: SparkleUpdateOperation, _ owner: UpdateManager) {
        owner.observeOtherSource?(owner.totalAppsToUpdate, owner.completedAppsCount, owner.updateAllProgress)
        if pause { pending = operation }
        else { operation.complete(false, CancellationError()) }
    }
}

extension HomebrewPinTests {
    static func writeReceipt(_ folder: String, tap: String) throws {
        try Data("{\"source\":{\"tap\":\"\(tap)\"}}".utf8)
            .write(to: URL(fileURLWithPath: folder + "/INSTALL_RECEIPT.json"))
    }

    static func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<400 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        preconditionFailure("Fixture did not reach the requested suspension")
    }

    static func checkOwnership() async throws {
        var failures = 0
        func expect(_ condition: Bool, _ label: String) {
            print(condition ? "PASS" : "FAIL", label, commands().debugDescription)
            if !condition { failures += 1 }
        }
        try await checkInstallationChanges(expect)
        try await checkActiveScans(expect)
        try await checkAlternateOwners(expect)
        if failures > 0 { print("Ownership failures", failures); exit(1) }
    }

    static func checkInstallationChanges(_ expect: (Bool, String) -> Void) async throws {
        let brew = HomebrewController.shared
        let root = "Caskroom/sample"
        let receipt = root + "/.metadata/INSTALL_RECEIPT.json"
        let ids = [cask, formula]
        func reset() throws {
            for path in ["commands", caskPin, formulaPin, "gate-formula", "reject-upgrade", "reject-uninstall"] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        func swap(_ path: String) throws {
            try files.moveItem(atPath: path, toPath: "old")
            try files.copyItem(atPath: "old", toPath: path)
        }
        func restore(_ path: String) throws {
            try files.removeItem(atPath: path)
            try files.moveItem(atPath: "old", toPath: path)
            try reset()
        }
        for route in ["pin", "unpin", "initial zap", "retry", "refreshed retry", "updater", "different tap"] {
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            if route == "unpin" || route == "different tap" { try pinSample() }
            await manager.refreshSpecificPackages(ids)
            let updater = UpdateManager()
            updater.updatesBySource[.homebrew] = await HomebrewUpdateChecker.checkForUpdates(
                apps: [sampleApp(cask: "sample")], includeFormulae: false)
            if route.hasSuffix("retry") {
                let request = manager.prepareUninstall(cask)!
                try swap(root)
                if route == "refreshed retry" { await manager.refreshSpecificPackages(ids) }
                let task = manager.startUninstall(request) { id in
                    try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed) {
                        manager.isCurrentUninstall(request)
                    }
                } completion: { _ in }
                await task?.value
            } else if route == "updater" {
                try swap(root)
                await updater.updateSelectedApps()
            } else if route == "different tap" {
                try swap(root)
                try writeReceipt(root + "/.metadata", tap: "other/tap")
                try? await manager.setPinned(false, for: cask)
            } else {
                try hold("shell")
                let task = Task {
                    if route == "initial zap" {
                        let request = manager.prepareUninstall(cask)!
                        await manager.startUninstall(request) { id in
                            try await NativeRemoval().zap(id)
                        } completion: { _ in }?.value
                    } else { try? await manager.setPinned(route == "pin", for: cask) }
                }
                try await waitForChild("shell")
                try swap(root)
                if route == "pin" { try writeReceipt(root + "/.metadata", tap: "other/tap") }
                await manager.refreshSpecificPackages(ids)
                try files.removeItem(atPath: "gate-shell-active")
                await task.value
            }
            expect(commands().isEmpty && !manager.upgrades.isBusy(cask), "B1/B2 old installation rejected: \(route)")
            try restore(root)
        }
        for broken in ["missing", "malformed", "no tap"] {
            try files.removeItem(atPath: receipt)
            if broken != "missing" { try Data((broken == "no tap" ? "{}" : "{").utf8).write(to: URL(fileURLWithPath: receipt)) }
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            let core = HomebrewPackageID(name: "sample", isCask: true)
            await manager.refreshSpecificPackages([core])
            try? await manager.setPinned(true, for: core)
            try? await NativeRemoval().zap(core)
            expect(commands().isEmpty, "B4 core receipt \(broken)")
            try reset()
            try writeReceipt(root + "/.metadata", tap: "vendor/apps")
        }
        for route in ["other tap", "additional keg", "normal upgrade"] {
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
            try Data().write(to: URL(fileURLWithPath: "gate-formula"))
            await manager.refreshSpecificPackages(ids)
            let retry = route == "additional keg"
            let gate = retry ? "unpin" : "upgrade"
            try hold(gate)
            let task = Task {
                if retry { try await brew.uninstallPackage(formula, ignoreDependencies: true, pinSupport: .typed) }
                else { try await manager.upgradePackage(formula, temporarilyUnpin: true) }
            }
            try await waitForChild(gate)
            let new = "Cellar/sample/\(retry ? "0" : "2")"
            if route == "other tap" {
                try swap("Cellar/sample")
                try writeReceipt("Cellar/sample/1", tap: "other/tap")
                try Data().write(to: URL(fileURLWithPath: "reject-upgrade"))
            } else {
                try files.createDirectory(atPath: new, withIntermediateDirectories: false)
                try writeReceipt(new, tap: retry ? "other/tap" : "homebrew/core")
            }
            try files.removeItem(atPath: "gate-\(gate)-active")
            let result = await task.result
            if route == "normal upgrade" {
                expect((try? result.get()) != nil && brew.isPinned(formula), "B4 own version transition restores")
            } else {
                let expected = "unpin --formula sample\n" + (retry ? "" : "upgrade --formula sample\n")
                expect(commands() == expected && !brew.isPinned(formula), "B2/B4 \(route) blocks write")
            }
            if route == "other tap" { try restore("Cellar/sample") }
            else { try files.removeItem(atPath: new); try reset() }
        }
        let manager = HomebrewManager()
        await manager.refreshSpecificPackages(ids)
        try hold("upgrade")
        let batch = manager.startBatchUpgrade([cask])!
        try await waitForChild("upgrade")
        try pinSample()
        try files.removeItem(atPath: "gate-upgrade-active")
        let detail = await batch.value
        expect(detail?.contains("Exit status 23") == true && detail?.contains("(Skipped") == false,
               "M2 launched failure is not a skipped pin")
        try reset()
        await manager.refreshSpecificPackages(ids)
        let updater = UpdateManager()
        updater.observePins()
        updater.lastScanDate = Date()
        updater.updatesBySource[.sparkle] = [SparkleUpdateChecker.offer(sampleApp(cask: "sample"))]
        var success = false
        let request = manager.prepareUninstall(cask)!
        let task = manager.startUninstall(request) { id in
            try await NativeRemoval().zap(id)
            try files.moveItem(atPath: root, toPath: "old")
            await manager.refreshSpecificPackages([id])
        } completion: { if case .success = $0 { success = true } }
        await task!.value
        expect(success && updater.totalUpdateCount == 0 && updater.lastScanDate == nil, "H1 success during cleanup refresh")
        try files.moveItem(atPath: "old", toPath: root)
        try reset()
        let diagnostic = HomebrewManager.PinRestoreError(id: cask,
            upgradeError: HomebrewError.commandFailed(String(repeating: "checksum ", count: 120)),
            pinError: HomebrewError.commandFailed("disk full"))
        let message = homebrewErrorDetail(diagnostic)
        expect(message.contains("Pin version") && message.contains("disk full") && message.contains("checksum"), "H2 long diagnostic")
    }
}

extension HomebrewPinTests {
    static func checkActiveScans(_ expect: (Bool, String) -> Void) async throws {
        let app = sampleApp(cask: "sample")
        AppState.shared.sortedApps = [app]
        defer { AppState.shared.sortedApps = [] }
        let brew = HomebrewController.shared
        for route in ["Stop", "late Stop", "new active", "external pin"] {
            let updater = UpdateManager()
            updater.observePins()
            let offers = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: true)
            let offer = offers.first { $0.homebrewPackageID == cask }!
            let peer = offers.first { $0.homebrewPackageID == formula }!
            let late = route == "new active"
            var scan: Task<Void, Never>?
            if late {
                VersionProbe.paused = true
                scan = Task { await updater.scanForUpdates() }
                try await waitUntil { VersionProbe.gate != nil }
                VersionProbe.paused = false
                try Data().write(to: URL(fileURLWithPath: "reject-upgrade"))
            }
            updater.updatesBySource[.homebrew] = [offer, peer]
            try hold("upgrade")
            let batch = Task { await updater.updateSelectedApps() }
            try await waitForChild("upgrade")
            if route == "late Stop" {
                SparkleUpdateChecker.pause = true
                VersionProbe.version = "1"
                scan = Task { await updater.scanForUpdates(sources: [.homebrew, .sparkle]) }
                try await waitUntil { SparkleUpdateChecker.gate != nil && !updater.scanningSources.contains(.homebrew) }
                brew.cancelOperation()
                try files.removeItem(atPath: "gate-upgrade-active")
                await batch.value
                SparkleUpdateChecker.gate!.resume(returning: [])
                SparkleUpdateChecker.gate = nil
                SparkleUpdateChecker.pause = false
                await scan!.value
                expect(updater.updatesBySource[.homebrew]?.isEmpty == true, "B3 Stop after early Brew results")
                VersionProbe.version = "2"
            } else if route == "Stop" {
                VersionProbe.paused = true
                VersionProbe.version = "1"
                scan = Task { await updater.scanForUpdates() }
                try await waitUntil { VersionProbe.gate != nil }
                brew.cancelOperation()
                try files.removeItem(atPath: "gate-upgrade-active")
                await batch.value
                VersionProbe.resume()
                await scan!.value
                expect(updater.updatesBySource[.homebrew]?.isEmpty == true, "B3 Stop accepts empty result")
                VersionProbe.version = "2"
            } else if late {
                VersionProbe.resume()
                await scan!.value
                expect(updater.updatesBySource[.homebrew]?.map(\.id) == [offer.id, peer.id] &&
                       updater.completedAppsCount == 0, "B3 claim started after scan")
                try files.removeItem(atPath: "gate-upgrade-active")
                await batch.value
                let failures = updater.updatesBySource[.homebrew]?.filter { if case .failed = $0.status { return true }; return false }
                expect(failures?.count == 2, "B3 newly started rows retain failure")
                try files.removeItem(atPath: "reject-upgrade")
            } else {
                try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
                await updater.scanForUpdates()
                expect(updater.updatesBySource[.homebrew]?.map(\.id) == [offer.id], "B3 queued peer pinned during refresh")
                try files.removeItem(atPath: "gate-upgrade-active")
                await batch.value
                expect(commands() == "upgrade --cask vendor/apps/sample\n", "B3 external pin prevents second launch")
                try files.removeItem(atPath: formulaPin)
            }
            try files.removeItem(atPath: "commands")
        }

        let updater = UpdateManager()
        updater.observePins()
        updater.lastScanDate = Date()
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        await manager.refreshSpecificPackages([cask])
        try await manager.setPinned(true, for: cask)
        try await manager.setPinned(false, for: cask)
        AppStoreUpdateChecker.offers = []
        await updater.scanForUpdates(sources: [.appStore])
        expect(updater.lastScanDate == nil && updater.updatesBySource[.current]?.isEmpty != false, "H3 unrelated scan keeps invalidation")
        await updater.scanIfNeeded()
        expect(updater.totalUpdateCount == 1, "H3 revisit includes unpinned installation")
        try files.removeItem(atPath: "commands")

        let link = "Caskroom/sample/1,42/sample.app"
        try files.createSymbolicLink(atPath: link, withDestinationPath: app.path.path)
        try await manager.setPinned(true, for: cask)
        try files.removeItem(atPath: "commands")
        AppState.shared.sortedApps = []
        let stale = SparkleUpdateChecker.offer(sampleApp(cask: nil))
        let wrongTap = SparkleUpdateChecker.offer(sampleApp(cask: "stale/tap/sample"))
        let other = SparkleUpdateChecker.offer(sampleApp(cask: "other/tap/sample", name: "another"))
        updater.updatesBySource = [.sparkle: [stale, wrongTap, other]]
        try hold("upgrade")
        let task = Task { try await manager.upgradePackage(cask, temporarilyUnpin: true) }
        try await waitForChild("upgrade")
        expect(updater.detailDisabled(stale) && updater.detailDisabled(wrongTap) && !updater.detailDisabled(other),
               "B5 actual bundle survives missing or stale app metadata")
        try? await NativeRemoval().zap(cask)
        expect(!commands().contains("uninstall"), "B5 standalone zap cannot bypass temporary unpin")
        try files.removeItem(atPath: "gate-upgrade-active")
        try await task.value
        for path in [link, caskPin, "commands"] { try files.removeItem(atPath: path) }
    }

    static func checkAlternateOwners(_ expect: (Bool, String) -> Void) async throws {
        let app = sampleApp(cask: "sample")
        AppState.shared.sortedApps = [app]
        defer { AppState.shared.sortedApps = [] }
        for (source, missing) in [(UpdateSource.appStore, false), (.sparkle, false), (.sparkle, true)] {
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            await manager.refreshSpecificPackages([cask, formula])
            let updater = UpdateManager()
            updater.observePins()
            let link = "Caskroom/sample/1,42/sample.app"
            if missing {
                try files.createSymbolicLink(atPath: link, withDestinationPath: app.path.path)
                AppState.shared.sortedApps = []
            }
            let original = SparkleUpdateChecker.offer(missing ? sampleApp(cask: nil) : app, source: source)
            updater.updatesBySource[source] = [original]
            updater.pauseStore = true
            UpdateQueue.shared.pause = true
            var count = 0
            updater.observeOtherSource = { _, _, _ in count += 1 }
            let batch = Task { await updater.updateSelectedApps() }
            try await waitUntil { updater.storeGate != nil || UpdateQueue.shared.pending != nil }
            updater.pauseStore = false
            if missing {
                expect(manager.upgrades.isBusy(cask), "B5 reverse claim without library or cached token")
                AppState.shared.sortedApps = [app]
            }
            expect(!manager.canUpgradeInBatch(cask) && manager.canUpgradeInBatch(formula) &&
                   manager.prepareUninstall(cask) == nil && updater.totalUpdateCount == 0,
                   "B5/H4 reverse claim only for \(source)")
            try? await manager.upgradePackage(cask)
            expect(commands().isEmpty, "B5 no reverse Brew launch during \(source)")
            AppStoreUpdateChecker.offers = [SparkleUpdateChecker.offer(app, source: source)]
            await updater.scanForUpdates(sources: [source])
            let live = updater.updatesBySource[source]?.first
            expect(live?.id == original.id && live?.status == .downloading &&
                   updater.updateAllProgress == 0 && updater.totalUpdateCount == 0, "B3 refresh preserves \(source)")
            if let live { await updater.updateApp(live) }
            expect(count == 1, "H4 no duplicate \(source)")
            if let pending = UpdateQueue.shared.pending {
                UpdateQueue.shared.pending = nil
                if missing { pending.cancel() }
                else { pending.complete(false, CancellationError()) }
                pending.completionBlock?()
                UpdateQueue.shared.pause = false
            }
            updater.storeGate?.resume()
            await batch.value
            try await waitUntil { !manager.upgrades.isBusy(cask) }
            expect(manager.canUpgradeInBatch(cask), "B5 release after \(source)")
            if missing { try files.removeItem(atPath: link) }
            if files.fileExists(atPath: "commands") { try files.removeItem(atPath: "commands") }
            var failed = original
            failed.status = .failed("retry from the store")
            updater.updatesBySource = [source: [failed]]
            expect(updater.totalUpdateCount == 0 && updater.toolbarDisabled(), "H4 unavailable failure excluded \(source)")
        }
    }
}
