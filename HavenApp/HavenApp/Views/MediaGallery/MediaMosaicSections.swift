import SwiftUI

/// The Vault's media grid: dated runs under a pinned heading, laid out as one
/// mosaic page (`MediaMosaicPage`) drawn as slices of one height. The Media tab and the
/// compose media picker both draw through this view, so they look and scroll
/// the same and a grid fix lands in both (Logen 379f41c9).
struct MediaMosaicSections<Cell: View>: View {
    let sections: [MediaDateSection]
    /// The grid's measured width, owned by the screen so it survives redraws.
    @Binding var gridWidth: CGFloat
    @ViewBuilder let cell: (MediaItem, Double) -> Cell

    /// Plans already worked out, so a redraw of the screen (a filter, the feed)
    /// does not lay every run out again.
    @State private var plans = MediaMosaicPlans()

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
    private let rowSpacing: CGFloat = 8

    /// Fixed so the page knows where every heading sits before drawing.
    static var headingHeight: CGFloat { 34 }
    private static var space: String { "mediaMosaicPage" }

    /// The run whose heading is pinned at the top.
    @State private var pinnedRun = 0
    /// How far the page has scrolled under the pinned heading. Kept outside
    /// SwiftUI's state so scrolling only redraws when the run changes, and
    /// read again when the runs change without a scroll (a filter), so the
    /// pinned title is never one from the page before.
    @State private var pinnedOffset = MediaMosaicOffset()

    var body: some View {
        let columns = columnCount
        let columnWidth = MediaMosaicLayout.columnWidth(
            forWidth: Double(gridWidth), columns: columns, spacing: Double(spacing))
        // One height for every slice, a few tiles tall.
        let sliceHeight = max(200, (columnWidth * 2.5).rounded())
        let page = columnWidth > 0
            ? plans.page(for: sections, columns: columns, columnWidth: columnWidth, spacing: Double(spacing),
                         rowSpacing: Double(rowSpacing), headingHeight: Double(Self.headingHeight),
                         sliceHeight: sliceHeight)
            : .empty
        let tops = page.layout.runTops
        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
            Section {
                ForEach(page.slices.indices, id: \.self) { index in
                    MediaMosaicSlice(page: page, index: index, spacing: spacing, cell: cell)
                        .equatable()
                        // Slices clip, so a tile may not grow past its box (Tron, #3662).
                        .environment(\.mediaTileGrowsOnHover, false)
                }
            } header: {
                MediaSectionHeader(title: sections.indices.contains(pinnedRun) ? sections[pinnedRun].title
                                                                              : sections.first?.title ?? "")
                    .frame(height: sections.first?.title.isEmpty == false ? Self.headingHeight : 0)
                    // Pinned, its top in the page is how far the page has scrolled.
                    .onGeometryChange(for: Double.self) { proxy in
                        Double(proxy.frame(in: .named(Self.space)).minY).rounded()
                    } action: { offset in
                        pinnedOffset.value = offset
                        let run = MediaMosaicLayout.run(atOffset: offset, runTops: tops)
                        if run != pinnedRun { pinnedRun = run }
                    }
            }
        }
        // The page's whole length from the start, so the scroll view never
        // waits on the lazy stack's estimate of rows it has not built yet.
        .frame(minHeight: page.layout.height > 0 ? Self.headingHeight + CGFloat(page.layout.height) : nil,
               alignment: .top)
        .onChange(of: tops) { _, tops in
            pinnedRun = MediaMosaicLayout.run(atOffset: pinnedOffset.value, runTops: tops)
        }
        .coordinateSpace(.named(Self.space))
        .measureWidth { gridWidth = $0 }
    }
}

/// The pinned heading's last scroll offset (see `pinnedRun`).
final class MediaMosaicOffset {
    var value = 0.0
}

/// The page, kept while the runs, columns and width stay the same, so a
/// redraw of the screen (a filter, the feed) does not lay it out again.
final class MediaMosaicPlans {
    private struct Key: Equatable {
        let columns: Int
        let columnWidth: Double
        let spacing: Double
        let rowSpacing: Double
        let headingHeight: Double
        let sliceHeight: Double
        let titles: [String]
        let runs: [[MediaItem]]
    }
    private var cached: (key: Key, page: MediaMosaicPage)?

    func page(for sections: [MediaDateSection], columns: Int, columnWidth: Double, spacing: Double,
              rowSpacing: Double, headingHeight: Double, sliceHeight: Double) -> MediaMosaicPage {
        let key = Key(columns: columns, columnWidth: columnWidth, spacing: spacing, rowSpacing: rowSpacing,
                      headingHeight: headingHeight, sliceHeight: sliceHeight,
                      titles: sections.map(\.title), runs: sections.map(\.items))
        if let cached, cached.key == key { return cached.page }
        let page = MediaMosaicPage(sections: sections, columns: columns, columnWidth: columnWidth,
                                   spacing: spacing, rowSpacing: rowSpacing, headingHeight: headingHeight,
                                   sliceHeight: sliceHeight)
        cached = (key, page)
        return page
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
