// Added by oldwinter for the unofficial maintenance fork.

import Foundation

struct FileReviewFilter {
    enum MinimumSize: Int64, CaseIterable {
        case any = 0
        case oneMB = 1_000_000
        case tenMB = 10_000_000
        case hundredMB = 100_000_000
        case oneGB = 1_000_000_000
    }

    var search = ""
    var minimumSize = MinimumSize.any
    var selectedOnly = false

    mutating func reviewAllSelected() {
        self = FileReviewFilter(selectedOnly: true)
    }
}

// A filter changes which rows can be toggled, never the underlying selection.
struct FileReview {
    let selected: Set<URL>
    let selectedBytes: Int64
    let matches: [URL]
    let hiddenCount: Int
    let selectable: Set<URL>

    init(files: [URL], sizes: [URL: Int64], selected: Set<URL>, filter: FileReviewFilter,
         home: String? = nil, canSelect: (URL) -> Bool = { _ in true }) {
        self.selected = selected
        selectedBytes = selected.reduce(0) { $0 + (sizes[$1] ?? 0) }
        let query = filter.search
        matches = files.filter { file in
            guard let size = sizes[file], filter.minimumSize == .any || size >= filter.minimumSize.rawValue,
                  !filter.selectedOnly || selected.contains(file) else { return false }
            if let home, query == "~" || query.hasPrefix("~/") {
                let abbreviated = Self.abbreviate(file.path, home: home)
                return abbreviated.range(of: query, options: [.caseInsensitive, .anchored], locale: .current) != nil
            }
            return query.isEmpty || file.path.localizedCaseInsensitiveContains(query)
        }
        hiddenCount = selected.subtracting(matches).count
        selectable = Set(matches.filter(canSelect))
    }

    var canToggle: Bool { !selectable.isEmpty }
    var allSelected: Bool { canToggle && selectable.isSubset(of: selected) }

    func togglingMatches(in group: [URL]? = nil) -> Set<URL> {
        let scope = group.map { selectable.intersection($0) } ?? selectable
        return scope.isSubset(of: selected) ? selected.subtracting(scope) : selected.union(scope)
    }

    // Destructive or persistent actions must take this complete snapshot or do nothing.
    var reviewedSelection: Set<URL>? {
        guard !selected.isEmpty, hiddenCount == 0 else { return nil }
        return selected
    }

    func selectedPaths(home: String) -> String {
        selected.map(\.path).sorted().map { Self.abbreviate($0, home: home) }.joined(separator: "\n")
    }

    private static func abbreviate(_ path: String, home: String) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
