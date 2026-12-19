import UIKit

/// Keeps what has focus on the screen. A page only scrolls when focus moves: when rows above it come in or grow
/// afterwards, or turn out lower than guessed, the focused card is off the screen and the remote seems dead.
@MainActor
final class FocusKeeper {
    static let shared = FocusKeeper()
    private static let pause: TimeInterval = 0.2
    private static let maxTries = 6

    private var timer: Timer?
    private var seen: (item: ObjectIdentifier, frame: CGRect)?
    private var tries = 0
    private var height: CGFloat = 0
    private var offset: CGFloat = 0

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.pause, repeats: true) { _ in MainActor.assumeIsolated { FocusKeeper.shared.look() } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
              let item = UIFocusSystem.focusSystem(for: window)?.focusedItem, let frame = Self.frame(item) else {
            note("nothing has focus")
            seen = nil
            return
        }
        let now = (item: ObjectIdentifier(item), frame: frame)
        #if DEBUG
        if log != nil, let page = Self.page(of: item) { place = "page \(Int(page.contentOffset.y)) of \(Int(page.contentSize.height)), \(page.subviews.first?.subviews.count ?? 0) views, \(type(of: item))" }
        #endif
        defer { seen = now }
        if let page = Self.page(of: item), page.contentOffset.y > Self.bottom(page) + 1 { return comeBack(page) }
        // After rows came in above it, the places SwiftUI gives can be the old ones, and the card is really somewhere else.
        if let page = Self.page(of: item) {
            let isStill = page.contentOffset.y == offset
            offset = page.contentOffset.y
            if isStill, page.contentSize.height != height {
                height = page.contentSize.height
                if Self.isOutOfDate(item, page) { return refresh(page) }
            }
        }
        guard let seen, seen.item == now.item else { tries = 0; return note("focus at \(frame.integral)") }
        // Still moving: the page is on its way.
        guard abs(seen.frame.midY - frame.midY) < 20, abs(seen.frame.midX - frame.midX) < 20 else { return note("moved to \(frame.integral)") }
        let screen = window.bounds
        guard frame.height < screen.height, frame.maxX > 0, frame.minX < screen.maxX else { return }
        let shown = min(frame.maxY, screen.maxY) - max(frame.minY, screen.minY)
        guard shown < frame.height * 0.4 else { tries = 0; return }
        guard tries < Self.maxTries, let scroll = Self.page(of: item) else { return note("off the screen at \(frame.integral)") }
        tries += 1
        let y = min(max(scroll.contentOffset.y + frame.midY - screen.midY, -scroll.adjustedContentInset.top), Self.bottom(scroll))
        note("brought back from \(frame.integral)")
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: true)
    }

    /// A page guesses the height of rows it hasn't made yet. Many quick presses down take focus to where a row was guessed
    /// to be, and once the rows turn out lower the page stands below its own end: empty, with focus on nothing.
    private func comeBack(_ page: UIScrollView) {
        note("past the end of the page")
        page.setContentOffset(CGPoint(x: page.contentOffset.x, y: Self.bottom(page)), animated: false)
        page.layoutIfNeeded()
        guard let system = UIFocusSystem.focusSystem(for: page) else { return }
        system.requestFocusUpdate(to: page)
        system.updateFocusIfNeeded()
        seen = nil
    }

    /// Whether the list around it still counts items below the page's own end.
    private static func isOutOfDate(_ item: any UIFocusItem, _ page: UIScrollView) -> Bool {
        guard let list = item.parentFocusEnvironment?.focusItemContainer else { return false }
        let all = CGRect(x: -10_000, y: -10_000, width: 100_000, height: 1_000_000)
        return list.focusItems(in: all).contains { list.coordinateSpace.convert($0.frame, to: page).maxY > page.contentSize.height + 200 }
    }

    private func refresh(_ page: UIScrollView) {
        note("the places are out of date")
        guard let system = UIFocusSystem.focusSystem(for: page) else { return }
        system.requestFocusUpdate(to: page)
        system.updateFocusIfNeeded()
        seen = nil
    }

    private static func bottom(_ page: UIScrollView) -> CGFloat {
        max(-page.adjustedContentInset.top, page.contentSize.height + page.adjustedContentInset.bottom - page.bounds.height)
    }

    private static func frame(_ item: any UIFocusItem) -> CGRect? {
        guard let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return nil }
        return space.convert(item.frame, to: UIScreen.main.coordinateSpace)
    }

    /// The list around it that scrolls up and down.
    private static func page(of item: any UIFocusItem) -> UIScrollView? {
        var next: (any UIFocusEnvironment)? = item
        while let one = next {
            if let scroll = one as? UIScrollView ?? one.focusItemContainer as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 1,
               scroll.contentSize.width <= scroll.bounds.width + 1 { return scroll }
            next = one.parentFocusEnvironment
        }
        return nil
    }

    #if DEBUG
    /// `HARBOR_LOG_FOCUS=1` prints where focus is.
    private let log = ProcessInfo.processInfo.environment["HARBOR_LOG_FOCUS"]
    private var lastNote = ""
    private var place = ""
    private func note(_ text: String) {
        guard log != nil, text != lastNote else { return }
        lastNote = text
        print("[Focus] \(text) \(place)")
    }
    #else
    private func note(_ text: @autoclosure () -> String) {}
    #endif
}
