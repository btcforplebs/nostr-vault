package com.nostrvault.ui.screens.podcasts

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.screens.music.MusicBackButton
import com.nostrvault.ui.screens.podcasts.publish.PodcastManageShowPage
import com.nostrvault.ui.screens.podcasts.publish.PodcastNewEpisodePage
import com.nostrvault.ui.screens.podcasts.publish.PodcastPublishViewModel
import com.nostrvault.ui.screens.podcasts.publish.PodcastShowEditorPage
import com.nostrvault.ui.theme.PrimaryText

/**
 * The Audio feed's Podcasts tab (Audio plan B6): one page of sections (see
 * [PodcastsHomePage]), with show, episode and Add RSS link pages opened in
 * place over it. Episodes play in the app's one player. Apple twin: PodcastsTabView.swift.
 */
@Composable
fun PodcastsTabScreen(onOpenProfile: (String) -> Unit, modifier: Modifier = Modifier) {
    val model: PodcastsViewModel = hiltViewModel()
    val publish: PodcastPublishViewModel = hiltViewModel()
    val path by PodcastsTabState.path.collectAsState()
    val account by model.activeAccount.collectAsState()
    LaunchedEffect(account) { model.refreshStore() }
    val page = path.lastOrNull()
    // System back closes the page on top before it leaves the tab.
    BackHandler(enabled = page != null) { PodcastsTabState.back() }
    // Held here, so Back from a show returns to the same place on the sections page.
    val homeList = rememberLazyListState()
    if (page == null) {
        PodcastsHomePage(model, homeList, onOpenProfile, modifier)
        return
    }
    // Each page starts at its top; the sections page keeps its own place for Back.
    key(path.size) {
        Column(
            modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = PODCASTS_BOTTOM_CLEARANCE),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            when (page) {
                is PodcastsPage.Show -> PodcastShowPage(page.show, model, onBack = PodcastsTabState::back)
                is PodcastsPage.Episode -> PodcastEpisodePage(page.episode, model, onBack = PodcastsTabState::back)
                PodcastsPage.AddFeed -> {
                    MusicBackButton(onBack = PodcastsTabState::back)
                    Text("Add RSS link", color = PrimaryText, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    PodcastAddFeedScreen(model)
                }
                PodcastsPage.NewShow -> PodcastShowEditorPage(null, publish, onBack = PodcastsTabState::back)
                is PodcastsPage.EditShow -> PodcastShowEditorPage(page.show, publish, onBack = PodcastsTabState::back)
                is PodcastsPage.ManageShow -> PodcastManageShowPage(page.show, publish, onBack = PodcastsTabState::back)
                is PodcastsPage.NewEpisode -> PodcastNewEpisodePage(page.show, publish, onBack = PodcastsTabState::back)
            }
        }
    }
}

/** Room under the last row for the floating bottom bar and the mini player, as the Music tab leaves. */
val PODCASTS_BOTTOM_CLEARANCE = 140.dp
