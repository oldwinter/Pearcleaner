//
//  HomebrewManager.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/01/25.
//

// Modified in this fork: share upgrades, pin state and refresh ordering by package identity.

import Foundation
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

@MainActor
class HomebrewManager: ObservableObject {
    // Lightweight models for Browse tab Installed section (fast streaming)
    @Published var installedFormulae: [InstalledPackage] = []
    @Published var installedCasks: [InstalledPackage] = []
    @Published private(set) var outdatedPackagesMap: [HomebrewPackageID: OutdatedVersionInfo] = [:]
    @Published var upgrades = HomebrewUpgradeState()
    @Published private var refreshes = HomebrewRefreshState()
    var isLoadingPackages: Bool { refreshes.isLoadingPackages }
    var isLoadingOutdated: Bool { refreshes.isLoadingOutdated }

    // Organized categories for Browse tab (matches UpdateManager pattern)
    @Published var installedByCategory: [InstalledCategory: [HomebrewSearchResult]] = [:]
    @Published var availableByCategory: [AvailableCategory: [HomebrewSearchResult]] = [:]

    @Published var availableTaps: [HomebrewTapInfo] = []
    @Published var isLoadingTaps: Bool = false
    @Published var brewVersion: String = ""
    @Published var latestBrewVersion: String = ""
    @Published var updateAvailable: Bool = false
    @Published var cacheSize: Int64 = 0 // Swift-calculated cache size (instant)
    @Published var analyticsEnabled: Bool = false
    @Published var isCheckingAnalytics: Bool = false

    // Browse tab cached packages
    @Published var allAvailableFormulae: [HomebrewSearchResult] = []
    @Published var allAvailableCasks: [HomebrewSearchResult] = []

    // Track if initial data has been loaded for session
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

    func installedPackage(for id: HomebrewPackageID) -> InstalledPackage? {
        let packages = id.isCask ? installedCasks : installedFormulae
        return packages.first { $0.id == id }
    }

    func setPinned(_ pinned: Bool, for id: HomebrewPackageID) async throws {
        guard !id.isCask, installedPackage(for: id) != nil else { return }
        if pinned {
            try await HomebrewController.shared.pinPackage(name: id.fullName)
        } else {
            try await HomebrewController.shared.unpinPackage(name: id.fullName)
        }

        // The list can be reordered or the formula removed while brew runs.
        if let index = installedFormulae.firstIndex(where: { $0.id == id }) {
            installedFormulae[index].isPinned = pinned
        }
    }

    func upgradePackage(_ id: HomebrewPackageID, temporarilyUnpin: Bool = false) async throws {
        let wasPinned = temporarilyUnpin && !id.isCask && installedPackage(for: id)?.isPinned == true
        if wasPinned {
            try await setPinned(false, for: id)
        }

        do {
            try await HomebrewController.shared.upgradePackage(id)
        } catch {
            if wasPinned { try? await setPinned(true, for: id) }
            throw error
        }

        // Commit the upgrade before re-pinning or starting another version check.
        // A later full scan can supersede the targeted check while it is pending.
        clearOutdatedStatus(for: id)
        if wasPinned {
            do {
                try await setPinned(true, for: id)
            } catch {
                printOS("Updated \(id.fullName) but could not restore its pin: \(error)")
            }
        }
    }

    func clearOutdatedStatus(for id: HomebrewPackageID) {
        refreshes.invalidate(id)
        outdatedPackagesMap.removeValue(forKey: id)
        installedByCategory[.outdated]?.removeAll { $0.id == id }
    }

    func removeInstalledPackage(_ id: HomebrewPackageID) {
        if id.isCask {
            installedCasks.removeAll { $0.id == id }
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
            printOS("Error loading packages: \(error)")
            return
        }

        refreshes.beginCheck(scan, targets: targets)
        let currentFormulae = formulae.filter { refreshes.owns($0.id, scan: scan) }
        let currentCasks = casks.filter { refreshes.owns($0.id, scan: scan) }
        if needsFormulae {
            installedFormulae = replacingPackages(in: installedFormulae, with: currentFormulae, scan: scan)
        }
        if needsCasks {
            installedCasks = replacingPackages(in: installedCasks, with: currentCasks, scan: scan)
        }

        if targets == nil {
            hasLoadedInstalledPackages = true
            updateInstalledCategories()
            // Keep the initial list responsive while the version check runs.
            Task {
                await checkVersions(formulae: currentFormulae, casks: currentCasks, scan: scan)
                if UserDefaults.standard.object(forKey: "settings.updater.debugLogging") as? Bool ?? true {
                    printOS("\n" + UpdaterDebugLogger.shared.generateDebugReport())
                }
            }
        } else {
            await checkVersions(formulae: currentFormulae, casks: currentCasks, scan: scan)
        }
    }

    private func replacingPackages(in installed: [InstalledPackage], with refreshed: [InstalledPackage], scan: Int) -> [InstalledPackage] {
        let retained = installed.filter { !refreshes.owns($0.id, scan: scan) }
        return (retained + refreshed).sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
    }

    private func checkVersions(formulae: [InstalledPackage], casks: [InstalledPackage], scan: Int) async {
        defer { refreshes.finish(scan) }
        let outdated = await HomebrewController.shared.getOutdatedPackagesHybrid(formulae: formulae, casks: casks)
        outdatedPackagesMap = refreshes.merging(outdated, from: scan, into: outdatedPackagesMap)
        updateInstalledCategories()
    }

    private func scanPackages(cask: Bool) async throws -> [InstalledPackage] {
        var packages: [HomebrewPackageID: InstalledPackage] = [:]
        try await HomebrewController.shared.streamInstalledPackages(cask: cask) { name, displayName, desc, version, isPinned, tap, tapRbPath, installedOnRequest in
            let package = InstalledPackage(
                name: name, displayName: displayName, description: desc, version: version,
                isCask: cask, isPinned: isPinned, tap: tap, tapRbPath: tapRbPath,
                installedOnRequest: installedOnRequest
            )
            packages[package.id] = package
        }
        return Array(packages.values)
    }

    // Update the installedByCategory dictionary (matches UpdateManager pattern)
    func updateInstalledCategories() {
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

    private func convertToSearchResult(_ package: InstalledPackage) -> HomebrewSearchResult {
        let id = package.id
        let availablePackages = package.isCask ? allAvailableCasks : allAvailableFormulae
        let matchingPackage = id.tap == nil ? availablePackages.first { $0.name == id.name } : nil

        // For installed casks, prefer AppInfo name over Homebrew displayName for consistent sorting
        let finalDisplayName: String? = {
            if package.isCask {
                // Look up app in sortedApps to get actual app name
                if let appInfo = AppState.shared.sortedApps.first(where: { id.matchesCask($0.cask) }) {
                    return appInfo.appName  // Use AppInfo name (e.g., "AppCleaner")
                }
            }
            // Fallback: Ruby file → JWS lookup
            return package.displayName ?? matchingPackage?.displayName
        }()

        return HomebrewSearchResult(
            name: package.name,
            isCask: package.isCask,
            displayName: finalDisplayName,
            description: package.description,
            homepage: nil,
            license: nil,
            version: package.version,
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

    func loadBrewVersion() async {
        do {
            brewVersion = try await HomebrewController.shared.getBrewVersion()
        } catch {
            printOS("Error loading brew version: \(error)")
        }
    }

    func checkForUpdate() async {
        do {
            let result = try await HomebrewController.shared.checkForBrewUpdate()
            brewVersion = result.current
            latestBrewVersion = result.latest
            updateAvailable = result.updateAvailable
        } catch {
            printOS("Error checking for brew update: \(error)")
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

    func loadAvailablePackages(appState: AppState, forceRefresh: Bool = false) async {
        guard forceRefresh || (allAvailableFormulae.isEmpty && allAvailableCasks.isEmpty) else {
            hasLoadedAvailablePackages = true
            return
        }

        isLoadingAvailablePackages = true
        defer { isLoadingAvailablePackages = false }

        do {
            // Update Homebrew first to ensure JWS files are up to date
            if forceRefresh {
                try await HomebrewController.shared.updateBrew()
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
        } catch {
            printOS("Error loading package metadata: \(error)")
        }
    }
}
