// Modified by oldwinter to tie removal, delayed package sync and queue updates to the reviewed app.
//  Modified by oldwinter for the unofficial build to leave existing Sentinel processes alone.
//
//  FilesView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 11/1/23.
//

import AlinFoundation
import Combine
import Foundation
import SwiftUI

struct FilesView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var fsm: FolderSettingsManager
    @EnvironmentObject var locations: Locations
    @State private var showPop: Bool = false
    @State private var windowController = WindowManager()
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
    @State private var reviewedTarget: HomebrewController.FileTarget?

    @State private var filter = FileReviewFilter()

    private var fileReview: FileReview {
        FileReview(files: sortedFiles, sizes: appState.appInfo.fileSize, selected: appState.selectedItems,
                   filter: filter, home: home)
    }

    var body: some View {
        let review = fileReview
        let displaySizeTotal = formatByte(size: appState.appInfo.totalSize).human

        VStack(alignment: .center) {
            if appState.showProgress {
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
                        infoSidebar: $infoSidebar,
                        viewMode: viewMode,
                        filter: $filter,
                        review: review,
                        locations: locations,
                        windowController: windowController,
                        handleUninstallAction: handleUninstallAction,
                        totalSelectedSize: formatByte(size: review.selectedBytes).human,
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
        .onChange(of: appState.appInfo.fileSize) { sizes in
            guard !appState.showProgress else { return }
            appState.selectedItems.formIntersection(sizes.keys)
            updateSortedFiles()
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
        .onReceive(reviewChanges) { reviewTarget(for: $0) }
        .onAppear {
            reviewTarget()
            if !warning {
                showAlert = true
            }
            if showSidebarOnLoad {
                infoSidebar = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FileSearchViewShouldRefresh"))) { _ in
            // Refresh current app's files
            if !appState.appInfo.bundleIdentifier.isEmpty {
                let currentAppInfo = appState.appInfo
                showAppInFiles(appInfo: currentAppInfo, appState: appState, locations: locations)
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

    private func reviewTarget() {
        reviewTarget(for: appState.appInfo)
    }

    // A refresh publishes empty and then the same ID in one render pass.
    // Adoption can keep both ID and path. Ignore ordinary size/icon updates.
    private var reviewChanges: AnyPublisher<AppInfo, Never> {
        appState.$appInfo.removeDuplicates {
            $0.id == $1.id && $0.path == $1.path && $0.cask == $1.cask
        }.dropFirst().eraseToAnyPublisher()
    }

    private func reviewTarget(for app: AppInfo) {
        reviewedTarget = app.appName.isEmpty && app.bundleIdentifier.isEmpty ? nil : HomebrewController.shared.fileTarget(for: app)
    }

    // Function to handle the uninstall action
    private func handleUninstallAction() {
        let appPath = appState.appInfo.path
        let appID = appState.appInfo.id
        func isCurrentApp() -> Bool {
            appState.currentPage == .applications && appState.currentView == .files &&
                appState.appInfo.id == appID && appState.appInfo.path == appPath
        }
        func reviewedRemoval() -> FileReview.Removal? {
            guard isCurrentApp() else { return nil }
            return fileReview.removal(for: appPath, wrapped: appState.appInfo.wrapped)
        }
        guard let removal = reviewedRemoval() else { return }
        // Dragged or deep-linked bundles can bypass the application list's name filter.
        guard appState.appInfo.bundleIdentifier != Bundle.main.bundleIdentifier else {
            printOS("Cannot uninstall Pearcleaner with this build.")
            return
        }
        let app = appState.appInfo
        let selectedPath = app.path
        let reviewedItems = appState.selectedItems
        let selectedBundles = HomebrewController.removalPaths(for: app).intersection(reviewedItems.map(\.brewBundleURL))
        let removesBundle = !selectedBundles.isEmpty
        let filesOnly = removesBundle && reviewedTarget?.legacy != nil
        let transfer = moveFilesToTrash
        func sameSelection() -> Bool {
            let current = appState.appInfo
            return current.id == app.id && current.path == app.path && current.cask == app.cask &&
                current.wrapped == app.wrapped && appState.selectedItems == reviewedItems &&
                (!filesOnly || (!brew && current.bundleIdentifier == app.bundleIdentifier && current.appVersion == app.appVersion))
        }
        func changed() {
            GlobalConsoleManager.shared.appendOutput("✗ \(app.appName) — " + String(localized: "The installation changed or could not be verified. Refresh before retrying.") + "\n",
                                                         source: CurrentPage.applications.title)
        }
        let fileClaim = removesBundle ? reviewedTarget.map {
            HomebrewController.FileRemoval(target: $0, selectedBundles: selectedBundles)
        } : nil
        if (brew && filesOnly) || (removesBundle && fileClaim == nil && app.cask != nil) {
            GlobalConsoleManager.shared.appendOutput("✗ \(app.appName) — Could not verify the Homebrew receipt or app link for this action. No files were moved.\n",
                                                     source: CurrentPage.applications.title)
            return
        }
        if removesBundle, fileClaim == nil || fileClaim?.target != HomebrewController.shared.fileTarget(for: app) {
            return changed()
        }
        let selectedCask = brew ? fileClaim?.target.installation : nil
        showCustomAlert(
            enabled: confirmAlert, title: String(localized: "Warning"),
            message: String(localized: "Are you sure you want to remove these files?"),
            style: .warning,
            onOk: {
                Task { @MainActor in
                    guard reviewedRemoval() == removal else { return }
                    GlobalConsoleManager.shared.appendOutput("Starting deletion for \(appState.appInfo.appName)...\n", source: CurrentPage.applications.title)

                    guard sameSelection(), fileClaim?.begin() != false else { return changed() }
                    defer { fileClaim?.finish() }
                    guard await fileClaim?.matches(app) != false, sameSelection() else { return changed() }

                    // Record the result for this confirmation only. A successful
                    // batch can still have skipped the selected application.
                    var moved = false
                    @MainActor func moveFilesToTrash(appState: AppState, at paths: [URL]) -> Bool {
                        guard Set(paths) == reviewedItems else { return false }
                        moved = transfer(appState, paths) && fileClaim?.moved != false
                        return moved
                    }

                    // Kill the app before proceeding
                    await killApp(appId: appState.appInfo.bundleIdentifier)
                    guard await fileClaim?.matches(app) != false, sameSelection() else { return changed() }

                    guard reviewedRemoval() == removal else { return }
                    // Trash the files
                    switch removal.moveToTrash(
                        exists: { FileManager.default.fileExists(atPath: $0.path) },
                        move: { moveFilesToTrash(appState: appState, at: Array($0)) },
                        isCurrent: isCurrentApp
                    ) {
                    case .superseded: return
                    case .moved: break
                    case .failed:
                        printOS("Could not confirm removal of the selected files.")
                        appState.trashError = true
                        return
                    }

                    updateOnMain {
                        guard isCurrentApp() else { return }
                        // Remove selected items from app's file list
                        guard moved else { return }
                        appState.appInfo.fileSize = appState.appInfo.fileSize.filter {
                            !removal.files.contains($0.key)
                        }
                        appState.appInfo.fileIcon = appState.appInfo.fileIcon.filter {
                            !removal.files.contains($0.key)
                        }
                        appState.selectedItems.subtract(removal.files)
                        updateSortedFiles()
                    }
                    guard moved else {
                        appState.trashError = true
                        return
                    }

                    let appWasRemoved = removal.bundle != nil
                    let isInTrash = FileReview.isInTrash(appPath)
                    if appWasRemoved {
                        await removeApp(appState: appState, withPath: appPath)
                        guard isCurrentApp() else { return }
                        GlobalConsoleManager.shared.appendOutput("✓ Completed full deletion for \(appState.appInfo.appName)\n", source: CurrentPage.applications.title)
                    } else {
                        GlobalConsoleManager.shared.appendOutput("✓ Completed partial deletion for \(appState.appInfo.appName)\n", source: CurrentPage.applications.title)
                    }

                    // Process the next app if in external mode
                    await HomebrewController.$removingFiles.withValue(fileClaim) {
                        await processNextExternalApp(
                            appWasRemoved: appWasRemoved, isInTrash: isInTrash,
                            selectedCask: appState.appInfo.path == selectedPath ? selectedCask : nil)
                    }

                }
            })
    }

    // Helper function to process the next external app
    private func processNextExternalApp(appWasRemoved: Bool, isInTrash: Bool, selectedCask: HomebrewInstallation?) async {
        // Store the current app path before any removal
        let currentAppPath = appState.appInfo.path

        // A request for leftovers can advance the queue but cannot authorize a cask uninstall.
        guard appWasRemoved, !isInTrash else {
            finishExternalApp(at: currentAppPath, appWasRemoved: false)
            return
        }

        // Check if the current app requires brew cleanup (Is brew cleanup enabled, was main app bundle removed or was main bundle in Trash)
        if brew && appWasRemoved && !isInTrash, let selectedCask {
            let caskName = selectedCask.id.fullName
            // Set flag to show progress indicator
            // Retire the moved entry now. The asynchronous command works on a
            // snapshot, so it can never remove a later drop at the same path.
            let owner = self.appState
            let appID = owner.appInfo.id
            let source = owner.appInfo.cask
            let appState = FileCleanup(paths: owner.externalPaths) { owner.isBrewCleanupInProgress = $0 }
            if let index = owner.externalPaths.firstIndex(of: currentAppPath) {
                owner.externalPaths.remove(at: index)
            }
            // A refresh can publish empty then the same ID within one render pass.
            let observation = owner.$appInfo.sink { [weak appState] app in
                if app.id != appID || app.path != currentAppPath || app.cask != source {
                    appState?.isBrewCleanupInProgress = false
                }
            }
            @MainActor func processRemainingApps(appWasRemoved: Bool) async {
                defer { observation.cancel() }
                guard owner.currentPage == .applications, owner.currentView == .files,
                      owner.appInfo.id == appID, owner.appInfo.path == currentAppPath,
                      appState.canAdvance(owner.externalPaths, removed: currentAppPath) else { return }
                await self.processRemainingApps(appWasRemoved: appWasRemoved)
            }

            updateOnMain {
                appState.isBrewCleanupInProgress = true
            }

            // Run Homebrew cleanup and WAIT for it to complete
            do {
                try await HomebrewUninstaller.shared.uninstallPackage(
                    name: caskName,
                    cask: true,
                    zap: false, selected: selectedCask
                )
            } catch {
                let detail = homebrewErrorDetail(error)
                GlobalConsoleManager.shared.appendOutput(
                    "✗ Homebrew — \(caskName): \(detail)\n", source: CurrentPage.applications.title
                )
                printOS("Homebrew cleanup failed for \(caskName): \(detail)")
            }

            // Remove the CURRENT app from the queue (not necessarily the first)
            await MainActor.run {
                if let index = appState.externalPaths.firstIndex(of: currentAppPath) {
                    appState.externalPaths.remove(at: index)
                }
            }

            // Process remaining apps (transitions UI state)
            await processRemainingApps(appWasRemoved: appWasRemoved)

            // Clear progress flag AFTER UI has transitioned
            await MainActor.run {
                appState.isBrewCleanupInProgress = false
            }
            return
        }

        finishExternalApp(at: currentAppPath, appWasRemoved: appWasRemoved)
    }

    private func finishExternalApp(at currentAppPath: URL, appWasRemoved: Bool) {
        let appID = appState.appInfo.id
        if let index = appState.externalPaths.firstIndex(of: currentAppPath) {
            appState.externalPaths.remove(at: index)
        }

        // Continue processing remaining apps
        Task { @MainActor in
            guard appState.currentPage == .applications, appState.currentView == .files,
                  appState.appInfo.id == appID, appState.appInfo.path == currentAppPath else { return }
            await processRemainingApps(appWasRemoved: appWasRemoved)
        }
    }

    // Helper function to process remaining apps after current app is done
    private func processRemainingApps(appWasRemoved: Bool) async {
        // Check if there are more paths to process
        if !appState.externalPaths.isEmpty {
            // Get the next path
            if let nextPath = appState.externalPaths.first {
                // Load the next app's info
                if let nextApp = AppInfoFetcher.getAppInfo(atPath: nextPath) {
                    updateOnMain {
                        appState.appInfo = nextApp
                    }
                    showAppInFiles(appInfo: nextApp, appState: appState, locations: locations)
                }
            }
        } else {
            // All external apps processed
            if appWasRemoved {
                updateOnMain {
                    appState.appInfo = .empty
                    withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                        appState.currentView = .empty
                    }
                }
            }

            // Handle oneshot mode termination (only when launched externally for a single app)
            if oneShotMode && appState.externalMode && !appState.multiMode {
                updateOnMain {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    // Function to remove a path from externalPaths and update appInfo if necessary
    private func removePath(_ path: URL) {
        if let index = appState.externalPaths.firstIndex(of: path) {
            appState.externalPaths.remove(at: index)
            // Check if the removed path matches the current appInfo
            if appState.appInfo.path == path {
                // If there are more items in externalPaths, set appInfo to the next app
                if let nextPath = appState.externalPaths.first {
                    let nextApp = AppInfoFetcher.getAppInfo(atPath: nextPath)!
                    updateOnMain {
                        appState.appInfo = nextApp
                    }
                    showAppInFiles(appInfo: nextApp, appState: appState, locations: locations)
                } else {
                    // If no more items are left, set appInfo to .empty and change page to default view
                    updateOnMain {
                        appState.appInfo = .empty
                        withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                            appState.currentView = .empty
                        }
                    }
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
            var associatedFiles = ZombieFileStorage.shared.getAssociatedFiles(
                for: appState.appInfo.path)

            // Remove only the specified path
            associatedFiles.removeAll { $0 == path }

            // Update app info storage
            appState.appInfo.fileSize.removeValue(forKey: path)
            appState.appInfo.fileIcon.removeValue(forKey: path)

            // Update sorted list
            sortedFiles.removeAll { $0 == path }

            // Update selected items
            appState.selectedItems.remove(path)

            // Update stored associations
            if associatedFiles.isEmpty {
                ZombieFileStorage.shared.clearAssociations(for: appState.appInfo.path)
            } else {
                ZombieFileStorage.shared.associatedFiles[appState.appInfo.path] = associatedFiles
            }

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
            Button(action: { isSelected.toggle() }) {
                EmptyView()
            }
            .buttonStyle(CircleCheckboxButtonStyle(isSelected: isSelected))
            .fileReviewCheckbox(path: path, isSelected: $isSelected)

            FileReviewDetails(icon: iconImage) {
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

                    FileReviewPath(path: path.path)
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
            }

            Text(verbatim: "\(displaySize)")
                .fixedSize()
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
