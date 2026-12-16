import SwiftUI

/// Settings › Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md
/// §1, Logen go 2026-12-11): the health line, the intro, three lists (Where
/// your posts go / Where you read / Where your messages arrive, each with its
/// Nostr word as a caption), Your Vault, Recommended and the Advanced row. A
/// relay in two or three lists shows in each. Rows open the relay's page;
/// swipe or long-press takes a relay out of that list only, and it stays
/// struck through with Undo until Save. Shares `RelayMatrixView`'s draft:
/// nothing is written or published until Save, except the health fix after
/// its confirm. Words: `RelaysPageLogic`. Twin of web `RelaysSimple.jsx`
/// (#3508) and Android `RelaysSimpleScreen.kt`.
struct RelaysSimpleView: View {
    typealias L = RelaysPageLogic

    let draft: RelayDraft.State?
    let checking: Bool
    let online: Bool
    /// The Vault's own public relay (always in My posts and Mentions) and inboxes.
    let ownRelay: String
    let ownInboxes: [String]
    let problems: [RelayMatrix.Problem]
    let picks: [RelaysPageLogic.Pick]
    let result: (String) -> RelayProbe.Result?
    let set: (String, RelaysPageLogic.List, Bool) -> Void
    let add: (RelaysPageLogic.List) -> Void
    let addPick: (RelaysPageLogic.Pick) -> Void
    let fix: (RelaysPageLogic.Fix) -> Void
    let checkAgain: () -> Void
    /// Tapping a row: that relay's page, `RelayStatusPage`.
    let open: (String) -> Void
    let openAdvanced: () -> Void
    var readOnly = false

    @ObservedObject private var recorder = RelayStatusRecorder.shared

    private var locked: Bool { draft == nil || checking || readOnly }

    private func line(_ url: String) -> RelayStatusLine.Line {
        RelayStatusLine.line(recorder.statuses[RelayStatusBook.key(url)], probe: result(url).statusProbe)
    }

    /// The health line reads the lists as last published, never the draft.
    private var health: RelaysPageLogic.Line {
        let published = checking ? nil : draft?.published
        var listed: [String] = []
        if let p = published { listed = p.read + p.write + p.dms }
        listed += [ownRelay] + ownInboxes
        var seen = Set<String>()
        let reach = listed.filter { !$0.isEmpty && seen.insert(RelayMatrix.key($0)).inserted }.map { L.reach(line($0)) }
        return L.health(online: online, published: published, ownRelay: ownRelay, ownInboxes: ownInboxes, reach: reach)
    }

    var body: some View {
        RelaysHealthRow(line: health, fix: fix, checkAgain: checkAgain, locked: locked)

        Section {
            Text(L.Words.intro).font(.appCaption).foregroundColor(.secondary)
        }
        .listRowBackground(Color.clear)

        if let draft {
            ForEach(RelaysPageLogic.List.allCases) { list in listSection(list, draft: draft) }
        } else {
            Section {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L.Health.checking).font(.appCaption).foregroundColor(.secondary)
                }
            }
        }

        RelaysVaultSection(ownRelay: ownRelay, desktopRelays: draft?.published.vaultRelays ?? [],
                           desktopInboxes: draft?.published.vaultInboxes ?? [])

        RelaysRecommendedSection(picks: picks, result: result, add: addPick, locked: locked)

        Section {
            Button(action: openAdvanced) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.Words.advanced).font(.appBody).foregroundColor(.primary)
                        Text(L.Words.advancedSub).font(.appCaption).foregroundColor(.secondary)
                    }
                    Spacer(minLength: 8)
                    chevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - One list

    @ViewBuilder
    private func listSection(_ list: RelaysPageLogic.List, draft: RelayDraft.State) -> some View {
        let entries = L.entries(draft, list: list)
        // The Vault's own relay and inboxes are always in their lists.
        let own = (list == .messages ? ownInboxes : [ownRelay]).filter { !$0.isEmpty }
        Section {
            // Row ids carry the list: a relay in two lists is two rows, and
            // the Mac's List mixed up rows that shared an id across sections.
            ForEach(own.map { ("\(list.id)|vault|\($0)", $0) }, id: \.0) { _, url in vaultRow(url) }
            ForEach(entries.map { ("\(list.id)|\($0.id)", $0) }, id: \.0) { _, entry in row(entry, list: list) }
            if entries.isEmpty && own.isEmpty {
                HStack {
                    Text(L.Words.none).font(.appBody).foregroundColor(.secondary)
                    Spacer(minLength: 8)
                    if !readOnly {
                        Button(L.Health.fix) { fix(list.fix) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            // Never held back for an unchecked list (Logen 98fe1822): the
                            // fix says why it can't go out, or asks the one confirm.
                            .disabled(locked)
                    }
                }
            }
            if !readOnly {
                Button(L.Words.add) { add(list) }
                    .foregroundColor(.accentText)
                    .disabled(locked)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(list.title)
                Spacer(minLength: 8)
                Text(list.nostr).font(.appCaption).textCase(nil).foregroundColor(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let warning = L.warning(problems, list: list) {
                    Text(warning).foregroundColor(.orange)
                }
                Text(list.footer)
                if list == .read { feedLink }
            }
        }
    }

    /// Where you read's footer link to Feed's "Also look on public relays"
    /// (Logen Q2: the switch stays in Feed). The Mac's Settings is a sidebar
    /// with no navigation stack, so there it says where to look.
    @ViewBuilder
    private var feedLink: some View {
        #if os(iOS)
        NavigationLink {
            FeedSettingsView().navigationTitle("Feed")
        } label: {
            (Text(L.Words.missingPosts + " ") + Text(L.Words.feedLink).foregroundColor(.accentText))
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        #else
        Text(L.Words.missingPosts + " " + L.Words.feedLink)
        #endif
    }

    private func row(_ entry: RelaysPageLogic.Entry, list: RelaysPageLogic.List) -> some View {
        let line = line(entry.url)
        return HStack(spacing: 10) {
            Button { open(entry.url) } label: {
                HStack(spacing: 10) {
                    rowLabel(entry.url, line: line, removed: entry.removed)
                    Spacer(minLength: 8)
                    chevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(RelayMatrix.label(entry.url)), \(entry.removed ? "removed" : line.text)")
            .accessibilityHint("Opens relay page")
            if entry.removed, !readOnly {
                Button(L.Words.undo) { set(entry.url, list, true) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(locked)
            }
        }
        .swipeActions(edge: .trailing) {
            if !entry.removed, !locked {
                Button(role: .destructive) { set(entry.url, list, false) } label: { Text(L.Words.remove) }
            }
        }
        .contextMenu {
            if !entry.removed, !locked {
                Button(role: .destructive) { set(entry.url, list, false) } label: { Label(L.Words.remove, systemImage: "minus.circle") }
            }
        }
    }

    /// The Vault's own relay or inbox: always on, no Remove.
    private func vaultRow(_ url: String) -> some View {
        Button { open(url) } label: {
            HStack(spacing: 10) {
                rowLabel(url, line: line(url), removed: false, vault: true)
                Spacer(minLength: 8)
                Image(systemName: "lock.fill").foregroundColor(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue("Always on")
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.appCaption.weight(.semibold))
            .foregroundColor(.secondary.opacity(0.6))
            .accessibilityHidden(true)
    }

    /// Dot, host, tags and the grey status line under it.
    private func rowLabel(_ url: String, line: RelayStatusLine.Line, removed: Bool, vault: Bool = false) -> some View {
        HStack(spacing: 10) {
            RelayStatusDot(dot: removed ? .grey : line.dot)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(RelayMatrix.label(url))
                        .font(.appBody)
                        .strikethrough(removed)
                        .foregroundColor(removed ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if line.signedIn, !removed { RelayTag(text: "Signed in", tint: .havenOnline) }
                }
                if vault {
                    RelayTag(text: L.Words.vault, tint: .teal)
                } else if RelayMatrix.isRecommended(url) {
                    RelayTag(text: L.Words.recommended, tint: .havenPurple)
                }
                if !removed {
                    Text(line.text).font(.appCaption).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
        }
    }
}
