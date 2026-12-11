import SwiftUI

/// The one FIPS Node line in Mesh settings (iPhone, iPad and Mac): "Using
/// FIPS Node · npub1…" while it runs, "installed but not running" when idle,
/// and nothing when it isn't there (no install nudge yet). Detection only.
struct FipsNodeStatusRow: View {
    @ObservedObject private var probe = FipsNodeProbe.shared

    var body: some View {
        if let line = FipsNodeProbeLogic.statusLine(probe.state) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isRunning ? Color.havenOnline : Color.gray)
                    .frame(width: 8, height: 8)
                Text(line)
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(line))
        }
    }

    private var isRunning: Bool {
        if case .running = probe.state { return true }
        return false
    }

    /// The full npub and address for VoiceOver, not the shortened npub.
    private func accessibilityText(_ line: String) -> String {
        guard case let .running(npub, address) = probe.state else { return line }
        return ["Using FIPS Node", npub.map { "node \($0)" }, "address \(address)"]
            .compactMap { $0 }.joined(separator: ", ")
    }
}
