package com.nostrvault.ui.screens.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.screens.podcasts.PodcastsViewModel

/**
 * Podcasts: "Share my shows", the only place it lives (Logen 2026-12-01). Off
 * by default: your shows stay in the private part of your podcast list until
 * you turn it on. Apple twin: PodcastShareSettingsSection.swift.
 */
@Composable
fun PodcastShareSettingsSection(model: PodcastsViewModel = hiltViewModel()) {
    val account by model.activeAccount.collectAsState()
    val shared by model.store.isShared.collectAsState()
    val saving by model.store.isSaving.collectAsState()
    // Reads the open account's list so the switch shows its real state.
    LaunchedEffect(account) { model.refreshStore() }
    SectionLabel("Podcasts")
    ToggleRow("Share my shows", shared, model.store::setShared, enabled = model.store.canEdit && !saving)
    Caption(
        if (shared) "On, anyone can see the shows you subscribe to, and people who follow you see them on their Podcasts page."
        else "Off, the shows you subscribe to are encrypted so only your devices can read them.",
    )
}
