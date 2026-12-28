// Modified by oldwinter to review filtered selections and copy selected paths locally.
//
//  ZombieView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 2/26/24.
//

import Foundation
import SwiftUI
import AlinFoundation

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
    @State private var isRefreshing: Bool = false
    @State private var currentSearcher: ReversePathsSearcher?

    private var fileReview: FileReview {
        FileReview(files: sortedFiles, sizes: appState.zombieFile.fileSize,
                   selected: selectedZombieItemsLocal, filter: filter, home: home)
    }

    var body: some View {
        let review = fileReview
        VStack(alignment: .center) {
            ZStack {
                    VStack(spacing: 0) {

                        FileReviewHeader(
                            filter: $filter, review: review, lastRefresh: lastRefreshDate,
                            showMinimumSize: true, scanning: appState.showProgress,
                            toggleMatches: { selectedZombieItemsLocal = fileReview.togglingMatches() },
                            expandAll: { collapsedCategories.removeAll() }
                        )

                        if appState.zombieFile.fileSize.isEmpty && !appState.showProgress {
                            Text("No orphaned files found")
                                .font(.title2)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if review.matches.isEmpty && !appState.showProgress {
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
                    }
                    .opacity(infoSidebar ? 0.5 : 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 20)
                    .safeAreaInset(edge: .bottom) {
                        if !selectedZombieItemsLocal.isEmpty {
                            HStack {
                                Spacer()

                                HStack(spacing: 10) {
                                    Menu {
                                        Button("Copy All Selected Paths (\(review.selected.count))") {
                                            guard appState.currentPage == .orphans, !selectedZombieItemsLocal.isEmpty else { return }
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
                            .padding([.horizontal, .bottom])
                        }
                    }

                    ZombieSidebarView(
                        infoSidebar: $infoSidebar,
                        displaySizeTotal: formatByte(size: appState.zombieFile.totalSize).human,
                        selectedCount: selectedZombieItemsLocal.count,
                        totalCount: appState.zombieFile.fileSize.count,
                        fsm: fsm,
                        onRestoreFile: restoreFileToZombieList
                    )
            }
            .animation(animationEnabled ? .spring(response: 0.35, dampingFraction: 0.8) : .none, value: infoSidebar)
            .transition(.opacity)
            .onAppear {
                updateSortedFiles()
                if lastRefreshDate == nil {
                    lastRefreshDate = Date()
                }
            }
            .onChange(of: appState.zombieFile.fileSize) { _ in
                selectedZombieItemsLocal.formIntersection(appState.zombieFile.fileSize.keys)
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

                if appState.showProgress {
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

    private func startSearch() {
        GlobalConsoleManager.shared.appendOutput("Starting orphan file search...\n", source: CurrentPage.orphans.title)
        updateOnMain {
            appState.zombieFile = .empty
            appState.showProgress = true
            selectedZombieItemsLocal.removeAll()

            let searcher = ReversePathsSearcher(appState: appState, locations: locations, fsm: fsm, sortedApps: appState.sortedApps, streamingMode: true)
            currentSearcher = searcher

            searcher.reversePathsSearch {
                updateOnMain {
                    self.lastRefreshDate = Date()
                    self.currentSearcher = nil
                    GlobalConsoleManager.shared.appendOutput("✓ Completed orphan file search\n", source: CurrentPage.orphans.title)
                }
            }
        }
    }

    private func stopSearch() {
        GlobalConsoleManager.shared.appendOutput("Stopping orphan search...\n", source: CurrentPage.orphans.title)
        currentSearcher?.stop()
        updateOnMain {
            appState.showProgress = false
            currentSearcher = nil
            GlobalConsoleManager.shared.appendOutput("✓ Orphan search stopped\n", source: CurrentPage.orphans.title)
        }
    }

    private func startFileScan() {
        startSearch()
    }

    private func handleUninstallAction() {
        guard appState.currentPage == .orphans, let selection = fileReview.reviewedSelection else { return }
        showCustomAlert(enabled: confirmAlert, title: String(localized: "Warning"), message: String(localized: "Are you sure you want to remove these files?"), style: .warning, onOk: {
            Task {
                guard appState.currentPage == .orphans, fileReview.reviewedSelection == selection else { return }
                GlobalConsoleManager.shared.appendOutput("Starting deletion of \(selectedZombieItemsLocal.count) orphaned file(s)...\n", source: CurrentPage.orphans.title)

                let selectedItemsArray = Array(selection)
                let bundleName = "Orphaned Files (\(selectedItemsArray.count))"

                let result = FileManagerUndo.shared.deleteFiles(at: selectedItemsArray, bundleName: bundleName)
                if result {
                    GlobalConsoleManager.shared.appendOutput("✓ Completed deletion of \(selectedItemsArray.count) orphaned file(s)\n", source: CurrentPage.orphans.title)

                    removeFromResults(selection)
                    if appState.zombieFile.fileSize.isEmpty {
                        filter = FileReviewFilter()
                        withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                            appState.currentView = .empty
                        }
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
                    guard fileReview.matches.contains(file) else { return }
                    selectedZombieItemsLocal.insert(file)
                } else {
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

    private func restoreFileToZombieList(_ fileURL: URL) {
        // Add back to zombie file data if it exists
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let fileSize = getFileSize(path: fileURL) {
                appState.zombieFile.fileSize[fileURL] = fileSize
                appState.zombieFile.fileIcon[fileURL] = getFileIcon(for: fileURL)
            }
        }
    }

    private func getFileSize(path: URL) -> Int64? {
        do {
            let resourceValues = try path.resourceValues(forKeys: [.fileSizeKey])
            return Int64(resourceValues.fileSize ?? 0)
        } catch {
            return nil
        }
    }

    private func getFileIcon(for url: URL) -> NSImage? {
        return NSWorkspace.shared.icon(forFile: url.path)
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

            if let appIcon = icon {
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

                path.path.pathWithArrows(separatorColor: ThemeColors.shared(for: colorScheme).primaryText)
                    .font(.footnote)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    .help(path.path)
            }
            .onTapGesture {
                NSWorkspace.shared.selectFile(path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
            }
            .onHover { hovering in
                withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                    self.isHovered = hovering
                }
            }

            Spacer()

            Text(verbatim: "\(formatByte(size: size).human)")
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

