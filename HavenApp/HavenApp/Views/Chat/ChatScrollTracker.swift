import SwiftUI

/// Where a chat is scrolled to. A plain class in `@State`: the messages write
/// it on every scroll frame, and that must not redraw the list.
@MainActor
final class ChatScrollTracker {
    let keyboard = DMFollowTracker()
    private var watch = ChatEndWatch()
    private var frames: [String: CGRect] = [:]
    private var shown = Set<String>()
    /// Where each drawn message is. One that left can still report its last
    /// place afterwards; it would look like a message that never moves.
    var rows: [String: CGRect] { frames.filter { shown.contains($0.key) } }
    private(set) var height: CGFloat = 0
    /// The ids drawn, and all of ours still being sent, at the last change.
    var drawn: [String] = []
    var count = 0
    var newestID: String?
    var sending: Set<String> = []
    /// The chat has opened at its place: from here on the top asks for older ones.
    private(set) var isOpen = false
    /// A page was just drawn above, and isn't in its place yet.
    var isPlacing = false
    private var fingerIsDown = false
    private var markerY: CGFloat?
    private var headingNumber = 0
    private var checkIsDue = false

    /// Scrolls to the end; set by the list.
    var toEnd: (_ animated: Bool) -> Void = { _ in }
    /// The end is on screen again, or the chat has just opened.
    var cameToEnd: () -> Void = {}
    var opened: () -> Void = {}

    var isAtEnd: Bool { keyboard.hold.isAtEnd }

    // MARK: - What the list reports

    func row(_ id: String, _ frame: CGRect) {
        frames[id] = frame
        // The end isn't drawn, so it can't tell: the messages do.
        if markerY == nil, isAtEnd, !watch.isHeading { checkEnd() }
    }
    func rowCame(_ id: String) { shown.insert(id) }
    func rowLeft(_ id: String) { frames[id] = nil; shown.remove(id) }

    func marker(_ y: CGFloat, height: CGFloat) {
        self.height = height
        markerY = y
        let was = isAtEnd
        keyboard.hold.moved(markerY: y, height: height)
        if y <= height + 2 {
            // The messages report in the same frame, some after the marker.
            DispatchQueue.main.async { [weak self] in self?.settle() }
        } else if was, !isAtEnd {
            keyboard.hold.headsToEnd()
            checkEnd()
        }
    }

    /// Whether the end is at rest on screen, noting it if so.
    @discardableResult
    private func settle() -> Bool {
        guard let markerY, markerY <= height + 2 else { return false }
        watch.settled(rows.mapValues(\.minY))
        open()
        cameToEnd()
        return true
    }

    func markerLeft(height: CGFloat) {
        let was = isAtEnd
        markerY = nil
        keyboard.hold.leftEnd(height: height)
        guard was, !isAtEnd else { return }
        keyboard.hold.headsToEnd()
        checkEnd()
    }

    /// Reported on iOS 18 and macOS 15 on.
    func finger(_ down: Bool) {
        fingerIsDown = down
        if down { watch.stops() } else { checkEnd() }
    }

    // MARK: - The end

    /// The end went off screen: the reader left it, or it goes back on.
    private func checkEnd() {
        guard !checkIsDue else { return }
        checkIsDue = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.checkIsDue = false
            guard self.isAtEnd, self.markerY.map({ $0 > self.height + DMThreadFollow.nearBottomSlack }) ?? true else { return }
            switch self.watch.why(self.rows.mapValues(\.minY)) {
            case .left: self.keyboard.hold.left()
            case .grew: if !self.fingerIsDown { self.headDown(animated: false) }
            case .nudged, .heading: break
            }
        }
    }

    /// Scrolls to the end, and again if it landed short: messages the list
    /// had not measured yet move the end while it runs.
    func headDown(animated: Bool = true) {
        keyboard.hold.headsToEnd()
        watch.heads()
        headingNumber += 1
        toEnd(animated)
        // Already there: nothing on screen moves, so nothing would report it.
        let number = headingNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, number == self.headingNumber, self.watch.isHeading else { return }
            self.settle()
        }
        land(number, tries: isOpen ? Self.tries : 3)
    }

    /// Never against a finger, so only where one is reported.
    private static var tries: Int {
        if #available(iOS 18.0, macOS 15.0, *) { return 3 }
        return 0
    }

    private func land(_ number: Int, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, number == self.headingNumber, self.watch.isHeading, !self.settle() else { return }
            guard tries > 0 else { return self.watch.stops() }
            self.toEnd(false)
            self.land(number, tries: tries - 1)
        }
    }

    /// A jump to a message, away from the end.
    func jumps() {
        headingNumber += 1
        watch.stops()
        keyboard.hold.left()
        if !isOpen { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.open() } }
    }

    private func open() {
        guard !isOpen else { return }
        isOpen = true
        opened()
    }
}

/// Tells when a finger drags the chat, where the system reports it.
struct OnFingerScroll: ViewModifier {
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollPhaseChange { _, phase in action(phase == .interacting) }
        } else {
            content
        }
    }
}
