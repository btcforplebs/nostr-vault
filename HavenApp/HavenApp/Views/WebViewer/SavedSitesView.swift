import SwiftUI

/// The reader's saved sites: one tap opens one. It draws only what is on
/// this device, so opening it contacts no site (no site icons).
/// Android: ui/screens/browser/SavedSitesScreen.kt.
struct SavedSitesView: View {
    @ObservedObject var store: SavedSitesStore
    var onOpen: (SavedSite) -> Void

    @State private var renaming: SavedSite?
    @State private var name = ""

    var body: some View {
        Group {
            if store.unreadable {
                centered(unreadableNote)
            } else if store.sites.isEmpty {
                centered(note("star", "No saved sites yet", "Open a site, then tap the star to save it here."))
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .onAppear(perform: store.reload)
        .alert("Rename site", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { site in
            TextField("Name", text: $name)
            Button("Save") { store.rename(site, to: name) }
            Button("Cancel", role: .cancel) {}
        } message: { site in
            Text(site.shownAddress)
        }
    }

    private var list: some View {
        List {
            ForEach(store.sites) { site in
                row(site)
                    .listRowBackground(Color.black)
            }
            .onMove { store.move(from: $0, to: $1) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ site: SavedSite) -> some View {
        HStack(spacing: 4) {
            Button { onOpen(site) } label: {
                HStack(spacing: 12) {
                    Image(systemName: site.isMesh ? "point.3.connected.trianglepath.dotted" : "globe")
                        .foregroundStyle(site.isMesh ? Color.green : Color.orange)
                        .frame(width: 28)
                        .accessibilityLabel(site.isMesh ? "Mesh" : "Web")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(site.name)
                            .font(.body)
                            .lineLimit(2)
                        Text(site.shownAddress)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            Menu { actions(site) } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Options for \(site.name)")
        }
        .contextMenu { actions(site) }
    }

    @ViewBuilder
    private func actions(_ site: SavedSite) -> some View {
        Button {
            name = site.name
            renaming = site
        } label: { Label("Rename", systemImage: "pencil") }
        Button { store.move(site, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
            .disabled(site.id == store.sites.first?.id)
        Button { store.move(site, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
            .disabled(site.id == store.sites.last?.id)
        Divider()
        Button(role: .destructive) { store.remove(site) } label: { Label("Remove", systemImage: "trash") }
    }

    /// In the middle, and scrolling when large text or the keyboard leaves too little room.
    private func centered(_ content: some View) -> some View {
        GeometryReader { room in
            ScrollView {
                content
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, minHeight: room.size.height)
            }
        }
    }

    private var unreadableNote: some View {
        VStack(spacing: 16) {
            note("exclamationmark.triangle", "Can't read your saved sites",
                 "The list on this device is damaged or from a newer version. Starting a new list keeps the old file.")
            HStack(spacing: 12) {
                Button("Try Again", action: store.reload).buttonStyle(.bordered)
                Button("Start a New List", action: store.startNewList).buttonStyle(.borderedProminent)
            }
            .tint(Color.havenPurple)
        }
    }

    private func note(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
    }
}

/// The list over a page: a title, Done, and the list.
struct SavedSitesSheet: View {
    @ObservedObject var store: SavedSitesStore
    var onOpen: (SavedSite) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Saved sites").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .fontWeight(.semibold)
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
            SavedSitesView(store: store) { site in
                dismiss()
                onOpen(site)
            }
        }
        .background(Color.black)
        .savedSitesChangeFailed(store)
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(width: 460, height: 480)
        #endif
    }
}

/// The list in place of a page, while the browser has none open.
struct SavedSitesStartPage: View {
    @ObservedObject var store: SavedSitesStore
    var onOpen: (SavedSite) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !store.sites.isEmpty {
                Text("Saved sites")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
            SavedSitesView(store: store, onOpen: onOpen)
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}

extension View {
    /// Says a change to the list didn't reach the disk.
    func savedSitesChangeFailed(_ store: SavedSitesStore) -> some View {
        alert("Couldn't save the change", isPresented: Binding(get: { store.changeFailed }, set: { store.changeFailed = $0 })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your saved sites are as they were. Check that this device has free space, then try again.")
        }
    }
}
