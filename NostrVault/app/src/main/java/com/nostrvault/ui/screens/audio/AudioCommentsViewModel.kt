package com.nostrvault.ui.screens.audio

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.audio.AudioCommentsLoader
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.StateFlow
import javax.inject.Inject

/** Holds one item's [AudioCommentsLoader] for [AudioCommentsView] (Audio plan B7). */
@HiltViewModel
class AudioCommentsViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val feedService: FeedService,
) : ViewModel() {
    private var loader: AudioCommentsLoader? = null
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles
    val myPubkey: String get() = nostrService.activeHexPubkey.lowercase()

    /** The loader for [target], made and loaded once. */
    fun loader(target: AudioCommentTarget): AudioCommentsLoader =
        loader?.takeIf { it.target == target }
            ?: AudioCommentsLoader(target, viewModelScope, nostrService, configStore, feedService)
                .also { loader = it; it.load() }
}
