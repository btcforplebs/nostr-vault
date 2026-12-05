package com.nostrvault.ui.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The media grid's files after the type filter and sort, and their date sections. */
internal data class MediaArrangement(val items: List<BlossomMediaItem>, val sections: List<MediaDateSection>)

internal object MediaArrangements {
    /** [items] filtered to [selection], sorted by [sort], then grouped under date headings. */
    fun arrange(items: List<BlossomMediaItem>, selection: Set<MediaTypeFilter>, sort: MediaSortOption): MediaArrangement {
        val filtered = sort.sorted(items.filter { MediaTypeSelection.matches(selection, it) })
        return MediaArrangement(filtered, MediaDateGrouping.sections(filtered, sort))
    }
}

/**
 * [MediaArrangements.arrange] kept current off the main thread (V-D14): it ran
 * in composition, on main, for every change to a vault's whole file list. The
 * first frame arranges once in place, so the grid never opens empty; later
 * changes keep showing the last arrangement until the new one is ready.
 */
@Composable
internal fun rememberMediaArrangement(
    items: List<BlossomMediaItem>,
    selection: Set<MediaTypeFilter>,
    sort: MediaSortOption,
): State<MediaArrangement> {
    val first = remember { MediaArrangements.arrange(items, selection, sort) }
    return produceState(first, items, selection, sort) {
        val next = withContext(Dispatchers.Default) { MediaArrangements.arrange(items, selection, sort) }
        value = next
    }
}
