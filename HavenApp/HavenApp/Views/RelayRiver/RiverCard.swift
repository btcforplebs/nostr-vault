import SwiftUI

/// What was tapped on the river, in the globe's dark glass.
struct RiverCard: View {
    let icon: String
    let title: String
    let detail: String
    let tint: Color
    /// A group relay's groups, listed under its name.
    private var groups: [RiverMap.GroupRelay.Group] = []
    let close: () -> Void

    /// More than this many scroll, so the river stays in view.
    private static let listed = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if groups.count > Self.listed {
                ScrollView { list }.frame(height: 172)
            } else if !groups.isEmpty {
                list
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .padding(.vertical, 8)
        .applyGlassRect(cornerRadius: 18)
        .frame(maxWidth: 460)
    }

    /// Lined up with the title, its people on the right.
    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                HStack(spacing: 12) {
                    Text(group.name).font(.appSystem(size: 15, weight: .medium)).foregroundColor(.white).lineLimit(1)
                    Spacer(minLength: 0)
                    if let people = group.people {
                        Text(RiverMap.count(people, "person", "people"))
                            .font(.appSystem(size: 13)).foregroundColor(.white.opacity(0.72)).lineLimit(1).layoutPriority(1)
                    }
                }
                .padding(.vertical, 7)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.leading, 46)
        .padding(.trailing, 14)
    }

    private var head: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(tint.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.appSystem(size: 16, weight: .bold)).foregroundColor(.white).lineLimit(1)
                Text(detail).font(.appSystem(size: 13)).foregroundColor(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.appSystem(size: 12, weight: .bold))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close"))
        }
    }

    /// The card for `pick`, or nil when it has left the river.
    init?(_ pick: RiverPick, in map: RiverMap, close: @escaping () -> Void) {
        self.close = close
        switch pick {
        case .source(let id):
            guard let source = map.sources.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("arrow.down", source.name, RiverMap.line(source),
                                          source.messages && !source.reading ? RiverPainter.messages : GlobeInk.night.ring)
        case .outlet(let id):
            guard let outlet = map.outlets.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("arrow.up", outlet.name, RiverMap.line(outlet), RiverPainter.out)
        case .groupRelay(let id):
            guard let relay = map.groupRelays.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("server.rack", relay.name, RiverMap.line(relay), RiverPainter.group)
            groups = relay.groups
        case .device(let id):
            guard let device = map.devices.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = (device.icon, device.name, device.status, .white)
        }
    }
}
