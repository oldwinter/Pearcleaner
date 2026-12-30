//
//  HomebrewUpdateChecker.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/13/25.
//

// Modified in this fork: retain same-name casks and formulae as independent updates.
// Modified by oldwinter to exclude pinned installations from app update offers.
// Modified by oldwinter to avoid claiming skipped packages are current.

import Foundation

class HomebrewUpdateChecker {
    static func checkForUpdates(apps: [AppInfo], includeFormulae: Bool, showAutoUpdatesInHomebrew: Bool = true) async -> [UpdateableApp] {
        await scan(apps: apps, includeFormulae: includeFormulae, showAutoUpdatesInHomebrew: showAutoUpdatesInHomebrew).updates
    }

    // Keep the scope of the actual lookup alongside its offers. An omitted
    // or unreadable receipt cannot establish that an app is up to date.
    static func scan(apps: [AppInfo], includeFormulae: Bool, showAutoUpdatesInHomebrew: Bool) async
        -> (updates: [UpdateableApp], currentPaths: Set<URL>) {
        await GlobalConsoleManager.shared.appendOutput("Checking for Homebrew updates...\n", source: CurrentPage.updater.title)

        // Filter apps that have a cask identifier
        // When showAutoUpdatesInHomebrew=false: exclude casks with auto_updates=true (they'll only appear in Sparkle)
        let brewApps = apps.filter { app in
            guard let cask = app.cask, !cask.isEmpty else { return false }

            // If user disabled auto-updating apps in Homebrew section, filter them out
            if !showAutoUpdatesInHomebrew, let autoUpdates = app.autoUpdates, autoUpdates {
                return false  // Skip apps with auto_updates=true
            }

            return true
        }

        await GlobalConsoleManager.shared.appendOutput("Found \(brewApps.count) Homebrew-managed apps to check\n", source: CurrentPage.updater.title)

        // Step 1: Build list of installed packages by scanning Cellar/Caskroom (~70ms)
        // This enables the fast hybrid API approach instead of slow `brew outdated` command
        var installedCasks: [InstalledPackage] = []
        var installedFormulae: [InstalledPackage] = []

        // Scan casks (always needed)
        try? await HomebrewController.shared.streamInstalledPackages(cask: true) { name, displayName, desc, version, isPinned, tap, tapRbPath, installedOnRequest in
            // Check for cancellation during streaming
            if Task.isCancelled || isPinned {
                return
            }
            installedCasks.append(InstalledPackage(
                name: name,
                displayName: displayName,
                description: desc,
                version: version,
                isCask: true,
                isPinned: isPinned,
                tap: tap,
                tapRbPath: tapRbPath,
                installedOnRequest: installedOnRequest  // Always true for casks
            ))
        }

        // Check for cancellation before scanning formulae
        if Task.isCancelled {
            return ([], [])
        }

        // Scan formulae only if enabled
        if includeFormulae {
            try? await HomebrewController.shared.streamInstalledPackages(cask: false) { name, displayName, desc, version, isPinned, tap, tapRbPath, installedOnRequest in
                // Check for cancellation during streaming
                if Task.isCancelled || isPinned {
                    return
                }
                installedFormulae.append(InstalledPackage(
                    name: name,
                    displayName: displayName,
                    description: desc,
                    version: version,
                    isCask: false,
                    isPinned: isPinned,
                    tap: tap,
                    tapRbPath: tapRbPath,
                    installedOnRequest: installedOnRequest
                ))
            }
        }

        // Carry the installation from the scan across the asynchronous version check.
        var installations: [HomebrewPackageID: HomebrewInstallation] = [:]
        for package in installedCasks + installedFormulae {
            installations[package.id] = HomebrewController.shared.installation(package.id)
        }

        // A missing or inconsistent tap receipt must not turn a third-party
        // install into a core lookup or an offer we cannot safely dispatch.
        installedCasks.removeAll { installations[$0.id] == nil }
        installedFormulae.removeAll { installations[$0.id] == nil }

        // A recheck or an auto-update filter can hide a second copy. Only
        // return an app from this request, but consider all known paths when
        // deciding whether a legacy token without a staged link is unique.
        let inventory = await MainActor.run { AppState.shared.sortedApps }
        let byToken = Dictionary(grouping: apps + inventory) { $0.cask?.split(separator: "/").last }
        let eligible = Dictionary(grouping: brewApps) { $0.cask?.split(separator: "/").last }
        var owners: [HomebrewPackageID: AppInfo] = [:]
        for index in installedCasks.indices {
            let id = installedCasks[index].id
            let token = Substring(id.name)
            guard let candidates = eligible[token] else { continue }
            let links = HomebrewController.shared.caskBundlePaths(id)
            let paths = Set(byToken[token, default: []].compactMap { app in
                id.matchesCask(app.cask) ? app.path.brewBundleURL : nil
            })
            let matches = links.isEmpty ? paths : paths.intersection(links)
            guard matches.count == 1, let path = matches.first,
                  let app = candidates.first(where: { id.matchesCask($0.cask) && $0.path.brewBundleURL == path }) else { continue }
            owners[id] = app
            installedCasks[index].matchedBundle = (app.appVersion, app.appBuildNumber)
        }

        // Step 2: Check outdated using FAST hybrid API approach (~650ms)
        // Much faster than `brew outdated` command (~2.3s) - uses parallel API calls + .rb fallback for taps
        await GlobalConsoleManager.shared.appendOutput("Checking outdated packages (scanning \(installedCasks.count) casks", source: CurrentPage.updater.title)
        if includeFormulae {
            await GlobalConsoleManager.shared.appendOutput(", \(installedFormulae.count) formulae", source: CurrentPage.updater.title)
        }
        await GlobalConsoleManager.shared.appendOutput(")...\n", source: CurrentPage.updater.title)

        guard !Task.isCancelled, !installedFormulae.isEmpty || !installedCasks.isEmpty else { return ([], []) }
        // An empty list of offers can also mean lookup failure. Only use
        // comparisons the API or tap checker actually completed.
        var current = Set<HomebrewPackageID>()
        let outdatedPackages = await HomebrewController.shared.getOutdatedPackagesHybrid(
            formulae: installedFormulae,
            casks: installedCasks,
            onCurrent: { current.insert($0) }
        ).filter { installations[$0.id] != nil && !HomebrewController.shared.isPinned($0.id) }
        var checked = Set<URL>()
        for id in current {
            guard let app = owners[id], !HomebrewController.shared.isPinned(id),
                  !Version(versionNumber: app.appVersion.stripBrewRevisionSuffix(), buildNumber: nil).isEmpty else { continue }
            checked.insert(app.path)
        }

        guard !outdatedPackages.isEmpty else {
            await GlobalConsoleManager.shared.appendOutput("No updates found for the unpinned Homebrew packages checked\n", source: CurrentPage.updater.title)
            return ([], checked)
        }

        await GlobalConsoleManager.shared.appendOutput("Found \(outdatedPackages.count) outdated package(s)\n", source: CurrentPage.updater.title)

        var updateableApps: [UpdateableApp] = []

        // Process outdated casks (GUI apps) - no API calls needed, versions already included
        for outdatedPkg in outdatedPackages where outdatedPkg.id.isCask {
            guard let appInfo = owners[outdatedPkg.id] else { continue }

            // Use app's ACTUAL version from Info.plist (ground truth) instead of Homebrew's stale record
            // This eliminates false positives for auto-updating apps (Sparkle, direct downloads)
            let installedClean = appInfo.appVersion.stripBrewRevisionSuffix()
            let availableClean = outdatedPkg.availableVersion.stripBrewRevisionSuffix()

            // Compare ACTUAL app version vs latest Homebrew version
            let installed = Version(versionNumber: installedClean, buildNumber: nil)
            let available = Version(versionNumber: availableClean, buildNumber: nil)

            // Only add if truly outdated (available > installed)
            // Homebrew's .metadata/ record is ignored for comparison (can be stale if app auto-updated)
            guard !installed.isEmpty && !available.isEmpty else { continue }
            guard available > installed else {
                // Core can report an equal release as outdated on bundle_version.
                // Comparing only the display version cannot overturn that result.
                if outdatedPkg.id.tap == nil && available == installed { continue }
                checked.insert(appInfo.path)
                continue
            }

            // Keep actual version from Info.plist for accurate UI display
            // (Comparison above already used this version, so UI should match)
            let correctedAppInfo = AppInfo(
                id: appInfo.id,
                path: appInfo.path,
                bundleIdentifier: appInfo.bundleIdentifier,
                appName: appInfo.appName,
                appVersion: appInfo.appVersion,  // Use ACTUAL version from Info.plist (ground truth)
                appBuildNumber: appInfo.appBuildNumber,
                appIcon: appInfo.appIcon,
                webApp: appInfo.webApp,
                wrapped: appInfo.wrapped,
                system: appInfo.system,
                arch: appInfo.arch,
                cask: appInfo.cask,
                steam: appInfo.steam,
                hasSparkle: appInfo.hasSparkle,
                isAppStore: appInfo.isAppStore,
                adamID: appInfo.adamID,
                autoUpdates: appInfo.autoUpdates,
                bundleSize: appInfo.bundleSize,
                lipoSavings: appInfo.lipoSavings,
                fileSize: appInfo.fileSize,
                fileIcon: appInfo.fileIcon,
                creationDate: appInfo.creationDate,
                contentChangeDate: appInfo.contentChangeDate,
                lastUsedDate: appInfo.lastUsedDate,
                dateAdded: appInfo.dateAdded,
                entitlements: appInfo.entitlements,
                teamIdentifier: appInfo.teamIdentifier
            )

            let updateableApp = UpdateableApp(
                appInfo: correctedAppInfo,  // Use version from Homebrew metadata
                availableVersion: outdatedPkg.availableVersion,  // Available version from brew outdated
                availableBuildNumber: nil,  // Homebrew doesn't provide separate build numbers
                source: .homebrew,
                adamID: nil,
                appStoreURL: nil,
                status: .idle,
                progress: 0.0,
                isSelectedForUpdate: true,
                releaseTitle: nil,
                releaseDescription: nil,
                releaseNotesLink: nil,
                releaseDate: nil,
                isPreRelease: false,  // Homebrew updates are not pre-releases
                isIOSApp: false,  // Homebrew apps are never iOS apps
                foundInRegion: nil,
                fetchedReleaseNotes: nil,  // Homebrew doesn't provide release notes
                appcastItem: nil,
                homebrewPackageID: outdatedPkg.id, homebrewSelection: installations[outdatedPkg.id].map { ($0.root, $0.versions) }
            )
            updateableApps.append(updateableApp)
        }

        // Process outdated formulae (CLI tools) if enabled - no API calls needed
        if includeFormulae {
            // The hybrid check already compares formula revisions. A cask with
            // the same token has no bearing on this formula's update.
            for outdatedPkg in outdatedPackages where !outdatedPkg.id.isCask {
                // Create a minimal AppInfo for the formula (CLI tool)
                let formulaAppInfo = AppInfo(
                    id: UUID(),
                    path: URL(fileURLWithPath: "\(HomebrewController.shared.brewPrefix)/bin/\(outdatedPkg.id.name)"), // Placeholder path
                    bundleIdentifier: "com.homebrew.formula.\(outdatedPkg.id.fullName)",
                    appName: outdatedPkg.id.name,
                    appVersion: outdatedPkg.installedVersion,
                    appBuildNumber: nil,  // Formulae don't have build numbers
                    appIcon: nil,
                    webApp: false,
                    wrapped: false,
                    system: false,
                    arch: .universal,
                    cask: nil,
                    steam: false,
                    hasSparkle: false,  // Formulae (CLI tools) don't have Sparkle
                    isAppStore: false, // Formulae are not from App Store
                    adamID: nil,       // Formulae are not from App Store
                    autoUpdates: nil,  // Formulae don't have auto_updates (cask-only property)
                    bundleSize: 0,
                    lipoSavings: nil,
                    fileSize: [:],
                    fileIcon: [:],
                    creationDate: nil,
                    contentChangeDate: nil,
                    lastUsedDate: nil,
                    dateAdded: nil,
                    entitlements: nil,
                    teamIdentifier: nil
                )

                let updateableApp = UpdateableApp(
                    appInfo: formulaAppInfo,
                    availableVersion: outdatedPkg.availableVersion,
                    availableBuildNumber: nil,  // Homebrew doesn't provide separate build numbers
                    source: .homebrew,
                    adamID: nil,
                    appStoreURL: nil,
                    status: .idle,
                    progress: 0.0,
                    isSelectedForUpdate: true,
                    releaseTitle: nil,
                    releaseDescription: nil,
                    releaseNotesLink: nil,
                    releaseDate: nil,
                    isPreRelease: false,
                    isIOSApp: false,
                    foundInRegion: nil,
                    appcastItem: nil,
                    homebrewPackageID: outdatedPkg.id, homebrewSelection: installations[outdatedPkg.id].map { ($0.root, $0.versions) }
                )
                updateableApps.append(updateableApp)
            }
        }

        await GlobalConsoleManager.shared.appendOutput("Processed \(updateableApps.count) updateable app(s) from Homebrew\n", source: CurrentPage.updater.title)

        return (updateableApps, checked)
    }
}
