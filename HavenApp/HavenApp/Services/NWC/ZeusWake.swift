import Foundation
import Combine
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The payments waiting on Zeus (ZeusWakeRules). `NWCService.payInvoice`
/// registers each one by its request id; `ZeusWaitPill` shows while any has
/// gone `offerAfter` without a reply. Leaving the app marks them away; coming
/// back calls each one's `onReturn`, which re-sends if still unanswered.
@MainActor
final class ZeusWake: ObservableObject {
    static let shared = ZeusWake()

    /// A payment has waited `offerAfter` with no reply.
    @Published private(set) var waiting = false

    private struct Entry {
        var shown = false
        var away = false
        let onReturn: () -> Void
    }
    private var entries: [String: Entry] = [:]
    private var observers: [NSObjectProtocol] = []

    private init() {
        #if os(iOS)
        let resign = UIApplication.willResignActiveNotification
        let active = UIApplication.didBecomeActiveNotification
        #else
        let resign = NSApplication.willResignActiveNotification
        let active = NSApplication.didBecomeActiveNotification
        #endif
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: resign, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ZeusWake.shared.left() }
        })
        observers.append(center.addObserver(forName: active, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ZeusWake.shared.returned() }
        })
    }

    func register(_ id: String, onReturn: @escaping () -> Void) {
        entries[id] = Entry(onReturn: onReturn)
    }

    /// `offerAfter` passed with no reply.
    func show(_ id: String) {
        guard entries[id] != nil else { return }
        entries[id]?.shown = true
        publish()
    }

    /// Answered, or the wait is over.
    func finish(_ id: String) {
        guard entries.removeValue(forKey: id) != nil else { return }
        publish()
    }

    /// The person left the app since this request was registered and hasn't come back.
    func isAway(_ id: String) -> Bool { entries[id]?.away ?? false }

    /// `fips`: the saved link is FIPSWC, so open Zeus's wake link (Zeus
    /// answers over the mesh, then sends the person back to `nostrvault://wallet`).
    func openZeus(fips: Bool? = nil) {
        let fips = fips ?? FipswcLink.names(ConfigService.shared.config.nwcURI)
        guard let url = URL(string: fips ? FipswcLink.wakeURL : ZeusWakeRules.openURL) else { return }
        RelayProcessManager.shared.addLog("NWC: Opening Zeus for an unanswered payment", level: "INFO")
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    /// iPhone and iPad: Zeus is a phone app, always offered. Mac: only when an
    /// app there opens `zeusln:` (Zeus for iPad on Apple silicon).
    static var canOpenZeus: Bool {
        #if os(iOS)
        return true
        #else
        guard let url = URL(string: ZeusWakeRules.openURL) else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        #endif
    }

    private func left() {
        for id in entries.keys { entries[id]?.away = true }
    }

    private func returned() {
        let back = entries.filter { $0.value.away }
        for id in back.keys { entries[id]?.away = false }
        for entry in back.values { entry.onReturn() }
    }

    private func publish() {
        let now = entries.values.contains { $0.shown }
        guard now != waiting else { return }
        withAnimation(now ? Motion.bannerIn : Motion.bannerOut) { waiting = now }
    }
}
