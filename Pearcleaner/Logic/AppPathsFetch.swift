//
//  AppPathsFetch.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 2/6/25.
//  Modified by oldwinter to verify ownership of app data, groups and reports during uninstall.
//

import Foundation
import AppKit
import SwiftUI
import AlinFoundation

// Discover only direct children of known app-data directories. A search root, a
// Spotlight hit, or a helper name from AppInfo is not evidence of ownership.
struct AppFileOwnership {
    enum Directory {
        case domain(Set<String>), byHost, container, group, data, vendor, crashReporter, diagnostics
        case steamShortcut, steamGame, steamManifest
    }

    let target: URL
    let forced: Set<String>
    let spotlightScopes: [URL]
    private let excluded: Set<String>
    private let excludedNames: [String]
    private let excludedPaths: [String]
    private let protectedFolders: [String]
    private let protectedRoots: Set<String>
    private let domain: String
    private let names: Set<String>
    private let dataNames: Set<String>
    private let reportIdentifiers: Set<String>
    private let groups: Set<String>
    private let vendor: String?
    private let product: String?
    private let allowsHelpers: Bool
    private let directories: [String: Directory]
    private static let systemNames = Set(appSupportExclusions.union(skipDeepSearch)
        .union(["Dock", "FileProvider", "Knowledge"]).map { $0.lowercased() })
    // Shared multi-app vendor roots and macOS directories that must never be deleted
    // as top-level children of ~/Library/Application Support, Caches, or Logs.
    private static let protectedSharedDataNames: Set<String> = [
        "adobe", "google", "microsoft", "jetbrains", "mozilla", "autodesk", "wacom",
        "caches", "quick look", "coresimulator", "proapps", "siri", "cloudkit",
        "geoservices", "passkit", "homebrew", "swiftpm", "ilife"
    ]
    let hasValidDomain: Bool

    init(app: AppInfo, locations: Locations, settings: FolderSettingsManager) {
        let parent = app.path.deletingLastPathComponent()
        let outer = parent.deletingLastPathComponent()
        let wrapped = app.wrapped && parent.lastPathComponent == "Wrapper" && outer.pathExtension == "app"
        let target = (wrapped ? outer : app.path).standardizedFileURL
        self.target = target

        // Snapshot settings before dispatching the directory workers, canonicalizing both
        // standardized and symlink-resolved forms so symlinked app folders stay protected.
        var protectedFolderSet: Set<String> = []
        for rawFolder in settings.folderPaths + [target.path] {
            let expanded = (rawFolder as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            protectedFolderSet.insert(url.standardizedFileURL.path.lowercased())
            protectedFolderSet.insert(url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased())
        }
        protectedFolders = Array(protectedFolderSet)

        var exclusionSet: Set<String> = []
        for entry in settings.fileFolderPathsApps {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            exclusionSet.insert(trimmed.pearFormat())
            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
                let expanded = (trimmed as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: expanded)
                exclusionSet.insert(url.standardizedFileURL.path.pearFormat())
                exclusionSet.insert(url.resolvingSymlinksInPath().standardizedFileURL.path.pearFormat())
            }
        }
        excludedPaths = Array(exclusionSet)
        // A web app's title may be identical to an unrelated native application.
        let names: Set<String> = app.webApp ? [] : Set([app.appName, target.deletingPathExtension().lastPathComponent]
            .map { $0.lowercased() }.filter { $0.filter(\.isLetter).count >= 3 })
        self.names = names

        let id = app.bundleIdentifier.lowercased()
        let components = id.components(separatedBy: ".")
        // Accept the product in reverse-domain IDs (io.mpv, md.obsidian) only when the
        // first component is not a generic TLD/prefix (rejects com.apple, com.google, org.vendor),
        // or before a two-letter country/TLD suffix (notion.id).
        let label = app.appName.lowercased()
        let genericLabels = ["com", "org", "net", "edu", "gov", "mil", "int", "biz", "info", "app", "dev"]
        let shortID = components.count == 2 && names.contains(label) && !genericLabels.contains(label) && (
            (components[1] == label && !genericLabels.contains(components[0])) ||
            (components[0] == label && components[1].count == 2 && components[1].allSatisfy(\.isLetter))
        )
        let qualified = components.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
        let valid = qualified && (components.count >= 3 || shortID)
        hasValidDomain = valid
        domain = valid ? id : ""
        allowsHelpers = !app.webApp && components.count >= 3
        vendor = valid && components.count >= 3 ? components[1] : nil
        product = valid && components.count == 3 ? components[2] : nil
        // A two-part ID can identify a file by its full domain, but cannot
        // distinguish a product folder from an entire vendor's data tree.
        dataNames = valid && !shortID && !app.steam ? names.intersection(components.suffix(1)) : []

        // Both metadata and localized display names can fall back to the filename.
        // Corroborate a report label with the product ID or the bundle's own metadata.
        var reports: Set<String> = valid ? [id] : []
        if valid, names.contains(label), !Self.systemNames.contains(label) {
            let bundle = Bundle(url: app.path)
            let declared = ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"].contains { key in
                (bundle?.infoDictionary?[key] as? String)?.lowercased() == label
            }
            if dataNames.contains(label) || (bundle?.bundleIdentifier?.lowercased() == id && declared) {
                reports.insert(label)
            }
        }
        reportIdentifiers = reports

        // Web apps can inherit the browser's shared groups. Only derive their
        // candidates from the full web app ID, even if a host group is signed.
        // Invalid bundle IDs must never inherit group containers either.
        let entitlements = (app.webApp || !valid) ? [] : (app.entitlements ?? [])
        var groups = Set(entitlements.map { $0.lowercased() }.filter { $0.contains(".") && !$0.hasPrefix("icloud.") })
        if valid {
            groups.insert(id)
            groups.insert("group." + id)
            if let team = app.teamIdentifier?.lowercased(), !team.isEmpty {
                groups.insert(team + "." + id)
            }
        }
        self.groups = groups

        // Conditions.include also contains shared vendor and product-family
        // keywords. Only explicit paths for this exact app may add candidates.
        let rules = valid && !app.webApp ? conditions.filter { $0.exactBundleIdentifier == id } : []
        func paths(_ urls: [URL]) -> Set<String> {
            Set(urls.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        }
        forced = paths(rules.flatMap { $0.includeForce ?? [] })
        excluded = Set(paths(rules.flatMap { $0.excludeForce ?? [] }).map { $0.lowercased() })
        excludedNames = rules.flatMap(\.exclude)

        let available = Set(locations.apps.paths.filter { $0.hasPrefix("/") }.map { $0.lowercased() })
        let support = (home + "/Library/Application Support").lowercased()
        // Locations expands third-party support names as search hints. Other
        // configured search roots and all their ancestors are never candidates.
        var boundaries = Set<String>()
        for path in available {
            var parent = (path as NSString).deletingLastPathComponent
            if parent != support { boundaries.insert(path) }
            while !parent.isEmpty && parent != "/" && boundaries.insert(parent).inserted {
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        protectedRoots = boundaries

        var roots: [String: Directory] = [:]
        var scopes: [URL] = []
        func add(_ path: String, _ kind: Directory) {
            guard available.contains(path.lowercased()) else { return }
            let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            guard root.path != "/", root.path != home else { return }
            roots[root.path.lowercased()] = kind
            // Scope metadata queries to app data, never to the whole home directory.
            let parent = root.deletingLastPathComponent().path
            if (parent == home + "/Library" || root.path == home + "/.config") &&
                FileManager.default.fileExists(atPath: root.path) &&
                root.resolvingSymlinksInPath().standardizedFileURL.path == root.path {
                scopes.append(root)
            }
        }
        for library in [home + "/Library", "/Library"] {
            let folders: [String: Directory] = [
                "Preferences": .domain(["plist"]), "Preferences/ByHost": .byHost,
                "Containers": .container, "Group Containers": .group, "Application Scripts": .group,
                "Application Support": .data, "Caches": .data, "Logs": .data,
                "Application Support/CrashReporter": .crashReporter, "Logs/DiagnosticReports": .diagnostics,
                "Caches/org.sparkle-project.Sparkle": .data,
                "Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments":
                    .domain(["sfl", "sfl2", "sfl3"]),
                "HTTPStorages": .domain(["binarycookies"]), "Saved Application State": .domain(["savedstate"]),
                "WebKit": .domain([]), "LaunchAgents": .domain(["plist"]), "LaunchDaemons": .domain(["plist"]),
                "PrivilegedHelperTools": .domain([]), "Internet Plug-Ins": .domain(["plugin"]),
                "PreferencePanes": .domain(["prefpane"]), "Services": .domain(["workflow", "service"]),
                "Extensions": .domain(["kext", "dext"])
            ]
            for (folder, kind) in folders where !skipDeepSearch.contains(String(folder.prefix { $0 != "/" })) {
                add(library + "/" + folder, kind)
            }
        }
        if !app.webApp, !app.steam, let vendor, vendor != product, !Self.systemNames.contains(vendor) {
            let cache = (home + "/Library/Caches").lowercased()
            let vendorSupport = support + "/" + vendor
            if roots[vendorSupport] == nil && !boundaries.contains(vendorSupport) {
                add(vendorSupport, .vendor)
            }
            let vendorCache = cache + "/" + vendor
            if roots[cache] != nil && !boundaries.contains(vendorCache) {
                roots[vendorCache] = .vendor
            }
        }
        add("/Users/Shared/Library/Application Support", .data)
        add("/private/var/db/receipts", .domain(["bom", "plist"]))
        add(locations.cacheDir, .domain([]))
        add(locations.tempDir, .domain([]))
        add(home + "/.config", .data)
        if app.steam {
            add(home + "/Desktop", .steamShortcut)
            add(home + "/Library/Application Support/Steam/steamapps", .steamManifest)
            add(home + "/Library/Application Support/Steam/steamapps/common", .steamGame)
        }
        directories = roots
        spotlightScopes = scopes
    }

    func directory(at path: String) -> Directory? {
        directories[path.lowercased()]
    }

    private func matchesDomain(_ name: String) -> Bool {
        guard !domain.isEmpty else { return false }
        if name == domain { return true }
        // A sibling channel can also start with the full ID and a dot.
        guard allowsHelpers, name.hasPrefix(domain + ".") else { return false }
        let suffix = name.dropFirst(domain.count + 1)
        return ["helper", "agent", "daemon", "service", "xpc", "launcher", "updater"].contains(suffix)
    }

    private static let reportDate: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyy-MM-dd-HHmmss"
        return format
    }()

    private func matchesReport(_ stem: String, ext: String) -> Bool {
        let separator = ext == "ips" ? "-" : "_"
        for id in reportIdentifiers where stem.hasPrefix(id + separator) {
            let suffix = String(stem.dropFirst(id.count + 1))
            if ext == "plist" {
                if suffix.count == 36 && UUID(uuidString: suffix) != nil { return true }
                continue
            }
            let parts = suffix.components(separatedBy: "_")
            if ext == "crash" {
                guard parts.count == 2, let first = parts[1].first, first.isLetter || first.isNumber,
                      parts[1].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { continue }
            } else if parts.count != 1 { continue }
            if parts[0].count == 17, let date = Self.reportDate.date(from: parts[0]),
               Self.reportDate.string(from: date) == parts[0] {
                return true
            }
        }
        return false
    }

    private func matches(_ url: URL, in directory: Directory, verifiedContainers: [URL]) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        switch directory {
        case .domain(let extensions):
            return matchesDomain(name) || (extensions.contains(ext) && matchesDomain(stem))
        case .byHost:
            let host = (stem as NSString).pathExtension
            return ext == "plist" && UUID(uuidString: host) != nil &&
                matchesDomain((stem as NSString).deletingPathExtension)
        case .container:
            guard hasValidDomain else { return false }
            return matchesDomain(name) || forced.contains(url.path) ||
                verifiedContainers.contains { $0.standardizedFileURL.path == url.path }
        case .group:
            return groups.contains(name)
        case .data, .vendor:
            guard !Self.systemNames.contains(name) else { return false }
            if case .data = directory, Self.protectedSharedDataNames.contains(name) {
                return false
            }
            if forced.contains(url.path) { return true }
            let dataExtensions = ["ini", "db", "sqlite", "sqlite3", "json", "plist", "cache", "conf", "log"]
            let base = !url.hasDirectoryPath && dataExtensions.contains(ext) ? stem : name
            if case .data = directory, Self.protectedSharedDataNames.contains(base) {
                return false
            }
            if matchesDomain(name) || matchesDomain(base) { return true }
            guard url.path.hasPrefix(home + "/") else { return false }
            if case .vendor = directory, let vendor, base == product, names.contains(vendor + " " + base) {
                return true
            }
            return dataNames.contains(base) && (base != vendor || base == product)
        case .crashReporter:
            return !url.hasDirectoryPath && ext == "plist" && matchesReport(stem, ext: ext)
        case .diagnostics:
            return !url.hasDirectoryPath && (ext == "ips" || ext == "crash") && matchesReport(stem, ext: ext)
        case .steamGame:
            guard steamGameID(at: target) != nil else { return false }
            return names.contains(name)
        case .steamShortcut:
            guard ext == "app", names.contains(stem), let game = steamGameID(at: target) else { return false }
            return steamGameID(at: url) == game
        case .steamManifest:
            guard let game = steamGameID(at: target) else { return false }
            return name == "appmanifest_\(game).acf"
        }
    }

    private func steamGameID(at bundle: URL) -> String? {
        let script = bundle.appendingPathComponent("Contents/MacOS/run.sh")
        guard let content = try? String(contentsOf: script, encoding: .utf8),
              let range = content.range(of: "steam://run/") else { return nil }
        let digits = content[range.upperBound...].prefix(while: \.isNumber)
        return digits.isEmpty ? nil : String(digits)
    }

    func allowsAssociatedZombieFile(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let path = standardized.path.lowercased()
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL.path
        // Reject symlinks escaping or pointing elsewhere, critical roots, protected folders, and user exclusions.
        guard resolved == standardized.path,
              !protectedRoots.contains(path),
              directory(at: path) == nil,
              !excluded.contains(path),
              !protectedFolders.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) else {
            return false
        }
        if !excludedPaths.isEmpty {
            let normalized = path.pearFormat()
            let resolvedNormalized = resolved.lowercased().pearFormat()
            guard !excludedPaths.contains(where: { normalized.contains($0) || resolvedNormalized.contains($0) }) else {
                return false
            }
        }
        let name = standardized.lastPathComponent.pearFormat()
        for rule in skipConditions {
            if rule.skipPaths.contains(where: { path.hasPrefix($0.lowercased()) }) { return false }
            if rule.skipPrefix.contains(where: name.hasPrefix) && !rule.allowPrefixes.contains(where: name.hasPrefix) {
                return false
            }
        }
        return true
    }

    func allows(_ url: URL, verifiedContainers: [URL]) -> Bool {
        let path = url.path.lowercased()
        if !excludedPaths.isEmpty {
            let normalized = path.pearFormat()
            let resolvedNormalized = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased().pearFormat()
            guard !excludedPaths.contains(where: { normalized.contains($0) || resolvedNormalized.contains($0) }) else { return false }
        }
        if url.path == target.path { return !target.pathComponents.contains(".Trash") }

        guard let folder = directory(at: url.deletingLastPathComponent().standardizedFileURL.path),
              directory(at: path) == nil, !protectedRoots.contains(path),
              !excluded.contains(path), !protectedFolders.contains(where: { $0 == path || $0.hasPrefix(path + "/") }),
              !path.contains(".app/") else { return false }
        if url.pathExtension.lowercased() == "app" {
            guard case .steamShortcut = folder else { return false }
        }

        let name = url.lastPathComponent.pearFormat()
        guard !excludedNames.contains(where: name.contains) else { return false }
        for rule in skipConditions {
            if rule.skipPaths.contains(where: { path.hasPrefix($0.lowercased()) }) { return false }
            if rule.skipPrefix.contains(where: name.hasPrefix) && !rule.allowPrefixes.contains(where: name.hasPrefix) {
                return false
            }
        }

        return matches(url, in: folder, verifiedContainers: verifiedContainers)
    }
}

class AppPathFinder {
    // Shared properties
    private var appInfo: AppInfo
    private var locations: Locations
    private var containerCollection: [URL] = []
    private let collectionAccessQueue = DispatchQueue(label: "com.alienator88.Pearcleaner.appPathFinder.collectionAccess")
    @AppStorage("settings.general.searchSensitivity") private var sensitivityLevel: SearchSensitivityLevel = .strict
    @AppStorage("settings.general.searchTextContent") private var searchTextContent: Bool = false

    // Optional override sensitivity level for per-app settings
    private var overrideSensitivityLevel: SearchSensitivityLevel?

    // GUI-specific properties (can be nil for CLI)
    private var appState: AppState?
    private var undo: Bool = false
    private var scanID: UUID?
    private var completion: (() -> Void)?

    // Use a Set for fast membership testing
    private var collectionSet: Set<URL> = []

    // Precompiled UUID regex
    private static let uuidRegex: NSRegularExpression = {
        return try! NSRegularExpression(
            pattern: "^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$",
            options: .caseInsensitive
        )
    }()

    private let ownership: AppFileOwnership

    // Computed property to get the effective sensitivity level
    private var effectiveSensitivityLevel: SearchSensitivityLevel {
        return overrideSensitivityLevel ?? sensitivityLevel
    }

    // Initializer for both CLI and GUI
    init(appInfo: AppInfo, locations: Locations, appState: AppState? = nil, undo: Bool = false, sensitivityOverride: SearchSensitivityLevel? = nil, scanID: UUID? = nil, completion: (() -> Void)? = nil) {
        self.appInfo = appInfo
        self.locations = locations
        self.appState = appState
        self.undo = undo
        self.overrideSensitivityLevel = sensitivityOverride
        self.scanID = scanID
        self.completion = completion

        self.ownership = AppFileOwnership(app: appInfo, locations: locations, settings: .shared)
    }

    private func initialURLProcessing() {
        let target = ownership.target
        if !target.pathComponents.contains(".Trash") {
            collectionSet.insert(target)
        }
    }

    // Get all container URLs (read-only: inspects ~/Library/Containers/<UUID> metadata without
    // calling containerURL(forSecurityApplicationGroupIdentifier:), which creates directories on disk)
    private func getAllContainers(bundleURL: URL) -> [URL] {
        var containers: [URL] = []
        guard ownership.hasValidDomain else { return containers }
        let bundleIdentifier = Bundle(url: bundleURL)?.bundleIdentifier

        guard let containerBundleIdentifier = bundleIdentifier,
              containerBundleIdentifier.lowercased() == self.appInfo.bundleIdentifier.lowercased() else {
            return containers
        }

        if let containersPath = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Containers") {
            do {
                let containerDirectories = try FileManager.default.contentsOfDirectory(at: containersPath, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                for directory in containerDirectories {
                    let directoryName = directory.lastPathComponent
                    if AppPathFinder.uuidRegex.firstMatch(in: directoryName, options: [], range: NSRange(location: 0, length: directoryName.utf16.count)) != nil {
                        let metadataPlistURL = directory.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
                        if let metadataDict = NSDictionary(contentsOf: metadataPlistURL),
                           let applicationBundleID = metadataDict["MCMMetadataIdentifier"] as? String {
                            if applicationBundleID == self.appInfo.bundleIdentifier {
                                containers.append(directory)
                                Task { @MainActor in
                                    GlobalConsoleManager.shared.appendOutput("Found app container: \(directoryName)\n", source: CurrentPage.applications.title)
                                }
                            }
                        }
                    }
                }
            } catch {
                printOS("Error accessing Containers directory: \(error)")
            }
        }
        return containers
    }

    // The production list includes application inventory, home, and arbitrary
    // third-party support folders. Never descend through those as general roots.
    private func processLocation(_ location: String) {
        guard location.hasPrefix("/") else { return }
        let root = URL(fileURLWithPath: location, isDirectory: true).standardizedFileURL
        guard ownership.directory(at: root.path) != nil,
              root.resolvingSymlinksInPath().standardizedFileURL.path == root.path,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        let found = entries.compactMap { entry -> URL? in
            let url = root.appendingPathComponent(entry)
            // Locations expands user support folders but not vendor caches.
            // Follow only the one approved child using its on-disk spelling.
            if root.path == home + "/Library/Caches", case .vendor? = ownership.directory(at: url.path) {
                processLocation(url.path)
                return nil
            }
            return ownership.allows(url, verifiedContainers: containerCollection) ? url : nil
        }
        collectionAccessQueue.sync { collectionSet.formUnion(found) }
    }

    private func collectLocations() {
        let paths = locations.apps.paths
        DispatchQueue.concurrentPerform(iterations: paths.count) { index in
            processLocation(paths[index])
        }
    }

    private func collectLocationsCLI() {
        locations.apps.paths.forEach(processLocation)
    }

    // Check for associated zombie files, enforcing symlink, exclusion, and protected-root safety guards
    private func fetchAssociatedZombieFiles() -> [URL] {
        let storedFiles = ZombieFileStorage.shared.getAssociatedFiles(for: self.appInfo.path)

        // Only return files that actually exist on disk and pass ownership safety guards.
        // Keep associations in storage so they can be restored if file comes back.
        return storedFiles.filter { url in
            FileManager.default.fileExists(atPath: url.path) && ownership.allowsAssociatedZombieFile(url)
        }
    }

    // Check spotlight index for leftovers missed by manual search
    private func spotlightSupplementalPaths() -> [URL] {
        // Spotlight enabled for all levels with sensitivity-appropriate matching
        // Strict: Exact matches only (via ==[cd] predicate and post-filter)
        // Enhanced/Deep: Contains matches (via CONTAINS[cd] predicate)
        updateOnMain {
            self.appState?.progressStep = 1
        }
        var results: [URL] = []
        let query = NSMetadataQuery()

        let appName = self.appInfo.appName
        let bundleID = self.appInfo.bundleIdentifier

        // Build predicate based on sensitivity level
        switch self.effectiveSensitivityLevel {
        case .strict:
            // Strict: Only exact filename matches
            query.predicate = NSPredicate(format:
                "kMDItemDisplayName ==[cd] %@ OR kMDItemDisplayName ==[cd] %@",
                appName, bundleID)

        case .enhanced:
            // Enhanced: Partial matching in name and path
            query.predicate = NSPredicate(format:
                "kMDItemDisplayName CONTAINS[cd] %@ OR kMDItemPath CONTAINS[cd] %@",
                appName, bundleID)

        case .deep:
            // Deep: Fuzzy search with metadata and AND logic for multi-word names
            var subpredicates: [NSPredicate] = [
                // DisplayName: appName OR bundleID
                NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "kMDItemDisplayName CONTAINS[cd] %@", appName),
                    NSPredicate(format: "kMDItemDisplayName CONTAINS[cd] %@", bundleID)
                ]),
                // Path: appName OR bundleID
                NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "kMDItemPath CONTAINS[cd] %@", appName),
                    NSPredicate(format: "kMDItemPath CONTAINS[cd] %@", bundleID)
                ]),
                // Comment: appName OR bundleID
                NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "kMDItemComment CONTAINS[cd] %@", appName),
                    NSPredicate(format: "kMDItemComment CONTAINS[cd] %@", bundleID)
                ]),
                // Creator: appName OR bundleID
                NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "kMDItemCreator ==[cd] %@", appName),
                    NSPredicate(format: "kMDItemCreator ==[cd] %@", bundleID)
                ]),
                // Copyright: appName OR bundleID (often contains developer/company info)
                NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "kMDItemCopyright CONTAINS[cd] %@", appName),
                    NSPredicate(format: "kMDItemCopyright CONTAINS[cd] %@", bundleID)
                ]),
                // EncodingApplications: appName only (array of apps that processed the file)
                NSPredicate(format: "kMDItemEncodingApplications CONTAINS[cd] %@", appName)
            ]

            // TextContent: appName OR bundleID (optional, controlled by user setting)
            if searchTextContent {
                subpredicates.append(
                    NSCompoundPredicate(orPredicateWithSubpredicates: [
                        NSPredicate(format: "kMDItemTextContent CONTAINS[cd] %@", appName),
                        NSPredicate(format: "kMDItemTextContent CONTAINS[cd] %@", bundleID)
                    ])
                )
            }

            // Add wildcard predicate: ALL name parts must be present (AND logic)
            let nameParts = appName.split(separator: " ")
            if nameParts.count > 1 {
                // For multi-word names: each part must appear in display name OR path
                let partPredicates = nameParts.map { part in
                    NSCompoundPredicate(orPredicateWithSubpredicates: [
                        NSPredicate(format: "kMDItemDisplayName LIKE[cd] %@", "*\(part)*"),
                        NSPredicate(format: "kMDItemPath LIKE[cd] %@", "*\(part)*")
                    ])
                }
                // All parts must be present (AND)
                let allPartsPresent = NSCompoundPredicate(andPredicateWithSubpredicates: partPredicates)
                subpredicates.append(allPartsPresent)
            } else {
                // Single word: just add LIKE for that word
                subpredicates.append(NSPredicate(format: "kMDItemDisplayName LIKE[cd] %@", "*\(appName)*"))
            }

            // Combine all conditions with OR (any match wins)
            query.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: subpredicates)
        }

        guard !ownership.spotlightScopes.isEmpty else { return [] }
        query.searchScopes = ownership.spotlightScopes

        let currentRunLoop = CFRunLoopGetCurrent()

        let finishedNotification = NotificationCenter.default.addObserver(forName: NSNotification.Name.NSMetadataQueryDidFinishGathering, object: query, queue: nil) { _ in
            query.disableUpdates()
            query.stop()
            results = query.results.compactMap { item in
                guard let path = (item as? NSMetadataItem)?.value(forAttribute: kMDItemPath as String) as? String,
                      path.hasPrefix("/") else { return nil }
                return URL(fileURLWithPath: path)
            }

            // Post-filter: Only for Strict level
            if self.effectiveSensitivityLevel == .strict {
                let nameFormatted = appName.pearFormat()
                let bundleFormatted = bundleID.pearFormat()
                results = results.filter { url in
                    let pathFormatted = url.lastPathComponent.pearFormat()
                    return pathFormatted == nameFormatted || pathFormatted == bundleFormatted
                }
            }

            CFRunLoopStop(currentRunLoop)
        }

        query.start()

        // Bound this query's wait. A deferred stop can interrupt a later search
        // when the worker thread and its run loop are reused.
        if CFRunLoopRunInMode(.defaultMode, 5, false) == .timedOut {
            query.stop()
        }

        // Limit results to prevent excessive post-processing delays
        if results.count > 500 {
            results = Array(results.prefix(500))
        }

        NotificationCenter.default.removeObserver(finishedNotification)
        return results
    }

    // Both entry points must reject unsafe candidates before collapsing descendants.
    private func associatedPaths() -> [URL] {
        var candidates = collectionAccessQueue.sync { collectionSet }
        if appState != nil {
            let count = candidates.count
            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("Found \(count) files from manual search\n", source: CurrentPage.applications.title)
                GlobalConsoleManager.shared.appendOutput("Running Spotlight supplemental search...\n", source: CurrentPage.applications.title)
            }
        }

        let existingForced = ownership.forced
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        let supplemental = Set(containerCollection + existingForced)
        let spotlightOnly = Set(spotlightSupplementalPaths()).subtracting(candidates).subtracting(supplemental)
        if appState != nil && !spotlightOnly.isEmpty {
            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("Spotlight found \(spotlightOnly.count) additional files\n", source: CurrentPage.applications.title)
            }
        }
        candidates.formUnion(supplemental)
        candidates.formUnion(spotlightOnly)
        let allowed = candidates.map(\.standardizedFileURL).filter {
            ownership.allows($0, verifiedContainers: containerCollection) &&
                ($0.path == ownership.target.path || $0.resolvingSymlinksInPath().standardizedFileURL.path == $0.path)
        }

        var result: [URL] = []
        for url in allowed.sorted(by: { $0.path < $1.path }) {
            if !result.contains(where: { url.path == $0.path || url.path.hasPrefix($0.path + "/") }) {
                result.append(url)
            }
        }
        return result
    }

    private func finalizeCollection() {
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = self.associatedPaths()
            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("Calculating file sizes for \(paths.count) items...\n", source: CurrentPage.applications.title)
            }
            self.handlePostProcessing(sortedCollection: paths)
        }
    }

    private func finalizeCollectionCLI() -> Set<URL> {
        let paths = associatedPaths()
        if paths.count == 1, let first = paths.first, first.path.contains(".Trash") {
            return []
        }
        return Set(paths)
    }

    // Post-processing: calculate file details, update state, and call completion
    private func handlePostProcessing(sortedCollection: [URL]) {
        // Fetch associated zombie files and add them to the collection
        var tempCollection = sortedCollection
        let associatedFiles = fetchAssociatedZombieFiles()
        for file in associatedFiles {
            if !tempCollection.contains(file) {
                tempCollection.append(file) // Now it's properly included
            }
        }

        var fileSize: [URL: Int64] = [:]
        var fileIcon: [URL: NSImage?] = [:]
        let chunks = createOptimalChunks(from: tempCollection)
        let queue = DispatchQueue(label: "size-calculation", qos: .userInitiated, attributes: .concurrent)
        let group = DispatchGroup()

        for chunk in chunks {
            group.enter()
            queue.async {
                var localFileSize: [URL: Int64] = [:]
                var localFileIcon: [URL: NSImage?] = [:]

                for path in chunk {
                    let size = spotlightSizeForURL(path)
                    localFileSize[path] = size
                    localFileIcon[path] = self.getSmartIcon(for: path)
                }

                // Merge results safely
                DispatchQueue.main.sync {
                    fileSize.merge(localFileSize) { $1 }
                    fileIcon.merge(localFileIcon) { $1 }
                }
                group.leave()
            }
        }
        group.wait()
        let arch = checkAppBundleArchitecture(at: self.appInfo.path.path)
        var updatedCollection = tempCollection
        if updatedCollection.count == 1, let firstURL = updatedCollection.first, firstURL.path.contains(".Trash") {
            updatedCollection.removeAll()
        }

        DispatchQueue.main.async {
            if let scanID = self.scanID, let state = self.appState {
                guard state.completeAppScan(scanID: scanID, appPath: self.appInfo.path) else {
                    return
                }
            }
            self.appInfo.fileSize = fileSize
            self.appInfo.fileIcon = fileIcon
            self.appInfo.arch = arch
            self.appState?.appInfo = self.appInfo
            if !self.undo {
                self.appState?.selectedItems = Set(updatedCollection)
            }
            self.appState?.progressStep = 0
            if self.scanID == nil {
                self.appState?.showProgress = false
            }

            let totalSize = fileSize.values.reduce(0, +)
            let sizeString = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
            GlobalConsoleManager.shared.appendOutput("✓ Found \(updatedCollection.count) items (\(sizeString))\n", source: CurrentPage.applications.title)

            self.completion?()
        }
    }

    // Public method for GUI
    func findPaths() {
        Task(priority: .background) {
            await GlobalConsoleManager.shared.appendOutput("Searching for files related to \(self.appInfo.appName)...\n", source: CurrentPage.applications.title)

            if self.appInfo.webApp {
                await GlobalConsoleManager.shared.appendOutput("Detected web app, scanning containers...\n", source: CurrentPage.applications.title)
                self.containerCollection = self.getAllContainers(bundleURL: self.appInfo.path)
                self.initialURLProcessing()
                self.finalizeCollection()
            } else {
                await GlobalConsoleManager.shared.appendOutput("Scanning \(self.locations.apps.paths.count) system locations...\n", source: CurrentPage.applications.title)
                self.containerCollection = self.getAllContainers(bundleURL: self.appInfo.path)
                self.initialURLProcessing()
                self.collectLocations()
                self.finalizeCollection()
            }
        }
    }

    // Public method for CLI
    func findPathsCLI() -> Set<URL> {
        if self.appInfo.webApp {
            self.containerCollection = self.getAllContainers(bundleURL: self.appInfo.path)
            self.initialURLProcessing()
            return finalizeCollectionCLI()
        } else {
            self.containerCollection = self.getAllContainers(bundleURL: self.appInfo.path)
            self.initialURLProcessing()
            self.collectLocationsCLI()
            return finalizeCollectionCLI()
        }
    }

    // Custom icon function that handles .app folders intelligently
    private func getSmartIcon(for path: URL) -> NSImage? {
        // For wrapped apps, check if this is the container path
        if self.appInfo.wrapped {
            // Get container path from inner app path
            let containerPath = self.appInfo.path
                .deletingLastPathComponent()  // Remove ActualApp.app
                .deletingLastPathComponent()  // Remove Wrapper -> get Container.app

            // If the current path matches the container, use the app's icon
            if path.absoluteString == containerPath.absoluteString {
                return self.appInfo.appIcon
            }
        }

        // Regular logic for all other files
        if path.pathExtension == "app" {
            let contentsPath = path.appendingPathComponent("Contents")
            var isDirectory: ObjCBool = false

            if FileManager.default.fileExists(atPath: contentsPath.path, isDirectory: &isDirectory) && isDirectory.boolValue {
                // It's a real app bundle, get the app icon
                return getIconForFileOrFolderNS(atPath: path)
            } else {
                // It's just a folder that ends with .app, get the folder icon
                return NSWorkspace.shared.icon(for: .folder)
            }
        } else {
            // For all other files/folders, use the standard function
            return getIconForFileOrFolderNS(atPath: path)
        }
    }
}

// Get size using Spotlight metadata, fallback to manual calculation if needed
private func spotlightSizeForURL(_ url: URL) -> Int64 {
    // Check if this is a directory (not a bundle like .app)
    var isDirectory: ObjCBool = false
    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)

    // For plain directories, Spotlight metadata is unreliable (reports wrong size)
    // Skip to manual calculation for directories (Containers, regular folders, etc.)
    if isDirectory.boolValue {
        return totalSizeOnDisk(for: url)
    }

    // For files and bundles (.app, .framework), use Spotlight metadata
    let metadataItem = NSMetadataItem(url: url)
    if let logical = metadataItem?.value(forAttribute: "kMDItemLogicalSize") as? Int64 {
        return logical
    }

    // Fallback to manual calculation if Spotlight has no data
    return totalSizeOnDisk(for: url)
}
