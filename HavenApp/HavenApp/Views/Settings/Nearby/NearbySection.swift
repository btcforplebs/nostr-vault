import SwiftUI

/// Nearby on the Mesh page (iPhone and Mac): the switch, and each device
/// found over Apple peer-to-peer Wi-Fi with no internet, with Open for its
/// vault page. Off by default; the Local Network prompt shows only when it is
/// turned on. Android has no AWDL; its twin will be a Wi-Fi Direct section.
struct NearbySection: View {
    @ObservedObject private var nearby = NearbyLink.shared
    /// My Devices, to name your own phones and Macs.
    let devices: [MeshDevice]

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { nearby.enabled }, set: { nearby.setEnabled($0) })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nearby").font(.appBody)
                    Text(NearbyCopy.visible)
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                    Text(NearbyCopy.status(nearby.state, found: nearby.peers.count))
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                }
            }
            .tint(Color.havenPurple)
            ForEach(nearby.peers) { peer in
                NearbyPeerRow(peer: peer, name: NearbyCopy.name(for: peer.npub, devices: devices))
            }
        } header: {
            Text("Nearby")
        } footer: {
            Text(NearbyCopy.footer)
        }
    }
}

/// One device found nearby.
struct NearbyPeerRow: View {
    let peer: NearbyLink.Peer
    let name: String

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(peer.linked ? Color.havenOnline : Color.yellow)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.appBody).lineLimit(1)
                Text(peer.linked ? "Linked, no internet needed" : "Connecting…")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("Open") {
                if let url = URL(string: "http://\(peer.npub).fips/") { PlatformURL.openLink(url) }
            }
            .disabled(!peer.linked)
            .accessibilityHint("Opens this device's vault page over the nearby link")
        }
        .accessibilityElement(children: .combine)
    }
}

/// Nearby's words, kept apart so they read the same everywhere.
enum NearbyCopy {
    /// Logen's line for the switch (nv-fips 608ae460): the advert carries
    /// this device's fixed mesh npub while Nearby is on.
    static let visible = "Nearby devices can see this device is here."

    static let footer = "Finds your phones and Macs right next to you over Wi-Fi, even with no internet or in airplane mode with Wi-Fi on. While it is on, devices on the same Wi-Fi network can see it too. Anyone else can reach only what you share with everyone. On iPhone, keep Nostr Vault open on both."

    static func status(_ state: NearbyLink.State, found: Int) -> String {
        switch state {
        case .off: return "Off"
        case .waitingForMesh: return "Waiting for the mesh to start"
        case .looking where found == 0: return "Looking for devices next to you…"
        case .looking: return found == 1 ? "1 device nearby" : "\(found) devices nearby"
        }
    }

    /// Your device's name, or a short mesh address for anyone else's.
    static func name(for npub: String, devices: [MeshDevice]) -> String {
        if let d = devices.first(where: { $0.npub == npub }) { return d.displayName }
        return "Someone nearby · \(npub.prefix(12))…"
    }
}
