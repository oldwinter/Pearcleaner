// Added by oldwinter for isolated installation ownership and scan interleavings.
// Compiled alongside HomebrewPinTests.swift. No system installer is linked.
// Modified by oldwinter to replay disappearing installs, duplicate copies and incomplete scans.
// Modified by oldwinter to replay both Browse row sources and receipt loss across visits.
// Modified by oldwinter to cover receipt warnings and stale package details.
// Modified by oldwinter to exercise verified removal, replacement and unhide after adoption.
import Foundation
import Combine

@MainActor struct AppStoreUpdater {
    let owner: UpdateManager
    init(_ owner: UpdateManager) { self.owner = owner }
    func updateApp(adamID: UInt64, appPath: URL, isIOSApp: Bool, progress: (Double, String) -> Void) async throws {
        owner.observeOtherSource?(owner.totalAppsToUpdate, owner.completedAppsCount, owner.updateAllProgress)
        progress(0.45, "Downloading")
        if owner.pauseStore { await withCheckedContinuation { owner.storeGate = $0 } }
        if owner.failStore { throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Store interrupted"]) }
        progress(1, "Completed")
    }
}

// Keep the production operation and three-slot queue. Earlier cases drive
// the callback directly, the queue cases below replace only the SDK driver.
extension SparkleUpdateOperation {
    func complete(_ success: Bool, _ error: Error?) { completionCallback(success, error) }
}

@MainActor final class SparkleUpdateDriver {
    static var started: [String] = []
    static var running: [String: (Bool, Error?) -> Void] = [:]
    let name: String
    let completion: (Bool, Error?) -> Void
    init(appInfo: AppInfo, includePreReleases: Bool, cachedAppcastItem: SUAppcastItem?,
         progressCallback: @escaping (Double, UpdateStatus) -> Void,
         completionCallback: @escaping (Bool, Error?) -> Void) {
        name = appInfo.cask ?? appInfo.path.deletingPathExtension().lastPathComponent
        completion = completionCallback
    }
    func startUpdate() {
        Self.started.append(name)
        Self.running[name] = completion
    }
}

extension UpdateQueue {
    @MainActor private static var suspended: SparkleUpdateOperation?
    @MainActor private static var hold = false
    @MainActor var pause: Bool { get { Self.hold } set { Self.hold = newValue } }
    @MainActor var pending: SparkleUpdateOperation? { get { Self.suspended } set { Self.suspended = newValue } }

    @MainActor func addOperation(_ operation: SparkleUpdateOperation, _ owner: UpdateManager) {
        owner.observeOtherSource?(owner.totalAppsToUpdate, owner.completedAppsCount, owner.updateAllProgress)
        if home.hasSuffix("/queue") || home.hasSuffix("/edges") { addOperation(operation) }
        else if pause { pending = operation }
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
        try await checkCoreBuilds(expect)
        try await checkCaskCopies(expect)
        try await checkRemovalDuringScan(expect)
        try await checkInstallationChanges(expect)
        try await checkActiveScans(expect)
        try await checkAlternateOwners(expect)
        if failures > 0 { print("Ownership failures", failures); exit(1) }
    }

    static func checkCoreBuilds(_ expect: (Bool, String) -> Void) async throws {
        let app = sampleApp(cask: "sample", build: "100")
        AppState.shared.sortedApps = [app]
        try writeReceipt("Caskroom/sample/.metadata", tap: "homebrew/cask")
        VersionProbe.version = "1"
        for build in ["100", "200", "99"] {
            VersionProbe.apiBuild = build
            let result = await HomebrewUpdateChecker.scan(apps: [app], includeFormulae: false, showAutoUpdatesInHomebrew: true)
            expect(result.updates.isEmpty && result.currentPaths == (build == "200" ? [] : [app.path]),
                   "Core same release, API build \(build)")
        }
        VersionProbe.apiBuild = nil
        VersionProbe.version = "2"
        AppState.shared.sortedApps = []
        try writeReceipt("Caskroom/sample/.metadata", tap: "vendor/apps")
    }

    static func checkCaskCopies(_ expect: (Bool, String) -> Void) async throws {
        let meta = "Caskroom/sample/.metadata"
        let link = "Caskroom/sample/1,42/Original.app"
        let identifier = "invalid.example.duplicate"
        func app(_ name: String, _ version: String, token: String = "sample", build: String = "200") -> AppInfo {
            sampleApp(cask: token, name: name + "/Dup", build: build, version: version, identifier: identifier)
        }
        let managed = app("Managed", "1"), copy = app("Other", "3")
        func check(_ apps: [AppInfo], _ label: String, offer: AppInfo? = nil, current: AppInfo? = nil) async {
            AppState.shared.sortedApps = apps
            let result = await HomebrewUpdateChecker.scan(apps: apps, includeFormulae: false, showAutoUpdatesInHomebrew: true)
            expect(result.updates.map(\.appInfo.path) == (offer.map { [$0.path] } ?? []) &&
                   result.currentPaths == (current.map { [$0.path] } ?? []), "Cask copies " + label)
        }
        for tap in ["vendor/apps", "homebrew/cask"] {
            let core = tap == "homebrew/cask"
            try writeReceipt(meta, tap: tap)
            VersionProbe.apiBuild = core ? "200" : nil
            await check([managed], tap + " legacy single", offer: managed)
            await check([copy, managed], tap + " no link")
            await check([managed, copy], tap + " no link reversed")
            try files.createSymbolicLink(atPath: link, withDestinationPath: "/private" + managed.path.path)
            let latest = app("Managed", "2", token: tap + "/sample")
            let olderCopy = app("Other", "1")
            for reversed in [false, true] {
                let label = "\(tap) reversed \(reversed)"
                await check(reversed ? [managed, copy] : [copy, managed], label + " outdated", offer: managed)
                await check(reversed ? [latest, olderCopy] : [olderCopy, latest], label + " current", current: latest)
                if !core {
                    VersionProbe.version = "current"
                    await check(reversed ? [latest, olderCopy] : [olderCopy, latest], label + " tap current", current: latest)
                    VersionProbe.version = "2"
                }
            }
            if core {
                await check([copy, app("Managed", "2", build: "100")], tap + " newer API build")
            }
            await check([olderCopy], tap + " linked elsewhere")
            await check([olderCopy, app("Managed", "1", token: "other/apps/sample")], tap + " conflicting tap")
            AppState.shared.sortedApps = [olderCopy, managed]
            let recheck = await UpdateManager().recheckUpdate(for: SparkleUpdateChecker.offer(managed, source: .homebrew))
            expect(recheck?.appInfo.path == managed.path, "Cask copies \(tap) single recheck")
            try pinSample()
            await check([managed, copy], tap + " pinned")
            try files.removeItem(atPath: caskPin)
            let extra = "Caskroom/sample/1,42/Second.app"
            try files.createSymbolicLink(atPath: extra, withDestinationPath: copy.path.path)
            await check([managed, copy], tap + " two targets")
            try files.removeItem(atPath: extra)
            try files.removeItem(atPath: meta + "/INSTALL_RECEIPT.json")
            VersionProbe.checked = []
            await check([managed, copy], tap + " no receipt")
            expect(VersionProbe.checked.isEmpty, "Cask copies \(tap) no lookup without receipt")
            try files.removeItem(atPath: link)
        }
        VersionProbe.apiBuild = nil
        AppState.shared.sortedApps = []
        try writeReceipt(meta, tap: "vendor/apps")
    }

    static func checkRemovalDuringScan(_ expect: (Bool, String) -> Void) async throws {
        typealias Feed = SparkleUpdateChecker
        typealias Store = AppStoreUpdateChecker
        let target = sampleApp(cask: nil, name: "Renamed")
        let store = sampleApp(cask: nil, name: "Shop", store: true)
        let current = sampleApp(cask: nil, name: "Current")
        let copy = sampleApp(cask: nil, name: "Other/Renamed")
        let linked = [target, store, current]
        let root = "Caskroom/sample"
        func link(_ app: AppInfo) -> String {
            root + "/1,42/" + (app.id == target.id ? "Original.app" : app.path.lastPathComponent)
        }
        for app in linked { try files.createSymbolicLink(atPath: link(app), withDestinationPath: app.path.path) }
        AppState.shared.sortedApps = linked + [copy]
        let early = Feed.offer(target), other = Feed.offer(copy), shop = Feed.offer(store, source: .appStore)
        Feed.current = [current.path]
        Feed.offers = [early, other]
        Store.offers = [shop]
        let manager = HomebrewManager()
        for route in ["cold Browse", "cold external", "cold recheck Browse", "cold recheck external",
                      "Browse", "external", "early offer"] {
            let cold = route.hasPrefix("cold")
            let earlyOffer = route == "early offer" || route.contains("recheck")
            let updater = UpdateManager()
            updater.observePins()
            updater.checkSparkle = true
            updater.checkAppStore = true
            updater.checkHomebrew = false
            func loadBrowse() async {
                await manager.loadInstalledPackages()
                precondition(linked.allSatisfy { manager.upgrades.linkedCasks[$0.path.brewBundleURL] == cask })
            }
            if !cold { await loadBrowse() }
            Feed.pause = !earlyOffer
            Store.pause = true
            let scan = Task { await updater.scanForUpdates() }
            try await waitUntil { Store.gate != nil && (Feed.pause ? Feed.gate != nil : !updater.scanningSources.contains(.sparkle)) }
            var recheck: Task<UpdateableApp?, Never>?
            if earlyOffer {
                Feed.pause = true
                recheck = Task { await updater.recheckUpdate(for: early) }
                try await waitUntil { Feed.gate != nil }
            }
            if cold {
                precondition(manager.upgrades.linkedCasks.isEmpty && manager.installedCasks.isEmpty)
                await loadBrowse()
            }
            // Only the synthetic receipt tree disappears. AppState still holds the old inventory.
            if route.hasSuffix("external") {
                try files.moveItem(atPath: root, toPath: "absent")
                await manager.loadInstalledPackages()
            } else {
                let request = manager.prepareUninstall(cask)!
                let removal = manager.startUninstall(request) { _ in
                    try files.moveItem(atPath: root, toPath: "absent")
                } completion: { result in precondition((try? result.get()) != nil) }
                await removal!.value
            }
            precondition(manager.upgrades.linkedCasks.isEmpty)
            Feed.gate?.resume(returning: Feed.offers!)
            Store.gate!.resume()
            Feed.gate = nil
            Store.gate = nil
            Feed.pause = false
            Store.pause = false
            await scan.value
            if let recheck {
                let result = await recheck.value
                expect(result == nil, "Removed path cannot return via single-app recheck")
            }
            if cold {
                expect(updater.updatesBySource[.sparkle]?.map(\.id) == [other.id], "Cold Sparkle \(route)")
                expect(updater.updatesBySource[.appStore]?.isEmpty == true, "Cold Store \(route)")
            }
            expect(updater.updatesBySource[.sparkle]?.map(\.id) == [other.id] &&
                   updater.updatesBySource[.appStore]?.isEmpty == true, "Removed path and same-name copy \(route)")
            expect(updater.updatesBySource[.current]?.isEmpty == true && updater.lastScanDate == nil,
                   "Removed path cannot be Current \(route)")
            var starts = 0
            updater.observeOtherSource = { _, _, _ in starts += 1 }
            await updater.updateApp(early)
            if cold { expect(starts == 0, "Cold Sparkle stopped before dispatch \(route)") }
            await updater.updateApp(shop)
            expect(starts == 0, "Stale offers never reach either driver \(route)")
            if cold {
                let before = starts
                await updater.updateApp(other)
                expect(starts == before + 1, "Cold same-name copy still dispatches \(route)")
            }
            try files.moveItem(atPath: "absent", toPath: root)
            await manager.loadInstalledPackages()
            await updater.scanForUpdates()
            expect(updater.totalUpdateCount == 3 && updater.updatesBySource[.current]?.first?.appInfo.path == current.path,
                   "New scan accepts restored links \(route)")
            if cold { manager.removeInstalledPackage(cask) }
        }
        for fail in [false, true] {
            if fail { await manager.loadInstalledPackages() }
            let active = UpdateManager()
            active.observePins()
            active.updatesBySource[.appStore] = [shop]
            active.pauseStore = true
            let work = Task { await active.updateApp(shop) }
            try await waitUntil { active.storeGate != nil && active.updatesBySource[.appStore]?.first?.progress == 0.45 }
            Store.pause = true
            let scan = Task { await active.scanForUpdates(sources: [.appStore]) }
            try await waitUntil { Store.gate != nil }
            try files.moveItem(atPath: root, toPath: "absent")
            await manager.loadInstalledPackages()
            Store.gate!.resume()
            Store.gate = nil
            Store.pause = false
            await scan.value
            expect(active.updatesBySource[.appStore]?.map(\.progress) == [0.45], "Removal preserves active driver progress")
            active.failStore = fail
            active.storeGate!.resume()
            await work.value
            if fail {
                expect(active.updatesBySource[.appStore]?.first?.status == .failed("Store interrupted"),
                       "Removal preserves the active driver's diagnostic")
            }
            try files.moveItem(atPath: "absent", toPath: root)
        }
        for app in linked { try files.removeItem(atPath: link(app)) }
        await manager.loadInstalledPackages()
        AppState.shared.sortedApps = []
        Feed.current = []
        Feed.offers = nil
        Store.offers = nil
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

extension HomebrewPinTests {
    static func checkAdoption() async throws {
        var failures = 0
        func expect(_ ok: Bool, _ label: String) {
            print(ok ? "PASS" : "FAIL", label, commands().debugDescription)
            if !ok { failures += 1 }
        }
        try await checkBundleClaims(expect)
        try await checkPinReconciliation(expect)
        try await checkPinnedRetry(expect)
        if failures != 0 { exit(1) }
    }

    static func checkBundleClaims(_ expect: (Bool, String) -> Void) async throws {
        // A cached offer predates external adoption. Neither the token nor
        // the filename identifies the owning cask.
        let app = sampleApp(cask: nil, name: "Editor")
        let independent = sampleApp(cask: "other/tap/sample", name: "elsewhere/Editor")
        let link = "Caskroom/sample/1,42/Editor.app"
        func adopt() throws {
            try files.createSymbolicLink(atPath: link, withDestinationPath: home + "/old/../Editor.app")
        }
        AppState.shared.sortedApps = [app, independent]
        defer { AppState.shared.sortedApps = [] }
        for route in ["sparkle", "store", "adopt later", "shell", "reverse"] {
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            let updater = UpdateManager()
            updater.observePins()
            let source: UpdateSource = route == "store" ? .appStore : .sparkle
            let offer = SparkleUpdateChecker.offer(app, source: source)
            let other = SparkleUpdateChecker.offer(independent)
            updater.updatesBySource[source] = [offer]
            if route == "sparkle" || route == "store" { try adopt() }
            await manager.refreshSpecificPackages([cask, formula])
            UpdateQueue.shared.pause = true
            updater.pauseStore = true
            if route == "reverse" {
                try hold("shell")
                let task = Task { try await manager.upgradePackage(cask) }
                try await waitForChild("shell")
                try adopt()
                await updater.updateApp(offer)
                expect(UpdateQueue.shared.pending == nil, "ADV19 adoption while Brew waits blocks Sparkle")
                try files.removeItem(atPath: "gate-shell-active")
                _ = await task.result
            } else {
                let driver = Task { await updater.updateApp(offer) }
                try await waitUntil { updater.storeGate != nil || UpdateQueue.shared.pending != nil }
                if route == "shell" {
                    try hold("shell")
                    let task = Task { try await NativeRemoval().zap(cask) }
                    try await waitForChild("shell")
                    try adopt()
                    try files.removeItem(atPath: "gate-shell-active")
                    _ = await task.result
                    expect(commands().isEmpty, "ADV19 adoption during uninstall shell")
                } else {
                    if route == "adopt later" {
                        try adopt()
                        await manager.refreshSpecificPackages([cask])
                    }
                    expect(!manager.canUpgradeInBatch(cask) && manager.prepareUninstall(cask) == nil,
                           "ADV19 Browse sees path claim \(route)")
                    expect(manager.canUpgradeInBatch(formula) && updater.canStartUpdate(other) &&
                           !manager.upgrades.isBusy(HomebrewPackageID(name: "other/tap/sample", isCask: true)),
                           "ADV19 independent path, formula and tap \(route)")
                    let batch = manager.startBatchUpgrade([cask])
                    _ = await batch?.value
                    try? await manager.upgradePackage(cask)
                    try? await NativeRemoval().zap(cask)
                    expect(commands().isEmpty, "ADV19 no concurrent upgrade or removal \(route)")
                }
                updater.storeGate?.resume()
                await driver.value
            }
            if let op = UpdateQueue.shared.pending {
                UpdateQueue.shared.pending = nil
                if route == "adopt later" { op.cancel() }
                else { op.complete(false, CancellationError()) }
                op.completionBlock?()
            }
            UpdateQueue.shared.pause = false
            try await waitUntil { !manager.upgrades.isBusy(cask) }
            if files.fileExists(atPath: "commands") { try files.removeItem(atPath: "commands") }
            try await manager.upgradePackage(cask)
            expect(commands() == "upgrade --cask vendor/apps/sample\n", "ADV19 released after \(route)")
            for path in [link, "commands"] { try files.removeItem(atPath: path) }
        }
    }

    static func checkPinReconciliation(_ expect: (Bool, String) -> Void) async throws {
        let root = "Caskroom/sample"
        func replace() throws {
            try files.moveItem(atPath: root, toPath: "old")
            try files.copyItem(atPath: "old", toPath: root)
            try writeReceipt(root + "/.metadata", tap: "other/tap")
            try pinSample()
        }
        for route in ["replaced", "manual", "early", "early failure", "late"] {
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            if route != "manual" { try pinSample() }
            await manager.refreshSpecificPackages([cask])
            if route == "manual" {
                try replace()
                let action = manager.startPinChange(true, for: cask)!
                let result = await action.result
                if case .failure(let error) = result {
                    expect(error is HomebrewInstallationChanged && commands().isEmpty &&
                           manager.installedPackage(for: cask)?.isPinned == false, "ADV18 rejected pin preserves original row")
                } else { expect(false, "ADV18 rejected pin") }
            } else {
                if route == "early" { try Data().write(to: URL(fileURLWithPath: "noop-upgrade")) }
                try hold("upgrade")
                let task = Task { try await manager.upgradePackage(cask, temporarilyUnpin: true) }
                try await waitForChild("upgrade")
                if route.hasPrefix("early") { try pinSample() }
                else { try hold("shell") }
                try files.removeItem(atPath: "gate-upgrade-active")
                if !route.hasPrefix("early") {
                    try await waitForChild("shell")
                    if route == "replaced" {
                        try replace()
                        await manager.loadInstalledPackages()
                    } else { try pinSample() }
                    try files.removeItem(atPath: "gate-shell-active")
                }
                let result = await task.result
                let writes = "unpin --cask vendor/apps/sample\nupgrade --cask vendor/apps/sample\n"
                if route == "replaced" {
                    var warned = false
                    if case .failure(let error) = result { warned = error is HomebrewManager.PinRestoreError }
                    expect(warned && commands() == writes, "ADV17 replacement pin cannot count as recovery")
                } else if route == "early failure" {
                    var rejected = false
                    if case .failure(let error) = result { rejected = homebrewErrorDetail(error).contains("Exit status 23") }
                    expect(rejected && manager.installedPackage(for: cask)?.isPinned == true &&
                           commands() == writes, "ADV20 preserve failure and reconcile external pin")
                } else {
                    if route == "early" { try files.removeItem(atPath: "noop-upgrade") }
                    expect((try? result.get()) != nil && manager.installedPackage(for: cask)?.isPinned == true &&
                           commands() == writes, "ADV20 reconcile same installation \(route)")
                }
                try files.removeItem(atPath: "commands")
            }
            try files.removeItem(atPath: caskPin)
            if files.fileExists(atPath: "old") {
                try files.removeItem(atPath: root)
                try files.moveItem(atPath: "old", toPath: root)
            }
        }
    }

    static func checkPinnedRetry(_ expect: (Bool, String) -> Void) async throws {
        let updater = UpdateManager()
        let app = sampleApp(cask: "sample")
        let offers = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: true)
        let offer = offers.first { $0.homebrewPackageID == cask }!
        let peer = offers.first { $0.homebrewPackageID == formula }!
        for route in ["single", "source", "selected"] {
            updater.updatesBySource = [.homebrew: [offer]]
            try Data().write(to: URL(fileURLWithPath: "reject-upgrade"))
            await updater.updateApp(offer)
            guard let failed = updater.updatesBySource[.homebrew]?.first, case .failed = failed.status else {
                fatalError("Missing failed offer before pin")
            }
            for path in ["commands", "reject-upgrade"] { try files.removeItem(atPath: path) }
            try pinSample()
            expect(updater.detailDisabled(failed) && updater.totalUpdateCount == 0 &&
                   updater.updatesBySource[.homebrew]?.count == 1, "7b pure query \(route)")
            switch route {
            case "single": await updater.updateApp(failed)
            case "source": await updater.updateAll(source: .homebrew)
            default: await updater.updateSelectedApps()
            }
            expect(commands().isEmpty && updater.updatesBySource[.homebrew]?.isEmpty == true, "7b remove failed \(route)")
            try files.removeItem(atPath: caskPin)
        }
        updater.updatesBySource = [.homebrew: [offer, peer]]
        try hold("upgrade")
        let batch = Task { await updater.updateSelectedApps() }
        try await waitForChild("upgrade")
        try pinSample()
        try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
        await updater.updateApp(offer)
        await updater.updateAll(source: .homebrew)
        expect(updater.updatesBySource[.homebrew]?.map(\.id) == [offer.id, peer.id] &&
               updater.completedAppsCount == 0, "7b retry preserves running and queued work")
        try files.removeItem(atPath: "gate-upgrade-active")
        await batch.value
        expect(updater.updatesBySource[.homebrew]?.isEmpty == true && GlobalConsoleManager.shared.log.contains("Exit status 23") &&
               commands() == "upgrade --cask vendor/apps/sample\n", "7b terminal error survives while pinned rows retire")
    }
}

extension HomebrewPinTests {
    static func checkReceipts() async throws {
        var failures = 0
        func expect(_ ok: Bool, _ label: String) {
            print(ok ? "PASS" : "FAIL", label, commands().debugDescription)
            if !ok { failures += 1 }
        }
        let brew = HomebrewController.shared
        let tapped = HomebrewPackageID(name: "vendor/apps/sample", isCask: false)
        let new = "Cellar/sample/2"
        let meta = "Caskroom/sample/.metadata"
        let receipt = meta + "/INSTALL_RECEIPT.json"
        try writeReceipt("Cellar/sample/1", tap: "vendor/apps")
        for route in ["pinned", "batch", "cask", "different tap", "replacement", "removed"] {
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            let id = route == "cask" ? cask : tapped
            if id.isCask { try pinSample() }
            else if route != "batch" {
                try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
            }
            await manager.refreshSpecificPackages([id])
            try Data().write(to: URL(fileURLWithPath: "gate-formula"))
            try hold("upgrade")
            let task = Task<String?, Never> {
                if route == "batch" { return await manager.startBatchUpgrade([id])!.value }
                do { try await manager.upgradePackage(id, temporarilyUnpin: true); return nil }
                catch { return error.localizedDescription }
            }
            try await waitForChild("upgrade")
            if id.isCask { try files.removeItem(atPath: receipt) }
            else if route == "removed" || route == "replacement" {
                try files.moveItem(atPath: "Cellar/sample", toPath: "old")
                if route == "replacement" { try files.copyItem(atPath: "old", toPath: "Cellar/sample") }
            } else {
                try files.createDirectory(atPath: new, withIntermediateDirectories: true)
                if route == "different tap" { try writeReceipt(new, tap: "other/tap") }
            }
            await manager.loadInstalledPackages()
            let safe = ["pinned", "batch", "cask"].contains(route)
            if safe {
                let rows = id.isCask ? manager.installedCasks : manager.installedFormulae
                expect(rows.map(\.id) == [id] && rows.first?.installation != nil && !manager.upgrades.wasRemoved(id),
                       "B1 no unverified placeholder \(route)")
                try writeReceipt(id.isCask ? meta : new, tap: "vendor/apps")
            }
            try files.removeItem(atPath: "gate-upgrade-active")
            let message = await task.value
            if safe {
                expect(message == nil && brew.isPinned(id) == (route != "batch") &&
                       (route != "batch" || manager.installedPackage(for: id)?.version == "2"), "B1 authorized completion \(route)")
            } else {
                expect(message?.contains("Pin version") == true && !commands().contains("\npin "), "B1 refuse \(route)")
            }
            if route == "removed" || route == "replacement" {
                if route == "replacement" { try files.removeItem(atPath: "Cellar/sample") }
                try files.moveItem(atPath: "old", toPath: "Cellar/sample")
            }
            for path in [new, "commands", "gate-formula", caskPin, formulaPin] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        // A failed link after extraction can leave the entire original rack
        // plus one new keg. Replacing even one old directory is different.
        for replaced in [false, true] {
            let manager = HomebrewManager()
            manager.brewVersion = "5.1.12"
            try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
            await manager.refreshSpecificPackages([tapped])
            for flag in ["gate-formula", "reject-upgrade"] { try Data().write(to: URL(fileURLWithPath: flag)) }
            try hold("upgrade")
            let task = Task { try await manager.upgradePackage(tapped, temporarilyUnpin: true) }
            try await waitForChild("upgrade")
            try files.createDirectory(atPath: new, withIntermediateDirectories: false)
            try writeReceipt(new, tap: "vendor/apps")
            if replaced {
                try files.moveItem(atPath: "Cellar/sample/1", toPath: "old")
                try files.copyItem(atPath: "old", toPath: "Cellar/sample/1")
            }
            try files.removeItem(atPath: "gate-upgrade-active")
            if case .failure(let error) = await task.result {
                expect(commands().hasSuffix("\npin --formula vendor/apps/sample\n") == !replaced &&
                       brew.isPinned(tapped) == !replaced && error.localizedDescription.contains("Exit status 23") &&
                       (error is HomebrewManager.PinRestoreError) == replaced, "BUG14 partial keg replaced \(replaced)")
            } else { expect(false, "BUG14 lost upgrade failure") }
            for path in ["old", new, "commands", "gate-formula", "reject-upgrade", formulaPin] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        for changed in [false, true] {
            let manager = HomebrewManager()
            await manager.refreshSpecificPackages([tapped])
            for flag in ["gate-formula", "reject-upgrade"] { try Data().write(to: URL(fileURLWithPath: flag)) }
            try hold("upgrade")
            let task = Task { try await manager.upgradePackage(tapped) }
            try await waitForChild("upgrade")
            try files.createDirectory(atPath: new, withIntermediateDirectories: false)
            try writeReceipt(new, tap: changed ? "other/tap" : "vendor/apps")
            try files.removeItem(atPath: "gate-upgrade-active")
            if case .failure(let error) = await task.result {
                expect((error is HomebrewInstallationChanged) == changed &&
                       error.localizedDescription.contains("Exit status 23") != changed &&
                       commands() == "upgrade --formula vendor/apps/sample\n", "Unpinned failed keg changed tap \(changed)")
            } else { expect(false, "Unpinned failed keg lost failure") }
            for path in [new, "commands", "gate-formula", "reject-upgrade"] { try files.removeItem(atPath: path) }
        }
        try pinSample()
        var refused = false
        do { try await brew.uninstallPackage(cask, ignoreDependencies: true, pinSupport: .typed) }
        catch HomebrewError.commandFailed { refused = true }
        expect(refused && commands().isEmpty && brew.isPinned(cask), "Pinned Cask dependency override")
        for path in [caskPin, "commands"] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
        for late in [false, true] {
            let manager = HomebrewManager()
            await manager.refreshSpecificPackages([cask])
            let first = manager.prepareUninstall(cask)!
            let retry = manager.prepareUninstall(cask, retrying: first)!
            if late { try hold("shell") } else { try pinSample() }
            var rejected = false
            let task = manager.startUninstall(retry) { id in
                try await brew.uninstallPackage(id, ignoreDependencies: true, pinSupport: .typed) {
                    manager.isCurrentUninstall(retry)
                }
            } completion: { if case .failure = $0 { rejected = true } }
            if late {
                try await waitForChild("shell")
                try pinSample()
                try files.removeItem(atPath: "gate-shell-active")
            }
            await task?.value
            expect(rejected && commands().isEmpty && brew.isPinned(cask) &&
                   manager.installedPackage(for: cask)?.isPinned == true && !manager.upgrades.isBusy(cask),
                   "Cask pinned after dependency confirmation, shell \(late)")
            for path in [caskPin, "commands"] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
        }
        try files.removeItem(atPath: receipt)
        try files.createDirectory(atPath: new, withIntermediateDirectories: false)
        try writeReceipt(new, tap: "homebrew/core")
        let manager = HomebrewManager()
        let updater = UpdateManager()
        await manager.loadInstalledPackages()
        let app = sampleApp(cask: "sample")
        VersionProbe.checked = []
        updater.updatesBySource[.homebrew] = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: true)
        expect(VersionProbe.checked.isEmpty && updater.updatesBySource[.homebrew]?.isEmpty == true,
               "BUG7 skip unverifiable casks and mixed taps before version lookup")
        expect(manager.allPackages.count == 2 && manager.allPackages.allSatisfy { !manager.canUpgradeInBatch($0.id) } &&
               updater.totalUpdateCount == 0, "M3 unverifiable installations excluded from Update All")
        AppState.shared.sortedApps = [app]
        for state in ["missing", "no tap", "restored"] {
            if state == "no tap" { try Data("{}".utf8).write(to: URL(fileURLWithPath: receipt)) }
            if state == "restored" { try writeReceipt(meta, tap: "vendor/apps") }
            VersionProbe.version = "1"
            VersionProbe.checked = []
            await updater.scanForUpdates()
            let valid = state == "restored"
            expect((updater.updatesBySource[.current] ?? []).map(\.appInfo.path) == (valid ? [app.path] : []) &&
                   VersionProbe.checked == (valid ? [cask] : []), "Current requires a verified scan: " + state)
        }
        VersionProbe.version = "2"
        AppState.shared.sortedApps = []
        try files.removeItem(atPath: new)
        try writeReceipt("Cellar/sample/1", tap: "homebrew/core")
        try writeReceipt(meta, tap: "vendor/apps")
        try await checkPinnedScan(expect)
        try await checkRetirement(expect)
        if failures > 0 { exit(1) }
    }

    static func checkPinnedScan(_ expect: (Bool, String) -> Void) async throws {
        let app = sampleApp(cask: "sample")
        AppState.shared.sortedApps = [app]
        defer { AppState.shared.sortedApps = [] }
        for stop in [false, true] {
            let updater = UpdateManager()
            let ids = stop ? [formula, cask] : [cask]
            VersionProbe.checked = []
            let offers = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: true)
            expect(Set(VersionProbe.checked) == [formula, cask], "BUG7 verified IDs reach version lookup")
            updater.updatesBySource[.homebrew] = ids.map { id in offers.first { $0.homebrewPackageID == id }! }
            if stop { try Data().write(to: URL(fileURLWithPath: "gate-formula")) }
            else { try Data().write(to: URL(fileURLWithPath: "reject-upgrade")) }
            try hold("upgrade")
            let batch = Task { await updater.updateAll(source: .homebrew) }
            try await waitForChild("upgrade")
            try pinSample()
            updater.removePinnedUpdates()
            if stop {
                expect(updater.updatesBySource[.homebrew]?.count == 2, "BUG6 keep pinned peer while reserved")
                HomebrewController.shared.cancelOperation()
            } else {
                await updater.scanForUpdates()
                expect(updater.updatesBySource[.homebrew]?.map(\.status) == [.downloading], "BUG5 keep active pinned row during scan")
                GlobalConsoleManager.shared.log = ""
            }
            try files.removeItem(atPath: "gate-upgrade-active")
            await batch.value
            let rows = updater.updatesBySource[.homebrew] ?? []
            expect((stop || GlobalConsoleManager.shared.log.contains("Exit status 23")) &&
                   rows.compactMap(\.homebrewPackageID) == (stop ? [formula] : []) &&
                   commands() == (stop ? "upgrade --formula sample\n" : "upgrade --cask vendor/apps/sample\n"),
                   "BUG5/6 retire after release Stop \(stop)")
            for path in [caskPin, "commands", "gate-formula", "reject-upgrade"] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
    }

    static func checkRetirement(_ expect: (Bool, String) -> Void) async throws {
        let app = sampleApp(cask: "sample")
        for route in ["Browse", "Updater"] {
            let manager = HomebrewManager()
            await manager.refreshSpecificPackages([formula, cask])
            let updater = UpdateManager()
            updater.observePins()
            let offers = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: true)
            updater.updatesBySource = [.homebrew: [formula, cask].map { id in offers.first { $0.homebrewPackageID == id }! },
                                      .sparkle: [SparkleUpdateChecker.offer(app)]]
            updater.lastScanDate = Date()
            try Data().write(to: URL(fileURLWithPath: "gate-formula"))
            try hold("upgrade")
            let task = Task {
                if route == "Browse" { _ = await manager.startBatchUpgrade([formula, cask])!.value }
                else { await updater.updateAll(source: .homebrew) }
            }
            try await waitForChild("upgrade")
            try files.moveItem(atPath: "Caskroom/sample", toPath: "old")
            await manager.loadInstalledPackages()
            HomebrewController.shared.cancelOperation()
            try files.removeItem(atPath: "gate-upgrade-active")
            await task.value
            expect(updater.updatesBySource[.homebrew]?.compactMap(\.homebrewPackageID) == [formula] &&
                   updater.updatesBySource[.sparkle]?.isEmpty == true && updater.lastScanDate == nil, "M1 removed peer retires \(route)")
            try files.moveItem(atPath: "old", toPath: "Caskroom/sample")
            for path in ["gate-formula", "commands"] { try files.removeItem(atPath: path) }
        }
        let target = home + "/Renamed.app"
        try files.createDirectory(atPath: target, withIntermediateDirectories: false)
        let old = sampleApp(cask: nil, name: "Renamed")
        try files.createSymbolicLink(atPath: "Caskroom/sample/1,42/Renamed.app", withDestinationPath: target)
        let manager = HomebrewManager()
        AppState.shared.sortedApps = [old]
        try pinSample()
        for scanned in [false, true] {
            if scanned { await manager.refreshSpecificPackages([cask]) }
            for source in [UpdateSource.sparkle, .appStore] {
                let updater = UpdateManager()
                let offer = SparkleUpdateChecker.offer(old, source: source)
                updater.updatesBySource[source] = [offer]
                var starts = 0
                updater.observeOtherSource = { _, _, _ in starts += 1 }
                await updater.updateApp(offer)
                await updater.updateSelectedApps()
                expect(starts == 0 && updater.updatesBySource[source]?.isEmpty == true,
                       "B2 pinned after external adoption \(source) scanned \(scanned)")
            }
        }
        let copy = sampleApp(cask: "sample", name: "Elsewhere/Renamed")
        let control = UpdateManager()
        let alternate = SparkleUpdateChecker.offer(copy, source: .appStore)
        control.updatesBySource[.appStore] = [alternate]
        var starts = 0
        control.observeOtherSource = { _, _, _ in starts += 1 }
        await control.updateApp(alternate)
        expect(starts == 1, "B2 verified link takes precedence over same-name copy")
        AppState.shared.sortedApps = []
        try files.removeItem(atPath: caskPin)
        try files.removeItem(atPath: target)
        let updater = UpdateManager()
        updater.observePins()
        let stale = SparkleUpdateChecker.offer(old)
        updater.updatesBySource = [.sparkle: [stale]]
        updater.lastScanDate = Date()
        let original = manager.installedPackage(for: cask)!.installation!
        try hold("uninstall")
        try Data().write(to: URL(fileURLWithPath: "remove-rack"))
        let zap = Task { try await NativeRemoval().filesZap(original) }
        try await waitForChild("uninstall")
        expect(updater.detailDisabled(stale), "M2 directory URL survives dangling link")
        try files.removeItem(atPath: "gate-uninstall-active")
        try await zap.value
        try files.moveItem(atPath: "retired", toPath: "Caskroom/sample")
        try files.removeItem(atPath: "remove-rack")
        expect(updater.lastScanDate == nil && updater.updatesBySource[.sparkle]?.isEmpty == true, "M2 notify before release")
        let peer = HomebrewPackageID(name: "other/tap/sample", isCask: true)
        let other = copy.path.brewBundleURL
        manager.upgrades.linkedCasks[other] = peer
        manager.removeInstalledPackage(cask)
        expect(manager.upgrades.linkedCasks == [other: peer] && !manager.upgrades.linkedTokens.contains(cask.fullName) &&
               manager.upgrades.linkedTokens.contains(peer.fullName), "BUG2 forget only removed installation")
        try pinSample()
        try files.createDirectory(atPath: target, withIntermediateDirectories: false)
        updater.updatesBySource[.sparkle] = [stale]
        updater.removePinnedUpdates()
        expect(updater.updatesBySource[.sparkle]?.count == 1, "BUG2 unrelated replacement path independent")
    }
}

// Only empty fixture directories are renamed. No system Trash, app or installer.
extension HomebrewController {
    func runCleanup() async throws {
        try (await HomebrewPinTests.commands() + "cleanup\n").write(toFile: "commands", atomically: true, encoding: .utf8)
    }
}
@MainActor class FileCallbacks {
    enum Page { case applications, files }
    enum DeleteType { case fullDelete, semiDelete }
    enum Style { case warning }
    var currentPage = Page.applications, currentView = Page.files
    var appState: FileCallbacks { self }
    var onMove: (([URL]) -> Bool)?
    var removed = false
    var trashError = false
    var isBrewCleanupInProgress = false
    var externalPaths: [URL] = []
    @Published var appInfo: AppInfo
    var selectedItems: Set<URL>
    var brew = true, confirmAlert = true
    var events: [String] = []
    var task: Task<Void, Never>?
    var confirm: (() -> Void)?
    var onStop: (() -> Void)?
    var finished = false
    init(_ app: AppInfo, _ path: URL) {
        appInfo = app
        selectedItems = [path]
        appInfo.fileSize[path] = 1
    }
    func showCustomAlert(enabled: Bool, title: String, message: String, style: Style, onOk: @escaping () -> Void) {
        confirm = onOk
    }
    func updateOnMain(_ f: () -> Void) { f() }
    func updateSortedFiles() {}
    func killApp(appId: String) async { events.append("stop"); onStop?() }
    func moveFilesToTrash(appState: FileCallbacks, at items: [URL]) -> Bool {
        events.append("move")
        if let onMove { return onMove(items) }
        for item in items where item.pathExtension == "app" {
            precondition(item.path == home + "/Editor.app")
            try! FileManager.default.moveItem(atPath: item.path, toPath: home + "/moved")
        }
        return true
    }
    func removeApp(appState: FileCallbacks, withPath: URL) async { removed = true }
    func processRemainingApps(appWasRemoved: Bool) async { finished = true }
}

extension HomebrewPinTests {
    static func checkLegacyFiles() async throws -> Int {
        var failures = 0
        let root = "Caskroom/sample"
        let link = root + "/1,42/Editor.app"
        let receipt = root + "/.metadata/INSTALL_RECEIPT.json"
        let definition = root + "/.metadata/1,42/123/Casks/sample.rb"
        let app = sampleApp(cask: "sample", name: "Editor")
        let folder = app.path.path
        let info = folder + "/Contents/Info.plist"
        let binary = folder + "/Contents/MacOS/Editor"
        let state = HomebrewOperations.shared
        state.upgrades.linkedCasks = [:]
        for route in ["missing", "no tap", "enabled", "invalid", "wrong id", "receipt lost", "receipt appeared",
                      "pinned", "temporary", "busy", "duplicate", "root", "link", "definition", "plist", "executable", "on stop"] {
            try files.createDirectory(atPath: folder + "/Contents/MacOS", withIntermediateDirectories: true)
            let plist = ["CFBundleIdentifier": route == "wrong id" ? "unrelated" : app.bundleIdentifier,
                         "CFBundleExecutable": "Editor", "CFBundleShortVersionString": "1"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: info))
            try Data("sample".utf8).write(to: URL(fileURLWithPath: binary))
            try files.createSymbolicLink(atPath: link, withDestinationPath: folder)
            if route != "receipt lost" { try files.removeItem(atPath: receipt) }
            if route == "no tap" || route == "invalid" {
                try Data((route == "invalid" ? "{" : "{}").utf8).write(to: URL(fileURLWithPath: receipt))
            }
            let view = FilesDriver(app, app.path)
            view.brew = route == "enabled"
            view.review()
            view.click()
            if route == "receipt lost" { try files.removeItem(atPath: receipt) }
            if route == "receipt appeared" { try writeReceipt(root + "/.metadata", tap: "vendor/apps") }
            if route == "pinned" { try pinSample() }
            if route == "temporary" { state.beginTemporaryUnpin(cask) }
            if route == "busy" { precondition(state.upgrades.startCommand(cask, upgrading: false)) }
            if route == "duplicate" { try files.createSymbolicLink(atPath: root + "/1,42/Two.app", withDestinationPath: folder) }
            if let path = ["root": root, "link": link, "definition": definition, "plist": info, "executable": binary][route] {
                try files.moveItem(atPath: path, toPath: "old")
                try files.copyItem(atPath: "old", toPath: path)
            }
            if route == "on stop" { view.onStop = { try! Data("other".utf8).write(to: URL(fileURLWithPath: binary)) } }
            view.confirm?()
            await view.task?.value
            if view.events.contains("move") { try await waitUntil { view.finished } }
            let allowed = route == "missing" || route == "no tap"
            let ok = view.events == (allowed ? ["stop", "move"] : route == "on stop" ? ["stop"] : []) &&
                commands().isEmpty && state.upgrades.appPaths.isEmpty
            print(ok ? "PASS" : "FAIL", "File only", route, view.events, commands().debugDescription)
            if !ok { failures += 1 }
            if route == "temporary" { state.endTemporaryUnpin(cask) }
            if route == "busy" { state.upgrades.endCommand(cask) }
            if route == "duplicate" { try files.removeItem(atPath: root + "/1,42/Two.app") }
            try files.removeItem(atPath: link)
            if route == "link" { try files.removeItem(atPath: "old") }
            for path in ["old", "moved", folder, "commands", caskPin] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
            try writeReceipt(root + "/.metadata", tap: "vendor/apps")
        }
        return failures
    }

    static func checkArtifacts() async throws -> Int {
        var failures = 0
        let root = "Caskroom/sample/1,42/"
        let receipt = URL(fileURLWithPath: "Caskroom/sample/.metadata/INSTALL_RECEIPT.json")
        let app = sampleApp(cask: "sample", name: "Editor")
        let correct = ["Editor.app"]
        let cases: [(String, Any)] = [
            ("flight", correct), ("number", correct), ("unknown", correct), ("absent", correct), ("empty", correct),
            ("wrong", ["Other.app"]), ("array", ["Editor.app", "Other.app"]), ("null", NSNull()),
            ("source", ["Other.app", ["target": "Editor.app"]]), ("target", ["Editor.app", ["target": "Other.app"]]),
            ("copy", ["Editor.app", ["target": home + "/Other/Editor.app"]]),
            ("path", ["Editor.app", ["target": "Other/Editor.app"]]), ("shell", correct),
            ("renamed", ["Source.app", ["target": "Editor.app"]]), ("nested", ["Sub/Editor.app"]),
            ("nested pin", ["Sub/Editor.app"]), ("absolute", ["Editor.app", ["target": app.path.path]])
        ]
        try files.createDirectory(atPath: root + "Sub", withIntermediateDirectories: false)
        for (route, value) in cases {
            let link = root + (route.hasPrefix("nested") ? "Sub/Editor.app" : route == "renamed" ? "Source.app" : "Editor.app")
            try files.createDirectory(at: app.path, withIntermediateDirectories: false)
            try files.createSymbolicLink(atPath: link, withDestinationPath: app.path.path)
            var json: [String: Any] = ["source": ["tap": "vendor/apps"], "uninstall_flight_blocks": route == "flight",
                                       "uninstall_artifacts": [["app": value]]]
            if route == "number" { json["uninstall_flight_blocks"] = 0 }
            if route == "unknown" { json["uninstall_flight_blocks"] = nil }
            if route == "absent" { json["uninstall_artifacts"] = nil }
            if route == "empty" { json["uninstall_artifacts"] = [[:]] }
            try JSONSerialization.data(withJSONObject: json).write(to: receipt)
            if route == "nested pin" { try pinSample() }
            let view = FilesDriver(app, app.path)
            view.review()
            view.click()
            if route == "shell" { try hold("shell") }
            view.confirm?()
            if route == "shell" {
                try await waitForChild("shell")
                json["uninstall_artifacts"] = [["app": ["Other.app"]]]
                try JSONSerialization.data(withJSONObject: json).write(to: receipt)
                try files.removeItem(atPath: "gate-shell-active")
            }
            await view.task?.value
            let sync = ["renamed", "nested", "absolute"].contains(route)
            let ok = commands() == (sync ? "uninstall --cask vendor/apps/sample\n" : "") &&
                view.events == (route == "nested pin" ? [] : ["stop", "move"])
            print(ok ? "PASS" : "FAIL", "Artifact", route, view.events, commands().debugDescription)
            if !ok { failures += 1 }
            try files.removeItem(atPath: link)
            for path in ["moved", app.path.path, "commands", caskPin] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        return failures
    }

    static func checkFileRemoval() async throws {
        var failures = 0
        let link = "Caskroom/sample/1,42/Editor.app"
        let receipt = "Caskroom/sample/.metadata/INSTALL_RECEIPT.json"
        let root = "Caskroom/sample"
        let brew = HomebrewController.shared
        try JSONSerialization.data(withJSONObject: ["explicit": ["appdir": home]])
            .write(to: URL(fileURLWithPath: root + "/.metadata/config.json"))
        try writeAppReceipt()
        for route in ["missing", "before click", "after confirm", "before move", "bundle", "changed link", "pinned",
                      "Sparkle", "busy after confirm", "independent", "copy", "ordinary", "wrapped", "verified"] {
            let wrapped = route == "wrapped"
            let folder = home + "/Editor.app"
            try files.createDirectory(atPath: folder + "/Wrapper/Inner.app", withIntermediateDirectories: true)
            let app = sampleApp(cask: route == "ordinary" ? nil : "sample",
                                name: wrapped ? "Editor.app/Wrapper/Inner" : "Editor", wrapped: wrapped)
            let selected = route == "independent" ? URL(fileURLWithPath: home + "/preferences") : URL(fileURLWithPath: folder)
            let target = ["copy", "ordinary"].contains(route) ? home + "/Other/Editor.app" : folder
            try files.createSymbolicLink(atPath: link, withDestinationPath: target)
            let view = FilesDriver(app, selected)
            let updater = UpdateManager()
            let offer = SparkleUpdateChecker.offer(sampleApp(cask: nil, name: "Editor"))
            updater.updatesBySource[.sparkle] = [offer]
            UpdateQueue.shared.pause = true
            if route == "missing" || route == "independent" { try files.moveItem(atPath: receipt, toPath: "saved") }
            if route == "pinned" { try pinSample() }
            func replace(_ path: String) throws {
                try files.moveItem(atPath: path, toPath: "old")
                try files.copyItem(atPath: "old", toPath: path)
            }
            view.review()
            if route == "before click" { try replace(root) }
            if route == "Sparkle" { await updater.updateApp(offer) }
            view.click()
            if route == "after confirm" { try replace(root) }
            if route == "busy after confirm" { await updater.updateApp(offer) }
            if route == "bundle" { try replace(folder) }
            if route == "changed link" {
                try files.removeItem(atPath: link)
                try files.createSymbolicLink(atPath: link, withDestinationPath: home + "/Other/Editor.app")
            }
            var occupied = false
            view.onStop = {
                occupied = HomebrewOperations.shared.upgrades.isBusy(cask) && updater.detailDisabled(offer)
                if route == "before move" { try! replace(root) }
            }
            view.confirm?()
            let valid = ["verified", "wrapped", "copy", "ordinary", "independent"].contains(route)
            // Intentional change: reviewed files authorize a plain sync only.
            let sync = route == "verified" || route == "wrapped"
            await view.task?.value
            if view.events.contains("move") { try await waitUntil { view.finished } }
            let expected = valid ? ["stop", "move"] : route == "before move" ? ["stop"] : []
            let ok = view.events == expected && (!sync || occupied) &&
                commands() == (sync ? "uninstall --cask vendor/apps/sample\n" : "")
            print(ok ? "PASS" : "FAIL", "Files", route, view.events, commands().debugDescription)
            if !ok { failures += 1 }
            if let op = UpdateQueue.shared.pending {
                op.complete(false, CancellationError())
                UpdateQueue.shared.pending = nil
                try await waitUntil { !updater.detailDisabled(offer) }
            }
            if files.fileExists(atPath: "saved") { try files.moveItem(atPath: "saved", toPath: receipt) }
            for item in ["commands", "old", "moved", folder, caskPin] where files.fileExists(atPath: item) {
                try files.removeItem(atPath: item)
            }
            try files.removeItem(atPath: link)
            precondition(!HomebrewOperations.shared.upgrades.isBusy(cask) && brew.installation(cask) != nil)
        }
        failures += try await checkLegacyFiles()
        failures += try await checkArtifacts()
        failures += try await checkFileSyncDiagnostics()
        failures += try await checkFileSync()
        if failures != 0 { exit(1) }
    }
}

extension HomebrewPinTests {
    // Exercise both installer boundaries and the real three-slot queue.
    static func checkTransfer() async throws -> Int {
        typealias Driver = SparkleUpdateDriver
        var failures = 0
        let state = HomebrewOperations.shared
        let manager = HomebrewManager()
        let moss = sampleApp(cask: "prism", name: "Moss")
        let old = "Caskroom/prism/1,42/Moss.app"
        let new = "Caskroom/lumen/1,42/Moss.app"
        let marker = "var/homebrew/pinned_casks/lumen"
        let blockers = ["One", "Two", "Three"].map { sampleApp(cask: nil, name: $0) }
        let prism = HomebrewPackageID(name: "prism", isCask: true)
        let lumen = HomebrewPackageID(name: "lumen", isCask: true)
        for route in ["single", "source", "all", "copy", "transfer", "stale", "free"] {
            let queued = ["transfer", "stale", "free"].contains(route)
            for variant in [false, true] {
                let reload = queued && variant
                let source: UpdateSource = !queued && variant ? .appStore : .sparkle
                let updater = UpdateManager()
                let offer = SparkleUpdateChecker.offer(moss, source: source)
                let realOwner = queued && route != "stale"
                if realOwner {
                    try files.copyItem(atPath: "Caskroom/lumen", toPath: "Caskroom/prism")
                    let folder = "Caskroom/prism/.metadata/1,42/123/Casks/"
                    try files.moveItem(atPath: folder + "lumen.rb", toPath: folder + "prism.rb")
                    try files.createSymbolicLink(atPath: old, withDestinationPath: moss.path.path)
                }
                func adopt() throws {
                    let target = route == "copy" ? home + "/Other/Moss.app" : moss.path.path
                    try files.createSymbolicLink(atPath: new, withDestinationPath: target)
                    if route != "free" {
                        try files.createSymbolicLink(atPath: marker, withDestinationPath: "../../../Caskroom/lumen/1,42")
                    }
                }
                AppState.shared.sortedApps = blockers + [moss]
                state.upgrades.linkedCasks = [:]
                Driver.started = []
                var stores = 0
                if source == .appStore { updater.observeOtherSource = { _, _, _ in stores += 1 } }
                if queued {
                    await manager.loadInstalledPackages()
                    updater.updatesBySource[.sparkle] = blockers.map { SparkleUpdateChecker.offer($0) } + [offer]
                    await updater.updateSelectedApps()
                    try await waitUntil { Driver.running.count == 3 }
                    precondition(UpdateQueue.shared.containsOperation(for: moss.bundleIdentifier) && !Driver.started.contains("prism"))
                    if realOwner {
                        precondition(state.upgrades.isBusy(prism) && state.upgrades.linkedCasks[moss.path.brewBundleURL] == prism)
                        try files.removeItem(atPath: old)
                    }
                    try adopt()
                    if reload {
                        await manager.loadInstalledPackages()
                        precondition(state.upgrades.linkedCasks[moss.path.brewBundleURL] == lumen)
                    }
                    Driver.running.removeValue(forKey: Driver.started.first!)!(false, CancellationError())
                } else {
                    try adopt()
                    updater.updatesBySource[source] = [offer]
                    if route == "all" { await updater.updateSelectedApps() }
                    else if route == "source" { await updater.updateAll(source: source) }
                    else { await updater.updateApp(offer) }
                }
                try await waitUntil { Driver.started.contains("prism") || !state.upgrades.claims([moss.path.brewBundleURL]) }
                for callback in Driver.running.values { callback(false, CancellationError()) }
                Driver.running = [:]
                try await waitUntil { state.upgrades.appPaths.isEmpty && !updater.isUpdatingAll }
                let allowed = route == "copy" || route == "free"
                let ok = (Driver.started.contains("prism") || stores == 1) == allowed &&
                    (allowed || updater.totalUpdateCount == (queued ? 3 : 0)) && state.upgrades.busyCasks.isEmpty && commands().isEmpty
                print(ok ? "PASS" : "FAIL", "Moss", route, source, "reload", reload, Driver.started, stores)
                if !ok { failures += 1 }
                if realOwner { try files.removeItem(atPath: "Caskroom/prism") }
                if route != "free" { try files.removeItem(atPath: marker) }
                try files.removeItem(atPath: new)
            }
        }
        return failures
    }

    static func checkSourceState(_ check: (Bool, String) -> Void) async throws {
        let state = HomebrewOperations.shared
        let link = "Caskroom/sample/1,42/Chosen.app"
        let plain = sampleApp(cask: nil, name: "Chosen")
        let adopted = sampleApp(cask: "sample", name: "Chosen")
        let peer = sampleApp(cask: nil, name: "Other/Chosen")
        let blockers = ["One", "Two", "Three"].map { SparkleUpdateChecker.offer(sampleApp(cask: nil, name: $0)) }
        typealias Driver = SparkleUpdateDriver
        for route in ["queued", "removed", "store", "store removal", "success"] {
            let updater = UpdateManager()
            updater.observePins()
            let sparkle = route == "queued" || route == "removed"
            let source: UpdateSource = sparkle ? .sparkle : .appStore
            let target = SparkleUpdateChecker.offer(plain, source: source)
            AppState.shared.sortedApps = [plain]
            Driver.started = []
            precondition(state.upgrades.linkedCasks.isEmpty)
            updater.pauseStore = true
            updater.failStore = route != "success"
            updater.updatesBySource[source] = (sparkle ? blockers : []) + [target]
            let work = Task { await updater.updateAll(source: source) }
            try await waitUntil { sparkle ? Driver.running.count == 3 :
                updater.storeGate != nil && updater.updatesBySource[source]?.first?.progress == 0.45 }
            precondition(state.upgrades.claims([plain.path.brewBundleURL]) && !state.upgrades.isBusy(cask))
            try files.createSymbolicLink(atPath: link, withDestinationPath: plain.path.path)
            AppState.shared.sortedApps = [adopted]
            await updater.scanIfNeeded(sources: [.homebrew])
            let brew = updater.updatesBySource[.homebrew]!.first!
            check(updater.detailDisabled(brew) && updater.totalUpdateCount == 0 && updater.toolbarDisabled(),
                  "T06 occupied path before Browse \(route)")
            await updater.updateApp(brew)
            await updater.updateAll(source: .homebrew)
            await updater.updateSelectedApps()
            let removed = route == "removed" || route == "store removal"
            if removed { state.installationChanged.send(cask) }
            let live = updater.updatesBySource[source]?.first { $0.id == target.id }
            check(commands().isEmpty && live?.status == .downloading && (sparkle || live?.progress == 0.45),
                  "T06 progress retained \(route)")
            if sparkle {
                Driver.running.removeValue(forKey: Driver.started.first!)!(false, CancellationError())
                try await waitUntil { Driver.started.count == 4 || !state.upgrades.claims([plain.path.brewBundleURL]) }
                check(Driver.started.contains("Chosen") == !removed, "T06 dispatch \(route)")
                Driver.running.removeValue(forKey: "Chosen")?(true, nil)
                for callback in Driver.running.values { callback(false, CancellationError()) }
                Driver.running = [:]
            } else {
                updater.storeGate?.resume()
            }
            await work.value
            try await waitUntil { state.upgrades.appPaths.isEmpty }
            if !sparkle && updater.failStore {
                check(updater.updatesBySource[source]?.first?.status == .failed("Store interrupted") &&
                      (removed || updater.canStartUpdate(brew)), "T06b failure and eligibility \(route)")
            } else {
                check(updater.updatesBySource[.homebrew]?.isEmpty == true &&
                      updater.updatesBySource[source]?.contains(target) == false, "T06 retire stale offers \(route)")
            }
            try files.removeItem(atPath: link)
        }

        // The link appears after the shell was reserved. A busy path cannot
        // stand in for a changed installation, or consume an existing retry.
        let updater = UpdateManager()
        updater.observePins()
        let lease = UUID()
        await updater.scanForUpdates()
        var retry = updater.updatesBySource[.homebrew]!.first!
        retry.status = .failed("original diagnostic")
        updater.updatesBySource[.homebrew] = [retry]
        try hold("shell")
        let task = Task { await updater.updateApp(retry) }
        try await waitForChild("shell")
        try files.createSymbolicLink(atPath: link, withDestinationPath: plain.path.path)
        state.upgrades.appPaths[lease] = [plain.path.brewBundleURL]
        try files.removeItem(atPath: "gate-shell-active")
        await task.value
        check(commands().isEmpty && updater.updatesBySource[.homebrew]?.first?.status == retry.status &&
              !updater.canStartUpdate(retry) && updater.lastScanDate != nil, "T06 busy at dispatch preserves retry")
        state.upgrades.appPaths[lease] = [peer.path.brewBundleURL]
        check(updater.totalUpdateCount == 1, "T06 same filename elsewhere")
        state.upgrades.appPaths[lease] = nil
        try files.removeItem(atPath: link)
    }

    static func checkCurrentSources(_ check: (Bool, String) -> Void) async throws {
        let verified = sampleApp(cask: "sample")
        let store = sampleApp(cask: "unknown-store", name: "Store", store: true)
        let stale = sampleApp(cask: "unknown", name: "Unknown")
        let skipped = sampleApp(cask: nil, name: "UnknownFeed")
        AppState.shared.sortedApps = [verified, store, stale, skipped]
        let updater = UpdateManager()
        func current() -> Set<URL> { Set(updater.updatesBySource[.current, default: []].map(\.appInfo.path)) }
        VersionProbe.version = "current"
        SparkleUpdateChecker.offers = []
        AppStoreUpdateChecker.offers = []
        await updater.scanIfNeeded()
        check(current() == [verified.path], "T07 only checked Brew app")
        let before = updater.updatesBySource[.current]?.first { $0.appInfo.path == verified.path }?.id
        VersionProbe.checked = []
        // A reload creates a fresh AppInfo UUID even for an unchanged bundle.
        AppState.shared.sortedApps[0] = sampleApp(cask: "sample")
        updater.checkSparkle = true
        updater.includeSparklePreReleases = true
        await updater.scanIfNeeded(sources: [.sparkle])
        check(current() == [verified.path] && VersionProbe.checked.isEmpty &&
              updater.updatesBySource[.current]?.first?.id == before, "T07 selective prerelease retains Brew")
        updater.checkAppStore = true
        AppStoreUpdateChecker.current = [store.path]
        let calls = SparkleUpdateChecker.checks
        await updater.scanIfNeeded(sources: [.appStore])
        check(current() == [verified.path, store.path] && VersionProbe.checked.isEmpty && SparkleUpdateChecker.checks == calls,
              "T07 selective Store retains Brew and adds verified Store")
        updater.checkHomebrew = false
        SparkleUpdateChecker.current = [verified.path]
        await updater.scanForUpdates()
        check(current() == [verified.path, store.path] && VersionProbe.checked.isEmpty, "T07 Homebrew off")
        let storeChecks = AppStoreUpdateChecker.checks
        SparkleUpdateChecker.current = []
        SparkleUpdateChecker.offers = [SparkleUpdateChecker.offer(verified)]
        await updater.scanIfNeeded(sources: [.sparkle])
        check(current() == [store.path] && updater.totalUpdateCount == 1, "T07 new offer replaces Current")
        SparkleUpdateChecker.offers = []
        await updater.scanIfNeeded(sources: [.sparkle])
        check(current() == [store.path] && storeChecks == AppStoreUpdateChecker.checks, "T07 no result does not mean current")
        updater.checkHomebrew = true
        updater.checkSparkle = false
        updater.checkAppStore = false
        VersionProbe.version = ""
        await updater.scanForUpdates()
        check(current().isEmpty && VersionProbe.checked.contains(cask), "T07 unverifiable version")
        VersionProbe.version = "2"
        SparkleUpdateChecker.offers = nil
        AppStoreUpdateChecker.current = []
        AppState.shared.sortedApps = []
    }

    static func checkPartialCurrent(_ check: (Bool, String) -> Void) async throws {
        let beta = sampleApp(cask: nil, name: "Beta")
        let error = sampleApp(cask: nil, name: "Error")
        let fresh = sampleApp(cask: nil, name: "Fresh")
        let both = sampleApp(cask: "sample")
        let store = sampleApp(cask: nil, name: "Store", store: true)
        let other = sampleApp(cask: nil, name: "Other", store: true)
        AppState.shared.sortedApps = [beta, error, fresh, both, store, other]
        defer {
            AppState.shared.sortedApps = []
            SparkleUpdateChecker.current = []
            SparkleUpdateChecker.offers = nil
            SparkleUpdateChecker.duringCheck = nil
            AppStoreUpdateChecker.current = []
            AppStoreUpdateChecker.offers = []
            VersionProbe.version = "2"
        }
        let updater = UpdateManager()
        updater.observePins()
        updater.checkSparkle = true
        updater.checkAppStore = true
        func row(_ app: AppInfo) -> UpdateableApp? {
            updater.updatesBySource[.current]?.first { $0.appInfo.path == app.path }
        }

        // A selective check can be the very first scan of the session.
        VersionProbe.checked = []
        let initialStore = AppStoreUpdateChecker.checks
        SparkleUpdateChecker.offers = []
        SparkleUpdateChecker.current = [beta.path, error.path, both.path]
        await updater.scanIfNeeded(sources: [.sparkle])
        check(row(beta)?.currentSources == [.sparkle] && row(both)?.currentSources == [.sparkle] &&
              row(fresh) == nil && updater.lastScanDate == nil && VersionProbe.checked.isEmpty &&
              AppStoreUpdateChecker.checks == initialStore, "T07d first selective scan records only its own comparisons")

        VersionProbe.version = "current"
        AppStoreUpdateChecker.current = [store.path]
        let update = SparkleUpdateChecker.offer(other, source: .appStore)
        AppStoreUpdateChecker.offers = [update]
        await updater.scanIfNeeded()
        let original = row(both)?.id
        check(row(both)?.currentSources == [.homebrew, .sparkle] && row(store) != nil &&
              row(beta) != nil && row(error) != nil && row(fresh) == nil && updater.lastScanDate != nil,
              "T07d first full scan records both sources")

        // A successful update invalidates the full scan, not every other row.
        await updater.updateApp(update)
        precondition(updater.lastScanDate == nil && updater.refreshed == 1)
        VersionProbe.checked = []
        let storeChecks = AppStoreUpdateChecker.checks
        updater.includeSparklePreReleases = true
        SparkleUpdateChecker.current = [fresh.path]
        SparkleUpdateChecker.offers = [SparkleUpdateChecker.offer(beta)]
        await updater.scanIfNeeded(sources: [.sparkle])
        check(updater.updatesBySource[.sparkle]?.first?.appInfo.path == beta.path && row(beta) == nil,
              "T07d new offer displaces Current")
        check(row(error) == nil && row(fresh)?.currentSources == [.sparkle], "T07d error expires and new proof appears")
        check(row(both)?.currentSources == [.homebrew] && row(both)?.id == original && row(store) != nil &&
              AppStoreUpdateChecker.checks == storeChecks && VersionProbe.checked.isEmpty && updater.lastScanDate == nil,
              "T07d retain only unrelated proof without a second lookup")

        // A pin notification on an unrelated formula has the same cache effect.
        await updater.scanIfNeeded()
        precondition(updater.lastScanDate != nil)
        NotificationCenter.default.post(name: .homebrewPinsChanged, object: Set([formula]))
        precondition(updater.lastScanDate == nil)
        VersionProbe.checked = []
        let sparkleChecks = SparkleUpdateChecker.checks
        AppStoreUpdateChecker.offers = []
        AppStoreUpdateChecker.current = [other.path]
        await updater.scanIfNeeded(sources: [.appStore])
        check(row(store) == nil && row(other)?.currentSources == [.appStore] && row(fresh) != nil &&
              row(beta) == nil && row(both) != nil && updater.lastScanDate == nil &&
              SparkleUpdateChecker.checks == sparkleChecks && VersionProbe.checked.isEmpty,
              "T07d selective Store after unrelated pin leaves full scan due")

        // A suspended checker cannot restore stale membership or a disabled source.
        SparkleUpdateChecker.current = [beta.path, fresh.path, both.path, error.path]
        SparkleUpdateChecker.offers = []
        SparkleUpdateChecker.duringCheck = {
            updater.checkAppStore = false
            AppState.shared.sortedApps = [sampleApp(cask: "replacement", name: "Beta"), both, error, store, other]
            try! pinSample()
            NotificationCenter.default.post(name: .homebrewPinsChanged, object: Set([cask]))
        }
        await updater.scanIfNeeded(sources: [.sparkle])
        check(row(beta) == nil && row(fresh) == nil && row(both) == nil && row(other) == nil &&
              row(error)?.currentSources == [.sparkle] && updater.lastScanDate == nil && VersionProbe.checked.isEmpty,
              "T07d reject concurrent replacement, removal, pin and disabled Store")
        try files.removeItem(atPath: caskPin)
    }

    static func checkQueuedDrivers() async throws {
        var failures = 0
        func check(_ ok: Bool, _ label: String) {
            print(ok ? "PASS" : "FAIL", label)
            if !ok { failures += 1 }
        }
        try await checkSourceState(check)
        try await checkCurrentSources(check)
        try await checkPartialCurrent(check)
        let names = ["amber", "cedar", "lumen", "moss"]
        let apps = names.map { sampleApp(cask: $0, name: $0) }
        AppState.shared.sortedApps = apps
        let state = HomebrewOperations.shared
        typealias Driver = SparkleUpdateDriver
        for app in apps {
            let root = "Caskroom/" + app.cask!
            try files.copyItem(atPath: "Caskroom/sample", toPath: root)
            try writeReceipt(root + "/.metadata", tap: "homebrew/cask")
            let metadata = root + "/.metadata/1,42/123/Casks/"
            try files.moveItem(atPath: metadata + "sample.rb", toPath: metadata + app.cask! + ".rb")
            try files.createSymbolicLink(atPath: root + "/1,42/Editor.app", withDestinationPath: app.path.path)
        }
        for mode in ["new pin", "normal", "cancel"] {
            Driver.started = []
            let updater = UpdateManager()
            updater.updatesBySource = [.sparkle: apps.map { SparkleUpdateChecker.offer($0) }]
            GlobalConsoleManager.shared.log = ""
            await updater.updateSelectedApps()
            try await waitUntil { Driver.running.count == 3 }
            let queued = apps.first { !Driver.started.contains($0.cask!) }!
            let token = queued.cask!
            let id = HomebrewPackageID(name: token, isCask: true)
            precondition(UpdateQueue.shared.containsOperation(for: queued.bundleIdentifier) && state.upgrades.isBusy(id))
            let marker = "var/homebrew/pinned_casks/" + token
            if mode == "new pin" {
                try files.createSymbolicLink(atPath: marker, withDestinationPath: "../../../Caskroom/" + token + "/1,42")
            }
            if mode == "cancel" { UpdateQueue.shared.cancelAll() }
            Driver.running.removeValue(forKey: Driver.started.first!)!(false, CancellationError())
            try await waitUntil { Driver.started.count == 4 || !state.upgrades.isBusy(id) }
            let stillHeld = Driver.running.keys.allSatisfy { state.upgrades.isBusy(HomebrewPackageID(name: $0, isCask: true)) }
            for callback in Driver.running.values { callback(false, CancellationError()) }
            Driver.running = [:]
            try await waitUntil { !updater.isUpdatingAll && apps.allSatisfy {
                !UpdateQueue.shared.containsOperation(for: $0.bundleIdentifier)
            } }
            let ok = stillHeld && Driver.started.count == (mode == "normal" ? 4 : 3) &&
                names.allSatisfy { !state.upgrades.isBusy(HomebrewPackageID(name: $0, isCask: true)) } &&
                updater.totalUpdateCount == (mode == "new pin" ? 3 : 4) &&
                !GlobalConsoleManager.shared.log.contains("Failed to update") &&
                !GlobalConsoleManager.shared.log.contains("Successfully updated")
            print(ok ? "PASS" : "FAIL", "Sparkle queued", mode, "waiting", token, "started", Driver.started)
            if !ok { failures += 1 }
            if mode == "new pin" { try files.removeItem(atPath: marker) }
        }
        // No token, Browse snapshot or matching filename. Adopt only after
        // all three driver slots are occupied and the fourth app is queued.
        let unknown = names.map { sampleApp(cask: nil, name: "New " + $0) }
        AppState.shared.sortedApps = unknown
        let link = "Caskroom/sample/1,42/Chosen.app"
        for samePath in [false, true] {
            Driver.started = []
            let updater = UpdateManager()
            updater.updatesBySource[.sparkle] = unknown.map { SparkleUpdateChecker.offer($0) }
            await updater.updateSelectedApps()
            try await waitUntil { Driver.running.count == 3 }
            let tail = unknown.first { !Driver.started.contains($0.path.deletingPathExtension().lastPathComponent) }!
            let path = samePath ? tail.path : tail.path.deletingLastPathComponent().appendingPathComponent("Other").appendingPathComponent(tail.path.lastPathComponent)
            try files.createSymbolicLink(atPath: link, withDestinationPath: path.path)
            try pinSample()
            Driver.running.removeValue(forKey: Driver.started.first!)!(false, CancellationError())
            try await waitUntil { Driver.started.count == 4 || !state.upgrades.claims([tail.path.brewBundleURL]) }
            for callback in Driver.running.values { callback(false, CancellationError()) }
            Driver.running = [:]
            try await waitUntil { state.upgrades.appPaths.isEmpty && !updater.isUpdatingAll }
            let ok = Driver.started.count == (samePath ? 3 : 4) && updater.totalUpdateCount == (samePath ? 3 : 4)
            print(ok ? "PASS" : "FAIL", "BUG1 queue late adoption same path", samePath, Driver.started)
            if !ok { failures += 1 }
            for file in [link, caskPin] { try files.removeItem(atPath: file) }
        }
        failures += try await checkTransfer()
        if failures != 0 { exit(1) }
    }
}

extension HomebrewPinTests {
    static func checkFileSyncDiagnostics() async throws -> Int {
        var failures = 0
        let link = "Caskroom/sample/1,42/Editor.app"
        let receipt = URL(fileURLWithPath: "Caskroom/sample/.metadata/INSTALL_RECEIPT.json")
        let operations = HomebrewOperations.shared
        for route in ["app", "directory", "multiline", "intact", "replacement", "nonzero", "diagnostic", "dependency",
                      "bare dependency", "colon path", "inline path", "plain error", "mixed", "noise"] {
            let name = route == "directory" ? "Error Logs/Editor" :
                (route.hasSuffix("path") ? "Slot/Error: Logs/ErrorTracker" : "ErrorTracker")
            let app = sampleApp(cask: "sample", name: name)
            try files.createDirectory(at: app.path, withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: link, withDestinationPath: app.path.path)
            let artifact: [Any] = ["Editor.app", ["target": app.path.path]]
            let json: [String: Any] = ["tap": "vendor/apps", "uninstall_flight_blocks": false,
                                       "uninstall_artifacts": [["app": artifact]]]
            try JSONSerialization.data(withJSONObject: json).write(to: receipt)
            var message = "Warning: It seems there is no App at '\(app.path.path)'; not moving.\n"
            let success = ["app", "directory", "multiline", "colon path", "inline path", "noise"].contains(route)
            let deleted = success || route == "plain error" || route == "mixed"
            if deleted { try Data().write(to: URL(fileURLWithPath: "remove-rack")) }
            if route == "replacement" { try Data().write(to: URL(fileURLWithPath: "replace-rack")) }
            if route == "multiline" || route == "colon path" { message = "Warning: Skipped files:\n  \(app.path.path)\n" }
            if route == "plain error" { message += "Error removing item\n" }
            if route == "mixed" { message += "\t/Slot/Error: Logs/Editor.app\r\n\tError: removal failed\r\n" }
            if route == "noise" { message += "  Error Logs/Editor.app\nWarning: Error reporting is disabled\n" }
            let manager = HomebrewManager()
            await manager.refreshSpecificPackages([cask])
            if route == "diagnostic" { message += "  Error: removal failed\n" }
            if route.hasSuffix("dependency") {
                if route == "dependency" { message += "Error: " }
                message += "Refusing to uninstall sample because it is required by helper, which is installed\n"
            }
            if route == "nonzero" { try Data().write(to: URL(fileURLWithPath: "interrupt-uninstall")) }
            try Data(message.utf8).write(to: URL(fileURLWithPath: "uninstall-stderr"))
            var notices = [HomebrewPackageID]()
            let observation = operations.installationChanged.sink { notices.append($0) }
            var paths = [Set<URL>]()
            let removals = operations.removedBundlePaths.sink { paths.append($0) }
            let updater = UpdateManager()
            updater.observePins()
            updater.updatesBySource[.sparkle] = [SparkleUpdateChecker.offer(app)]
            let view = FilesDriver(app, app.path)
            view.onMove = { items in
                precondition(items == [app.path])
                try! files.moveItem(atPath: app.path.path, toPath: "moved")
                return true
            }
            GlobalConsoleManager.shared.log = ""
            view.review()
            view.click()
            view.confirm?()
            await view.task?.value
            observation.cancel()
            removals.cancel()
            let detail = GlobalConsoleManager.shared.log
            let ok = view.removed && files.fileExists(atPath: "moved") && view.events == ["stop", "move"] &&
                commands() == "uninstall --cask vendor/apps/sample\n" && notices == (success ? [cask] : []) &&
                paths == (success ? [[app.path.brewBundleURL]] : []) &&
                updater.updatesBySource[.sparkle]?.isEmpty == success && detail.contains("✗ Homebrew") != success &&
                (!["diagnostic", "mixed"].contains(route) || detail.contains("removal failed")) &&
                (route != "plain error" || detail.contains("Error removing item")) &&
                (!route.hasSuffix("dependency") || detail.contains("required by: helper")) && !operations.upgrades.isBusy(cask)
            print(ok ? "PASS" : "FAIL", "File sync warning", route, notices.count, commands().debugDescription)
            if !ok { failures += 1 }
            if route == "replacement" {
                let current = HomebrewController.shared.installation(cask)
                let kept = current != nil && current != manager.installedPackage(for: cask)?.installation &&
                    operations.upgrades.linkedCasks[app.path.brewBundleURL] == cask
                print(kept ? "PASS" : "FAIL", "F6 keep new rack on ordinary sync")
                if !kept { failures += 1 }
                try files.removeItem(atPath: "retired")
                try files.removeItem(atPath: "replace-rack")
            }
            if success {
                let cleared = operations.upgrades.linkedCasks[app.path.brewBundleURL] == nil
                print(cleared ? "PASS" : "FAIL", "F6 clear obsolete link", route)
                if !cleared { failures += 1 }
            }
            if deleted {
                try files.moveItem(atPath: "retired", toPath: "Caskroom/sample")
                try files.removeItem(atPath: "remove-rack")
            }
            try files.removeItem(atPath: link)
            for path in ["moved", "commands", "uninstall-stderr", "interrupt-uninstall"] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        return failures
    }

    static func writeAppReceipt() throws {
        let data = #"{"tap":"vendor/apps","uninstall_flight_blocks":false,"uninstall_artifacts":[{"app":["Editor.app"]}]}"#
        try Data(data.utf8).write(to: URL(fileURLWithPath: "Caskroom/sample/.metadata/INSTALL_RECEIPT.json"))
    }

    static func checkFileSync() async throws -> Int {
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "PASS" : "FAIL", "File sync", name, commands().debugDescription)
            if !ok { failures += 1 }
        }
        let link = "Caskroom/sample/1,42/Editor.app"
        let bundle = home + "/Editor.app"
        let data = URL(fileURLWithPath: home + "/unchecked.plist")
        try Data("untouched".utf8).write(to: data)
        let manager = HomebrewManager()
        for route in ["unchecked", "no token", "failed", "silent skip", "failed after move", "reinstalled",
                      "new during shell", "pin during shell", "other bundle", "other link", "reject", "private tmp",
                      "uninstall hook", "zap stanza", "cleanup off"] {
            try files.createDirectory(atPath: bundle, withIntermediateDirectories: false)
            if route == "uninstall hook" || route == "zap stanza" {
                let key = route == "uninstall hook" ? "uninstall" : "zap"
                let receipt = #"{"tap":"vendor/apps","uninstall_flight_blocks":false,"uninstall_artifacts":[{"app":["Editor.app"]},{"\#(key)":[{"delete":"unchecked.plist"}]}]}"#
                try Data(receipt.utf8).write(to: URL(fileURLWithPath: "Caskroom/sample/.metadata/INSTALL_RECEIPT.json"))
            } else { try writeAppReceipt() }
            let destination = route == "private tmp" ? "/private" + bundle : bundle
            try files.createSymbolicLink(atPath: link, withDestinationPath: destination)
            let extra = "Caskroom/sample/1,42/Another.app"
            if route == "other bundle" {
                try files.createSymbolicLink(atPath: extra, withDestinationPath: home + "/Another.app")
            }
            if route == "reject" { try Data().write(to: URL(fileURLWithPath: "reject-uninstall")) }
            await manager.refreshSpecificPackages([cask])
            let app = sampleApp(cask: route == "no token" ? nil : "sample", name: "Editor")
            let view = FilesDriver(app, app.path)
            view.brew = route != "cleanup off"
            view.appInfo.fileSize[data] = 9 // Explicitly unchecked
            view.onMove = { items in
                precondition(items == [app.path])
                if route == "failed" || route == "silent skip" { return route != "failed" }
                try! files.moveItem(atPath: bundle, toPath: home + "/moved")
                if route == "reinstalled" { try! files.createDirectory(atPath: bundle, withIntermediateDirectories: false) }
                if route == "other link" {
                    try! files.removeItem(atPath: link)
                    try! files.createSymbolicLink(atPath: link, withDestinationPath: home + "/Elsewhere/Editor.app")
                }
                return route != "failed after move"
            }
            GlobalConsoleManager.shared.log = ""
            view.review()
            view.click()
            let shell = route.hasSuffix("during shell")
            if shell { try hold("shell") }
            view.confirm?()
            if shell {
                try await waitForChild("shell")
                if route == "pin during shell" { try pinSample() }
                else { try files.createDirectory(atPath: bundle, withIntermediateDirectories: false) }
                try files.removeItem(atPath: "gate-shell-active")
            }
            await view.task?.value
            let dispatch = ["unchecked", "no token", "private tmp", "reject", "zap stanza"].contains(route)
            let failedMove = ["failed", "silent skip", "failed after move", "reinstalled"].contains(route)
            let detail = GlobalConsoleManager.shared.log
            let ok = commands() == (dispatch ? "uninstall --cask vendor/apps/sample\n" : "") &&
                (!failedMove || (view.trashError && !view.removed)) &&
                (!dispatch || view.removed) &&
                (!["other bundle", "uninstall hook"].contains(route) || detail.contains("✗ Homebrew")) &&
                (route != "reject" || detail.contains("Exit status 23")) &&
                (try? String(contentsOf: data)) == "untouched" && !manager.upgrades.isBusy(cask)
            check(ok, route)
            for path in [link, extra, caskPin] where (try? files.destinationOfSymbolicLink(atPath: path)) != nil {
                try files.removeItem(atPath: path)
            }
            for path in [bundle, "moved", "commands", "reject-uninstall"] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        // Prove identity across actual dangling links under both Darwin aliases.
        for base in [home, "/var/tmp/pear-pins-" + UUID().uuidString] {
            let temporary = base != home
            if temporary { try files.createDirectory(atPath: base, withIntermediateDirectories: false) }
            defer { if temporary { try? files.removeItem(atPath: base) } }
            let name = base + "/Files One.app"
            try files.createDirectory(atPath: name, withIntermediateDirectories: false)
            try files.createSymbolicLink(atPath: link, withDestinationPath: "/private" + name)
            let brew = HomebrewController.shared
            let before = brew.caskBundlePaths(cask)
            try files.moveItem(atPath: name, toPath: base + "/moved.app")
            let after = brew.caskBundlePaths(cask)
            check(before == [URL(fileURLWithPath: name, isDirectory: true)] && before == after &&
                  !after.contains(URL(fileURLWithPath: base + "/Elsewhere/Files One.app").brewBundleURL),
                  temporary ? "var alias" : "tmp alias")
            try files.removeItem(atPath: link)
            try files.removeItem(atPath: base + "/moved.app")
        }
        let loose = sampleApp(cask: nil, name: "Editor", wrapped: true)
        check(HomebrewController.removalPaths(for: loose) == [loose.path.brewBundleURL], "BUG10 no parent for outer app")
        for route in ["late pin", "pin on stop", "different path", "adopt", "refresh", "adopt after click", "old confirmation"] {
            HomebrewOperations.shared.upgrades.linkedCasks = [:]
            try files.createDirectory(atPath: bundle, withIntermediateDirectories: false)
            let app = sampleApp(cask: route == "refresh" || route == "old confirmation" ? "sample" : nil, name: "Editor")
            let target = route == "different path" ? home + "/Elsewhere/Editor.app" : bundle
            try files.createSymbolicLink(atPath: link, withDestinationPath: target)
            let view = FilesDriver(app, app.path)
            view.review()
            view.observeReview()
            let stale = route == "old confirmation" || route == "adopt after click"
            if stale { view.click() }
            if route == "adopt" || route == "adopt after click" {
                view.appInfo = sampleApp(cask: "sample", name: "Editor", id: app.id)
                view.appInfo.fileSize[app.path] = 1
            } else if route == "refresh" || route == "old confirmation" {
                try files.moveItem(atPath: bundle, toPath: "before")
                try files.createDirectory(atPath: bundle, withIntermediateDirectories: false)
                let original = view.appInfo
                view.appInfo = sampleApp(cask: nil, name: "Empty")
                view.appInfo = original
            }
            if !stale { view.click() }
            if route == "late pin" || route == "different path" { try pinSample() }
            if route == "pin on stop" { view.onStop = { try! pinSample() } }
            view.confirm?()
            await view.task?.value
            let sync = ["refresh", "adopt"].contains(route)
            let expectMove = sync || route == "different path"
            let expected = expectMove ? ["stop", "move"] : route == "pin on stop" ? ["stop"] : []
            check(view.events == expected && commands() == (sync ? "uninstall --cask vendor/apps/sample\n" : "") &&
                  HomebrewOperations.shared.upgrades.appPaths.isEmpty, "BUG8/9 " + route)
            try files.removeItem(atPath: link)
            for path in ["before", "moved", bundle, "commands", caskPin] where files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        for source in [UpdateSource.sparkle, .appStore] {
            let updater = UpdateManager()
            let app = sampleApp(cask: "sample")
            let offer = SparkleUpdateChecker.offer(app, source: source)
            updater.updatesBySource[source] = [offer]
            UpdateQueue.shared.pause = true
            updater.pauseStore = true
            let task = Task { await updater.updateApp(offer) }
            try await waitUntil { updater.storeGate != nil || UpdateQueue.shared.pending != nil }
            try pinSample()
            await updater.publish(source, [])
            check(updater.updatesBySource[source]?.map(\.status) == [.downloading], "BUG5 active \(source)")
            updater.storeGate?.resume()
            if let op = UpdateQueue.shared.pending {
                op.complete(false, CancellationError())
                UpdateQueue.shared.pending = nil
            }
            UpdateQueue.shared.pause = false
            await task.value
            try await waitUntil { HomebrewOperations.shared.upgrades.appPaths.isEmpty }
            check(updater.updatesBySource[source]?.isEmpty == true, "BUG5 released \(source)")
            try files.removeItem(atPath: caskPin)
        }
        // Explicit Browse removal keeps its original flags and pin guard.
        try pinSample()
        try? await NativeRemoval().zap(cask)
        check(commands().isEmpty && HomebrewController.shared.isPinned(cask), "explicit zap pinned")
        try files.removeItem(atPath: caskPin)
        try await NativeRemoval().zap(cask)
        check(commands() == "uninstall --cask --zap --force vendor/apps/sample\n", "explicit zap")
        return failures
    }
}

extension HomebrewPinTests {
    static func checkBoundaries() async throws {
        var failures = 0
        func check(_ ok: Bool, _ label: String) {
            print(ok ? "PASS" : "FAIL", label)
            if !ok { failures += 1 }
        }
        try JSONSerialization.data(withJSONObject: ["explicit": ["appdir": home]])
            .write(to: URL(fileURLWithPath: "Caskroom/sample/.metadata/config.json"))
        try await checkMissingApps(check)
        try await checkLinkedCopies(check)
        try await checkIncompleteScans(check)
        if failures != 0 { exit(1) }
    }

    static func checkMissingApps(_ check: (Bool, String) -> Void) async throws {
        typealias Feed = SparkleUpdateChecker
        typealias Driver = SparkleUpdateDriver
        let state = HomebrewOperations.shared
        let link = "Caskroom/sample/1,42/Editor.app"
        let copy = sampleApp(cask: nil, name: "Other/Editor", identifier: "invalid.example.Editor")
        for route in ["failed", "skipped", "disabled", "late"] {
            let app = sampleApp(cask: "sample", name: "Editor", auto: true)
            try files.createSymbolicLink(atPath: link, withDestinationPath: app.path.path)
            try writeAppReceipt()
            if route == "skipped" { try writeReceipt("Caskroom/sample/.metadata", tap: "vendor/apps") }
            if route == "failed" { try Data().write(to: URL(fileURLWithPath: "error-uninstall")) }
            let warm = Bundle(url: app.path)!
            let updater = UpdateManager()
            updater.observePins()
            updater.checkSparkle = true
            let offer = Feed.offer(app), other = Feed.offer(copy)
            Feed.offers = [offer, other]
            AppState.shared.sortedApps = [app, copy]
            Feed.pause = route == "late"
            let scan = Task { await updater.scanForUpdates() }
            if Feed.pause { try await waitUntil { Feed.gate != nil } }
            else {
                await scan.value
                check(updater.lastScanDate != nil && updater.updatesBySource[.sparkle]?.contains(offer) == true &&
                      updater.updatesBySource[.homebrew]?.isEmpty == true, "F5 Sparkle wins auto update " + route)
            }
            let view = FilesDriver(app, app.path)
            view.brew = route == "failed" || route == "skipped"
            view.onMove = { items in
                precondition(items == [app.path])
                try! files.removeItem(at: app.path)
                return true
            }
            var notices = 0
            let observation = state.installationChanged.sink { _ in notices += 1 }
            GlobalConsoleManager.shared.log = ""
            view.review()
            view.click()
            view.confirm?()
            await view.task?.value
            observation.cancel()
            AppState.shared.sortedApps = [copy]
            check(view.removed && notices == 0 && !files.fileExists(atPath: app.path.path) &&
                  (route != "failed" || GlobalConsoleManager.shared.log.contains("removal failed")) &&
                  commands() == (route == "failed" ? "uninstall --cask vendor/apps/sample\n" : ""),
                  "F5 Files removes without Brew success " + route)
            print("BUNDLE", route, "on disk", files.fileExists(atPath: app.path.path), "cached", Bundle(url: app.path) === warm)
            if Feed.pause {
                Feed.gate!.resume(returning: Feed.offers!)
                Feed.gate = nil
                Feed.pause = false
                await scan.value
            } else if route != "skipped" {
                await visitUpdater(updater)
            }
            Driver.started = []
            if route == "disabled" { await updater.updateSelectedApps() }
            else { await updater.updateApp(offer) }
            try await waitUntil { !state.upgrades.claims([app.path.brewBundleURL]) || Driver.running["sample"] != nil }
            if route == "disabled" { try await waitUntil { !state.upgrades.claims([copy.path.brewBundleURL]) || Driver.running["Editor"] != nil } }
            print("DISPATCH", route, Driver.started)
            let valid = (route != "disabled" || Driver.started == ["Editor"]) && updater.updatesBySource[.sparkle]?.map(\.id) == [other.id] && !Driver.started.contains("sample")
            for done in Driver.running.values { done(false, CancellationError()) }
            Driver.running = [:]
            try await waitUntil { !updater.isUpdatingAll && state.upgrades.appPaths.isEmpty && !UpdateQueue.shared.containsOperation(for: app.bundleIdentifier) }
            check(valid && !state.upgrades.isBusy(cask) && updater.refreshed == 0 &&
                  !GlobalConsoleManager.shared.log.contains("Successfully updated"), "F5 retired before dispatch " + route)
            for path in ["error-uninstall", "commands"] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
            try files.removeItem(atPath: link)
        }
        Feed.offers = nil
        let apps = (1...4).map { sampleApp(cask: nil, name: "Slot\($0)") }
        let updater = UpdateManager()
        AppState.shared.sortedApps = []
        Driver.started = []
        updater.updatesBySource[.sparkle] = apps.map { Feed.offer($0) }
        await updater.updateSelectedApps()
        try await waitUntil { Driver.running.count == 3 }
        let queued = apps.first { !Driver.started.contains($0.path.deletingPathExtension().lastPathComponent) }!
        try files.removeItem(at: queued.path)
        let active = Driver.started[0]
        try files.removeItem(atPath: active + ".app")
        updater.removePinnedUpdates()
        check(updater.updatesBySource[.sparkle]?.count == 4 && updater.totalAppsToUpdate == 4, "F5 active and pending leases survive refresh")
        Driver.running.removeValue(forKey: active)!(false, URLError(.timedOut))
        try await waitUntil { Driver.started.count == 4 || !state.upgrades.claims([queued.path.brewBundleURL]) }
        for done in Driver.running.values { done(false, CancellationError()) }
        Driver.running = [:]
        try await waitUntil { !updater.isUpdatingAll && state.upgrades.appPaths.isEmpty &&
            !UpdateQueue.shared.containsOperation(for: queued.bundleIdentifier) }
        updater.removePinnedUpdates()
        check(Driver.started.count == 3 && updater.totalUpdateCount == 2 && updater.refreshed == 0 &&
              updater.updatesBySource[.sparkle]?.contains { $0.status == .failed(URLError(.timedOut).localizedDescription) } == true,
              "F5 queued disappearance drains and preserves failure")
    }

    static func checkLinkedCopies(_ check: (Bool, String) -> Void) async throws {
        typealias Feed = SparkleUpdateChecker
        typealias Driver = SparkleUpdateDriver
        let ops = HomebrewOperations.shared
        let meta = "Caskroom/sample/.metadata", link = "Caskroom/sample/1,42/Original.app"
        let identifier = "invalid.example.Editor"
        let managed = sampleApp(cask: "sample", name: "Managed/Editor", build: "200", version: "2",
                                identifier: identifier, displayName: "Real")
        let copy = sampleApp(cask: "sample", name: "Other/Editor", build: "100",
                             identifier: identifier, displayName: "Backup")
        try files.createSymbolicLink(atPath: link, withDestinationPath: managed.path.path)
        VersionProbe.version = "3"
        for loaded in [false, true] {
            let manager = HomebrewManager()
            if loaded { await manager.refreshSpecificPackages([cask]) }
            let updater = UpdateManager()
            updater.observePins()
            updater.checkSparkle = true
            updater.checkHomebrew = false
            let row = Feed.offer(copy)
            AppState.shared.sortedApps = [managed, copy]
            try pinSample()
            Feed.offers = [Feed.offer(managed), row]
            await updater.scanForUpdates()
            check(updater.updatesBySource[.sparkle]?.map(\.id) == [row.id], "F1 pinned copy only Browse \(loaded)")
            Feed.offers = []
            Feed.current = [managed.path, copy.path]
            await updater.scanForUpdates()
            check(updater.updatesBySource[.current]?.map(\.appInfo.path) == [copy.path], "F1 current copy Browse \(loaded)")
            let shop = Feed.offer(copy, source: .appStore)
            AppStoreUpdateChecker.offers = [shop]
            let store = await updater.recheckUpdate(for: shop)
            check(store?.appInfo.path == copy.path, "F1 Store recheck Browse \(loaded)")
            AppStoreUpdateChecker.offers = nil
            Feed.current = []
            Feed.offers = nil
            let pinned = await updater.recheckUpdate(for: row)
            check(pinned?.appInfo.path == copy.path, "F1 recheck while pinned Browse \(loaded)")
            try files.removeItem(atPath: caskPin)
            let result = await updater.recheckUpdate(for: row)
            check(result?.appInfo.path == copy.path, "F1 recheck by exact path Browse \(loaded)")
            Feed.duringCheck = { ops.installationChanged.send(cask) }
            let unaffected = await updater.recheckUpdate(for: row)
            let changed = await updater.recheckUpdate(for: Feed.offer(managed))
            Feed.duringCheck = nil
            check(unaffected?.appInfo.path == copy.path && changed == nil, "F1 recheck invalidation Browse \(loaded)")
            Feed.pause = true
            Feed.current = [managed.path, copy.path]
            let duringPin = Task { await updater.scanForUpdates() }
            try await waitUntil { Feed.gate != nil }
            try pinSample()
            NotificationCenter.default.post(name: .homebrewPinsChanged, object: Set([cask]))
            Feed.gate!.resume(returning: [])
            Feed.gate = nil
            await duringPin.value
            check(updater.updatesBySource[.current]?.map(\.appInfo.path) == [copy.path],
                  "F1 late pin preserves independent Current Browse \(loaded)")
            try files.removeItem(atPath: caskPin)
            Feed.current = []
            let scan = Task { await updater.scanForUpdates() }
            try await waitUntil { Feed.gate != nil }
            precondition(ops.upgrades.beginAppUpdates([cask]))
            ops.installationChanged.send(cask)
            ops.upgrades.endAppUpdates([cask])
            Feed.gate!.resume(returning: [Feed.offer(managed), row])
            Feed.gate = nil
            Feed.pause = false
            await scan.value
            check(updater.updatesBySource[.sparkle]?.map(\.id) == [row.id], "F1 delayed result Browse \(loaded)")
            AppState.shared.sortedApps = [copy, managed]
            let brew = await HomebrewUpdateChecker.checkForUpdates(apps: [copy, managed], includeFormulae: false)
            for batch in [false, true] {
                Driver.started = []
                updater.updatesBySource = [.homebrew: brew, .sparkle: [row, Feed.offer(managed)]]
                if batch { await updater.updateSelectedApps() }
                else if let offer = brew.first { await updater.updateApp(offer) }
                try await waitUntil { !ops.upgrades.claims([copy.path.brewBundleURL]) || Driver.running["sample"] != nil }
                check(commands() == "upgrade --cask vendor/apps/sample\n" &&
                      updater.updatesBySource[.sparkle]?.map(\.id) == [row.id] && Driver.started.count == (batch ? 1 : 0),
                      "F1 retain independent offer Browse \(loaded) batch \(batch)")
                for done in Driver.running.values { done(false, CancellationError()) }
                Driver.running = [:]
                try await waitUntil { !updater.isUpdatingAll && ops.upgrades.appPaths.isEmpty }
                if files.fileExists(atPath: "commands") { try files.removeItem(atPath: "commands") }
            }
        }
        let replacement = sampleApp(cask: "sample", name: "Managed/Editor", version: "3", identifier: identifier)
        await replaceCaskApp(replacement)
        check(Set(AppState.shared.sortedApps.map(\.id)) == [copy.id, replacement.id], "F2 upgrade refresh replaces the linked copy only")
        VersionProbe.version = "2"
        let core = HomebrewPackageID(name: "sample", isCask: true)
        try writeReceipt(meta, tap: "homebrew/cask")
        VersionProbe.apiBuild = "200"
        let manager = HomebrewManager()
        for reversed in [true, false] {
            AppState.shared.sortedApps = reversed ? [copy, managed] : [managed, copy]
            await manager.refreshSpecificPackages([core])
            check(manager.outdatedPackagesMap[core] == nil &&
                  manager.installedByCategory[.casks]?.first?.displayName == "Real" &&
                  manager.installedByCategory[.casks]?.first?.version == "2", "F2 linked Browse reversed \(reversed)")
        }
        let other = sampleApp(cask: "sample", name: "Other/Editor", build: "200", version: "2", displayName: "Backup")
        AppState.shared.sortedApps = [other]
        await manager.refreshSpecificPackages([core])
        check(manager.outdatedPackagesMap[core] != nil && manager.installedByCategory[.casks]?.first?.displayName != "Backup",
              "F2 receipt when linked app is not in inventory")
        VersionProbe.version = "1"
        AppState.shared.sortedApps = [copy]
        await manager.refreshSpecificPackages([core])
        check(manager.outdatedPackagesMap[core] == nil, "F2 unrelated build cannot trigger update")
        VersionProbe.version = "2"
        VersionProbe.apiBuild = nil
        try writeReceipt(meta, tap: "vendor/apps")
        AppState.shared.sortedApps = []
        try files.removeItem(atPath: link)
    }

    static func checkIncompleteScans(_ check: (Bool, String) -> Void) async throws {
        let root = "Caskroom/sample", state = HomebrewOperations.shared
        let meta = root + "/.metadata", receipt = meta + "/INSTALL_RECEIPT.json"
        let link = root + "/1,42/Target.app"
        try files.createSymbolicLink(atPath: link, withDestinationPath: home + "/Target.app")
        let manager = HomebrewManager()
        await manager.refreshSpecificPackages([cask, formula])
        var changes = [HomebrewPackageID](), paths = [Set<URL>]()
        let observer = state.installationChanged.sink { changes.append($0) }
        let removals = state.removedBundlePaths.sink { paths.append($0) }
        defer { observer.cancel(); removals.cancel() }
        for dir in ["Caskroom", "Cellar"] {
            try files.setAttributes([.posixPermissions: 0], ofItemAtPath: dir)
            let inaccessible = (try? files.contentsOfDirectory(atPath: dir)) == nil
            await manager.loadInstalledPackages()
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
            try await waitUntil { !manager.isLoadingOutdated }
            check(inaccessible && manager.allPackages.count == 2 && changes.isEmpty && paths.isEmpty &&
                  !manager.hasLoadedInstalledPackages, "F3 unreadable " + dir)
            await manager.refreshSpecificPackages([cask, formula])
            changes = []; paths = []
        }
        let app = sampleApp(cask: "sample", name: "Target")
        let updater = UpdateManager()
        updater.observePins()
        let offer = await HomebrewUpdateChecker.checkForUpdates(apps: [app], includeFormulae: false).first!
        updater.updatesBySource = [.homebrew: [offer], .sparkle: [SparkleUpdateChecker.offer(app)]]
        precondition(state.upgrades.beginAppUpdates([cask]))
        try files.removeItem(atPath: receipt)
        await manager.loadInstalledPackages()
        try await waitUntil { !manager.isLoadingOutdated }
        check(!state.upgrades.wasRemoved(cask) && changes.isEmpty && paths.isEmpty &&
              manager.installedPackage(for: cask) != nil && !manager.hasLoadedInstalledPackages,
              "F3 keep queued tap when receipt disappears")
        state.upgrades.endAppUpdates([cask])
        check(manager.installedPackage(for: cask)?.installation == nil && !manager.canUpgradeInBatch(cask) &&
              manager.canUpgradeInBatch(formula), "Browse queued tap stays unavailable after release")
        check(manager.prepareUninstall(cask) == nil && commands().isEmpty, "F3 no unverifiable uninstall")
        await updater.updateApp(offer)
        check(commands().isEmpty && changes.isEmpty && paths.isEmpty && !state.upgrades.isBusy(cask) &&
              updater.updatesBySource[.sparkle]?.count == 1, "F3 dispatch rejects unreadable receipt without removal")
        try writeReceipt(meta, tap: "vendor/apps")
        await manager.loadInstalledPackages()
        try await waitUntil { !manager.isLoadingOutdated }
        check(manager.hasLoadedInstalledPackages && manager.installedPackage(for: cask)?.installation != nil, "F3 receipt retry")
        changes = []; paths = []
        var failure: Error?
        let request = manager.prepareUninstall(cask)!
        try hold("uninstall")
        try Data("Error: cannot remove app artifact\n".utf8).write(to: URL(fileURLWithPath: "uninstall-stderr"))
        try Data().write(to: URL(fileURLWithPath: "interrupt-uninstall"))
        let removal = manager.startUninstall(request) { try await NativeRemoval().zap($0) }
            completion: { if case .failure(let error) = $0 { failure = error } }
        try await waitForChild("uninstall")
        try files.moveItem(atPath: meta, toPath: "missing-meta")
        await manager.refreshSpecificPackages([cask])
        try files.removeItem(atPath: "gate-uninstall-active")
        await removal?.value
        for path in ["commands", "uninstall-stderr", "interrupt-uninstall"] { try files.removeItem(atPath: path) }
        check(failure?.localizedDescription.contains("cannot remove app artifact") == true && changes.isEmpty &&
              paths.isEmpty && manager.installedPackage(for: cask) != nil && !state.upgrades.isBusy(cask),
              "F3 real diagnostic survives incomplete scan")
        try files.moveItem(atPath: "missing-meta", toPath: meta)
        for route in ["warning", "multiline", "diagnostic", "dependency", "intact", "replacement", "path", "plain error"] {
            await manager.refreshSpecificPackages([cask])
            changes = []; paths = []
            let success = ["warning", "multiline", "path"].contains(route)
            let deleted = success || route == "plain error"
            if deleted { try Data().write(to: URL(fileURLWithPath: "remove-rack")) }
            var detail = "Warning: missing /Applications/ErrorTracker.app\n"
            if route == "intact" || route == "replacement" { detail = "" }
            if route == "multiline" { detail = "Warning: Skipping:\n  /Applications/ErrorTracker.app\n" }
            if route == "path" { detail += "  /Library/Error: Archive/Editor.app\n" }
            if route == "plain error" { detail += "Error deleting artifact\n" }
            if route == "diagnostic" { detail += "  Error: cannot remove artifact\n" }
            if route == "dependency" { detail += "Refusing to uninstall sample because it is required by helper, which is installed\n" }
            try Data(detail.utf8).write(to: URL(fileURLWithPath: "uninstall-stderr"))
            let request = manager.prepareUninstall(cask)!
            failure = nil
            await manager.startUninstall(request) { id in
                try await NativeRemoval().zap(id)
                if route == "replacement" {
                    try files.moveItem(atPath: root, toPath: "old")
                    try files.copyItem(atPath: "old", toPath: root)
                }
            } completion: { if case .failure(let error) = $0 { failure = error } }?.value
            check((failure == nil) == success && (manager.installedPackage(for: cask) == nil) == success &&
                  changes == (success ? [cask] : []) && paths.count == (success ? 1 : 0) &&
                  (route != "dependency" || failure?.localizedDescription.contains("required by: helper") == true) &&
                  (route != "diagnostic" || failure?.localizedDescription.contains("cannot remove artifact") == true),
                  "F4/F6 explicit uninstall " + route)
            if deleted {
                try files.moveItem(atPath: "retired", toPath: root)
                try files.removeItem(atPath: "remove-rack")
            }
            if route == "replacement" {
                await manager.refreshSpecificPackages([cask])
                check(manager.installedPackage(for: cask)?.installation != request.installation &&
                      manager.upgrades.linkedCasks[URL(fileURLWithPath: home + "/Target.app").brewBundleURL] == cask,
                      "F6 retain replacement after refresh")
            }
            try files.removeItem(atPath: "commands")
            try files.removeItem(atPath: "uninstall-stderr")
        }
    }
}

extension HomebrewPinTests {
    static func checkBrowse() async throws {
        var failed = false
        func expect(_ ok: Bool, _ label: String) {
            print(ok ? "PASS" : "FAIL", "Browse", label)
            if !ok { failed = true }
        }
        let root = "Caskroom/sample", meta = root + "/.metadata", receipt = meta + "/INSTALL_RECEIPT.json"
        let core = HomebrewPackageID(name: "sample", isCask: true)
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        try writeReceipt(meta, tap: "homebrew/cask")
        let original = sampleApp(cask: "sample", version: "1.0")
        let copy = sampleApp(cask: "sample", name: "Other/sample", version: "90", identifier: original.bundleIdentifier)
        try files.createSymbolicLink(atPath: root + "/1,42/Sample.app", withDestinationPath: original.path.path)
        try files.moveItem(atPath: meta + "/1,42", toPath: meta + "/1.0")
        AppState.shared.sortedApps = [copy, original]
        VersionProbe.version = "2.0"
        VersionProbe.apiBuild = "1"
        _ = await manager.loadAvailablePackages(appState: .shared)
        let catalog = manager.allAvailableCasks.first!
        func row(_ manager: HomebrewManager) -> BrowseRow {
            BrowseRow(brewManager: manager, result: manager.installedByCategory[.casks]!.first!)
        }
        func checkVersion(_ expected: String?, _ label: String) {
            let installed = row(manager)
            let available = BrowseRow(brewManager: manager, result: catalog)
            print("DISPLAY", label, installed.result.version ?? "-", installed.version ?? "-", available.version ?? "-")
            expect(installed.result.version == expected && installed.version == expected && available.version == expected, label)
        }
        expect(BrowseRow(brewManager: manager, result: catalog).version == "99.0", "available only")
        await manager.refreshSpecificPackages([core])
        checkVersion("1.0", "before Update All")
        try hold("upgrade")
        let batch = manager.startBatchUpgrade([core])!
        try await waitForChild("upgrade")
        try files.moveItem(atPath: meta + "/1.0", toPath: meta + "/2.0")
        try files.moveItem(atPath: root + "/1,42", toPath: root + "/2.0")
        try files.removeItem(atPath: "gate-upgrade-active")
        let failure = await batch.value
        expect(failure == nil && manager.installedPackage(for: core)?.version == "2.0" &&
               manager.linkedApps[core]?.appVersion == "1.0" && manager.outdatedPackagesMap[core] == nil &&
               commands() == "upgrade --cask sample\n", "package refreshed before inventory")
        try files.removeItem(atPath: "commands")
        checkVersion("2.0", "C4a after Update All")
        for (version, expected, label) in [("", "2.0", "C4b missing short version"), (" \t", "2.0", "blank"),
                                           ("unknown", "2.0", "unknown app"), ("2", "2.0", "equal"),
                                           ("2.1", "2.1", "newer linked app")] {
            AppState.shared.sortedApps = [copy, sampleApp(cask: "sample", version: version)]
            manager.updateInstalledCategories()
            checkVersion(expected, label)
        }
        try files.moveItem(atPath: meta + "/2.0", toPath: meta + "/116.0.6,7")
        VersionProbe.version = "116.0.6"
        AppState.shared.sortedApps = [sampleApp(cask: "sample", version: "116.0"), copy]
        await manager.refreshSpecificPackages([core])
        checkVersion("116.0.6", "C4c abbreviated app")
        AppState.shared.sortedApps = [sampleApp(cask: "sample", version: "116.0.7")]
        await manager.refreshSpecificPackages([core])
        checkVersion("116.0.7", "self update")
        AppState.shared.sortedApps = [copy]
        manager.updateInstalledCategories()
        checkVersion("116.0.6", "only unlinked copy")
        try files.moveItem(atPath: meta + "/116.0.6,7", toPath: meta + "/latest")
        AppState.shared.sortedApps = [original]
        await manager.refreshSpecificPackages([core])
        checkVersion("latest", "incomparable receipt")
        try files.moveItem(atPath: meta + "/latest", toPath: meta + "/1.0")
        VersionProbe.apiBuild = nil
        VersionProbe.version = "2"
        try files.removeItem(atPath: receipt)

        func enter(_ manager: HomebrewManager) async throws {
            await visitBrowse(manager)
            try await waitUntil { !manager.isLoadingPackages }
        }
        func expectCached(_ manager: HomebrewManager, _ label: String) async throws {
            var scans = 0
            let observation = manager.$installedCasks.dropFirst().sink { _ in scans += 1 }
            defer { observation.cancel() }
            try await enter(manager)
            expect(manager.hasLoadedInstalledPackages && scans == 0 && row(manager).actionsDisabled, label)
        }
        let cold = HomebrewManager()
        cold.brewVersion = "5.1.12"
        try await enter(cold)
        expect(row(cold).pinDisabled && row(cold).actionsDisabled && !cold.canUpgradeInBatch(core), "cold withheld")
        expect(!cold.hasLoadedInstalledPackages, "cold retry scheduled")
        try writeReceipt(meta, tap: "homebrew/cask")
        try await enter(cold)
        expect(cold.hasLoadedInstalledPackages && !row(cold).pinDisabled && !row(cold).actionsDisabled &&
               cold.canUpgradeInBatch(core), "cold recovery on entry")

        for pinned in [false, true] {
            if pinned { try files.createSymbolicLink(atPath: caskPin, withDestinationPath: "../../../Caskroom/sample/2.0") }
            await manager.loadInstalledPackages()
            try await waitUntil { !manager.isLoadingPackages }
            let selection = manager.installedPackage(for: core)!
            expect(selection.isPinned == pinned && !row(manager).pinDisabled && !row(manager).actionsDisabled &&
                   manager.canUpgradeInBatch(core) != pinned, "verified controls pinned \(pinned)")
            try files.moveItem(atPath: meta, toPath: "missing-meta")
            await manager.loadInstalledPackages()
            try await waitUntil { !manager.isLoadingPackages }
            let old = row(manager)
            expect(!manager.hasLoadedInstalledPackages && manager.installedPackage(for: core)?.isPinned == pinned &&
                   manager.outdatedPackagesMap[core] != nil && manager.canUpgradeInBatch(formula),
                   "preserve old row and healthy peer pinned \(pinned)")
            expect(manager.installedPackage(for: core)?.installation == nil && old.pinDisabled &&
                   old.actionsDisabled && !manager.canUpgradeInBatch(core),
                   "disable unverifiable controls pinned \(pinned)")
            old.confirm(selection)
            let reserved = manager.upgrades.inProgress.contains(core)
            if reserved { manager.upgrades.finish(core) }
            expect(!reserved, "late confirmation pinned \(pinned)")
            let change = manager.startPinChange(!pinned, for: core)
            _ = try? await change?.value
            let pending = manager.startBatchUpgrade([core])
            _ = await pending?.value
            expect(change == nil && pending == nil && commands().isEmpty && !manager.upgrades.isBusy(core),
                   "no stale reservations pinned \(pinned)")
            let ids = manager.beginBatchUpgrade([core, formula])
            expect(ids == [formula], "mixed batch pinned \(pinned)")
            for id in ids { manager.upgrades.finish(id) }
            if !pinned {
                try await enter(manager)
                try await expectCached(manager, "persistent missing receipt avoids repeated full scans")
            }
            try files.moveItem(atPath: "missing-meta", toPath: meta)
            try await enter(manager)
            expect(manager.hasLoadedInstalledPackages && !old.pinDisabled && !old.actionsDisabled &&
                   manager.canUpgradeInBatch(core) != pinned, "hot recovery on entry pinned \(pinned)")
            if pinned { try files.removeItem(atPath: caskPin) }
        }

        let legacy = HomebrewManager()
        legacy.brewVersion = "5.1.12"
        try files.removeItem(atPath: receipt)
        try await enter(legacy)
        try await enter(legacy)
        try await expectCached(legacy, "stable legacy no repeated full scan")
        try writeReceipt(meta, tap: "homebrew/cask")
        try await enter(legacy)
        expect(legacy.hasLoadedInstalledPackages && !row(legacy).actionsDisabled &&
               legacy.canUpgradeInBatch(core), "late recovery on entry after stable legacy")
        try files.removeItem(atPath: receipt)
        await legacy.loadInstalledPackages()
        try await waitUntil { !legacy.isLoadingPackages }
        expect(row(legacy).actionsDisabled, "repeated loss withheld")
        try writeReceipt(meta, tap: "homebrew/cask")
        await legacy.loadInstalledPackages()
        try await waitUntil { !legacy.isLoadingPackages }
        expect(legacy.hasLoadedInstalledPackages && !row(legacy).actionsDisabled && legacy.canUpgradeInBatch(core),
               "explicit refresh restores legacy controls")
        try await checkDrawer(legacy, catalog, expect)
        if failed { exit(1) }
    }
}

@MainActor private enum DetailRequests {
    static var details = [HomebrewPackageID]()
    static var analytics = [HomebrewPackageID]()
    static var pending = [CheckedContinuation<Int, Never>]()

    static func finish(_ value: Int) {
        let continuations = pending
        pending.removeAll()
        continuations.forEach { $0.resume(returning: value) }
    }
}

extension HomebrewController {
    @MainActor func getPackageDetailsTyped(name: String, cask: Bool) async throws -> Int {
        DetailRequests.details.append(HomebrewPackageID(name: name, isCask: cask))
        return await withCheckedContinuation { DetailRequests.pending.append($0) }
    }

    @MainActor func getAnalytics(name: String, cask: Bool) async throws -> Int {
        DetailRequests.analytics.append(HomebrewPackageID(name: name, isCask: cask))
        return await withCheckedContinuation { DetailRequests.pending.append($0) }
    }
}

extension HomebrewPinTests {
    static func checkDrawer(_ manager: HomebrewManager, _ catalog: HomebrewSearchResult,
                            _ expect: (Bool, String) -> Void) async throws {
        let root = "Caskroom/sample", meta = root + "/.metadata", receipt = meta + "/INSTALL_RECEIPT.json"
        let id = catalog.id
        var row = BrowseRow(brewManager: manager, result: catalog)
        var tap = TapRow(brewManager: manager, tapName: "vendor/apps", packageName: id.name, isCask: true)
        var publications = 0
        let observation = manager.$installedCasks.dropFirst().sink { _ in publications += 1 }
        defer { observation.cancel() }
        func refresh(_ drawer: DrawerProbe? = nil) async throws {
            await manager.loadInstalledPackages()
            try await waitUntil { !manager.isLoadingPackages }
            drawer?.changed()
        }
        func loaded(_ value: Int, _ drawer: DrawerProbe) async throws {
            try await waitUntil { DetailRequests.pending.count >= 2 }
            DetailRequests.finish(value)
            try await waitUntil { drawer.responses == [value, value] }
        }

        try files.removeItem(atPath: receipt)
        try await refresh()
        let blocked = DrawerProbe(manager, catalog)
        blocked.appear()
        expect(blocked.warning && row.actionsDisabled && row.receiptHint && !tap.receiptHint, "missing receipt explains idle Browse row only")
        row.isInstalling = true
        expect(!row.receiptHint, "no hint over local install")
        row.isInstalling = false
        _ = manager.upgrades.beginAppUpdates([id])
        expect(!row.receiptHint, "no hint over queued update")
        manager.upgrades.endAppUpdates([id])
        try await refresh(blocked)
        expect(blocked.warning && blocked.closes == 0, "repeated missing receipt keeps explanation")
        try writeReceipt(meta, tap: "homebrew/cask")
        await visitBrowse(manager)
        try await waitUntil { !manager.isLoadingPackages }
        blocked.changed()
        try await refresh(blocked)
        expect(publications == 4 && blocked.closes == 1 && !row.receiptHint && !row.actionsDisabled,
               "receipt recovery closes once instead of leaving an empty drawer")
        expect(DetailRequests.pending.isEmpty && commands().isEmpty, "no automatic requests or commands on recovery")

        let opened = DrawerProbe(manager, catalog)
        opened.appear()
        try await waitUntil { DetailRequests.pending.count == 2 }
        try await refresh(opened)
        try await refresh(opened)
        expect(publications == 6 && opened.closes == 0 && DetailRequests.details == [id] && DetailRequests.analytics == [id],
               "explicit reopen loads once across identical publications")
        try files.moveItem(atPath: root, toPath: "previous-root")
        try files.copyItem(atPath: "previous-root", toPath: root)
        try await refresh(opened)
        expect(opened.closes == 1, "same name and version but new root invalidates details")
        let replacement = DrawerProbe(manager, catalog)
        replacement.appear()
        try await waitUntil { DetailRequests.pending.count == 4 }
        let previous = Array(DetailRequests.pending.prefix(2))
        DetailRequests.pending.removeFirst(2)
        try await loaded(2, replacement)
        previous.forEach { $0.resume(returning: 1) }
        try await Task.sleep(nanoseconds: 10_000_000)
        expect(opened.responses == [nil, nil] && replacement.responses == [2, 2], "late responses discarded after replacement")
        let sameName = DrawerProbe(manager, manager.installedByCategory[.formulae]!.first!)
        sameName.appear()
        try await loaded(3, sameName)
        try writeReceipt(meta, tap: "vendor/apps")
        try await refresh(replacement)
        sameName.changed()
        expect(replacement.closes == 1 && sameName.closes == 0 && sameName.responses == [3, 3] &&
               DetailRequests.details == [id, id, formula] && DetailRequests.analytics == DetailRequests.details,
               "tap takeover closes only the affected cask")
        try files.removeItem(atPath: receipt)
        try await refresh()
        expect(tap.disabled && tap.receiptHint && !row.receiptHint && !row.actionsDisabled, "missing receipt explained only on exact tap")
        tap.isUninstalling = true
        expect(!tap.receiptHint, "no hint over tap uninstall")
        tap.isUninstalling = false
        _ = manager.upgrades.beginAppUpdates([cask])
        expect(!tap.receiptHint, "no hint over busy tap")
        manager.upgrades.endAppUpdates([cask])
        try writeReceipt(meta, tap: "vendor/apps")
        try await refresh()
        expect(!tap.receiptHint && !tap.disabled, "tap recovered")
        try files.moveItem(atPath: "Cellar/sample", toPath: "removed-formula")
        try await refresh(sameName)
        expect(sameName.closes == 1, "removal ends details")
        let available = DrawerProbe(manager, catalog)
        available.appear()
        try await loaded(4, available)
        try await refresh(available)
        expect(!available.warning && available.closes == 0 && !row.receiptHint && !row.actionsDisabled &&
               DetailRequests.details == [id, id, formula, id] && DetailRequests.analytics == DetailRequests.details &&
               commands().isEmpty, "uninstalled catalog entry still loads once")
    }
}

extension HomebrewPinTests {
    static func checkRecovery() async throws {
        var failed = false
        func check(_ condition: Bool, _ name: String) {
            print(condition ? "PASS" : "FAIL", "Recovery", name)
            if !condition { failed = true }
        }
        try await checkAdoptedRecheck(check)
        try await checkUnverifiedReplacement(check)
        try await checkRemovalCompletion(check)
        if failed { exit(1) }
    }

    static func checkAdoptedRecheck(_ check: (Bool, String) -> Void) async throws {
        typealias Feed = SparkleUpdateChecker
        typealias Store = AppStoreUpdateChecker
        let target = sampleApp(cask: nil, name: "Adopted")
        let copy = sampleApp(cask: nil, name: "Other/Adopted", identifier: target.bundleIdentifier)
        AppState.shared.sortedApps = [target, copy]
        defer { AppState.shared.sortedApps = [] }
        let link = "Caskroom/sample/1,42/Original.app"
        let ops = HomebrewOperations.shared
        for source in [UpdateSource.sparkle, .appStore] {
            for route in ["upgrade", "pin", "copy upgrade", "copy pin", "unrelated", "unchanged"] {
                let item = route.hasPrefix("copy") ? copy : target
                let row = Feed.offer(item, source: source)
                let manager = HomebrewManager()
                let updater = UpdateManager()
                updater.observePins()
                updater.hiddenUpdates = [row]
                precondition(ops.upgrades.linkedCasks.isEmpty && commands().isEmpty)
                Feed.pause = source == .sparkle
                Store.pause = source == .appStore
                Store.offers = [row]
                let task = Task { await updater.unhideApp(row) }
                try await waitUntil { Feed.gate != nil || Store.gate != nil }
                try files.createSymbolicLink(atPath: link, withDestinationPath: target.path.path)
                var paths = [Set<URL>]()
                let observer = ops.installationChanged.sink { paths.append(ops.changedBundlePaths(for: $0)) }
                if route.hasSuffix("upgrade") {
                    // Starting Browse after the recheck is suspended exercises
                    // the real reservation and synchronous installation notification.
                    await manager.refreshSpecificPackages([cask])
                    try await manager.upgradePackage(cask)
                    check(paths == [[target.path.brewBundleURL]] && commands() == "upgrade --cask vendor/apps/sample\n",
                          "published exact upgrade path \(source) \(route)")
                } else if route.hasSuffix("pin") {
                    try pinSample()
                } else if route == "unrelated" {
                    await manager.refreshSpecificPackages([formula])
                    try await manager.upgradePackage(formula)
                }
                observer.cancel()
                Feed.gate?.resume(returning: [row])
                Store.gate?.resume()
                Feed.gate = nil
                Store.gate = nil
                Feed.pause = false
                Store.pause = false
                await task.value
                let hidden = route == "upgrade" || route == "pin"
                check(updater.hiddenUpdates.isEmpty && (updater.updatesBySource[source] ?? []).map(\.id) == (hidden ? [] : [row.id]) &&
                      !ops.upgrades.isBusy(cask) && (!route.hasSuffix("pin") || commands().isEmpty),
                      "unhide \(source) \(route)")
                manager.removeInstalledPackage(cask)
                for path in [link, caskPin, "commands"] where files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
            }
        }
    }

    static func checkUnverifiedReplacement(_ check: (Bool, String) -> Void) async throws {
        let root = "Caskroom/sample", receipt = root + "/.metadata/INSTALL_RECEIPT.json"
        let manager = HomebrewManager()
        func enter() async throws {
            await visitBrowse(manager)
            try await waitUntil { !manager.isLoadingOutdated }
        }
        try await enter()
        let original = manager.installedPackage(for: cask)!.installation!
        try files.removeItem(atPath: receipt)
        await manager.loadInstalledPackages()
        try await waitUntil { !manager.isLoadingOutdated }
        try await enter()
        check(manager.hasLoadedInstalledPackages && !manager.hasReceiptChanges() &&
              manager.installedPackage(for: cask)?.installation == nil, "stable unreadable receipt")
        try files.moveItem(atPath: root, toPath: "previous")
        try files.copyItem(atPath: "previous", toPath: root)
        var scans = 0
        let observation = manager.$installedCasks.dropFirst().sink { _ in scans += 1 }
        check(manager.hasReceiptChanges(), "known root replaced without a new receipt")
        try await enter()
        check(scans == 1 && !manager.installedCasks.contains { $0.installation == original } &&
              manager.installedCasks.allSatisfy { $0.installation == nil && manager.prepareUninstall($0.id) == nil },
              "new root stays unverified on entry")
        try await enter()
        let stable = scans
        try await enter()
        check(scans == stable && manager.hasLoadedInstalledPackages && commands().isEmpty, "no repeat scan for unknown root")
        try writeReceipt(root + "/.metadata", tap: "vendor/apps")
        try await enter()
        check(manager.installedPackage(for: cask)?.installation?.root == HomebrewController.shared.installationRootNumber(cask) &&
              manager.prepareUninstall(cask) != nil, "new root receipt recovered")
        observation.cancel()
    }

    static func checkRemovalCompletion(_ check: (Bool, String) -> Void) async throws {
        let brew = HomebrewController.shared, ops = HomebrewOperations.shared
        try hold("formula")
        for mode in ["retry", "formula", "cask"] {
            let retry = mode == "retry"
            let id = mode == "cask" ? cask : formula
            let root = id.isCask ? "Caskroom/sample" : "Cellar/sample"
            for route in ["intact", "empty", "replacement", "unreadable", "diagnostic", "removed"] {
                let manager = HomebrewManager()
                manager.brewVersion = "5.1.12"
                if retry {
                    try files.createSymbolicLink(atPath: formulaPin, withDestinationPath: "../../../Cellar/sample/1")
                }
                await manager.refreshSpecificPackages([id])
                let first = manager.prepareUninstall(id)!
                var notices = [HomebrewPackageID]()
                let observer = ops.installationChanged.sink { notices.append($0) }
                var failure: Error?
                let native = "uninstall \(id.kindFlag) " + (id.isCask ? "--zap " : "") + "--force \(id.fullName)\n"
                let request: HomebrewUninstallRequest
                if retry {
                    let conflict = "Error: Refusing to uninstall sample because it is required by helper, which is installed\n"
                    try Data(conflict.utf8).write(to: URL(fileURLWithPath: "uninstall-stderr"))
                    await manager.startUninstall(first) { package in
                        try await NativeRemoval().uninstallPackage(name: package.fullName, cask: false)
                    } completion: { if case .failure(let error) = $0 { failure = error } }?.value
                    precondition(failure?.localizedDescription.contains("required by: helper") == true && commands() == native)
                    try files.removeItem(atPath: "commands")
                    request = manager.prepareUninstall(id, retrying: first)!
                } else {
                    request = first
                }
                let message = route == "diagnostic" ? "Error: removal rejected\n" : "Warning: no matching artifact\n"
                try Data(message.utf8).write(to: URL(fileURLWithPath: "uninstall-stderr"))
                try hold("uninstall")
                failure = nil
                let task = manager.startUninstall(request) { package in
                    if retry {
                        try await brew.uninstallPackage(package, ignoreDependencies: true, pinSupport: manager.pinSupport) {
                            manager.isCurrentUninstall(request)
                        }
                    } else {
                        // The public entry point includes the in-memory cleanup spy.
                        try await NativeRemoval().uninstallPackage(name: package.fullName, cask: package.isCask)
                    }
                } completion: { if case .failure(let error) = $0 { failure = error } }
                try await waitForChild("uninstall")
                precondition(manager.isCurrentUninstall(request) && (ops.temporaryPins[id] != nil) == retry)
                let prefix = id.isCask ? "Caskroom" : "Cellar"
                if route == "empty" {
                    // Leave the original inode behind, but no keg or staged cask.
                    try files.createDirectory(atPath: "contents", withIntermediateDirectories: false)
                    for entry in try files.contentsOfDirectory(atPath: root) {
                        try files.moveItem(atPath: root + "/" + entry, toPath: "contents/" + entry)
                    }
                    precondition(brew.installationRootNumber(id) == request.installation?.root && brew.installation(id) == nil)
                } else if route == "replacement" || route == "removed" {
                    try files.moveItem(atPath: root, toPath: "old-root")
                    if route == "replacement" { try files.copyItem(atPath: "old-root", toPath: root) }
                } else if route == "unreadable" {
                    try files.setAttributes([.posixPermissions: 0], ofItemAtPath: prefix)
                    precondition(brew.installationRootNumber(id) == nil && !brew.installationIsAbsent(id))
                }
                try files.removeItem(atPath: "gate-uninstall-active")
                await task!.value
                observer.cancel()
                if route == "unreadable" { try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: prefix) }
                let gone = route == "removed"
                let restore = retry && (route == "intact" || route == "diagnostic")
                let expected = retry ? "unpin --formula sample\nuninstall --formula sample --ignore-dependencies\n" +
                    (restore ? "pin --formula sample\n" : "") : native + (gone ? "cleanup\n" : "")
                check(commands() == expected && (failure == nil) == gone && notices == (gone ? [id] : []) &&
                      (manager.installedPackage(for: id) == nil) == gone && brew.isPinned(id) == restore &&
                      (!restore || manager.installedPackage(for: id)?.isPinned == true) &&
                      !manager.upgrades.isBusy(id) && ops.temporaryPins[id] == nil &&
                      (route != "diagnostic" || failure?.localizedDescription.contains("removal rejected") == true),
                      "\(mode) \(route)")
                if route == "empty" {
                    for entry in try files.contentsOfDirectory(atPath: "contents") {
                        try files.moveItem(atPath: "contents/" + entry, toPath: root + "/" + entry)
                    }
                    try files.removeItem(atPath: "contents")
                } else if files.fileExists(atPath: "old-root") {
                    if !gone { try files.removeItem(atPath: root) }
                    try files.moveItem(atPath: "old-root", toPath: root)
                }
                for path in [formulaPin, "commands", "uninstall-stderr"] where files.fileExists(atPath: path) {
                    try files.removeItem(atPath: path)
                }
            }
        }
    }
}
