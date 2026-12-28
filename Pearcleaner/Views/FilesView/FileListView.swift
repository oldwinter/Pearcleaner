// Modified by oldwinter to review the complete selection across filters.
//
//  FileListView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 7/31/25.
//

import AlinFoundation
import Foundation
import SwiftUI

enum FileListViewMode: String {
    case simple = "Simple"
    case categorized = "Categorized"
}

struct FileListView: View {
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) var colorScheme
    @Binding var infoSidebar: Bool
    let viewMode: FileListViewMode
    @Binding var filter: FileReviewFilter
    let review: FileReview
    @State private var lastRefreshDate: Date?
    @State private var collapsedCategories: Set<FileCategory> = []
    let locations: Locations
    let windowController: WindowManager
    let handleUninstallAction: () -> Void
    let totalSelectedSize: String
    let updateSortedFiles: () -> Void
    let removeSingleZombieAssociation: (URL) -> Void
    let removePath: (URL) -> Void

    var body: some View {
        let filteredFiles = review.matches
        VStack(spacing: 0) {
            if appState.appInfo.fileSize.keys.count == 0 && !appState.isBrewCleanupInProgress {
                VStack {
                    Spacer()
                    Text(appState.externalMode ? "Sentinel Monitor found no other files to remove" : "There are no files to remove")
                        .font(.title2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if appState.isBrewCleanupInProgress && appState.appInfo.fileSize.keys.count == 0 {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Running homebrew cleanup")
                            .font(.title2)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {

                    FileReviewHeader(
                        filter: $filter, review: review, lastRefresh: lastRefreshDate,
                        toggleMatches: { appState.selectedItems = review.togglingMatches() },
                        expandAll: { collapsedCategories.removeAll() }
                    )

                    // File list (simple or categorized based on viewMode)
                    ScrollView {
                        if filteredFiles.isEmpty {
                            FileReviewEmptyView(filter: $filter, selectionEmpty: review.selected.isEmpty)
                                .padding(.vertical, 40)
                        } else if viewMode == .simple {
                            // Simple flat list view
                            LazyVStack(spacing: 0) {
                                ForEach(Array(filteredFiles.enumerated()), id: \.element) { index, path in
                                    VStack(spacing: 0) {
                                        FileDetailsItem(
                                            path: path,
                                            removeAssociation: removeSingleZombieAssociation,
                                            isSelected: binding(for: path)
                                        )

                                        if index < filteredFiles.count - 1 {
                                            Divider()
                                        }
                                    }
                                }
                            }
                        } else {
                            let categorizedFiles = review.groups(sizes: appState.appInfo.fileSize, collapsed: collapsedCategories)
                            LazyVStack(spacing: 8) {
                                ForEach(categorizedFiles, id: \.category) { group in
                                    FileCategoryView(
                                        group: group,
                                        onToggleExpand: {
                                            withAnimation(.easeInOut(duration: animationEnabled ? 0.2 : 0)) {
                                                toggleCategory(group.category)
                                            }
                                        },
                                        onToggleSelection: {
                                            appState.selectedItems = review.togglingMatches(in: group.files)
                                        },
                                        fileItemBinding: binding(for:),
                                        removeAssociation: removeSingleZombieAssociation
                                    )

                                    if group.category != categorizedFiles.last?.category {
                                        Divider()
                                            .padding(.vertical, 4)
                                    }
                                }
                            }
                        }
                    }
                    .scrollIndicators(scrollIndicators ? .automatic : .never)
                    .onAppear {
                        updateSortedFiles()
                        if lastRefreshDate == nil {
                            lastRefreshDate = Date()
                        }
                    }
                    .onChange(of: appState.showProgress) { isShowing in
                        // When scan completes (showProgress becomes false), update refresh date
                        if !isShowing && appState.appInfo.fileSize.keys.count > 0 {
                            lastRefreshDate = Date()
                        }
                    }

                    if appState.trashError {
                        HStack {
                            Spacer()
                            InfoButton(
                                text:
                                    "A trash error has occurred, please open the debug window(⌘+D) to see what went wrong or try again",
                                color: .orange, label: "View Error", warning: true,
                                extraView: {
                                    Button("View Debug Window") {
                                        windowController.open(
                                            with: ConsoleView(), width: 600, height: 400)
                                    }
                                }
                            )
                            .onDisappear {
                                appState.trashError = false
                            }
                            .padding(.bottom)
                        }

                    }
                }
                .opacity(infoSidebar ? 0.5 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 20)
                .safeAreaInset(edge: .bottom) {
                    if !review.selected.isEmpty {
                        HStack {
                            Spacer()

                            HStack(spacing: 10) {
                                Button {
                                    handleUninstallAction()
                                } label: {
                                    Label {
                                        Text("Delete \(totalSelectedSize)")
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
            }

            if !appState.externalPaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: scrollIndicators) {
                    HStack(spacing: 10) {
                        ForEach(appState.externalPaths, id: \.self) { path in
                            HStack(spacing: 5) {
                                Button(path.deletingPathExtension().lastPathComponent) {
                                    let newApp = AppInfoFetcher.getAppInfo(atPath: path)!
                                    updateOnMain {
                                        appState.appInfo = newApp
                                    }
                                    showAppInFiles(
                                        appInfo: newApp, appState: appState, locations: locations)
                                }
                                .buttonStyle(.link)
                                Button {
                                    removePath(path)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.plain)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding()
            }
        }
        .focusedSceneValue(\.reviewedAppFiles, review.reviewedSelection)
    }

    // Helper function to create binding for individual files
    private func binding(for file: URL) -> Binding<Bool> {
        Binding<Bool>(
            get: { appState.selectedItems.contains(file) },
            set: { isSelected in
                if isSelected {
                    guard review.matches.contains(file) else { return }
                    appState.selectedItems.insert(file)
                } else {
                    appState.selectedItems.remove(file)
                }
            }
        )
    }

    // Helper function to toggle category expansion
    private func toggleCategory(_ category: FileCategory) {
        if collapsedCategories.contains(category) {
            collapsedCategories.remove(category)
        } else {
            collapsedCategories.insert(category)
        }
    }
}
