import SwiftUI

/// Dock settings: drag the dock's screens into any order, take one out, add
/// one that is out, or open one without adding it. A page in Settings, and a
/// sheet from Profile's hold menu. The side rail's twin is `RailEditSheet`.
struct DockSettingsView: View {
    static let title = "Dock settings"
    /// Closes whatever shows this page, before a screen opens.
    let close: () -> Void

    @ObservedObject private var store = DockLayoutStore.shared

    private var layout: DockLayout { store.layout }

    var body: some View {
        List {
            Section {
                ForEach(layout.shown) { screen in
                    HStack(spacing: 12) {
                        removeButton(screen)
                        label(screen)
                        Spacer()
                        if !DockLayout.canRemove(screen) {
                            Text("Always here").font(.appCaption).foregroundColor(.secondary)
                        }
                    }
                }
                .onMove { source, destination in
                    store.set(layout.moving(from: source, to: destination))
                }
            } header: {
                Text("In your dock")
            } footer: {
                Text("Drag to reorder. Vault stays, so you can always get to Settings.")
            }

            Section {
                // Its own ids: a row the list knows from this section
                // keeps having no drag handle once it's in the dock.
                ForEach(layout.hidden, id: \.outID) { screen in
                    HStack(spacing: 12) {
                        addButton(screen)
                        label(screen)
                        Spacer()
                        Button("Open") {
                            close()
                            store.opening = screen
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.accentText)
                        .accessibilityLabel("Open \(RailSection.title(screen.rawValue))")
                    }
                }
            } header: {
                Text("Not in your dock")
            } footer: {
                if layout.isFull {
                    Text("The dock holds \(DockLayout.maxScreens). Take one out to add another.")
                }
            }

            Section {
                Button("Reset dock") { store.reset() }
                    .disabled(layout == .standard)
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func label(_ screen: DockScreen) -> some View {
        HStack(spacing: 12) {
            Group {
                if screen == .wot {
                    Image("WoTTab").resizable().frame(width: 26, height: 26)
                } else {
                    Image(systemName: RailSection.symbol(screen.rawValue))
                }
            }
            .foregroundColor(.accentText)
            .frame(width: 28)
            .accessibilityHidden(true)
            Text(RailSection.title(screen.rawValue))
        }
        // Read before the row's buttons, so its handle is "Reorder Feed".
        .accessibilitySortPriority(1)
    }

    private func removeButton(_ screen: DockScreen) -> some View {
        let canGo = DockLayout.canRemove(screen)
        return Button {
            store.set(layout.removing(screen))
        } label: {
            Image(systemName: canGo ? "minus.circle.fill" : "lock.circle")
                .font(.appSystem(size: 20))
                .foregroundColor(canGo ? .red : .secondary)
        }
        .buttonStyle(.borderless)
        .disabled(!canGo)
        .accessibilityLabel("Take \(RailSection.title(screen.rawValue)) out of the dock")
    }

    private func addButton(_ screen: DockScreen) -> some View {
        Button {
            store.set(layout.adding(screen))
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.appSystem(size: 20))
                .foregroundColor(layout.isFull ? .secondary : .green)
        }
        .buttonStyle(.borderless)
        .disabled(layout.isFull)
        .accessibilityLabel("Add \(RailSection.title(screen.rawValue)) to the dock")
    }
}

private extension DockScreen {
    var outID: String { "out.\(rawValue)" }
}

private struct DockSettingsHost: ViewModifier {
    @Binding var selectedTab: Int
    @ObservedObject private var store = DockLayoutStore.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $store.isEditing) {
                NavigationStack {
                    DockSettingsView { store.isEditing = false }
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { store.isEditing = false } }
                        }
                }
            }
            .onChange(of: store.opening) { _, screen in
                guard let screen else { return }
                selectedTab = screen.tab
                store.opening = nil
            }
    }
}

extension View {
    /// Presents Dock settings when Profile's hold menu asks for it, and
    /// shows a screen it opens.
    func dockSettings(selectedTab: Binding<Int>) -> some View {
        modifier(DockSettingsHost(selectedTab: selectedTab))
    }
}
