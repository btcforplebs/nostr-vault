import Foundation

// Zaps that went through but looked failed (RESEARCH/NV_MINIBITS_ZAP_REVIEW_2026_11_19.md,
// Logen 2026-11-19). Pure rules, shared with MediaLogicTests: how long to wait for the wallet,
// which receipt is ours, and when a second zap to the same note should ask first.

/// How long a zap waits for each answer.
enum ZapWait {
    /// Reaching the wallet's NWC relay and sending `pay_invoice`. Nothing has been sent before
    /// this, so running out of time here is a real failure.
    static let connect: TimeInterval = 15
    /// The wallet's reply once `pay_invoice` is out. Paid zaps took up to 96 s on 2026-11-19, so
    /// 15 s called most of them failed. Running out of time here means "may still pay", not failed.
    static let reply: TimeInterval = 90
    /// How long to look for our own zap receipt (kind 9735), from when the invoice is paid.
    /// Push-woken wallets such as Minibits can pay minutes later (cashu design §6c), so this is
    /// the pending zap's whole `ZapPendingGuard.window`, not 30 s past the reply wait.
    static let receipt: TimeInterval = 600
    /// Between two looks for the receipt.
    static let receiptPoll: TimeInterval = 6
}

/// What a zap's NWC wait comes to when the wallet hasn't said paid or failed.
enum ZapWaitOutcome: Equatable {
    /// Nothing reached the wallet: the zap did not happen.
    case failed
    /// The request is out; the wallet may still pay. The receipt decides.
    case pending

    /// Out of time, or the socket went away, with or without `pay_invoice` sent.
    static func noAnswer(requestSent: Bool) -> ZapWaitOutcome { requestSent ? .pending : .failed }
}

/// Whether a kind 9735 receipt is the one for our zap.
enum ZapReceiptMatch {
    /// - Parameters:
    ///   - publisher: the recipient's LNURL `nostrPubkey`, when it names one. A receipt from anyone
    ///     else is not trusted (ZapValidationService), even if it quotes our request.
    ///   - zapRequestId: our signed 9734's id, which the server copies into `description`.
    ///   - invoice: the bolt11 we paid, which the server copies into `bolt11`.
    static func matches(receiptPubkey: String, tags: [[String]], zapRequestId: String, invoice: String,
                        publisher: String?) -> Bool {
        if let publisher, !publisher.isEmpty, receiptPubkey.lowercased() != publisher.lowercased() { return false }
        if let bolt11 = value("bolt11", in: tags), !invoice.isEmpty,
           bolt11.lowercased() == invoice.lowercased() { return true }
        guard let description = value("description", in: tags),
              let data = description.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = request["id"] as? String else { return false }
        return !zapRequestId.isEmpty && id.lowercased() == zapRequestId.lowercased()
    }

    private static func value(_ name: String, in tags: [[String]]) -> String? {
        tags.first { $0.count >= 2 && $0[0] == name }?[1]
    }
}

/// The account a payment is locked to when Send is tapped. Looking up the address, signing and the
/// invoice take seconds, long enough to switch accounts: the rest would then be signed by, and paid
/// from, an account nobody picked.
enum PayingAccount {
    static let changed = "You switched accounts, so this wasn't sent."

    /// Checked before signing, on the signed request (`signer`), and before paying.
    static func holds(_ atTap: String, activeNow: String, signer: String? = nil) -> Bool {
        let locked = atTap.lowercased()
        return activeNow.lowercased() == locked && (signer.map { $0.lowercased() == locked } ?? true)
    }
}

/// Payments still on their way, by what they pay, so a second tap asks before paying again
/// (the 2x 1,000 sats to the same address 26 s apart on 2026-11-19). A payment counts from the
/// tap, not from when the invoice is paid: looking up the address, signing and the invoice can
/// take many seconds. Each payment has its own id, so a second one that fails before paying
/// never clears a first one that may still settle.
struct ZapPendingGuard: Codable, Equatable {
    /// A payment still being prepared stops counting after this.
    static let window: TimeInterval = 600
    /// One that was handed to a wallet and never got a clear answer keeps asking this long,
    /// also after the app is restarted.
    static let unclearWindow: TimeInterval = 86_400

    private struct Entry: Codable, Equatable {
        let id: UUID
        var at: Date
        /// Handed to the wallet: it may settle even if the app stops now.
        var paying = false

        func counts(_ now: Date) -> Bool {
            now.timeIntervalSince(at) < (paying ? ZapPendingGuard.unclearWindow : ZapPendingGuard.window)
        }
    }

    private var started: [String: [Entry]] = [:]

    /// One key per zapped thing: the note, else the stream or article address, else the person.
    static func key(noteId: String, address: String?, pubkey: String) -> String {
        if !noteId.isEmpty { return "e:\(noteId.lowercased())" }
        if let address, !address.isEmpty { return "a:\(address)" }
        return "p:\(pubkey.lowercased())"
    }

    func isPending(_ key: String, now: Date = Date()) -> Bool {
        (started[key] ?? []).contains { $0.counts(now) }
    }

    /// The tap. Returns the payment's id for `paying` and `end`.
    mutating func begin(_ key: String, now: Date = Date()) -> UUID {
        let entry = Entry(id: UUID(), at: now)
        started[key, default: []].append(entry)
        return entry.id
    }

    /// The invoice goes to the wallet now.
    mutating func paying(_ key: String, _ id: UUID, now: Date = Date()) {
        guard let i = started[key]?.firstIndex(where: { $0.id == id }) else { return }
        started[key]?[i].at = now
        started[key]?[i].paying = true
    }

    /// Paid, or it definitely won't be.
    mutating func end(_ key: String, _ id: UUID) {
        started[key]?.removeAll { $0.id == id }
        if started[key]?.isEmpty == true { started[key] = nil }
    }

    /// What outlives the app: payments a wallet may still settle.
    func unclear(now: Date = Date()) -> ZapPendingGuard {
        var kept = ZapPendingGuard()
        kept.started = started.compactMapValues { entries in
            let open = entries.filter { $0.paying && $0.counts(now) }
            return open.isEmpty ? nil : open
        }
        return kept
    }
}

/// The app's one `ZapPendingGuard`. Payments a wallet may still settle are kept on this device,
/// so the app being closed during a payment (opening Zeus, for example) doesn't forget them.
@MainActor
final class PendingPayments {
    static let shared = PendingPayments()
    private static let storeKey = "payments.unclear"

    private var state: ZapPendingGuard
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        state = defaults.data(forKey: Self.storeKey)
            .flatMap { try? JSONDecoder().decode(ZapPendingGuard.self, from: $0) }?.unclear() ?? ZapPendingGuard()
    }

    func isPending(_ key: String) -> Bool { state.isPending(key) }

    /// Counts a payment from this tap on. When one is already on its way, `askAgain` decides;
    /// nil means it said no.
    func claim(_ key: String, askAgain: () async -> Bool) async -> UUID? {
        if state.isPending(key) {
            guard await askAgain() else { return nil }
        }
        return state.begin(key)
    }

    /// A payment made of several parts (a boost): pending until `work` comes back with nothing
    /// unclear in it, whether or not the screen that started it is still open.
    func run<Out>(_ key: String, unclear: (Out) -> Bool, work: () async -> Out) async -> Out {
        let id = state.begin(key)
        paying(key, id)
        let out = await work()
        if !unclear(out) { end(key, id) }
        return out
    }

    func paying(_ key: String, _ id: UUID) { state.paying(key, id); save() }
    func end(_ key: String, _ id: UUID) { state.end(key, id); save() }

    /// Factory Reset: they are kept by who was paid.
    func forgetForReset() {
        state = ZapPendingGuard()
        defaults.removeObject(forKey: Self.storeKey)
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(state.unclear()), forKey: Self.storeKey)
    }
}

/// "Zap:" and "NWC:" lines are also written to relay.log, so a zap that looked failed can be
/// read back off the device afterwards (they used to live only in memory).
enum ZapLogLine {
    static func isZapLine(_ message: String) -> Bool { message.hasPrefix("Zap:") || message.hasPrefix("NWC:") }

    /// In the relay's own `2006/01/02 15:04:05 LEVEL message` shape, which the log parser reads
    /// back into Settings > Logs with its level.
    static func line(_ message: String, level: String, at date: Date = Date()) -> String {
        "\(stamp.string(from: date)) \(level.uppercased()) \(message.replacingOccurrences(of: "\n", with: " "))\n"
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return f
    }()
}
