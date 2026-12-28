// Added by oldwinter. Host the production controls without launching Pearcleaner.
// Exercise view actions in process without sending system input events.
import SwiftUI

@MainActor
func runHost() {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    defer { window.contentView = nil }
    var filter = FileReviewFilter(search: "Caches", minimumSize: .oneMB)
    var selection: Set<URL> = [cache, log]
    var expanded = false
    let binding = Binding(get: { filter }, set: { filter = $0 })

    func header(orphan: Bool, width: CGFloat) -> NSHostingView<FileReviewHeader> {
        let view = NSHostingView(rootView: FileReviewHeader(
            filter: binding, review: review(selection, filter), lastRefresh: Date(),
            showMinimumSize: orphan,
            toggleMatches: { selection = review(selection, filter).togglingMatches() },
            expandAll: { expanded = true }
        ))
        window.contentView = view
        window.setContentSize(NSSize(width: width, height: 240))
        view.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && view.frame.width == width)
        let size = NSHostingController(rootView: view.rootView).sizeThatFits(in: view.bounds.size)
        guard size.width <= width && size.height <= 240 else {
            print("Layout overflow", size, view.bounds.size)
            exit(1)
        }
        return view
    }

    let hidden = header(orphan: true, width: 860)
    precondition(hidden.rootView.review.reviewedSelection == nil)
    hidden.rootView.toggleMatches()
    precondition(selection == [cache, log])
    let narrow = header(orphan: false, width: 212)
    precondition(narrow.rootView.review.hiddenCount == 2)
    narrow.rootView.reviewAll()
    precondition(expanded && filter.search.isEmpty && filter.minimumSize == .any && filter.selectedOnly)
    precondition(selection == [cache, log])
    let visible = header(orphan: false, width: 212)
    precondition(visible.rootView.review.reviewedSelection == selection)
    visible.rootView.toggleMatches()
    precondition(selection.isEmpty)
    window.contentView = NSHostingView(rootView: FileReviewEmptyView(filter: binding, selectionEmpty: true))
    window.contentView?.layoutSubtreeIfNeeded()
    precondition(!window.isVisible && filter.selectedOnly)
    print("PASS Hidden NSHostingView layout and action callbacks")
}
