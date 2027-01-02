//
//  ReversePathsFetch.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 3/20/24.
//  Modified in the maintenance fork: require a complete CLI inventory, verify linked
//  directories against actual traversal and stop on unreadable search locations.
//

import Foundation
import AppKit
import AlinFoundation

// Only matching data belongs here. CLI discovery must not depend on Spotlight,
// UI streaming, icon loading or updater notifications.
struct OrphanAppIdentity {
    let formattedBundleId: String
    let formattedNames: Set<String>
    let formattedEntitlements: [String]
    let formattedVendor: String?
    let formattedProduct: String?

    init(bundleID: String, names: [String], entitlements: [String]?) {
        formattedBundleId = bundleID.pearFormat()
        formattedNames = Set(names.map { $0.pearFormat() }.filter { !$0.isEmpty })
        formattedEntitlements = (entitlements ?? []).map { $0.pearFormat() }.filter { !$0.isEmpty }
        let components = bundleID.lowercased().split(separator: ".").map(String.init)
        if components.count >= 3 {
            let vendor = components[1].pearFormat()
            let product = components.last!.pearFormat()
            formattedVendor = vendor.count >= 3 ? vendor : nil
            formattedProduct = product.count >= 3 ? product : nil
        } else {
            formattedVendor = nil
            formattedProduct = nil
        }
    }
}

struct OrphanInventory {
    let apps: [OrphanAppIdentity]

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? {
            "Incomplete application inventory: \(reason). Nothing removed."
        }
    }

    init(roots: Set<String>, userApplications: String) throws {
        var found: [OrphanAppIdentity] = []
        var directories = roots.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
        var scanned = Set<String>()
        var links: [(source: URL, target: URL)] = []
        while let directory = directories.popLast() {
            do {
                let resolved = directory.resolvingSymlinksInPath()
                if directory.pathExtension.lowercased() == "app" || resolved.pathExtension.lowercased() == "app" {
                    found.append(try Self.identity(at: directory))
                    continue
                }
                guard !scanned.contains(resolved.path),
                      let entries = try Self.entries(in: resolved, userApplications: userApplications) else { continue }
                scanned.insert(resolved.path)
                for entry in entries {
                    if entry.pathExtension.lowercased() == "app" {
                        found.append(try Self.identity(at: entry))
                        continue
                    }
                    let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard let isDirectory = values.isDirectory, let isLink = values.isSymbolicLink else {
                        throw Failure(reason: "cannot inspect \(entry.path)")
                    }
                    if isLink {
                        let target = entry.resolvingSymlinksInPath()
                        let type = try target.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        guard type.isSymbolicLink == false, let isFolder = type.isDirectory else {
                            throw Failure(reason: "broken or cyclic link at \(entry.path)")
                        }
                        if isFolder { links.append((entry, target)) }
                    } else if isDirectory {
                        directories.append(entry)
                    }
                }
            } catch let error as Failure {
                throw error
            } catch {
                throw Failure(reason: "cannot scan \(directory.path) (\(error.localizedDescription))")
            }
        }
        // Only an enumerated directory is covered. A root prefix alone misses
        // directories inside .app bundles, which stop traversal. Check after
        // all roots so a link can safely point to a later configured folder.
        for link in links where !scanned.contains(link.target.path) {
            throw Failure(reason: "unresolved application folder link at \(link.source.path) to \(link.target.path)")
        }
        guard !found.isEmpty else { throw Failure(reason: "no installed applications found") }
        apps = found
    }

    private static func entries(in folder: URL, userApplications: String) throws -> [URL]? {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && folder.path == userApplications {
            // ~/Applications need not exist. A dangling link is a failed scan.
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) == nil else {
                throw Failure(reason: "broken link at \(folder.path)")
            }
            return nil
        }
    }

    private static func identity(at app: URL) throws -> OrphanAppIdentity {
        var bundle = app.resolvingSymlinksInPath()
        let wrapper = bundle.appendingPathComponent("Wrapper")
        if let wrapperValues = try? wrapper.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            if wrapperValues.isSymbolicLink == true {
                throw Failure(reason: "symlinked Wrapper directory at \(app.path)")
            }
            if wrapperValues.isDirectory == true {
                let wrapped = try FileManager.default.contentsOfDirectory(
                    at: wrapper,
                    includingPropertiesForKeys: [.isSymbolicLinkKey]
                ).filter { $0.pathExtension.lowercased() == "app" }
                guard wrapped.count == 1,
                      (try? wrapped[0].resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else {
                    throw Failure(reason: "cannot identify wrapped app at \(app.path)")
                }
                bundle = wrapped[0]
            }
        }

        // Read the current file even if the importer returned stale or partial metadata.
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        let url = FileManager.default.fileExists(atPath: plist.path) ? plist : bundle.appendingPathComponent("Info.plist")
        guard let info = NSDictionary(contentsOf: url),
              let id = info["CFBundleIdentifier"] as? String,
              !id.isEmpty, id.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw Failure(reason: "cannot read a bundle identifier for \(app.path)")
        }
        let names: [String] = [
            app.deletingPathExtension().lastPathComponent, app.localizedName(),
            bundle.deletingPathExtension().lastPathComponent,
            info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String
        ].compactMap { $0 }
        return OrphanAppIdentity(bundleID: id, names: names, entitlements: getEntitlements(for: bundle.path))
    }
}

class ReversePathsSearcher {
    private let appState: AppState?
    private let paths: [String]
    private let fileManager = FileManager.default
    private var collection: [URL] = []
    private var fileSize: [URL: Int64] = [:]
    private var fileIcon: [URL: NSImage?] = [:]
    private let dispatchGroup = DispatchGroup()
    private let streamingMode: Bool
    private var shouldStop = false

    private let formattedExclusionList: [String]
    private let cachedAppIdentifiers: [OrphanAppIdentity]
    private let scanID: UUID?

    init(appState: AppState? = nil, locations: Locations, fsm: FolderSettingsManager, sortedApps: [AppInfo], streamingMode: Bool = true, scanID: UUID? = nil) {
        self.appState = appState
        self.scanID = scanID
        paths = locations.reverse.paths
        var exclusions: Set<String> = []
        for entry in fsm.fileFolderPathsZ {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            exclusions.insert(trimmed.pearFormat())
            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
                let expanded = (trimmed as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: expanded)
                exclusions.insert(url.standardizedFileURL.path.pearFormat())
                exclusions.insert(url.resolvingSymlinksInPath().standardizedFileURL.path.pearFormat())
            }
        }
        formattedExclusionList = Array(exclusions)
        cachedAppIdentifiers = sortedApps.map { app in
            var names: [String] = [app.appName, app.path.deletingPathExtension().lastPathComponent]
            if let bundle = Bundle(url: app.path) {
                if let bundleName = bundle.infoDictionary?["CFBundleName"] as? String {
                    names.append(bundleName)
                }
                if let displayName = bundle.infoDictionary?["CFBundleDisplayName"] as? String {
                    names.append(displayName)
                }
            }
            return OrphanAppIdentity(bundleID: app.bundleIdentifier, names: names, entitlements: app.entitlements)
        }
        self.streamingMode = streamingMode
    }

    init(paths: [String], exclusions: [String], inventory: OrphanInventory) {
        appState = nil
        scanID = nil
        self.paths = paths
        var normalizedExclusions: Set<String> = []
        for entry in exclusions {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            normalizedExclusions.insert(trimmed.pearFormat())
            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
                let expanded = (trimmed as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: expanded)
                normalizedExclusions.insert(url.standardizedFileURL.path.pearFormat())
                normalizedExclusions.insert(url.resolvingSymlinksInPath().standardizedFileURL.path.pearFormat())
            }
        }
        formattedExclusionList = Array(normalizedExclusions)
        cachedAppIdentifiers = inventory.apps
        streamingMode = false
    }

    func stop() {
        shouldStop = true
    }

    func reversePathsSearch(completion: @escaping () -> Void = {}) {
        Task(priority: .high) {
            await GlobalConsoleManager.shared.appendOutput("Scanning \(paths.count) system locations for orphaned files...\n", source: CurrentPage.orphans.title)

            if streamingMode {
                await self.processLocationsStreaming()
            } else {
                self.processLocations()
                self.calculateFileDetails()
                self.updateAppState()
            }
            completion()
        }
    }

    private func processLocationsStreaming() async {
        // Fail closed: never flag everything as orphaned if installed app inventory is empty.
        guard !cachedAppIdentifiers.isEmpty else {
            await MainActor.run {
                GlobalConsoleManager.shared.appendOutput("⚠️ Skipping orphan scan: installed application list is empty.\n", source: CurrentPage.orphans.title)
                if self.scanID == nil {
                    self.appState?.showProgress = false
                }
            }
            return
        }

        var batch: [(url: URL, size: Int64, icon: NSImage?)] = []
        let batchSize = 10
        var totalFound = 0

        for location in paths where fileManager.fileExists(atPath: location) {
            if shouldStop {
                break
            }
            let beforeCount = batch.count
            await processLocationStreaming(location, batch: &batch, batchSize: batchSize)
            let foundInLocation = batch.count - beforeCount
            if foundInLocation > 0 {
                totalFound += foundInLocation
            }
        }

        // Flush any remaining items only if not stopped
        if !shouldStop && !batch.isEmpty {
            await flushBatch(&batch)
        }

        // Capture totalFound value before MainActor.run to avoid concurrency issues
        let finalCount = totalFound
        let wasStopped = shouldStop

        // Mark scanning as complete (only if still active)
        await MainActor.run {
            if !wasStopped {
                if self.scanID == nil {
                    self.appState?.showProgress = false
                }
                GlobalConsoleManager.shared.appendOutput("✓ Orphan scan complete, found \(finalCount) orphaned files\n", source: CurrentPage.orphans.title)
            }
        }
    }

    private func isSymlinkedDirectory(_ location: String) -> Bool {
        let url = URL(fileURLWithPath: location)
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return true
        }
        return false
    }

    private func processLocationStreaming(_ location: String, batch: inout [(url: URL, size: Int64, icon: NSImage?)], batchSize: Int) async {
        // Never follow a symlinked search root (e.g. ~/Library/Preferences -> ~/Documents/SyncedPrefs).
        guard !isSymlinkedDirectory(location) else {
            printOS("Skipping symlinked orphan scan root: \(location)")
            return
        }
        do {
            let contents = try fileManager.contentsOfDirectory(atPath: location)
            for scannedItemName in contents {
                if shouldStop {
                    return
                }
                let scannedItemURL = URL(fileURLWithPath: location).appendingPathComponent(scannedItemName)
                await processItemStreaming(scannedItemName, scannedItemURL: scannedItemURL, batch: &batch, batchSize: batchSize)
            }
        } catch {
            printOS("Error processing location: \(location), error: \(error)")
        }
    }

    private func isExcludedPath(_ scannedItemURL: URL) -> Bool {
        let standardizedPath = scannedItemURL.standardizedFileURL.path
        let normalizedItemPath = standardizedPath.pearFormat()
        let resolvedItemPath = scannedItemURL.resolvingSymlinksInPath().standardizedFileURL.path.pearFormat()
        if normalizedItemPath.contains("dsstore") || normalizedItemPath.contains("daemonnameoridentifierhere") {
            return true
        }
        for excluded in formattedExclusionList where !excluded.isEmpty {
            if normalizedItemPath == excluded || normalizedItemPath.contains(excluded) ||
                resolvedItemPath == excluded || resolvedItemPath.contains(excluded) {
                return true
            }
        }
        return false
    }

    private func processItemStreaming(_ scannedItemName: String, scannedItemURL: URL, batch: inout [(url: URL, size: Int64, icon: NSImage?)], batchSize: Int) async {
        let normalizedItemPath = scannedItemURL.standardizedFileURL.path.pearFormat()
        let resolvedItemPath = scannedItemURL.resolvingSymlinksInPath().standardizedFileURL.path.pearFormat()

        if isExcludedPath(scannedItemURL) {
            return
        }

        let normalizedItemName = scannedItemName.pearFormat()
        guard !isUUIDFormatted(normalizedItemName),
              !skipReverse.contains(where: { normalizedItemName.contains($0) }),
              isSupportedFileType(at: scannedItemURL.path),
              !isRelatedToInstalledApp(scannedItemURL: scannedItemURL),
              !isExcludedByConditions(normalizedItemPath: normalizedItemPath),
              !isExcludedByConditions(normalizedItemPath: resolvedItemPath) else {
            return
        }

        // Calculate file details immediately
        let size = totalSizeOnDisk(for: scannedItemURL)
        let icon = getIconForFileOrFolderNS(atPath: scannedItemURL)

        // Add to batch
        batch.append((url: scannedItemURL, size: size, icon: icon))

        // Flush batch when it reaches the batch size
        if batch.count >= batchSize {
            await flushBatch(&batch)
        }
    }

    private func flushBatch(_ batch: inout [(url: URL, size: Int64, icon: NSImage?)]) async {
        let batchCopy = batch
        batch.removeAll()
        guard !shouldStop else { return }

        await MainActor.run {
            guard !self.shouldStop else { return }
            var updatedZombieFile = self.appState?.zombieFile ?? ZombieFile.empty
            for item in batchCopy {
                updatedZombieFile.fileSize[item.url] = item.size
                updatedZombieFile.fileIcon[item.url] = item.icon
            }

            // Log progress periodically (every 50 files)
            let currentCount = updatedZombieFile.fileSize.count
            if currentCount % 50 == 0 && currentCount > 0 {
                GlobalConsoleManager.shared.appendOutput("Scanned \(currentCount) orphaned files so far...\n", source: CurrentPage.orphans.title)
            }

            self.appState?.zombieFile = updatedZombieFile
        }
    }

    private struct SearchFailure: LocalizedError {
        let location: String
        let cause: Error
        var errorDescription: String? {
            "Cannot scan orphan location \(location) (\(cause.localizedDescription)). Nothing removed."
        }
    }

    func reversePathsSearchCLI() throws -> [URL] {
        for location in paths {
            do {
                try processLocation(location)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile &&
                (try? fileManager.destinationOfSymbolicLink(atPath: location)) == nil {
                // A missing standard Library subdirectory is optional.
                continue
            } catch {
                throw SearchFailure(location: location, cause: error)
            }
        }
        return collection
    }

    private func processLocations() {
        for location in paths where fileManager.fileExists(atPath: location) {
            dispatchGroup.enter()
            defer { dispatchGroup.leave() }
            do {
                try processLocation(location)
            } catch {
                printOS("Error processing location: \(location), error: \(error)")
            }
        }
    }

    private func processLocation(_ location: String) throws {
        // Never traverse through a symlinked Library root into an arbitrary user folder.
        if isSymlinkedDirectory(location) {
            return
        }
        for name in try fileManager.contentsOfDirectory(atPath: location) {
            processItem(name, scannedItemURL: URL(fileURLWithPath: location).appendingPathComponent(name))
        }
    }

    private func processItem(_ scannedItemName: String, scannedItemURL: URL) {
        let normalizedItemPath = scannedItemURL.standardizedFileURL.path.pearFormat()
        let resolvedItemPath = scannedItemURL.resolvingSymlinksInPath().standardizedFileURL.path.pearFormat()

        if isExcludedPath(scannedItemURL) {
            return
        }

        let normalizedItemName = scannedItemName.pearFormat()
        guard !isUUIDFormatted(normalizedItemName),
              !skipReverse.contains(where: { normalizedItemName.contains($0) }),
              isSupportedFileType(at: scannedItemURL.path),
              !isRelatedToInstalledApp(scannedItemURL: scannedItemURL),
              !isExcludedByConditions(normalizedItemPath: normalizedItemPath),
              !isExcludedByConditions(normalizedItemPath: resolvedItemPath) else {

            return
        }

        collection.append(scannedItemURL)
    }

    private func isRelatedToInstalledApp(scannedItemURL: URL) -> Bool {
        let normalizedItemPath = scannedItemURL.path.pearFormat()

        // Short names need an exact match or pure numeric version suffix (e.g., "Anki" -> "Anki2").
        // A substring with letters such as "Arc" in "Archive" must not hide an unrelated orphan.
        let name = scannedItemURL.lastPathComponent.pearFormat()
        let stem = scannedItemURL.deletingPathExtension().lastPathComponent.pearFormat()
        func matches(_ identifier: String) -> Bool {
            guard !identifier.isEmpty else { return false }
            if name == identifier || stem == identifier {
                return true
            }
            if identifier.count >= 5 && normalizedItemPath.contains(identifier) {
                return true
            }
            // Protect versioned data folders for short-named apps (e.g. Anki -> Anki2, GIMP -> GIMP210)
            // while refusing letter suffixes (Arc must NOT match Archive).
            if identifier.count >= 3 {
                for candidate in [name, stem] where candidate.hasPrefix(identifier) {
                    let suffix = candidate.dropFirst(identifier.count)
                    if !suffix.isEmpty && suffix.allSatisfy(\.isNumber) {
                        return true
                    }
                }
            }
            return false
        }
        for cached in cachedAppIdentifiers {
            if matches(cached.formattedBundleId) || cached.formattedNames.contains(where: matches) {
                return true
            }

            // Protect shared vendor directories (exact folder/stem match, e.g., Adobe, JetBrains)
            // when an installed app belongs to that vendor, without hiding sibling orphans like org.example.Gone.plist.
            if let vendor = cached.formattedVendor, (name == vendor || stem == vendor) {
                return true
            }

            // Protect product-named data directories derived from 3+-part bundle IDs (e.g. com.obsproject.obs-studio -> obs-studio).
            if let product = cached.formattedProduct, matches(product) {
                return true
            }

            // Check entitlements-based matching (using pre-formatted entitlements)
            for entitlementFormatted in cached.formattedEntitlements {
                if !entitlementFormatted.isEmpty && entitlementFormatted.count >= 5 && normalizedItemPath.contains(entitlementFormatted) {
                    return true
                }
            }

            // Check if the path contains /Containers or /Group Containers
            if scannedItemURL.path.contains("/Containers/") {
                let containerName = scannedItemURL.containerNameByUUID().pearFormat()
                if !cached.formattedBundleId.isEmpty && cached.formattedBundleId.count >= 5 && containerName.contains(cached.formattedBundleId) {
                    return true
                }
            }
        }
        return false
    }

    private func isExcludedByConditions(normalizedItemPath: String) -> Bool {

        for condition in conditions {
            // Ensure the condition's bundle_id matches an installed app (condition.bundle_id is already formatted in Conditions.swift)
            guard cachedAppIdentifiers.contains(where: { $0.formattedBundleId == condition.bundle_id || $0.formattedBundleId.contains(condition.bundle_id) }) else {
                continue
            }

            // Include keywords (condition.include is already formatted in Conditions.swift)
            if condition.include.contains(where: { normalizedItemPath.contains($0) }) {
                return true
            }

            // Include force
            if let includeForce = condition.includeForce,
               includeForce.contains(where: { normalizedItemPath.contains($0.path.pearFormat()) }) {
                return true
            }
        }

        return false
    }

    private func isUUIDFormatted(_ fileName: String) -> Bool {
        let uuidRegex = "^[0-9a-fA-F]{32}$" // UUID without dashes
        let regex = try? NSRegularExpression(pattern: uuidRegex)
        let range = NSRange(location: 0, length: fileName.utf16.count)
        return regex?.firstMatch(in: fileName, options: [], range: range) != nil
    }

    private func calculateFileDetails() {
        collection.forEach { path in
            let size = totalSizeOnDisk(for: path)
            fileSize[path] = size
            fileIcon[path] = getIconForFileOrFolderNS(atPath: path)
        }
    }

    private func updateAppState() {
        dispatchGroup.notify(queue: .main) {
            var updatedZombieFile = ZombieFile.empty
            updatedZombieFile.fileSize = self.fileSize
            updatedZombieFile.fileIcon = self.fileIcon

            let totalSize = self.fileSize.values.reduce(0, +)
            let sizeString = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)

            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("✓ Found \(self.collection.count) orphaned files (\(sizeString))\n", source: CurrentPage.orphans.title)
            }

            self.appState?.zombieFile = updatedZombieFile
            self.appState?.showProgress = false
        }
    }

}


