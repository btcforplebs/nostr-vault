import SwiftUI

/// The wallet card's line for a FIPSWC wallet (Zeus over the FIPS mesh): the
/// §2.7 state in a few words and the one step that fixes it. Pay and balance
/// never fall back to a relay, so this line is the only thing that changes.
struct NWCFipswcStatusRow: View {
    @EnvironmentObject private var configService: ConfigService
    @ObservedObject private var status = FipswcStatus.shared

    var body: some View {
        HStack(spacing: 8) {
            icon
            Text(status.state.text())
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let title = status.state.actionTitle {
                if status.state.opensConnectionSettings {
                    // Revoked: the new link from Zeus is pasted in Connection & backup.
                    NavigationLink {
                        WalletSettingsView()
                            .environmentObject(configService)
                            .navigationTitle("Connection & backup")
                    } label: {
                        Text(title)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("fipswcPasteNewLink")
                } else {
                    Button(title) { status.act() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("fipswcStatusRow")
    }

    @ViewBuilder private var icon: some View {
        switch status.state {
        case .ready:
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundColor(.green)
        case .connecting:
            ProgressView().controlSize(.small)
        default:
            Image(systemName: "exclamationmark.circle").foregroundColor(.orange)
        }
    }
}
