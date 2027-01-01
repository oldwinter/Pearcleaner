// Modified by oldwinter to remove exclusions without inserting unchecked files.
//
//  ZombieSidebarView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 8/9/25.
//

import Foundation
import SwiftUI
import AlinFoundation


// Main zombie sidebar view
struct ZombieSidebarView: View {
    @Binding var infoSidebar: Bool
    let displaySizeTotal: String
    let selectedCount: Int
    let totalCount: Int
    @ObservedObject var fsm: FolderSettingsManager
    let removeExclusion: (String) -> Void
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        if infoSidebar {
            HStack {
                Spacer()

                VStack(alignment: .leading, spacing: 12) {
                    ZombieSizeInfoSection(displaySizeTotal: displaySizeTotal, selectedCount: selectedCount, totalCount: totalCount)
                    Divider()
                    ZombieExcludedPathsSection(fsm: fsm, removeExclusion: removeExclusion)
                    Spacer()
                    ZombieSidebarFooter()
                }
                .padding()
                .frame(width: 280)
                .ifGlassSidebar()
                .padding([.trailing, .bottom], 20)
            }
            .background(.black.opacity(0.00000000001))
            .transition(.move(edge: .trailing))
            .onTapGesture {
                infoSidebar = false
            }
        }
    }
}

// Size info component
struct ZombieSizeInfoSection: View {
    let displaySizeTotal: String
    let selectedCount: Int
    let totalCount: Int
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text("Total Size:")
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                Spacer()
                Text(displaySizeTotal)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
            }

            HStack(spacing: 0) {
                Text("Selected Items:")
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                Spacer()
                Text(verbatim: "\(selectedCount) / \(totalCount)")
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }
        }
    }
}

// Excluded paths section component
struct ZombieExcludedPathsSection: View {
    @ObservedObject var fsm: FolderSettingsManager
    let removeExclusion: (String) -> Void
    @Environment(\.colorScheme) var colorScheme
    
    private var sortedExcludedPaths: [String] {
        fsm.fileFolderPathsZ.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Excluded Paths")
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

            if fsm.fileFolderPathsZ.isEmpty {
                Text("No paths excluded or linked to an app")
                    .font(.caption)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    .italic()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(sortedExcludedPaths, id: \.self) { path in
                            ZombieExcludedPathRow(path: path, removeExclusion: removeExclusion)
                        }
                    }
                }
            }
        }
    }
}

// Individual excluded path row component
struct ZombieExcludedPathRow: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) var colorScheme
    let path: String
    let removeExclusion: (String) -> Void
    @State private var isHovered = false
    
    private var associationInfo: (isAssociated: Bool, appName: String?) {
        for (appPath, associatedFiles) in ZombieFileStorage.shared.associatedFiles {
            if associatedFiles.contains(where: { $0.path == path }) {
                // File is associated, now get the app name
                let appName = appState.sortedApps.first(where: { $0.path == appPath })?.appName
                ?? appPath.lastPathComponent.replacingOccurrences(of: ".app", with: "")
                return (true, appName)
            }
        }
        return (false, nil)
    }

    var body: some View {
        HStack {
            HStack(spacing: 4) {

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text((path as NSString).lastPathComponent)
                            .font(.caption)
                            .lineLimit(1)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                        // Show link icon if this path is associated
                        if associationInfo.isAssociated {
                            Image(systemName: "link")
                                .font(.caption2)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                        }

                        // Show associated app name in parentheses
                        if let appName = associationInfo.appName {
                            Text(verbatim: "(\(appName))")
                                .font(.caption2)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .onHover { hovered in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isHovered = hovered
                        }
                    }
                    
                    if isHovered {
                        Text(path)
                            .font(.caption2)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                            .lineLimit(nil)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
            
            Spacer()
            
            Button {
                removeExclusion(path)
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help(associationInfo.isAssociated ? "Remove association and exclusion" : "Remove from exclusion list")
        }
        .padding(8)
        .background(ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.1))
        .cornerRadius(6)
    }
}

// Footer component
struct ZombieSidebarFooter: View {
    var body: some View {
        @Environment(\.colorScheme) var colorScheme
        HStack {
            Text("Click to dismiss")
                .font(.caption)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Spacer()
        }
    }
}
