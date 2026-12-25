import Foundation

/// Checks the zap receipts on screen, each once: its signatures, then the
/// payee's wallet service (`ZapReceiptCheck`).
@MainActor
final class ZapReceiptChecks: ObservableObject {
    static let shared = ZapReceiptChecks()

    /// By receipt id. Missing: still being checked, so nothing is said yet.
    @Published private(set) var checked: [String: Bool] = [:]
    private var running = Set<String>()
    /// Wallet services that couldn't be asked are asked again after this.
    private var askAgainAt: [String: Date] = [:]
    private static let askAgainAfter: TimeInterval = 60
    /// How long a payee's profile, which names the service, may take to load.
    private static let profileWait = 16

    /// How many of `receipts` are not checked.
    func notChecked(_ receipts: [NostrEvent], recipients: Set<String>) -> Int {
        receipts.filter {
            ZapReceiptCheck.payee(of: $0.tags, recipients: recipients) == nil || checked[$0.id] == false
        }.count
    }

    func check(_ receipts: [NostrEvent], recipients: Set<String>) {
        let now = Date()
        for receipt in receipts where !running.contains(receipt.id) {
            guard checked[receipt.id] == nil || askAgainAt[receipt.id].map({ $0 <= now }) == true,
                  let payee = ZapReceiptCheck.payee(of: receipt.tags, recipients: recipients) else { continue }
            running.insert(receipt.id)
            Task {
                defer { running.remove(receipt.id) }
                let signaturesHold = await Task.detached(priority: .utility) { Self.signaturesHold(receipt) }.value
                let service = signaturesHold ? await Self.service(of: payee) : nil
                askAgainAt[receipt.id] = signaturesHold && service == nil ? Date().addingTimeInterval(Self.askAgainAfter) : nil
                let result = ZapReceiptCheck.isChecked(signedBy: receipt.pubkey, service: service, signaturesHold: signaturesHold)
                if checked[receipt.id] != result { checked[receipt.id] = result }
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
              let data = try? JSONEncoder().encode(receipt), let json = String(data: data, encoding: .utf8) else { return false }
        return NostrEventVerifier.isValid(json: json) && NostrEventVerifier.isValid(json: request)
    }
}
