package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalLayoutDirection
import com.nostrvault.ui.screens.music.MusicActions
import com.nostrvault.ui.screens.music.MusicScreen
import com.nostrvault.ui.screens.music.MusicToolbarButtons
import com.nostrvault.ui.screens.podcasts.PodcastsTabScreen
import com.nostrvault.ui.screens.podcasts.PodcastsToolbarButtons
import com.nostrvault.ui.theme.LocalNostrVaultColors

/**
 * The Audio feed (Audio plan B1): Music and Podcasts tabs over one shared player. The Music tab is the Wavlake
 * browser exactly as it was. iOS: AudioBrowserView.
 */
@Composable
fun AudioBrowserScreen(actions: MusicActions, contentPadding: PaddingValues) {
    val tab by AudioTabState.tab.collectAsState()
    val direction = LocalLayoutDirection.current
    Column(Modifier.fillMaxSize().padding(top = contentPadding.calculateTopPadding())) {
        TabRow(
            selectedTabIndex = tab.ordinal,
            containerColor = Color.Transparent,
            contentColor = LocalNostrVaultColors.current.primary,
        ) {
            AudioTab.entries.forEach { t ->
                // The tab not showing is grey, as on Apple's segmented picker.
                Tab(
                    selected = tab == t, onClick = { AudioTabState.select(t) }, text = { Text(t.title) },
                    selectedContentColor = LocalNostrVaultColors.current.primary,
                    unselectedContentColor = com.nostrvault.ui.theme.SecondaryText,
                )
            }
        }
        // The tabs sit under the top bar, so the tab's own content starts below them.
        val below = PaddingValues(
            start = contentPadding.calculateStartPadding(direction),
            end = contentPadding.calculateEndPadding(direction),
            bottom = contentPadding.calculateBottomPadding(),
        )
        when (tab) {
            AudioTab.MUSIC -> MusicScreen(actions = actions, contentPadding = below)
            AudioTab.PODCASTS -> PodcastsTabScreen(Modifier.padding(below))
        }
    }
}

/** The Audio feed's toolbar: Music's controls on the Music tab, the Show/Sort menu on the Podcasts tab. iOS: AudioToolbarButtons. */
@Composable
fun AudioToolbarButtons() {
    val tab by AudioTabState.tab.collectAsState()
    when (tab) {
        AudioTab.MUSIC -> MusicToolbarButtons()
        AudioTab.PODCASTS -> PodcastsToolbarButtons()
    }
}
