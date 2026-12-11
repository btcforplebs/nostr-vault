import SwiftUI

/// Settings › Relays' health line (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md
/// §3): one line at the top saying in plain words whether it all works, with
/// one button when it doesn't. The words and the rule are
/// `RelaysPageLogic.health`. Read as one element, so VoiceOver says a change
/// once. Twin of web `settings/RelaysHealth.jsx`.
struct RelaysHealthRow: View {
    let line: RelaysPageLogic.Line
    let fix: (RelaysPageLogic.Fix) -> Void
    let checkAgain: () -> Void
    var locked = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    RelayStatusDot(dot: line.dot, size: 10)
                    Text(line.text)
                        .font(.appBody.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                if line.fix != nil || line.check {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        if line.check {
                            Button(RelaysPageLogic.Health.checkAgain, action: checkAgain)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        if let f = line.fix {
                            Button(RelaysPageLogic.Health.fix) { fix(f) }
                                .buttonStyle(.borderedProminent)
                                .tint(.havenPurple)
                                .controlSize(.small)
                                .disabled(locked)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}
