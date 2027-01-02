//
//  FilesView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 11/1/23.
//

import AlinFoundation
import Foundation
import SwiftUI

struct FilesView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var fsm: FolderSettingsManager
    @EnvironmentObject var locations: Locations
    @State private var showPop: Bool = false
    @State private var windowController = WindowManager()
    @AppStorage("settings.sentinel.enable") private var sentinel: Bool = false
    @AppStorage("settings.general.brew") private var brew: Bool = false
    //    @AppStorage("settings.general.selectedSort") var selectedSortAlpha: Bool = true
    @AppStorage("settings.general.selectedSort") var selectedSort: SortOptionList = .name
    @AppStorage("settings.interface.fileListViewMode") private var viewMode: FileListViewMode = .simple
    @AppStorage("settings.general.filesWarning") private var warning: Bool = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    @AppStorage("settings.general.confirmAlert") private var confirmAlert: Bool = false
    @AppStorage("settings.interface.details") private var detailsEnabled: Bool = true
    @AppStorage("settings.general.oneshot") private var oneShotMode: Bool = false
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @AppStorage("settings.files.showSidebarOnLoad") private var showSidebarOnLoad: Bool = false
    @State private var showAlert = false
    @Environment(\.colorScheme) var colorScheme
    @State private var sortedFiles: [URL] = []
    @State private var infoSidebar: Bool = false
    @AppStorage("settings.general.searchSensitivity") private var globalSensitivityLevel: SearchSensitivityLevel = .strict
    @ObservedObject private var consoleManager = GlobalConsoleManager.shared
    @State private var permissionsSheetWindow: NSWindow?

    var body: some View {

        var totalSelectedSize: String {
            var total: Int64 = 0
            for url in appState.selectedItems {
                let size = appState.appInfo.fileSize[url] ?? 0
                total += size
            }
            return formatByte(size: total).human
        }

        let displaySizeTotal = formatByte(size: appState.appInfo.totalSize).human

        VStack(alignment: .center) {
            if appState.isScanningAppFiles {
                VStack {
                    Spacer()

                    ProgressView()
//                    ProgressStepView(currentStep: appState.progressStep)

                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.all)
//                .transition(.opacity)
//                .animation(.none, value: appState.showProgress)
            } else {

                ZStack {

                    FileListView(
                        sortedFiles: $sortedFiles,
                        infoSidebar: $infoSidebar,
                        selectedSort: $selectedSort,
                        viewMode: $viewMode,
                        locations: locations,
                        windowController: windowController,
                        handleUninstallAction: handleUninstallAction,
                        displaySizeTotal: displaySizeTotal,
                        totalSelectedSize: totalSelectedSize,
                        updateSortedFiles: updateSortedFiles,
                        removeSingleZombieAssociation: removeSingleZombieAssociation,
                        removePath: removePath
                    )

                    SidebarView(infoSidebar: $infoSidebar, displaySizeTotal: displaySizeTotal)
                        .padding([.trailing, .bottom], 20)

                }
                .animation(
                    animationEnabled ? .spring(response: 0.35, dampingFraction: 0.8) : .none,
                    value: infoSidebar)

            }

        }
        .sheet(
            isPresented: $showAlert,
            content: {
                VStack(spacing: 10) {
                    Text("Important")
                        .font(.headline)
                    Divider()
                    Spacer()
                    Text(
                        "Always confirm the files marked for removal. In rare cases, unrelated files may be found when app names are too similar."
                    )
                    .font(.subheadline)
                    Spacer()
                    Button("Close") {
                        warning = true
                        showAlert = false
                    }
                    .buttonStyle(
                        SimpleButtonStyle(
                            icon: "x.circle.fill", label: String(localized: "Close"),
                            help: String(localized: "Dismiss")))  //                Spacer()
                }
                .padding(15)
                .frame(width: 400, height: 250)
                .background(GlassEffect(material: .hudWindow, blendingMode: .behindWindow))
            }
        )
        .onAppear {
            if !warning {
                showAlert = true
            }
            if showSidebarOnLoad {
                infoSidebar = true
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {

            ToolbarItem { Spacer() }

            TahoeToolbarItem(isGroup: true) {
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        consoleManager.showConsole.toggle()
                    }
                } label: {
                    Label("Console", systemImage: consoleManager.showConsole ? "terminal.fill" : "terminal")
                }
                .help("Toggle console output")

                Button {
                    showPermissionsSheet()
                } label: {
                    Label("Permissions", systemImage: "lock.shield")
                }
                .help("View TCC permissions for this app")

                Button {
                    viewMode = viewMode == .simple ? .categorized : .simple
                } label: {
                    Label("View", systemImage: viewMode == .simple ? "list.bullet" : "checklist")
                }
                .help(viewMode == .simple ? "Switch to categorized view" : "Switch to simple view")

                Button {
                    // Cycle through sort options
                    let allOptions = SortOptionList.allCases
                    if let currentIndex = allOptions.firstIndex(of: selectedSort) {
                        let nextIndex = (currentIndex + 1) % allOptions.count
                        selectedSort = allOptions[nextIndex]
                        updateSortedFiles()
                    }
                } label: {
                    Label(selectedSort.title, systemImage: selectedSort.systemImage)
                }
                .help("Sort by \(selectedSort.title). Click to cycle through options")


                Button {
                    guard appState.canSwitchAppOrPage else { return }
                    GlobalConsoleManager.shared.appendOutput("Refreshing files for \(appState.appInfo.appName)...\n", source: CurrentPage.applications.title)
                    let currentAppInfo = appState.appInfo
                    updateOnMain {
                        appState.selectedItems = []
                    }
                    withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                        showAppInFiles(
                            appInfo: currentAppInfo, appState: appState,
                            locations: locations)
                    }
                    GlobalConsoleManager.shared.appendOutput("✓ Refreshed files\n", source: CurrentPage.applications.title)
                } label: {
                    Label("Refresh", systemImage: "arrow.counterclockwise")
                }
                .disabled(!appState.canSwitchAppOrPage)

                Button {
                    if GlobalConsoleManager.shared.showConsole {
                        GlobalConsoleManager.shared.showConsole.toggle()
                    }
                    infoSidebar.toggle()
                } label: {
                    Label("Info", systemImage: "sidebar.trailing")
                }
                .help("See app details")
            }


        }

    }

    // Function to handle the uninstall action
    private func handleUninstallAction() {
        // Snapshot immutable values before presenting confirmation or suspending across await points.
        let targetApp = appState.appInfo
        let selectedItemsArray = Array(appState.selectedItems)
        let allFileCount = targetApp.fileSize.keys.count
        guard !selectedItemsArray.isEmpty,
              !targetApp.path.path.isEmpty,
              !appState.isDeletingAppFiles,
              !appState.isBrewCleanupInProgress else {
            return
        }

        let confirmMessage = String(
            localized: "Are you sure you want to remove \(selectedItemsArray.count) selected item(s) for \(targetApp.appName)?"
        )
        showCustomAlert(
            enabled: confirmAlert, title: String(localized: "Warning"),
            message: confirmMessage,
            style: .warning,
            onOk: {
                Task { @MainActor in
                    guard appState.beginAppDelete(for: targetApp.path) else {
                        return
                    }
                    GlobalConsoleManager.shared.appendOutput("Starting deletion for \(targetApp.appName)...\n", source: CurrentPage.applications.title)
                    var appWasRemoved = false

                    // Stop Sentinel FileWatcher momentarily to ignore .app bundle being sent to Trash
                    sendStopNotificationFW()

                    // Kill the app before proceeding
                    await killApp(appId: targetApp.bundleIdentifier)

                    // Trash the files off MainActor so semaphore wait never stalls UI
                    let deleted = await Task.detached(priority: .userInitiated) {
                        moveFilesToTrash(appState: appState, at: selectedItemsArray)
                    }.value

                    let selectedSet = Set(selectedItemsArray)
                    // Cleanup UI only if still viewing the same app
                    if appState.appInfo.path == targetApp.path {
                        appState.appInfo.fileSize = appState.appInfo.fileSize.filter {
                            !selectedSet.contains($0.key)
                        }
                        appState.appInfo.fileIcon = appState.appInfo.fileIcon.filter {
                            !selectedSet.contains($0.key)
                        }
                        appState.selectedItems.subtract(selectedSet)
                        updateSortedFiles()
                    }

                    // Determine if it's a full delete using the snapshotted targetApp
                    let appPath = targetApp.path.absoluteString
                    let appRemoved = selectedItemsArray.contains(where: {
                        $0.absoluteString == appPath
                    })

                    let containerRemoved: Bool = {
                        if targetApp.wrapped {
                            let containerPath = targetApp.path
                                .deletingLastPathComponent()
                                .deletingLastPathComponent()
                            return selectedItemsArray.contains(where: {
                                $0.absoluteString == containerPath.absoluteString
                            })
                        }
                        return false
                    }()

                    let mainAppRemoved = !targetApp.wrapped && appRemoved
                    let wrappedAppRemoved = targetApp.wrapped && (appRemoved || containerRemoved)
                    let isInTrash = targetApp.path.path.contains(".Trash")
                    let allRemainingSelected = allFileCount > 0 && selectedSet.count >= allFileCount

                    let deleteType: DeleteType = (mainAppRemoved || wrappedAppRemoved || (isInTrash && allRemainingSelected))
                        ? .fullDelete
                        : .semiDelete

                    switch deleteType {
                    case .fullDelete:
                        appWasRemoved = true
                        await removeApp(appState: appState, withPath: targetApp.path)
                        GlobalConsoleManager.shared.appendOutput(
                            deleted ? "✓ Completed full deletion for \(targetApp.appName)\n"
                                    : "⚠️ Deletion finished with errors for \(targetApp.appName)\n",
                            source: CurrentPage.applications.title
                        )

                    case .semiDelete:
                        GlobalConsoleManager.shared.appendOutput("✓ Completed partial deletion for \(targetApp.appName)\n", source: CurrentPage.applications.title)
                    }

                    // Await optional Homebrew cleanup BEFORE re-enabling Sentinel FileWatcher
                    await processNextExternalApp(
                        targetApp: targetApp,
                        appWasRemoved: appWasRemoved,
                        isInTrash: isInTrash && allRemainingSelected
                    )

                    // Re-enable Sentinel FileWatcher only after all deletions and brew cleanup finish
                    sendStartNotificationFW()
                }
            })
    }

    // Helper function to process Homebrew cleanup and queued external apps
    @MainActor
    private func processNextExternalApp(targetApp: AppInfo, appWasRemoved: Bool, isInTrash: Bool) async {
        let currentAppPath = targetApp.path

        // Check if the current app requires brew cleanup
        if brew && (appWasRemoved || isInTrash), let caskName = targetApp.cask,
           appState.beginBrewCleanup(for: currentAppPath) {
            do {
                try await HomebrewUninstaller.shared.uninstallPackage(
                    name: caskName,
                    cask: true,
                    zap: true
                )
            } catch {
                printOS("Homebrew cleanup failed for \(caskName): \(error.localizedDescription)")
            }

            if appWasRemoved, let index = appState.externalPaths.firstIndex(of: currentAppPath) {
                appState.externalPaths.remove(at: index)
            }

            appState.finishBrewCleanup(for: currentAppPath)
            await processRemainingApps(appWasRemoved: appWasRemoved, targetAppPath: currentAppPath)
            return
        }

        // Only advance out of externalPaths when the app itself was fully removed.
        if appWasRemoved, let index = appState.externalPaths.firstIndex(of: currentAppPath) {
            appState.externalPaths.remove(at: index)
        }

        let hasRemainingFiles = appState.appInfo.path == currentAppPath && !appState.appInfo.fileSize.isEmpty
        appState.finishAppDelete(remainingFiles: !appWasRemoved && hasRemainingFiles, appPath: currentAppPath)
        await processRemainingApps(appWasRemoved: appWasRemoved, targetAppPath: currentAppPath)
    }

    // Helper function to process remaining apps after current app is done
    @MainActor
    private func processRemainingApps(appWasRemoved: Bool, targetAppPath: URL) async {
        guard appWasRemoved else { return }

        // Advance through externalPaths, popping any dead/unreadable entries so the queue never wedges.
        while let nextPath = appState.externalPaths.first {
            if let nextApp = AppInfoFetcher.getAppInfo(atPath: nextPath) {
                appState.appInfo = nextApp
                showAppInFiles(appInfo: nextApp, appState: appState, locations: locations)
                return
            }
            printOS("Removing unreadable queued app path: \(nextPath.path)")
            appState.externalPaths.removeFirst()
        }

        // All external apps processed: reset queue mode flags cleanly.
        let wasExternalOneShot = oneShotMode && appState.externalMode && !appState.multiMode
        appState.externalMode = false
        appState.multiMode = false

        if appState.appInfo.path == targetAppPath {
            appState.appInfo = .empty
            appState.selectedItems = []
            withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                appState.currentView = .empty
            }
        }

        if wasExternalOneShot {
            NSApp.terminate(nil)
        }
    }

    // Function to remove a path from externalPaths and update appInfo if necessary
    private func removePath(_ path: URL) {
        guard appState.canSwitchAppOrPage else { return }
        if let index = appState.externalPaths.firstIndex(of: path) {
            appState.externalPaths.remove(at: index)
            // Check if the removed path matches the current appInfo
            if appState.appInfo.path == path {
                while let nextPath = appState.externalPaths.first {
                    if let nextApp = AppInfoFetcher.getAppInfo(atPath: nextPath) {
                        updateOnMain {
                            appState.appInfo = nextApp
                        }
                        showAppInFiles(appInfo: nextApp, appState: appState, locations: locations)
                        return
                    }
                    appState.externalPaths.removeFirst()
                }
                updateOnMain {
                    _ = appState.resetAppUninstallState()
                    appState.appInfo = .empty
                    appState.selectedItems = []
                    appState.externalMode = false
                    appState.multiMode = false
                    withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                        appState.currentView = .empty
                    }
                }
            } else if appState.externalPaths.isEmpty {
                updateOnMain {
                    appState.externalMode = false
                    appState.multiMode = false
                }
            }
        }
    }

    private func updateSortedFiles() {
        let sortedFilesSize = appState.appInfo.fileSize.keys.sorted(by: {
            appState.appInfo.fileSize[$0, default: 0] > appState.appInfo.fileSize[$1, default: 0]
        })

        let sortedFilesAlpha = appState.appInfo.fileSize.keys.sorted { firstURL, secondURL in
            let isFirstPathApp = firstURL.pathExtension == "app"
            let isSecondPathApp = secondURL.pathExtension == "app"
            if isFirstPathApp, !isSecondPathApp {
                return true
            } else if !isFirstPathApp, isSecondPathApp {
                return false
            } else {
                //                return firstURL.lastPathComponent.pearFormat() < secondURL.lastPathComponent.pearFormat()
                return showLocalized(url: firstURL).localizedCaseInsensitiveCompare(
                    showLocalized(url: secondURL)) == .orderedAscending
            }
        }

        let sortedFilesByPath = appState.appInfo.fileSize.keys.sorted { firstURL, secondURL in
            let isFirstPathApp = firstURL.pathExtension == "app"
            let isSecondPathApp = secondURL.pathExtension == "app"
            if isFirstPathApp, !isSecondPathApp {
                return true
            } else if !isFirstPathApp, isSecondPathApp {
                return false
            } else {
                return firstURL.path.localizedCaseInsensitiveCompare(secondURL.path)
                    == .orderedAscending
            }
        }

        switch selectedSort {
        case .size:
            sortedFiles = sortedFilesSize
        case .name:
            sortedFiles = sortedFilesAlpha
        case .path:
            sortedFiles = sortedFilesByPath
        }
        //        sortedFiles = selectedSortAlpha ? sortedFilesAlpha : sortedFilesSize
    }

    private func removeZombieAssociations() {
        updateOnMain {
            let associatedFiles = ZombieFileStorage.shared.getAssociatedFiles(
                for: appState.appInfo.path)

            // Remove associated files from appInfo storage
            appState.appInfo.fileSize = appState.appInfo.fileSize.filter {
                !associatedFiles.contains($0.key)
            }
            appState.appInfo.fileIcon = appState.appInfo.fileIcon.filter {
                !associatedFiles.contains($0.key)
            }

            // Remove from sorted list
            sortedFiles.removeAll { associatedFiles.contains($0) }

            // Remove from selected items
            appState.selectedItems = appState.selectedItems.filter { !associatedFiles.contains($0) }

            // Clear stored associations
            ZombieFileStorage.shared.clearAssociations(for: appState.appInfo.path)
            updateSortedFiles()
        }
    }

    private func removeSingleZombieAssociation(_ path: URL) {
        updateOnMain {
            // Update app info storage
            appState.appInfo.fileSize.removeValue(forKey: path)
            appState.appInfo.fileIcon.removeValue(forKey: path)

            // Update sorted list
            sortedFiles.removeAll { $0 == path }

            // Update selected items
            appState.selectedItems.remove(path)

            // Persist removal cleanly via ZombieFileStorage
            ZombieFileStorage.shared.removeAssociation(appPath: appState.appInfo.path, zombieFilePath: path)

            // Remove from exclusion list
            fsm.removePathZ(path.path)

            // Final update
            updateSortedFiles()
        }
    }

    // MARK: - Show Permissions Sheet

    private func showPermissionsSheet() {
        guard let parentWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
            return
        }

        let contentView = TCCPermissionViewer(
            bundleIdentifier: appState.appInfo.bundleIdentifier,
            appName: appState.appInfo.appName,
            onClose: {
                if let sheetWindow = self.permissionsSheetWindow {
                    parentWindow.endSheet(sheetWindow)
                }
                self.permissionsSheetWindow = nil
            }
        )

        let hostingController = NSHostingController(rootView: contentView)

        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        sheetWindow.title = "TCC Permissions"
        sheetWindow.contentViewController = hostingController
        sheetWindow.isReleasedWhenClosed = false

        parentWindow.beginSheet(sheetWindow)
        self.permissionsSheetWindow = sheetWindow
    }

}

// Define the DeleteType enum
enum DeleteType {
    case fullDelete
    case semiDelete
}

struct FileDetailsItem: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) var colorScheme
    @State private var isHovered = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    let path: URL
    let removeAssociation: (URL) -> Void
    @Binding var isSelected: Bool

    var body: some View {

        let size = appState.appInfo.fileSize[path] ?? 0
        let fileIcon = appState.appInfo.fileIcon[path]
        let iconImage = fileIcon.flatMap { $0.map(Image.init(nsImage:)) }
        let displaySize = formatByte(size: size).human

        HStack(alignment: .center, spacing: 15) {
            Button(action: {
                if !self.path.path.contains(".Trash") {
                    isSelected.toggle()
                }
            }) {
                EmptyView()
            }
            .buttonStyle(CircleCheckboxButtonStyle(isSelected: isSelected))
            .disabled(self.path.path.contains(".Trash"))

            if let appIcon = iconImage {
                appIcon
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center) {
                    Text(showLocalized(url: path))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                        .font(.title3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(path.lastPathComponent)
                        .overlay {
                            if isHovered {
                                VStack {
                                    Spacer()
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(
                                            ThemeColors.shared(for: colorScheme).primaryText
                                                .opacity(0.5)
                                        )
                                        .frame(height: 1.5)
                                        .offset(y: 3)
                                }
                            }
                        }

                    if isNested(path: path) {
                        InfoButton(
                            text: String(
                                localized:
                                    "Application file is nested within subdirectories. To prevent deleting incorrect folders, Pearcleaner will leave these alone. You may manually delete the remaining folders if required."
                            ))
                    }

                    if let imageView = folderImages(for: path.path) {
                        imageView
                    }

                    if ZombieFileStorage.shared.isPathAssociated(path) {
                        Image(systemName: "link")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 13)
                            .foregroundStyle(
                                ThemeColors.shared(for: colorScheme).primaryText.opacity(0.5))
                    }

                }

                path.path.pathWithArrows(
                    separatorColor: ThemeColors.shared(for: colorScheme).primaryText
                )
                .font(.footnote)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                .help(path.path)

            }
            .onTapGesture {
                NSWorkspace.shared.selectFile(
                    path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
            }
            .onHover { hovering in
                withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                    self.isHovered = hovering
                }
            }

            Spacer()

            Text(verbatim: "\(displaySize)")
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

        }
        .padding(.vertical, 8)
        .contextMenu {
            if path.pathExtension == "app" {
                Button("Open \(path.deletingPathExtension().lastPathComponent)") {
                    NSWorkspace.shared.open(path)
                }
                Divider()
            }
            Button("Copy Path") {
                copyToClipboard(text: path.path)
            }
            Button("View in Finder") {
                NSWorkspace.shared.selectFile(
                    path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
            }
            if ZombieFileStorage.shared.isPathAssociated(path) {
                Button("Unlink File") {
                    removeAssociation(path)
                }
            }
        }

    }
}
