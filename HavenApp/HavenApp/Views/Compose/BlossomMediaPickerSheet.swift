import SwiftUI

/// Media already on the relay, for attaching to a note. Organised exactly like
/// the Media tab — same type chips, same sort, same date headings — and it
/// reads and writes the tab's stored settings, so the two never disagree.
struct BlossomMediaPickerSheet: View {
    @Binding var blossomMedia: [MediaItem]
    @Binding var isLoading: Bool
    let onSelect: (MediaItem) -> Void
    let onAppearLoad: () -> Void
    /// Several at once (a chat's + menu): tap marks items in order, Add sends
    /// them all. Nil keeps the single tap-to-pick that Compose uses.
    var onSelectMany: (([MediaItem]) -> Void)? = nil
    /// How many may be marked when picking several.
    var maxSelection: Int = 10
    @Environment(\.dismiss) var dismiss
    @State private var marked: [MediaItem] = []

    @AppStorage(MediaTypeFilter.storageKey) private var typeFilterRaw: String =
        MediaTypeFilter.rawSelection(Set(MediaTypeFilter.allCases))
    @AppStorage(MediaSortOption.storageKey) private var sortOptionRaw: String = MediaSortOption.newestFirst.rawValue

    private var typeFilter: Set<MediaTypeFilter> { MediaTypeFilter.selection(from: typeFilterRaw) }
    private var sortOption: MediaSortOption { MediaSortOption(rawValue: sortOptionRaw) ?? .newestFirst }

    /// The grid's width, which on iPad is the form sheet's width rather than
    /// the window's. Zero until measured.
    @State private var gridWidth: CGFloat = 0

    /// Every item here is on the relay by construction, so "On relay first"
    /// reduces to its date tiebreak.
    private var filteredMedia: [MediaItem] {
        let selection = typeFilter
        return sortOption.sorted(blossomMedia.filter { selection.contains(MediaTypeFilter.category(of: $0)) }) { _ in true }
    }

    private var sections: [MediaDateSection] {
        guard sortOption.groupsByDate else {
            return [MediaDateSection(id: "all", title: "", items: filteredMedia)]
        }
        return MediaDateSection.sections(for: filteredMedia)
    }

    /// Same toggle rules as the Media tab: from "all", a tap isolates that
    /// type; the last selected type cannot be switched off.
    private func toggle(_ filter: MediaTypeFilter) {
        var selection = typeFilter
        if selection.count == MediaTypeFilter.allCases.count {
            selection = [filter]
        } else if selection.contains(filter) {
            if selection.count > 1 { selection.remove(filter) }
        } else {
            selection.insert(filter)
        }
        withAnimation(Motion.toggle) { typeFilterRaw = MediaTypeFilter.rawSelection(selection) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && blossomMedia.isEmpty {
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                            .tint(Color.havenPurple)
                        Text("Loading media...")
                            .font(.appSystem(size: 14, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredMedia.isEmpty && !blossomMedia.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "camera.macro")
                            .font(.appSystem(size: 48, weight: .thin))
                            .foregroundColor(Color.accentText.opacity(0.6))
                        Text("No media matches these filters")
                            .font(.appSystem(size: 16, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if blossomMedia.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "camera.macro")
                            .font(.appSystem(size: 48, weight: .thin))
                            .foregroundColor(Color.accentText.opacity(0.6))
                        Text("No media on your media servers")
                            .font(.appSystem(size: 16, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        // The Media tab's own grid and tiles (Logen 379f41c9).
                        MediaMosaicSections(sections: sections, gridWidth: $gridWidth) { item, aspect in
                            Color.clear
                                .aspectRatio(aspect, contentMode: .fit)
                                .overlay(MediaTileFace(item: item))
                                .background(Color.black.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                                .overlay(alignment: .topTrailing) { mark(item) }
                                .onTapGesture { tap(item) }
                                .accessibilityAddTraits(.isButton)
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                }
            }
            .background(Color.platformSecondaryGroupedBackground)
            .navigationTitle("")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    typeFilterButtons
                }
                ToolbarItem(placement: .primaryAction) {
                    if let onSelectMany {
                        Button(marked.isEmpty ? "Add" : "Add \(marked.count)") {
                            onSelectMany(marked)
                        }
                        .fontWeight(.semibold)
                        .disabled(marked.isEmpty)
                    } else {
                        sortMenu
                    }
                }
            }
        }
        .onAppear {
            // Shapes learned since the last grid was drawn are picked up.
            MediaMosaicShown.shared.forget()
            onAppearLoad()
        }
    }

    private func tap(_ item: MediaItem) {
        guard onSelectMany != nil else { return onSelect(item) }
        if let index = marked.firstIndex(of: item) {
            marked.remove(at: index)
        } else if marked.count < maxSelection {
            marked.append(item)
        }
    }

    /// The pick order on a marked tile, an empty ring on the others (picking several only).
    @ViewBuilder
    private func mark(_ item: MediaItem) -> some View {
        if onSelectMany != nil {
            let position = marked.firstIndex(of: item).map { $0 + 1 }
            ZStack {
                Circle()
                    .fill(position == nil ? Color.black.opacity(0.25) : Color.havenPurple)
                Circle().strokeBorder(Color.white, lineWidth: 1.5)
                if let position {
                    Text("\(position)")
                        .font(.appSystem(size: 12, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .frame(width: 24, height: 24)
            .padding(6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The Media tab's type row: All, Photo, Video, GIF.
    private var typeFilterButtons: some View {
        HStack(spacing: 12) {
            let allSelected = typeFilter.count == MediaTypeFilter.allCases.count
            let photoSelected = typeFilter.contains(.photo)
            let videoSelected = typeFilter.contains(.video)
            let gifSelected = typeFilter.contains(.gif)
            let audioSelected = typeFilter.contains(.audio)

            IconFilterButton(
                icon: allSelected ? "circle.grid.2x2.fill" : "circle.grid.2x2",
                tooltip: "All Media",
                isSelected: allSelected,
                color: .havenPurple
            ) {
                withAnimation(Motion.toggle) {
                    typeFilterRaw = MediaTypeFilter.rawSelection(Set(MediaTypeFilter.allCases))
                }
            }
            IconFilterButton(
                icon: photoSelected ? "photo.fill" : "photo",
                tooltip: "Photos",
                isSelected: photoSelected,
                color: .primary
            ) { toggle(.photo) }
            IconFilterButton(
                icon: videoSelected ? "video.fill" : "video",
                tooltip: "Videos",
                isSelected: videoSelected,
                color: .primary
            ) { toggle(.video) }
            IconFilterButton(
                icon: "GIF",
                tooltip: "GIFs",
                isSelected: gifSelected,
                color: .primary
            ) { toggle(.gif) }
            IconFilterButton(
                icon: "waveform",
                tooltip: "Audio",
                isSelected: audioSelected,
                color: .primary
            ) { toggle(.audio) }
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(MediaSortOption.allCases) { option in
                Button {
                    withAnimation(Motion.toggle) { sortOptionRaw = option.rawValue }
                } label: {
                    Label(option.label, systemImage: sortOption == option ? "checkmark" : option.icon)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(.accentText)
        }
        .accessibilityLabel("Sort")
        #if os(macOS)
        // A default Menu drops the label's purple and weight on the Mac.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Sort")
        #endif
    }
}
