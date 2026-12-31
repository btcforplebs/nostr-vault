import SwiftUI

/// The list a post's likes, zaps, reposts or quotes open: one row per
/// person, and a row opens their profile.
///
/// On iPhone and iPad it is the navigation list it always was. On the Mac a
/// `NavigationView` inside a sheet turns into a two-column split view: the
/// people land in a narrow sidebar, the rest of the sheet is an empty
/// detail column, and the title never shows. So the Mac gets a plain sheet
/// instead: a title bar with the count and Close, then the rows, sized to
/// how many there are.
struct PeopleListSheet<Item, Row: View>: View {
    let title: String
    let items: [Item]
    /// The person a row stands for, whose profile it opens.
    let pubkey: (Item) -> String
    var onDismiss: (() -> Void)? = nil
    /// iPhone rows end in a chevron; the zaps list never had one.
    var showsChevron = true
    @ViewBuilder let row: (Item) -> Row

    @Environment(\.presentationMode) private var presentationMode
    @State private var selectedProfilePubkey: String?

    private func close() {
        if let onDismiss { onDismiss() } else { presentationMode.wrappedValue.dismiss() }
    }

    private var rows: [(offset: Int, element: Item)] { Array(items.enumerated()) }

    var body: some View {
        content
            .sheet(item: Binding<IdentifiableString?>(
                get: { selectedProfilePubkey.map { IdentifiableString(id: $0) } },
                set: { selectedProfilePubkey = $0?.id }
            )) { p in
                ProfileView(pubkey: p.id, onDismiss: { selectedProfilePubkey = nil })
            }
    }

    #if os(macOS)
    private static var rowHeight: CGFloat { 58 }
    private static var headerHeight: CGFloat { 52 }

    /// Tall enough for every row up to about nine, then it scrolls.
    private var sheetHeight: CGFloat {
        let shown = CGFloat(min(max(items.count, 1), 9))
        return Self.headerHeight + 1 + shown * Self.rowHeight + 12
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.appSystem(size: 15, weight: .semibold))
                Text("\(items.count)")
                    .font(.appSystem(size: 13, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: close) {
                    Text("Close")
                        .font(.appSystem(size: 13, weight: .medium))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.1)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // A macOS sheet can't be swiped away; Esc closes it from here.
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .frame(height: Self.headerHeight)

            Divider()

            if items.isEmpty {
                Text("No one yet")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows, id: \.offset) { _, item in
                            MacPersonRow(height: Self.rowHeight) {
                                selectedProfilePubkey = pubkey(item)
                            } label: {
                                row(item)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .frame(width: 420, height: sheetHeight)
    }
    #else
    private var content: some View {
        NavigationView {
            List(rows, id: \.offset) { _, item in
                Button {
                    selectedProfilePubkey = pubkey(item)
                } label: {
                    HStack(spacing: 12) {
                        row(item)
                        if showsChevron {
                            Image(systemName: "chevron.right")
                                .font(.appSystem(size: 12, weight: .semibold))
                                .foregroundColor(.secondary.opacity(0.5))
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: close)
                }
            }
        }
    }
    #endif
}

#if os(macOS)
/// One clickable person row on the Mac: the whole width takes the click
/// (a plain button only takes clicks where it draws) and it lights on hover.
private struct MacPersonRow<Label: View>: View {
    let height: CGFloat
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: height)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(hovering ? 0.07 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { hovering = $0 }
    }
}
#endif

/// A person's picture, name and second line, as every people list draws them.
struct PeopleListPerson<Trailing: View, Detail: View>: View {
    let pubkey: String
    let profile: FeedProfile?
    @ViewBuilder var detail: () -> Detail
    @ViewBuilder var trailing: () -> Trailing

    #if os(macOS)
    private let avatarSize: CGFloat = 34
    private let nameSize: CGFloat = 14
    private let lineGap: CGFloat = 2
    #else
    private let avatarSize: CGFloat = 40
    private let nameSize: CGFloat = 16
    private let lineGap: CGFloat = 4
    #endif

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(url: profile?.pictureURL, pubkey: pubkey, size: avatarSize)
                .overlay(Circle().stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2))
                .shadow(color: Color.shade.opacity(0.1), radius: 3)

            VStack(alignment: .leading, spacing: lineGap) {
                Text(profile?.shownName ?? "npub\u{2026}" + String(pubkey.suffix(6)))
                    .font(.appSystem(size: nameSize, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                detail()
            }

            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension PeopleListPerson where Detail == PeopleListNip05 {
    init(pubkey: String, profile: FeedProfile?, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(pubkey: pubkey, profile: profile, detail: { PeopleListNip05(nip05: profile?.nip05) }, trailing: trailing)
    }
}

/// The verified-name line under a person's name, when they have one.
struct PeopleListNip05: View {
    let nip05: String?
    #if os(macOS)
    private let size: CGFloat = 12
    #else
    private let size: CGFloat = 13
    #endif

    var body: some View {
        if let nip05, !nip05.isEmpty {
            Text(nip05)
                .font(.appSystem(size: size))
                .foregroundColor(Color.accentText)
                .lineLimit(1)
        }
    }
}
