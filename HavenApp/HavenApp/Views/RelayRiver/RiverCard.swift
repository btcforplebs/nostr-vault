import SwiftUI

/// What was tapped on the river, in the globe's dark glass, with what you can
/// do about it (`RiverAction`).
struct RiverCard: View {
    let icon: String
    let title: String
    let detail: String
    let tint: Color
    /// A group relay's groups, listed under its name.
    private var groups: [RiverMap.GroupRelay.Group] = []
    /// The relay the buttons are for; none on a device.
    private var spot: RiverSpot?
    private var actions: [RiverAction] = []
    let act: (RiverAction, RiverSpot) -> Void
    let openGroup: (GroupRef) -> Void
    let close: () -> Void

    /// More than this many scroll, so the river stays in view.
    private static let listed = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if groups.count > Self.listed {
                ScrollView { list }.frame(height: 200)
            } else if !groups.isEmpty {
                list
            }
            if let spot { buttons(spot) }
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .padding(.vertical, 8)
        .applyGlassRect(cornerRadius: 18)
        .frame(maxWidth: 460)
    }

    /// Side by side, or under each other when the words are too long for that.
    private func buttons(_ spot: RiverSpot) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { ForEach(actions, id: \.self) { button($0, spot) } }
            VStack(spacing: 8) { ForEach(actions, id: \.self) { button($0, spot) } }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
        .padding(.trailing, 12)
    }

    private func button(_ action: RiverAction, _ spot: RiverSpot) -> some View {
        Button { act(action, spot) } label: {
            Text(action.title)
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(action == .remove ? Color(red: 1, green: 0.52, blue: 0.5) : .white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Capsule().fill(.white.opacity(0.14)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        #if os(iOS)
        .hoverEffect(.lift)
        #endif
        .accessibilityHint(Text(action.hint))
    }

    /// Lined up with the title, its people on the right.
    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                Button { if let ref = group.ref { openGroup(ref) } } label: { row(group) }
                    .buttonStyle(.plain)
                    .disabled(group.ref == nil)
                    .accessibilityHint(Text("Opens its chat in Messages"))
            }
        }
        .padding(.leading, 46)
        .padding(.trailing, 14)
    }

    private func row(_ group: RiverMap.GroupRelay.Group) -> some View {
        HStack(spacing: 12) {
            Text(group.name).font(.appSystem(size: 15, weight: .medium)).foregroundColor(.white).lineLimit(1)
            Spacer(minLength: 0)
            if let people = group.people {
                Text(RiverMap.count(people, "person", "people"))
                    .font(.appSystem(size: 13)).foregroundColor(.white.opacity(0.72)).lineLimit(1).layoutPriority(1)
            }
            Image(systemName: "chevron.right")
                .font(.appSystem(size: 11, weight: .semibold))
                .foregroundColor(.white.opacity(0.5))
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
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
    init?(_ pick: RiverPick, in map: RiverMap, act: @escaping (RiverAction, RiverSpot) -> Void,
          openGroup: @escaping (GroupRef) -> Void, close: @escaping () -> Void) {
        (self.act, self.openGroup, self.close) = (act, openGroup, close)
        switch pick {
        case .source(let id):
            guard let source = map.sources.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("arrow.down", source.name, RiverMap.line(source),
                                          source.messages && !source.reading ? RiverPainter.messages : GlobeInk.night.ring)
            spot = RiverSpot(url: source.id, name: source.name, followed: !source.people.isEmpty)
            actions = source.actions
        case .outlet(let id):
            guard let outlet = map.outlets.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("arrow.up", outlet.name, RiverMap.line(outlet), RiverPainter.out)
            spot = RiverSpot(url: outlet.id, name: outlet.name,
                             followed: map.sources.contains { $0.id == id && !$0.people.isEmpty })
            actions = RiverAction.yours
        case .groupRelay(let id):
            guard let relay = map.groupRelays.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("server.rack", relay.name, RiverMap.line(relay), RiverPainter.group)
            groups = relay.groups
            spot = RiverSpot(url: relay.id, name: relay.name)
            actions = RiverAction.group
        case .device(let id):
            guard let device = map.devices.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = (device.icon, device.name, device.status, .white)
        }
    }
}
