// Added by oldwinter for the unofficial maintenance fork, including inventory scope and cleanup ownership.

import Foundation

// A removed rule stays pending across page changes, even if a second edit
// restores the original list before SwiftUI renders the first change.
struct OrphanExclusionReview {
    private(set) var revision: UUID?
    private(set) var removed = Set<String>()
    private(set) var foldersChanged = false
    var pending: Bool { !removed.isEmpty }

    // The inventory always includes the defaults, but an empty configuration
    // fails verification. Even an edit immediately undone retires old requests.
    mutating func recordFolders(previous: [String], current: [String], defaults: [String]) -> Bool {
        guard previous.isEmpty != current.isEmpty || Set(defaults + previous) != Set(defaults + current) else { return false }
        revision = UUID()
        foldersChanged = true
        return true
    }

    mutating func beginVerification(_ reviewed: UUID?) {
        guard reviewed == revision else { return }
        foldersChanged = false
    }

    mutating func record(previous: [String], current: [String]) -> Bool {
        let changes = Set(previous).subtracting(current)
        guard !changes.isEmpty else { return false }
        revision = UUID()
        removed.formUnion(changes)
        return true
    }

    mutating func finish(_ reviewed: UUID?) {
        guard reviewed == revision else { return }
        removed.removeAll()
    }
}

// Inventory verification and streaming belong to the orphan page, not the app search.
struct OrphanScan {
    let id = UUID()
    private(set) var isRunning: Bool
    let revision: UUID?
    var waiting: Set<URL>
    var exclusions: [String] = []

    init(isRunning: Bool, revision: UUID? = nil, waiting: Set<URL> = []) {
        self.isRunning = isRunning
        self.revision = revision
        self.waiting = waiting
    }

    // A normal refresh starts unchecked. Only an explicit recheck can carry
    // intent across inventories, and only returned rows can become checked.
    mutating func prepareInventory(_ checked: inout Set<URL>, rechecking: Bool) {
        waiting = rechecking ? waiting.union(checked) : []
        checked.removeAll()
    }

    // An in-flight searcher has already captured the old rules.
    func addedExclusions(_ current: [String]) -> Set<String> {
        current == exclusions ? [] : Set(current).subtracting(exclusions)
    }

    // A prior choice is not a checked row until its batch arrives. Consume
    // each choice once so later batches respect a manual uncheck.
    mutating func reconcile(_ checked: inout Set<URL>, sizes: [URL: Int64], restoring: Bool) {
        checked.formIntersection(sizes.keys)
        guard restoring, !waiting.isEmpty else { return }
        let returned = waiting.filter { sizes[$0] != nil }
        waiting.subtract(returned)
        checked.formUnion(returned)
    }

    mutating func finish(_ request: UUID) -> Bool {
        guard isRunning, id == request else { return false }
        isRunning = false
        return true
    }
}

// The files pane has a single progress indicator. A previous command may
// finish after its replacement, including another command for the same app.
@MainActor
final class FileCleanup {
    private static weak var active: FileCleanup?
    private let progress: (Bool) -> Void
    var externalPaths: [URL]

    init(paths: [URL], progress: @escaping (Bool) -> Void) {
        externalPaths = paths
        self.progress = progress
        Self.active = self
    }

    var isBrewCleanupInProgress = false {
        didSet {
            guard Self.active === self else { return }
            progress(isBrewCleanupInProgress)
            if !isBrewCleanupInProgress { Self.active = nil }
        }
    }

    func canAdvance(_ queue: [URL], removed path: URL) -> Bool {
        // Accept appended drops, but leave replaced/reordered queues and a
        // newly queued copy of the removed path to their current reviewer.
        Self.active === self && queue.starts(with: externalPaths) && !queue.contains(path)
    }
}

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
    let toggleScope: Set<URL>
    // Destructive or persistent actions must take this complete snapshot or do nothing.
    let reviewedSelection: Set<URL>?

    // Match the Trash directory itself or a descendant, never a name like com.jibapps.TrashMe.
    static func isInTrash(_ file: URL) -> Bool {
        file.pathComponents.contains { component in
            guard component.hasPrefix(".") else { return false }
            let name = component.lowercased()
            return name == ".trash" || name == ".trashes"
        }
    }

    static func defaultSelection(_ files: [URL]) -> Set<URL> {
        Set(files.filter { !isInTrash($0) })
    }

    // A saved exclusion has no directory flag. Invalidate both URL spellings without
    // inspecting the file, following a link or restoring an unverified candidate.
    static func cachedRows<Icon>(forExclusions paths: Set<String>, selected: Set<URL>,
                                 sizes: [URL: Int64], icons: [URL: Icon],
                                 matchesKeyword: (String) -> Bool = { _ in false }) -> Set<URL> {
        selected.union(sizes.keys).union(icons.keys).filter { paths.contains($0.path) || matchesKeyword($0.path) }
    }

    struct Removal: Equatable {
        let files: Set<URL>
        let bundle: URL?

        enum MoveResult { case moved, failed, superseded }

        func moveToTrash(exists: (URL) -> Bool, move: (Set<URL>) -> Bool, isCurrent: () -> Bool) -> MoveResult {
            // The batch mover can skip a missing or locked bundle and move only its preferences.
            let moved: Bool
            if let bundle {
                moved = exists(bundle) && move(files) && !exists(bundle)
            } else {
                moved = move(files)
            }
            // An authorization prompt can let the user switch apps during either outcome.
            guard isCurrent() else { return .superseded }
            return moved ? .moved : .failed
        }
    }

    func removal(for app: URL, wrapped: Bool) -> Removal? {
        guard let files = reviewedSelection else { return nil }
        let filesOnly = Removal(files: files, bundle: nil)
        guard app.isFileURL, app.pathExtension.lowercased() == "app", !Self.isInTrash(app) else {
            return filesOnly
        }
        // Never infer bundle authority by collapsing a deep link across possible links.
        if app.pathComponents.contains(".") || app.pathComponents.contains("..") || app.path.contains("//") {
            return files.contains { $0.pathExtension.lowercased() == "app" } ? nil : filesOnly
        }
        if files.contains(app) { return Removal(files: files, bundle: app) }

        // Match the same Container.app/Wrapper/Inner.app layout as AppFileOwnership.
        guard wrapped else { return filesOnly }
        let parent = app.deletingLastPathComponent()
        let outer = parent.deletingLastPathComponent()
        guard parent.lastPathComponent == "Wrapper", outer.pathExtension == "app",
              files.contains(outer) else { return filesOnly }
        return Removal(files: files, bundle: outer)
    }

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
        let visibleSelection = selected.intersection(matches)
        hiddenCount = selected.count - visibleSelection.count
        let eligible = Set(matches.filter { !Self.isInTrash($0) && canSelect($0) })
        selectable = eligible
        reviewedSelection = !selected.isEmpty && selected.isSubset(of: eligible) ? selected : nil
        // A previously checked item may become unavailable. It can still be unchecked.
        toggleScope = selectable.union(visibleSelection)
    }

    var canToggle: Bool { !toggleScope.isEmpty }
    var allSelected: Bool { canToggle && toggleScope.isSubset(of: selected) }

    func togglingMatches(in group: [URL]? = nil) -> Set<URL> {
        let scope = group.map { toggleScope.intersection($0) } ?? toggleScope
        return scope.isSubset(of: selected) ? selected.subtracting(scope) : selected.union(scope)
    }

    func selectedPaths(home: String) -> String {
        selected.map(\.path).sorted().map { Self.abbreviate($0, home: home) }.joined(separator: "\n")
    }

    private static func abbreviate(_ path: String, home: String) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
