package com.nostrvault.ui.screens.podcasts

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel

/**
 * The Audio feed's Podcasts tab (Audio plan B6): shows from your follows, your
 * subscriptions, and a pasted RSS link, with show and episode pages opened in
 * place. Episodes play in the app's one player. Apple twin: PodcastsTabView.swift.
 */
@Composable
fun PodcastsTabScreen(modifier: Modifier = Modifier) {
    val context = LocalContext.current
    remember { PodcastsTabState.init(context) }
    val model: PodcastsViewModel = hiltViewModel()
    val section by PodcastsTabState.section.collectAsState()
    val path by PodcastsTabState.path.collectAsState()
    val account by model.activeAccount.collectAsState()
    LaunchedEffect(account) { model.refreshStore() }
    val page = path.lastOrNull()
    // System back closes the page on top before it leaves the tab.
    BackHandler(enabled = page != null) { PodcastsTabState.back() }
    val scroll = rememberScrollState()
    // A new page starts at its top.
    LaunchedEffect(path.size) { scroll.scrollTo(0) }
    Column(
        modifier.fillMaxSize().verticalScroll(scroll).padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = BOTTOM_CLEARANCE),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        when (page) {
            is PodcastsPage.Show -> PodcastShowPage(page.show, model, onBack = PodcastsTabState::back)
            is PodcastsPage.Episode -> PodcastEpisodePage(page.episode, model, onBack = PodcastsTabState::back)
            null -> {
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    PodcastsSection.entries.forEachIndexed { i, s ->
                        SegmentedButton(
                            selected = section == s, onClick = { PodcastsTabState.select(s) },
                            shape = SegmentedButtonDefaults.itemShape(i, PodcastsSection.entries.size),
                        ) { Text(s.shortTitle) }
                    }
                }
                when (section) {
                    PodcastsSection.FOLLOWS -> PodcastFollowsSection(model)
                    PodcastsSection.SUBSCRIBED -> PodcastSubscribedSection(model)
                    PodcastsSection.ADD -> PodcastAddFeedScreen(model)
                }
            }
        }
    }
}

/** Room under the last row for the floating bottom bar and the mini player, as the Music tab leaves. */
private val BOTTOM_CLEARANCE = 140.dp
