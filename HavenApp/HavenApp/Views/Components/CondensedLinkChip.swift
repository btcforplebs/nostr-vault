import SwiftUI

/// A condensed stand-in for link cards: the first link's domain, plus a
/// count of the rest. A full card would undo the condensing.
///
/// A tap on it opens the first link where any link opens (the in-app
/// browser, or the system per Settings), so a link works without expanding
/// the line; a tap anywhere else on the line still expands it. Holding it
/// lists every link when there is more than one.
struct CondensedLinkChip: View {
    let links: [URL]
    var isOLED: Bool = false

    var body: some View {
        if let first = links.first {
            Button { open(first) } label: { label(first) }
                .buttonStyle(.plain)
                .contextMenu {
                    if links.count > 1 {
                        ForEach(links, id: \.absoluteString) { url in
                            Button { open(url) } label: {
                                Label(CondensedLinkChip.title(of: url), systemImage: "link")
                            }
                        }
                    }
                }
                .accessibilityLabel(Text("Open link to \(CondensedNoteLine.domain(of: first))"))
        }
    }

    private func label(_ first: URL) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "link")
                .font(.appSystem(size: 9, weight: .semibold))
            Text(CondensedNoteLine.domain(of: first))
                .font(.appSystem(size: 11, weight: .medium))
                .lineLimit(1)
            if links.count > 1 {
                Text("+\(links.count - 1)")
                    .font(.appSystem(size: 10, weight: .semibold, design: .monospaced))
            }
        }
        .foregroundColor(Color.accentText.opacity(isOLED ? 0.85 : 0.9))
        .padding(.top, 1)
        // A small target: the chip's height plus a few points above and
        // below, without moving anything around it.
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .padding(.vertical, -4)
    }

    private func open(_ url: URL) {
        _ = InAppBrowser.route(url)
    }

    /// Domain and a short path, as the full post labels a bare link.
    static func title(of url: URL) -> String {
        let domain = CondensedNoteLine.domain(of: url)
        let path = url.path
        guard path.count > 1 else { return domain }
        return domain + (path.count > 24 ? String(path.prefix(24)) + "…" : path)
    }
}
