import Foundation

/// The words and dot the Relays page shows for one relay (Relays page plan
/// A-O10, RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3), from what the
/// app's sockets saw (`RelayStatusBook`) and the page's own speed check.
/// Twin of Android's `relay/RelayStatusLine.kt` (D-O10). Free of app types
/// so `MediaLogicTests` can compile it.
enum RelayStatusLine {
    /// Green online, yellow connecting or slow, red not answering, grey
    /// switched off or not known yet.
    enum Dot: Equatable { case green, yellow, red, grey }

    /// The page's speed check without the UI type: a speed, a reason it
    /// didn't answer, or still checking.
    struct Probe: Equatable {
        var ms: Int?
        var why: String?
        var checking = false
    }

    struct Line: Equatable {
        let dot: Dot
        /// "Online · 120 ms", "Slow · 720 ms", "Not answering · timed out",
        /// "Asks to sign in", "Sign-in refused".
        let text: String
        let online: Bool
        /// Show the "Signed in" badge.
        let signedIn: Bool
    }

    static let slowMs = 500

    /// One relay's line. `on` false greys the dot only: the words still say
    /// what the relay is doing, so a switched-off relay can be judged before
    /// it is switched back on.
    static func line(_ status: RelayStatusBook.RelayStatus?, probe: Probe?, on: Bool = true) -> Line {
        let socketUp = status?.link == .online
        let ms = probe?.ms ?? status?.speedMs
        let dot: Dot, words: String, online: Bool
        if socketUp || probe?.ms != nil {
            let slow = (ms ?? 0) > slowMs
            dot = slow ? .yellow : .green
            words = (slow ? "Slow" : "Online") + (ms.map { " · \($0) ms" } ?? "")
            online = true
        } else if status?.link == .connecting || probe?.checking == true {
            (dot, words, online) = (.yellow, "Connecting", false)
        } else if let why = probe?.why ?? status?.lastError {
            (dot, words, online) = (.red, "Not answering · \(why)", false)
        } else {
            (dot, words, online) = (.grey, "Not checked yet", false)
        }
        let text: String
        switch status?.signIn {
        case .asked?: text = "Asks to sign in"
        case .refused?: text = "Sign-in refused"
        default: text = words
        }
        return Line(dot: on ? dot : .grey, text: text, online: online, signedIn: status?.signIn == .signedIn)
    }

    /// "5 of 6 relays online" and its dot: green all, yellow some, red none.
    /// nil with no relay switched on.
    static func summary(_ onlineByRelay: [String: Bool]) -> (text: String, dot: Dot)? {
        let m = onlineByRelay.count
        guard m > 0 else { return nil }
        let n = onlineByRelay.values.filter { $0 }.count
        let dot: Dot = n == m ? .green : n == 0 ? .red : .yellow
        return ("\(n) of \(m) relays online", dot)
    }

    /// The Sign-in section's value.
    static func signInText(_ status: RelayStatusBook.RelayStatus?) -> String {
        switch status?.signIn {
        case nil, .notAsked?: return "Not asked"
        case .asked?: return "Asks to sign in"
        case .signedIn?: return "Signed in"
        case .refused?:
            if let detail = status?.signInDetail, !detail.trimmingCharacters(in: .whitespaces).isEmpty {
                return "Refused: \(detail)"
            }
            return "Sign-in refused"
        }
    }

    /// Log lines newest first, "14:02 Connected", a repeat as "(×3)";
    /// `time` formats a clock time.
    static func logLines(_ status: RelayStatusBook.RelayStatus?, time: (Date) -> String) -> [String] {
        (status?.log ?? []).reversed().map { line in
            time(line.at) + " " + line.text + (line.repeats > 1 ? " (×\(line.repeats))" : "")
        }
    }
}
