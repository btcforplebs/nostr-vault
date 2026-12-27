import Foundation

/// The wallet a zap or boost started with, read at the tap
/// (`ZapPayer.activeWallet`). Looking up the address, signing and the invoice
/// take seconds, long enough to disconnect it or pick another one: what hasn't
/// been sent by then isn't sent at all, never paid from a wallet nobody chose.
/// Holds no secret. Pure, so MediaLogicTests runs it as it is.
struct PayingWallet: Equatable {
    /// "Pay zaps with" at the tap.
    let wallet: ZapWallet
    /// The wallet links gone by then: the same link connected again is another turn.
    let turn: NWCLinkTurn
    /// A wallet link was saved. The first one ever connected doesn't change `turn`.
    let linked: Bool
    /// The app that pays, for its words. The built-in wallet is `.other`.
    let app: WalletApp

    init(wallet: ZapWallet, turn: NWCLinkTurn, linked: Bool, app: WalletApp) {
        self.wallet = wallet
        self.turn = turn
        self.linked = linked
        self.app = wallet == .nwc ? app : .other
    }

    /// Whether the wallet that would pay `now` is still this one.
    func holds(now: PayingWallet) -> Bool {
        wallet == now.wallet && (wallet == .cashu || holdsLink(turn: now.turn, linked: now.linked))
    }

    /// The saved wallet link is still the one from the tap.
    func holdsLink(turn: NWCLinkTurn, linked: Bool) -> Bool {
        self.turn == turn && self.linked == linked
    }

    /// The app to name when the wallet never answered (`WalletAppRules.unansweredZapEnd`).
    /// `.other` once its link is gone: nobody hears it any more, so nothing
    /// proves that it never got the zap.
    func appIfUnanswered(now: PayingWallet) -> WalletApp {
        holdsLink(turn: now.turn, linked: now.linked) ? app : .other
    }

    /// Thrown instead of paying. Nothing was sent.
    struct Changed: Error, LocalizedError, Equatable {
        static let words = "Your wallet was disconnected or switched, so nothing was sent."
        var errorDescription: String? { Self.words }
    }
}
