//
//  HomebrewManager.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/01/25.
//

// Modified in this fork: coordinate scans and package operations, including confirmed uninstall attempts.
// Modified by oldwinter to share cask pin state and protect pinned packages during updates.
// Modified by oldwinter to reconcile external pins, summarize batch failures and reload pin support on Refresh.
// Modified by oldwinter to synchronize app offers, stop queued upgrades and report incomplete refreshes.
// Modified by oldwinter to announce initial pins and separate stale queue entries from active cancellation.
// Modified by oldwinter to stop a cancelled Browse refresh without discarding pin support.
// Modified by oldwinter to share installation reservations and successful upgrades with Apps Updater.
// Modified by oldwinter to keep confirmed pins effective for app updates through restoration.
// Modified by oldwinter to distinguish an active cask metadata swap from a replacement installation.
// Modified by oldwinter to retain incomplete scans and match Browse rows by staged app path.
// Modified by oldwinter to compare linked versions and withhold actions while receipts are unavailable.
// Modified by oldwinter to notice a replacement while a previously verified receipt is unavailable.

import Foundation
import Combine
import AlinFoundation

enum InstalledCategory: String, CaseIterable {
    case outdated = "Outdated"
    case formulae = "Formulae"
    case casks = "Casks"

    var icon: String {
        switch self {
        case .outdated: return "arrow.triangle.2.circlepath"
        case .formulae: return "terminal"
        case .casks: return "shippingbox"
        }
    }
}

enum AvailableCategory: String, CaseIterable {
    case formulae = "Formulae"
    case casks = "Casks"

    var icon: String {
        switch self {
        case .formulae: return "terminal"
        case .casks: return "shippingbox"
        }
    }
}

// Both pages use the same prefix. Share operations, not their scan results.
@MainActor
final class HomebrewOperations: ObservableObject {
    static let shared = HomebrewOperations()
    // Snapshot actual bundle links once per reservation, before even a
    // temporary unpin can clear the marker or an app reload clears its list.
    private(set) var occupiedPaths: [HomebrewPackageID: Set<URL>] = [:]
    @Published var upgrades = HomebrewUpgradeState() {
        didSet {
            let busy = upgrades.busyCasks
            let previous = oldValue.busyCasks
            for id in previous.subtracting(busy) { occupiedPaths[id] = nil }
            for id in busy.subtracting(previous) {
                let links = HomebrewController.shared.caskBundlePaths(id)
                occupiedPaths[id] = links.isEmpty ? Set(AppState.shared.sortedApps.compactMap {
                    id.matchesCask($0.cask) ? $0.path.brewBundleURL : nil
                }) : links
            }
        }
    }
    let installationChanged = PassthroughSubject<HomebrewPackageID, Never>()
    let removedBundlePaths = PassthroughSubject<Set<URL>, Never>()

    // A check may have started before Browse first learned these links.
    // Publish the verified old targets even after the Caskroom entry is gone.
    private(set) var removedPaths: Set<URL> = []

    func reportRemoval(_ id: HomebrewPackageID, paths: Set<URL>) {
        // The ID notification is synchronous. Let its consumers distinguish
        // the removed target from unrelated copies with the same cask hint.
        let previous = removedPaths
        removedPaths = paths
        defer { removedPaths = previous }
        if !paths.isEmpty { removedBundlePaths.send(paths) }
        installationChanged.send(id)
    }

    func changedBundlePaths(for id: HomebrewPackageID) -> Set<URL> {
        guard id.isCask else { return [] }
        if !removedPaths.isEmpty { return removedPaths }
        return occupiedPaths[id] ?? HomebrewController.shared.caskBundlePaths(id)
    }

    // Carry the original confirmation through the native and dependency paths.
    // A concurrent Files or Tap command cannot borrow another task's reservation.
    @TaskLocal static var uninstallRequest: HomebrewUninstallRequest?

    private var activeUpgrades: [HomebrewPackageID: HomebrewInstallation] = [:]

    func beginUpgrade(_ id: HomebrewPackageID, selection: HomebrewInstallation?) throws {
        try upgrades.checkInstallation(id)
        guard let selection, selection.id == id else { throw HomebrewInstallationChanged(id: id) }
        try HomebrewController.shared.verify(selection)
        activeUpgrades[id] = selection
    }

    func checkUpgrade(_ id: HomebrewPackageID, allowVersionChange: Bool = false, allowAddedKeg: Bool = false) throws {
        guard let original = activeUpgrades[id], !upgrades.wasRemoved(id),
              let current = HomebrewController.shared.installation(id), current.root == original.root else {
            throw HomebrewInstallationChanged(id: id)
        }
        if !allowVersionChange && original != current {
            // A link/postinstall failure can leave one new keg. Restore only
            // if the tap and every original version directory are intact.
            guard allowAddedKeg, !id.isCask, !original.versions.isEmpty,
                  current.versions.count == original.versions.count + 1,
                  original.versions.allSatisfy({ current.versions[$0.key] == $0.value }) else {
                throw HomebrewInstallationChanged(id: id)
            }
        }
        // Freeze the post-upgrade versions again before waiting to re-pin.
        activeUpgrades[id] = current
    }

    func endUpgrade(_ id: HomebrewPackageID) { activeUpgrades[id] = nil }

    // A rescan clears sortedApps while reloading. Keep the paths for cached rows
    // that predate cask adoption, as well as the receipt ID for new scan results.
    private(set) var temporaryPins: [HomebrewPackageID: Set<URL>] = [:]

    func beginTemporaryUnpin(_ id: HomebrewPackageID) {
        temporaryPins[id] = occupiedPaths[id] ?? HomebrewController.shared.caskBundlePaths(id).union(
            AppState.shared.sortedApps.compactMap { id.matchesCask($0.cask) ? $0.path.brewBundleURL : nil }
        )
        NotificationCenter.default.post(name: .homebrewPinsChanged, object: Set([id]))
    }

    func endTemporaryUnpin(_ id: HomebrewPackageID) {
        temporaryPins[id] = nil
        // Invalidate even if restoration failed and the disk marker is still absent.
        NotificationCenter.default.post(name: .homebrewPinsChanged, object: Set([id]))
    }
}

@MainActor
class HomebrewManager: ObservableObject {
    // Lightweight models for Browse tab Installed section (fast streaming)
    @Published var installedFormulae: [InstalledPackage] = []
    @Published var installedCasks: [InstalledPackage] = []
    @Published private(set) var outdatedPackagesMap: [HomebrewPackageID: OutdatedVersionInfo] = [:]
    private let operations = HomebrewOperations.shared
    private var observations = Set<AnyCancellable>()
    var upgrades: HomebrewUpgradeState {
        get { operations.upgrades }
        set { operations.upgrades = newValue }
    }

    init() {
        operations.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }.store(in: &observations)
        operations.installationChanged.sink { [weak self] id in
            self?.clearOutdatedStatus(for: id)
            // An offer is not an installation receipt. Re-read the installed
            // version on the next Browse visit, including after Apps Updater.
            self?.installationRevision += 1
            self?.hasLoadedInstalledPackages = false
        }.store(in: &observations)
    }

    @Published private var refreshes = HomebrewRefreshState()
    var isLoadingPackages: Bool { refreshes.isLoadingPackages }
    var isLoadingOutdated: Bool { refreshes.isLoadingOutdated }

    // Organized categories for Browse tab (matches UpdateManager pattern)
    @Published var installedByCategory: [InstalledCategory: [HomebrewSearchResult]] = [:]
    @Published var availableByCategory: [AvailableCategory: [HomebrewSearchResult]] = [:]

    @Published var availableTaps: [HomebrewTapInfo] = []
    @Published var isLoadingTaps: Bool = false
    @Published var brewVersion: String = "" {
        didSet { pinSupport = HomebrewPinSupport(brewVersion) }
    }
    @Published private(set) var pinSupport = HomebrewPinSupport.unknown
    @Published var latestBrewVersion: String = ""
    @Published var updateAvailable: Bool = false
    @Published var cacheSize: Int64 = 0 // Swift-calculated cache size (instant)
    @Published var analyticsEnabled: Bool = false
    @Published var isCheckingAnalytics: Bool = false

    // Browse tab cached packages
    @Published var allAvailableFormulae: [HomebrewSearchResult] = []
    @Published var allAvailableCasks: [HomebrewSearchResult] = []

    // Track if initial data has been loaded for session
    private var installationRevision = 0
    var hasLoadedInstalledPackages: Bool = false
    var hasLoadedAvailablePackages: Bool = false
    @Published var isLoadingAvailablePackages: Bool = false

    // Maintenance tab refresh trigger
    @Published var maintenanceRefreshTrigger: Bool = false

    var allPackages: [InstalledPackage] {
        return installedFormulae + installedCasks
    }

    var outdatedPackages: [InstalledPackage] {
        allPackages.filter { outdatedPackagesMap[$0.id] != nil }
    }

    // Keep the last verified identity for pending commands and replacement
    // detection, but never offer it as a new selection after a failed read.
    private var missingReceipts = Set<HomebrewPackageID>()

    private func cachedPackage(for id: HomebrewPackageID) -> InstalledPackage? {
        let packages = id.isCask ? installedCasks : installedFormulae
        return packages.first { $0.id == id }
    }

    func installedPackage(for id: HomebrewPackageID) -> InstalledPackage? {
        guard var package = cachedPackage(for: id) else { return nil }
        if missingReceipts.contains(id) { package.installation = nil }
        return package
    }

    // After one retry, recheck only unresolved receipts on entry. Legacy
    // packages can lack a receipt permanently without forcing a full scan.
    func hasReceiptChanges() -> Bool {
        missingReceipts.contains { id in
            let root = cachedPackage(for: id)?.installation?.root
            return !HomebrewController.shared.receiptUnavailable(id, root: root)
        }
    }

    func setPinned(_ pinned: Bool, for id: HomebrewPackageID) async throws {
        guard let task = startPinChange(pinned, for: id) else { throw CancellationError() }
        try await task.value
    }

    // Reserve the row before returning from the button action. Update All can
    // run in the same turn, before the task starts or SwiftUI redraws.
    @discardableResult
    func startPinChange(_ pinned: Bool, for id: HomebrewPackageID) -> Task<Void, Error>? {
        let support = pinSupport
        guard support.allows(id), let original = installedPackage(for: id)?.installation,
              upgrades.startCommand(id, upgrading: false) else { return nil }
        return Task {
            defer { upgrades.endCommand(id) }
            try await writePin(pinned, for: id, using: support) {
                try self.upgrades.checkInstallation(id)
                try HomebrewController.shared.verify(original)
            }
        }
    }

    // Manual changes and temporary unpin/restore share the same disk merge policy.
    private func writePin(
        _ pinned: Bool, for id: HomebrewPackageID, using support: HomebrewPinSupport,
        beforeLaunch: @MainActor () throws -> Void
    ) async throws {
        try upgrades.checkInstallation(id)
        var launched = false
        do {
            try await HomebrewController.shared.setPinned(pinned, for: id, using: support) {
                try beforeLaunch()
                launched = true
            }
        } catch {
            // Only our own attempted write may need reconciliation. Never
            // publish a replacement's marker or mask the original failure.
            if launched { try? publishPin(HomebrewController.shared.isPinned(id), for: id) }
            throw error
        }
        try publishPin(pinned, for: id)
    }

    private func publishPin(_ pinned: Bool, for id: HomebrewPackageID) throws {
        // A removal followed by a reinstall can reuse the same package ID.
        if !upgrades.isUninstalling(id) { try upgrades.checkInstallation(id) }
        let list = id.isCask ? \HomebrewManager.installedCasks : \HomebrewManager.installedFormulae
        guard let index = self[keyPath: list].firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        refreshes.recordPin(pinned, for: id)
        let changed = self[keyPath: list][index].isPinned != pinned
        self[keyPath: list][index].isPinned = pinned
        if changed && operations.temporaryPins[id] == nil {
            NotificationCenter.default.post(name: .homebrewPinsChanged, object: Set([id]))
        }
    }

    func canUpgradeInBatch(_ id: HomebrewPackageID) -> Bool {
        guard !upgrades.isBusy(id), let package = installedPackage(for: id) else { return false }
        return package.installation != nil && !package.isPinned
    }

    func beginBatchUpgrade(_ ids: [HomebrewPackageID]) -> [HomebrewPackageID] {
        let eligible = ids.filter(canUpgradeInBatch)
        return upgrades.begin(eligible, outdated: outdatedPackagesMap)
    }

    /// Claim synchronously and keep even failed items reserved until the batch settles.
    func startBatchUpgrade(_ ids: [HomebrewPackageID]) -> Task<String?, Never>? {
        let targets = beginBatchUpgrade(ids).compactMap(installedPackage(for:))
        guard !targets.isEmpty else { return nil }
        return Task {
            defer { for package in targets { upgrades.finish(package.id) } }
            var updated: [HomebrewPackageID] = []
            var failures: [String] = []
            for package in targets {
                let id = package.id
                guard !Task.isCancelled else { break }
                // A queued installation may have disappeared or been replaced.
                // Skip it before starting a command so Stop always ends the batch.
                guard outdatedPackagesMap[id] != nil, installedPackage(for: id) != nil,
                      upgrades.startCommand(id, upgrading: true) else { continue }
                defer { upgrades.endCommand(id) }
                let name = "\(id.kindFlag) \(id.fullName)"
                if package.isPinned {
                    failures.append(String(localized: "(Skipped \(name))") + "\n" + String(localized: "Unpin version"))
                    continue
                }
                var launched = false
                do {
                    try await performUpgrade(package, using: pinSupport) { launched = true }
                    updated.append(id)
                } catch is CancellationError {
                    // Stop cancels the active process, not the enclosing Swift task.
                    break
                } catch {
                    if !launched && installedPackage(for: id)?.isPinned == true {
                        failures.append(String(localized: "(Skipped \(name))") + "\n" + homebrewErrorDetail(error))
                    } else {
                        failures.append(String(localized: "Operation failed: \(name)") + "\n" + homebrewErrorDetail(error))
                    }
                }
            }
            await refreshSpecificPackages(updated)
            guard !failures.isEmpty else { return nil }
            return ([String(localized: "Update All")] + failures).joined(separator: "\n\n")
        }
    }

    struct PinRestoreError: LocalizedError {
        let id: HomebrewPackageID
        let upgradeError: Error?
        let pinError: Error

        var errorDescription: String? {
            let pin = "\(String(localized: "Pin version")) — \(id.fullName)\n\(pinError.localizedDescription)"
            return [pin, upgradeError?.localizedDescription].compactMap { $0 }.joined(separator: "\n")
        }
    }

    func upgradePackage(_ id: HomebrewPackageID, temporarilyUnpin: Bool = false, selected: InstalledPackage? = nil) async throws {
        // Only an explicit single update may lift a pin. Keep its command syntax
        // stable even if the maintenance view reloads the version mid-upgrade.
        let support = pinSupport
        guard let package = selected ?? installedPackage(for: id), package.id == id,
              temporarilyUnpin ? support.allows(id) : !package.isPinned,
              upgrades.startCommand(id, upgrading: true) else {
            throw CancellationError()
        }
        defer { upgrades.endCommand(id) }
        try await performUpgrade(package, using: support)
    }

    private func performUpgrade(
        _ package: InstalledPackage, using support: HomebrewPinSupport, onLaunch: @MainActor () -> Void = {}
    ) async throws {
        let id = package.id
        try operations.beginUpgrade(id, selection: package.installation)
        defer { operations.endUpgrade(id) }
        // Confirmation may outlive an external unpin. Only restore a marker
        // present when we actually started lifting it, never a cached pin.
        let liftPin = package.isPinned && HomebrewController.shared.isPinned(id)
        if liftPin { operations.beginTemporaryUnpin(id) }
        defer { if liftPin { operations.endTemporaryUnpin(id) } }
        var unpinStarted = false
        var upgradeError: Error?
        var launched = false
        do {
            if liftPin {
                try await writePin(false, for: id, using: support) {
                    try self.operations.checkUpgrade(id)
                    guard HomebrewController.shared.isPinned(id) else { throw CancellationError() }
                    unpinStarted = true
                }
            } else if package.isPinned {
                try publishPin(false, for: id)
            }
            try await HomebrewController.shared.upgradePackage(id) {
                try self.operations.checkUpgrade(id)
                launched = true
                onLaunch()
            }
        } catch {
            upgradeError = error
        }

        do {
            try operations.checkUpgrade(id, allowVersionChange: launched && upgradeError == nil,
                                        allowAddedKeg: launched && upgradeError != nil)
        } catch {
            if unpinStarted {
                throw PinRestoreError(id: id, upgradeError: upgradeError, pinError: error)
            }
            if let upgradeError, upgradeError is CancellationError { throw upgradeError }
            throw error
        }
        // Reconcile a newly pinned package rejected at the launch boundary.
        if upgradeError != nil { try publishPin(HomebrewController.shared.isPinned(id), for: id) }
        // Commit the upgrade before re-pinning or starting another version check.
        // A later full scan can supersede the targeted check while it is pending.
        if upgradeError == nil { operations.installationChanged.send(id) }
        // Even an interrupted unpin may already have removed the link.
        if unpinStarted && HomebrewController.shared.isPinned(id) {
            try publishPin(true, for: id)
        } else if unpinStarted {
            do {
                // Cancellation of the upgrade must not cancel the restore as well.
                try await Task {
                    try await writePin(true, for: id, using: support) {
                        try self.operations.checkUpgrade(id)
                        guard !HomebrewController.shared.isPinned(id) else { throw CancellationError() }
                    }
                }.value
            } catch {
                // A marker is shared by short name across taps. It counts as
                // recovery only if the very same installation is still present.
                guard error is CancellationError, HomebrewController.shared.isPinned(id),
                      (try? operations.checkUpgrade(id)) != nil else {
                    throw PinRestoreError(id: id, upgradeError: upgradeError, pinError: error)
                }
                try publishPin(true, for: id)
            }
        }
        if let upgradeError { throw upgradeError }
    }

    func clearOutdatedStatus(for id: HomebrewPackageID) {
        refreshes.invalidate(id)
        outdatedPackagesMap.removeValue(forKey: id)
        installedByCategory[.outdated]?.removeAll { $0.id == id }
    }

    func prepareUninstall(_ id: HomebrewPackageID, retrying original: HomebrewUninstallRequest? = nil) -> HomebrewUninstallRequest? {
        guard let package = installedPackage(for: id), let selection = package.installation,
              original == nil || original?.installation == selection,
              HomebrewController.shared.installation(id) == selection else { return nil }
        return upgrades.prepareUninstall(package)
    }

    private func matchingPackage(_ request: HomebrewUninstallRequest) -> InstalledPackage? {
        guard let package = cachedPackage(for: request.id), package.version == request.version,
              package.installation == request.installation else { return nil }
        return package
    }

    func isCurrentUninstall(_ request: HomebrewUninstallRequest) -> Bool {
        upgrades.isUninstalling(request.id) && matchingPackage(request) != nil
    }

    // Claim synchronously on confirmation, before another row can enqueue a command.
    // Release before presenting errors so a dependency retry needs a fresh claim.
    @discardableResult
    func startUninstall(
        _ request: HomebrewUninstallRequest,
        operation: @escaping @MainActor (HomebrewPackageID) async throws -> Void,
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) -> Task<Void, Never>? {
        let id = request.id
        guard !missingReceipts.contains(id), let package = matchingPackage(request), let selection = request.installation,
              HomebrewController.shared.installation(id) == selection, upgrades.beginUninstall(request) else { return nil }
        return Task {
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && isCurrentUninstall(request)
            }
            let result: Result<Void, Error>
            do {
                guard isCurrent() else { throw CancellationError() }
                try HomebrewController.shared.verify(selection)
                try await HomebrewOperations.$uninstallRequest.withValue(request) { try await operation(id) }
                // The native command can finish before its cleanup. A refresh
                // which already saw the removal does not turn success into Stop.
                let alreadyGone = installedPackage(for: id) == nil && HomebrewController.shared.installationIsAbsent(id)
                guard !Task.isCancelled, isCurrent() || alreadyGone else { throw CancellationError() }
                if !alreadyGone {
                    guard HomebrewController.shared.installationIsAbsent(id) else { throw HomebrewInstallationChanged(id: id) }
                    removeInstalledPackage(id)
                    operations.reportRemoval(id, paths: package.bundlePaths)
                }
                result = .success(())
            } catch {
                if isCurrentUninstall(request) {
                    try? publishPin(HomebrewController.shared.isPinned(id), for: id)
                }
                // Never offer a dependency override for a replacement installation.
                result = .failure(isCurrent() || error is HomebrewUninstallPinError ? error : CancellationError())
            }
            upgrades.endCommand(id)
            completion(result)
        }
    }

    func removeInstalledPackage(_ id: HomebrewPackageID) {
        missingReceipts.remove(id)
        upgrades.removed(id)
        if id.isCask {
            installedCasks.removeAll { $0.id == id }
            upgrades.linkedCasks = upgrades.linkedCasks.filter { $0.value != id }
        } else {
            installedFormulae.removeAll { $0.id == id }
        }
        clearOutdatedStatus(for: id)
        updateInstalledCategories()
    }

    func refreshAll() async {
        async let packages: Void = loadInstalledPackages()
        async let taps: Void = loadTaps()
        async let version: Void = loadBrewVersion()
        async let cache: Void = loadCacheSize()
        async let analytics: Void = checkAnalyticsStatus()

        _ = await (packages, taps, version, cache, analytics)
    }

    func refreshMaintenance() async {
        // Toggle trigger immediately to notify MaintenanceSection to re-run checks
        maintenanceRefreshTrigger.toggle()

        async let version: Void = loadBrewVersion()
        async let cache: Void = loadCacheSize()
        async let analytics: Void = checkAnalyticsStatus()
        async let update: Void = checkForUpdate()

        _ = await (version, cache, analytics, update)
    }

    func loadInstalledPackages() async {
        await refreshPackages(targets: nil)
    }

    func refreshSpecificPackages(_ ids: [HomebrewPackageID]) async {
        guard !ids.isEmpty else { return }
        await refreshPackages(targets: Set(ids))
    }

    /// Keep the previous list visible until the requested scans have succeeded.
    private func refreshPackages(targets: Set<HomebrewPackageID>?) async {
        let revision = installationRevision
        let scan = refreshes.beginScan()
        let needsFormulae = targets?.contains { !$0.isCask } ?? true
        let needsCasks = targets?.contains { $0.isCask } ?? true
        let formulae: [InstalledPackage]
        let casks: [InstalledPackage]
        do {
            formulae = needsFormulae ? try await scanPackages(cask: false) : []
            casks = needsCasks ? try await scanPackages(cask: true) : []
        } catch {
            refreshes.finish(scan)
            hasLoadedInstalledPackages = false
            printOS("Error loading packages: \(error)")
            return
        }

        // A change during disk reads invalidates this snapshot. Removals
        // published by replacingPackages below are already reflected in it.
        var complete = revision == installationRevision
        refreshes.beginCheck(scan, targets: targets)
        let currentFormulae = formulae.filter { refreshes.owns($0.id, scan: scan) }
            .map { refreshes.applyingPin(to: $0, scan: scan) }
        let currentCasks = casks.filter { refreshes.owns($0.id, scan: scan) }
            .map { refreshes.applyingPin(to: $0, scan: scan) }
        let previousPins = Set(allPackages.filter(\.isPinned).map(\.id))
        if needsFormulae {
            installedFormulae = replacingPackages(in: installedFormulae, with: currentFormulae, scan: scan, complete: &complete)
        }
        if needsCasks {
            installedCasks = replacingPackages(in: installedCasks, with: currentCasks, scan: scan, complete: &complete)
            var links: [URL: HomebrewPackageID] = [:]
            for package in installedCasks {
                for path in package.bundlePaths { links[path] = package.id }
            }
            upgrades.linkedCasks = links
        }
        let changedPins = previousPins.symmetricDifference(allPackages.filter(\.isPinned).map(\.id))
        if !changedPins.isEmpty {
            NotificationCenter.default.post(name: .homebrewPinsChanged, object: changedPins)
        }

        // Publish the accepted disk snapshot before the network check can suspend.
        updateInstalledCategories()
        if targets == nil {
            hasLoadedInstalledPackages = complete
            // Keep the initial list responsive while the version check runs.
            Task {
                await checkVersions(formulae: currentFormulae, casks: currentCasks, scan: scan)
                if UserDefaults.standard.object(forKey: "settings.updater.debugLogging") as? Bool ?? true {
                    printOS("\n" + UpdaterDebugLogger.shared.generateDebugReport())
                }
            }
        } else {
            if !complete { hasLoadedInstalledPackages = false }
            await checkVersions(formulae: currentFormulae, casks: currentCasks, scan: scan)
        }
    }

    private func replacingPackages(in installed: [InstalledPackage], with refreshed: [InstalledPackage],
                                   scan: Int, complete: inout Bool) -> [InstalledPackage] {
        // A missing receipt can also turn a tapped package into an apparent
        // core package. Keep the last verified selection for display only.
        // Commands still have to revalidate its receipt immediately before launch.
        let verified = Set(refreshed.compactMap { $0.installation?.id.name })
        let brew = HomebrewController.shared
        var held = Set<String>()
        for package in installed where refreshes.owns(package.id, scan: scan) && !verified.contains(package.name) {
            guard !brew.installationIsAbsent(package.id) else { continue }
            if let root = package.installation?.root, let current = brew.installationRootNumber(package.id), root != current {
                complete = false
                continue // A different installation must not inherit the old selection.
            }
            if missingReceipts.insert(package.id).inserted { complete = false }
            refreshes.invalidate(package.id)
            held.insert(package.name)
        }
        let accepted = refreshed.filter { !held.contains($0.name) }
        for package in accepted {
            if package.installation != nil {
                missingReceipts.remove(package.id)
            } else if missingReceipts.insert(package.id).inserted {
                complete = false
            }
        }
        let combined = installed.filter { !refreshes.owns($0.id, scan: scan) } + accepted
        let current = Set(combined.map(\.id))
        for package in installed where !current.contains(package.id) {
            missingReceipts.remove(package.id)
            // Retire all sources while the reservation still knows the
            // bundle paths, even if Stop will skip this queued command.
            upgrades.removed(package.id)
            operations.reportRemoval(package.id, paths: package.bundlePaths)
            outdatedPackagesMap[package.id] = nil
        }
        return combined.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
    }

    private func checkVersions(formulae: [InstalledPackage], casks: [InstalledPackage], scan: Int) async {
        defer { refreshes.finish(scan) }
        let verifiedCasks = casks.filter { $0.installation != nil }.map { package in
            var package = package
            if let app = linkedApps[package.id], package.bundlePaths.contains(app.path.brewBundleURL) {
                package.matchedBundle = (app.appVersion, app.appBuildNumber)
            }
            return package
        }
        let outdated = await HomebrewController.shared.getOutdatedPackagesHybrid(
            formulae: formulae.filter { $0.installation != nil }, casks: verifiedCasks
        )
        outdatedPackagesMap = refreshes.merging(outdated, from: scan, into: outdatedPackagesMap)
        updateInstalledCategories()
    }

    private func scanPackages(cask: Bool) async throws -> [InstalledPackage] {
        var packages: [HomebrewPackageID: InstalledPackage] = [:]
        try await HomebrewController.shared.streamInstalledPackages(cask: cask) { name, displayName, desc, version, isPinned, tap, tapRbPath, installedOnRequest in
            var package = InstalledPackage(
                name: name, displayName: displayName, description: desc, version: version,
                isCask: cask, isPinned: isPinned, tap: tap, tapRbPath: tapRbPath,
                installedOnRequest: installedOnRequest
            )
            package.installation = HomebrewController.shared.installation(package.id)
            if cask, package.installation != nil {
                package.bundlePaths = HomebrewController.shared.caskBundlePaths(package.id)
            }
            packages[package.id] = package
        }
        return Array(packages.values)
    }

    private var appsByPath: [URL: AppInfo] {
        Dictionary(AppState.shared.sortedApps.map { ($0.path.brewBundleURL, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func linkedApp(_ package: InstalledPackage, in apps: [URL: AppInfo]) -> AppInfo? {
        guard package.installation != nil, package.bundlePaths.count == 1, let path = package.bundlePaths.first,
              let app = apps[path], app.cask == nil || package.id.matchesCask(app.cask) else { return nil }
        return app
    }

    private(set) var linkedApps: [HomebrewPackageID: AppInfo] = [:]

    // Update the installedByCategory dictionary (matches UpdateManager pattern)
    func updateInstalledCategories() {
        let apps = appsByPath
        linkedApps = Dictionary(uniqueKeysWithValues: installedCasks.compactMap { package in
            linkedApp(package, in: apps).map { (package.id, $0) }
        })
        let allPackages = installedFormulae + installedCasks
        let allConverted = allPackages.map { convertToSearchResult($0) }

        // Separate into categories
        var outdated: [HomebrewSearchResult] = []
        var formulae: [HomebrewSearchResult] = []
        var casks: [HomebrewSearchResult] = []

        for result in allConverted {
            // Add to type-based category
            if result.isCask {
                casks.append(result)
            } else {
                formulae.append(result)
            }

            // Also add to Outdated if outdated
            if outdatedPackagesMap[result.id] != nil {
                outdated.append(result)
            }
        }

        // Sort and update dictionary (by displayName for consistent alphabetical ordering)
        installedByCategory[.outdated] = outdated.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
        installedByCategory[.formulae] = formulae.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
        installedByCategory[.casks] = casks.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
    }

    // Match Core's short-version comparison. Update All can refresh the
    // receipt before the app inventory catches up, or an app can self-update.
    func displayVersion(for package: InstalledPackage) -> String? {
        guard package.isCask else { return package.version }
        let installed = package.version?.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = installed?.isEmpty == false ? installed : nil
        guard let app = linkedApps[package.id] else { return version }
        let short = app.appVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let linked = Version(versionNumber: short, buildNumber: nil)
        guard !linked.isEmpty else { return version }
        guard let version else { return short }
        return linked > Version(versionNumber: version, buildNumber: nil) ? short : version
    }

    private func convertToSearchResult(_ package: InstalledPackage) -> HomebrewSearchResult {
        let id = package.id
        let availablePackages = package.isCask ? allAvailableCasks : allAvailableFormulae
        let matchingPackage = package.installation != nil && id.tap == nil ? availablePackages.first { $0.name == id.name } : nil

        let app = linkedApps[id]
        let finalDisplayName = app?.appName ?? package.displayName ?? matchingPackage?.displayName

        return HomebrewSearchResult(
            name: package.name,
            isCask: package.isCask,
            displayName: finalDisplayName,
            description: package.description,
            homepage: nil,
            license: nil,
            version: displayVersion(for: package),
            dependencies: nil,
            caveats: nil,
            tap: package.tap,
            fullName: id.fullName,
            isDeprecated: false,
            deprecationReason: nil,
            deprecationDate: nil,
            isDisabled: false,
            disableDate: nil,
            disableReason: nil,
            conflictsWith: nil,
            conflictsWithReasons: nil,
            isBottled: nil,
            isKegOnly: nil,
            kegOnlyReason: nil,
            buildDependencies: nil,
            optionalDependencies: nil,
            recommendedDependencies: nil,
            usesFromMacos: nil,
            aliases: nil,
            versionedFormulae: nil,
            requirements: nil,
            caskName: nil,
            autoUpdates: nil,
            artifacts: nil,
            url: nil,
            appcast: nil
        )
    }

    func loadTaps() async {
        isLoadingTaps = true
        defer { isLoadingTaps = false }

        do {
            availableTaps = try await HomebrewController.shared.loadTaps()
        } catch {
            printOS("Error loading taps: \(error)")
        }
    }

    func removeTapFromList(name: String) {
        availableTaps.removeAll { $0.name == name }
    }

    private var versionRead = 0

    func loadBrewVersion(keepLastKnown: Bool = false) async {
        try? await readBrewVersion(keepLastKnown: keepLastKnown)
    }

    private func readBrewVersion(keepLastKnown: Bool) async throws {
        versionRead += 1
        let request = versionRead
        do {
            let version = try await HomebrewController.shared.getBrewVersion()
            try Task.checkCancellation()
            guard request == versionRead else { return }
            if keepLastKnown && HomebrewPinSupport(version) == .unknown {
                pinSupport = .unknown
            } else {
                brewVersion = version
            }
        } catch is CancellationError {
            // Stop cancels the active command independently of the enclosing refresh task.
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard request == versionRead else { return }
            if keepLastKnown { pinSupport = .unknown } else { brewVersion = "" }
            printOS("Error loading brew version: \(homebrewErrorDetail(error))")
        }
    }

    func checkForUpdate(refreshVersionOnFailure: Bool = false) async {
        let request = versionRead
        do {
            let result = try await HomebrewController.shared.checkForBrewUpdate()
            if request == versionRead { brewVersion = result.current }
            guard brewVersion == result.current else { return }
            latestBrewVersion = result.latest
            updateAvailable = result.updateAvailable
        } catch {
            if refreshVersionOnFailure, request == versionRead, !Task.isCancelled, !(error is CancellationError) {
                await loadBrewVersion(keepLastKnown: true)
            }
            printOS("Error checking for brew update: \(homebrewErrorDetail(error))")
        }
    }

    func loadCacheSize() async {
        let result = await HomebrewController.shared.calculateCacheSize()
        cacheSize = result.bytes
    }

    func checkAnalyticsStatus() async {
        isCheckingAnalytics = true
        defer { isCheckingAnalytics = false }

        do {
            analyticsEnabled = try await HomebrewController.shared.getAnalyticsStatus()
        } catch {
            printOS("Error checking analytics status: \(error)")
        }
    }

    @discardableResult
    func loadAvailablePackages(appState: AppState, forceRefresh: Bool = false) async -> String? {
        guard forceRefresh || (allAvailableFormulae.isEmpty && allAvailableCasks.isEmpty) else {
            hasLoadedAvailablePackages = true
            return nil
        }

        isLoadingAvailablePackages = true
        defer { isLoadingAvailablePackages = false }
        var failures: [String] = []

        do {
            // Update Homebrew first to ensure JWS files are up to date
            if forceRefresh {
                // The local version can still be read if the metadata update failed.
                var updateError: Error?
                do { try await HomebrewController.shared.updateBrew() }
                catch is CancellationError { return nil }
                catch { updateError = error }
                guard !Task.isCancelled else { return nil }
                try await readBrewVersion(keepLastKnown: true)
                if pinSupport == .unknown {
                    failures.append(String(localized: "Could not verify the Homebrew version. Pin controls are unavailable."))
                }
                if let updateError { throw updateError }
            }

            // Load both JWS files in parallel (~0.63s total from earlier test)
            async let formulaeMetadata = HomebrewController.shared.loadMinimalPackageMetadata(cask: false)
            async let casksMetadata = HomebrewController.shared.loadMinimalPackageMetadata(cask: true)

            let (formulae, casks) = try await (formulaeMetadata, casksMetadata)

            // Convert to SearchResult objects with displayName, description, and version
            // Sort once here to avoid sorting on every search keystroke
            allAvailableFormulae = formulae.map { (name, displayName, description, version, _) in
                HomebrewSearchResult(
                    name: name,
                    isCask: false,
                    displayName: displayName,
                    description: description,
                    homepage: nil,
                    license: nil,
                    version: version,
                    dependencies: nil,
                    caveats: nil,
                    tap: nil,
                    fullName: nil,
                    isDeprecated: false,
                    deprecationReason: nil,
                    deprecationDate: nil,
                    isDisabled: false,
                    disableDate: nil,
                    disableReason: nil,
                    conflictsWith: nil,
                    conflictsWithReasons: nil,
                    isBottled: nil,
                    isKegOnly: nil,
                    kegOnlyReason: nil,
                    buildDependencies: nil,
                    optionalDependencies: nil,
                    recommendedDependencies: nil,
                    usesFromMacos: nil,
                    aliases: nil,
                    versionedFormulae: nil,
                    requirements: nil,
                    caskName: nil,
                    autoUpdates: nil,
                    artifacts: nil,
                    url: nil,
                    appcast: nil
                )
            }.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }

            allAvailableCasks = casks.map { (name, displayName, description, version, _) in
                HomebrewSearchResult(
                    name: name,
                    isCask: true,
                    displayName: displayName,
                    description: description,
                    homepage: nil,
                    license: nil,
                    version: version,
                    dependencies: nil,
                    caveats: nil,
                    tap: nil,
                    fullName: nil,
                    isDeprecated: false,
                    deprecationReason: nil,
                    deprecationDate: nil,
                    isDisabled: false,
                    disableDate: nil,
                    disableReason: nil,
                    conflictsWith: nil,
                    conflictsWithReasons: nil,
                    isBottled: nil,
                    isKegOnly: nil,
                    kegOnlyReason: nil,
                    buildDependencies: nil,
                    optionalDependencies: nil,
                    recommendedDependencies: nil,
                    usesFromMacos: nil,
                    aliases: nil,
                    versionedFormulae: nil,
                    requirements: nil,
                    caskName: nil,
                    autoUpdates: nil,
                    artifacts: nil,
                    url: nil,
                    appcast: nil
                )
            }.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }

            // Populate availableByCategory dictionary
            availableByCategory[.formulae] = allAvailableFormulae
            availableByCategory[.casks] = allAvailableCasks

            hasLoadedAvailablePackages = true
        } catch is CancellationError {
            return nil
        } catch {
            printOS("Error loading package metadata: \(homebrewErrorDetail(error))")
            if forceRefresh { failures.append(String(localized: "Could not refresh the Homebrew package list.")) }
        }
        return failures.isEmpty ? nil : failures.joined(separator: "\n")
    }
}
