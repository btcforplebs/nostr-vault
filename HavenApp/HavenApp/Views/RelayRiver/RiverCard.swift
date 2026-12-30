import SwiftUI

/// What was tapped on the river, in the globe's dark glass.
struct RiverCard: View {
    let icon: String
    let title: String
    let detail: String
    let tint: Color
    let close: () -> Void

    var body: some View {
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
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .padding(.vertical, 8)
        .applyGlassRect(cornerRadius: 18)
        .frame(maxWidth: 460)
    }

    /// The card for `pick`, or nil when it has left the river.
    init?(_ pick: RiverPick, in map: RiverMap, close: @escaping () -> Void) {
        self.close = close
        switch pick {
        case .source(let id):
            guard let source = map.sources.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("arrow.down", source.name, RiverMap.line(source), GlobeInk.night.ring)
        case .outlet(let id):
            guard let outlet = map.outlets.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("arrow.up", outlet.name, RiverMap.line(outlet), RiverPainter.out)
        case .group(let id):
            guard let group = map.groups.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = ("person.3.fill", group.name, RiverMap.line(group), RiverPainter.group)
        case .device(let id):
            guard let device = map.devices.first(where: { $0.id == id }) else { return nil }
            (icon, title, detail, tint) = (device.icon, device.name, device.status, .white)
        }
    }
}
