// Added by oldwinter for the unofficial maintenance fork.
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

let copy = review(Set(files), .init(search: "missing")).selectedPaths(home: home)
precondition(copy == [
    nested.path, shared.path, "~/Library/Caches/Sample", "~/Library/Logs/Sample", other.path
].joined(separator: "\n"))
precondition(review([]).selectedPaths(home: home).isEmpty)
print("PASS File review, scope, guard, streaming and path formatting")

#if FILE_REVIEW_HOST
MainActor.assumeIsolated { runHost() }
#endif
