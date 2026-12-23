import SwiftUI

/// The one pill for what came in while the app was away. The app coming back
/// from the background opens a `ReturnWindow`; every arrival pill raised
/// inside it is counted here instead of getting a top pill and a sound of
/// its own, and the first one puts up a single bottom pill, with one sound,
/// pointing at the Vault. Tapping it opens the Vault; when only messages came
/// in, it points at Messages and opens the inbox, or the one group's chat
/// (`ReturnSummary.onlyMessages`). Once the window closes,
/// arrivals get the ordinary top pill again (`docs/pills.md`).
@MainActor
final class ReturnPillManager: ObservableObject {
    static let shared = ReturnPillManager()
    private init() {}

    @Published private(set) var summary = ReturnSummary()
    /// On screen, or about to be: it is laid out unseen first, since how far
    /// the Post button makes way depends on how tall it turns out.
    @Published private(set) var isShowing = false
    /// Risen into view.
    @Published private(set) var isUp = false

    private var window: ReturnWindow?
    /// Each gathered group's alert extras (relay and group id), by the name
    /// the summary counts it under, so a tap can open that chat.
    private var groupCarried: [String: [AnyHashable: Any]] = [:]
    private var hideTask: Task<Void, Never>?

    /// How an arrival pill went.
    enum Gathered {
        /// Not gathering: show the ordinary top pill.
        case no
        /// Counted, and it is the first: play the one sound.
        case first
        /// Counted, silently.
        case added
    }

    /// The app is back from the background (or has just launched): start
    /// gathering. A pill still up from the last return goes.
    func beginReturn(now: Date = Date()) {
        hideTask?.cancel()
        window = ReturnWindow(returnedAt: now)
        summary = ReturnSummary()
        groupCarried = [:]
        hide()
    }

    /// The app left the foreground: nothing more is gathered into a pill
    /// nobody can see.
    func endReturn() {
        hideTask?.cancel()
        window = nil
        hide()
    }

    /// Called for every arrival pill before it is drawn. `createdAt` is
    /// the event's own time, when known (see `ReturnWindow.arrive`).
    func gather(type: String, key: String, createdAt: Date? = nil, group: String? = nil,
                carried: [AnyHashable: Any] = [:], now: Date = Date()) -> Gathered {
        guard var w = window, w.arrive(at: now, createdAt: createdAt) else { return .no }
        window = w
        let first = summary.isEmpty
        // The folded strangers' alert keeps one id however many follow, and
        // each call is one more stranger, so each counts.
        summary.add(type: type, key: type == "followers" ? UUID().uuidString : key, group: group)
        if type == GroupAlertRule.type { groupCarried[GroupAlertRule.title(groupName: group)] = carried }
        if !isShowing {
            // First, or a late one bringing the pill back (silently).
            isShowing = true
        }
        scheduleHide(now: now)
        return first ? .first : .added
    }

    /// The pill was tapped: open the Vault's "Vault" list, everything new;
    /// only messages, the inbox, or straight into the one group.
    func open() {
        let summary = summary
        let carried = summary.onlyGroup.flatMap { groupCarried[$0] }
        endReturn()
        if let carried {
            LocalNotificationService.openGroup(carried, messageId: "")
        } else if summary.onlyMessages {
            NotificationCenter.default.post(name: .havenOpenDMInbox, object: nil)
        } else {
            // At the top, where the newest is, as a top pill's tap.
            LocalNotificationService.openVaultTop(npub: nil)
        }
    }

    private func scheduleHide(now: Date) {
        guard let until = window?.showsUntil else { return }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSince(now))))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// The pill has been measured: it rises, the Post button makes way and
    /// the bars come back, from one frame on one spring.
    func rise(lift: CGFloat) {
        guard isShowing, !isUp else { return }
        withAnimation(Motion.tapOpen) {
            isUp = true
            FloatingButtonRow.shared.setLift(lift)
        }
        #if os(iOS)
        // The full tab bar, so the tab is there to point at.
        ChromeCollapse.shared.returnUnasked()
        #endif
    }

    private func hide() {
        guard isShowing else { return }
        withAnimation(Motion.tapOpen) {
            isShowing = false
            isUp = false
            FloatingButtonRow.shared.setLift(0)
        }
    }
}
