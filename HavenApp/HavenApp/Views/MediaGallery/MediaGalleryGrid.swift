import SwiftUI

extension MediaGalleryView {

    // MARK: - Media Content Dispatch

    @ViewBuilder
    var mediaContent: some View {
        let items = displayMedia
        let isLoading = blossomCache.isScanning || nostrService.isFetching || !mediaHasLoadedOnce

        if items.isEmpty && isLoading {
            VStack(spacing: 32) {
                VStack(spacing: 16) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(Color.havenPurple)

                    VStack(spacing: 8) {
                        Text("Loading media...")
                            .font(.appSystem(size: 18, weight: .bold, design: .default))
                            .tracking(0.3)
                        Text("Scanning for uploads")
                            .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary.opacity(0.6))
                            .tracking(0.5)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.platformWindowBackground)
        } else if items.isEmpty {
            VStack(spacing: 24) {
                Image(systemName: "photo.on.rectangle")
                    .font(.appSystem(size: 48, weight: .thin))
                    .foregroundStyle(
                        LinearGradient(
                            gradient: Gradient(colors: [Color.accentText, Color.havenPurpleLight]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                VStack(spacing: 8) {
                    Text("No media found")
                        .font(.appSystem(size: 18, weight: .bold, design: .default))
                        .tracking(0.2)

                    // Only when a filter is what hid it all; with no media
                    // at all there is no setting to change (as on Android).
                    if mediaTotalCount > 0 {
                        Text("Try changing your filter settings")
                            .font(.appSystem(size: 13, weight: .regular, design: .monospaced))
                            .foregroundColor(.secondary)
                            .tracking(0.3)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.platformWindowBackground)
        } else {
            mediaGrid
        }
    }

    // MARK: - Sections

    /// The list broken into dated runs. Under a non-date sort this collapses to
    /// a single untitled section, so the same rendering path serves both.
    static func sections(for items: [MediaItem], sortOption: MediaSortOption) -> [MediaDateSection] {
        guard sortOption.groupsByDate else {
            return [MediaDateSection(id: "all", title: "", items: items)]
        }
        return MediaDateSection.sections(for: items)
    }

    // MARK: - Media Grid / List Layout

    var mediaGrid: some View {
        Group {
            if mediaLayoutMode == .grid {
                // A mosaic: each photo keeps its own shape (MediaMosaicSections,
                // shared with the compose media picker).
                MediaMosaicSections(sections: mediaSections, gridWidth: $gridWidth) { item, aspect in
                    MediaGridItem(
                        item: item,
                        aspect: aspect,
                        onDeleteFromMirrors: { deleteMediaFromMirrors(item: $0) },
                        onDeleteEverywhere: { deleteMediaEverywhere(item: $0) },
                        onDeleteHere: { deleteMediaHere(item: $0) },
                        onMirrorComplete: { loadLocalMedia(force: true) }
                    ) {
                        withAnimation(Motion.pick) { selectedMedia = item }
                    }
                    .equatable()
                }
                .padding(.horizontal, 8)
            } else {
                LazyVStack(spacing: 8, pinnedViews: [.sectionHeaders]) {
                    ForEach(mediaSections) { section in
                        Section {
                            ForEach(section.items) { item in
                                MediaListItem(
                                    item: item,
                                    onDeleteFromMirrors: { deleteMediaFromMirrors(item: $0) },
                                    onDeleteEverywhere: { deleteMediaEverywhere(item: $0) },
                                    onDeleteHere: { deleteMediaHere(item: $0) },
                                    onMirrorComplete: { loadLocalMedia(force: true) }
                                ) {
                                    withAnimation(Motion.pick) { selectedMedia = item }
                                }
                            }
                        } header: {
                            MediaSectionHeader(title: section.title)
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
        }
    }
}
