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
    var expanded: [Set<URL>] = []
    let binding = Binding(get: { filter }, set: { filter = $0 })

    func header(orphan: Bool, width: CGFloat, scanning: Bool = false) -> NSHostingView<FileReviewHeader> {
        let view = NSHostingView(rootView: FileReviewHeader(
            filter: binding, review: review(selection, filter), lastRefresh: Date(),
            showMinimumSize: orphan, scanning: scanning,
            toggleMatches: { selection = review(selection, filter).togglingMatches() },
            expand: { expanded.append($0) }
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
    // Measure real scroll and action bounds. A safe-area overlay can obscure a path
    // even when SwiftUI reports that the header fits its proposed size.
    for (width, height, orphan) in [(252, 250, false), (320, 434, false), (676, 354, false),
                                    (410, 434, true), (900, 250, true)] {
        let proposal = CGSize(width: width, height: height)
        let controls = header(orphan: orphan, width: proposal.width - 40, scanning: orphan)
        var viewport = CGRect.zero
        var bar = CGRect.zero
        let pane = FileReviewPane {
            controls.rootView
            ScrollView {
                ForEach(0..<4) { index in
                    Text(verbatim: "Fixture/Library/Logs/Sample-\(index)").padding()
                }
            }
            .background(GeometryReader { proxy in
                let _ = viewport = proxy.frame(in: .global)
                Color.clear
            })
        } actions: {
            Text(verbatim: "Action").padding(8)
                .background(GeometryReader { proxy in
                    let _ = bar = proxy.frame(in: .global)
                    Color.clear
                })
        }
        let host = NSHostingView(rootView: pane.font(.system(size: 19))
            .environment(\.dynamicTypeSize, .accessibility3))
        window.contentView = host
        // Resize after AppKit has computed the content minimum, not only at initial mount.
        window.setContentSize(CGSize(width: 900, height: 650))
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        window.setContentSize(proposal)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        print("Large-font pane", proposal, viewport, bar)
        precondition(host.bounds.size == proposal && !window.isVisible)
        precondition(viewport.height >= 44 && bar.height > 0 && viewport.maxY <= bar.minY)
        precondition(host.bounds.contains(viewport) && host.bounds.contains(bar))
    }
    narrow.rootView.selectedOnlyBinding.wrappedValue = true
    precondition(expanded == [[]] && filter.selectedOnly && filter.search == "Caches")
    narrow.rootView.selectedOnlyBinding.wrappedValue = false
    filter.search = "~/Library/Logs"
    let filtered = header(orphan: true, width: 370)
    filtered.rootView.selectedOnlyBinding.wrappedValue = true
    precondition(expanded == [[], [log]] && filter.selectedOnly && selection == [cache, log])
    precondition(filter.search == "~/Library/Logs" && filter.minimumSize == .oneMB)
    // A later manual collapse persists until the next explicit review.
    filtered.rootView.selectedOnlyBinding.wrappedValue = true
    filtered.rootView.selectedOnlyBinding.wrappedValue = false
    precondition(expanded.count == 2 && !filter.selectedOnly)
    narrow.rootView.reviewAll()
    precondition(expanded.last == selection && filter.search.isEmpty && filter.minimumSize == .any && filter.selectedOnly)
    precondition(selection == [cache, log])
    let visible = header(orphan: false, width: 212)
    precondition(visible.rootView.review.reviewedSelection == selection)
    visible.rootView.toggleMatches()
    precondition(selection.isEmpty)
    // In Selected Only, relaxing a filter reveals just the newly matched selection.
    // The other category was manually collapsed while visible.
    selection = [cache, log]
    for sizeFilter in [false, true] {
        filter = FileReviewFilter(search: sizeFilter ? "" : "~/Library/Logs",
                                  minimumSize: sizeFilter ? .oneMB : .any, selectedOnly: true)
        var folded: Set<URL> = [cache, log]
        func controls() -> FileReviewHeader {
            FileReviewHeader(filter: binding, review: review(selection, filter), lastRefresh: nil,
                             showMinimumSize: sizeFilter, toggleMatches: {},
                             expand: { folded.subtract($0) })
        }
        let host = NSHostingView(rootView: controls())
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        precondition(host.rootView.review.matches == [log] && host.rootView.review.reviewedSelection == nil)
        filter.search = ""
        filter.minimumSize = .any
        host.rootView = controls()
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        precondition(folded == [log] && Set(host.rootView.review.matches).subtracting(folded) == [cache])
        precondition(filter.selectedOnly && host.rootView.review.reviewedSelection == [cache, log])
        precondition(selection == [cache, log])
    }
    selection.removeAll()
    window.contentView = NSHostingView(rootView: FileReviewEmptyView(filter: binding, selectionEmpty: true))
    window.contentView?.layoutSubtreeIfNeeded()
    precondition(!window.isVisible && filter.selectedOnly)
    print("PASS Hidden NSHostingView layout and action callbacks")
}
