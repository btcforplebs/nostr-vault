import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Runs work once the frame being built now is on screen.
///
/// A tap that changes state and then does something slow in the same turn
/// shows nothing until the slow part ends. Changing the state, then doing
/// the slow part here, puts the change on screen first: the finger gets an
/// answer within a frame even while the slow part runs.
@MainActor
enum NextFrame {
    static func run(_ work: @escaping @MainActor () -> Void) {
        #if os(iOS)
        OneShotDisplayLink.start(work)
        #else
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { work() }
        #endif
    }
}

#if os(iOS)
/// A display link that fires once, at the next screen refresh, and stops.
@MainActor
private final class OneShotDisplayLink: NSObject {
    private var work: (@MainActor () -> Void)?
    private var link: CADisplayLink?

    static func start(_ work: @escaping @MainActor () -> Void) {
        let target = OneShotDisplayLink()
        target.work = work
        // The link holds its target until invalidated.
        let link = CADisplayLink(target: target, selector: #selector(fire))
        target.link = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func fire() {
        link?.invalidate()
        link = nil
        let work = self.work
        self.work = nil
        work?()
    }
}
#endif
