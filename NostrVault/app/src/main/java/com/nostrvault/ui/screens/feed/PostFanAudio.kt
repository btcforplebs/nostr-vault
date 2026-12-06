package com.nostrvault.ui.screens.feed

import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.screens.audio.AudioTab
import com.nostrvault.ui.screens.audio.AudioTabState
import com.nostrvault.ui.screens.audio.publish.NewSongPage
import com.nostrvault.ui.screens.podcasts.PodcastsPage
import com.nostrvault.ui.screens.podcasts.PodcastsTabState
import com.nostrvault.ui.screens.podcasts.publish.PodcastPublishViewModel
import kotlinx.coroutines.withTimeoutOrNull

/** Where the fan's Episode lands, by the shows you publish. Pure, for tests. */
object PostFanAudio {
    /** How long Episode waits for your shows (an "as me" show is one relay check) before going with what it has. */
    const val SHOWS_WAIT_MS = 5_000L

    /**
     * Your one show's new episode; a new show when you have none (its editor
     * goes on to the new episode once saved); with several, the Podcasts tab's
     * "Shows you publish" to pick from (null: no page over the tab).
     */
    fun episodePage(shows: List<String>): PodcastsPage? = when (shows.size) {
        0 -> PodcastsPage.NewShow
        1 -> PodcastsPage.NewEpisode(shows.single())
        else -> null
    }
}

/**
 * Song or Episode picked from the Post fan (twin of Apple #3172, which opens
 * the Audio sheet on that type). Android has no single Audio sheet yet, so
 * Song opens "Publish a song" in a sheet, as the Music tab's button does, and
 * Episode opens the Podcasts tab on the page [PostFanAudio.episodePage] picks.
 * [onOpenAudio] brings the Audio feed forward; [onDone] clears [pick].
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PostFanAudioLauncher(pick: PostFanType?, onOpenAudio: () -> Unit, onDone: () -> Unit) {
    when (pick) {
        PostFanType.SONG -> ModalBottomSheet(
            onDismissRequest = onDone,
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        ) { NewSongPage(onClose = onDone) }
        PostFanType.EPISODE -> {
            val model: PodcastPublishViewModel = hiltViewModel()
            LaunchedEffect(pick) {
                withTimeoutOrNull(PostFanAudio.SHOWS_WAIT_MS) { model.refreshOwnShows() }
                AudioTabState.select(AudioTab.PODCASTS)
                onOpenAudio()
                PodcastsTabState.openOnly(PostFanAudio.episodePage(model.ownShows.value))
                onDone()
            }
        }
        else -> Unit
    }
}
