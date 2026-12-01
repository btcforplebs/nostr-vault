package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.FilterList
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText

/**
 * The Podcasts tab's top-right menu: Show (which sections), Sort, Add RSS link
 * and the Share my shows switch. The icon is tinted when Show or Sort is not
 * the default, as Music's are. Apple twin: PodcastsToolbarButtons.swift.
 */
@Composable
fun PodcastsToolbarButtons() {
    val context = LocalContext.current
    remember { PodcastsTabState.init(context) }
    val model: PodcastsViewModel = hiltViewModel()
    val show by PodcastsTabState.show.collectAsState()
    val sort by PodcastsTabState.sort.collectAsState()
    val shared by model.store.isShared.collectAsState()
    val saving by model.store.isSaving.collectAsState()
    var open by remember { mutableStateOf(false) }
    val filtered = show != PodcastsShow.ALL || sort != PodcastsSort.MOST_SHARED
    val check = @Composable { on: Boolean -> if (on) Icon(Icons.Filled.Check, null) else Box(Modifier.size(24.dp)) }

    Box {
        IconButton(onClick = { open = true }, modifier = Modifier.size(40.dp)) {
            Icon(
                Icons.Filled.FilterList, contentDescription = "Show and sort podcasts",
                tint = if (filtered) LocalNostrVaultColors.current.primary else SecondaryText, modifier = Modifier.size(20.dp),
            )
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            MenuHeader("Show")
            PodcastsShow.entries.forEach { s ->
                DropdownMenuItem(text = { Text(s.title) }, leadingIcon = { check(show == s) }, onClick = { open = false; PodcastsTabState.setShow(s) })
            }
            HorizontalDivider()
            MenuHeader("Sort")
            PodcastsSort.entries.forEach { s ->
                DropdownMenuItem(text = { Text(s.title) }, leadingIcon = { check(sort == s) }, onClick = { open = false; PodcastsTabState.setSort(s) })
            }
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text("Add RSS link…") },
                leadingIcon = { Icon(Icons.Filled.Add, null) },
                onClick = { open = false; PodcastsTabState.open(PodcastsPage.AddFeed) },
            )
            DropdownMenuItem(
                text = {
                    Column {
                        Text("Share my shows")
                        Text(
                            if (shared) "Anyone can see them" else "Only your devices can read them",
                            color = SecondaryText, fontSize = 12.sp,
                        )
                    }
                },
                trailingIcon = { Switch(checked = shared, onCheckedChange = model.store::setShared, enabled = model.store.canEdit && !saving) },
                enabled = model.store.canEdit && !saving,
                onClick = { model.store.setShared(!shared) },
            )
        }
    }
}

@Composable
private fun MenuHeader(title: String) {
    Text(title, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(start = 16.dp, top = 8.dp, end = 16.dp, bottom = 4.dp))
}
