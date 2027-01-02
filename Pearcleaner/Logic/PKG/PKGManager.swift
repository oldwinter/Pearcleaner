//
//  PKGManager.swift
//  Pearcleaner
//
//  Wrapper for Apple's private PackageKit framework APIs
//

import Foundation
import AlinFoundation

/// Pure BOM path resolver and shared/system directory guard for PKG uninstall.
enum PKGPathSafety {
    static let protectedDirectories: Set<String> = Set([
        "/",
        "/applications",
        "/applications/utilities",
        "/library",
        "/library/application support",
        "/library/audio",
        "/library/audio/plug-ins",
        "/library/audio/plug-ins/components",
        "/library/audio/plug-ins/dal",
        "/library/audio/plug-ins/hal",
        "/library/audio/plug-ins/vst",
        "/library/audio/plug-ins/vst3",
        "/library/caches",
        "/library/components",
        "/library/extensions",
        "/library/fonts",
        "/library/frameworks",
        "/library/internet plug-ins",
        "/library/java",
        "/library/java/javavirtualmachines",
        "/library/launchagents",
        "/library/launchdaemons",
        "/library/logs",
        "/library/preferencepanes",
        "/library/preferences",
        "/library/printers",
        "/library/privilegedhelpertools",
        "/library/quicklook",
        "/library/receipts",
        "/library/screen savers",
        "/library/startupitems",
        "/system",
        "/system/applications",
        "/system/library",
        "/users",
        "/users/shared",
        "/root",
        "/usr",
        "/usr/bin",
        "/usr/lib",
        "/usr/libexec",
        "/usr/local",
        "/usr/local/bin",
        "/usr/local/lib",
        "/usr/local/share",
        "/usr/sbin",
        "/usr/share",
        "/var",
        "/var/db",
        "/var/db/receipts",
        "/var/log",
        "/private",
        "/private/etc",
        "/private/etc/paths.d",
        "/private/tmp",
        "/private/var",
        "/private/var/db",
        "/private/var/db/receipts",
        "/etc",
        "/etc/paths.d",
        "/tmp",
        "/opt",
        "/opt/homebrew",
        "/opt/homebrew/bin",
        "/opt/local",
        "/opt/local/bin",
        "/opt/local/lib"
    ])

    static func normalizedDirectory(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        let rooted = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        return URL(fileURLWithPath: rooted).standardizedFileURL.path
    }

    static func isProtectedDirectory(_ rawPath: String) -> Bool {
        let normalized = normalizedDirectory(rawPath).lowercased()
        if protectedDirectories.contains(normalized) {
            return true
        }
        if normalized.hasPrefix("/system/") {
            return true
        }
        return false
    }

    static func resolveAndFilterBOMPaths(entries: [String], installLocation: String) -> [String] {
        let baseDir = normalizedDirectory(installLocation)
        let basePrefix = baseDir == "/" ? "/" : baseDir + "/"
        var result: [String] = []
        var seen: Set<String> = []

        for rawEntry in entries {
            let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty, entry != ".", entry != "./", !entry.contains("\0") else {
                continue
            }

            // Reject traversal segments ("..") in BOM paths.
            let rawComponents = entry.split(separator: "/").map(String.init)
            guard !rawComponents.contains("..") else {
                continue
            }

            let combined: String
            if entry.hasPrefix("/") {
                // Only allow absolute BOM entries that stay within installLocation (when installLocation != "/").
                let standardizedAbs = URL(fileURLWithPath: entry).standardizedFileURL.path
                if baseDir != "/" && standardizedAbs != baseDir && !standardizedAbs.hasPrefix(basePrefix) {
                    continue
                }
                combined = standardizedAbs
            } else {
                let cleanedRelative = entry.hasPrefix("./") ? String(entry.dropFirst(2)) : entry
                guard !cleanedRelative.isEmpty else { continue }
                let joined = baseDir == "/" ? "/" + cleanedRelative : basePrefix + cleanedRelative
                combined = URL(fileURLWithPath: joined).standardizedFileURL.path
                if baseDir != "/" && combined != baseDir && !combined.hasPrefix(basePrefix) {
                    continue
                }
            }

            // Filter AppleDouble resource forks by basename prefix (not arbitrary substring anywhere in path).
            let basename = URL(fileURLWithPath: combined).lastPathComponent
            if basename.hasPrefix("._") {
                continue
            }

            if isProtectedDirectory(combined) {
                continue
            }

            let key = combined.lowercased()
            if seen.insert(key).inserted {
                result.append(combined)
            }
        }
        return result
    }

    static func filterReceiptPaths(_ paths: [String]) -> [String] {
        paths.compactMap { raw in
            guard raw.hasPrefix("/"), !raw.contains("\0") else { return nil }
            let standardized = URL(fileURLWithPath: raw).standardizedFileURL.path
            let lower = standardized.lowercased()
            let allowedPrefix = lower.hasPrefix("/var/db/receipts/") ||
                lower.hasPrefix("/private/var/db/receipts/") ||
                lower.hasPrefix("/library/receipts/")
            let ext = URL(fileURLWithPath: standardized).pathExtension.lowercased()
            guard allowedPrefix, ext == "bom" || ext == "plist" else { return nil }
            return standardized
        }
    }
}

@available(macOS 10.5, *)
class PKGManager {

    // MARK: - Package Enumeration

    /// Get all installed packages on a volume
    /// - Parameter volume: Volume path (default: "/")
    /// - Returns: Array of PKReceipt objects
    static func getAllPackages(volume: String = "/") -> [PKReceipt] {
        guard let receipts = PKReceipt.receiptsOnVolume(atPath: volume) as? [PKReceipt] else {
            return []
        }
        return receipts
    }

    // MARK: - Package Information

    /// Extract package information from a PKReceipt
    /// - Parameter receipt: PKReceipt object
    /// - Returns: Structured PackageInfo object
    static func getPackageInfo(from receipt: PKReceipt) -> PackageInfo? {
        guard let packageId = receipt.packageIdentifier() as? String else {
            return nil
        }

        let packageName = ""
        let packageFileName = (receipt._packageName() as? String) ?? ""
        let version = (receipt.packageVersion() as? String) ?? ""
        let installDate = formatInstallDate(receipt.installDate())
        let rawInstallLocation = (receipt.installPrefixPath() as? String) ?? "/"
        let installLocation = PKGPathSafety.normalizedDirectory(rawInstallLocation)
        let installProcessName = (receipt.installProcessName() as? String) ?? ""

        // Get package groups (e.g., com.apple.group.documentation)
        let packageGroups = (receipt.packageGroups() as? [String]) ?? []

        // Get additional info string if available
        let additionalInfo = (receipt.additionalInfo() as? String) ?? ""

        // Check if package is secure/signed
        let isSecure = receipt._isSecure()

        // Get all validated receipt storage paths
        let rawReceiptStoragePaths = (receipt.receiptStoragePaths() as? [String]) ?? []
        let receiptStoragePaths = PKGPathSafety.filterReceiptPaths(rawReceiptStoragePaths)

        // Get receipt path (main plist file) without allowing packageId path traversal
        let sanitizedId = packageId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
        let receiptPath = receiptStoragePaths.first(where: { $0.hasSuffix(".plist") })
            ?? "/var/db/receipts/\(sanitizedId).plist"

        // Get BOM info if available
        var totalSizeFromBOM: Int64 = 0
        var totalFilesInBOM: Int = 0

        if let bomInfo = getBOMInfo(for: receipt) {
            totalSizeFromBOM = bomInfo.totalSize
            totalFilesInBOM = bomInfo.fileCount
        }

        return PackageInfo(
            packageId: packageId,
            packageName: packageName,
            packageFileName: packageFileName,
            version: version,
            installDate: installDate,
            installProcessName: installProcessName,
            bomFiles: [],
            receiptPath: receiptPath,
            installLocation: installLocation,
            bomFilesLoaded: false,
            packageGroups: packageGroups,
            additionalInfo: additionalInfo,
            isSecure: isSecure,
            receiptStoragePaths: receiptStoragePaths,
            totalSizeFromBOM: totalSizeFromBOM,
            totalFilesInBOM: totalFilesInBOM
        )
    }

    // MARK: - BOM Operations

    /// Get BOM statistics (size and file count)
    /// - Parameter receipt: PKReceipt object
    /// - Returns: Tuple with total size and file count, or nil if BOM not available
    static func getBOMInfo(for receipt: PKReceipt) -> (totalSize: Int64, fileCount: Int)? {
        guard let bomPath = findBOMPath(for: receipt) else {
            return nil
        }

        guard let bom = PKBOM(bomPath: bomPath) else {
            return nil
        }

        let totalSize = Int64(bom.totalSize())
        let fileCount = Int(bom.fileCount())

        return (totalSize, fileCount)
    }

    /// Get all validated files from package BOM
    /// - Parameters:
    ///   - receipt: PKReceipt object
    ///   - installLocation: Install prefix path
    /// - Returns: Array of validated absolute file paths
    static func getPackageFiles(receipt: PKReceipt, installLocation: String) -> [String] {
        guard let enumerator = receipt._directoryEnumerator() as? NSEnumerator else {
            return []
        }

        var rawEntries: [String] = []
        while let path = enumerator.nextObject() as? String {
            rawEntries.append(path)
        }
        return PKGPathSafety.resolveAndFilterBOMPaths(entries: rawEntries, installLocation: installLocation)
    }

    /// Find BOM file path for a receipt
    /// - Parameter receipt: PKReceipt object
    /// - Returns: BOM file path or nil if not found
    private static func findBOMPath(for receipt: PKReceipt) -> String? {
        guard let receiptPaths = receipt.receiptStoragePaths() as? [String] else {
            return nil
        }

        // Find .bom file in receipt storage paths
        return PKGPathSafety.filterReceiptPaths(receiptPaths).first(where: { $0.hasSuffix(".bom") })
    }

    // MARK: - Package Removal

    /// Get all validated receipt file paths that need to be deleted to forget a package
    /// - Parameter receipt: PKReceipt object
    /// - Returns: Array of file paths to delete
    static func getReceiptFilePaths(for receipt: PKReceipt) -> [String] {
        let raw = (receipt.receiptStoragePaths() as? [String]) ?? []
        return PKGPathSafety.filterReceiptPaths(raw)
    }

    // MARK: - Helpers

    /// Format install date from PKReceipt
    /// - Parameter date: Date object from receipt
    /// - Returns: Formatted date string or Unix timestamp
    private static func formatInstallDate(_ date: Any?) -> String {
        if let date = date as? Date {
            return String(Int(date.timeIntervalSince1970))
        }
        return ""
    }

    /// Check if a package is secure/signed
    /// - Parameter receipt: PKReceipt object
    /// - Returns: True if package is secure
    static func isPackageSecure(receipt: PKReceipt) -> Bool {
        return receipt._isSecure()
    }

    /// Get package groups
    /// - Parameter receipt: PKReceipt object
    /// - Returns: Array of group identifiers
    static func getPackageGroups(receipt: PKReceipt) -> [String] {
        return (receipt.packageGroups() as? [String]) ?? []
    }
}
