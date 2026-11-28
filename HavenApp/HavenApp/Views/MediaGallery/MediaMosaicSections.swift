import SwiftUI

/// The Vault's media grid: dated runs under pinned headings, each run a mosaic
/// (`MediaMosaicColumns`). The Media tab and the compose media picker both
/// draw through this view, so they look and scroll the same and a grid fix
/// lands in both (Logen 379f41c9).
struct MediaMosaicSections<Cell: View>: View {
    let sections: [MediaDateSection]
    /// The grid's measured width, owned by the screen so it survives redraws.
    @Binding var gridWidth: CGFloat
    @ViewBuilder let cell: (MediaItem, Double) -> Cell

    #if os(macOS)
    private let spacing: CGFloat = 8
    private var columnCount: Int { 4 }
    #else
    private let spacing: CGFloat = 6
    /// Three across on a phone; a wider pane (iPad, a form sheet) gets more
    /// tiles instead of three stretched ones.
    private var columnCount: Int {
        AdaptiveGridLayout.columnCount(
            forWidth: Double(AdaptiveLayout.layoutWidth(gridWidth)), ideal: 180,
            spacing: Double(spacing), minimum: 3, maximum: 6)
    }
    #endif

    var body: some View {
        let columns = columnCount
        let columnWidth = CGFloat(MediaMosaicLayout.columnWidth(
            forWidth: Double(gridWidth), columns: columns, spacing: Double(spacing)))
        LazyVStack(spacing: 8, pinnedViews: [.sectionHeaders]) {
            ForEach(sections) { section in
                Section {
                    MediaMosaicColumns(items: section.items, columns: columns,
                                       columnWidth: columnWidth, spacing: spacing,
                                       rowSpacing: 8, cell: cell)
                        .equatable()
                } header: {
                    MediaSectionHeader(title: section.title)
                }
            }
        }
        .measureWidth { gridWidth = $0 }
    }
}

/// Pinned heading for a dated run. Nothing for the untitled single run a
/// non-date sort makes, so no empty bar appears.
struct MediaSectionHeader: View {
    let title: String

    var body: some View {
        if !title.isEmpty {
            HStack(spacing: 6) {
                Text(title)
                    .font(.appSystem(size: 13, weight: .bold, design: .rounded))
                    .tracking(0.3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial)
        }
    }
}
