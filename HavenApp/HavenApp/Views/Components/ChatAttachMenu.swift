import SwiftUI
import PhotosUI

/// The + button of a DM or group composer (group chat fixes, plan §4): one
/// button for everything a message can carry. "Photos & videos" opens the
/// system picker for several at once, in the order picked; "From your vault"
/// opens the Blossom grid to mark several already-hosted items; "Paste Photo"
/// (iOS) takes a photo copied in another app. Everything lands on the tray
/// above the box (`DMAttachmentRow`) and goes out with Send.
/// Live chat keeps its own single-pick menu (`LiveChatAttachMenu`).
/// Android twin: none yet (DMThreadScreen / GroupChatScreen photo buttons).
struct ChatAttachMenu: View {
    /// How many more the message can take (DMMultiAttach); 0 disables the button.
    let room: Int
    let disabled: Bool
    let onPicked: ([PhotosPickerItem]) -> Void
    let onVault: ([MediaItem]) -> Void
    var onPaste: (() -> Void)? = nil

    // Not from the environment: the group chat's ancestors don't all provide ConfigService.
    private var nostrService: NostrService { NostrService.shared }
    private var configService: ConfigService { ConfigService.shared }
    @State private var showingLibrary = false
    @State private var libraryItems: [PhotosPickerItem] = []
    @State private var showingVault = false
    @State private var vaultMedia: [MediaItem] = []
    @State private var isLoadingVault = false

    var body: some View {
        Menu {
            Button { showingLibrary = true } label: {
                Label("Photos & videos", systemImage: "photo.on.rectangle")
            }
            Button { showingVault = true } label: {
                Label("From your vault", systemImage: "externaldrive")
            }
            #if os(iOS)
            if let onPaste {
                Button(action: onPaste) {
                    Label("Paste Photo", systemImage: "doc.on.clipboard")
                }
            }
            #endif
        } label: {
            Image(systemName: "plus.circle")
                .font(.appSystem(size: 19, weight: .semibold))
                .foregroundColor(.accentText)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Add photos or videos")
        #else
        .menuStyle(.borderlessButton)
        #endif
        .fixedSize()
        .disabled(disabled || room == 0)
        .accessibilityLabel("Add photos or videos")
        .photosPicker(isPresented: $showingLibrary, selection: $libraryItems, maxSelectionCount: max(1, room),
                      selectionBehavior: .ordered, matching: .any(of: [.images, .videos]))
        .onChange(of: libraryItems) { _, items in
            guard !items.isEmpty else { return }
            libraryItems = []
            onPicked(items)
        }
        .sheet(isPresented: $showingVault) {
            BlossomMediaPickerSheet(
                blossomMedia: $vaultMedia,
                isLoading: $isLoadingVault,
                onSelect: { _ in },
                onAppearLoad: loadVault,
                onSelectMany: { items in
                    showingVault = false
                    onVault(items)
                },
                maxSelection: max(1, room)
            )
            .environmentObject(configService)
        }
    }

    private func loadVault() {
        guard !isLoadingVault else { return }
        let relay = RelayProcessManager.shared
        guard relay.isRunning && !relay.isBooting else {
            vaultMedia = []
            return
        }
        isLoadingVault = true
        Task {
            vaultMedia = await ComposeView.relayBlossomMedia(
                relayManager: relay, configService: configService, nostrService: nostrService)
            isLoadingVault = false
        }
    }
}
