// Modified in the maintenance fork: validate orphan scans and keep preview and help read-only.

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
            Helper.self,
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
        let names = ["list-orphaned", "remove-orphaned"]
        guard arguments.contains(where: names.contains) else { return }
        do {
            var command = try parseAsRoot(arguments)
            if command is ListOrphaned || command is RemoveOrphaned {
                // ArgumentParser normally accepts repeated flags and a bare terminator.
                guard !arguments.contains("--"), arguments.filter({ $0 == "--dry-run" }).count <= 1 else {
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

    private static func isProtectedCandidate(_ url: URL) -> Bool {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent().path
        if !fm.isWritableFile(atPath: parent) {
            return true
        }
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            return false
        }
        if let attrs = try? fm.attributesOfItem(atPath: url.path), (attrs[.immutable] as? Bool) == true {
            return true
        }
        return false
    }

    private static func isSafeAppBundleArgument(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "app" else { return false }
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            return false
        }
        let lower = url.standardizedFileURL.path.lowercased()
        let resolvedLower = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        for candidate in [lower, resolvedLower] {
            if candidate.hasPrefix("/system/") ||
                candidate == "/applications/safari.app" ||
                candidate.hasPrefix("/applications/utilities/") {
                return false
            }
        }
        return true
    }

    private static func orphanedFiles() throws -> [URL] {
        // A symlink named pear can have a different standard defaults domain.
        // Read the GUI's saved settings without initializing the writing settings manager.
        let persistentSettings = UserDefaults.standard.persistentDomain(forName: "com.alienator88.Pearcleaner")
        // Running under sudo switches effective UID to root and loses the invoking user's GUI settings & ~/Applications.
        if geteuid() == 0,
           let sudoUser = ProcessInfo.processInfo.environment["SUDO_USER"],
           !sudoUser.isEmpty, sudoUser != "root",
           persistentSettings == nil {
            throw ValidationError("Running orphan commands under sudo cannot read \(sudoUser)'s Pearcleaner settings or ~/Applications. Run without sudo and use Pearcleaner's privileged helper instead. Nothing removed.")
        }
        let settings = persistentSettings ?? [:]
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

    struct ListOrphaned: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "list-orphaned",
            abstract: "List orphan candidates after checking installed applications and exclusions"
        )

        func run() throws {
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
            abstract: "Uninstall only the application bundle at the specified path"
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() throws {
            let url = URL(fileURLWithPath: path).standardizedFileURL

            guard PearCLI.isSafeAppBundleArgument(url) else {
                printOS("Error: Refusing to uninstall non-app, symlink, or restricted system bundle: \(path)\n")
                Foundation.exit(1)
            }

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)\n")
                Foundation.exit(1)
            }

            if PearCLI.isProtectedCandidate(appInfo.path) && !HelperToolManager.shared.isHelperToolInstalled {
                printOS("Protected application bundle detected. Nothing removed.\n")
                Foundation.exit(1)
            }

            // Kill app before deletion
            let killSemaphore = DispatchSemaphore(value: 0)
            Task {
                await killApp(appId: appInfo.bundleIdentifier)
                killSemaphore.signal()
            }
            killSemaphore.wait()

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
            abstract: "Uninstall application bundle and ALL related files at the specified path"
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() throws {
            let url = URL(fileURLWithPath: path).standardizedFileURL

            guard PearCLI.isSafeAppBundleArgument(url) else {
                printOS("Error: Refusing to uninstall non-app, symlink, or restricted system bundle: \(path)")
                Foundation.exit(1)
            }

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)")
                Foundation.exit(1)
            }

            // Use the AppPathFinder to find paths synchronously
            let appPathFinder = AppPathFinder(appInfo: appInfo, locations: PearCLI.locations)

            // Call findPaths to get the Set of URLs
            let foundPaths = appPathFinder.findPathsCLI()

            // Check if any file is protected (checks parent writability without following symlinks)
            let protectedFiles = foundPaths.filter {
                PearCLI.isProtectedCandidate($0)
            }

            // If protected files are found, echo message and exit
            if !protectedFiles.isEmpty && !HelperToolManager.shared.isHelperToolInstalled {
                let quotedPath = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                printOS("Protected files detected. Please run this command with sudo:\n")
                printOS("sudo pear uninstall-all \(quotedPath)")
                printOS("\nProtected files:\n")
                for file in protectedFiles {
                    printOS(file.path)
                }
                Foundation.exit(1)
            }

            // Kill app before deletion
            let killSemaphore = DispatchSemaphore(value: 0)
            Task {
                await killApp(appId: appInfo.bundleIdentifier)
                killSemaphore.signal()
            }
            killSemaphore.wait()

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

        func run() throws {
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

            // Check if any file is protected (checks parent writability without following symlinks)
            let protectedFiles = foundPaths.filter {
                PearCLI.isProtectedCandidate($0)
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
            guard let result = try? await runSUCommand("whoami", skipHelperCheck: true) else {
                return false
            }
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

            // Not cached, get fresh password
            guard let password = obtainPassword() else {
                Darwin.exit(1)
            }

            // Save to keychain (uses user-configured timeout from settings)
            KeychainPasswordManager.shared.savePassword(password)

            // Print and exit immediately
            print(password)
            Darwin.exit(0)
        }

        // MARK: - Obtain Password
        private func obtainPassword() -> String? {
            // Check if Pearcleaner main app is running
            let runningApps = NSWorkspace.shared.runningApplications
            let pearcleanerRunning = runningApps.contains { app in
                app.bundleIdentifier == "com.alienator88.Pearcleaner" &&
                app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            }

            if pearcleanerRunning {
                return requestPasswordFromMainApp()
            } else {
                _ = NSApplication.shared
                return Self.showPasswordDialog(message: message)
            }
        }

        // MARK: - Request Password from Main App
        private func requestPasswordFromMainApp() -> String? {
            let center = DistributedNotificationCenter.default()
            let requestId = UUID().uuidString
            var receivedPassword: String?
            let semaphore = DispatchSemaphore(value: 0)

            let observerQueue = OperationQueue()
            let observer = center.addObserver(
                forName: NSNotification.Name("com.alienator88.Pearcleaner.passwordResponse"),
                object: nil,
                queue: observerQueue
            ) { notification in
                if let userInfo = notification.userInfo,
                   let responseId = userInfo["requestId"] as? String,
                   responseId == requestId {
                    receivedPassword = userInfo["password"] as? String
                    semaphore.signal()
                }
            }

            center.postNotificationName(
                NSNotification.Name("com.alienator88.Pearcleaner.passwordRequest"),
                object: nil,
                userInfo: [
                    "requestId": requestId,
                    "message": message
                ],
                deliverImmediately: true
            )

            let timeout = DispatchTime.now() + .seconds(60)
            if semaphore.wait(timeout: timeout) == .success {
                center.removeObserver(observer)
                return receivedPassword?.isEmpty == false ? receivedPassword : nil
            } else {
                center.removeObserver(observer)
                return nil
            }
        }

        // MARK: - Show Password Dialog
        private static func showPasswordDialog(message: String) -> String? {
            let alert = NSAlert()
            alert.messageText = "Pearcleaner"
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
