import SwiftUI

/// A `.fips` link's card (`LinkPreviewCard`). It never loads by itself: a
/// visit shows the site's owner this device's FIPS address, so it says "Tap
/// to load" first. The arrow opens the site at any time, and a loaded card
/// opens it like any other link's card. Every state is one height.
struct FipsLinkCard: View {
    let url: URL
    @ObservedObject var store: FipsPreviewStore = .shared

    var body: some View {
        if case .loaded(let metadata, let picture) = store.state(of: url) {
            LinkCardContent(url: url, metadata: metadata) {
                if let picture {
                    picture.resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                }
            }
        } else {
            asking
        }
    }

    private var asking: some View {
        HStack(spacing: 0) {
            Button { store.load(url) } label: {
                CardSpace(shape: .link, font: Font.card, alignment: .leading) {
                    HStack(spacing: 10) {
                        icon.frame(width: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(LinkFallbackCard.domain(of: url))
                                .font(.appSystem(size: 13, weight: .semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text(line)
                                .font(.appSystem(size: 12, weight: .medium))
                                .foregroundColor(isLoading ? .secondary : .accentText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(line), preview of \(LinkFallbackCard.domain(of: url))"))

            Button { PlatformURL.openLink(url) } label: {
                Image(systemName: "arrow.up.right")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 44)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Open link to \(LinkFallbackCard.domain(of: url))"))
        }
        .fixedSize(horizontal: false, vertical: true)
        .linkCardChrome()
    }

    @ViewBuilder
    private var icon: some View {
        if isLoading {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: failed ? "arrow.clockwise" : "arrow.down.circle")
                .font(.appSystem(size: 20, weight: .regular))
                .foregroundColor(.secondary)
        }
    }

    private var isLoading: Bool {
        if case .loading = store.state(of: url) { return true }
        return false
    }

    private var failed: Bool { store.state(of: url) != nil }

    private var line: String {
        switch store.state(of: url) {
        case nil: return "Tap to load"
        case .loading, .loaded: return "Loading…"
        case .noPreview: return "No preview on this site"
        case .unreachable: return "Couldn't reach this site"
        case .nodeOff(let why): return why
        }
    }
}
