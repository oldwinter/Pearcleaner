// Added in this fork to exercise the production manager with isolated Brew responses.
// Run from the repository root on macOS. The temporary module supplies only Combine.
// tmp=$(mktemp -d)
// echo '@_exported import Combine' | swiftc -emit-module -module-name AlinFoundation -emit-module-path "$tmp/AlinFoundation.swiftmodule" -
// swiftc -I "$tmp" Pearcleaner/Logic/Brew/Homebrew{Manager,Package,Tap}.swift Tests/Brew/HomebrewManagerTests.swift -o "$tmp/check" && HOME="$tmp" CFFIXED_USER_HOME="$tmp" "$tmp/check"

import Foundation

@main @MainActor
struct HomebrewManagerTests {
    static func main() async throws {
        let brew = HomebrewController.shared
        let formula = HomebrewPackageID(name: "vendor/tap/transmission", isCask: false)
        let cask = HomebrewPackageID(name: "transmission", isCask: true)
        for (target, peer) in [(formula, cask), (cask, formula)] {
            let manager = HomebrewManager()
            brew.pinned = false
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
            try await manager.upgradePackage(target, temporarilyUnpin: true)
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

            brew.pinned.toggle()
            await manager.refreshSpecificPackages([formula])
            precondition(manager.installedPackage(for: formula)?.isPinned == brew.pinned)
        }
        print("Homebrew upgrade, retry, pin and overlapping refresh checks passed")
    }

    static func wait(_ ready: () -> Bool) async {
        for _ in 0..<1000 {
            if ready() { return }
            await Task.yield()
        }
        preconditionFailure("Expected a version check to reach its gate")
    }
}

enum FixtureError: Error { case rejected }

@MainActor final class HomebrewController {
    static let shared = HomebrewController()
    var installed: [HomebrewPackageID: String] = [:]
    var available = "2"
    var pinned = false
    var rejectPin = false
    var rejectUpgrade = false
    var pauseChecks = false
    var pending: [Set<HomebrewPackageID>: CheckedContinuation<Void, Never>] = [:]

    func upgradePackage(_ id: HomebrewPackageID) async throws {
        precondition(id.isCask || !pinned)
        if rejectUpgrade { throw FixtureError.rejected }
        installed[id] = available
    }

    func pinPackage(name: String) async throws {
        precondition(name == "vendor/tap/transmission")
        if rejectPin { throw FixtureError.rejected }
        pinned = true
    }

    func unpinPackage(name: String) async throws {
        precondition(name == "vendor/tap/transmission" && pinned)
        pinned = false
    }

    func streamInstalledPackages(
        cask: Bool, _ found: (String, String?, String, String, Bool, String?, String?, Bool) -> Void
    ) async throws {
        for (id, version) in installed where id.isCask == cask {
            found(id.name, nil, "", version, !cask && pinned, id.tap, nil, true)
        }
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

    // Other manager dependencies must never run in the fixture.
    func loadTaps() async throws -> [HomebrewTapInfo] { fatalError() }
    func getBrewVersion() async throws -> String { fatalError() }
    func checkForBrewUpdate() async throws -> (current: String, latest: String, updateAvailable: Bool) { fatalError() }
    func calculateCacheSize() async -> (bytes: Int64, text: String) { fatalError() }
    func getAnalyticsStatus() async throws -> Bool { fatalError() }
    func updateBrew() async throws { fatalError() }
    func loadMinimalPackageMetadata(cask: Bool) async throws -> [(String, String?, String?, String?, String?)] { fatalError() }
}

struct AppState {
    static let shared = AppState()
    let sortedApps: [(appName: String, cask: String?)] = []
}
struct UpdaterDebugLogger {
    static let shared = UpdaterDebugLogger()
    func generateDebugReport() -> String { "" }
}
func printOS(_ message: String) { print(message) }
extension String { var sortKey: String { self } }
