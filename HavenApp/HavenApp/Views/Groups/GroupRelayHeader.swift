import SwiftUI

/// The top of a relay's page: its banner (or its picture, blurred), picture,
/// name, address and about, then how much is on it. A tap on a count goes there.
struct GroupRelayHeader: View {
    let relayURL: String
    let groupCount: Int
    let serviceCount: Int
    @Binding var nameIsUnderBar: Bool
    let onJump: (GroupRelayView.Part) -> Void
    @ObservedObject private var store = RelayPageStore.shared

    private var info: RelayPageInfo? { store.info(relayURL) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupPageBanner(banner: info?.bannerURL, picture: info?.iconURL)
            VStack(alignment: .leading, spacing: 0) {
                GroupPicture(url: info?.iconURL, size: 86, mark: "server.rack")
                    .background(Circle().fill(Color.platformWindowBackground))
                    .padding(3)
                    .background(Circle().fill(Color.platformWindowBackground))
                    .padding(.top, -46)
                Text(CleanMode.shown(store.name(relayURL)))
                    .font(.appSystem(size: 24, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                    .onGeometryChange(for: Bool.self) {
                        $0.frame(in: .global).maxY < $0.safeAreaInsets.top + GroupPageHeader.barHeight
                    } action: { nameIsUnderBar = $0 }
                GroupPageFact(text: relayURL.replacingOccurrences(of: "wss://", with: ""), systemImage: "server.rack")
                    .font(.appSystem(size: 14))
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 6)
                if let about = info?.about, !about.isEmpty {
                    Text(CleanMode.shown(about))
                        .font(.appSystem(size: 15))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.top, 10)
                }
                if groupCount + serviceCount > 0 {
                    HStack(spacing: 8) {
                        if groupCount > 0 {
                            chip(groupCount == 1 ? "1 group" : "\(groupCount) groups", "person.3.fill", .groups)
                        }
                        if serviceCount > 0 {
                            chip(serviceCount == 1 ? "1 service" : "\(serviceCount) services", "server.rack", .services)
                        }
                    }
                    .padding(.top, 14)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chip(_ text: String, _ systemImage: String, _ part: GroupRelayView.Part) -> some View {
        Button { onJump(part) } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.accentText)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.appSystem(size: 14, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(Capsule().fill(Color.platformSecondaryGroupedBackground))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
