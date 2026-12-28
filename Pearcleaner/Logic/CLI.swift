//  Modified by oldwinter to omit the helper command, keep askpass local and
//  identify uninstall commands that only display help in the synchronous CLI.
// Modified in the maintenance fork: validate orphan scans and keep preview and help read-only.
// Modified by oldwinter to keep read-only JSON previews separate from scan diagnostics.

import AlinFoundation
import ArgumentParser
import Foundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// Main command structure
struct PearCLI: ParsableCommand {
    static var configuration = CommandConfiguration(
        commandName: "pear",
        abstract: "Command-line interface for the Pearcleaner app",
        subcommands: [
//            Run.self,
            List.self,
            ListOrphaned.self,
            Uninstall.self,
            UninstallAll.self,
            RemoveOrphaned.self,
            AskPassword.self,
        ]
    )

    // For dependency management
    static var locations: Locations!
    static var fsm: FolderSettingsManager!

    // Set up dependencies before running commands
    static func setupDependencies(
        locations: Locations, fsm: FolderSettingsManager
    ) {
        Self.locations = locations
        Self.fsm = fsm
    }

//    struct Run: ParsableCommand {
//        static var configuration = CommandConfiguration(
//            commandName: "run",
//            abstract: "Launch Pearcleaner in Debug mode to see console logs"
//        )
//
//        func run() throws {
//            printOS("Pearcleaner CLI | Launching App For Debugging:\n")
//        }
//    }

    struct List: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List application files available for uninstall at the specified path"
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() throws {
            // Convert the provided string path to a URL
            let url = URL(fileURLWithPath: path)

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)\n")
                Foundation.exit(1)
            }

            // Use the AppPathFinder to find paths synchronously
            let appPathFinder = AppPathFinder(appInfo: appInfo, locations: PearCLI.locations)

            // Call findPaths to get the Set of URLs
            let foundPaths = appPathFinder.findPathsCLI()

            // Print each path in the Set to the console
            for path in foundPaths {
                printOS(path.path)
            }

            printOS("\nFound \(foundPaths.count) application files.\n")
            Foundation.exit(0)
        }
    }

    static func runOrphanCommandIfNeeded(_ arguments: [String]) {
        // Also reject malformed JSON requests before the GUI can filter arguments.
        guard arguments.contains(where: {
            $0.hasPrefix("list-orphan") || $0.hasPrefix("remove-orphan") || $0.hasPrefix("--json")
        }) else { return }
        do {
            var command = try parseAsRoot(arguments)
            if command is ListOrphaned || command is RemoveOrphaned {
                // ArgumentParser accepts repeats, a bare terminator and empty values like --json=.
                guard arguments.dropFirst().allSatisfy({ $0 == "--dry-run" || $0 == "--json" }),
                      Set(arguments).count == arguments.count else {
                    throw ValidationError("Unexpected or repeated orphan command option.")
                }
            } else if type(of: command).configuration.commandName != "help" {
                // Help flags on either side of a subcommand resolve to "help".
                // Other commands can take an orphan command name as an argument.
                return
            }
            try command.run()
            Foundation.exit(0)
        } catch {
            exit(withError: error)
        }
    }

    // Keep direct CLI paths from targeting either copy, even through the pear symlink.
    private static let applicationDomain = "com.alienator88.Pearcleaner"

    private static func checkRemovalTarget(_ app: AppInfo) throws {
        guard app.bundleIdentifier != applicationDomain else {
            throw ValidationError("Cannot uninstall Pearcleaner with this build.")
        }
    }

    private static func orphanedFiles() throws -> [URL] {
        // A symlink named pear can have a different standard defaults domain.
        // Read the GUI's saved settings without initializing the writing settings manager.
        let settings = UserDefaults.standard.persistentDomain(forName: applicationDomain) ?? [:]
        let defaults = FolderSettingsManager.defaultAppPaths
        guard let roots = (settings["settings.folders.apps"] ?? defaults) as? [String],
              !roots.isEmpty, roots.allSatisfy({ $0.hasPrefix("/") }),
              let exclusions = (settings["settings.folders.zombie"] ?? [String]()) as? [String] else {
            throw ValidationError("Invalid application folders or orphan exclusions. Check Pearcleaner settings. Nothing removed.")
        }

        // Always protect the default roots, even when the GUI hides one.
        let inventory = try OrphanInventory(
            roots: Set(defaults + roots), userApplications: FolderSettingsManager.userApplications
        )
        let searcher = ReversePathsSearcher(paths: Locations.orphanPaths, exclusions: exclusions, inventory: inventory)
        return try searcher.reversePathsSearchCLI().sorted { $0.path < $1.path }
    }

    private struct OrphanReport: Encodable {
        struct Candidate: Encodable {
            let path: String
            let bytes: Int64
        }

        let schemaVersion = 1
        let candidateCount: Int
        let estimatedBytes: Int64
        let candidates: [Candidate]
    }

    private static func printOrphanJSON() throws {
        // Shared metadata utilities can print diagnostics (e.g. localizedName).
        // Reserve stdout for the report. Never reuse a closed stderr as its copy.
        let descriptor = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        if dup2(STDERR_FILENO, STDOUT_FILENO) < 0 {
            guard errno == EBADF else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            // The caller closed stderr. Discard scan diagnostics only, keeping
            // the report descriptor separate even if open reuses fd 2.
            let sink = open("/dev/null", O_WRONLY | O_CLOEXEC)
            guard sink >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(sink) }
            guard dup2(sink, STDOUT_FILENO) >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        let candidates: [OrphanReport.Candidate]
        do {
            // Finish diagnostics before sending any JSON, including on scan failure.
            // Darwin can retry buffered bytes at exit after a failed flush.
            defer {
                if fflush(stdout) != 0 || ferror(stdout) != 0 {
                    fpurge(stdout)
                    clearerr(stdout)
                }
                dup2(output.fileDescriptor, STDOUT_FILENO)
            }
            candidates = try orphanedFiles().map {
                OrphanReport.Candidate(path: $0.path, bytes: totalSizeOnDisk(for: $0))
            }
        }
        let report = OrphanReport(candidateCount: candidates.count,
                                  estimatedBytes: candidates.reduce(0) { $0 + $1.bytes },
                                  candidates: candidates)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(report)
        data.append(0x0A)
        try output.write(contentsOf: data)
    }

    struct ListOrphaned: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "list-orphaned",
            abstract: "List orphan candidates after checking installed applications and exclusions"
        )

        @Flag(help: "Print a read-only JSON report with paths, count and estimated bytes.")
        var json = false

        func run() throws {
            if json { return try PearCLI.printOrphanJSON() }
            let foundPaths = try PearCLI.orphanedFiles()
            for path in foundPaths {
                printOS(path.path)
            }
            printOS("\nFound \(foundPaths.count) orphaned files.\n")
        }
    }

    struct Uninstall: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "uninstall",
            abstract: "Unavailable in this build. Displays help without removing any files."
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() async throws {
            // Convert the provided string path to a URL
            let url = URL(fileURLWithPath: path)

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)\n")
                Foundation.exit(1)
            }
            try PearCLI.checkRemovalTarget(appInfo)

            // Kill app before deletion
            await killApp(appId: appInfo.bundleIdentifier)

            let success = moveFilesToTrashCLI(at: [appInfo.path])

            if success {
                printOS("Application deleted successfully.\n")
                Foundation.exit(0)
            } else {
                printOS("Failed to delete application.\n")
                Foundation.exit(1)
            }
        }
    }

    struct UninstallAll: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "uninstall-all",
            abstract: "Unavailable in this build. Displays help without removing any files."
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() async throws {
            // Convert the provided string path to a URL
            let url = URL(fileURLWithPath: path)

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)")
                Foundation.exit(1)
            }
            try PearCLI.checkRemovalTarget(appInfo)

            // Use the AppPathFinder to find paths synchronously
            let appPathFinder = AppPathFinder(appInfo: appInfo, locations: PearCLI.locations)

            // Call findPaths to get the Set of URLs
            let foundPaths = appPathFinder.findPathsCLI()

            // Check if any file is protected (non-writable)
            let protectedFiles = foundPaths.filter {
                !FileManager.default.isWritableFile(atPath: $0.path)
            }

            // If protected files are found, echo message and exit
            if !protectedFiles.isEmpty && !HelperToolManager.shared.isHelperToolInstalled {
                printOS("Protected files detected. Nothing removed. The privileged helper is unavailable in this build.")
                printOS("\nProtected files:\n")
                for file in protectedFiles {
                    printOS(file.path)
                }
                Foundation.exit(1)
            }

            // Kill app before deletion
            await killApp(appId: appInfo.bundleIdentifier)

            let success = moveFilesToTrashCLI(at: Array(foundPaths))

            if success {
                printOS("The application and related files have been deleted successfully.\n")
                Foundation.exit(0)
            } else {
                printOS("Failed to delete some files, they might be protected or in use.\n")
                Foundation.exit(1)
            }
        }
    }

    struct RemoveOrphaned: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "remove-orphaned",
            abstract: "Move all orphan candidates to Trash. Review them first with --dry-run."
        )

        @Flag(name: .long, help: "Preview paths, item count and estimated size without moving files or using the helper.")
        var dryRun = false

        @Flag(help: "Print the read-only preview as JSON. Requires --dry-run.")
        var json = false

        func run() throws {
            if json {
                guard dryRun else {
                    throw ValidationError("remove-orphaned --json requires --dry-run. Nothing removed.")
                }
                return try PearCLI.printOrphanJSON()
            }
            let foundPaths = try PearCLI.orphanedFiles()
            if dryRun {
                print("Dry run: would move these items to Trash:")
                var bytes: Int64 = 0
                for path in foundPaths {
                    let size = totalSizeOnDisk(for: path)
                    bytes += size
                    print("\(size) bytes\t\(path.path)")
                }
                print("Total: \(foundPaths.count) items, approximately \(bytes) bytes. Nothing removed.")
                return
            }

            guard !foundPaths.isEmpty else {
                printOS("No orphaned files found. Nothing removed.")
                return
            }

            // Check if any file is protected (non-writable)
            let protectedFiles = foundPaths.filter {
                !FileManager.default.isWritableFile(atPath: $0.path)
            }

            // If protected files are found, echo message and exit
            if !protectedFiles.isEmpty && !HelperToolManager.shared.isHelperToolInstalled {
                printOS("Protected files detected. Nothing removed. Review with pear remove-orphaned --dry-run.")
                printOS("\nProtected files:\n")
                for file in protectedFiles {
                    printOS(file.path)
                }
                Foundation.exit(1)
            }

            let success = moveFilesToTrashCLI(at: foundPaths)
            if success {
                printOS("Orphaned files have been deleted successfully.\n")
                Foundation.exit(0)
            } else {
                printOS("Failed to delete some orphaned files.\n")
                Foundation.exit(1)
            }
        }
    }

    struct Helper: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "helper",
            abstract: "Manage privileged helper tool status"
        )

        @Argument(help: "Action: 'enable' or 'disable'. Omit to check status.")
        var action: String?

        func run() throws {
            // If no action provided, return status
            guard let action = action else {
                let semaphore = DispatchSemaphore(value: 0)
                var isEnabled = false

                Task {
                    isEnabled = await isHelperEnabled()
                    semaphore.signal()
                }

                semaphore.wait()

                let status = isEnabled ? "Enabled" : "Disabled"
                printOS(status)
                Foundation.exit(0)
            }

            // Validate action
            guard ["enable", "disable"].contains(action.lowercased()) else {
                printOS("Error: Invalid action. Use 'enable', 'disable', or omit for status.\n")
                Foundation.exit(1)
            }

            // Check current status first
            let semaphore1 = DispatchSemaphore(value: 0)
            var currentlyEnabled = false

            Task {
                currentlyEnabled = await isHelperEnabled()
                semaphore1.signal()
            }

            semaphore1.wait()

            // Pre-check before attempting operation
            if action.lowercased() == "enable" {
                if currentlyEnabled {
                    printOS("Privileged helper is already enabled.\n")
                    Foundation.exit(0)
                }
            } else {
                if !currentlyEnabled {
                    printOS("Privileged helper is already disabled.\n")
                    Foundation.exit(0)
                }
            }

            // Proceed with enable/disable operation
            let semaphore2 = DispatchSemaphore(value: 0)
            var operationSuccess = false
            var errorMessage: String?

            Task {
                if action.lowercased() == "enable" {
                    await HelperToolManager.shared.manageHelperTool(action: .install)
                    operationSuccess = await isHelperEnabled()

                    if !operationSuccess {
                        errorMessage = "Failed to enable privileged helper"
                    }
                } else {
                    await HelperToolManager.shared.manageHelperTool(action: .uninstall)
                    operationSuccess = !(await isHelperEnabled())

                    if !operationSuccess {
                        errorMessage = "Failed to disable privileged helper"
                    }
                }
                semaphore2.signal()
            }

            // Wait for async operation to complete
            semaphore2.wait()

            if operationSuccess {
                if action.lowercased() == "enable" {
                    printOS("Privileged helper enabled successfully.\n")
                } else {
                    printOS("Privileged helper disabled successfully.\n")
                }
                Foundation.exit(0)
            } else {
                printOS("Error: \(errorMessage ?? "Unknown error occurred")\n")
                Foundation.exit(1)
            }
        }

        // Helper function to check if privileged helper is enabled
        private func isHelperEnabled() async -> Bool {
            let result = try! await runSUCommand("whoami", skipHelperCheck: true)
            return result.0 && result.1.trimmingCharacters(in: .whitespacesAndNewlines) == "root"
        }
    }

    struct AskPassword: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "ask-password",
            abstract: "Display password prompt for sudo operations",
            shouldDisplay: false
        )

        @Option(name: .long, help: .hidden)
        var message: String = "Homebrew is requesting your password to perform a privileged action"

        func run() throws {
            // Check keychain first
            if let cached = KeychainPasswordManager.shared.retrievePassword() {
                print(cached)
                Darwin.exit(0)
            }

            // Use the existing local prompt. Never ask another running copy via distributed notifications.
            _ = NSApplication.shared
            guard let password = Self.showPasswordDialog(message: message) else {
                Darwin.exit(1)
            }

            // Save to keychain (uses user-configured timeout from settings)
            KeychainPasswordManager.shared.savePassword(password)

            // Print and exit immediately
            print(password)
            Darwin.exit(0)
        }

        // MARK: - Show Password Dialog
        private static func showPasswordDialog(message: String) -> String? {
            let alert = NSAlert()
            alert.messageText = "Pearcleaner (oldwinter, unofficial)"
            alert.informativeText = message
            alert.alertStyle = .informational
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

            let secureTextField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            secureTextField.placeholderString = "Password"
            alert.accessoryView = secureTextField
            alert.window.initialFirstResponder = secureTextField

            NSApp.activate(ignoringOtherApps: true)

            let response = alert.runModal()

            if response == .alertFirstButtonReturn {
                let password = secureTextField.stringValue
                return password.isEmpty ? nil : password
            }

            return nil
        }
    }
}
