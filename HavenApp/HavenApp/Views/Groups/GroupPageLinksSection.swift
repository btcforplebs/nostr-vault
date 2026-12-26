import SwiftUI

/// "Links" on a group's page: the newest web links from the chat, with their
/// page's title when link previews are on. Nothing when there are none.
struct GroupPageLinksSection: View {
    let links: [GroupPage.Link]

    var body: some View {
        if !links.isEmpty {
            GroupPageSection(title: "Links") {
                VStack(spacing: 0) {
                    ForEach(links) { link in
                        if link.id != links.first?.id { GroupPageDivider() }
                        GroupPageLinkRow(link: link)
                    }
                }
                .groupPageCard()
            }
        }
    }
}

private struct GroupPageLinkRow: View {
    let link: GroupPage.Link
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    /// Settings › Privacy › Load Link Previews. Off, nothing is asked of the site.
    @AppStorage(LinkPreviewSettings.enabledKey) private var loadPreviews = true
    @State private var title: String?

    var body: some View {
        let short = GroupPage.shortLink(link.url)
        Button { _ = InAppBrowser.route(link.url) } label: {
            HStack(spacing: 12) {
                GroupPageMark(systemImage: "link")
                VStack(alignment: .leading, spacing: 2) {
                    Text(CleanMode.shown(title ?? link.url.host ?? short))
                        .font(.appSystem(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(short)
                    Text("\(CleanMode.shown(groups.memberName(link.sender, profiles: nostrService.profiles))) · \(time)")
                }
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isLink)
        .onAppear { nostrService.fetchMissingProfiles(for: [link.sender]) }
        .task(id: loadPreviews) {
            // A visit shows a .fips site this device's address: only a tap opens it (LinkPreviewCard's rule).
            guard loadPreviews, FipsLinkPreview.site(for: link.url) == nil else { title = nil; return }
            title = await LinkPreviewService.shared.fetchMetadata(for: link.url)?.title
        }
    }

    private var time: String {
        Date(timeIntervalSince1970: TimeInterval(link.createdAt)).formatted(.relative(presentation: .numeric))
    }
}
