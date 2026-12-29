import Foundation

/// The last part of sending a waiting post (`MediaPostQueue`), once its media
/// is hosted: sign, check, send.
///
/// The post can be discarded in Settings at any moment, also while its photo
/// uploads or a remote signer thinks. The send works on its own copy, so it
/// used to publish a post that was no longer waiting. It is asked for again
/// here, with nothing in between the last question and the send.
enum QueuedPostDelivery {
    enum Outcome: Equatable {
        /// Discarded before it went out; nothing was sent.
        case discarded
        case notSigned
        /// Signed, but not as the account that wrote it; nothing was sent.
        case wrongAccount
        case sent
        /// Handed to its relays and none took it.
        case notTaken
    }

    /// `send` returns false when no relay took it.
    @MainActor
    static func run<Event>(isWaiting: () -> Bool, sign: () async -> Event?, isRightAccount: (Event) -> Bool,
                           send: (Event) async -> Bool) async -> Outcome {
        guard isWaiting() else { return .discarded }
        let event = await sign()
        guard isWaiting() else { return .discarded }
        guard let event else { return .notSigned }
        guard isRightAccount(event) else { return .wrongAccount }
        return await send(event) ? .sent : .notTaken
    }
}
