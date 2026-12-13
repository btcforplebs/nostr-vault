import SwiftUI

/// "Waiting for Zeus…" with "Open Zeus", app-wide, for any zap or payment on a
/// Zeus link that has gone `ZeusWakeRules.offerAfter` without a reply. Zeus
/// only answers while it runs; coming back re-sends the same request
/// (`ZeusWake`). On a Mac with no app for `zeusln:` the button is left out.
struct ZeusWaitPill: View {
    @ObservedObject private var wake = ZeusWake.shared

    var body: some View {
        if wake.waiting {
            let canOpen = ZeusWake.canOpenZeus
            PillSlot("zeusWait", level: .result) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(Color.onAccent)
                    Text(ZeusWakeRules.waitingText)
                        .lineLimit(1)
                    if canOpen {
                        PillButton(ZeusWakeRules.openTitle) { wake.openZeus() }
                    }
                }
                // With the button, its 44 pt sets the height (as UnlikePill).
                .pillCapsule(.accent, vertical: canOpen ? 0 : nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ZeusWakeRules.waitingText)
                .modifier(OpenZeusAction(enabled: canOpen) { wake.openZeus() })
            }
        }
    }
}

/// VoiceOver reaches "Open Zeus" as an action, since the pill reads as one element.
private struct OpenZeusAction: ViewModifier {
    let enabled: Bool
    let open: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: ZeusWakeRules.openTitle, open)
        } else {
            content
        }
    }
}
