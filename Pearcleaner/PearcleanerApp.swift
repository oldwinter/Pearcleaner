//  Modified by oldwinter for the unofficial build to avoid upstream updates, shared service registration and launch-time temp cleanup.
//
//  PearcleanerApp.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/31/23.
//  Modified in the maintenance fork: route orphan commands before GUI and helper initialization.
//

import SwiftUI
import AppKit
import AlinFoundation

@main
enum PearcleanerMain {
    @MainActor
    static func main() {
        // Parse the original arguments even without a terminal. GUI launch filtering
        // must never discard an invalid argument or consume --dry-run as its value.
        PearCLI.runOrphanCommandIfNeeded(Array(CommandLine.arguments.dropFirst()))
        PearcleanerApp.main()
    }
}

struct PearcleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    //MARK: ObservedObjects
    @ObservedObject var appState = AppState.shared
    @ObservedObject private var permissionManager = PermissionManagerLocal.shared
    //MARK: StateObjects
    @StateObject var locations = Locations()
    @StateObject var fsm = FolderSettingsManager.shared

    init() {
        //MARK: GUI or CLI launch mode.
        handleLaunchMode()

        //MARK: Pre-load apps data during app initialization (use streaming for fast initial load)
        let folderPaths = FolderSettingsManager.shared.folderPaths
        loadApps(folderPaths: folderPaths, useStreaming: true)

        //MARK: Pre-load volume information
        AppState.shared.loadVolumeInfo()

    }

    var body: some Scene {

        WindowGroup {
            MainWindow()
                .environmentObject(appState)
                .environmentObject(locations)
                .environmentObject(fsm)
                .environmentObject(permissionManager)

        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            AppCommands(appState: appState, locations: locations, fsm: fsm)
        }
    }
}



// MARK: - App Delegate
class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false

        // Check permissions once at launch
        PermissionManagerLocal.shared.checkPermissions(types: [.fullDiskAccess]) { results in
            PermissionManagerLocal.shared.results = results
        }

        // Load and cleanup undo history
        Task { @MainActor in
            UndoHistoryManager.shared.cleanupStaleEntries()
        }

        ensureApplicationSupportFolderExists()

    }

    func applicationWillTerminate(_ notification: Notification) {}

    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool {
        return false
    }


}
