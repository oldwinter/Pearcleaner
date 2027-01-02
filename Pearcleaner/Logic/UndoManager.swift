//
//  UndoManager.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 2/24/25.
//

import Foundation
import SwiftUI
import AlinFoundation
import Darwin

/// Centralized, pure deletion and restore safety checks shared by GUI, CLI, and unit tests.
enum DeletionSafety {
    static func shellQuote(_ value: String) -> String {
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func sanitizeBundleFolderName(_ rawName: String) -> String {
        var cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(of: "\0", with: "")
        cleaned = cleaned.replacingOccurrences(of: "/", with: "-")
        cleaned = cleaned.replacingOccurrences(of: ":", with: "-")
        cleaned = cleaned.replacingOccurrences(of: "\\", with: "-")
        while cleaned.contains("..") {
            cleaned = cleaned.replacingOccurrences(of: "..", with: ".")
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.controlCharacters))
        if cleaned.isEmpty {
            return "Mixed Files"
        }
        if cleaned.count > 120 {
            cleaned = String(cleaned.prefix(120))
        }
        return cleaned
    }

    static func isSymbolicLink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func entryExists(atPath path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func stripFirmlinkPrefix(_ path: String) -> String {
        let prefix = "/System/Volumes/Data"
        if path.lowercased() == prefix.lowercased() {
            return "/"
        }
        if path.lowercased().hasPrefix((prefix + "/").lowercased()) {
            let stripped = String(path.dropFirst(prefix.count))
            return stripped.isEmpty ? "/" : stripped
        }
        return path
    }

    /// Canonicalizes a path without dereferencing a final-component symlink.
    static func canonicalPathPreservingFinalSymlink(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/"), !rawPath.contains("\0") else {
            return nil
        }

        // Resolve parent directory symlinks when walking non-root paths so
        // `/tmp/link/../Applications` and `/tmp/rootlink/Applications` resolve
        // to the exact parent the kernel will operate on.
        let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        if standardized == "/" {
            return "/"
        }

        let rawURL = URL(fileURLWithPath: rawPath)
        let components = rawURL.pathComponents
        if components.contains("..") {
            // Evaluate parent via filesystem resolution so symlink + ".." cannot evade lexical standardization.
            let parentURL = rawURL.deletingLastPathComponent()
            let lastComponent = rawURL.lastPathComponent
            if lastComponent == ".." || lastComponent == "." {
                let resolved = rawURL.resolvingSymlinksInPath().standardizedFileURL.path
                return stripFirmlinkPrefix(resolved)
            }
            let resolvedParent = parentURL.resolvingSymlinksInPath().standardizedFileURL.path
            let joined = URL(fileURLWithPath: resolvedParent).appendingPathComponent(lastComponent).standardizedFileURL.path
            return stripFirmlinkPrefix(joined)
        }

        let parentURL = URL(fileURLWithPath: standardized).deletingLastPathComponent()
        let lastComponent = URL(fileURLWithPath: standardized).lastPathComponent
        let resolvedParent = parentURL.resolvingSymlinksInPath().standardizedFileURL.path
        let combined = URL(fileURLWithPath: resolvedParent).appendingPathComponent(lastComponent).standardizedFileURL.path
        return stripFirmlinkPrefix(combined)
    }

    private static func normalizedComparisonForms(for path: String) -> [String] {
        var forms: Set<String> = []
        let expanded = (path as NSString).expandingTildeInPath
        guard !expanded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, expanded.hasPrefix("/") else {
            return []
        }
        let standardized = stripFirmlinkPrefix(URL(fileURLWithPath: expanded).standardizedFileURL.path)
        forms.insert(standardized.lowercased())
        if let canonical = canonicalPathPreservingFinalSymlink(expanded) {
            forms.insert(canonical.lowercased())
        }
        if !isSymbolicLink(atPath: expanded) {
            let resolved = stripFirmlinkPrefix(URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path)
            forms.insert(resolved.lowercased())
        }
        return Array(forms)
    }

    static func criticalBlockedPaths(homeDirectory: String, userAppPaths: [String], selfBundlePath: String? = nil) -> Set<String> {
        let normalizedHome = stripFirmlinkPrefix(URL(fileURLWithPath: homeDirectory).standardizedFileURL.path)
        let resolvedHome = stripFirmlinkPrefix(URL(fileURLWithPath: homeDirectory).resolvingSymlinksInPath().standardizedFileURL.path)

        var rawBlocked: [String] = [
            "/",
            "/Applications",
            "/Applications/Utilities",
            "/Applications/Safari.app",
            "/Library",
            "/Library/Application Support",
            "/Library/Audio",
            "/Library/Audio/Plug-Ins",
            "/Library/Caches",
            "/Library/Components",
            "/Library/Extensions",
            "/Library/Fonts",
            "/Library/Frameworks",
            "/Library/Internet Plug-Ins",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/Logs",
            "/Library/PreferencePanes",
            "/Library/Preferences",
            "/Library/PrivilegedHelperTools",
            "/Library/QuickLook",
            "/Library/Receipts",
            "/Library/StartupItems",
            "/System",
            "/System/Applications",
            "/System/Applications/Safari.app",
            "/System/Library",
            "/System/Volumes",
            "/System/Volumes/Data",
            "/Users",
            "/Users/Shared",
            "/Users/Shared/Library",
            "/Users/Shared/Library/Application Support",
            "/Volumes",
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
            "/bin",
            "/sbin",
            "/etc",
            "/tmp",
            "/var",
            "/var/db",
            "/var/db/receipts",
            "/var/log",
            "/private",
            "/private/etc",
            "/private/tmp",
            "/private/var",
            "/private/var/db",
            "/private/var/db/receipts",
            "/opt",
            "/opt/homebrew",
            "/opt/homebrew/bin",
            "/opt/local"
        ]

        for homeRoot in Set([normalizedHome, resolvedHome]) where !homeRoot.isEmpty && homeRoot != "/" {
            rawBlocked.append(contentsOf: [
                homeRoot,
                "\(homeRoot)/.Trash",
                "\(homeRoot)/.config",
                "\(homeRoot)/.ssh",
                "\(homeRoot)/Applications",
                "\(homeRoot)/Desktop",
                "\(homeRoot)/Documents",
                "\(homeRoot)/Downloads",
                "\(homeRoot)/Movies",
                "\(homeRoot)/Music",
                "\(homeRoot)/Pictures",
                "\(homeRoot)/Library",
                "\(homeRoot)/Library/Application Scripts",
                "\(homeRoot)/Library/Application Support",
                "\(homeRoot)/Library/Caches",
                "\(homeRoot)/Library/Containers",
                "\(homeRoot)/Library/Group Containers",
                "\(homeRoot)/Library/HTTPStorages",
                "\(homeRoot)/Library/Keychains",
                "\(homeRoot)/Library/LaunchAgents",
                "\(homeRoot)/Library/Logs",
                "\(homeRoot)/Library/Mail",
                "\(homeRoot)/Library/Preferences",
                "\(homeRoot)/Library/Preferences/ByHost",
                "\(homeRoot)/Library/Safari",
                "\(homeRoot)/Library/Saved Application State",
                "\(homeRoot)/Library/WebKit"
            ])
        }

        if let selfBundlePath, !selfBundlePath.isEmpty {
            rawBlocked.append(selfBundlePath)
        }

        rawBlocked.append(contentsOf: userAppPaths)

        var blocked = Set<String>()
        for path in rawBlocked {
            for form in normalizedComparisonForms(for: path) {
                blocked.insert(form)
            }
        }
        return blocked
    }

    static func validateDeletionPath(
        _ rawPath: String,
        homeDirectory: String = NSHomeDirectory(),
        userAppPaths: [String] = [],
        selfBundlePath: String? = nil
    ) -> Bool {
        guard let canonical = canonicalPathPreservingFinalSymlink(rawPath) else {
            return false
        }

        let blocked = criticalBlockedPaths(
            homeDirectory: homeDirectory,
            userAppPaths: userAppPaths,
            selfBundlePath: selfBundlePath
        )

        var candidateForms = Set<String>()
        candidateForms.insert(canonical.lowercased())
        candidateForms.insert(stripFirmlinkPrefix(URL(fileURLWithPath: rawPath).standardizedFileURL.path).lowercased())
        if !isSymbolicLink(atPath: rawPath) {
            let resolved = stripFirmlinkPrefix(URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL.path)
            candidateForms.insert(resolved.lowercased())
        }

        for form in candidateForms {
            if blocked.contains(form) {
                return false
            }
            // Never delete anything inside /System (SIP-protected OS volume, excluding firmlinked /System/Volumes/Data which is already stripped above).
            if form.hasPrefix("/system/") {
                return false
            }
        }

        return true
    }

    static func allocateUniqueNames(for urls: [URL], existingNames: Set<String> = []) -> [(url: URL, finalName: String)] {
        var usedLowercased = Set(existingNames.map { $0.lowercased() })
        var allocations: [(url: URL, finalName: String)] = []

        for url in urls {
            let baseName = url.lastPathComponent
            var candidate = baseName
            var suffix = 1
            while usedLowercased.contains(candidate.lowercased()) {
                candidate = "\(baseName)-\(suffix)"
                suffix += 1
            }
            usedLowercased.insert(candidate.lowercased())
            allocations.append((url: url, finalName: candidate))
        }
        return allocations
    }

    static func isPathStrictlyInside(_ path: String, directory: String) -> Bool {
        guard let canonicalPath = canonicalPathPreservingFinalSymlink(path),
              let canonicalDir = canonicalPathPreservingFinalSymlink(directory) else {
            return false
        }
        let dirPrefix = canonicalDir == "/" ? "/" : canonicalDir + "/"
        return canonicalPath.lowercased().hasPrefix(dirPrefix.lowercased()) && canonicalPath.lowercased() != canonicalDir.lowercased()
    }

    static func isDirectChild(_ path: String, of directory: String) -> Bool {
        guard isPathStrictlyInside(path, directory: directory),
              let canonicalPath = canonicalPathPreservingFinalSymlink(path),
              let canonicalDir = canonicalPathPreservingFinalSymlink(directory) else {
            return false
        }
        let parent = URL(fileURLWithPath: canonicalPath).deletingLastPathComponent().standardizedFileURL.path
        return parent.lowercased() == canonicalDir.lowercased()
    }

    static func validateRestorePairs(
        _ filePairs: [(trashURL: URL, originalURL: URL)],
        trashDirectory: String,
        homeDirectory: String = NSHomeDirectory(),
        userAppPaths: [String] = [],
        checkDestinationAbsence: Bool = true
    ) -> [(trashURL: URL, originalURL: URL)]? {
        guard !filePairs.isEmpty else { return nil }
        var validated: [(trashURL: URL, originalURL: URL)] = []

        for pair in filePairs {
            guard isPathStrictlyInside(pair.trashURL.path, directory: trashDirectory),
                  let canonicalTrash = canonicalPathPreservingFinalSymlink(pair.trashURL.path),
                  let canonicalOriginal = canonicalPathPreservingFinalSymlink(pair.originalURL.path),
                  validateDeletionPath(canonicalOriginal, homeDirectory: homeDirectory, userAppPaths: userAppPaths) else {
                return nil
            }
            // Refuse to overwrite an existing file, directory, or symlink at the restore destination.
            if checkDestinationAbsence && entryExists(atPath: canonicalOriginal) {
                return nil
            }
            validated.append((
                trashURL: URL(fileURLWithPath: canonicalTrash),
                originalURL: URL(fileURLWithPath: canonicalOriginal)
            ))
        }
        return validated
    }

    static func buildDeleteCommand(bundleFolderPath: String, pairs: [(trashURL: URL, originalURL: URL)]) -> String {
        var commands = ["/bin/mkdir -p -- \(shellQuote(bundleFolderPath))"]
        for pair in pairs {
            commands.append("/bin/mv -n -- \(shellQuote(pair.originalURL.path)) \(shellQuote(pair.trashURL.path))")
        }
        return commands.joined(separator: " && ")
    }

    static func buildRestoreCommand(pairs: [(trashURL: URL, originalURL: URL)], bundleFolderToRemove: String?) -> String {
        var commands: [String] = []
        for pair in pairs {
            let parentDir = pair.originalURL.deletingLastPathComponent().path
            commands.append("/bin/mkdir -p -- \(shellQuote(parentDir))")
            commands.append("/bin/mv -n -- \(shellQuote(pair.trashURL.path)) \(shellQuote(pair.originalURL.path))")
        }
        let moveChain = commands.joined(separator: " && ")
        if let bundleFolder = bundleFolderToRemove {
            let dsStore = (bundleFolder as NSString).appendingPathComponent(".DS_Store")
            // Clean optional Finder .DS_Store (regular file only, never symlink) and remove empty bundle dir best-effort.
            return "\(moveChain) && (([ ! -L \(shellQuote(dsStore)) ] && [ -f \(shellQuote(dsStore)) ] && /bin/rm -f -- \(shellQuote(dsStore))) || true) && (/bin/rmdir -- \(shellQuote(bundleFolder)) 2>/dev/null || true)"
        }
        return moveChain
    }

    static func isProtectedForMove(_ url: URL) -> Bool {
        let fm = FileManager.default
        let path = url.path
        let parent = url.deletingLastPathComponent().path
        // Moving/unlinking an entry requires write permission on the parent directory.
        if !fm.isWritableFile(atPath: parent) {
            return true
        }
        // For symlinks, do not follow the link target when checking writability.
        if isSymbolicLink(atPath: path) {
            return false
        }
        // Non-symlink items that are immutable or unwritable directories may need privilege escalation.
        if let attrs = try? fm.attributesOfItem(atPath: path), (attrs[.immutable] as? Bool) == true {
            return true
        }
        return false
    }
}

class FileManagerUndo {
    // MARK: - Singleton Instance
    static let shared = FileManagerUndo()

    // Private initializer to enforce singleton pattern
    private init() {}

    // NSUndoManager instance to handle undo/redo actions
    let undoManager = UndoManager()

    // MARK: - Path Validation
    /// Validates that a path is safe to delete (not a critical system path or app folder)
    func validatePath(_ path: String) -> Bool {
        let selfBundle = Bundle.main.bundlePath.hasSuffix(".app") ? Bundle.main.bundlePath : nil
        let isValid = DeletionSafety.validateDeletionPath(
            path,
            homeDirectory: NSHomeDirectory(),
            userAppPaths: FolderSettingsManager.shared.folderPaths,
            selfBundlePath: selfBundle
        )
        if !isValid {
            printOS("⚠️ Blocked deletion: Protected or invalid path '\(path)'")
        }
        return isValid
    }

    func deleteFiles(at urls: [URL], isCLI: Bool = false, bundleName: String? = nil) -> Bool {
        // Canonicalize and filter out invalid/dangerous paths before deletion
        let validURLs: [URL] = urls.compactMap { url in
            guard validatePath(url.path),
                  let canonical = DeletionSafety.canonicalPathPreservingFinalSymlink(url.path) else {
                return nil
            }
            return URL(fileURLWithPath: canonical)
        }

        // If no valid paths remain, return early
        guard !validURLs.isEmpty else {
            printOS("⚠️ All paths were blocked - no files deleted")
            return false
        }

        // Log if any paths were filtered out
        if validURLs.count < urls.count {
            printOS("⚠️ Filtered out \(urls.count - validURLs.count) dangerous path(s)")
        }

        let trashPath = (NSHomeDirectory() as NSString).appendingPathComponent(".Trash")
        let hasProtectedFiles = validURLs.contains { $0.isProtected }

        // Create bundle folder name with sanitized app name and timestamp
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = dateFormatter.string(from: Date())

        let rawFolderName: String
        if let customBundleName = bundleName {
            rawFolderName = customBundleName
        } else if !AppState.shared.appInfo.appName.isEmpty {
            rawFolderName = AppState.shared.appInfo.appName
        } else if let firstFile = validURLs.first {
            rawFolderName = firstFile.deletingPathExtension().lastPathComponent
        } else {
            rawFolderName = "Mixed Files"
        }

        let folderName = DeletionSafety.sanitizeBundleFolderName(rawFolderName)
        let bundleFolderName = "\(folderName)_\(timestamp)"
        let bundleFolderPath = (trashPath as NSString).appendingPathComponent(bundleFolderName)
        guard DeletionSafety.isDirectChild(bundleFolderPath, of: trashPath) else {
            printOS("⚠️ Blocked deletion: Invalid trash bundle folder '\(bundleFolderPath)'")
            return false
        }

        let bundleFolderURL = URL(fileURLWithPath: bundleFolderPath)
        let existingInBundle = Set((try? FileManager.default.contentsOfDirectory(atPath: bundleFolderPath)) ?? [])
        let allocated = DeletionSafety.allocateUniqueNames(for: validURLs, existingNames: existingInBundle)
        let filePairs: [(trashURL: URL, originalURL: URL)] = allocated.map {
            (trashURL: bundleFolderURL.appendingPathComponent($0.finalName), originalURL: $0.url)
        }

        let finalCommands = DeletionSafety.buildDeleteCommand(bundleFolderPath: bundleFolderPath, pairs: filePairs)

        if executeFileCommands(finalCommands, isCLI: isCLI, hasProtectedFiles: hasProtectedFiles) {
            undoManager.registerUndo(withTarget: self) { target in
                let result = target.restoreFiles(filePairs: filePairs)
                if !result {
                    printOS("Trash Error: Could not restore files.")
                }
            }
            undoManager.setActionName("Delete File")

            // Record in persistent history
            Task { @MainActor in
                UndoHistoryManager.shared.addRecord(
                    appName: folderName,
                    bundleFolderPath: bundleFolderPath,
                    filePairs: filePairs.map { ($0.originalURL.path, $0.trashURL.path) }
                )
            }

            // Play trash sound after successful deletion
            if !isCLI {
                playTrashSound()
            }

            return true
        } else {
            updateOnMain {
                AppState.shared.trashError = true
            }
            return false
        }
    }

    func restoreFiles(filePairs: [(trashURL: URL, originalURL: URL)], isCLI: Bool = false) -> Bool {
        let trashPath = (NSHomeDirectory() as NSString).appendingPathComponent(".Trash")
        guard let validatedPairs = DeletionSafety.validateRestorePairs(
            filePairs,
            trashDirectory: trashPath,
            homeDirectory: NSHomeDirectory(),
            userAppPaths: FolderSettingsManager.shared.folderPaths
        ) else {
            printOS("⚠️ Blocked restore: Invalid, out-of-trash, or conflicting restore target")
            updateOnMain {
                AppState.shared.trashError = true
            }
            return false
        }

        let hasProtectedFiles = validatedPairs.contains {
            !FileManager.default.isWritableFile(atPath: $0.originalURL.deletingLastPathComponent().path)
                || $0.trashURL.isProtected
        }

        // Determine the bundle folder to clean up after restore — must be a direct child of ~/.Trash
        var bundleFolderToRemove: String? = nil
        if let firstFilePair = validatedPairs.first {
            let bundleFolder = firstFilePair.trashURL.deletingLastPathComponent()
            if bundleFolder.lastPathComponent.contains("_"),
               DeletionSafety.isDirectChild(bundleFolder.path, of: trashPath) {
                bundleFolderToRemove = bundleFolder.path
            }
        }

        let finalCommands = DeletionSafety.buildRestoreCommand(
            pairs: validatedPairs,
            bundleFolderToRemove: bundleFolderToRemove
        )

        if executeFileCommands(finalCommands, isCLI: isCLI, hasProtectedFiles: hasProtectedFiles, isRestore: true) {
            if let bundleFolder = bundleFolderToRemove {
                Task { @MainActor in
                    UndoHistoryManager.shared.removeRecord(bundleFolderPath: bundleFolder)
                }
            }
            return true
        } else {
            updateOnMain {
                AppState.shared.trashError = true
            }
            return false
        }
    }

    // Helper function to perform shell commands based on available privileges
    private func executeFileCommands(_ commands: String, isCLI: Bool, hasProtectedFiles: Bool, isRestore: Bool = false) -> Bool {
        // For non-protected user files, prefer unprivileged execution first so Trash folders remain user-owned.
        if !hasProtectedFiles {
            let directResult = runDirectShellCommand(command: commands)
            if directResult.0 {
                return true
            }
            printOS(isRestore ? "Direct restore fallback needed: \(directResult.1)" : "Direct trash fallback needed: \(directResult.1)")
        }

        let semaphore = DispatchSemaphore(value: 0)
        var status = false

        Task {
            do {
                let result = try await runSUCommand(
                    commands,
                    errorContext: isRestore ? "Undo restore operation failed" : "Undo delete operation failed",
                    throwOnFailure: false
                )
                status = result.0
                if !status {
                    printOS(isRestore ? "Restore Error: \(result.1)" : "Trash Error: \(result.1)")
                    if isCLI && hasProtectedFiles {
                        let shellResult = runDirectShellCommand(command: commands)
                        status = shellResult.0
                        if !status {
                            printOS(isRestore ? "Restore Error: \(shellResult.1)" : "Trash Error: \(shellResult.1)")
                        }
                    }
                }
            } catch {
                printOS(isRestore ? "Restore Error: \(error.localizedDescription)" : "Trash Error: \(error.localizedDescription)")
                status = false
            }

            semaphore.signal()
        }
        semaphore.wait()

        if !status {
            updateOnMain {
                AppState.shared.trashError = true
            }
        }

        return status
    }

    // Helper to run direct non-privileged shell commands without pipe buffer deadlock
    private func runDirectShellCommand(command: String) -> (Bool, String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", command]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe

        do {
            try task.run()
        } catch {
            return (false, error.localizedDescription)
        }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        let output = String(data: data, encoding: .utf8) ?? ""

        if output.lowercased().contains("permission denied") {
            return (false, output)
        }

        return (task.terminationStatus == 0, output)
    }

}

extension URL {
    var isProtected: Bool {
        DeletionSafety.isProtectedForMove(self)
    }
}
