#if os(macOS)
import SwiftUI

/// "FIPS Node" on the Mac's Devices page: whether Nostr Vault has its
/// checked link to the node (`FipsNodeLink`), with a way to the node app.
struct FipsNodeLinkSection: View {
    @ObservedObject private var link = FipsNodeLink.shared
    @State private var confirmTrust = false

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Circle().fill(dot).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(link.label).font(.appBody)
                Spacer()
                Button("Open FIPS Node") {
                    if let url = URL(string: "fipsnode://") { NSWorkspace.shared.open(url) }
                }
            }
            if let node = link.node {
                Text("\(node.npub.prefix(16))…\(node.npub.suffix(6)).fips")
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if case .notYours = link.state {
                Text("Another FIPS Node key answered. If you reset or reinstalled FIPS Node, trust the new one.")
                    .font(.appCaption).foregroundStyle(.secondary)
                Button("Trust this FIPS Node…") { confirmTrust = true }
            }
        } header: {
            Text("FIPS Node")
        }
        .confirmationDialog("Trust the FIPS Node that answers now?", isPresented: $confirmTrust) {
            Button("Trust it") { Task { await link.forgetPinnedNode() } }
        } message: {
            Text("Only do this if you reset or reinstalled FIPS Node on this Mac.")
        }
    }

    private var dot: Color {
        switch link.state {
        case .connected: return .green
        case .notYours: return .red
        case .unknown, .noTunnel: return .orange
        default: return .secondary
        }
    }
}
#endif
