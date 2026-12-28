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

struct FileReviewHeader: View {
    @Binding var filter: FileReviewFilter
    let review: FileReview
    let lastRefresh: Date?
    var showMinimumSize = false
    var scanning = false
    let toggleMatches: () -> Void
    let expandAll: () -> Void

    var body: some View {
        VStack(spacing: 9) {
            HStack {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search name or path", text: $filter.search)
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
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .controlGroup(Capsule(style: .continuous), level: .primary)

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

                Toggle("Selected Only", isOn: $filter.selectedOnly)
                    .toggleStyle(.button)
                    .accessibilityIdentifier("fileReview.selectedOnly")
            }
            .controlSize(.small)

            ViewThatFits(in: .horizontal) {
                HStack {
                    matchControls
                    summary
                    Spacer(minLength: 0)
                    scanStatus
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        matchControls
                        Spacer(minLength: 0)
                    }
                    summary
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
                    VStack(alignment: .leading, spacing: 6) {
                        warning
                        reviewButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.top, 5)
        .padding(.bottom, 10)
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
        expandAll()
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
