// Added by oldwinter for the unofficial maintenance fork, including root changes and cleanup callbacks.
import Foundation

let home = "/Users/Fixture"
let cache = URL(fileURLWithPath: home + "/Library/Caches/Sample", isDirectory: false)
let log = URL(fileURLWithPath: home + "/Library/Logs/Sample", isDirectory: false)
let shared = URL(fileURLWithPath: "/Library/Logs/Sample", isDirectory: false)
let other = URL(fileURLWithPath: home + "2/Library/Logs/Sample", isDirectory: false)
let nested = URL(fileURLWithPath: "/Backup" + home + "/Sample", isDirectory: false)
let files = [cache, log, shared, other, nested]
let sizes: [URL: Int64] = [cache: 999_999, log: 1_000_000, shared: 10_000_000, other: 100_000_000, nested: 0]

func review(_ selected: Set<URL>, _ filter: FileReviewFilter = .init()) -> FileReview {
    FileReview(files: files, sizes: sizes, selected: selected, filter: filter, home: home)
}

// The two lists have independent selections, even when the files overlap.
let applications = FileReview(files: files, sizes: sizes, selected: Set(files),
                              filter: .init(search: "library/caches"))
precondition(applications.matches == [cache] && applications.hiddenCount == 4)
precondition(applications.togglingMatches() == Set(files.dropFirst()))
var filter = FileReviewFilter(search: "~/library/LOGS")
let orphans = review([cache], filter)
precondition(orphans.matches == [log] && !orphans.allSelected)
precondition(orphans.hiddenCount == 1 && orphans.selectedBytes == 999_999)
precondition(orphans.togglingMatches() == [cache, log])
precondition(review([cache, log], filter).togglingMatches() == [cache])
precondition(review([cache, log], filter).togglingMatches(in: [cache, log]) == [cache])
precondition(applications.selected == Set(files))
precondition(review([], .init(search: "~")).matches == [cache, log])
precondition(review([], .init(search: "Sample")).matches == files)
precondition(review([], .init(search: "/Backup")).matches == [nested])

let selected: Set<URL> = [cache, log]
filter.minimumSize = .oneMB
precondition(review(selected, filter).matches == [log])
filter.minimumSize = .tenMB
let none = review(selected, filter)
precondition(!none.canToggle && !none.allSelected && none.togglingMatches() == selected)
precondition(none.selectedBytes == 1_999_999 && none.hiddenCount == 2)
precondition(review([], .init(minimumSize: .oneGB)).matches.isEmpty)
precondition(review([], .init(minimumSize: .hundredMB)).matches == [other])

// Capture action payloads in memory. No remover, preferences or clipboard.
var actions: [Set<URL>] = []
func attempt(_ state: FileReview) {
    if let urls = state.reviewedSelection { actions.append(urls) }
}
[applications, orphans, none, review([])].forEach(attempt)
precondition(actions.isEmpty)
filter.reviewAllSelected()
precondition(filter.selectedOnly && filter.search.isEmpty && filter.minimumSize == .any)
let reviewed = review(selected, filter)
precondition(reviewed.matches == [cache, log] && reviewed.hiddenCount == 0)
attempt(reviewed)
precondition(actions == [selected])
precondition(review([], filter).matches.isEmpty)
precondition(reviewed.togglingMatches(in: [log]) == [cache])
precondition(reviewed.togglingMatches().isEmpty)

// A late batch must not widen selection. A stale row must never be approved.
let first = FileReview(files: [cache], sizes: [cache: 999_999], selected: [cache], filter: .init())
let later = review(first.selected)
precondition(later.matches == files && later.selected == [cache] && !later.allSelected)
let stale = FileReview(files: files, sizes: [log: 1_000_000], selected: selected, filter: .init())
precondition(stale.matches == [log] && stale.reviewedSelection == nil)
let locked = FileReview(files: files, sizes: sizes, selected: [], filter: .init(), canSelect: { $0 != cache })
precondition(locked.togglingMatches() == Set(files.dropFirst()))
precondition(locked.togglingMatches(in: [cache]).isEmpty)
let inherited = FileReview(files: files, sizes: sizes, selected: [cache, log],
                           filter: .init(search: "Caches"), canSelect: { $0 != cache })
precondition(inherited.canToggle && inherited.allSelected && inherited.reviewedSelection == nil)
precondition(inherited.togglingMatches() == [log] && inherited.togglingMatches(in: [cache]) == [log])

// Default or late selections may contain a protected path. Allow clearing it, never submitting it.
let preference = URL(fileURLWithPath: home + "/Library/Preferences/com.jibapps.TrashMe.plist", isDirectory: false)
let nearName = URL(fileURLWithPath: home + "/Library/Caches/.TrashBackup/Other", isDirectory: false)
let trash = URL(fileURLWithPath: home + "/.Trash", isDirectory: true)
let trashedApp = trash.appendingPathComponent("Demo.app", isDirectory: true)
let volumeItem = URL(fileURLWithPath: "/Volumes/Fixture/.Trashes/501/App", isDirectory: true)
let available: Set<URL> = [preference, nearName, log]
let lowerTrash = URL(fileURLWithPath: home + "/.trash/Demo.app", isDirectory: true)
let upperVolume = URL(fileURLWithPath: "/Volumes/Fixture/.TRasHeS/501/Test", isDirectory: false)
let protected: Set<URL> = [trash, trashedApp, volumeItem, lowerTrash, upperVolume]
let mixture = available.union(protected)
precondition(FileReview.defaultSelection([preference]) == [preference])
precondition(FileReview.defaultSelection([nearName]) == [nearName])
precondition(FileReview.defaultSelection(Array(mixture)) == available)
precondition(FileReview.defaultSelection(Array(protected)).isEmpty)
func mixedReview(_ checked: Set<URL>, search: String = "") -> FileReview {
    FileReview(files: Array(mixture), sizes: Dictionary(uniqueKeysWithValues: mixture.map { ($0, 1) }),
               selected: checked, filter: .init(search: search), home: home)
}
let automatic = mixedReview(mixture)
precondition(automatic.allSelected && automatic.reviewedSelection == nil)
precondition(automatic.togglingMatches().isEmpty)
precondition(automatic.togglingMatches(in: [preference]) == mixture.subtracting([preference]))
precondition(automatic.togglingMatches(in: Array(protected)) == available)
precondition(mixedReview(mixture, search: "~/.Trash").togglingMatches() == available.union([volumeItem, upperVolume]))
precondition(mixedReview([], search: "~/.Trash").canToggle == false)
precondition(mixedReview([]).togglingMatches() == available)
precondition(mixedReview(available).reviewedSelection == available)
precondition(mixedReview(available, search: "~/Library/Preferences").togglingMatches() == [nearName, log])
precondition(mixedReview(protected).reviewedSelection == nil)

// Removing an old exclusion may only invalidate data. The next scan decides what returns.
for name in ["org.cups.PrintingPrefs.plist", "group.is.workflow.my.app", "com.apple.QuickLook.thumbnailcache",
             "org.cups.PrintingPrefsPlus.plist", "LinkedGone", "Broken"] {
    let path = home + "/Library/Caches/" + name
    let file = URL(fileURLWithPath: path, isDirectory: false)
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    let similar = URL(fileURLWithPath: path + ".old", isDirectory: false)
    let prior: Set<URL> = [log, similar, file]
    let rows = FileReview.cachedRows(forExclusions: [path], selected: prior, sizes: [folder: 1], icons: [file: 1])
    precondition(rows == [file, folder] && prior.subtracting(rows) == [log, similar])
    precondition(FileReview.cachedRows(forExclusions: [path], selected: [log], sizes: sizes, icons: [log: 1]).isEmpty)
    let checking = FileReview(files: [log], sizes: [log: 1], selected: [log, similar], filter: .init())
    precondition(checking.reviewedSelection == nil && !checking.selectable.contains(file))
}

// A related file, another copy or a bundle already in Trash cannot authorize package removal.
let app = URL(fileURLWithPath: home + "/Apps/Demo.app", isDirectory: true)
let otherCopy = URL(fileURLWithPath: home + "/Downloads/Demo.app", isDirectory: true)
let trashMe = URL(fileURLWithPath: home + "/.TrashBackup/TrashMe.app", isDirectory: true)
let inner = app.appendingPathComponent("Wrapper/Inner.app", isDirectory: true)
func removal(_ target: URL, _ checked: Set<URL>, wrapped: Bool = false, search: String = "") -> FileReview.Removal? {
    let rows = checked.union([target, preference])
    let state = FileReview(files: Array(rows), sizes: Dictionary(uniqueKeysWithValues: rows.map { ($0, 1) }),
                           selected: checked, filter: .init(search: search))
    return state.removal(for: target, wrapped: wrapped)
}
let preferencesOnly = FileReview.Removal(files: [preference], bundle: nil)
for target in [app, trashedApp, lowerTrash, volumeItem.appendingPathComponent("Demo.app", isDirectory: true),
               upperVolume.deletingLastPathComponent().appendingPathComponent("Demo.app", isDirectory: true)] {
    precondition(removal(target, [preference]) == preferencesOnly)
    let defaults = FileReview.defaultSelection([target, preference])
    if target == app {
        precondition(removal(target, defaults) == .init(files: [app, preference], bundle: app))
    } else {
        precondition(removal(target, defaults) == preferencesOnly)
        precondition(removal(target, [target, preference]) == nil)
    }
}
precondition(stale.removal(for: app, wrapped: false) == nil)
precondition(removal(app, [app, preference], search: "Preferences") == nil)
precondition(removal(app, [otherCopy]) == .init(files: [otherCopy], bundle: nil))
precondition(removal(trashMe, [preference]) == preferencesOnly)
precondition(removal(trashMe, [trashMe])?.bundle == trashMe)
for rawPath in ["/Apps/./Demo.app", "/Apps/Other/../Demo.app", "/Apps//Demo.app"] {
    let ambiguous = URL(fileURLWithPath: home + rawPath, isDirectory: true)
    precondition(removal(ambiguous, [app]) == nil && removal(ambiguous, [ambiguous]) == nil)
    precondition(removal(ambiguous, [preference]) == preferencesOnly)
}
precondition(removal(inner, [app]) == .init(files: [app], bundle: nil))
precondition(removal(inner, [inner], wrapped: true)?.bundle == inner)
precondition(removal(inner, [app], wrapped: true)?.bundle == app)
let unrelated = app.appendingPathComponent("Contents/Inner.app", isDirectory: true)
precondition(removal(unrelated, [app], wrapped: true) == .init(files: [app], bundle: nil))
let folder = URL(fileURLWithPath: home + "/Archive", isDirectory: true)
let misplaced = folder.appendingPathComponent("Wrapper/Inner.app", isDirectory: true)
precondition(removal(misplaced, [folder], wrapped: true) == .init(files: [folder], bundle: nil))

// A cancelled inventory or scan cannot release a later request's progress.
var scan = OrphanScan(isRunning: true)
let inventoryID = scan.id
scan = OrphanScan(isRunning: false)
precondition(!scan.isRunning && !scan.finish(inventoryID))
scan = OrphanScan(isRunning: true)
let oldID = scan.id
scan = OrphanScan(isRunning: true)
let activeID = scan.id
precondition(!scan.finish(oldID) && !scan.finish(inventoryID) && scan.isRunning)
precondition(scan.finish(activeID) && !scan.isRunning && !scan.finish(activeID))

// A refresh cannot keep the previous inventory's actionable selection. On
// retry only a pending exclusion review may restore rows, once they return.
for retry in [false, true] {
    var fresh = OrphanScan(isRunning: true, waiting: [cache])
    var prior: Set<URL> = [log]
    fresh.prepareInventory(&prior, rechecking: retry)
    precondition(prior.isEmpty && review(prior).reviewedSelection == nil)
    precondition(fresh.waiting == (retry ? [cache, log] : []))
    fresh.prepareInventory(&prior, rechecking: retry)
    fresh.reconcile(&prior, sizes: [log: 3, shared: 4], restoring: true)
    precondition(prior == (retry ? [log] : []))
    precondition(fresh.waiting == (retry ? [cache] : []))
}

var streaming = OrphanScan(isRunning: true)
streaming.exclusions = [cache.path, "Sample"]
precondition(streaming.addedExclusions(["Sample", cache.path, cache.path]).isEmpty)
precondition(streaming.addedExclusions([cache.path]).isEmpty)
precondition(streaming.addedExclusions(["Sample", log.path, cache.path, "Other"]) == [log.path, "Other"])

// The picker, drops and settings edits share the same effective roots.
// A scope change invalidates a confirmation even if quickly undone.
var scope = OrphanExclusionReview()
let defaults = ["/Applications", home + "/Applications"]
let custom = home + "/Tools"
precondition(!scope.recordFolders(previous: defaults, current: [defaults[1]], defaults: defaults))
precondition(!scope.recordFolders(previous: defaults + [custom], current: [custom, custom], defaults: defaults))
precondition(scope.revision == nil && !scope.foldersChanged)
precondition(scope.record(previous: [log.path], current: []))
let beforeChange = scope.revision
precondition(scope.recordFolders(previous: defaults, current: [custom], defaults: defaults))
let intermediate = scope.revision
precondition(scope.recordFolders(previous: [custom], current: defaults, defaults: defaults))
precondition(scope.revision != beforeChange && scope.revision != intermediate)
scope.finish(beforeChange)
scope.beginVerification(intermediate)
precondition(scope.foldersChanged && scope.pending)
scope.beginVerification(scope.revision)
precondition(!scope.foldersChanged && scope.pending)
scope.finish(scope.revision)
precondition(!scope.pending)
precondition(scope.recordFolders(previous: defaults, current: [], defaults: defaults))
precondition(scope.recordFolders(previous: [], current: defaults, defaults: defaults))

// Settings can edit exclusions without a mounted orphan view. Initial load,
// duplicate removal and reordering must not turn a normal scan into a recheck.
var exclusions = OrphanExclusionReview()
let rules = [cache.path, log.path]
precondition(!exclusions.record(previous: [], current: rules))
precondition(!exclusions.record(previous: rules + [cache.path], current: rules.reversed()))
precondition(!exclusions.pending)
let ordinary = OrphanScan(isRunning: true, revision: exclusions.revision)
precondition(exclusions.record(previous: rules, current: [log.path]))
let verifying = OrphanScan(isRunning: true, revision: exclusions.revision)
precondition(ordinary.revision != verifying.revision && exclusions.pending)
precondition(!exclusions.record(previous: [log.path], current: rules))
precondition(exclusions.record(previous: rules, current: []))
exclusions.finish(ordinary.revision)
exclusions.finish(verifying.revision)
precondition(exclusions.pending && exclusions.removed == Set(rules))
let staleRows = FileReview.cachedRows(forExclusions: exclusions.removed, selected: [cache, shared],
                                      sizes: sizes, icons: [log: 1])
precondition(staleRows == [cache, log])
let retained = Set([cache, shared]).subtracting(staleRows)
exclusions.finish(exclusions.revision)
precondition(!exclusions.pending && review(retained).reviewedSelection == [shared])

// Unverified choices must not affect counts, copy or actions on returned rows.
var recheck = OrphanScan(isRunning: true, waiting: [cache, log])
var checked = Set<URL>()
recheck.reconcile(&checked, sizes: [:], restoring: true)
precondition(checked.isEmpty && recheck.waiting == [cache, log])
checked.insert(shared)
let partial = [shared: Int64(4)]
recheck.reconcile(&checked, sizes: partial, restoring: true)
let visible = FileReview(files: [shared], sizes: partial, selected: checked, filter: .init())
precondition(visible.hiddenCount == 0 && visible.reviewedSelection == [shared])
precondition(visible.selectedPaths(home: home) == shared.path && visible.selectedBytes == 4)
let hidden = FileReview(files: [shared], sizes: partial, selected: checked, filter: .init(search: "Caches"))
precondition(hidden.hiddenCount == 1 && hidden.reviewedSelection == nil)

// A late batch while idle cannot restore anything. A fresh recheck may
// restore unrelated choices, but each URL is consumed on its first return.
var interrupted = OrphanScan(isRunning: false, waiting: recheck.waiting)
interrupted.reconcile(&checked, sizes: sizes, restoring: false)
precondition(checked == [shared] && interrupted.waiting == [cache, log])
recheck.reconcile(&checked, sizes: [cache: 0, shared: 4], restoring: true)
precondition(checked == [cache, shared] && recheck.waiting == [log])
checked.remove(cache)
recheck.reconcile(&checked, sizes: sizes, restoring: true)
precondition(checked == [shared, log] && recheck.waiting.isEmpty)
recheck.reconcile(&checked, sizes: partial, restoring: false)
precondition(checked == [shared])

// Only the active sync may advance a queue or clear its progress, regardless
// of command outcome. A drop at the old path is a new request.
MainActor.assumeIsolated {
    var progress = [Bool]()
    let first = FileCleanup(paths: [app, otherCopy]) { progress.append($0) }
    first.isBrewCleanupInProgress = true
    first.externalPaths.removeFirst()
    precondition(first.canAdvance([otherCopy, inner], removed: app))
    precondition(!first.canAdvance([inner, otherCopy], removed: app))
    precondition(!first.canAdvance([otherCopy, app], removed: app))
    let next = FileCleanup(paths: []) { progress.append($0) }
    next.isBrewCleanupInProgress = true
    first.isBrewCleanupInProgress = false
    precondition(!first.canAdvance([otherCopy], removed: app) && progress == [true, true])
    precondition(next.canAdvance([], removed: app))
    next.isBrewCleanupInProgress = false
    precondition(!next.canAdvance([], removed: app) && progress == [true, true, false])
}

// The batch can fail or silently skip the main bundle. Keep every effect in memory.
for plan in [removal(app, [app])!, removal(inner, [app, preference], wrapped: true)!] {
    precondition(plan.moveToTrash(exists: { _ in false }, move: { _ in fatalError("Missing bundle") }, isCurrent: { true }) == .failed)
    precondition(plan.moveToTrash(exists: { _ in true }, move: { _ in false }, isCurrent: { true }) == .failed)
    precondition(plan.moveToTrash(exists: { _ in true }, move: { _ in true }, isCurrent: { true }) == .failed)
    var remaining = plan.files
    precondition(plan.moveToTrash(exists: { remaining.contains($0) }, move: { files in
        remaining.subtract(files)
        return true
    }, isCurrent: { true }) == .moved)
    precondition(remaining.isEmpty)
}
for succeeds in [true, false] {
    for switchApp in [true, false] {
        var current = app
        let result = preferencesOnly.moveToTrash(exists: { _ in fatalError("Unselected bundle") }, move: { files in
            precondition(files == [preference])
            if switchApp { current = otherCopy }
            return succeeds
        }, isCurrent: { current == app })
        precondition(result == (switchApp ? .superseded : succeeds ? .moved : .failed))
    }
}

let copy = review(Set(files), .init(search: "missing")).selectedPaths(home: home)
precondition(copy == [
    nested.path, shared.path, "~/Library/Caches/Sample", "~/Library/Logs/Sample", other.path
].joined(separator: "\n"))
precondition(review([]).selectedPaths(home: home).isEmpty)
print("PASS File review, scope, guard, streaming and path formatting")

#if FILE_REVIEW_HOST
MainActor.assumeIsolated { runHost() }
#endif
