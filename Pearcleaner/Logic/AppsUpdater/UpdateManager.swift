//  Modified by oldwinter for the unofficial build to exclude Pearcleaner itself from third-party app updates.
//
//  UpdateManager.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/13/25.
//

// Modified in this fork: use the selected Homebrew target for single and queued upgrades.
// Modified by oldwinter to retire pinned offers across app update lists and queues.
// Modified by oldwinter to retry failed commands, honor Stop and recheck adopted apps.
// Modified by oldwinter to reserve the Homebrew queue and count only the batch's own rows.
// Modified by oldwinter to honor Brew reservations across page changes and refreshes.
// Modified by oldwinter to protect temporarily unpinned apps and release completed Brew commands individually.
// Modified by oldwinter to reconcile shared installations and late scan results across update sources.
// Modified by oldwinter to scope updates to the installed copy and reject removed hosts.
// Modified by oldwinter to recheck adopted bundle paths on unhide.

import Foundation
import os
import Combine
import SwiftUI
import AlinFoundation

@MainActor
class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    @Published var updatesBySource: [UpdateSource: [UpdateableApp]] = [:]
    @Published var hiddenUpdates: [UpdateableApp] = []
    @Published var isScanning: Bool = false
    @Published var lastScanDate: Date?
    @Published var scanningSources: Set<UpdateSource> = []
    @Published var currentScanTask: Task<Void, Never>?

    // Batch update tracking
    private let brewOperations = HomebrewOperations.shared
    private var brewObservations = Set<AnyCancellable>()
    @Published private var pendingBatch = Set<UUID>()
    private var batchSize = 0
    @Published private var reservedHomebrew = Set<HomebrewPackageID>()
    private struct AppClaim {
        let lease = UUID()
        var started = false
        var invalidated = false
        let cask: HomebrewPackageID?
    }
    @Published private var appClaims: [UUID: AppClaim] = [:]
    private let completedPaths = PassthroughSubject<URL, Never>()
    private var lastCaskPaths: [URL: String] = [:]
    private var linksAtScanStart: [URL: HomebrewPackageID] = [:]
    var isUpdatingAll: Bool { !pendingBatch.isEmpty }
    var totalAppsToUpdate: Int { isUpdatingAll ? batchSize : 0 }

    // Consolidated settings (2 Data properties total)
    @AppStorage("settings.updater.sources") private var sourcesData: Data = UpdaterSourcesSettings.defaultEncoded()
    @AppStorage("settings.updater.display") private var displayData: Data = UpdaterDisplaySettings.defaultEncoded()

    @AppStorage("settings.updater.debugLogging") private var debugLogging: Bool = true
    @AppStorage("settings.updater.hiddenAppsData") private var hiddenAppsData: Data = Data()
    @AppStorage("settings.updater.ignoredAppsData") private var ignoredAppsData: Data = Data()

    // Computed properties for convenient access to nested structs
    private var sources: UpdaterSourcesSettings {
        get {
            UpdaterSourcesSettings.decode(from: sourcesData)
        }
        set {
            sourcesData = newValue.encode()
        }
    }

    private var display: UpdaterDisplaySettings {
        get {
            UpdaterDisplaySettings.decode(from: displayData)
        }
        set {
            displayData = newValue.encode()
        }
    }

    // Backward-compatible convenience properties
    private var checkAppStore: Bool { sources.appStore.enabled }
    private var checkHomebrew: Bool { sources.homebrew.enabled }
    private var checkSparkle: Bool { sources.sparkle.enabled }
    private var showAutoUpdatesInHomebrew: Bool { sources.homebrew.showAutoUpdates }
    private var includeSparklePreReleases: Bool { sources.sparkle.includePreReleases }
    private var showUnsupported: Bool { display.showUnsupported }
    private var showCurrent: Bool { display.showCurrent }

    private var hasAutoScannedOnce = false

    private init() {
        // Migrate old settings to new consolidated format
        migrateSettingsIfNeeded()

        // Migrate old hiddenApps data to new ignoredApps format on first launch
        migrateHiddenAppsIfNeeded()

        // Subscribe to notification for automatic background scanning
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAllAppsFullyLoaded),
            name: NSNotification.Name("AllAppsFullyLoaded"),
            object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(homebrewPinsChanged), name: .homebrewPinsChanged, object: nil
        )
        brewOperations.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }.store(in: &brewObservations)
        brewOperations.installationChanged.sink { [weak self] package in
            self?.retireOffers(for: package)
        }.store(in: &brewObservations)
    }

    /// Migrate old individual settings to new consolidated structs (one-time migration)
    private func migrateSettingsIfNeeded() {
        // Check if migration already happened by seeing if new settings exist
        if sourcesData.isEmpty {
            // Read old settings from UserDefaults
            let oldCheckAppStore = UserDefaults.standard.bool(forKey: "settings.updater.checkAppStore")
            let oldCheckHomebrew = UserDefaults.standard.bool(forKey: "settings.updater.checkHomebrew")
            let oldCheckSparkle = UserDefaults.standard.bool(forKey: "settings.updater.checkSparkle")
            let oldShowAutoUpdates = UserDefaults.standard.bool(forKey: "settings.updater.showAutoUpdatesInHomebrew")
            let oldIncludePreReleases = UserDefaults.standard.bool(forKey: "settings.updater.includeSparklePreReleases")

            // Check if any old settings exist (they default to false if never set)
            let hasOldSettings = UserDefaults.standard.object(forKey: "settings.updater.checkAppStore") != nil ||
                                UserDefaults.standard.object(forKey: "settings.updater.checkHomebrew") != nil ||
                                UserDefaults.standard.object(forKey: "settings.updater.checkSparkle") != nil

            if hasOldSettings {
                // Migrate to new format
                var newSources = UpdaterSourcesSettings()
                newSources.appStore.enabled = oldCheckAppStore
                newSources.homebrew.enabled = oldCheckHomebrew
                newSources.homebrew.showAutoUpdates = oldShowAutoUpdates
                newSources.sparkle.enabled = oldCheckSparkle
                newSources.sparkle.includePreReleases = oldIncludePreReleases

                sources = newSources
            }
        }

        if displayData.isEmpty {
            // Read old showUnsupported setting
            let oldShowUnsupported = UserDefaults.standard.bool(forKey: "settings.updater.showUnsupported")

            if UserDefaults.standard.object(forKey: "settings.updater.showUnsupported") != nil {
                var newDisplay = UpdaterDisplaySettings()
                newDisplay.showUnsupported = oldShowUnsupported
                display = newDisplay
            }
        }
    }

    @objc private func handleAllAppsFullyLoaded() {
        // Only run once per app session
        guard !hasAutoScannedOnce else { return }
        hasAutoScannedOnce = true

        Task { @MainActor in
            await scanIfNeeded()
        }
    }

    /// Public entry point for triggering scans. Prevents duplicate scans through centralized logic.
    /// - Parameters:
    ///   - forceReload: If true, bypasses cache and forces a fresh scan
    ///   - sources: Optional set of specific sources to scan. If nil, scans all enabled sources.
    func scanIfNeeded(forceReload: Bool = false, sources: Set<UpdateSource>? = nil) async {
        // Prevent duplicate scans
        guard !isScanning else { return }

        // Trigger scan if forcing reload OR specific sources requested
        if forceReload || sources != nil {
            await scanForUpdates(forceReload: forceReload, sources: sources)
            return
        }

        // Otherwise, only scan if no data exists yet
        guard lastScanDate == nil else {
            removePinnedUpdates()
            return
        }
        await scanForUpdates()
    }

    var hasUpdates: Bool {
        updatesBySource.values.contains { !$0.isEmpty } || !hiddenUpdates.isEmpty
    }

    var totalUpdateCount: Int {
        availableUpdates.values.reduce(0) { $0 + $1.count }
    }

    func canStartUpdate(_ app: UpdateableApp) -> Bool {
        guard app.source == .homebrew else {
            return app.canStartUpdate && !isPinned(app) && !brewBusy(app)
        }
        guard let package = app.homebrewPackageID, app.homebrewSelection != nil else { return false }
        let state = brewOperations.upgrades
        return reservedHomebrew.isEmpty && !state.isBusy(package) && app.canStartUpdate &&
            (!package.isCask || !state.claims([app.appInfo.path.brewBundleURL])) && !isPinned(app)
    }

    // A single Brew command owns its source. Other sources can still form a batch.
    private var availableUpdates: [UpdateSource: [UpdateableApp]] {
        var available = updatesBySource.filter { $0.key != .unsupported && $0.key != .current }
        available[.homebrew] = available[.homebrew]?.filter(canStartUpdate)
        let casks = installedCasksByPath
        for source in [UpdateSource.sparkle, .appStore] {
            available[source] = available[source]?.filter { $0.canStartUpdate && !isPinned($0, casks: casks) && !brewBusy($0, casks: casks) }
        }
        return available
    }

    /// Progress of batch update (0.0 to 1.0)
    var updateAllProgress: Double {
        guard totalAppsToUpdate > 0 else { return 0 }
        return Double(completedAppsCount) / Double(totalAppsToUpdate)
    }

    // A scan may hide or replace rows. Count actual completions, not missing rows.
    var completedAppsCount: Int { totalAppsToUpdate - pendingBatch.count }

    /// Computed property for easy access to hidden apps mapping (bundleID -> source)
    private var hiddenApps: [String: UpdateSource] {
        get {
            guard let decoded = try? JSONDecoder().decode([String: String].self, from: hiddenAppsData) else {
                return [:]
            }
            // Convert String to UpdateSource
            return decoded.compactMapValues { UpdateSource(rawValue: $0) }
        }
        set {
            // Convert UpdateSource to String for storage
            let stringDict = newValue.mapValues { $0.rawValue }
            hiddenAppsData = (try? JSONEncoder().encode(stringDict)) ?? Data()
        }
    }

    /// Unified ignored apps storage: bundleID -> [source -> version?]
    /// nil version = permanently ignored, string version = skip until newer version
    private var ignoredApps: [String: [String: String?]] {
        get {
            guard let decoded = try? JSONDecoder().decode([String: [String: String?]].self, from: ignoredAppsData) else {
                return [:]
            }
            return decoded
        }
        set {
            ignoredAppsData = (try? JSONEncoder().encode(newValue)) ?? Data()
        }
    }

    /// Migrate old hiddenApps data to new ignoredApps format (one-time migration)
    private func migrateHiddenAppsIfNeeded() {
        // Only migrate if old data exists and new data is empty
        guard !hiddenAppsData.isEmpty, ignoredAppsData.isEmpty else { return }

        var migrated: [String: [String: String?]] = [:]
        for (bundleID, source) in hiddenApps {
            // Convert to new format with nil version (permanent ignore)
            migrated[bundleID] = [source.rawValue: nil]
        }

        ignoredApps = migrated
        // Keep old data for now in case user downgrades
    }

    /// Get the ignored version for a specific app and source
    /// - Parameter app: The app to check
    /// - Returns: nil if permanently ignored, version string if skipped, or nil if not ignored for this source
    func getIgnoredVersion(for app: UpdateableApp) -> String? {
        return ignoredApps[app.uniqueIdentifier]?[app.source.rawValue] ?? nil
    }

    /// Update the fetched release notes for a specific app
    /// - Parameters:
    ///   - appId: The UUID of the app to update
    ///   - content: The fetched release notes content
    func updateFetchedReleaseNotes(for appId: UUID, content: String) {
        // Find and update the app in updatesBySource
        for (source, apps) in updatesBySource {
            if let index = apps.firstIndex(where: { $0.id == appId }) {
                var updatedApp = apps[index]
                updatedApp.fetchedReleaseNotes = content
                updatesBySource[source]?[index] = updatedApp
                return
            }
        }
    }

    /// Hide an app permanently or skip a specific version
    /// - Parameters:
    ///   - app: The app to ignore
    ///   - skipVersion: Optional version to skip. If nil, app is permanently ignored. If provided, only that version is skipped.
    func hideApp(_ app: UpdateableApp, skipVersion: String? = nil) {
        // Add to new unified ignored apps storage
        var ignored = ignoredApps
        if ignored[app.uniqueIdentifier] == nil {
            ignored[app.uniqueIdentifier] = [:]
        }
        ignored[app.uniqueIdentifier]?[app.source.rawValue] = skipVersion

        ignoredApps = ignored

        // Also update old storage for backward compatibility
        if skipVersion == nil {
            var hidden = hiddenApps
            hidden[app.uniqueIdentifier] = app.source
            hiddenApps = hidden
        }

        // Immediately remove from visible lists for instant UI feedback
        updatesBySource[app.source]?.removeAll { $0.uniqueIdentifier == app.uniqueIdentifier }

        // Add to hidden list for sidebar display
        if !hiddenUpdates.contains(where: { $0.uniqueIdentifier == app.uniqueIdentifier }) {
            hiddenUpdates.append(app)
        }
    }

    // A stale receipt or hidden entry must never feed this app to another updater.
    private func isSelfUpdate(_ app: AppInfo) -> Bool {
        app.bundleIdentifier == Bundle.main.bundleIdentifier || app.path == Bundle.main.bundleURL
    }

    // A catalog reload can temporarily omit a valid app. Conversely, both
    // AppInfo and Foundation's Bundle cache can outlive a removed directory.
    private func hasAppTarget(_ row: UpdateableApp) -> Bool {
        if row.source == .unsupported || row.homebrewPackageID?.isCask == false { return true }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: row.appInfo.path.path, isDirectory: &directory) && directory.boolValue
    }

    /// Rescan a single app to get fresh update data
    func recheckUpdate(for app: UpdateableApp) async -> UpdateableApp? {
        // Get fresh AppInfo from sortedApps (handles case where app was updated externally)
        guard let freshAppInfo = AppState.shared.sortedApps.first(where: {
            $0.bundleIdentifier == app.uniqueIdentifier && !isSelfUpdate($0) &&
                $0.path.brewBundleURL == app.appInfo.path.brewBundleURL
        }) else {
            return nil // App no longer exists
        }
        let token = caskToken(for: freshAppInfo, in: installedCasksByPath)
        guard hasAppTarget(app), !isPinned(app), !isPinned(cask: token, path: freshAppInfo.path) else { return nil }
        var invalidated = false
        let path = freshAppInfo.path.brewBundleURL
        let links = token.map { HomebrewController.shared.caskBundlePaths(HomebrewPackageID(name: $0, isCask: true)) } ?? []
        let observation = brewOperations.installationChanged.sink { [brewOperations] id in
            // A cask may have adopted this exact bundle since the check began.
            let paths = brewOperations.changedBundlePaths(for: id)
            if paths.isEmpty {
                if id.matchesCask(token) && (links.isEmpty || links.contains(path)) { invalidated = true }
            } else if paths.contains(path) {
                invalidated = true
            }
        }
        let removals = brewOperations.removedBundlePaths.sink { paths in
            if paths.contains(freshAppInfo.path.brewBundleURL) { invalidated = true }
        }
        defer {
            removals.cancel()
            observation.cancel()
        }

        // Call appropriate source-specific checker based on app.source
        let results: [UpdateableApp]
        switch app.source {
        case .homebrew:
            results = await HomebrewUpdateChecker.checkForUpdates(
                apps: [freshAppInfo],
                includeFormulae: false,
                showAutoUpdatesInHomebrew: showAutoUpdatesInHomebrew
            )

        case .appStore:
            results = await AppStoreUpdateChecker.checkForUpdates(apps: [freshAppInfo])

        case .sparkle:
            results = await SparkleUpdateChecker.checkForUpdates(
                apps: [freshAppInfo],
                includePreReleases: includeSparklePreReleases
            )

        case .unsupported:
            return nil // Can't check unsupported apps

        case .current:
            return nil // Already current, no update available
        }
        // Adoption, removal or an external pin can happen while a checker is suspended.
        guard let result = results.first else { return nil }
        if token == nil, app.source != .homebrew, await HomebrewController.shared.hasPinnedBundle([path]) { return nil }
        guard !Task.isCancelled, !invalidated, hasAppTarget(result),
              AppState.shared.sortedApps.contains(where: {
                  $0.path == freshAppInfo.path && $0.bundleIdentifier == app.uniqueIdentifier && !isSelfUpdate($0)
              }), !isPinned(result) else { return nil }
        return result
    }

    /// Unhide an app (remove from hidden filter and restore to visible list if it has an update)
    func unhideApp(_ app: UpdateableApp) async {
        // Remove from new unified ignored apps storage
        var ignored = ignoredApps
        ignored[app.uniqueIdentifier]?.removeValue(forKey: app.source.rawValue)
        if ignored[app.uniqueIdentifier]?.isEmpty == true {
            ignored.removeValue(forKey: app.uniqueIdentifier)
        }
        ignoredApps = ignored

        // Also remove from old storage for backward compatibility
        var hidden = hiddenApps
        hidden.removeValue(forKey: app.uniqueIdentifier)
        hiddenApps = hidden

        // Immediately remove from hidden list for instant UI feedback
        hiddenUpdates.removeAll { $0.uniqueIdentifier == app.uniqueIdentifier }

        // Rescan the app to get fresh update data
        let refreshedApp = await recheckUpdate(for: app)
        removePinnedUpdates()
        if let refreshedApp, !isPinned(refreshedApp) {
            // Add refreshed app to visible list
            if var apps = updatesBySource[app.source] {
                apps.append(refreshedApp)
                // Sort alphabetically after adding using sortKey extension
                apps.sort { $0.appInfo.appName.sortKey < $1.appInfo.appName.sortKey }
                updatesBySource[app.source] = apps
            } else {
                updatesBySource[app.source] = [refreshedApp]
            }
        }
        // If nil returned, no update available anymore - don't add to visible list
    }

    /// Toggle selection state for an app in the update queue
    func toggleAppSelection(_ app: UpdateableApp) {
        guard var apps = updatesBySource[app.source],
              let index = apps.firstIndex(where: { $0.id == app.id }) else { return }

        apps[index].isSelectedForUpdate.toggle()
        updatesBySource[app.source] = apps
    }

    func scanForUpdates(forceReload: Bool = false, sources: Set<UpdateSource>? = nil) async {
        // Double-check to prevent race condition where multiple scans pass the guard
        guard !isScanning else { return }
        isScanning = true
        // Results from this scan may arrive after Browse (or our own queue)
        // has already changed an installation. The next scan starts fresh.
        var invalidatedPaths = Set<URL>()
        let completions = completedPaths.sink { invalidatedPaths.insert($0) }
        let removals = brewOperations.removedBundlePaths.sink { invalidatedPaths.formUnion($0) }
        // Browse can drop a Caskroom link before notifying us of removal.
        // A renamed or newly adopted app may have no cask hint in AppInfo.
        linksAtScanStart = brewOperations.upgrades.linkedCasks
        var invalidated = Set<HomebrewPackageID>()
        let observation = brewOperations.installationChanged.sink { [weak self] id in
            invalidated.insert(id)
            // Browse may have learned and lost the link during this scan.
            guard let self else { return }
            let paths = self.brewOperations.changedBundlePaths(for: id)
            for path in paths { self.linksAtScanStart[path] = id }
        }
        var changedPins = Set<HomebrewPackageID>()
        let pins = NotificationCenter.default.publisher(for: .homebrewPinsChanged).sink { note in
            if let ids = note.object as? Set<HomebrewPackageID> { changedPins.formUnion(ids) }
        }
        defer {
            linksAtScanStart = [:]
            pins.cancel()
            observation.cancel()
            removals.cancel()
            completions.cancel()
            isScanning = false
            scanningSources.removeAll()  // Always clear scanning state on exit
        }

        // Clear only idle results. Recompute ownership again when each
        // checker returns: the user can start or stop work in the meantime.
        var occupied = Set<HomebrewPackageID>()
        let activity = brewOperations.$upgrades.sink { occupied.formUnion($0.busyCasks) }
        defer { activity.cancel() }

        // Determine which sources to scan
        let sourcesToScan: Set<UpdateSource>
        if let sources = sources {
            // Selective scan - only scan specified sources
            sourcesToScan = sources

            // Only clear specified sources from updatesBySource (preserve others)
            for source in sources {
                let live = updatesBySource[source, default: []].filter(isActive)
                updatesBySource[source] = live.isEmpty ? nil : live
            }
            // Don't clear hiddenUpdates - will be rebuilt at end
        } else {
            // Full scan - scan all enabled sources (current behavior)
            sourcesToScan = enabledSources

            updatesBySource = updatesBySource.mapValues { $0.filter(isActive) }.filter { !$0.value.isEmpty }
            hiddenUpdates = []  // Clear to prevent stale entries (will be rebuilt from persistent storage)
        }

        scanningSources = sourcesToScan

        // Only flush caches and reload apps if explicitly requested or debug mode enabled
        // This significantly improves performance for regular update checks
        if forceReload || debugLogging || AppState.shared.sortedApps.isEmpty {
            // Flush bundle caches (useful for testing with fake versions in debug mode)
            Pearcleaner.flushBundleCaches(for: AppState.shared.sortedApps)

            // Reload apps from disk to detect newly installed/uninstalled apps
            let folderPaths = await MainActor.run {
                FolderSettingsManager.shared.folderPaths
            }
            await loadAppsAsync(folderPaths: folderPaths, useStreaming: false)
        }

        // Check for cancellation after loading apps
        if Task.isCancelled {
            return
        }

        // Use apps from AppState (either freshly loaded or existing)
        let apps = AppState.shared.sortedApps.filter { !isSelfUpdate($0) }

        // Filter out ignored apps BEFORE checking for updates
        // This prevents wasting time on HEAD requests and SPUUpdater calls for ignored apps
        let ignoredAppIds = Set(ignoredApps.keys)
        let visibleApps = apps.filter { !ignoredAppIds.contains($0.bundleIdentifier) }

        // Launch concurrent scans with progressive updates
        var retainedForWork = Set<UUID>()
        var comparisons: [URL: Set<UpdateSource>] = [:]
        await withTaskGroup(of: (UpdateSource, [UpdateableApp], Set<URL>).self) { group in
            if sourcesToScan.contains(.homebrew) {
                group.addTask {
                    let results = await HomebrewUpdateChecker.scan(apps: visibleApps, includeFormulae: false, showAutoUpdatesInHomebrew: self.showAutoUpdatesInHomebrew)
                    return (.homebrew, results.updates, results.currentPaths)
                }
            }

            if sourcesToScan.contains(.appStore) {
                group.addTask {
                    // Use pre-categorized flag (instant check vs expensive receipt verification)
                    let appStoreApps = visibleApps.filter { $0.isAppStore }
                    let current = OSAllocatedUnfairLock(initialState: Set<URL>())
                    let results = await AppStoreUpdateChecker.checkForUpdates(apps: appStoreApps) { path in
                        current.withLock { _ = $0.insert(path) }
                    }
                    return (.appStore, results, current.withLock { $0 })
                }
            }

            if sourcesToScan.contains(.sparkle) {
                group.addTask {
                    // Show all apps with Sparkle, regardless of other update sources
                    // This allows users to see version differences across App Store/Homebrew/Sparkle
                    // and choose which source to update from
                    let sparkleApps = visibleApps.filter { $0.hasSparkle }

                    let current = OSAllocatedUnfairLock(initialState: Set<URL>())
                    let results = await SparkleUpdateChecker.checkForUpdates(apps: sparkleApps, includePreReleases: self.includeSparklePreReleases) { path in
                        current.withLock { _ = $0.insert(path) }
                    }
                    return (.sparkle, results, current.withLock { $0 })
                }
            }

            // Process results as they complete
            for await (source, apps, checked) in group {
                for path in checked { comparisons[path, default: []].insert(source) }
                // Check for cancellation between source results
                if Task.isCancelled {
                    // Still process results with empty arrays to trigger cleanup
                    for source in scanningSources {
                        await processSourceResults(source: source, apps: [])
                    }
                    break
                }
                let offers = apps.filter { !invalidatedPaths.contains($0.appInfo.path.brewBundleURL) }
                await processSourceResults(source: source, apps: offers, invalidated: invalidated)
                // Remember which rows only survived because a task was still
                // running or queued when this particular checker returned.
                for row in updatesBySource[source, default: []] where isActive(row) {
                    let offered = apps.contains { result in
                        if let id = row.homebrewPackageID { return result.homebrewPackageID == id }
                        return result.appInfo.path == row.appInfo.path
                    }
                    if !offered { retainedForWork.insert(row.id) }
                }
            }
        }

        // Check for cancellation before final processing
        if Task.isCancelled {
            return
        }

        // Stop or an external pin may arrive while a slower source finishes.
        let casks = installedCasksByPath
        for source in sourcesToScan {
            guard let rows = updatesBySource[source] else { continue }
            let remaining = rows.filter { row in
                if isActive(row) && !row.canStartUpdate { return true }
                guard !isPinned(row, casks: casks) else { return false }
                if row.status == .idle && !hasAppTarget(row) { return false }
                return !retainedForWork.contains(row.id) || row.status != .idle || isActive(row)
            }
            if rows.count != remaining.count { updatesBySource[source] = remaining }
        }

        // Deduplicate: Remove Homebrew apps that also exist in Sparkle (when auto_updates=true and toggle is ON)
        // Rationale: If an app has both Homebrew cask and Sparkle framework with auto_updates=true,
        // prefer the developer's choice (built-in Sparkle updater) and avoid showing in both categories
        if showAutoUpdatesInHomebrew, let homebrewApps = updatesBySource[.homebrew], let sparkleApps = updatesBySource[.sparkle] {
            // Build set of Sparkle app paths for quick lookup
            let sparkleAppPaths = Set(sparkleApps.map { $0.appInfo.path })

            // Filter out Homebrew apps that have both:
            // 1. auto_updates=true (developer chose built-in updater)
            // 2. Sparkle framework (exists in Sparkle category)
            let deduplicatedHomebrew = homebrewApps.filter { brewApp in
                if isActive(brewApp) { return true }
                if case .failed = brewApp.status { return true }
                guard let autoUpdates = brewApp.appInfo.autoUpdates, autoUpdates else {
                    return true  // Keep: no auto_updates flag
                }

                // Exclude if app also exists in Sparkle (prefer Sparkle)
                return !sparkleAppPaths.contains(brewApp.appInfo.path)
            }

            // Update with deduplicated list
            updatesBySource[.homebrew] = deduplicatedHomebrew
        }

        // Calculate unsupported apps (always calculate - it's instant, toggle only controls UI visibility)
        let unsupportedApps = apps.filter { app in
            // Not a web app (web apps update with browser)
            !app.webApp &&
            // Not an App Store app
            !app.isAppStore &&
            // Not a Homebrew cask/formula
            app.cask == nil &&
            // Doesn't have Sparkle
            !app.hasSparkle
        }.map { app in
            // Create UpdateableApp with unsupported source
            UpdateableApp(
                appInfo: app,
                availableVersion: nil,  // Can't check updates
                availableBuildNumber: nil,
                source: .unsupported,
                adamID: nil,
                appStoreURL: nil,
                status: .idle,
                progress: 0.0,
                isSelectedForUpdate: false,  // Can't update unsupported apps
                releaseTitle: nil,
                releaseDescription: nil,
                releaseNotesLink: nil,
                releaseDate: nil,
                isPreRelease: false,
                isIOSApp: false,
                foundInRegion: nil,
                appcastItem: nil
            )
        }

        await processSourceResults(source: .unsupported, apps: unsupportedApps)

        // lastScanDate only decides whether a full scan is due. Replace
        // evidence from the requested sources even while that scan is due.
        // Settings and the app inventory may change while a checker awaits.
        func sameInstallation(_ lhs: AppInfo, _ rhs: AppInfo) -> Bool {
            lhs.bundleIdentifier == rhs.bundleIdentifier && lhs.cask == rhs.cask &&
                lhs.creationDate == rhs.creationDate && lhs.contentChangeDate == rhs.contentChangeDate &&
                lhs.appVersion == rhs.appVersion && lhs.appBuildNumber == rhs.appBuildNumber
        }
        let enabled = enabledSources
        let retained = enabled.subtracting(sourcesToScan)
        let installed = Dictionary(AppState.shared.sortedApps.lazy.map { ($0.path, $0) },
                                   uniquingKeysWith: { first, _ in first })
        let offered = Set(updatesBySource.filter { $0.key != .current }.values.flatMap { $0.map(\.appInfo.path) })
        let previous = Dictionary(updatesBySource[.current, default: []].map { ($0.appInfo.path, $0) },
                                  uniquingKeysWith: { first, _ in first })
        let currentApps = visibleApps.compactMap { scanned -> UpdateableApp? in
            guard let app = installed[scanned.path], sameInstallation(scanned, app),
                  !app.webApp, !offered.contains(app.path), !invalidatedPaths.contains(app.path.brewBundleURL) else { return nil }
            var evidence = comparisons[app.path, default: []].intersection(enabled)
            let prior = previous[app.path].flatMap { sameInstallation($0.appInfo, app) ? $0 : nil }
            if let prior { evidence.formUnion(prior.currentSources.intersection(retained)) }
            if !app.hasSparkle { evidence.remove(.sparkle) }
            if !app.isAppStore { evidence.remove(.appStore) }
            guard !evidence.isEmpty else { return nil }
            if var row = prior {
                row.currentSources = evidence
                return row
            }
            return UpdateableApp(
                appInfo: app,
                availableVersion: app.appVersion,  // Already up-to-date
                availableBuildNumber: nil,
                source: .current,
                adamID: nil,
                appStoreURL: nil,
                status: .idle,
                progress: 0.0,
                isSelectedForUpdate: false,  // Already current, no update needed
                releaseTitle: nil,
                releaseDescription: nil,
                releaseNotesLink: nil,
                releaseDate: nil,
                isPreRelease: false,
                isIOSApp: false,
                foundInRegion: nil,
                fetchedReleaseNotes: nil,
                appcastItem: nil,
                currentSources: evidence
            )
        }

        // The checker may have deliberately skipped an app before it was unpinned.
        let uncertain = changedPins.union(invalidated).union(occupied)
        // A pin or reservation can change before the first Browse scan.
        // Resolve only affected tokens, once per scan, never once per app.
        for id in uncertain.subtracting(linksAtScanStart.values) {
            for path in brewOperations.changedBundlePaths(for: id) { linksAtScanStart[path] = id }
        }
        await processSourceResults(source: .current, apps: currentApps, invalidated: uncertain)

        // Rebuild hidden apps list for display
        // This ensures ALL hidden apps appear in the sidebar, even those without updates
        await rebuildHiddenAppsList(allApps: apps)

        if !invalidatedPaths.isEmpty || !occupied.isEmpty || !changedPins.isEmpty || !invalidated.isEmpty {
            lastScanDate = nil
        } else if sources == nil {
            lastScanDate = Date()
        }

        // Print formatted debug report to console after scan completes
        if debugLogging {
            printOS("\n" + UpdaterDebugLogger.shared.generateDebugReport())
        }

        // Clear task reference on completion
        currentScanTask = nil

    }

    private var enabledSources: Set<UpdateSource> {
        var enabled = Set<UpdateSource>()
        if checkAppStore { enabled.insert(.appStore) }
        if checkHomebrew { enabled.insert(.homebrew) }
        if checkSparkle { enabled.insert(.sparkle) }
        return enabled
    }

    /// Rebuild hidden apps list from storage for display in sidebar
    /// This populates hiddenUpdates with ALL hidden apps (even those without updates)
    private func rebuildHiddenAppsList(allApps: [AppInfo]) async {
        let hidden = hiddenApps

        // For each hidden app in storage, create an UpdateableApp for display
        for (bundleID, source) in hidden {
            // Skip if already in hiddenUpdates (was found during update check)
            if hiddenUpdates.contains(where: { $0.uniqueIdentifier == bundleID }) {
                continue
            }

            // Find the app in sortedApps
            guard let appInfo = allApps.first(where: { $0.bundleIdentifier == bundleID }) else {
                // App no longer exists, remove from hidden storage
                var mutableHidden = hidden
                mutableHidden.removeValue(forKey: bundleID)
                hiddenApps = mutableHidden
                continue
            }

            // Create UpdateableApp without update info (just for display)
            let updateableApp = UpdateableApp(
                appInfo: appInfo,
                availableVersion: nil,
                availableBuildNumber: nil,
                source: source,
                adamID: nil,
                appStoreURL: nil,
                status: .idle,
                progress: 0.0,
                isSelectedForUpdate: false,
                releaseTitle: nil,
                releaseDescription: nil,
                releaseNotesLink: nil,
                releaseDate: nil,
                isPreRelease: false,
                isIOSApp: false,
                foundInRegion: nil,
                appcastItem: nil
            )

            hiddenUpdates.append(updateableApp)
        }
    }

    private func isActive(_ app: UpdateableApp) -> Bool {
        if let package = app.homebrewPackageID { return reservedHomebrew.contains(package) }
        return appClaims[app.id] != nil
    }

    private func processSourceResults(
        source: UpdateSource, apps: [UpdateableApp],
        invalidated: Set<HomebrewPackageID> = []
    ) async {
        // A pinned cask is neither an upgrade offer nor evidence the app is current.
        // The same installation can also be returned by another update source.
        let casks = installedCasksByPath
        let live = updatesBySource[source, default: []].filter { app in
            // Keep real progress until the callback. An idle Brew reservation
            // is still skippable when the external pin predates dispatch.
            if isActive(app) && !app.canStartUpdate { return true }
            guard !isPinned(app, casks: casks) else { return false }
            if case .failed = app.status { return true }
            return isActive(app)
        }
        let livePaths = Set(live.map { $0.appInfo.path.brewBundleURL })
        let superseded = invalidated.union(live.compactMap(\.homebrewPackageID))
        // When the exact targets are known, a token alone cannot retire a copy.
        let unresolved = invalidated.subtracting(linksAtScanStart.values)
        let sortedApps = apps.filter { app in
            guard hasAppTarget(app), !isPinned(app, casks: casks) else { return false }
            if let package = app.homebrewPackageID { return !superseded.contains(package) }
            let path = app.appInfo.path.brewBundleURL
            guard !livePaths.contains(path) else { return false }
            if let owner = linksAtScanStart[path], invalidated.contains(owner) { return false }
            let token = caskToken(for: app.appInfo, in: casks)
            return !unresolved.contains { $0.matchesCask(token) }
        }.sorted { $0.appInfo.appName.sortKey < $1.appInfo.appName.sortKey }

        // Filter ignored and version-skipped apps
        let ignored = ignoredApps
        let visible = sortedApps.filter { app in
            // Check if app is in ignored list
            guard let ignoredVersions = ignored[app.uniqueIdentifier],
                  let ignoredVersion = ignoredVersions[source.rawValue] else {
                return true // Not ignored, show it
            }

            // If ignoredVersion is nil, permanently ignored
            if ignoredVersion == nil {
                return false
            }

            // If ignoredVersion matches availableVersion, skip this version
            if let availableVersion = app.availableVersion,
               availableVersion == ignoredVersion {
                return false
            }

            // Newer version available, show it
            return true
        }
        let hiddenAppsFromSource = sortedApps.filter { app in
            guard let ignoredVersions = ignored[app.uniqueIdentifier],
                  let ignoredVersion = ignoredVersions[source.rawValue] else {
                return false
            }
            return ignoredVersion == nil || app.availableVersion == ignoredVersion
        }

        // Update results (set to empty array even if no visible results to indicate "completed")
        updatesBySource[source] = live + visible

        // Add hidden apps to hidden list
        for app in hiddenAppsFromSource {
            if !hiddenUpdates.contains(where: { $0.uniqueIdentifier == app.uniqueIdentifier }) {
                hiddenUpdates.append(app)
            }
        }

        // Mark source as no longer scanning
        scanningSources.remove(source)
    }

    /// Cancel the current scan operation
    func cancelScan() {
        isScanning = false  // Immediately update UI state
        currentScanTask?.cancel()
        currentScanTask = nil
        scanningSources.removeAll()  // Clear scanning state for all sources
    }

    /// Remove pre-release apps from a specific source without rescanning
    /// This is more efficient than rescanning when toggling off pre-releases
    func removePreReleaseApps(from source: UpdateSource) {
        guard var apps = updatesBySource[source] else { return }

        // Filter out pre-release apps
        apps = apps.filter { !$0.isPreRelease }

        // Update the source with filtered apps
        updatesBySource[source] = apps
    }

    // A cached Sparkle, Store or Current row can predate adoption as a cask.
    // Index once per list so pin checks don't walk the app library for each row.
    private var installedCasksByPath: [URL: String] {
        var result: [URL: String] = [:]
        for app in AppState.shared.sortedApps {
            if let cask = app.cask { result[app.path.brewBundleURL] = cask }
        }
        if AppState.shared.sortedApps.isEmpty { result = lastCaskPaths }
        else { lastCaskPaths = result }
        // A reload temporarily empties sortedApps. A receipt-qualified row
        // still identifies an older Sparkle or Store offer at this path.
        for row in updatesBySource[.homebrew, default: []] {
            if let package = row.homebrewPackageID, package.matchesCask(result[row.appInfo.path.brewBundleURL] ?? row.appInfo.cask) {
                result[row.appInfo.path.brewBundleURL] = package.fullName
            }
        }
        for (path, id) in brewOperations.upgrades.linkedCasks { result[path] = id.fullName }
        for (id, paths) in brewOperations.occupiedPaths {
            for path in paths { result[path] = id.fullName }
        }
        return result
    }

    // AppInfo can be a name-only match. A verified Caskroom link at
    // another path takes precedence over that hint for the same token.
    private func caskToken(for app: AppInfo, in casks: [URL: String]) -> String? {
        let path = app.path.brewBundleURL
        guard let token = casks[path] ?? app.cask else { return nil }
        let state = brewOperations.upgrades
        if state.linkedCasks[path] == nil && state.linkedTokens.contains(token) { return nil }
        // Reservations capture exact targets even before Browse loads.
        if let (_, paths) = brewOperations.occupiedPaths.first(where: { $0.key.matchesCask(token) }),
           !paths.isEmpty && !paths.contains(path) { return nil }
        return token
    }

    private func brewBusy(_ app: UpdateableApp, casks: [URL: String]? = nil) -> Bool {
        let path = app.appInfo.path.brewBundleURL
        let token = caskToken(for: app.appInfo, in: casks ?? installedCasksByPath)
        return brewOperations.upgrades.claims([path]) || brewOperations.upgrades.isBusy(cask: token)
    }

    // A cached row may predate adoption. Hold the exact path even when
    // neither the app library nor the most recent Brew scan knows its owner.
    private func claimApp(_ app: UpdateableApp) -> Bool {
        guard let live = updatesBySource[app.source]?.first(where: { $0.id == app.id }),
              canStartUpdate(live) else { return false }
        let path = live.appInfo.path.brewBundleURL
        let token = caskToken(for: live.appInfo, in: installedCasksByPath)
        let brew = HomebrewController.shared
        guard !brew.busyCask(at: [path]) else { return false }
        var owner: HomebrewPackageID?
        if let token, !token.isEmpty {
            let id = HomebrewPackageID(name: token, isCask: true)
            let links = brew.caskBundlePaths(id)
            if links.isEmpty || links.contains(path) {
                owner = brew.installation(id, resolveShortName: !token.contains("/"))?.id
            }
        } else {
            owner = brew.caskOwningBundle(path)
        }
        if let owner {
            guard !brew.isPinned(owner), brewOperations.upgrades.startCommand(owner, upgrading: false) else { return false }
        }
        let claim = AppClaim(cask: owner)
        appClaims[app.id] = claim
        brewOperations.upgrades.appPaths[claim.lease] = [path]
        return true
    }

    private func releaseApp(_ app: UpdateableApp) {
        guard let claim = appClaims.removeValue(forKey: app.id) else { return }
        brewOperations.upgrades.appPaths[claim.lease] = nil
        if let target = claim.cask { brewOperations.upgrades.endCommand(target) }
        pendingBatch.remove(app.id)
        if claim.invalidated || isPinned(app) {
            updatesBySource[app.source]?.removeAll { row in
                if case .failed = row.status { return false }
                return row.id == app.id
            }
        }
    }

    private func retireOffers(for package: HomebrewPackageID) {
        let casks = installedCasksByPath
        let paths = brewOperations.changedBundlePaths(for: package)
        for source in [UpdateSource.sparkle, .appStore, .current] where package.isCask {
            updatesBySource[source]?.removeAll { app in
                let path = app.appInfo.path.brewBundleURL
                guard appClaims[app.id]?.cask == package || linksAtScanStart[path] == package ||
                      (paths.isEmpty ? package.matchesCask(caskToken(for: app.appInfo, in: casks)) : paths.contains(path))
                else { return false }
                // A queued driver must revalidate at its slot. A running
                // driver still owns progress and the terminal diagnostic.
                guard appClaims[app.id] != nil else { return true }
                appClaims[app.id]?.invalidated = true
                return false
            }
        }
        updatesBySource[.homebrew]?.removeAll { $0.homebrewPackageID == package }
        lastScanDate = nil
    }

    private func isPinned(cask: String?, path: URL) -> Bool {
        if brewOperations.temporaryPins.contains(where: { id, paths in
            paths.isEmpty ? id.matchesCask(cask) : paths.contains(path.brewBundleURL)
        }) { return true }
        guard let cask, !cask.isEmpty else { return false }
        let id = HomebrewPackageID(name: cask, isCask: true)
        let brew = HomebrewController.shared
        guard brew.isPinned(id) else { return false }
        // A name-only hint may refer to a pinned copy elsewhere. Inspect
        // only this marker's rack, never the entire Caskroom or app library.
        let links = brew.caskBundlePaths(id)
        return links.isEmpty || links.contains(path.brewBundleURL)
    }

    private func isPinned(_ app: UpdateableApp, casks: [URL: String]? = nil) -> Bool {
        if let package = app.homebrewPackageID {
            return brewOperations.temporaryPins[package] != nil || HomebrewController.shared.isPinned(package)
        }
        let path = app.appInfo.path.brewBundleURL
        return isPinned(cask: caskToken(for: app.appInfo, in: casks ?? installedCasksByPath), path: path)
    }

    @objc private func homebrewPinsChanged() {
        removePinnedUpdates()
        // Rebuild offers on the next visit, including those unpinned in Browse.
        lastScanDate = nil
    }

    func removePinnedUpdates(finishing: UUID? = nil) {
        let casks = installedCasksByPath
        for (source, apps) in updatesBySource {
            let remaining = apps.filter { row in
                if row.id != finishing {
                    if isActive(row) { return true }
                    switch row.status {
                    case .idle: guard hasAppTarget(row) else { return false }
                    case .failed: break
                    default: return true
                    }
                }
                return !isPinned(row, casks: casks)
            }
            if remaining.count != apps.count { updatesBySource[source] = remaining }
        }
    }

    func updateApp(_ app: UpdateableApp) async {
        removePinnedUpdates()
        if app.source == .homebrew {
            guard canStartUpdate(app), let package = app.homebrewPackageID,
                  reserveHomebrewQueue([package]) else { return }
            try? await runQueue([app])
            return
        }
        guard claimApp(app) else { return }
        try? await runUpdate(app)
    }

    // Run again when a Sparkle queue slot opens. A later retry may have
    // reused the same row, so only the original lease can retire the offer.
    private func canLaunch(_ app: UpdateableApp, claim: AppClaim, pinnedByPath: Bool) -> Bool {
        guard appClaims[app.id]?.lease == claim.lease, updatesBySource[app.source]?.contains(app) == true else { return false }
        let brew = HomebrewController.shared
        if !hasAppTarget(app) || appClaims[app.id]?.invalidated == true || pinnedByPath || isPinned(app) || claim.cask.map(brew.isPinned) == true {
            updatesBySource[app.source]?.removeAll { $0.id == app.id }
            return false
        }
        return !brew.busyCask(at: [app.appInfo.path.brewBundleURL], excluding: claim.cask)
    }

    private func canDispatchApp(_ app: UpdateableApp) async -> Bool {
        guard let claim = appClaims[app.id] else { return false }
        // A reservation can outlive the token. Another cask can now own
        // this exact bundle, even if Browse has not reloaded its links.
        let pinned = await HomebrewController.shared.hasPinnedBundle([app.appInfo.path.brewBundleURL])
        return !Task.isCancelled && canLaunch(app, claim: claim, pinnedByPath: pinned)
    }

    private func runUpdate(_ app: UpdateableApp) async throws {
        var waitingForSparkle = false
        defer { if app.source != .homebrew && !waitingForSparkle { releaseApp(app) } }
        try Task.checkCancellation()
        guard !isSelfUpdate(app.appInfo) else { return }
        // Keep unknown owners out of the queue when a pinned link already
        // exists. Every Sparkle operation rechecks on acquiring a slot.
        if app.source == .appStore || (app.source == .sparkle && appClaims[app.id]?.cask == nil) {
            guard await canDispatchApp(app) else { return }
        } else if app.source == .homebrew && isPinned(app) {
            removePinnedUpdates(finishing: app.id)
            return
        }
        switch app.source {
        case .homebrew:
            if let package = app.homebrewPackageID {
                // A Browse refresh retired this queued installation. Only an
                // actual cancellation should stop the remaining commands.
                if brewOperations.upgrades.wasRemoved(package) {
                    updatesBySource[.homebrew]?.removeAll { $0.id == app.id }
                    return
                }
                // Claim the live row before suspending. A queued snapshot may already
                // have been removed, completed or taken by another action.
                guard var apps = updatesBySource[.homebrew],
                      let index = apps.firstIndex(where: { $0.id == app.id && $0.homebrewPackageID == package }),
                      apps[index].canStartUpdate else { return }
                try brewOperations.upgrades.checkInstallation(package)
                let previous = apps[index]
                apps[index].status = .downloading
                updatesBySource[.homebrew] = apps
                GlobalConsoleManager.shared.appendOutput("Starting Homebrew update for \(app.appInfo.appName) (\(package.kindFlag) \(package.fullName))...\n", source: CurrentPage.updater.title)

                // A pin may arrive either before dispatch or while brew is running.
                // Only the former is a skipped command.
                var passedLaunchChecks = false
                do {
                    let selection = apps[index].homebrewSelection.map {
                        HomebrewInstallation(id: package, root: $0.root, versions: $0.versions)
                    }
                    try brewOperations.beginUpgrade(package, selection: selection)
                    defer { brewOperations.endUpgrade(package) }
                    try await HomebrewController.shared.upgradePackage(package) {
                        try self.brewOperations.checkUpgrade(package)
                        if package.isCask && self.brewOperations.upgrades.claims([app.appInfo.path.brewBundleURL]) {
                            throw HomebrewController.AppInUse(id: package)
                        }
                        passedLaunchChecks = true
                    }
                    try brewOperations.checkUpgrade(package, allowVersionChange: true)

                    GlobalConsoleManager.shared.appendOutput("✓ Successfully updated \(app.appInfo.appName) to version \(app.availableVersion ?? "unknown")\n", source: CurrentPage.updater.title)

                    // Only remove from list if upgrade succeeded
                    brewOperations.installationChanged.send(package)
                    updatesBySource[.homebrew]?.removeAll { $0.id == app.id }

                    if package.isCask {
                        await refreshApps(updatedApp: app.appInfo)
                    }
                } catch {
                    if error is HomebrewController.AppInUse && !brewOperations.upgrades.wasRemoved(package) {
                        updateStatus(for: app, status: previous.status, progress: previous.progress)
                        return
                    }
                    // Losing the receipt during a refresh is not proof of removal.
                    // Leave the failed quote retryable until its root or owner changes.
                    if brewOperations.upgrades.wasRemoved(package) ||
                        (error is HomebrewInstallationChanged &&
                         !HomebrewController.shared.receiptUnavailable(package, root: previous.homebrewSelection?.root)) {
                        brewOperations.installationChanged.send(package)
                        updatesBySource[.homebrew]?.removeAll { $0.id == app.id }
                        if error is CancellationError { throw error }
                        GlobalConsoleManager.shared.appendOutput("✗ Failed to update \(app.appInfo.appName): \(homebrewErrorDetail(error))\n", source: CurrentPage.updater.title)
                        return
                    }
                    if error is CancellationError {
                        updateStatus(for: app, status: .idle, progress: 0)
                        removePinnedUpdates(finishing: app.id)
                        GlobalConsoleManager.shared.appendOutput("Homebrew update cancelled\n", source: CurrentPage.updater.title)
                        throw error
                    }
                    let pinned = isPinned(app)
                    if passedLaunchChecks || !pinned {
                        let detail = homebrewErrorDetail(error)
                        GlobalConsoleManager.shared.appendOutput("✗ Failed to update \(app.appInfo.appName): \(detail)\n", source: CurrentPage.updater.title)
                        printOS("Error updating Homebrew package \(package.fullName): \(detail)")
                        if !pinned { updateStatus(for: app, status: .failed(detail), progress: 0) }
                    }
                    if pinned { removePinnedUpdates(finishing: app.id) }
                }
            }

        case .appStore:
            if let adamID = app.adamID {
                GlobalConsoleManager.shared.appendOutput("Starting App Store update for \(app.appInfo.appName) (adamID: \(adamID))...\n", source: CurrentPage.updater.title)

                // Update the app status
                if var apps = updatesBySource[.appStore],
                   let index = apps.firstIndex(where: { $0.id == app.id }) {
                    apps[index].status = .downloading
                    updatesBySource[.appStore] = apps
                }

                // Perform update (new API throws errors)
                do {
                    try await AppStoreUpdater.shared.updateApp(adamID: adamID, appPath: app.appInfo.path, isIOSApp: app.isIOSApp) { [weak self] progress, status in
                        Task { @MainActor in
                            guard let self, self.appClaims[app.id] != nil else { return }
                            if var apps = self.updatesBySource[.appStore],
                               let index = apps.firstIndex(where: { $0.id == app.id }) {
                                apps[index].progress = progress

                                // Update status based on App Store phase
                                if status.contains("Downloading") || status.contains("Preparing") {
                                    // Phase 0 or 4: Downloading or preparing
                                    apps[index].status = .downloading
                                    self.updatesBySource[.appStore] = apps
                                } else if status.contains("Installing") {
                                    // Phase 1: Installing
                                    apps[index].status = .installing
                                    self.updatesBySource[.appStore] = apps
                                } else {
                                    // Other phases: Keep updating progress but maintain current status
                                    self.updatesBySource[.appStore] = apps
                                }
                            }
                        }
                    }

                    await finishAppUpdate(app)
                    UpdaterDebugLogger.shared.log(.appStore, "✅ App Store update completed for adamID \(adamID)")
                    GlobalConsoleManager.shared.appendOutput("✓ Successfully updated \(app.appInfo.appName) from App Store\n", source: CurrentPage.updater.title)

                } catch {
                    // Handle errors from the new throwing API
                    let message = error.localizedDescription
                    printOS("❌ App Store update failed for adamID \(adamID): \(message)")
                    GlobalConsoleManager.shared.appendOutput("✗ Failed to update \(app.appInfo.appName) from App Store: \(message)\n", source: CurrentPage.updater.title)

                    // Update UI to show error (matching Sparkle's error display pattern)
                    if var apps = updatesBySource[.appStore],
                       let index = apps.firstIndex(where: { $0.id == app.id }) {
                        apps[index].status = .failed(message)
                        apps[index].progress = 0.0
                        updatesBySource[.appStore] = apps
                    }
                }
            }

        case .sparkle:
            // Use Sparkle's updater via UpdateQueue to prevent concurrent update conflicts
            // SPUUpdater will automatically get feed URL from Info.plist via delegate

            // Check if update already queued/running for this app
            if UpdateQueue.shared.containsOperation(for: app.appInfo.bundleIdentifier) {
                UpdaterDebugLogger.shared.log(.sparkle, "⚠️ Update already queued for \(app.appInfo.appName)")
                printOS("Update already queued for \(app.appInfo.appName)")
                GlobalConsoleManager.shared.appendOutput("⚠ Update already queued for \(app.appInfo.appName)\n", source: CurrentPage.updater.title)
                return
            }

            GlobalConsoleManager.shared.appendOutput("Starting Sparkle update for \(app.appInfo.appName) (target version: \(app.availableVersion ?? "unknown"))...\n", source: CurrentPage.updater.title)

            UpdaterDebugLogger.shared.log(.sparkle, "═══ Initiating update for \(app.appInfo.appName)")
            UpdaterDebugLogger.shared.log(.sparkle, "  Bundle ID: \(app.appInfo.bundleIdentifier)")
            UpdaterDebugLogger.shared.log(.sparkle, "  Current version: \(app.appInfo.appVersion)")
            UpdaterDebugLogger.shared.log(.sparkle, "  Target version: \(app.availableVersion ?? "unknown")")

            // Set initial downloading status
            updateStatus(for: app, status: .downloading, progress: 0.0)

            guard let lease = appClaims[app.id]?.lease else { return }
            // Create Sparkle update operation (blocks until completion)
            let operation = SparkleUpdateOperation(
                app: app,
                includePreReleases: self.includeSparklePreReleases,
                canStart: { [weak self] in
                    guard let self, let claim = self.appClaims[app.id], claim.lease == lease else { return false }
                    self.appClaims[app.id]?.started = true
                    return await self.canDispatchApp(app)
                },
                progressCallback: { [weak self] progress, status in
                    guard let self = self else { return }
                    Task { @MainActor in
                        guard self.appClaims[app.id]?.lease == lease else { return }
                        self.updateStatus(for: app, status: status, progress: progress)
                    }
                },
                completionCallback: { [weak self] success, error in
                    guard let self = self else { return }
                    Task { @MainActor in
                        guard self.appClaims[app.id]?.lease == lease else { return }
                        defer { self.releaseApp(app) }
                        if success {
                            UpdaterDebugLogger.shared.log(.sparkle, "═══ Update completed successfully for \(app.appInfo.appName)")
                            GlobalConsoleManager.shared.appendOutput("✓ Successfully updated \(app.appInfo.appName) via Sparkle\n", source: CurrentPage.updater.title)
                            // Update completed - remove from list and refresh (only flush updated app's bundle)
                            await self.finishAppUpdate(app)
                        } else if error is CancellationError {
                            self.updateStatus(for: app, status: .idle, progress: 0)
                        } else {
                            // Update failed - show error
                            let message = error?.localizedDescription ?? "Unknown error"
                            UpdaterDebugLogger.shared.log(.sparkle, "═══ Update failed for \(app.appInfo.appName): \(message)")
                            GlobalConsoleManager.shared.appendOutput("✗ Failed to update \(app.appInfo.appName) via Sparkle: \(message)\n", source: CurrentPage.updater.title)
                            self.updateStatus(for: app, status: .failed(message), progress: 0.0)
                        }
                    }
                }
            )

            // Add to queue (limits concurrent operations to prevent Sparkle conflicts)
            waitingForSparkle = true
            // A queued Operation cancelled before main() has no driver callback.
            operation.completionBlock = { [weak self] in
                Task { @MainActor in
                    guard let self, let claim = self.appClaims[app.id], claim.lease == lease, !claim.started else { return }
                    self.updateStatus(for: app, status: .idle, progress: 0)
                    self.releaseApp(app)
                }
            }
            UpdateQueue.shared.addOperation(operation)

        case .unsupported:
            // Unsupported apps cannot be updated - do nothing
            UpdaterDebugLogger.shared.log(.sparkle, "⚠️ Cannot update unsupported app: \(app.appInfo.appName)")
            break

        case .current:
            // Current apps are already up-to-date - do nothing
            UpdaterDebugLogger.shared.log(.sparkle, "ℹ️ App is already current: \(app.appInfo.appName)")
            break
        }
    }

    /// Update an iOS app from the App Store
    func updateIOSApp(_ app: UpdateableApp) async {
        removePinnedUpdates()
        guard claimApp(app) else { return }
        defer { releaseApp(app) }
        guard await canDispatchApp(app) else { return }
        guard app.isIOSApp, let adamID = app.adamID else {
            printOS("❌ Not an iOS app or missing adamID")
            GlobalConsoleManager.shared.appendOutput("✗ Not an iOS app or missing adamID for \(app.appInfo.appName)\n", source: CurrentPage.updater.title)
            return
        }

        GlobalConsoleManager.shared.appendOutput("Starting iOS app update for \(app.appInfo.appName) (adamID: \(adamID))...\n", source: CurrentPage.updater.title)

        // Update status
        if var apps = updatesBySource[.appStore],
           let index = apps.firstIndex(where: { $0.id == app.id }) {
            apps[index].status = .downloading
            apps[index].progress = 0.0
            updatesBySource[.appStore] = apps
        }

        // Call AppStoreUpdater to download (which will trigger our observer)
        do {
            try await AppStoreUpdater.shared.updateApp(
                adamID: adamID,
                appPath: app.appInfo.path,
                isIOSApp: true,
                progress: { [weak self] progress, status in
                    Task { @MainActor in
                        guard let self, self.appClaims[app.id] != nil else { return }
                        if var apps = self.updatesBySource[.appStore],
                           let index = apps.firstIndex(where: { $0.id == app.id }) {
                            apps[index].progress = progress

                            // Update status based on App Store phase (match real updateApp logic)
                            if status.contains("Downloading") || status.contains("Preparing") {
                                // Phase 0 or 4: Downloading or preparing
                                apps[index].status = .downloading
                                self.updatesBySource[.appStore] = apps
                            } else if status.contains("Installing") {
                                // Phase 1: Installing
                                apps[index].status = .installing
                                self.updatesBySource[.appStore] = apps
                            } else {
                                // Other phases: Keep updating progress but maintain current status
                                self.updatesBySource[.appStore] = apps
                            }
                        }
                    }
                }
            )
            await finishAppUpdate(app)
            GlobalConsoleManager.shared.appendOutput("✓ Successfully updated iOS app \(app.appInfo.appName)\n", source: CurrentPage.updater.title)
        } catch {
            printOS("❌ iOS app update failed: \(error)")
            GlobalConsoleManager.shared.appendOutput("✗ Failed to update iOS app \(app.appInfo.appName): \(error.localizedDescription)\n", source: CurrentPage.updater.title)
            if var apps = updatesBySource[.appStore],
               let index = apps.firstIndex(where: { $0.id == app.id }) {
                apps[index].status = .failed("Open in App Store to update using the App Store button to the left.")
                updatesBySource[.appStore] = apps
            }
        }
    }

    func updateAll(source: UpdateSource) async {
        removePinnedUpdates()
        guard let apps = availableUpdates[source] else { return }

        // Only update apps that are selected for update
        let selectedApps = apps.filter { $0.isEligibleForBatchUpdate && (source == .homebrew || claimApp($0)) }
        guard !selectedApps.isEmpty else { return }
        let packages = Set(selectedApps.compactMap(\.homebrewPackageID))
        guard reserveHomebrewQueue(packages) else { return }

        GlobalConsoleManager.shared.appendOutput("Starting batch update for \(selectedApps.count) app(s) from \(source.rawValue)...\n", source: CurrentPage.updater.title)

        do { try await runQueue(selectedApps) } catch { return }

        GlobalConsoleManager.shared.appendOutput("Finished processing the \(source.rawValue) update queue\n", source: CurrentPage.updater.title)
    }

    /// Update all selected apps across all sources (concurrent per-source)
    func updateSelectedApps() async {
        removePinnedUpdates()
        guard !isUpdatingAll else { return }
        var queues = availableUpdates.mapValues { $0.filter(\.isEligibleForBatchUpdate) }
            .filter { !$0.value.isEmpty }
        guard !queues.isEmpty else { return }
        let packages = Set(queues[.homebrew, default: []].compactMap(\.homebrewPackageID))
        guard reserveHomebrewQueue(packages) else { return }
        // Prefer the reserved command over a second installer for the same bundle.
        for source in [UpdateSource.appStore, .sparkle] {
            queues[source] = queues[source]?.filter(claimApp)
        }
        let selected = Set(queues.values.flatMap { $0.map(\.id) })
        guard !selected.isEmpty else { return }
        batchSize = selected.count
        pendingBatch = selected

        GlobalConsoleManager.shared.appendOutput("Starting updates for \(totalAppsToUpdate) selected app(s) across all sources...\n", source: CurrentPage.updater.title)

        await withTaskGroup(of: Void.self) { group in
            for selectedApps in queues.values {
                group.addTask {
                    try? await self.runQueue(selectedApps)
                }
            }
        }

        GlobalConsoleManager.shared.appendOutput("Finished processing the selected update queues\n", source: CurrentPage.updater.title)
    }

    private func reserveHomebrewQueue(_ packages: Set<HomebrewPackageID>) -> Bool {
        guard !packages.isEmpty else { return true }
        guard reservedHomebrew.isEmpty, brewOperations.upgrades.beginAppUpdates(packages) else { return false }
        reservedHomebrew = packages
        return true
    }

    private func runQueue(_ apps: [UpdateableApp]) async throws {
        guard apps.first?.source == .homebrew else {
            for (index, app) in apps.enumerated() {
                do { try await runUpdate(app) } catch {
                    for pending in apps.dropFirst(index + 1) { releaseApp(pending) }
                    throw error
                }
            }
            return
        }
        // Only the Brew queue owns these reservations.
        defer {
            pendingBatch.subtract(apps.map(\.id))
            // Stop leaves unvisited items. Retire removed installations but keep
            // valid offers retryable. Never release a later claim on a finished ID.
            if !reservedHomebrew.isEmpty {
                let removed = reservedHomebrew.filter(brewOperations.upgrades.wasRemoved)
                if !removed.isEmpty {
                    updatesBySource[.homebrew]?.removeAll { row in
                        guard let package = row.homebrewPackageID else { return false }
                        return removed.contains(package) && apps.contains(row)
                    }
                }
                brewOperations.upgrades.endAppUpdates(reservedHomebrew)
                reservedHomebrew.removeAll()
                removePinnedUpdates()
            }
        }
        for app in apps {
            guard let package = app.homebrewPackageID, reservedHomebrew.contains(package) else { continue }
            defer {
                pendingBatch.remove(app.id)
                brewOperations.upgrades.endAppUpdates([package])
                reservedHomebrew.remove(package)
            }
            try await runUpdate(app)
        }
    }

    /// Update the status and progress of an app in the updates list
    private func updateStatus(for app: UpdateableApp, status: UpdateStatus, progress: Double) {
        if var apps = updatesBySource[app.source],
           let index = apps.firstIndex(where: { $0.id == app.id }) {
            apps[index].status = status
            apps[index].progress = progress
            updatesBySource[app.source] = apps
        }
    }

    // REMOVED: refreshSparkleAppWithURL - no longer needed with simplified Sparkle approach
    // Alternate feed URLs are not supported when using SPUUpdater directly

    // Only a successful driver result supersedes quotes from other sources.
    private func finishAppUpdate(_ app: UpdateableApp) async {
        let path = app.appInfo.path.brewBundleURL
        completedPaths.send(path)
        for source in [UpdateSource.homebrew, .sparkle, .appStore, .current] {
            updatesBySource[source]?.removeAll { row in
                row.id == app.id || (!isActive(row) && row.appInfo.path.brewBundleURL == path)
            }
        }
        lastScanDate = nil
        await refreshApps(updatedApp: app.appInfo)
    }

    /// Refresh all apps after an update
    /// - Parameter updatedApp: Optional specific app that was updated (only flushes that bundle for performance)
    private func refreshApps(updatedApp: AppInfo? = nil) async {
        let folderPaths = await MainActor.run {
            FolderSettingsManager.shared.folderPaths
        }

        // Only flush cache for the app that was just updated (or all if none specified)
        if let app = updatedApp {
            Pearcleaner.flushBundleCaches(for: [app])
        } else {
            Pearcleaner.flushBundleCaches(for: AppState.shared.sortedApps)
        }

        await loadAppsAsync(folderPaths: folderPaths, useStreaming: false)
    }
}
