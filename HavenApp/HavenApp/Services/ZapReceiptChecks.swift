import Foundation

/// Checks the zap receipts on screen, each once: its signatures, then the
/// payee's wallet service (`ZapReceiptCheck`).
@MainActor
final class ZapReceiptChecks: ObservableObject {
    static let shared = ZapReceiptChecks()

    /// By the whole receipt. Missing: still being checked, so nothing is said yet.
    @Published private(set) var checked: [ZapReceiptCheck.Key: Bool] = [:]
    private var running = Set<ZapReceiptCheck.Key>()
    /// Wallet services that couldn't be asked are asked again after this.
    private var askAgainAt: [ZapReceiptCheck.Key: Date] = [:]
    private static let askAgainAfter: TimeInterval = 60
    /// How long a payee's profile, which names the service, may take to load.
    private static let profileWait = 16

    /// How many of `receipts` are not checked.
    func notChecked(_ receipts: [NostrEvent], recipients: Set<String>) -> Int {
        ZapReceiptCheck.notChecked(receipts, recipients: recipients, answers: checked)
    }

    func check(_ receipts: [NostrEvent], recipients: Set<String>) {
        let now = Date()
        for receipt in receipts {
            let key = ZapReceiptCheck.Key(receipt)
            guard !running.contains(key), checked[key] == nil || askAgainAt[key].map({ $0 <= now }) == true,
                  let payee = ZapReceiptCheck.payee(of: receipt.tags, recipients: recipients) else { continue }
            running.insert(key)
            Task {
                defer { running.remove(key) }
                let signaturesHold = await Task.detached(priority: .utility) { Self.signaturesHold(receipt) }.value
                let service = signaturesHold ? await Self.service(of: payee) : nil
                askAgainAt[key] = signaturesHold && service == nil ? Date().addingTimeInterval(Self.askAgainAfter) : nil
                let result = ZapReceiptCheck.isChecked(signedBy: receipt.pubkey, service: service, signaturesHold: signaturesHold)
                if checked[key] != result { checked[key] = result }
            }
        }
    }

    private static func service(of payee: String) async -> String? {
        if NostrService.shared.profiles[payee] == nil {
            NostrService.shared.fetchMissingProfiles(for: [payee])
            for _ in 0..<profileWait where NostrService.shared.profiles[payee] == nil {
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        return await ZapValidationService.authorizedPublisher(for: payee)
    }

    private nonisolated static func signaturesHold(_ receipt: NostrEvent) -> Bool {
        guard let request = receipt.tags.first(where: { $0.count >= 2 && $0[0] == "description" })?[1],
              ownSignatureHolds(receipt) else { return false }
        return NostrEventVerifier.isValid(json: request)
    }

    /// The receipt's own: its id is the hash of what it says, signed by its key.
    nonisolated static func ownSignatureHolds(_ receipt: NostrEvent) -> Bool {
        guard let data = try? JSONEncoder().encode(receipt), let json = String(data: data, encoding: .utf8) else { return false }
        return NostrEventVerifier.isValid(json: json)
    }
}
