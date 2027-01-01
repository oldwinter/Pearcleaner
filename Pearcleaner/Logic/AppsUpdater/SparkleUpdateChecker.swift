// Modified by oldwinter to validate Sparkle releases and their deltas against the installed bundle.
//
//  SparkleUpdateChecker.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/28/25.
//
//  Simplified Sparkle update checker using SPUUpdater directly
//

import Foundation
import Sparkle

extension Version {
    /// Inventory and Bundle caches can predate an update or store a lone
    /// build as a marketing version. Read both fields from the same plist.
    init?(sparkleBundle bundle: Bundle) {
        guard let info = CFBundleCopyInfoDictionaryForURL(bundle.bundleURL as CFURL) as? [String: Any],
              let build = info["CFBundleVersion"] as? String,
              !build.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // Sparkle uses the original host build for comparison and delta lookup.
        self.init(versionNumber: info["CFBundleShortVersionString"] as? String, buildNumber: build)
    }
}

extension SUAppcastItem {
    /// With no local release, compare numeric builds only. Sparkle 2.8
    /// displays the build itself when the appcast omits its short version.
    func upgradeVersion(from installed: Version) -> Version? {
        let display = displayVersionString.trimmingCharacters(in: .whitespacesAndNewlines)
        let build = versionString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !build.isEmpty else { return nil }
        let buildOnly = (installed.versionNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if buildOnly && !display.isEmpty && display != build { return nil }

        let candidate = Version(versionNumber: buildOnly ? nil : display, buildNumber: build)
        guard candidate > installed else { return nil }
        // Sparkle compares the original enclosure version, including any
        // leading whitespace. Apply that check before ranking offers.
        guard let current = installed.buildNumber,
              SUStandardVersionComparator.default.compareVersion(versionString, toVersion: current) == .orderedDescending
        else { return nil }
        return candidate
    }

    /// Sparkle still decides which OS versions to include in diagnostic passes.
    var hasValidDownload: Bool {
        guard isMacOsUpdate, !isInformationOnlyUpdate, fileURL != nil else { return false }
        return [minimumSystemVersion, maximumSystemVersion].compactMap { $0 }.allSatisfy {
            $0.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)*/#) != nil
        }
    }

    /// A staged item can carry OS checks recorded before a system upgrade.
    func supportsSystem(_ system: Version) -> Bool {
        guard minimumOperatingSystemVersionIsOK, maximumOperatingSystemVersionIsOK else { return false }
        if let minimumSystemVersion, system < Version(versionNumber: minimumSystemVersion, buildNumber: nil) {
            return false
        }
        if let maximumSystemVersion, Version(versionNumber: maximumSystemVersion, buildNumber: nil) < system {
            return false
        }
        return true
    }

    var isPreRelease: Bool {
        if let channel, channel.lowercased() != "release" { return true }
        return isPreReleaseVersion(displayVersionString)
    }

    /// Match the same offer across callbacks and a freshly loaded appcast.
    func matchesOffer(_ other: SUAppcastItem) -> Bool {
        // Feed queries can change between requests. Compare the resolved
        // enclosure URLs, including their own download queries.
        guard let fileURL, let otherURL = other.fileURL else { return false }
        return displayVersionString == other.displayVersionString && versionString == other.versionString &&
            channel == other.channel && isDeltaUpdate == other.isDeltaUpdate &&
            fileURL.absoluteURL == otherURL.absoluteURL
    }

    /// Match the full release or its listed delta for the installed build.
    func matchesDownload(_ item: SUAppcastItem, from build: String) -> Bool {
        guard item.isDeltaUpdate else { return matchesOffer(item) }
        guard versionString == item.versionString, channel == item.channel,
              let listed = deltaUpdates?[build], listed.matchesOffer(item) else { return false }

        // A resumed delta can have the same URL but different source metadata.
        return [listed, item].allSatisfy { delta in
            guard let enclosure = delta.propertiesDictionary["enclosure"] as? [String: Any],
                  enclosure["sparkle:deltaFrom"] as? String == build else { return false }
            if displayVersionString == delta.displayVersionString { return true }

            // Older feeds put the short version only on the full enclosure.
            // Sparkle 2.8 then displays the build for the delta.
            return delta.displayVersionString == versionString &&
                enclosure["sparkle:shortVersionString"] == nil &&
                delta.propertiesDictionary["sparkle:shortVersionString"] == nil
        }
    }
}

/// Result of Sparkle update check - makes Sparkle's decision explicit
private enum SparkleUpdateResult {
    /// Sparkle reported an update to check against the selected appcast item.
    case updateFound(
        appcastItem: SUAppcastItem,
        state: SPUUserUpdateState
    )

    /// Sparkle says no update needed
    case noUpdate(
        reason: SPUNoUpdateFoundReason,
        latestItem: SUAppcastItem?  // May be nil if feed is empty
    )

    /// Sparkle encountered an error
    case error(Error)
}

class SparkleUpdateChecker {
    fileprivate static let logger = UpdaterDebugLogger.shared

    /// Cached current macOS version (computed once per session)
    static let currentMacOSVersion: Version = {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
        return Version(versionNumber: versionString, buildNumber: nil)
    }()

    /// Check for Sparkle updates using SPUUpdater directly
    /// Only start Sparkle after resolving a valid HTTP(S) feed for a third-party app.
    static func checkForUpdates(apps: [AppInfo], includePreReleases: Bool, onCurrent: (@Sendable (URL) -> Void)? = nil) async -> [UpdateableApp] {
        logger.log(.sparkle, "Starting Sparkle update check for \(apps.count) apps (includePreReleases: \(includePreReleases))")
        await GlobalConsoleManager.shared.appendOutput("Checking for Sparkle updates (\(apps.count) apps)...\n", source: CurrentPage.updater.title)

        // Filter apps that have Sparkle feed URLs
        var sparkleApps: [(appInfo: AppInfo, bundle: Bundle, feedURL: URL)] = []

        for appInfo in apps {
            guard let bundle = Bundle(url: appInfo.path) else { continue }

            guard let feedURL = Self.feedURL(from: bundle) else { continue }

            logger.log(.sparkle, "Checking: \(appInfo.appName) - \(feedURL.absoluteString)")
            sparkleApps.append((appInfo, bundle, feedURL))
        }

        guard !sparkleApps.isEmpty else {
            logger.log(.sparkle, "No Sparkle apps with valid feed URLs found")
            return []
        }

        // Check apps in batches to prevent system resource exhaustion
        // Batch size adapts to CPU core count (min: 5, max: 50)
        // Lower minimum helps Intel Macs complete scans faster while still being safe
        var updates: [UpdateableApp] = []
        let batches = createOptimalChunks(from: sparkleApps, minChunkSize: 5, maxChunkSize: 50)

        // Process each batch concurrently
        for batch in batches {
            // Check for cancellation between batches
            if Task.isCancelled {
                break
            }

            let batchResults = await withTaskGroup(of: UpdateableApp?.self) { group in
                for (appInfo, bundle, feedURL) in batch {
                    group.addTask {
                        await Self.checkSingleApp(appInfo: appInfo, bundle: bundle, feedURL: feedURL, includePreReleases: includePreReleases, onCurrent: onCurrent)
                    }
                }

                // Collect non-nil results from this batch
                var batchUpdates: [UpdateableApp] = []
                for await update in group {
                    if let update = update {
                        batchUpdates.append(update)
                    }
                }
                return batchUpdates
            }

            updates.append(contentsOf: batchResults)
        }

        logger.log(.sparkle, "Found \(updates.count) Sparkle updates available")
        await GlobalConsoleManager.shared.appendOutput("Found \(updates.count) Sparkle update(s)\n", source: CurrentPage.updater.title)
        return updates
    }

    /// Check a single app for updates using SPUUpdater
    private static func checkSingleApp(appInfo: AppInfo, bundle: Bundle, feedURL: URL, includePreReleases: Bool, onCurrent: (@Sendable (URL) -> Void)?) async -> UpdateableApp? {
        // Directly proceed with Sparkle check (no pre-flight URL check)
        // Users can hide slow/problematic apps using the eye button to prevent future checks
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                let operation = SparkleCheckerOperation(
                    appInfo: appInfo,
                    bundle: bundle,
                    feedURL: feedURL,
                    includePreReleases: includePreReleases,
                    currentMacOSVersion: Self.currentMacOSVersion
                ) { result in
                    continuation.resume(returning: result)
                }
                operation.onNoUpdate = { reason in
                    if reason == .onLatestVersion || reason == .onNewerThanLatestVersion {
                        onCurrent?(appInfo.path)
                    }
                }
                operation.start()
            }
        }

        return result
    }

    static func feedURL(from bundle: Bundle) -> URL? {
        appcastURL(for: bundle)
    }
}

// MARK: - SPUUpdater Operation

/// Manages a single SPUUpdater instance to check for updates
private class SparkleCheckerOperation: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    var onNoUpdate: ((SPUNoUpdateFoundReason) -> Void)?
    private var loadedItems: [SUAppcastItem]?
    private var finished = false
    private let appInfo: AppInfo
    private let bundle: Bundle
    private let installedVersion: Version?
    private let feedURL: URL
    private let includePreReleases: Bool
    private let currentMacOSVersion: Version
    private let completion: (UpdateableApp?) -> Void
    private var updater: SPUUpdater?

    // Sparkle can report a winner from an earlier selection after asking
    // about a different subset. Never use these items to answer a new pass.
    private var selections: [SUAppcastItem] = []

    init(appInfo: AppInfo, bundle: Bundle, feedURL: URL, includePreReleases: Bool, currentMacOSVersion: Version, completion: @escaping (UpdateableApp?) -> Void) {
        self.appInfo = appInfo
        self.bundle = bundle
        // All filtered passes in this check use the same snapshot.
        self.installedVersion = Version(sparkleBundle: bundle)
        self.feedURL = feedURL
        self.includePreReleases = includePreReleases
        self.currentMacOSVersion = currentMacOSVersion
        self.completion = completion
        super.init()
    }

    func start() {
        guard let installedVersion else {
            finish(with: nil)
            return
        }
        // Log what we're passing to Sparkle for diagnostics
        SparkleUpdateChecker.logger.log(.sparkle, "  🔍 Creating SPUUpdater:")
        SparkleUpdateChecker.logger.log(.sparkle, "     Bundle path: \(bundle.bundlePath)")
        SparkleUpdateChecker.logger.log(.sparkle, "     CFBundleVersion: \(installedVersion.buildNumber ?? "nil")")
        SparkleUpdateChecker.logger.log(.sparkle, "     CFBundleShortVersionString: \(installedVersion.versionNumber ?? "nil")")
        SparkleUpdateChecker.logger.log(.sparkle, "     Feed URL: \(feedURL.absoluteString)")
        SparkleUpdateChecker.logger.log(.sparkle, "     Include pre-releases: \(includePreReleases)")

        // Create SPUUpdater with this operation as both user driver and delegate
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: self, delegate: self)

        do {
            try updater.start()
            updater.checkForUpdates()
            self.updater = updater
        } catch {
            SparkleUpdateChecker.logger.log(.sparkle, "  ❌ Failed to start updater: \(error.localizedDescription)")
            finish(with: nil)
        }
    }

    private func finish(with update: UpdateableApp?) {
        guard !finished else { return }
        finished = true
        onNoUpdate = nil
        loadedItems = nil
        completion(update)
        updater = nil
    }

    private func createUpdate(from callback: SUAppcastItem, includePreReleases: Bool) -> UpdateableApp? {
        // Sparkle may pick a delta for a selected release. Keep the parent
        // for display and for matching a top-level item during installation.
        guard callback.hasValidDownload, let build = installedVersion?.buildNumber,
              let appcastItem = selections.first(where: { $0.matchesDownload(callback, from: build) })
        else { return nil }

        // Sparkle owns the OS filters and may also ask for a diagnostic
        // selection. Only expose a compatible release in the final callback.
        guard appcastItem.supportsSystem(currentMacOSVersion),
              callback.supportsSystem(currentMacOSVersion) else { return nil }

        let availableVersionString = appcastItem.displayVersionString
        let buildVersionString = appcastItem.versionString
        let isPreRelease = appcastItem.isPreRelease
        guard includePreReleases || !isPreRelease else { return nil }

        // Extract release notes
        var releaseTitle: String?
        var releaseDescription: String?
        var releaseNotesLink: String?
        var fetchedReleaseNotes: String?

        if let title = appcastItem.title {
            releaseTitle = title
        }
        if let description = appcastItem.itemDescription {
            releaseDescription = description
        }
        if let notesURL = appcastItem.releaseNotesURL ?? appcastItem.fullReleaseNotesURL {
            releaseNotesLink = notesURL.absoluteString
            // Note: Cannot fetch here synchronously - will be fetched on-demand when sidebar row appears
            fetchedReleaseNotes = nil
        }

        return UpdateableApp(
            appInfo: appInfo,
            availableVersion: availableVersionString,
            availableBuildNumber: buildVersionString,
            source: .sparkle,
            adamID: nil,
            appStoreURL: nil,
            status: .idle,
            progress: 0.0,
            isSelectedForUpdate: false,
            releaseTitle: releaseTitle,
            releaseDescription: releaseDescription,
            releaseNotesLink: releaseNotesLink,
            releaseDate: appcastItem.dateString,
            isPreRelease: isPreRelease,
            isIOSApp: false,
            foundInRegion: nil,
            fetchedReleaseNotes: fetchedReleaseNotes,
            appcastItem: appcastItem  // Cache the validated appcast item
        )
    }

    // MARK: - SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Disable automatic update checks and system profiling
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let result = SparkleUpdateResult.updateFound(appcastItem: appcastItem, state: state)
        processResult(result, reply: reply, acknowledgement: nil)
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let result = extractResultFromNoUpdateError(error)
        processResult(result, reply: nil, acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let result = SparkleUpdateResult.error(error)
        processResult(result, reply: nil, acknowledgement: acknowledgement)
    }

    // MARK: - Helper Methods

    /// Extract structured result from Sparkle's "no update" error
    private func extractResultFromNoUpdateError(_ error: Error) -> SparkleUpdateResult {
        let nsError = error as NSError

        // Verify this is actually a "no update" error from Sparkle
        guard nsError.domain == SUSparkleErrorDomain,
              nsError.code == SUError.noUpdateError.rawValue else {
            // Some other error - treat as genuine error
            return .error(error)
        }

        // Extract latest appcast item (may be nil if feed is empty)
        let latestItem = nsError.userInfo[SPULatestAppcastItemFoundKey] as? SUAppcastItem

        // Extract Sparkle's reason for no update
        let reasonRawValue = (nsError.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value ?? 0
        let sparkleReason = SPUNoUpdateFoundReason(rawValue: reasonRawValue) ?? .unknown

        return .noUpdate(reason: sparkleReason, latestItem: latestItem)
    }

    /// Format SPUNoUpdateFoundReason as human-readable string
    private func formatNoUpdateReason(_ reason: SPUNoUpdateFoundReason) -> String {
        switch reason {
        case .onLatestVersion:
            return "Already on latest version"
        case .onNewerThanLatestVersion:
            return "Newer than latest (ahead of feed)"
        case .systemIsTooOld:
            return "System too old for update"
        case .systemIsTooNew:
            return "System too new for update"
        default:
            return "Unknown reason"
        }
    }

    /// Log comprehensive details about what Sparkle's callback told us
    private func logSparkleCallback(_ result: SparkleUpdateResult) {
        switch result {
        case .updateFound(let appcastItem, let state):
            SparkleUpdateChecker.logger.log(.sparkle, "  📥 CALLBACK: showUpdateFound")
            SparkleUpdateChecker.logger.log(.sparkle, "     App: \(appInfo.appName)")
            SparkleUpdateChecker.logger.log(.sparkle, "     Installed: \(installedVersion?.versionNumber ?? "unknown") (build: \(installedVersion?.buildNumber ?? "unknown"))")
            SparkleUpdateChecker.logger.log(.sparkle, "     Available: \(appcastItem.displayVersionString) (build: \(appcastItem.versionString))")

            if let minOS = appcastItem.minimumSystemVersion {
                SparkleUpdateChecker.logger.log(.sparkle, "     Min system version: \(minOS)")
            }

            if let channel = appcastItem.channel {
                SparkleUpdateChecker.logger.log(.sparkle, "     Channel: \(channel)")
            }

            if let date = appcastItem.dateString {
                SparkleUpdateChecker.logger.log(.sparkle, "     Release date: \(date)")
            }

            let stageDesc = state.stage == .notDownloaded ? "not downloaded" :
                           state.stage == .downloaded ? "downloaded" : "installing"
            let initiatedDesc = state.userInitiated ? "user-initiated" : "automatic"
            SparkleUpdateChecker.logger.log(.sparkle, "     State: \(stageDesc), \(initiatedDesc)")

        case .noUpdate(let reason, let latestItem):
            SparkleUpdateChecker.logger.log(.sparkle, "  📥 CALLBACK: showUpdateNotFoundWithError")
            SparkleUpdateChecker.logger.log(.sparkle, "     App: \(appInfo.appName)")
            SparkleUpdateChecker.logger.log(.sparkle, "     Installed: \(installedVersion?.versionNumber ?? "unknown")")

            if let item = latestItem {
                SparkleUpdateChecker.logger.log(.sparkle, "     Latest: \(item.displayVersionString) (build: \(item.versionString))")
                if let title = item.title {
                    SparkleUpdateChecker.logger.log(.sparkle, "     Title: \(title)")
                }
            } else {
                SparkleUpdateChecker.logger.log(.sparkle, "     Latest: (none in feed)")
            }

            let reasonDesc = formatNoUpdateReason(reason)
            SparkleUpdateChecker.logger.log(.sparkle, "     Reason: \(reasonDesc)")

        case .error(let error):
            SparkleUpdateChecker.logger.log(.sparkle, "  📥 CALLBACK: showUpdaterError")
            SparkleUpdateChecker.logger.log(.sparkle, "     App: \(appInfo.appName)")
            SparkleUpdateChecker.logger.log(.sparkle, "     Error: \(error.localizedDescription)")

            let nsError = error as NSError
            SparkleUpdateChecker.logger.log(.sparkle, "     Domain: \(nsError.domain), Code: \(nsError.code)")
        }
    }

    /// Process Sparkle's result with comprehensive logging and decision-making
    private func processResult(
        _ result: SparkleUpdateResult,
        reply: ((SPUUserUpdateChoice) -> Void)?,
        acknowledgement: (() -> Void)?
    ) {
        // Log what Sparkle told us (comprehensive callback details)
        logSparkleCallback(result)

        // Process based on result type
        switch result {
        case .updateFound(let appcastItem, _):
            SparkleUpdateChecker.logger.log(.sparkle, "  → Processing update found callback")

            // Apply our pre-release filtering if toggle is OFF
            let update = createUpdate(from: appcastItem, includePreReleases: includePreReleases)

            if let update = update {
                SparkleUpdateChecker.logger.log(.sparkle, "  ✅ Showing update: \(update.appInfo.appName) \(installedVersion?.versionNumber ?? "unknown") → \(update.availableVersion ?? "unknown")")
                if update.isPreRelease {
                    SparkleUpdateChecker.logger.log(.sparkle, "     🔵 Marked as pre-release")
                }
            } else {
                // Our filtering rejected it (pre-release filtered or version not newer)
                SparkleUpdateChecker.logger.log(.sparkle, "  ⚠️ Update filtered out by Pearcleaner logic")
            }

            finish(with: update)

        case .noUpdate(let reason, let latestItem):
            let reasonDesc = formatNoUpdateReason(reason)
            SparkleUpdateChecker.logger.log(.sparkle, "  → No update needed: \(reasonDesc)")

            if let onNoUpdate, confirmsCurrent(latestItem) { onNoUpdate(reason) }
            if let item = latestItem {
                let latestVersion = item.displayVersionString
                let latestBuild = item.versionString
                SparkleUpdateChecker.logger.log(.sparkle, "     Latest in feed: \(latestVersion) (build: \(latestBuild))")
            } else {
                SparkleUpdateChecker.logger.log(.sparkle, "     Latest in feed: (none)")
            }

            finish(with: nil)
            acknowledgement?()

        case .error(let error):
            SparkleUpdateChecker.logger.log(.sparkle, "  ❌ Sparkle error: \(error.localizedDescription)")
            finish(with: nil)
            acknowledgement?()
        }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        finish(with: nil)
    }

    // The check phase has no installation UI. Required SPUUserDriver callbacks
    // follow Sparkle 2.8.0's SPUUserDriver.h.
    func showUserInitiatedUpdateCheck(cancellation _: @escaping () -> Void) {}
    func showUpdateReleaseNotes(with _: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_: Error) {}
    func showDownloadInitiated(cancellation _: @escaping () -> Void) {}
    func showDownloadDidReceiveExpectedContentLength(_: UInt64) {}
    func showDownloadDidReceiveData(ofLength _: UInt64) {}
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_: Double) {}
    func showReady(toInstallAndRelaunch _: @escaping (SPUUserUpdateChoice) -> Void) {}
    func showInstallingUpdate(withApplicationTerminated _: Bool, retryTerminatingApplication _: @escaping () -> Void) {}
    func dismissUpdateInstallation() {}

    // MARK: - SPUUpdaterDelegate

    func feedURLString(for updater: SPUUpdater) -> String? {
        // Provide the feed URL to Sparkle
        return feedURL.absoluteString
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        permittedChannels
    }

    private var permittedChannels: Set<String> {
        // If pre-releases are enabled, allow common pre-release channels
        // If disabled, return empty set (only default/stable channel)
        guard includePreReleases else {
            return []
        }

        // Common pre-release channel names used by Sparkle apps
        return ["beta", "alpha", "nightly", "rc", "dev"]
    }

    // Sparkle can omit latestItem both for an empty feed and when our
    // upgrade-only selector returns empty. Keep this check's feed until
    // the terminal callback, independently of the filtered selection passes.
    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        if onNoUpdate != nil { loadedItems = appcast.items }
    }

    private func confirmsCurrent(_ latest: SUAppcastItem?) -> Bool {
        let items = loadedItems ?? latest.map { [$0] } ?? []
        guard !items.isEmpty, bundle.bundleURL.path == appInfo.path.path,
              let info = CFBundleCopyInfoDictionaryForURL(bundle.bundleURL as CFURL) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty, id == appInfo.bundleIdentifier,
              let build = info["CFBundleVersion"] as? String, build == appInfo.appBuildNumber,
              build.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)*/#) != nil else { return false }
        let display = info["CFBundleShortVersionString"] as? String ?? ""
        guard display == appInfo.appVersion else { return false }
        let installed = Version(versionNumber: display, buildNumber: nil)
        let installedBuild = Version(versionNumber: nil, buildNumber: build)
        let channels = permittedChannels
        var confirmed = false
        var matchedLatest = latest == nil
        for item in items {
            // Loading precedes Sparkle's channel and platform filters.
            guard item.isMacOsUpdate, !item.isDeltaUpdate,
                  item.channel.map(channels.contains) ?? true,
                  includePreReleases || !isPreReleaseVersion(item.displayVersionString) else { continue }

            // Neither a failed comparison nor a conflicting build can prove
            // that the installed version is current, even beside an older item.
            let remote = Version(versionNumber: nil, buildNumber: item.versionString)
            guard item.versionString.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)*/#) != nil,
                  installedBuild == remote || installedBuild > remote,
                  SUStandardVersionComparator.default.compareVersion(build, toVersion: item.versionString) != .orderedAscending
            else { return false }
            if display.isEmpty {
                guard item.displayVersionString.isEmpty || item.displayVersionString == item.versionString else { return false }
            } else {
                let release = Version(versionNumber: item.displayVersionString, buildNumber: nil)
                guard !installed.isEmpty, !release.isEmpty,
                      installed == release || (installed > release && installedBuild > remote) else { return false }
            }

            // A newer announcement or malformed OS requirement can disprove
            // Current above. Only a compatible download can establish it.
            guard !item.isInformationOnlyUpdate, item.fileURL != nil,
                  item.minimumOperatingSystemVersionIsOK, item.maximumOperatingSystemVersionIsOK,
                  [item.minimumSystemVersion, item.maximumSystemVersion].compactMap({ $0 }).allSatisfy({
                      $0.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)*/#) != nil
                  }) else { continue }
            if let min = item.minimumSystemVersion, currentMacOSVersion < Version(versionNumber: min, buildNumber: nil) { continue }
            if let max = item.maximumSystemVersion, currentMacOSVersion > Version(versionNumber: max, buildNumber: nil) { continue }
            if item === latest { matchedLatest = true }
            confirmed = true
        }
        return confirmed && matchedLatest
    }

    func bestValidUpdate(in appcast: SUAppcast, for updater: SPUUpdater) -> SUAppcastItem? {
        // SPUUpdaterDelegate 2.8.0 can supply different filters on each
        // invocation. Sparkle controls when major upgrades are eligible.
        guard let installed = installedVersion else { return SUAppcastItem.empty() }
        var best: SUAppcastItem?
        var bestVersion: Version?
        for item in appcast.items {
            guard !item.isDeltaUpdate, item.hasValidDownload,
                  includePreReleases || !item.isPreRelease,
                  let candidate = item.upgradeVersion(from: installed) else { continue }
            if let bestVersion, !(candidate > bestVersion) { continue }

            bestVersion = candidate
            best = item
        }

        // nil hands selection back to Sparkle, which could undo our filtering.
        guard let best else { return SUAppcastItem.empty() }
        selections.append(best)
        SparkleUpdateChecker.logger.log(.sparkle, "  Selected \(best.displayVersionString) (build: \(best.versionString)) from \(appcast.items.count) items")
        return best
    }
}
