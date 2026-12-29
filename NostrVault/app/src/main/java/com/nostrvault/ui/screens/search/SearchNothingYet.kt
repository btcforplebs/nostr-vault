package com.nostrvault.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.delay

/** What the page says while a search has nothing to show. Pure, so it is tested on its own. */
internal object SearchEmptyText {
    /** How long an empty search only spins; the slowest server takes about 7 seconds. */
    const val PATIENCE_MS = 2_000L

    enum class State { SPINNER, NOTHING_SO_FAR, NO_RESULTS }

    fun state(isSearching: Boolean, waited: Boolean, lookingUpNote: Boolean): State = when {
        !isSearching -> State.NO_RESULTS
        waited && !lookingUpNote -> State.NOTHING_SO_FAR
        else -> State.SPINNER
    }

    /** "3 in your Vault": your own notes match, and they are the Vault's to show. Null when none do. */
    fun vaultLine(count: Int): String? = if (count > 0) "%,d in your Vault".format(count) else null
}

/**
 * A search with nothing to show: a spinner at first, "Nothing found so far"
 * once [SearchEmptyText.PATIENCE_MS] has passed and slower servers are still
 * looking, then "No results found". When notes of your own match,
 * [inYourVault] says how many and a tap searches the Vault for them.
 */
@Composable
internal fun SearchNothingYet(
    query: String,
    isSearching: Boolean,
    lookingUpNote: Boolean,
    showClearFilter: Boolean,
    onClearFilter: () -> Unit,
    inYourVault: Int,
    onVaultSearch: () -> Unit,
    accent: Color,
    modifier: Modifier = Modifier,
) {
    var waited by remember(query) { mutableStateOf(false) }
    LaunchedEffect(query) {
        delay(SearchEmptyText.PATIENCE_MS)
        waited = true
    }
    Column(modifier.fillMaxSize()) {
        SearchEmptyText.vaultLine(inYourVault)?.let { VaultLine(it, accent, onVaultSearch) }
        val rest = Modifier.weight(1f)
        when (SearchEmptyText.state(isSearching, waited, lookingUpNote)) {
            SearchEmptyText.State.SPINNER -> SearchLoadingState(lookingUpNote, accent, rest)
            SearchEmptyText.State.NOTHING_SO_FAR -> NothingSoFar(accent, rest)
            SearchEmptyText.State.NO_RESULTS -> SearchNoResultsState(showClearFilter, onClearFilter, accent, rest)
        }
    }
}

@Composable
private fun NothingSoFar(accent: Color, modifier: Modifier) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        modifier = modifier.fillMaxSize().padding(16.dp),
    ) {
        CircularProgressIndicator(color = accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
        Text("Nothing found so far", color = SecondaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        Text("Slower servers are still looking.", color = searchSecondary(0.7f), fontSize = 12.sp)
    }
}

@Composable
private fun VaultLine(text: String, accent: Color, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(searchSecondary(0.05f))
            .clickable(role = Role.Button, onClickLabel = "Search your Vault", onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 14.dp),
    ) {
        Icon(NostrVaultIcons.TabVault, contentDescription = null, tint = accent, modifier = Modifier.size(18.dp))
        Text(text, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = searchSecondary(0.5f), modifier = Modifier.size(14.dp))
    }
}
