// Modified by oldwinter to recheck the selected release or delta and finish each queued operation once.
//
//  SparkleUpdateDriver.swift
//  Pearcleaner
//
//  Custom SPUUserDriver for programmatically controlling Sparkle updates.
//  Allows Pearcleaner to download and install updates for third-party Sparkle apps directly.
//

// Modified by oldwinter to finish unavailable offers and reject vanished hosts without terminating.

import Foundation
import Sparkle

class SparkleUpdateDriver: NSObject, SPUUserDriver, SPUUpdaterDelegate, @unchecked Sendable {

    // MARK: - Properties

    private let appBundle: Bundle
    private let feedURL: URL?
    private let includePreReleases: Bool
    private let cachedAppcastItem: SUAppcastItem?  // Pre-validated item from check phase
    private var selectedRelease: SUAppcastItem?
    private var updater: SPUUpdater?
    private let progressCallback: (Double, UpdateStatus) -> Void
    private var completionCallback: ((Bool, Error?) -> Void)?

    private var downloadedBytes: Int64 = 0
    private var totalBytes: Int64 = 0

    private let logger = UpdaterDebugLogger.shared

    // MARK: - Initialization

    init!(appInfo: AppInfo,
         includePreReleases: Bool,
         cachedAppcastItem: SUAppcastItem?,
         progressCallback: @escaping (Double, UpdateStatus) -> Void,
         completionCallback: @escaping (Bool, Error?) -> Void) {
        // Bundle(url:) can return a cached object after removal. Re-read
        // the on-disk metadata before handing a host to Sparkle.
        guard let bundle = Bundle(url: appInfo.path),
              let info = CFBundleCopyInfoDictionaryForURL(appInfo.path as CFURL) as? [String: Any],
              info["CFBundleIdentifier"] as? String == appInfo.bundleIdentifier else { return nil }
        self.appBundle = bundle
        self.feedURL = SparkleUpdateChecker.feedURL(from: bundle)
        self.includePreReleases = includePreReleases
        self.cachedAppcastItem = cachedAppcastItem
        self.selectedRelease = cachedAppcastItem
        self.progressCallback = progressCallback
        self.completionCallback = completionCallback
        super.init()

        // Debug: Log cached item status in driver
        if let cachedItem = cachedAppcastItem {
            logger.log(.sparkle, "  🔍 DEBUG: SparkleUpdateDriver received cached item: \(cachedItem.displayVersionString) (build: \(cachedItem.versionString))")
        } else {
            logger.log(.sparkle, "  ⚠️ DEBUG: SparkleUpdateDriver received nil cached item")
        }
    }

    // MARK: - Public Methods

    func startUpdate() {
        // Never let a missing delegate URL fall through to Sparkle's raw plist value.
        guard feedURL != nil, cachedAppcastItem != nil else {
            finish(false, URLError(.resourceUnavailable))
            return
        }

        logger.log(.sparkle, "━━━ Starting Sparkle update for \(appBundle.bundleIdentifier ?? "unknown")")
        logger.log(.sparkle, "  App path: \(appBundle.bundlePath)")

        Task { @MainActor in
            GlobalConsoleManager.shared.appendOutput("Initializing Sparkle updater for \(appBundle.bundleURL.lastPathComponent)...\n", source: CurrentPage.updater.title)
        }

        // Check for public key
        if let publicKey = appBundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String {
            logger.log(.sparkle, "  ✓ Found SUPublicEDKey: \(publicKey.prefix(20))...")
        } else {
            logger.log(.sparkle, "  ⚠️ No SUPublicEDKey found")
        }

        updater = SPUUpdater(
            hostBundle: appBundle,
            applicationBundle: appBundle,
            userDriver: self,
            delegate: self
        )

        do {
            try updater?.start()
            logger.log(.sparkle, "  ✓ Sparkle updater started successfully")
            updater?.checkForUpdates()
            logger.log(.sparkle, "  ✓ Triggered user-initiated update check (forces SPUUserDriver callbacks)")
        } catch {
            logger.log(.sparkle, "  ❌ Failed to start updater: \(error.localizedDescription)")
            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("✗ Failed to start Sparkle updater: \(error.localizedDescription)\n", source: CurrentPage.updater.title)
            }
            finish(false, error)
        }
    }

    // Sparkle delivers these callbacks on the main thread. Consume the
    // completion before calling out, including during reentrant teardown.
    private func finish(_ success: Bool, _ error: Error?) {
        guard let completionCallback else { return }
        self.completionCallback = nil
        updater = nil
        completionCallback(success, error)
    }

    private func canInstall(_ item: SUAppcastItem) -> Bool {
        // A resume can bypass bestValidUpdate. In that case the only
        // authorized release and delta list are the ones from the check.
        guard let release = selectedRelease, !release.isDeltaUpdate,
              release.hasValidDownload, item.hasValidDownload,
              release.supportsSystem(SparkleUpdateChecker.currentMacOSVersion),
              item.supportsSystem(SparkleUpdateChecker.currentMacOSVersion) else { return false }

        // The target may have been updated while this operation was queued.
        guard let installed = Version(sparkleBundle: appBundle), let build = installed.buildNumber,
              release.upgradeVersion(from: installed) != nil,
              release.matchesDownload(item, from: build) else { return false }

        // Use the same release as the checker. A verified delta can display
        // its build (such as "200a") in place of the parent's short version.
        return includePreReleases || !release.isPreRelease
    }

    // MARK: - SPUUserDriver Protocol (Auto-approve installation, track progress)

    func show(_ request: SPUUpdatePermissionRequest,
             reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Auto-approve without showing permission dialog
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true,
                                        sendSystemProfile: false))
    }

    func showUpdateFound(with appcastItem: SUAppcastItem,
                        state: SPUUserUpdateState,
                        reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard completionCallback != nil, canInstall(appcastItem) else {
            // Dismiss without recording a skipped version in the target app.
            reply(.dismiss)
            finish(false, URLError(.resourceUnavailable))
            return
        }

        logger.log(.sparkle, "  ✓ Update found: \(appcastItem.displayVersionString) (build \(appcastItem.versionString))")
        if let fileURL = appcastItem.fileURL {
            logger.log(.sparkle, "  Download URL: \(fileURL.absoluteString)")
        }
        logger.log(.sparkle, "  Auto-approving installation...")

        Task { @MainActor in
            GlobalConsoleManager.shared.appendOutput("Found update: \(appcastItem.displayVersionString), starting download...\n", source: CurrentPage.updater.title)
        }

        // Auto-approve installation (no UI)
        progressCallback(0.0, .downloading)
        reply(.install)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        totalBytes = Int64(expectedContentLength)
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(expectedContentLength), countStyle: .file)
        logger.log(.sparkle, "  Starting download (\(sizeStr))...")

        Task { @MainActor in
            GlobalConsoleManager.shared.appendOutput("Downloading update (\(sizeStr))...\n", source: CurrentPage.updater.title)
        }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        downloadedBytes += Int64(length)
        let progress = totalBytes > 0 ? Double(downloadedBytes) / Double(totalBytes) : 0.0

        // Log at 25%, 50%, 75% milestones
        let percentage = Int(progress * 100)
        if percentage > 0 && percentage % 25 == 0 {
            let downloaded = ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            logger.log(.sparkle, "  Download progress: \(percentage)% (\(downloaded) / \(total))")
        }

        // Download = 0-75% of total progress
        progressCallback(progress * 0.75, .downloading)
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        let percentage = Int(progress * 100)
        if percentage > 0 && percentage % 25 == 0 {
            logger.log(.sparkle, "  Extraction progress: \(percentage)%")
        }

        // Log extraction start (once at 0%)
        if percentage == 0 {
            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("Extracting update...\n", source: CurrentPage.updater.title)
            }
        }

        // Extraction = 75-95% of total progress
        progressCallback(0.75 + (progress * 0.20), .extracting)
    }

    func showInstallingUpdate(withApplicationTerminated: Bool,
                            retryTerminatingApplication: @escaping () -> Void) {
        if withApplicationTerminated {
            logger.log(.sparkle, "  ✓ Target app terminated, installing update...")
            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("Target app terminated, installing update...\n", source: CurrentPage.updater.title)
            }
        } else {
            logger.log(.sparkle, "  Installing update (app will be terminated)...")
            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("Installing update (app will be terminated)...\n", source: CurrentPage.updater.title)
            }
        }
        // Installing = 95-100%
        progressCallback(0.95, .installing)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool,
                                         acknowledgement: @escaping () -> Void) {
        guard completionCallback != nil else {
            acknowledgement()
            return
        }
        logger.log(.sparkle, "  ✓✓✓ Update installed successfully!")
        if relaunched {
            logger.log(.sparkle, "  App relaunched")
        }

        Task { @MainActor in
            GlobalConsoleManager.shared.appendOutput("✓ Sparkle update installed successfully\n", source: CurrentPage.updater.title)
            if relaunched {
                GlobalConsoleManager.shared.appendOutput("App relaunched\n", source: CurrentPage.updater.title)
            }
        }

        progressCallback(1.0, .completed)
        finish(true, nil)
        acknowledgement()
    }

    func showUpdaterError(_ error: Error,
                         acknowledgement: @escaping () -> Void) {
        logger.log(.sparkle, "  ❌❌❌ Sparkle updater error:")
        logger.log(.sparkle, "    \(error.localizedDescription)")
        if let nsError = error as NSError? {
            logger.log(.sparkle, "    Domain: \(nsError.domain), Code: \(nsError.code)")
            if let underlyingError = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
                logger.log(.sparkle, "    Underlying: \(underlyingError.localizedDescription)")
            }
        }

        Task { @MainActor in
            GlobalConsoleManager.shared.appendOutput("✗ Sparkle updater error: \(error.localizedDescription)\n", source: CurrentPage.updater.title)
        }

        finish(false, error)
        acknowledgement()
    }

    // MARK: - SPUUserDriver Protocol (Stubbed UI methods)

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        // No UI - stub
    }

    func showUpdateNotFoundWithError(_ error: Error,
                                    acknowledgement: @escaping () -> Void) {
        // No installer callbacks follow this terminal result. If the cycle
        // has already consumed its completion there is nothing left to signal.
        defer {
            let pending: ((Bool, Error?) -> Void)? = completionCallback
            pending?(false, error)
        }
        logger.log(.sparkle, "  ℹ️ No update found: \(error.localizedDescription)")

        Task { @MainActor in
            GlobalConsoleManager.shared.appendOutput("No update available: \(error.localizedDescription)\n", source: CurrentPage.updater.title)
        }

        // Release the waiting operation if the chosen offer disappeared.
        finish(false, error)
        acknowledgement()
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        // No UI - stub
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        // No UI - stub
    }

    func showUpdateInFocus() {
        // No UI - stub
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        // No UI - stub
    }

    func showDownloadDidStartExtractingUpdate() {
        // No UI - stub
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(completionCallback == nil ? .dismiss : .install)
    }

    func dismissUpdateInstallation() {
        // No UI - stub
    }

    // MARK: - SPUUpdaterDelegate Protocol

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        // Authorization cancellation and deferral bypass showUpdaterError.
        // UI dismissal alone can also occur during normal teardown.
        guard updateCheck == .updates, let error else { return }
        finish(false, error)
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        feedURL?.absoluteString
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        // If pre-releases are enabled, allow common pre-release channels
        // If disabled, return empty set (only default/stable channel)
        guard includePreReleases else {
            return []
        }

        // Common pre-release channel names used by Sparkle apps
        return ["beta", "alpha", "nightly", "rc", "dev"]
    }

    func bestValidUpdate(in appcast: SUAppcast, for updater: SPUUpdater) -> SUAppcastItem? {
        // Resolve the previously chosen offer against the current feed.
        // Sparkle must be free to filter it out or choose a matching delta.
        guard let cachedAppcastItem, let item = appcast.items.first(where: {
            !$0.isDeltaUpdate && $0.hasValidDownload &&
            (includePreReleases || !$0.isPreRelease) && $0.matchesOffer(cachedAppcastItem)
        }) else {
            selectedRelease = nil
            return SUAppcastItem.empty()
        }
        selectedRelease = item
        return item
    }
}
