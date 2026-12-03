package com.nostrvault.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.SearchFilter
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText

/**
 * The global search's bar: the result-type pill (All, Users, Notes,
 * Hashtags, Links) and the who/when filter, then the query field and the
 * filter's caption. Shared by the Search tab and the WoT page's search.
 */
@Composable
internal fun GlobalSearchBar(
    viewModel: SearchViewModel,
    onClear: () -> Unit,
    onSubmit: () -> Unit,
    modifier: androidx.compose.ui.Modifier = androidx.compose.ui.Modifier,
    autoFocus: Boolean = false,
) {
    val query by viewModel.query.collectAsState()
    val searchFilter by viewModel.filter.collectAsState()
    val colors = LocalNostrVaultColors.current
    Column(modifier) {
        GlobalSearchFilterRow(viewModel, Modifier.padding(bottom = 8.dp))

        // Return only hides the keyboard, as on the iPhone: typing
        // already searches. The clear (x) also puts the tab back on All.
        SearchQueryField(
            query = query,
            onQueryChange = viewModel::setQuery,
            onClear = onClear,
            onSubmit = onSubmit,
            accent = colors.primary,
            autoFocus = autoFocus,
        )
        SearchFilterCaption(filter = searchFilter, onClear = { viewModel.setFilter(SearchFilter.ALL) }, accent = colors.primary)
    }
}

/**
 * The global search's two pills: the result type (All, Users, Notes,
 * Hashtags, Links) and the who/when filter. Over the field on the Search
 * tab ([GlobalSearchBar]); under the Vault-style bar on the WoT page.
 */
@Composable
internal fun GlobalSearchFilterRow(viewModel: SearchViewModel, modifier: Modifier = Modifier) {
    val resultFilter by viewModel.resultFilter.collectAsState()
    val searchFilter by viewModel.filter.collectAsState()
    val colors = LocalNostrVaultColors.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier.fillMaxWidth(),
    ) {
        // Leading pill: result type filter icons
        GlassPill {
            SearchResultFilter.entries.forEach { filter ->
                val isSelected = filter == resultFilter
                IconButton(
                    onClick = { viewModel.setResultFilter(filter) },
                    modifier = Modifier.size(40.dp),
                ) {
                    Icon(
                        imageVector = filter.icon,
                        contentDescription = filter.displayName,
                        tint = if (isSelected) colors.primary else SecondaryText,
                        modifier = Modifier.size(25.dp),
                    )
                }
            }
        }

        Spacer(Modifier.weight(1f))

        // Trailing pill: who/when filter. Search is always Global;
        // relay-only search is in the Vault (iOS #642).
        GlassPill {
            SearchFilterMenu(filter = searchFilter, onChange = viewModel::setFilter, accent = colors.primary)
        }
    }
}
