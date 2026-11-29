import SwiftUI

/// The relay page's Log section: what this app run saw from one relay,
/// newest first (`RelayStatusBook`, last 100 lines), with Copy log and
/// Check now. Kept in memory only, never sent anywhere (A-O10).
struct RelayLogList: View {
    let url: String
    let status: RelayStatusBook.RelayStatus?
    /// Still checking: Check now waits.
    let checking: Bool
    let checkNow: () -> Void

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var lines: [String] {
        RelayStatusLine.logLines(status) { Self.clock.string(from: $0) }
    }

    var body: some View {
        let lines = self.lines
        Section {
            if lines.isEmpty {
                Text("Nothing yet in this app run.")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .textSelection(.enabled)
                }
            }
            HStack(spacing: 16) {
                Button("Copy log") {
                    PlatformClipboard.copy(([url] + lines).joined(separator: "\n"))
                    ActionToastManager.shared.show(icon: "doc.on.doc", message: "Log copied")
                }
                .disabled(lines.isEmpty)
                Button("Check now", action: checkNow)
                    .disabled(checking)
            }
            .buttonStyle(.borderless)
            .foregroundColor(.accentText)
        } header: {
            Text("Log")
        } footer: {
            Text("Kept on this device for this app run only. Never sent anywhere.")
        }
    }
}
