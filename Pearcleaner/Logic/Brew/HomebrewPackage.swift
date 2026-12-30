//
//  HomebrewPackage.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/01/25.
//

// Modified in this fork: coordinate scans, pin changes, upgrades and uninstall confirmations by installation.
// Modified by oldwinter to distinguish typed cask pins from legacy formula pins.
// Modified by oldwinter to limit private details in Homebrew error messages.
// Modified by oldwinter to signal pin changes and preserve package names in diagnostics.
// Modified by oldwinter to claim app updates alongside the Brew page's operations.
// Modified by oldwinter to identify occupied casks and report unsafe restoration.

import Foundation

extension Notification.Name {
    static let homebrewPinsChanged = Notification.Name("HomebrewPinsChanged")
}

struct HomebrewInstallationChanged: LocalizedError {
    let id: HomebrewPackageID
    var errorDescription: String? {
        "\(id.fullName) — " + String(localized: "The installation changed or could not be verified. Refresh before retrying.")
    }
}

// A stale uninstall request must never prompt a retry, but the original
// installation's lost pin still needs to reach the caller.
struct HomebrewUninstallPinError: LocalizedError {
    let id: HomebrewPackageID
    let removalError: Error
    let pinError: Error

    var errorDescription: String? {
        let pin = String(localized: "Pin version")
        return "\(pin) — \(id.fullName)\n\(homebrewErrorDetail(pinError))\n\(homebrewErrorDetail(removalError))"
    }
}

/// Keep the native diagnostic, without copying home paths, download URLs or credentials into alerts.
func homebrewErrorDetail(_ error: Error) -> String {
    let message = error.localizedDescription
        // A package argument and Homebrew's "Invalid cask token:" are not credential fields.
        .replacingOccurrences(of: #"(?im)\b(?<! --cask )(?<! --formula )(?<!Invalid cask )(?:authorization|bearer|[\w-]*(?:token|password|secret|api[_-]?key))\s*[:= ]\s*.*$"#,
                              with: "…", options: .regularExpression)
        .replacingOccurrences(of: #"(?i)\b[a-z][a-z0-9+.-]*://\S+|[\w.+-]+@[\w.-]+\.\w+|(?<![\w.-])/[^\r\n]*"#,
                              with: "…", options: .regularExpression)
    return message.count <= 512 ? message : String(message.prefix(512)) + "…"
}

/// Core packages can be written with or without the default tap. Other taps
/// must stay qualified, even when they share a token with a core package.
struct HomebrewPackageID: Hashable {
    let name: String
    let isCask: Bool
    let tap: String?

    init(name: String, isCask: Bool, tap: String? = nil) {
        let parts = name.contains("/") ? name.split(separator: "/") : []
        self.name = parts.count == 3 ? String(parts[2]) : name
        self.isCask = isCask
        let source = parts.count == 3 ? parts.prefix(2).joined(separator: "/") : tap
        let defaultTap = isCask ? "homebrew/cask" : "homebrew/core"
        self.tap = source == defaultTap || source == "" ? nil : source
    }

    /// App bundles usually record just a cask token. Respect an explicit tap
    /// when present, otherwise use the source from the installation receipt.
    func matchesCask(_ token: String?) -> Bool {
        guard isCask, let token else { return false }
        if token == name { return true }
        return token.contains("/") && HomebrewPackageID(name: token, isCask: true) == self
    }

    var fullName: String { tap.map { "\($0)/\(name)" } ?? name }
    var kindFlag: String { isCask ? "--cask" : "--formula" }
    var upgradeArguments: [String] { ["upgrade", kindFlag, fullName] }
    var isProtectedCask: Bool { isCask && name.lowercased() == "pearcleaner" }
}

/// Homebrew 5.1.12 introduced both pin switches (Homebrew/brew#22276).
/// Use the version already loaded by HomebrewView, never probe per package.
enum HomebrewPinSupport {
    case unknown, formulaOnly, typed

    init(_ version: String) {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.map(String.init).joined(separator: ".") == version,
              numbers.allSatisfy({ $0 >= 0 }) else {
            self = .unknown
            return
        }
        self = numbers.lexicographicallyPrecedes([5, 1, 12]) ? .formulaOnly : .typed
    }

    func allows(_ id: HomebrewPackageID) -> Bool {
        !id.isProtectedCask && (self == .typed || (self == .formulaOnly && !id.isCask))
    }

    func arguments(_ pinned: Bool, for id: HomebrewPackageID) -> [String]? {
        guard allows(id) else { return nil }
        let action = pinned ? "pin" : "unpin"
        return self == .typed ? [action, id.kindFlag, id.fullName] : [action, id.fullName]
    }
}

/// Receipt fields shared by Cellar formulae and Caskroom casks.
struct HomebrewReceipt {
    let tap: String?
    let path: String?
    let installedOnRequest: Bool

    init(data: Data) throws {
        let receipt = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let source = receipt?["source"] as? [String: Any]
        tap = source?["tap"] as? String ?? receipt?["tap"] as? String
        path = source?["path"] as? String
        installedOnRequest = receipt?["installed_on_request"] as? Bool ?? false
    }
}

// MARK: - Legacy Model (for search/list views)

struct HomebrewSearchResult: Identifiable, Hashable {
    var id: HomebrewPackageID { HomebrewPackageID(name: name, isCask: isCask, tap: tap) }
    let name: String
    let isCask: Bool
    let displayName: String?  // Human-readable app name (e.g., "FreeMacSoft AppCleaner" instead of "appcleaner")
    let description: String?
    let homepage: String?
    let license: String?
    let version: String?
    let dependencies: [String]?
    let caveats: String?

    // Common fields (from JWS)
    let tap: String?
    let fullName: String?
    let isDeprecated: Bool
    let deprecationReason: String?
    let deprecationDate: String?
    let isDisabled: Bool
    let disableDate: String?
    let disableReason: String?
    let conflictsWith: [String]?
    let conflictsWithReasons: [String]?

    // Formula-specific fields (from JWS)
    let isBottled: Bool?
    let isKegOnly: Bool?
    let kegOnlyReason: String?
    let buildDependencies: [String]?
    let optionalDependencies: [String]?
    let recommendedDependencies: [String]?
    let usesFromMacos: [String]?
    let aliases: [String]?
    let versionedFormulae: [String]?
    let requirements: String?

    // Cask-specific fields (from JWS)
    let caskName: [String]?
    let autoUpdates: Bool?
    let artifacts: [String]?
    let url: String?
    let appcast: String?
}

// MARK: - Type-Safe Package Details Models

/// Enum wrapper for type-safe package details
enum PackageDetailsType {
    case formula(FormulaDetails)
    case cask(CaskDetails)

    var name: String {
        switch self {
        case .formula(let details): return details.name
        case .cask(let details): return details.name
        }
    }

    var isCask: Bool {
        switch self {
        case .formula: return false
        case .cask: return true
        }
    }
}

/// Base protocol with fields common to both formulae and casks
protocol HomebrewPackageDetails {
    var name: String { get }
    var description: String? { get }
    var homepage: String? { get }
    var license: String? { get }
    var version: String? { get }
    var dependencies: [String]? { get }
    var caveats: String? { get }
    var tap: String? { get }
    var fullName: String? { get }
    var isDeprecated: Bool { get }
    var deprecationReason: String? { get }
    var deprecationDate: String? { get }
    var isDisabled: Bool { get }
    var disableDate: String? { get }
    var disableReason: String? { get }
    var conflictsWith: [String]? { get }
    var conflictsWithReasons: [String]? { get }
}

/// Formula-specific package details
struct FormulaDetails: HomebrewPackageDetails {
    // Common fields
    let name: String
    let description: String?
    let homepage: String?
    let license: String?
    let version: String?
    let dependencies: [String]?
    let caveats: String?
    let tap: String?
    let fullName: String?
    let isDeprecated: Bool
    let deprecationReason: String?
    let deprecationDate: String?
    let isDisabled: Bool
    let disableDate: String?
    let disableReason: String?
    let conflictsWith: [String]?
    let conflictsWithReasons: [String]?

    // Formula-specific fields
    let isBottled: Bool?
    let isKegOnly: Bool?
    let kegOnlyReason: String?
    let buildDependencies: [String]?
    let optionalDependencies: [String]?
    let recommendedDependencies: [String]?
    let usesFromMacos: [String]?
    let aliases: [String]?
    let versionedFormulae: [String]?
    let requirements: String?
    let service: ServiceInfo?

    // Replacement suggestions
    let deprecationReplacementFormula: String?
    let deprecationReplacementCask: String?
    let disableReplacementFormula: String?
    let disableReplacementCask: String?
}

/// Cask-specific package details
struct CaskDetails: HomebrewPackageDetails {
    // Common fields
    let name: String
    let description: String?
    let homepage: String?
    let license: String?
    let version: String?
    let dependencies: [String]?
    let caveats: String?
    let tap: String?
    let fullName: String?
    let isDeprecated: Bool
    let deprecationReason: String?
    let deprecationDate: String?
    let isDisabled: Bool
    let disableDate: String?
    let disableReason: String?
    let conflictsWith: [String]?
    let conflictsWithReasons: [String]?

    // Cask-specific fields
    let caskName: [String]?
    let autoUpdates: Bool?
    let artifacts: [String]?
    let url: String?
    let appcast: String?
    let minimumMacOSVersion: String?
    let architectureRequirement: ArchRequirement?
    let bundleVersion: String?         // CFBundleVersion from API (e.g., "7390.122" or "446000104")
    let bundleShortVersion: String?    // CFBundleShortVersionString from API

    // Replacement suggestions
    let deprecationReplacementFormula: String?
    let deprecationReplacementCask: String?
    let disableReplacementFormula: String?
    let disableReplacementCask: String?
}

/// Service/daemon information for formulae
struct ServiceInfo {
    let run: [String]?  // Command array
    let runType: String?  // immediate, interval, cron, etc.
    let workingDir: String?
    let keepAlive: Bool?
}

/// Architecture requirement for casks
enum ArchRequirement: String {
    case intel = "x86_64"
    case arm = "arm64"
    case universal = "universal"

    var displayName: String {
        switch self {
        case .intel: return "Intel only"
        case .arm: return "Apple Silicon only"
        case .universal: return "Universal (Intel & Apple Silicon)"
        }
    }
}

struct HomebrewAnalytics {
    let install30d: Int?
    let install90d: Int?
    let install365d: Int?
}

extension String {
    /// Strip all Homebrew revision suffixes and metadata from version string
    /// Used for both directory scan and API comparison to ensure consistent version matching
    /// Handles all common patterns: underscores, hyphens, commas, plus signs
    ///
    /// Keeps only alphanumeric characters and periods - strips from first suffix marker onward
    /// Then trims trailing non-alphanumeric characters (periods, etc.)
    ///
    /// Valid characters: digits (0-9), letters (a-z, A-Z), periods (.)
    /// Suffix markers: anything else (comma, plus, underscore, hyphen, etc.)
    ///
    /// Examples:
    ///   - "0.14.1,fc796f5b" → "0.14.1"
    ///   - "4.1.0+8404-main" → "4.1.0"
    ///   - "2.14.1_1" → "2.14.1"
    ///   - "8.27.2-4" → "8.27.2"
    ///   - "141.0.7390.122-1.1" → "141.0.7390.122"
    ///   - "1.0b5" → "1.0b5" (letters preserved)
    ///   - "1.2.3a" → "1.2.3a" (pre-release preserved)
    ///   - "v1.2.3" → "v1.2.3" (prefix preserved)
    ///   - "1.2." → "1.2" (trailing period removed)
    func stripBrewRevisionSuffix() -> String {
        var result = self

        // Find first character that's not alphanumeric or period (suffix marker)
        if let firstSuffixIndex = result.firstIndex(where: { !$0.isLetter && !$0.isNumber && $0 != "." }) {
            result = String(result[..<firstSuffixIndex])
        }

        // Trim any trailing periods or other non-alphanumeric characters
        while let last = result.last, !last.isLetter && !last.isNumber {
            result.removeLast()
        }

        return result
    }
}

struct HomebrewOutdatedPackage {
    let id: HomebrewPackageID
    let installedVersion: String
    let availableVersion: String

    var displayVersions: OutdatedVersionInfo {
        OutdatedVersionInfo(
            installed: id.isCask ? installedVersion.stripBrewRevisionSuffix() : installedVersion,
            available: id.isCask ? availableVersion.stripBrewRevisionSuffix() : availableVersion
        )
    }

    static func versionsByID(_ packages: [Self]) -> [HomebrewPackageID: OutdatedVersionInfo] {
        // Repeated observations of one installation replace only that exact key.
        packages.reduce(into: [:]) { $0[$1.id] = $1.displayVersions }
    }
}

struct OutdatedVersionInfo: Equatable, Hashable {
    let installed: String
    let available: String
}

/// Scans can finish in a different order from their requests. A full scan
/// covers every installation except those with a more recent targeted scan.
struct HomebrewRefreshState {
    private enum Phase { case scanning, checking }
    private var active: [Int: Phase] = [:]
    private var sequence = 0
    private var lastFull = 0
    private var lastTargeted: [HomebrewPackageID: Int] = [:]
    private var pinWrites: [HomebrewPackageID: (through: Int, pinned: Bool)] = [:]

    var isLoadingPackages: Bool { !active.isEmpty }
    var isLoadingOutdated: Bool { active.values.contains(.checking) }

    mutating func beginScan() -> Int {
        sequence += 1
        active[sequence] = .scanning
        return sequence
    }

    /// Only a successful scan supersedes older results. Keep newer overrides
    /// even when an earlier full scan is still reading the installation folders.
    mutating func beginCheck(_ scan: Int, targets: Set<HomebrewPackageID>?) {
        active[scan] = .checking
        guard scan > lastFull else { return }
        if let targets {
            for id in targets where scan > (lastTargeted[id] ?? 0) {
                lastTargeted[id] = scan
            }
        } else {
            lastFull = scan
            lastTargeted = lastTargeted.filter { $0.value > scan }
        }
    }

    mutating func invalidate(_ id: HomebrewPackageID) {
        sequence += 1
        lastTargeted[id] = sequence
    }

    // A pin command supersedes only the pin bit of snapshots already being read.
    // A scan started after the command must accept external changes again.
    mutating func recordPin(_ pinned: Bool, for id: HomebrewPackageID) {
        if active.values.contains(.scanning) {
            pinWrites[id] = (sequence, pinned)
        }
    }

    func applyingPin(to package: InstalledPackage, scan: Int) -> InstalledPackage {
        guard let write = pinWrites[package.id], scan <= write.through else { return package }
        var updated = package
        updated.isPinned = write.pinned
        return updated
    }

    mutating func finish(_ scan: Int) {
        active[scan] = nil
        if !active.values.contains(.scanning) { pinWrites.removeAll() }
    }

    func owns(_ id: HomebrewPackageID, scan: Int) -> Bool {
        (lastTargeted[id] ?? lastFull) == scan
    }

    func merging(
        _ outdated: [HomebrewOutdatedPackage], from scan: Int,
        into existing: [HomebrewPackageID: OutdatedVersionInfo]
    ) -> [HomebrewPackageID: OutdatedVersionInfo] {
        // An absent record clears the status only within this scan's scope.
        var versions = existing.filter { !owns($0.key, scan: scan) }
        for (id, info) in HomebrewOutdatedPackage.versionsByID(outdated) where owns(id, scan: scan) {
            versions[id] = info
        }
        return versions
    }
}

/// Keep the rack and every version in the selection. An upgrade can replace
/// versions, but an unrelated reinstall must never inherit the command.
struct HomebrewInstallation: Equatable {
    let id: HomebrewPackageID
    let root: UInt64
    let versions: [String: UInt64]
}

/// A confirmation applies to one attempt on the installation the user saw.
struct HomebrewUninstallRequest {
    let id: HomebrewPackageID
    let version: String?
    let installation: HomebrewInstallation?
    fileprivate let token = UUID()
}

extension URL {
    // Standardize dot segments lexically. Foundation's standardizedFileURL
    // can switch back to /private after the last component disappears.
    var brewBundleURL: URL {
        var path = absoluteURL.standardized.path
        if path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/") {
            path.removeFirst("/private".count)
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

struct HomebrewUpgradeState {
    // A driver can start before an external adoption supplies a cask token.
    // Use a separate lease per launch, including retries of the same row.
    var appPaths: [UUID: Set<URL>] = [:]
    private(set) var linkedTokens: Set<String> = []
    var linkedCasks: [URL: HomebrewPackageID] = [:] {
        didSet { linkedTokens = Set(linkedCasks.values.flatMap { [$0.name, $0.fullName] }) }
    }

    private func hasAppClaim(_ id: HomebrewPackageID) -> Bool {
        id.isCask && appPaths.values.contains { paths in paths.contains { linkedCasks[$0] == id } }
    }

    func claims(_ paths: Set<URL>, except lease: UUID? = nil) -> Bool {
        appPaths.contains { $0.key != lease && !$0.value.isDisjoint(with: paths) }
    }

    private(set) var inProgress = Set<HomebrewPackageID>()
    private enum Command { case running, uninstalling, removed }
    private var commands: [HomebrewPackageID: Command] = [:]
    private var confirmations: [HomebrewPackageID: UUID] = [:]

    func isBusy(_ id: HomebrewPackageID) -> Bool {
        inProgress.contains(id) || commands[id] != nil || hasAppClaim(id)
    }

    var busyCasks: Set<HomebrewPackageID> { inProgress.union(commands.keys).filter(\.isCask) }

    func isBusy(cask token: String?) -> Bool {
        guard let token else { return false }
        return inProgress.contains { $0.matchesCask(token) } || commands.keys.contains { $0.matchesCask(token) }
    }

    func isUninstalling(_ id: HomebrewPackageID) -> Bool {
        commands[id] == .uninstalling
    }

    func wasRemoved(_ id: HomebrewPackageID) -> Bool {
        commands[id] == .removed
    }

    // The app updater has its own list of outdated items. Claim all its targets
    // before suspending, including those still waiting in the source queue.
    mutating func beginAppUpdates(_ ids: Set<HomebrewPackageID>) -> Bool {
        guard ids.allSatisfy({ !isBusy($0) }) else { return false }
        for id in ids {
            confirmations[id] = nil
            commands[id] = .running
            inProgress.insert(id)
        }
        return true
    }

    mutating func endAppUpdates(_ ids: Set<HomebrewPackageID>) {
        for id in ids {
            endCommand(id)
            finish(id)
        }
    }

    // Waiting for either dialog never holds a lock. A later action, removal or
    // replacement invalidates the old confirmation, even for a reused ID.
    mutating func prepareUninstall(_ package: InstalledPackage) -> HomebrewUninstallRequest? {
        guard !isBusy(package.id) else { return nil }
        let request = HomebrewUninstallRequest(id: package.id, version: package.version, installation: package.installation)
        confirmations[package.id] = request.token
        return request
    }

    mutating func beginUninstall(_ request: HomebrewUninstallRequest) -> Bool {
        guard confirmations[request.id] == request.token,
              startCommand(request.id, upgrading: false) else { return false }
        commands[request.id] = .uninstalling
        return true
    }

    mutating func cancelUninstall(_ request: HomebrewUninstallRequest) {
        if confirmations[request.id] == request.token { confirmations[request.id] = nil }
    }

    // The list reserves upgrades (including queued batch members) synchronously.
    // Only the upgrade itself may start a command under that reservation.
    mutating func startCommand(_ id: HomebrewPackageID, upgrading: Bool) -> Bool {
        guard commands[id] == nil, !hasAppClaim(id), upgrading || !inProgress.contains(id) else { return false }
        confirmations[id] = nil
        commands[id] = .running
        return true
    }

    mutating func endCommand(_ id: HomebrewPackageID) {
        commands[id] = nil
    }

    mutating func removed(_ id: HomebrewPackageID) {
        confirmations[id] = nil
        if commands[id] != nil || inProgress.contains(id) { commands[id] = .removed }
    }

    func checkInstallation(_ id: HomebrewPackageID) throws {
        guard commands[id] == .running else { throw CancellationError() }
    }

    /// Claim the entire selection in order before the first upgrade can suspend.
    /// A stale row or an overlapping batch cannot claim an installation twice.
    mutating func begin(
        _ selection: [HomebrewPackageID],
        outdated: [HomebrewPackageID: OutdatedVersionInfo]
    ) -> [HomebrewPackageID] {
        selection.filter { id in
            guard outdated[id] != nil, !isBusy(id), inProgress.insert(id).inserted else { return false }
            confirmations[id] = nil
            return true
        }
    }

    mutating func finish(_ id: HomebrewPackageID) {
        inProgress.remove(id)
        if commands[id] == .removed { commands[id] = nil }
    }
}

struct InstalledPackage: Identifiable, Equatable, Hashable {
    var id: HomebrewPackageID { HomebrewPackageID(name: name, isCask: isCask, tap: tap) }
    let name: String
    let displayName: String?  // Human-readable app name from Ruby file (e.g., "Battery Toolkit" for casks, nil for formulae)
    let description: String?
    let version: String?
    let isCask: Bool
    var isPinned: Bool
    let tap: String?        // e.g., "homebrew/core", "mhaeuser/mhaeuser"
    let tapRbPath: String?  // Cached path to tap's .rb file for version checking
    let installedOnRequest: Bool  // True if user explicitly installed (not as dependency) - formulae only, always true for casks
    var size: String?       // Human-readable size (e.g., "15 MB") - calculated lazily
    var sizeBytes: Int64?   // Size in bytes for sorting - calculated lazily
    var installation: HomebrewInstallation?
    var bundlePaths: Set<URL> = []
    // Keep Core's version and build comparison on the same copy selected by the updater.
    var matchedBundle: (appVersion: String, appBuildNumber: String?)?

    static func == (lhs: InstalledPackage, rhs: InstalledPackage) -> Bool {
        return lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct HomebrewPackageInfo: Identifiable, Equatable, Hashable {
    let id = UUID()
    let name: String
    let isCask: Bool
    let installedOn: Date?
    let versions: [String]
    let sizeInBytes: Int64?
    let isPinned: Bool
    let isOutdated: Bool
    let description: String?
    let homepage: String?
    let tap: String?
    let installedPath: String?  // Cellar path for formulae, Caskroom path for casks
    let fileCount: Int?  // Number of files in installation

    var displayVersion: String {
        return versions.joined(separator: ", ")
    }

    func formattedInstallDate(date: Date) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "d MMM y (E), HH:mm"
        return dateFormatter.string(from: date)
    }

    func formattedSize(size: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowsNonnumericFormatting = false
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    static func == (lhs: HomebrewPackageInfo, rhs: HomebrewPackageInfo) -> Bool {
        return lhs.name == rhs.name && lhs.isCask == rhs.isCask
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(isCask)
    }

    // Full initializer (for backward compatibility with old loadInstalledPackages)
    init(
        name: String,
        isCask: Bool,
        installedOn: Date?,
        versions: [String],
        sizeInBytes: Int64?,
        isPinned: Bool,
        isOutdated: Bool,
        description: String?,
        homepage: String?,
        tap: String?,
        installedPath: String?,
        fileCount: Int?
    ) {
        self.name = name
        self.isCask = isCask
        self.installedOn = installedOn
        self.versions = versions
        self.sizeInBytes = sizeInBytes
        self.isPinned = isPinned
        self.isOutdated = isOutdated
        self.description = description
        self.homepage = homepage
        self.tap = tap
        self.installedPath = installedPath
        self.fileCount = fileCount
    }

}
