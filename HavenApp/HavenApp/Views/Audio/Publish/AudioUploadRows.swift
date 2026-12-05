import SwiftUI

/// One row per server while an episode or song uploads: ✅ / ⏳ / ❌ with
/// the reason (F4 design §1a step 4), plus the Vault note.
struct AudioUploadRows: View {
    @ObservedObject var service: AudioPublishService

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(service.order, id: \.self) { server in
                let status = service.rows[server] ?? .waiting
                HStack(spacing: 8) {
                    if status == .sending {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(status.symbol)
                    }
                    Text(URL(string: server)?.host ?? server)
                        .font(.appSystem(size: 13, weight: .medium))
                    Spacer()
                    Text(Self.caption(status))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if let note = service.vaultNote {
                Label(note, systemImage: "externaldrive.badge.exclamationmark")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
            }
        }
    }

    static func caption(_ status: AudioPublishPlan.Status) -> String {
        switch status {
        case .waiting: return "Waiting"
        case .sending: return "Sending"
        case .done: return "Has it"
        case .failed(let why): return why
        }
    }
}
