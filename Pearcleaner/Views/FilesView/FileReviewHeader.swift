// Added by oldwinter for the unofficial maintenance fork.

import SwiftUI

private struct ReviewedAppFilesKey: FocusedValueKey {
    typealias Value = Set<URL>
}

extension FocusedValues {
    var reviewedAppFiles: Set<URL>? {
        get { self[ReviewedAppFilesKey.self] }
        set { self[ReviewedAppFilesKey.self] = newValue }
    }
}

// The scroll view must end above the actions, even when its document only just fits.
struct FileReviewPane<Content: View, Actions: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            content
            actions
                .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
    }
}

struct FileReviewHeader: View {
    @Binding var filter: FileReviewFilter
    let review: FileReview
    let lastRefresh: Date?
    var showMinimumSize = false
    var scanning = false
    let toggleMatches: () -> Void
    let expand: (Set<URL>) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    searchField().frame(idealWidth: 245)
                    filterControls
                }
                if showMinimumSize {
                    VStack(alignment: .leading, spacing: 4) {
                        searchField()
                        HStack { filterControls }
                    }
                } else {
                    HStack {
                        searchField(compact: true)
                        Toggle(isOn: selectedOnlyBinding) {
                            Image(systemName: "checkmark.circle")
                        }
                        .toggleStyle(.button)
                        .help("Selected Only")
                        .accessibilityLabel("Selected Only")
                        .accessibilityIdentifier("fileReview.selectedOnly")
                    }
                }
            }
            .controlSize(.small)

            ViewThatFits(in: .horizontal) {
                HStack {
                    matchControls
                    summary
                    Spacer(minLength: 0)
                    scanStatus
                }
                HStack {
                    matchControls
                    summary
                    Spacer(minLength: 0)
                    if scanning {
                        ProgressView("Scanning...").labelsHidden().controlSize(.mini)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        matchControls
                        Spacer(minLength: 0)
                    }
                    summary
                    if scanning {
                        HStack { scanStatus }
                    }
                }
            }
            .font(.caption)
            .monospacedDigit()

            if review.hiddenCount > 0 {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        warning
                        Spacer(minLength: 4)
                        reviewButton
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        warning
                        reviewButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(6)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            } else if review.reviewedSelection == nil && review.selected.contains(where: FileReview.isInTrash) {
                Label("Deselect items in the Trash to continue.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.top, 5)
        .padding(.bottom, 6)
        .layoutPriority(1)
        .onChange(of: review.matches) { [previous = review.matches] matches in
            guard filter.selectedOnly else { return }
            // Preserve manual folds for selections that were already in scope.
            let revealed = Set(matches).subtracting(previous)
            if !revealed.isEmpty { expand(revealed) }
        }
    }

    private func searchField(compact: Bool = false) -> some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search name or path", text: $filter.search, prompt: compact ? Text("Search") : nil)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("fileReview.search")
            if !filter.search.isEmpty {
                Button {
                    filter.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .controlGroup(Capsule(style: .continuous), level: .primary)
    }

    @ViewBuilder
    private var filterControls: some View {
        if showMinimumSize {
            Picker("Minimum Size", selection: $filter.minimumSize) {
                ForEach(FileReviewFilter.MinimumSize.allCases, id: \.self) { size in
                    if size == .any {
                        Text("Any Size")
                    } else {
                        Text("≥ \(formatSize(size.rawValue))")
                    }
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Minimum Size")
            .accessibilityIdentifier("fileReview.minimumSize")
        }

        Toggle("Selected Only", isOn: selectedOnlyBinding)
            .toggleStyle(.button)
            .accessibilityIdentifier("fileReview.selectedOnly")
    }

    // Entering Selected Only reveals all currently matching selections.
    var selectedOnlyBinding: Binding<Bool> {
        Binding(get: { filter.selectedOnly }, set: { enabled in
            guard enabled != filter.selectedOnly else { return }
            if enabled {
                expand(review.selected.intersection(review.matches))
            }
            filter.selectedOnly = enabled
        })
    }

    @ViewBuilder
    private var matchControls: some View {
        Button(action: toggleMatches) {
            if review.allSelected {
                Text("Deselect Matches")
            } else {
                Text("Select Matches")
            }
        }
        .controlSize(.small)
        .disabled(!review.canToggle)
        .accessibilityIdentifier("fileReview.toggleMatches")
        Text("Matches: \(review.matches.count)")
    }

    private var summary: some View {
        Text("Selected: \(review.selected.count) · ≈\(formatSize(review.selectedBytes))")
            .fontWeight(.medium)
    }

    @ViewBuilder
    private var scanStatus: some View {
        if scanning {
            Text("Scanning...")
            ProgressView().controlSize(.mini)
        } else if let lastRefresh {
            TimelineView(.periodic(from: lastRefresh, by: 1)) { _ in
                Text("Updated \(formatRelativeTime(lastRefresh))")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var warning: some View {
        Label("\(review.hiddenCount) selected outside filters", systemImage: "exclamationmark.triangle.fill")
            .font(.callout.weight(.medium))
    }

    private var reviewButton: some View {
        Button("Review All Selected", action: reviewAll)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("fileReview.reviewAll")
    }

    func reviewAll() {
        filter.reviewAllSelected()
        expand(review.selected)
    }

    private func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct FileReviewEmptyView: View {
    @Binding var filter: FileReviewFilter
    let selectionEmpty: Bool

    var body: some View {
        VStack(spacing: 10) {
            if filter.selectedOnly && selectionEmpty {
                Text("No files selected")
            } else {
                Text("No items match the current filters")
            }
            Button("Clear Filters") { filter = FileReviewFilter() }
                .accessibilityIdentifier("fileReview.clearFilters")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
