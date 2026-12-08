import SwiftUI

/// Every pill in the lane, most important kind on top (see `docs/pills.md`).
/// The Mac draws this over the main window and over a sheet; iPhone and
/// iPad draw the same list in `AppBannerStack`, in a window of their own,
/// where each banner also reports where it is for taps.
struct PillLaneStack: View {
    var body: some View {
        VStack(spacing: 0) {
            ErrorNotificationBanner()
            PostActionNotificationBanner()
            ZapNotificationBanner()
            SignerWaitPill()
            FollowNotificationBanner()
            MediaUploadNotificationBanner()
            RelayActivityBanner()
            ActionToastBanner()
            FilterNoteBanner()
        }
        .padding(.top, PillStyle.gap)
    }
}

/// A bunker sign the person asked for (a reaction, a post) has gone unanswered
/// for 3 s: say we are waiting on their signer, so a slow approval reads as
/// waiting, not broken. Level 2 while pending (docs/pills.md); takes no taps.
struct SignerWaitPill: View {
    @ObservedObject private var signer = NIP46Service.shared

    var body: some View {
        if signer.waitingForSigner {
            PillSlot("signerWait", level: .result) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(Color.onAccent)
                    Text("Waiting for your signer…")
                        .lineLimit(1)
                }
                .pillCapsule(.accent)
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
