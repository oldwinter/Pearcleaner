// Modified by oldwinter to verify installed apps and report recoverable orphan scan failures.
//
//  ZombieView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 2/26/24.
//

import Foundation
import SwiftUI
import AlinFoundation

private extension OrphanInventory.Issue {
    var message: String {
        switch self {
        case .application:
            return String(localized: "Orphan scan paused. An app could not be identified. Check the app, then refresh.")
        case .link:
            return String(localized: "Orphan scan paused. Check that the link target is available. Add it in Settings → Folders only if it’s an app folder. Then refresh.")
        case .folder:
            return String(localized: "Orphan scan paused. App folders could not be verified. Reconnect the drive or check Settings → Folders, then refresh.")
        case .empty:
            return String(localized: "Orphan scan paused. No apps were found. Check Settings → Folders, then refresh.")
        }
    }

    // A leaf name can help locate the item that needs attention. Never render
    // paths, multiline names or formatting controls from the file system.
    var itemName: String? {
        switch self {
        case .application(let name), .link(let name), .folder(let name?):
            let unsafe = CharacterSet.controlCharacters.union(.newlines)
            guard name.utf8.count <= 96, !name.trimmingCharacters(in: .whitespaces).isEmpty, !name.contains("/"),
                  name.rangeOfCharacter(from: unsafe) == nil else { return nil }
            return name
        case .folder(nil), .empty: return nil
        }
    }
}

struct ZombieView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var locations: Locations
    @EnvironmentObject var fsm: FolderSettingsManager
    @ObservedObject private var consoleManager = GlobalConsoleManager.shared
    @State private var showPop: Bool = false
    @State private var windowController = WindowManager()
    @AppStorage("settings.general.leftoverWarning") private var warning: Bool = false
    @State private var showAlert = false
    @AppStorage("settings.general.glass") private var glass: Bool = false
    @AppStorage("settings.sentinel.enable") private var sentinel: Bool = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    @AppStorage("settings.general.selectedSort") var selectedSort: SortOptionList = .name
    @AppStorage("settings.interface.zombieListViewMode") private var viewMode: FileListViewMode = .simple
    @AppStorage("settings.general.confirmAlert") private var confirmAlert: Bool = false
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @Environment(\.colorScheme) var colorScheme
    @State private var filter = FileReviewFilter()
    @State private var selectedZombieItemsLocal: Set<URL> = []
    @State private var sortedFiles: [URL] = []
    @State private var collapsedCategories: Set<FileCategory> = []
    @State private var infoSidebar: Bool = false
    @State private var lastRefreshDate: Date?
    @State private var scanState = OrphanScan(isRunning: false)
    @State private var inventoryIssue: OrphanInventory.Issue?
    @State private var currentSearcher: ReversePathsSearcher?

    private var fileReview: FileReview {
        let rules = addedExclusions
        // A confirmation can return before SwiftUI delivers the settings change.
        let files = rules.isEmpty ? sortedFiles : sortedFiles.filter { !excluded($0, by: rules) }
        return FileReview(files: canReviewResults ? files : [], sizes: appState.zombieFile.fileSize,
                          selected: selectedZombieItemsLocal, filter: filter, home: home)
    }

    private var inventoryFailed: Bool {
        inventoryIssue != nil || fsm.orphanReview.foldersChanged
    }

    private var inventoryMessage: String? {
        if scanState.revision == fsm.orphanReview.revision, let inventoryIssue { return inventoryIssue.message }
        if fsm.orphanReview.foldersChanged {
            return String(localized: "App folders changed. Refresh to verify installed apps.")
        }
        return fsm.orphanReview.pending ? String(localized: "Refresh to check whether previously excluded items can be shown.") : nil
    }

    private var canReviewResults: Bool {
        !inventoryFailed && scanState.revision == fsm.orphanReview.revision &&
            (!scanState.isRunning || currentSearcher != nil)
    }

    private var addedExclusions: [String] {
        scanState.addedExclusions(fsm.fileFolderPathsZ).map { $0.pearFormat() }
    }

    var body: some View {
        let review = fileReview
        VStack(alignment: .center) {
            ZStack {
                    FileReviewPane {
                        FileReviewHeader(
                            filter: $filter, review: review, lastRefresh: lastRefreshDate,
                            showMinimumSize: true, scanning: scanState.isRunning,
                            toggleMatches: { selectedZombieItemsLocal = fileReview.togglingMatches() },
                            expand: { collapsedCategories.subtract($0.map(categorizeFile)) }
                        )

                        if !scanState.isRunning, let message = inventoryMessage {
                            Text(message)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                            if scanState.revision == fsm.orphanReview.revision, let name = inventoryIssue?.itemName {
                                Text(verbatim: name).font(.caption).lineLimit(1).truncationMode(.middle)
                            }
                        }

                        if appState.zombieFile.fileSize.isEmpty && lastRefreshDate != nil && !scanState.isRunning && inventoryMessage == nil {
                            Text("No orphaned files found")
                                .font(.title2)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if review.matches.isEmpty && !scanState.isRunning && !appState.zombieFile.fileSize.isEmpty {
                            FileReviewEmptyView(filter: $filter, selectionEmpty: review.selected.isEmpty)
                        } else {
                            ScrollView() {
                                if viewMode == .simple {
                                    // Simple flat list view
                                    LazyVStack(spacing: 0) {
                                        ForEach(Array(review.matches.enumerated()), id: \.element) { index, file in
                                            if let fileSize = appState.zombieFile.fileSize[file] {
                                                VStack(spacing: 0) {
                                                    ZombieFileDetailsItem(
                                                        size: fileSize,
                                                        icon: appState.zombieFile.fileIcon[file].flatMap { $0.map(Image.init(nsImage:)) },
                                                        path: file,
                                                        isSelected: binding(for: file)
                                                    )

                                                    if index < review.matches.count - 1 {
                                                        Divider()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                } else {
                                    let categorizedZombieFiles = review.groups(sizes: appState.zombieFile.fileSize, collapsed: collapsedCategories)
                                    LazyVStack(spacing: 8) {
                                        ForEach(categorizedZombieFiles, id: \.category) { group in
                                            ZombieFileCategoryView(
                                                group: group,
                                                onToggleExpand: {
                                                    withAnimation(.easeInOut(duration: animationEnabled ? 0.2 : 0)) {
                                                        toggleZombieCategory(group.category)
                                                    }
                                                },
                                                onToggleSelection: {
                                                    selectedZombieItemsLocal = fileReview.togglingMatches(in: group.files)
                                                },
                                                fileItemBinding: binding(for:)
                                            )

                                            if group.category != categorizedZombieFiles.last?.category {
                                                Divider()
                                                    .padding(.vertical, 4)
                                            }
                                        }
                                    }
                                }
                            }
                            .scrollIndicators(scrollIndicators ? .automatic : .never)
                        }

                        if appState.trashError {
                            InfoButton(text: "A trash error has occurred, please open the debug window(⌘+D) to see what went wrong or try again", color: .orange, label: "View Error", warning: true, extraView: {
                                Button("View Debug Window") {
                                    windowController.open(with: ConsoleView(), width: 600, height: 400)
                                }
                            })
                            .onDisappear {
                                appState.trashError = false
                            }
                            .padding(.bottom)
                        }
                    } actions: {
                        if !selectedZombieItemsLocal.isEmpty {
                            HStack {
                                Spacer()

                                HStack(spacing: 10) {
                                    Menu {
                                        Button("Copy All Selected Paths (\(review.selected.count))") {
                                            let rules = addedExclusions
                                            guard appState.currentPage == .orphans, canReviewResults, !selectedZombieItemsLocal.isEmpty,
                                                  !selectedZombieItemsLocal.contains(where: { excluded($0, by: rules) }),
                                                  selectedZombieItemsLocal.isSubset(of: appState.zombieFile.fileSize.keys) else { return }
                                            copyToClipboard(text: fileReview.selectedPaths(home: home))
                                        }
                                        .accessibilityIdentifier("fileReview.copyPaths")
                                        Divider()
                                        Button("Exclude \(selectedZombieItemsLocal.count) Selected") {
                                            excludeAllSelectedItems()
                                        }
                                        .disabled(review.reviewedSelection == nil)
                                        .help("This will exclude selected items from future scans. Exclusion list can be edited from Settings > Folders tab or the sidebar in this view.")

                                        Menu("Link Selected to App") {
                                            ForEach(appState.sortedApps, id: \.id) { app in
                                                Button(app.appName) {
                                                    linkSelectedItemsToApp(app.path)
                                                }
                                            }
                                        }
                                        .disabled(review.reviewedSelection == nil)
                                        .help("Link all selected items to the chosen app and remove from orphan scans.")
                                    } label: {
                                        Text("Actions")
                                    }
                                    .buttonStyle(ControlGroupButtonStyle(
                                        foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                        shape: Capsule(style: .continuous),
                                        level: .primary,
                                        skipControlGroup: true
                                    ))

                                    Divider().frame(height: 10)

                                    Button {
                                        handleUninstallAction()
                                    } label: {
                                        Label {
                                            Text("Delete \(selectedZombieItemsLocal.count) Selected")
                                        } icon: {
                                            Image(systemName: "trash")
                                        }
                                    }
                                    .disabled(review.reviewedSelection == nil)
                                    .accessibilityIdentifier("fileReview.delete")
                                    .buttonStyle(ControlGroupButtonStyle(
                                        foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                        shape: Capsule(style: .continuous),
                                        level: .primary,
                                        skipControlGroup: true,
                                        disabled: review.reviewedSelection == nil
                                    ))
                                }
                                .controlGroup(Capsule(style: .continuous), level: .primary)

                                Spacer()
                            }
                        }
                    }
                    .opacity(infoSidebar ? 0.5 : 1)

                    ZombieSidebarView(
                        infoSidebar: $infoSidebar,
                        displaySizeTotal: formatByte(size: appState.zombieFile.totalSize).human,
                        selectedCount: selectedZombieItemsLocal.count,
                        totalCount: appState.zombieFile.fileSize.count,
                        fsm: fsm,
                        removeExclusion: removeExclusion
                    )
            }
            .animation(animationEnabled ? .spring(response: 0.35, dampingFraction: 0.8) : .none, value: infoSidebar)
            .transition(.opacity)
            .onAppear {
                updateSortedFiles()
            }
            .onChange(of: fsm.orphanReview.revision) { _ in
                applyExclusionChanges()
            }
            .onChange(of: fsm.fileFolderPathsZ) { _ in
                removeAddedExclusions()
            }
            .onChange(of: appState.zombieFile.fileSize) { _ in
                reconcileSelection()
                updateSortedFiles()
            }
            .sheet(isPresented: $showAlert, content: {
                    VStack(spacing: 10) {
                        Text("Important")
                            .font(.headline)
                        Divider()
                        Spacer()
                        Text("Orphaned file search is not 100% accurate as it doesn't have any uninstalled app bundles to check against for file exclusion. This does a best guess search for files/folders and excludes the ones that have overlap with your currently installed applications. Please confirm files marked for deletion really do belong to uninstalled applications.")
                            .font(.subheadline)
                        Spacer()
                        Button("Close") {
                            warning = true
                            showAlert = false
                            // Start the file scan after user acknowledges the warning
                            startFileScan()
                        }
                        .buttonStyle(SimpleButtonStyle(icon: "x.circle.fill", label: String(localized: "Close"), help: String(localized: "Dismiss")))
                        Spacer()
                    }
                    .padding(15)
                    .frame(width: 400, height: 250)
                    .background(GlassEffect(material: .hudWindow, blendingMode: .behindWindow))
                })
        }
        .onAppear {
            if !warning {
                showAlert = true
            } else {
                // Only trigger scan if warning has been acknowledged
                startFileScan()
            }
        }
        .onDisappear {
            invalidateSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ZombieViewShouldRefresh"))) { _ in
            // Refresh orphaned files search
            startSearch()
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            TahoeToolbarItem(placement: .navigation) {
                VStack(alignment: .leading){
                    Text("Orphaned Files").foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText).font(.title2).fontWeight(.bold)
                    Text("Remaining files and folders from previous applications")
                        .font(.callout).foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
            }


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

                if scanState.isRunning {
                    Button {
                        stopSearch()
                    } label: {
                        Label("Stop", systemImage: "stop.circle")
                    }
                } else {
                    Button {
                        startSearch()
                    } label: {
                        Label("Refresh", systemImage: "arrow.counterclockwise")
                    }
                }

                Button {
                    if GlobalConsoleManager.shared.showConsole {
                        GlobalConsoleManager.shared.showConsole.toggle()
                    }
                    infoSidebar.toggle()
                } label: {
                    Label("Info", systemImage: "sidebar.trailing")
                }
                .help("See details")


            }


        }

    }

    private func invalidateSearch(restarting: Bool = false) {
        inventoryIssue = nil
        // The last delivered batch can precede SwiftUI's change notification.
        reconcileSelection()
        let checkingInventory = currentSearcher == nil && fsm.orphanReview.pending
        scanState = OrphanScan(isRunning: restarting, revision: scanState.revision,
                               waiting: restarting || checkingInventory ? scanState.waiting : [])
        currentSearcher?.stop()
        currentSearcher = nil
    }

    private func excluded(_ file: URL, by rules: [String]) -> Bool {
        guard !rules.isEmpty else { return false }
        let path = file.standardizedFileURL.path.pearFormat()
        return rules.contains { path == $0 || path.contains($0) }
    }

    private func removeAddedExclusions() {
        let rules = addedExclusions
        guard !rules.isEmpty else { return }
        let rows = scanState.waiting.union(selectedZombieItemsLocal).union(appState.zombieFile.fileSize.keys)
        let stale = rows.filter { excluded($0, by: rules) }
        if !stale.isEmpty { removeFromResults(stale) }
    }

    private func reconcileSelection() {
        removeAddedExclusions()
        let restoring = currentSearcher != nil && scanState.revision == fsm.orphanReview.revision
        scanState.reconcile(&selectedZombieItemsLocal, sizes: appState.zombieFile.fileSize, restoring: restoring)
    }

    private func applyExclusionChanges() {
        let review = fsm.orphanReview
        guard scanState.revision != review.revision else { return }
        // Keep unrelated intent for the next explicit recheck, never for an old batch.
        invalidateSearch(restarting: review.pending)
        let waiting = review.foldersChanged ? [] : scanState.waiting
        scanState = OrphanScan(isRunning: false, revision: review.revision, waiting: waiting)
        if review.foldersChanged {
            selectedZombieItemsLocal.removeAll()
            appState.zombieFile = .empty
            lastRefreshDate = nil
            return
        }
        guard review.pending else { return }
        let keywords = review.removed.filter { !$0.hasPrefix("/") }.map { $0.pearFormat() }
        let stale = FileReview.cachedRows(forExclusions: review.removed, selected: selectedZombieItemsLocal.union(waiting),
                                          sizes: appState.zombieFile.fileSize, icons: appState.zombieFile.fileIcon) { path in
            guard !keywords.isEmpty else { return false }
            let normalized = path.pearFormat()
            return keywords.contains { normalized.contains($0) }
        }
        removeFromResults(stale)
    }

    private func startSearch() {
        guard appState.currentPage == .orphans else { return }
        applyExclusionChanges()
        invalidateSearch(restarting: true)
        let request = scanState.id
        lastRefreshDate = nil
        fsm.beginOrphanVerification(scanState.revision)
        scanState.prepareInventory(&selectedZombieItemsLocal, rechecking: fsm.orphanReview.pending)
        appState.zombieFile = .empty

        // The GUI list can be empty or partially loaded even on a later refresh.
        let folders = fsm.folderPaths
        let roots = Set(FolderSettingsManager.defaultAppPaths + folders)
        let userApps = FolderSettingsManager.userApplications
        Task { @MainActor in
            guard scanState.id == request else { return }
            let result = await Task.detached(priority: .utility) { () -> Result<OrphanInventory, OrphanInventory.Issue> in
                guard !folders.isEmpty, roots.allSatisfy({ path in
                    let parts = path.split(separator: "/")
                    return path.hasPrefix("/") && !parts.isEmpty && !parts.contains(".") && !parts.contains("..")
                }) else { return .failure(.folder(nil)) }
                do {
                    return .success(try OrphanInventory(roots: roots, userApplications: userApps))
                } catch let failure as OrphanInventory.Failure {
                    return .failure(failure.issue)
                } catch {
                    return .failure(.folder(nil))
                }
            }.value
            guard scanState.id == request, scanState.revision == fsm.orphanReview.revision else { return }
            guard appState.currentPage == .orphans else {
                invalidateSearch()
                return
            }
            switch result {
            case .failure(let issue):
                invalidateSearch()
                inventoryIssue = issue
            case .success(let inventory):
                scan(request, inventory: inventory)
            }
        }
    }

    private func scan(_ request: UUID, inventory: OrphanInventory) {
        GlobalConsoleManager.shared.appendOutput("Starting orphan file search...\n", source: CurrentPage.orphans.title)
        // Keep extra GUI metadata without matching every installed app twice per file.
        let installed = Dictionary(grouping: inventory.apps, by: \.formattedBundleId)
        let supplemental = appState.sortedApps.filter { app in
            let identity = OrphanAppIdentity(bundleID: app.bundleIdentifier, names: [app.appName], entitlements: app.entitlements)
            return !(installed[identity.formattedBundleId] ?? []).contains {
                identity.formattedNames.isSubset(of: $0.formattedNames) &&
                    Set(identity.formattedEntitlements).isSubset(of: $0.formattedEntitlements)
            }
        }
        removeAddedExclusions()
        scanState.exclusions = fsm.fileFolderPathsZ
        let searcher = ReversePathsSearcher(appState: appState, locations: locations, fsm: fsm,
                                            sortedApps: supplemental, inventory: inventory)
        fsm.orphanSearcher = searcher
        currentSearcher = searcher
        searcher.reversePathsSearch(usesAppProgress: false) {
            guard scanState.revision == fsm.orphanReview.revision, scanState.finish(request) else { return }
            reconcileSelection()
            scanState.waiting.removeAll()
            scanState.exclusions = fsm.fileFolderPathsZ
            currentSearcher = nil
            guard appState.currentPage == .orphans else { return }
            lastRefreshDate = Date()
            fsm.finishOrphanReview(scanState.revision)
            GlobalConsoleManager.shared.appendOutput("✓ Completed orphan file search\n", source: CurrentPage.orphans.title)
        }
    }

    private func stopSearch() {
        invalidateSearch()
        GlobalConsoleManager.shared.appendOutput("✓ Orphan search stopped\n", source: CurrentPage.orphans.title)
    }

    private func startFileScan() {
        applyExclusionChanges()
        removeAddedExclusions()
        guard !fsm.orphanReview.pending else { return }
        startSearch()
    }

    private func handleUninstallAction() {
        guard appState.currentPage == .orphans, let selection = fileReview.reviewedSelection else { return }
        let request = scanState.id
        showCustomAlert(enabled: confirmAlert, title: String(localized: "Warning"), message: String(localized: "Are you sure you want to remove these files?"), style: .warning, onOk: {
            Task { @MainActor in
                guard scanState.id == request, scanState.revision == fsm.orphanReview.revision,
                      appState.currentPage == .orphans, fileReview.reviewedSelection == selection else { return }
                GlobalConsoleManager.shared.appendOutput("Starting deletion of \(selectedZombieItemsLocal.count) orphaned file(s)...\n", source: CurrentPage.orphans.title)

                let selectedItemsArray = Array(selection)
                let bundleName = "Orphaned Files (\(selectedItemsArray.count))"

                let result = FileManagerUndo.shared.deleteFiles(at: selectedItemsArray, bundleName: bundleName,
                                                                reportTrashError: false)
                guard scanState.id == request, scanState.revision == fsm.orphanReview.revision,
                      appState.currentPage == .orphans else { return }
                guard result else {
                    appState.trashError = true
                    return
                }
                GlobalConsoleManager.shared.appendOutput("✓ Completed deletion of \(selectedItemsArray.count) orphaned file(s)\n", source: CurrentPage.orphans.title)

                removeFromResults(selection)
                if appState.zombieFile.fileSize.isEmpty {
                    filter = FileReviewFilter()
                    withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                        appState.currentView = .empty
                    }
                }
            }
        })
    }

    private func binding(for file: URL) -> Binding<Bool> {
        Binding(
            get: { selectedZombieItemsLocal.contains(file) },
            set: { isSelected in
                if isSelected {
                    guard fileReview.selectable.contains(file) else { return }
                    selectedZombieItemsLocal.insert(file)
                } else {
                    scanState.waiting.remove(file)
                    selectedZombieItemsLocal.remove(file)
                }
            }
        )
    }

    private func updateSortedFiles() {
        let sizes = appState.zombieFile.fileSize
        sortedFiles = sizes.sorted { left, right in
            switch selectedSort {
            case .name:
                return left.key.lastPathComponent.pearFormat() < right.key.lastPathComponent.pearFormat()
            case .size:
                return left.value > right.value
            case .path:
                return left.key.path.localizedCaseInsensitiveCompare(right.key.path) == .orderedAscending
            }
        }.map(\.key)
    }

    private func removeFromResults(_ selection: Set<URL>) {
        scanState.waiting.subtract(selection)
        selectedZombieItemsLocal.subtract(selection)
        appState.zombieFile.fileSize = appState.zombieFile.fileSize.filter { !selection.contains($0.key) }
        appState.zombieFile.fileIcon = appState.zombieFile.fileIcon.filter { !selection.contains($0.key) }
    }

    private func excludeAllSelectedItems() {
        guard appState.currentPage == .orphans, let selection = fileReview.reviewedSelection else { return }
        for path in selection {
            fsm.addPathZ(path.path)
        }
        removeFromResults(selection)
    }

    private func linkSelectedItemsToApp(_ appPath: URL) {
        guard appState.currentPage == .orphans, let selection = fileReview.reviewedSelection else { return }
        for path in selection {
            ZombieFileStorage.shared.addAssociation(appPath: appPath, zombieFilePath: path)
            fsm.addPathZ(path.path)
        }
        removeFromResults(selection)
    }

    private func removeExclusion(_ path: String) {
        guard appState.currentPage == .orphans, fsm.fileFolderPathsZ.contains(path) else { return }
        fsm.removePathZ(path)
        applyExclusionChanges()
        for (app, files) in ZombieFileStorage.shared.associatedFiles {
            for file in files where file.path == path {
                ZombieFileStorage.shared.removeAssociation(appPath: app, zombieFilePath: file)
            }
        }
    }

    // Helper function to toggle category expansion
    private func toggleZombieCategory(_ category: FileCategory) {
        if collapsedCategories.contains(category) {
            collapsedCategories.remove(category)
        } else {
            collapsedCategories.insert(category)
        }
    }
}

struct ZombieFileDetailsItem: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var fsm: FolderSettingsManager
    @Environment(\.colorScheme) var colorScheme
    @State private var isHovered = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    let size: Int64
    let icon: Image?
    let path: URL

    @Binding var isSelected: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 15) {
            // Selection checkbox
            Button(action: { isSelected.toggle() }) {
                EmptyView()
            }
            .buttonStyle(CircleCheckboxButtonStyle(isSelected: isSelected))
            .fileReviewCheckbox(path: path, isSelected: $isSelected)

            FileReviewDetails(icon: icon) {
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
                                            .fill(ThemeColors.shared(for: colorScheme).primaryText.opacity(0.5))
                                            .frame(height: 1.5)
                                            .offset(y: 3)
                                    }
                                }
                            }

                        if let imageView = folderImages(for: path.path) {
                            imageView
                        }
                    }

                    FileReviewPath(path: path.path)
                }
                .onTapGesture {
                    NSWorkspace.shared.selectFile(path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
                }
                .onHover { hovering in
                    withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                        self.isHovered = hovering
                    }
                }
            }

            Text(verbatim: "\(formatByte(size: size).human)")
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
                NSWorkspace.shared.selectFile(path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
            }
            Divider()
            Menu("Link To") {
                ForEach(appState.sortedApps, id: \.id) { app in
                    let isAssociated = ZombieFileStorage.shared.getAssociatedFiles(for: app.path).contains(path)

                    Button {
                        if isAssociated {
                            // Unlinking - remove association and unexclude
                            ZombieFileStorage.shared.removeAssociation(appPath: app.path, zombieFilePath: path)
                            fsm.removePathZ(path.path)
                        } else {
                            // Linking - add association and exclude (same as exclude button)
                            ZombieFileStorage.shared.addAssociation(appPath: app.path, zombieFilePath: path)
                            
                            // Run the same exclude code
                            fsm.addPathZ(path.path)
                            appState.zombieFile.fileSize.removeValue(forKey: path)
                            appState.zombieFile.fileIcon.removeValue(forKey: path)
                            
                            if isSelected {
                                isSelected = false
                            }
                        }
                    } label: {
                        HStack {
                            Text(app.appName)
                            if isAssociated {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            Button("Exclude") {
                fsm.addPathZ(path.path)
                appState.zombieFile.fileSize.removeValue(forKey: path)
                appState.zombieFile.fileIcon.removeValue(forKey: path)
                if isSelected {
                    isSelected = false
                }
            }
            .help("This adds the file/folder to the Exclusions list. Edit the exclusions list from Settings > Folders tab")
        }
    }
}

