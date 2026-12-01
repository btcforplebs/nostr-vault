import SwiftUI

/// The Podcasts tab's top-right control: one filter menu, styled like
/// Music's, with Show, Sort, Add RSS link and Share my shows. The icon
/// fills while Show or Sort is not the default.
struct PodcastsToolbarButtons: View {
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        let on = tabs.filter.isFiltered
        Menu {
            PodcastsToolbarMenuItems()
        } label: {
            Image(systemName: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(on ? .accentText : .secondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
                .animation(Motion.toggle, value: on)
        }
        .menuIndicator(.hidden)
        #if os(macOS)
        // .borderlessButton flattens the label's modifiers on macOS.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .help("Show and sort podcasts")
        #endif
        .accessibilityLabel(on ? "Podcast filters, on" : "Podcast filters")
    }
}

/// Show / Sort pickers plus Add RSS link and Share my shows, for the
/// filter menu and the compact toolbar's single menu.
struct PodcastsToolbarMenuItems: View {
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var store = PodcastSubscriptionStore.shared

    var body: some View {
        Section("Show") {
            ForEach(PodcastsShowFilter.allCases) { option in
                Button { tabs.show = option } label: {
                    Label(option.title, systemImage: tabs.show == option ? "checkmark" : option.icon)
                }
            }
        }
        Section("Sort") {
            ForEach(PodcastsSortOrder.allCases) { option in
                Button { tabs.sort = option } label: {
                    Label(option.title, systemImage: tabs.sort == option ? "checkmark" : "arrow.up.arrow.down")
                }
            }
        }
        Divider()
        Button { tabs.open(.addFeed) } label: {
            Label("Add RSS link…", systemImage: "link.badge.plus")
        }
        Toggle(isOn: Binding(get: { store.isShared }, set: { store.setShared($0) })) {
            Label("Share my shows", systemImage: store.isShared ? "eye" : "lock")
        }
        .disabled(!store.canEdit || store.isSaving)
    }
}
