package com.nostrvault.ui.components

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color

/**
 * Who on the globe is live and their ring's colour ([WotLiveLens]): a face like
 * any other with a still ring round it. iOS `GlobeScene.live` and `liveFaces`.
 */
internal class GlobeLiveFaces {
    var rings by mutableStateOf(emptyMap<String, Color>())
        private set

    /** Live people the globe had no face for. */
    var extra: List<String> = emptyList()
        private set

    /** True when the rings changed. */
    fun set(next: Map<String, Color>): Boolean {
        if (next == rings) return false
        rings = next
        return true
    }

    /** Works out [extra]: who is live, has a star ([onGlobe]) and no face of their own. */
    fun seat(own: Set<String>, onGlobe: (String) -> Boolean) {
        extra = rings.keys.filter { it !in own && onGlobe(it) }.sorted()
    }
}
