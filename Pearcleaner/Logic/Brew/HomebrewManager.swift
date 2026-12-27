//
//  HomebrewManager.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/01/25.
//

// Modified in this fork: share update status and active upgrades across rows by package identity.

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
    @Published var isLoadingOutdated: Bool = false

    // Organized categories for Browse tab (matches UpdateManager pattern)
    @Published var installedByCategory: [InstalledCategory: [HomebrewSearchResult]] = [:]
    @Published var availableByCategory: [AvailableCategory: [HomebrewSearchResult]] = [:]

    @Published var availableTaps: [HomebrewTapInfo] = []
    @Published var isLoadingPackages: Bool = false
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

    func clearOutdatedStatus(for id: HomebrewPackageID) {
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
        isLoadingPackages = true
        defer { isLoadingPackages = false }

        // Clear existing arrays
        installedFormulae.removeAll()
        installedCasks.removeAll()

        do {
            let tempFormulae = try await scanPackages(cask: false)
            let tempCasks = try await scanPackages(cask: true)

            // Update @Published properties once with all packages (sorted alphabetically by display name)
            installedFormulae = tempFormulae.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
            installedCasks = tempCasks.sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }

            // Mark as loaded for this session
            hasLoadedInstalledPackages = true

            // Populate installedByCategory immediately with initial data (empty outdated for now)
            updateInstalledCategories()

            // Load outdated packages using hybrid approach (don't block UI)
            // ~3.5x faster than `brew outdated` for core packages, accurate for tap packages
            Task {
                await MainActor.run { isLoadingOutdated = true }

                let packages = await HomebrewController.shared.getOutdatedPackagesHybrid(
                    formulae: tempFormulae,
                    casks: tempCasks
                )

                await MainActor.run {
                    outdatedPackagesMap = HomebrewOutdatedPackage.versionsByID(packages)
                    isLoadingOutdated = false
                    // Update categories now that we have outdated info
                    updateInstalledCategories()

                    // Print debug log report if debug logging is enabled
                    if UserDefaults.standard.object(forKey: "settings.updater.debugLogging") as? Bool ?? true {
                        printOS("\n" + UpdaterDebugLogger.shared.generateDebugReport())
                    }
                }
            }
        } catch {
            printOS("Error loading packages: \(error)")
        }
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

    /// Scan each requested kind once. Only replace the selected installations,
    /// including when their names also exist in the other installation directory.
    func refreshSpecificPackages(_ ids: [HomebrewPackageID]) async {
        guard !ids.isEmpty else { return }
        let targets = Set(ids)
        isLoadingPackages = true
        defer { isLoadingPackages = false }

        do {
            if targets.contains(where: { !$0.isCask }) {
                let refreshed = try await scanPackages(cask: false).filter { targets.contains($0.id) }
                installedFormulae = (installedFormulae.filter { !targets.contains($0.id) } + refreshed)
                    .sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
            }
            if targets.contains(where: { $0.isCask }) {
                let refreshed = try await scanPackages(cask: true).filter { targets.contains($0.id) }
                installedCasks = (installedCasks.filter { !targets.contains($0.id) } + refreshed)
                    .sorted { ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey }
            }
        } catch {
            printOS("Error refreshing packages: \(error)")
            return
        }

        isLoadingOutdated = true
        defer { isLoadingOutdated = false }
        let outdated = await HomebrewController.shared.getOutdatedPackagesHybrid(
            formulae: installedFormulae.filter { targets.contains($0.id) },
            casks: installedCasks.filter { targets.contains($0.id) }
        )

        let versions = HomebrewOutdatedPackage.versionsByID(outdated)
        for id in targets {
            outdatedPackagesMap[id] = versions[id]
        }
        updateInstalledCategories()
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
