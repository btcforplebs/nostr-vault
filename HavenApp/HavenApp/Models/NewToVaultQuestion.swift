import Foundation

/// Setup's second question, for people who already use Nostr: "New to Nostr
/// Vault?" (Logen 2026-11-05, PLANS/NV_FIRST_RUN_ENTRY_PLAN_2026_11_05.md).
/// Yes brings their notes from their relays. No copies from their other
/// vault (OtherVaultCopy); when it can't be reached, the relays again. A
/// backup zip is not offered here any more: it is restored from the Vault
/// tab.
///
/// Pure Foundation so MediaLogicTests can test the routing.
enum NewToVaultQuestion {
    /// The wizard's step number for the question. (15 is "Who showed you
    /// this app?", ReferrerStep, asked only of people new to Nostr.)
    static let step = 16

    /// Yes, new to Nostr Vault: the relay check, then the import tour.
    static let relayImportStep = 14

    /// The step that leads to the question, for Back: your key.
    static let previous = 12

    /// The steps after "Bring an account", for the step dots. The Mac ends on
    /// the done screen. No "Who showed you this app?" (15): that is only for
    /// people new to Nostr (Logen 2026-11-05).
    static func steps(isIOS: Bool) -> [Int] {
        [previous, step, relayImportStep, 13] + (isIOS ? [] : [8])
    }

    // MARK: Words

    static let title = "New to Nostr Vault?"
    static let subtitle = "Your notes are already on Nostr. Bring them in from your relays, or copy them from your other vault."
    static let yes = "Yes, bring my notes from my relays"
}
