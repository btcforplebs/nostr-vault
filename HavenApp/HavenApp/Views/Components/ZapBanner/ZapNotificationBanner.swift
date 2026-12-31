import SwiftUI

// MARK: - Zap Notification Model

struct ZapNotification: Identifiable {
    let id = UUID()
    let recipientName: String
    let amountSats: Int
    var status: ZapStatus
    /// The bolt11 sent over NWC, kept while pending so "Pay in wallet app" can open the same one.
    var invoice: String?
    /// The wallet's own error words while pending ("Zeus said: Rate limit exceeded"), nil when it
    /// sent none or never answered.
    var walletWords: String?

    enum ZapStatus: Equatable {
        case sending
        /// Sent to the wallet, no answer yet: it may still pay, and our receipt will say so.
        case pending
        case success
        /// No answer and no receipt in time. Not "failed": it may still have paid.
        case unconfirmed
        /// Zeus or Minibits never replied and no receipt came: its request was lost, nothing will pay it.
        case neverReceived(WalletApp)
        case failed(String)
    }
}

// MARK: - Zap Notification Manager

@MainActor
class ZapNotificationManager: ObservableObject {
    static let shared = ZapNotificationManager()

    @Published var notifications: [ZapNotification] = []

    func addZap(recipientName: String, amountSats: Int) -> UUID {
        let notification = ZapNotification(
            recipientName: recipientName,
            amountSats: amountSats,
            status: .sending
        )
        withAnimation(Motion.bannerIn) {
            notifications.insert(notification, at: 0)
        }
        return notification.id
    }

    func markSuccess(id: UUID) {
        if let idx = notifications.firstIndex(where: { $0.id == id }) {
            withAnimation(Motion.fade) {
                notifications[idx].status = .success
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                withAnimation(Motion.bannerOut) {
                    self?.notifications.removeAll { $0.id == id }
                }
            }
        }
    }

    /// Stays up until the receipt comes (markSuccess) or the wait ends (markUnconfirmed).
    /// With `walletWords` (the wallet answered with an error) the pill shows them and goes to
    /// "not confirmed" after `ZapWalletWords.pillWait`; the receipt watch keeps its own time.
    func markPending(id: UUID, invoice: String, walletWords: String? = nil) {
        guard let idx = notifications.firstIndex(where: { $0.id == id }) else { return }
        notifications[idx].invoice = invoice
        notifications[idx].walletWords = walletWords
        withAnimation(Motion.fade) { notifications[idx].status = .pending }
        guard walletWords != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + ZapWalletWords.pillWait) { [weak self] in
            guard let self, self.notifications.first(where: { $0.id == id })?.status == .pending else { return }
            self.markUnconfirmed(id: id)
        }
    }

    /// × or swipe up on a pending pill: takes the pill down only. The zap's receipt watch and
    /// the "Zap again?" guard keep running, and a late receipt still marks the note zapped.
    func hide(id: UUID) {
        Motion.hide { notifications.removeAll { $0.id == id } }
    }

    /// Replaces the pending pill with "Zeus never got this zap" (WalletAppRules).
    func markNeverReceived(id: UUID, app: WalletApp) {
        guard let idx = notifications.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.fade) { notifications[idx].status = .neverReceived(app) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            withAnimation(Motion.bannerOut) {
                self?.notifications.removeAll { $0.id == id }
            }
        }
    }

    func markUnconfirmed(id: UUID) {
        guard let idx = notifications.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.fade) { notifications[idx].status = .unconfirmed }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            withAnimation(Motion.bannerOut) {
                self?.notifications.removeAll { $0.id == id }
            }
        }
    }

    func markFailed(id: UUID, message: String) {
        if let idx = notifications.firstIndex(where: { $0.id == id }) {
            withAnimation(Motion.fade) {
                notifications[idx].status = .failed(message)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                withAnimation(Motion.bannerOut) {
                    self?.notifications.removeAll { $0.id == id }
                }
            }
        }
    }
}

// MARK: - Zap Notification Banner (floating pill)

struct ZapNotificationBanner: View {
    @ObservedObject private var zapManager = ZapNotificationManager.shared
    @ObservedObject private var unlikeManager = UnlikeNotificationManager.shared

    var body: some View {
        VStack(spacing: 0) {
            if unlikeManager.isShowing {
                PillSlot("unlike", level: .result) {
                    UnlikePill(timeRemaining: unlikeManager.timeRemaining) {
                        unlikeManager.cancel()
                    }
                }
            }
            ForEach(zapManager.notifications) { notification in
                PillSlot("zap-\(notification.id)", level: notification.pillLevel) {
                    ZapPill(notification: notification) {
                        zapManager.hide(id: notification.id)
                    }
                }
            }
            ZeusWaitPill()
        }
    }
}

extension ZapNotification {
    var pillLevel: PillLevel {
        if case .failed = status { return .error }
        if case .neverReceived = status { return .error }
        return .result
    }
}

// MARK: - Zap Pill

struct ZapPill: View {
    let notification: ZapNotification
    /// Takes a pending pill down (ZapNotificationManager.hide); other pills go by themselves.
    var onHide: (() -> Void)? = nil
    @State private var pulseOpacity: Double = 1.0
    /// Follows the finger up, as PostActionPill.
    @State private var dragOffset: CGFloat = 0
    private static let hideThreshold: CGFloat = -32
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 6) {
            // Status icon
            statusIcon

            // Label
            Text(pillLabel)

            // Sats amount
            Text("\(notification.amountSats) sats")
                .monospacedDigit()

            if let payURL {
                PillButton("Pay in wallet app") { openURL(payURL) }
            }

            if let hide = hideAction {
                Button(action: hide) {
                    Image(systemName: "xmark")
                        .font(PillSize.regular.iconFont)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        // With a button, its 44 pt sets the height (as UnlikePill).
        .pillCapsule(tone, vertical: (payURL == nil && hideAction == nil) ? nil : 0,
                     // With the × a pending pill can run to two lines on an iPhone.
                     wraps: notification.status == .pending)
        .offset(y: dragOffset)
        .opacity(1 - Double(min(1, abs(dragOffset) / 80)) * 0.6)
        // .gesture, not high priority, so the buttons' taps still win.
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    guard hideAction != nil else { return }
                    dragOffset = min(0, value.translation.height)
                }
                .onEnded { value in
                    if let hide = hideAction, value.translation.height < Self.hideThreshold { hide() }
                    Motion.rest($dragOffset)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(hideAction == nil ? "" : "Swipe up to hide. The zap is still watched for.")
        .modifier(PayInWalletAction(url: payURL, open: openURL))
        .modifier(HideZapPillAction(hide: hideAction))
    }

    /// Only a pending pill can be hidden: it may sit there for minutes.
    private var hideAction: (() -> Void)? {
        notification.status == .pending ? onHide : nil
    }

    /// The same invoice we sent over NWC, never a new one: an invoice pays once, so if the NWC
    /// request also lands the second try fails at the wallet, and the receipt watch says Zapped.
    /// "Wallet app", not a wallet's name: iOS picks whichever app claims `lightning:`.
    private var payURL: URL? {
        guard notification.status == .pending, let invoice = notification.invoice, !invoice.isEmpty else { return nil }
        return URL(string: "lightning:\(invoice)")
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch notification.status {
        case .sending:
            Image(systemName: "bolt.fill")
                .font(PillSize.regular.iconFont)
                .opacity(pulseOpacity)
                .onAppear {
                    // Same reason as the feed skeleton: without the guard the
                    // bolt would sit dimmed at 0.4 for the whole send.
                    guard let loop = Motion.ambientPulse else { return }
                    withAnimation(loop) { pulseOpacity = 0.4 }
                }
        case .success, .pending:
            Image(systemName: "bolt.fill")
                .font(PillSize.regular.iconFont)
        case .unconfirmed:
            Image(systemName: "clock")
                .font(PillSize.regular.iconFont)
        case .neverReceived:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(PillSize.regular.iconFont)
        case .failed:
            Image(systemName: "xmark")
                .font(PillSize.regular.iconFont)
        }
    }

    private var accessibilityText: String {
        if case .neverReceived(let app) = notification.status {
            return "\(WalletAppRules.neverReceivedMessage(app)) \(notification.amountSats) sats"
        }
        return "\(pillLabel), \(notification.amountSats) sats"
    }

    private var pillLabel: String {
        switch notification.status {
        case .sending: return "Zapping \(notification.recipientName)"
        case .pending: return notification.walletWords ?? "Sent, waiting for your wallet"
        case .success: return "Zapped \(notification.recipientName)"
        case .unconfirmed: return "Zap not confirmed yet"
        case .neverReceived(let app): return WalletAppRules.neverReceivedTitle(app)
        case .failed:  return "Zap failed"
        }
    }

    private var tone: PillTone {
        switch notification.status {
        case .sending: return .accent
        case .pending: return .accent
        case .success: return .success
        case .unconfirmed: return .neutral
        case .neverReceived: return .error
        case .failed:  return .error
        }
    }
}

/// VoiceOver reaches "Pay in wallet app" as an action, since the pill reads as one element.
private struct PayInWalletAction: ViewModifier {
    let url: URL?
    let open: OpenURLAction

    func body(content: Content) -> some View {
        if let url {
            content.accessibilityAction(named: "Pay in wallet app") { open(url) }
        } else {
            content
        }
    }
}

/// VoiceOver reaches the × as "Hide".
private struct HideZapPillAction: ViewModifier {
    let hide: (() -> Void)?

    func body(content: Content) -> some View {
        if let hide {
            content.accessibilityAction(named: "Hide", hide)
        } else {
            content
        }
    }
}
