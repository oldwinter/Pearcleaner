// Modified in this fork to test overlapping commands, uninstall confirmations and installation lifetimes.
// Modified by oldwinter to test cask pins alongside same-name formulae.
// Modified by oldwinter to test batch feedback and capability recovery after Refresh.
// Modified by oldwinter to cover Stop, stale maintenance checks and offline refresh feedback.
// Modified by oldwinter to distinguish stale reservations and confirmed actions from Stop.
// Modified by oldwinter to simulate a completed uninstall and provide bundle identity for Browse.
// Run from the repository root on macOS. The temporary module supplies only Combine.
// tmp=$(mktemp -d)
// echo '@_exported import Combine' | swiftc -j 1 -emit-module -module-name AlinFoundation -emit-module-path "$tmp/AlinFoundation.swiftmodule" -
// swiftc -j 1 -I "$tmp" Pearcleaner/Logic/AppsUpdater/VersionComparison.swift Pearcleaner/Logic/Brew/Homebrew{Manager,Package,Tap}.swift Tests/Brew/HomebrewManagerTests.swift -o "$tmp/check" && HOME="$tmp" CFFIXED_USER_HOME="$tmp" "$tmp/check"

import Foundation

@main @MainActor
struct HomebrewManagerTests {
    static func makeManager() -> HomebrewManager {
        let manager = HomebrewManager()
        manager.brewVersion = "5.1.12"
        HomebrewController.shared.pins = [:]
        return manager
    }

    static func main() async throws {
        alarm(15) // A missed continuation must fail rather than hang the standalone test.
        let brew = HomebrewController.shared
        let formula = HomebrewPackageID(name: "vendor/tap/transmission", isCask: false)
        let cask = HomebrewPackageID(name: "transmission", isCask: true)
        precondition(!HomebrewPinSupport.typed.allows(HomebrewPackageID(name: "Pearcleaner", isCask: true)))
        precondition(!HomebrewPinSupport.unknown.allows(formula))
        try await checkUninstall(formula, cask)
        try await checkPinDuringScan(formula, cask)
        try await checkPinDuringScan(cask, formula)
        try await checkCategorySnapshot(formula, cask)
        try await checkPinLifetime(formula, cask)
        try await checkPinLifetime(cask, formula)
        try await checkUpgradePin(formula, cask)
        try await checkUpgradePin(cask, formula)
        try await checkBatch(formula, cask)
        await checkVersionRefresh()

        for (target, peer) in [(formula, cask), (cask, formula)] {
            let manager = makeManager()
            brew.installed = [formula: "1", cask: "1"]
            brew.available = "2"
            await manager.refreshSpecificPackages([formula, cask])

            // A failed upgrade stays eligible. Restoring a pin can fail independently
            // after a successful retry, which must still retire the old offer.
            brew.rejectPin = false
            try await manager.setPinned(true, for: formula)
            brew.rejectUpgrade = true
            do {
                try await manager.upgradePackage(target, temporarilyUnpin: true)
                preconditionFailure("Expected an upgrade failure")
            } catch FixtureError.rejected {}
            precondition(manager.installedPackage(for: formula)?.isPinned == true)
            precondition(manager.upgrades.begin([target], outdated: manager.outdatedPackagesMap) == [target])
            brew.rejectUpgrade = false
            brew.rejectPin = true
            do {
                try await manager.upgradePackage(target, temporarilyUnpin: true)
                precondition(target == cask, "Lost the pin restoration error")
            } catch let error as HomebrewManager.PinRestoreError {
                precondition(target == formula && error.id == formula && error.upgradeError == nil)
            }
            // Updating the cask leaves its same-name formula pinned.
            let expectedPin = target == cask
            precondition(manager.installedPackage(for: formula)?.isPinned == expectedPin)
            precondition(manager.outdatedPackagesMap[target] == nil)

            // A newer full scan takes ownership before the targeted reply arrives.
            // Let the single action finish while the full reply is still pending.
            brew.pauseChecks = true
            let single = Task { await manager.refreshSpecificPackages([target]) }
            await wait { brew.pending[[target]] != nil }
            await manager.loadInstalledPackages()
            await wait { brew.pending[[target, peer]] != nil }
            brew.pending.removeValue(forKey: [target])!.resume()
            await single.value
            manager.upgrades.finish(target)
            precondition(manager.upgrades.begin([target], outdated: manager.outdatedPackagesMap).isEmpty)
            precondition(manager.installedByCategory[.outdated]?.map(\.id) == [peer])
            precondition(manager.installedPackage(for: target)?.version == "2")

            brew.pending.removeValue(forKey: [target, peer])!.resume()
            await wait { !manager.isLoadingPackages }
            brew.pauseChecks = false
            brew.available = "3"
            await manager.refreshSpecificPackages([target])
            precondition(manager.outdatedPackagesMap[target] == .init(installed: "2", available: "3"))
            precondition(manager.outdatedPackagesMap[peer] == .init(installed: "1", available: "2"))

            brew.pins[formula, default: false].toggle()
            await manager.refreshSpecificPackages([formula])
            precondition(manager.installedPackage(for: formula)?.isPinned == brew.isPinned(formula))
        }
        await checkBrowseInvalidation(cask)
        print("Homebrew uninstall, upgrade, retry, pin and overlapping refresh checks passed")
    }

    static func checkBrowseInvalidation(_ id: HomebrewPackageID) async {
        let brew = HomebrewController.shared
        var failed = false
        for replacement in ["2", nil] {
            let manager = makeManager()
            brew.installed = [id: "1"]
            await manager.loadInstalledPackages()
            await wait { !manager.isLoadingPackages }
            precondition(manager.hasLoadedInstalledPackages)
            brew.pauseScanOnCasks = true
            let old = Task { await manager.loadInstalledPackages() }
            await wait { brew.scanGate != nil }
            brew.installed[id] = replacement
            HomebrewOperations.shared.installationChanged.send(id)
            precondition(!manager.hasLoadedInstalledPackages)
            brew.resumeScan()
            await old.value
            await wait { !manager.isLoadingPackages }
            let stale = !manager.hasLoadedInstalledPackages
            if stale { await manager.loadInstalledPackages() } // Browse on entry
            await wait { !manager.isLoadingPackages }
            let ok = stale && manager.hasLoadedInstalledPackages && manager.installedPackage(for: id)?.version == replacement
            print(ok ? "PASS" : "FAIL", "T08 Browse reload", replacement ?? "removed")
            failed = failed || !ok
        }
        if failed { exit(1) }
    }

    static func checkBatch(_ formula: HomebrewPackageID, _ cask: HomebrewPackageID) async throws {
        let manager = makeManager()
        let brew = HomebrewController.shared
        let ids = [formula, cask]
        brew.installed = [formula: "1", cask: "1"]
        brew.available = "2"
        await manager.refreshSpecificPackages(ids)
        brew.attempts = []
        brew.holdUpgrade = true
        let mixed = manager.startBatchUpgrade(ids + ids)!
        precondition(manager.startBatchUpgrade(ids) == nil)
        await wait { brew.upgradeGate != nil }
        // The queued cask becomes pinned outside the app while its peer upgrades.
        brew.pins[cask] = true
        brew.upgradeGate?.resume()
        brew.upgradeGate = nil
        let message = await mixed.value
        precondition(message?.contains("--cask transmission") == true && message?.contains("Unpin version") == true)
        precondition(brew.attempts == [formula] && manager.startBatchUpgrade(ids) == nil)
        precondition(manager.installedPackage(for: cask)?.isPinned == true && brew.isPinned(cask))
        precondition(manager.installedPackage(for: formula)?.version == "2")
        precondition(manager.installedByCategory[.outdated]?.map(\.id) == [cask])

        try await manager.setPinned(false, for: cask)
        brew.available = "3"
        await manager.refreshSpecificPackages(ids)
        brew.rejectUpgrade = true
        let failed = await manager.startBatchUpgrade(ids)!.value!
        precondition(failed.contains("--formula vendor/tap/transmission") && failed.contains("--cask transmission"))
        precondition(failed.contains("rejected upgrade") && !failed.contains("private-example"))
        precondition(manager.outdatedPackagesMap.count == 2 && ids.allSatisfy { !manager.upgrades.isBusy($0) })
        brew.rejectUpgrade = false
        let successful = await manager.startBatchUpgrade(ids)!.value
        precondition(successful == nil && brew.attempts == [formula] + ids + ids)
        precondition(manager.outdatedPackagesMap.isEmpty)

        brew.available = "4"
        await manager.refreshSpecificPackages(ids)
        brew.attempts = []
        brew.stopNextUpgrade = true
        let stopped = await manager.startBatchUpgrade(ids)!.value
        precondition(stopped == nil && brew.attempts == [formula], "Stop started the next upgrade")
        precondition(manager.outdatedPackagesMap.count == 2 && ids.allSatisfy { !manager.upgrades.isBusy($0) })
        brew.attempts = []
        let cancelled = manager.startBatchUpgrade(ids)!
        cancelled.cancel()
        _ = await cancelled.value
        precondition(brew.attempts.isEmpty && ids.allSatisfy { !manager.upgrades.isBusy($0) })

        let third = HomebrewPackageID(name: "other", isCask: false)
        let queue = ids + [third]
        for replaced in [false, true] {
            brew.attempts = []
            brew.installed = [formula: "1", cask: "1", third: "1"]
            brew.pins[cask] = false
            await manager.refreshSpecificPackages(queue)
            brew.holdUpgrade = true
            let task = manager.startBatchUpgrade(queue)!
            await wait { brew.upgradeGate != nil }
            if replaced { manager.removeInstalledPackage(cask) } else { brew.pins[cask] = true }
            await manager.refreshSpecificPackages([cask])
            brew.upgradeGate?.resume()
            brew.upgradeGate = nil
            let summary = await task.value
            precondition(replaced ? summary == nil : summary?.contains("Unpin version") == true)
            precondition(brew.attempts == [formula, third] && queue.allSatisfy { !manager.upgrades.isBusy($0) })
        }
    }

    static func checkVersionRefresh() async {
        let manager = HomebrewManager()
        let brew = HomebrewController.shared
        await manager.loadBrewVersion()
        precondition(manager.pinSupport == .unknown)
        await manager.loadAvailablePackages(appState: .shared)
        precondition(brew.versionReads == 1 && brew.browseUpdates == 0)
        brew.version = "5.1.12"
        let old = Task { await manager.checkForUpdate() }
        await wait { brew.checkGate != nil }
        let success = await manager.loadAvailablePackages(appState: .shared, forceRefresh: true)
        brew.checkGate?.resume()
        await old.value
        precondition(success == nil && manager.allAvailableCasks.count == 1)
        precondition(manager.pinSupport == .typed && brew.versionReads == 2 && brew.browseUpdates == 1)
        brew.version = nil
        brew.rejectMetadata = true
        let offline = await manager.loadAvailablePackages(appState: .shared, forceRefresh: true)
        precondition(offline?.contains("version") == true && offline?.contains("package list") == true)
        precondition(manager.brewVersion == "5.1.12" && manager.pinSupport == .unknown)
        precondition(manager.allAvailableCasks.count == 1 && !manager.isLoadingAvailablePackages)
        brew.version = "5.1.11"
        brew.rejectUpdate = true
        let failed = await manager.loadAvailablePackages(appState: .shared, forceRefresh: true)
        precondition(failed?.contains("package list") == true && failed?.contains("version") == false)
        precondition(manager.pinSupport == .formulaOnly && brew.versionReads == 4 && brew.browseUpdates == 3)
        brew.version = "5.1.12"
        await manager.checkForUpdate(refreshVersionOnFailure: true)
        precondition(manager.pinSupport == .typed && brew.versionReads == 5)
    }

    static func checkUninstall(_ formula: HomebrewPackageID, _ cask: HomebrewPackageID) async throws {
        let brew = HomebrewController.shared
        let other = HomebrewPackageID(name: "other/tap/transmission", isCask: false)
        let ids = [formula, cask, other]
        let manager = makeManager()
        brew.installed = [formula: "1", cask: "1", other: "1"]
        await manager.refreshSpecificPackages(ids)

        func reject(_ request: HomebrewUninstallRequest) {
            let task = manager.startUninstall(request, operation: { _ in fatalError() }, completion: { _ in fatalError() })
            precondition(task == nil, "Stale confirmation started an uninstall")
        }

        // Opening a dialog doesn't claim the package. A stale OK cannot override
        // a cancellation, a later command or a queued batch member.
        let cancelled = manager.prepareUninstall(formula)!
        manager.upgrades.cancelUninstall(cancelled)
        reject(cancelled)
        let delayed = manager.prepareUninstall(formula)!
        precondition(manager.upgrades.begin([formula], outdated: manager.outdatedPackagesMap) == [formula])
        precondition(manager.prepareUninstall(formula) == nil)
        reject(delayed)
        manager.upgrades.finish(formula)
        reject(delayed)
        let beforePin = manager.prepareUninstall(formula)!
        let pin = manager.startPinChange(true, for: formula)!
        precondition(manager.prepareUninstall(formula) == nil)
        reject(beforePin)
        try await pin.value
        reject(beforePin)
        try await manager.setPinned(false, for: formula)
        let oldVersion = manager.prepareUninstall(formula)!
        brew.installed[formula] = "1_1"
        await manager.refreshSpecificPackages([formula])
        reject(oldVersion)

        // A dependency conflict releases the first claim before offering the retry.
        var retry: HomebrewUninstallRequest?
        let first = manager.prepareUninstall(formula)!
        let failed = manager.startUninstall(first) { _ in throw FixtureError.rejected } completion: { result in
            guard case .failure(FixtureError.rejected) = result else { fatalError() }
            retry = manager.prepareUninstall(formula)
        }
        await failed!.value
        precondition(manager.installedPackage(for: formula) != nil && manager.outdatedPackagesMap.count == 3)
        let confirmed = retry!
        var gate: CheckedContinuation<Void, Never>?
        let task = manager.startUninstall(confirmed) { id in
            precondition(id == formula)
            await withCheckedContinuation { gate = $0 }
        } completion: { result in
            guard case .failure(is CancellationError) = result else { fatalError() }
        }
        precondition(manager.upgrades.isUninstalling(formula))
        reject(confirmed)
        precondition(manager.prepareUninstall(formula) == nil)
        precondition(manager.startPinChange(true, for: formula) == nil)
        precondition(manager.upgrades.begin(ids, outdated: manager.outdatedPackagesMap) == [cask, other])
        manager.upgrades.finish(cask)
        manager.upgrades.finish(other)
        await wait { gate != nil }
        do { try await manager.upgradePackage(formula); preconditionFailure("Overlapping upgrade") }
        catch is CancellationError {}
        task!.cancel()
        gate!.resume()
        await task!.value
        precondition(!manager.upgrades.isBusy(formula) && manager.outdatedPackagesMap.count == 3)

        // Neither a delayed confirmation nor a late success can remove a reinstall.
        let stale = manager.prepareUninstall(formula)!
        manager.removeInstalledPackage(formula)
        precondition(manager.prepareUninstall(formula) == nil)
        await manager.refreshSpecificPackages([formula])
        reject(stale)
        let replaced = manager.startUninstall(manager.prepareUninstall(formula)!) { _ in
            manager.removeInstalledPackage(formula)
            await manager.refreshSpecificPackages([formula])
        } completion: { result in
            guard case .failure(is CancellationError) = result else { fatalError() }
        }
        await replaced!.value
        precondition(manager.installedPackage(for: formula) != nil)
        let success = manager.startUninstall(manager.prepareUninstall(formula)!) { id in
            precondition(id == formula)
            brew.installed[id] = nil
        } completion: { result in
            guard case .success = result else { fatalError() }
        }
        await success!.value
        precondition(!manager.upgrades.isBusy(formula) && manager.installedPackage(for: formula) == nil)
        precondition(Set(manager.outdatedPackagesMap.keys) == [cask, other])
    }

    static func checkPinDuringScan(_ target: HomebrewPackageID, _ peer: HomebrewPackageID) async throws {
        let brew = HomebrewController.shared
        for full in [true, false] {
            for pinned in [true, false] {
                let manager = makeManager()
                brew.installed = [target: "1", peer: "1"]
                brew.pins[target] = pinned
                brew.available = "2"
                await manager.refreshSpecificPackages([target, peer])
                // Hold an old target snapshot, including while a full scan reads casks.
                brew.pauseScanOnCasks = full || target.isCask
                brew.available = "3"
                let scan = Task {
                    if full { await manager.loadInstalledPackages() }
                    else { await manager.refreshSpecificPackages([target]) }
                }
                await wait { brew.scanGate != nil }
                try await manager.setPinned(!pinned, for: target)
                if full {
                    // Finishing a newer targeted scan must not release the older scan's pin guard.
                    await manager.refreshSpecificPackages([peer])
                }
                brew.resumeScan()
                await scan.value
                await wait { !manager.isLoadingPackages }
                precondition(manager.installedPackage(for: target)?.isPinned == !pinned, "Stale pin snapshot")
                precondition(manager.outdatedPackagesMap[target]?.available == "3", "Lost target check")
                precondition(manager.outdatedPackagesMap[peer]?.available == (full ? "3" : "2"))

                // A later scan must still accept changes made outside this manager.
                brew.pins[target] = pinned
                await manager.refreshSpecificPackages([target])
                precondition(manager.installedPackage(for: target)?.isPinned == pinned)
            }
        }
    }

    static func checkCategorySnapshot(_ formula: HomebrewPackageID, _ cask: HomebrewPackageID) async throws {
        let manager = makeManager()
        let brew = HomebrewController.shared
        let replacement = HomebrewPackageID(name: "other/tap/transmission", isCask: false)
        brew.installed = [formula: "1", cask: "1"]
        await manager.refreshSpecificPackages([formula, cask])
        brew.installed = [replacement: "1", cask: "1"]
        brew.pauseChecks = true
        let task = Task { await manager.refreshSpecificPackages([formula, replacement, cask]) }
        await wait { brew.pending[[replacement, cask]] != nil }
        // A retained Update All action can still hold the old list of IDs.
        let batch = manager.upgrades.begin([formula, cask], outdated: manager.outdatedPackagesMap)
        precondition(batch == [cask], "Batch still targets a removed formula")
        precondition(manager.installedFormulae.map(\.id) == [replacement])
        precondition(manager.installedByCategory[.formulae]?.map(\.id) == [replacement], "Stale category")
        precondition(manager.installedByCategory[.outdated]?.map(\.id) == [cask])
        precondition(Set(manager.outdatedPackagesMap.keys) == [cask], "Removed formula still counted")
        try await manager.upgradePackage(cask)
        manager.upgrades.finish(cask)
        brew.pending.removeValue(forKey: [replacement, cask])!.resume()
        await task.value
        brew.pauseChecks = false
        precondition(brew.installed == [replacement: "1", cask: brew.available])
        precondition(Set(manager.outdatedPackagesMap.keys) == [replacement])
    }

    static func checkPinLifetime(_ target: HomebrewPackageID, _ peer: HomebrewPackageID) async throws {
        let manager = makeManager()
        let brew = HomebrewController.shared
        brew.installed = [target: "1", peer: "1"]
        await manager.refreshSpecificPackages([target, peer])
        brew.holdPin = true
        let pin = Task { try await manager.setPinned(true, for: target) }
        await wait { brew.pinGate != nil }
        let claims = manager.beginBatchUpgrade([target, peer])
        precondition(claims == [peer], "Pinning must exclude only the affected upgrade")
        manager.upgrades.finish(peer)
        let count = brew.pinCalls
        try? await manager.setPinned(true, for: target)
        precondition(brew.pinCalls == count, "Second row started the same pin command")

        // The command already changed disk, but its reply belongs to the old installation.
        manager.removeInstalledPackage(target)
        brew.pins[target] = false
        await manager.refreshSpecificPackages([target])
        brew.pinGate?.resume()
        brew.pinGate = nil
        _ = try? await pin.value
        precondition(manager.installedPackage(for: target)?.isPinned == false, "Old reply affected reinstall")
        brew.rejectPin = true
        do { try await manager.setPinned(true, for: target); preconditionFailure("Expected failed pin") }
        catch FixtureError.rejected {}
        precondition(manager.installedPackage(for: target)?.isPinned == false)
        brew.rejectPin = false
        try await manager.setPinned(true, for: target)
        precondition(manager.installedPackage(for: target)?.isPinned == true)

        // A queued batch member also belongs only to the original installation.
        precondition(manager.upgrades.begin([target], outdated: manager.outdatedPackagesMap) == [target])
        brew.installed[target] = nil
        await manager.refreshSpecificPackages([target])
        brew.installed[target] = "1"
        brew.pins[target] = false
        await manager.refreshSpecificPackages([target])
        do { try await manager.upgradePackage(target); preconditionFailure("Batch upgraded a reinstall") }
        catch is CancellationError {}
        manager.upgrades.finish(target)
        try await manager.upgradePackage(target)
        precondition(brew.installed[target] == brew.available)
    }

    static func checkUpgradePin(_ target: HomebrewPackageID, _ peer: HomebrewPackageID) async throws {
        let manager = makeManager()
        let brew = HomebrewController.shared
        brew.installed = [target: "1", peer: "1"]
        brew.pins[target] = true
        await manager.refreshSpecificPackages([target, peer])
        precondition(manager.beginBatchUpgrade([target, peer, peer]) == [peer])
        manager.upgrades.finish(peer)
        precondition(!manager.canUpgradeInBatch(target))
        do { try await manager.upgradePackage(target); preconditionFailure("Batch ignored a pin") }
        catch is CancellationError {}
        for version in target.isCask ? ["", "5.1.11"] : [""] {
            let count = brew.pinCalls
            manager.brewVersion = version
            do { try await manager.upgradePackage(target, temporarilyUnpin: true); preconditionFailure("Lost support") }
            catch is CancellationError {}
            precondition(brew.pinCalls == count && brew.isPinned(target) && brew.installed[target] == "1")
        }
        manager.brewVersion = "5.1.12"
        brew.rejectUpgrade = true
        brew.holdUpgrade = true
        let upgrade = Task { try await manager.upgradePackage(target, temporarilyUnpin: true) }
        await wait { brew.upgradeGate != nil }
        precondition(!brew.isPinned(target))
        let count = brew.pinCalls
        try? await manager.setPinned(true, for: target)
        precondition(brew.pinCalls == count, "Manual pin interfered with temporary unpin")
        brew.pauseScanOnCasks = true
        let full = Task { await manager.loadInstalledPackages() }
        await wait { brew.scanGate != nil }
        brew.upgradeGate?.resume()
        brew.upgradeGate = nil
        do { try await upgrade.value; preconditionFailure("Expected failed upgrade") }
        catch FixtureError.rejected {}
        brew.resumeScan()
        await full.value
        await wait { !manager.isLoadingPackages }
        precondition(brew.isPinned(target) && manager.installedPackage(for: target)?.isPinned == true)
        brew.rejectPin = true
        do {
            try await manager.upgradePackage(target, temporarilyUnpin: true)
            preconditionFailure("Both errors must be reported")
        } catch let error as HomebrewManager.PinRestoreError {
            precondition(error.id == target && error.upgradeError is FixtureError && error.pinError is FixtureError)
        }
        precondition(manager.installedPackage(for: target)?.isPinned == false && manager.outdatedPackagesMap[target] != nil)
        brew.rejectPin = false
        try await manager.setPinned(true, for: target)
        brew.rejectUpgrade = false

        // Cancellation and an intervening version refresh must not suppress restoration.
        brew.holdUpgrade = true
        let cancelled = Task { try await manager.upgradePackage(target, temporarilyUnpin: true) }
        await wait { brew.upgradeGate != nil }
        manager.brewVersion = ""
        cancelled.cancel()
        brew.upgradeGate?.resume()
        brew.upgradeGate = nil
        do { try await cancelled.value; preconditionFailure("Expected a cancellation") }
        catch is CancellationError {}
        precondition(brew.isPinned(target) && manager.outdatedPackagesMap[target] != nil)
        manager.brewVersion = "5.1.12"
        try await manager.upgradePackage(target, temporarilyUnpin: true)
        precondition(brew.isPinned(target) && manager.outdatedPackagesMap[target] == nil)
    }

    static func wait(_ ready: () -> Bool) async {
        for _ in 0..<1000 {
            if ready() { return }
            await Task.yield()
        }
        preconditionFailure("Expected the operation to reach its gate")
    }
}

enum FixtureError: LocalizedError {
    case rejected, pinned
    var errorDescription: String? {
        switch self {
        case .pinned: return "Unpin version"
        case .rejected: return "rejected upgrade /synthetic/private-example/file\nhttps://private-example.invalid\nAuthorization: Bearer <private-example>"
        }
    }
}

@MainActor final class HomebrewController {
    static let shared = HomebrewController()
    var installed: [HomebrewPackageID: String] = [:]
    var available = "2"
    var pins: [HomebrewPackageID: Bool] = [:]
    var rejectPin = false
    var rejectUpgrade = false
    var pauseScanOnCasks: Bool?
    var scanGate: CheckedContinuation<Void, Never>?
    var holdPin = false
    var pinCalls = 0
    var pinGate: CheckedContinuation<Void, Never>?
    var holdUpgrade = false
    var upgradeGate: CheckedContinuation<Void, Never>?
    var pauseChecks = false
    var pending: [Set<HomebrewPackageID>: CheckedContinuation<Void, Never>] = [:]
    var attempts: [HomebrewPackageID] = []
    var version: String?
    var versionReads = 0
    var browseUpdates = 0
    var rejectUpdate = false
    var rejectMetadata = false
    var stopNextUpgrade = false
    var checkGate: CheckedContinuation<Void, Never>?

    func installationRootNumber(_ id: HomebrewPackageID) -> UInt64? { installed[id] == nil ? nil : 1 }
    func receiptUnavailable(_ id: HomebrewPackageID, root: UInt64?) -> Bool {
        !installationIsAbsent(id) && installation(id) == nil
    }
    func installationIsAbsent(_ id: HomebrewPackageID) -> Bool { installed[id] == nil }
    func caskBundlePaths(_ id: HomebrewPackageID) -> Set<URL> { [] }
    func installation(_ id: HomebrewPackageID) -> HomebrewInstallation? {
        installed[id].map { HomebrewInstallation(id: id, root: 1, versions: [$0: 1]) }
    }
    func verify(_ expected: HomebrewInstallation) throws {
        guard installation(expected.id) == expected else { throw HomebrewInstallationChanged(id: expected.id) }
    }

    func upgradePackage(_ id: HomebrewPackageID, beforeLaunch: @MainActor () throws -> Void = {}) async throws {
        try beforeLaunch()
        guard !isPinned(id) else { throw FixtureError.pinned }
        attempts.append(id)
        if stopNextUpgrade {
            stopNextUpgrade = false
            throw CancellationError()
        }
        if holdUpgrade {
            holdUpgrade = false
            await withCheckedContinuation { upgradeGate = $0 }
        }
        try Task.checkCancellation()
        if rejectUpgrade { throw FixtureError.rejected }
        installed[id] = available
    }

    func isPinned(_ id: HomebrewPackageID) -> Bool { pins[id] == true }

    func setPinned(
        _ pinned: Bool, for id: HomebrewPackageID, using support: HomebrewPinSupport,
        beforeLaunch: @MainActor () throws -> Void = {}
    ) async throws {
        try Task.checkCancellation()
        try beforeLaunch()
        precondition(support == .typed && id.fullName == (id.isCask ? "transmission" : "vendor/tap/transmission"))
        pinCalls += 1
        if rejectPin && pinned { throw FixtureError.rejected }
        pins[id] = pinned
        if holdPin {
            holdPin = false
            await withCheckedContinuation { pinGate = $0 }
        }
    }

    func streamInstalledPackages(
        cask: Bool, _ found: (String, String?, String, String, Bool, String?, String?, Bool) -> Void
    ) async throws {
        for (id, version) in installed where id.isCask == cask {
            found(id.name, nil, "", version, isPinned(id), id.tap, nil, true)
        }
        if pauseScanOnCasks == cask {
            pauseScanOnCasks = nil
            await withCheckedContinuation { scanGate = $0 }
        }
    }

    func resumeScan() {
        scanGate?.resume()
        scanGate = nil
    }

    func getOutdatedPackagesHybrid(
        formulae: [InstalledPackage], casks: [InstalledPackage]
    ) async -> [HomebrewOutdatedPackage] {
        let packages = formulae + casks
        let updates = packages.filter { $0.version != available }.map {
            HomebrewOutdatedPackage(id: $0.id, installedVersion: $0.version!, availableVersion: available)
        }
        if pauseChecks {
            await withCheckedContinuation { pending[Set(packages.map(\.id))] = $0 }
        }
        return updates
    }

    func getBrewVersion() async throws -> String {
        versionReads += 1
        guard let version else { throw FixtureError.rejected }
        return version
    }
    func updateBrew() async throws {
        browseUpdates += 1
        if rejectUpdate { throw FixtureError.rejected }
    }
    func loadMinimalPackageMetadata(cask: Bool) async throws -> [(String, String?, String?, String?, String?)] {
        if rejectMetadata { throw FixtureError.rejected }
        return [("sample", nil, nil, "1", nil)]
    }

    // Other manager dependencies must never run in the fixture.
    func loadTaps() async throws -> [HomebrewTapInfo] { fatalError() }
    func checkForBrewUpdate() async throws -> (current: String, latest: String, updateAvailable: Bool) {
        if rejectUpdate { throw FixtureError.rejected }
        await withCheckedContinuation { checkGate = $0 }
        return ("5.1.11", "5.1.12", true)
    }
    func calculateCacheSize() async -> (bytes: Int64, text: String) { fatalError() }
    func getAnalyticsStatus() async throws -> Bool { fatalError() }
}

struct AppInfo {
    let appName: String, cask: String?, path: URL, appVersion: String, appBuildNumber: String?
}
struct AppState {
    static let shared = AppState()
    let sortedApps: [AppInfo] = []
}
struct UpdaterDebugLogger {
    static let shared = UpdaterDebugLogger()
    func generateDebugReport() -> String { "" }
}
func printOS(_ message: String) { print(message) }
extension String { var sortKey: String { self } }
