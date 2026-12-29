package com.nostrvault.ui.components

import com.nostrvault.data.model.TrustMap
import com.nostrvault.data.model.TrustMapOuter

/**
 * The layer picker's Hop 3, 4 and 5 ([TrustMap.Layer.hop]). With no desktop
 * Vault's ranking here, Hop 3 and 4 are greyed out, as the reason to run one,
 * and say so in one line; Hop 5 isn't listed. With a ranking, only the hops it
 * has people in are listed ([TrustMap.layers]), and picking one zooms the globe
 * out to its ring ([com.nostrvault.data.model.GlobeRingZoom]). iOS
 * `TrustWebView+HopLayers.swift`.
 */
internal object TrustWebHopLayers {
    /** The hop layers that can't be picked: no ranked ring for them here yet. Which of them are listed: [TrustMap.layers]. */
    fun locked(outer: TrustMapOuter): Set<TrustMap.Layer> =
        TrustMap.Layer.entries.filterTo(HashSet()) { item -> item.hop?.let { !outer.unlocks(it) } ?: false }

    /**
     * Layer counts with each unlocked hop's ring: everyone its sphere draws
     * (top plus haze, [TrustMapOuter.shownCount]). Without a haze the ring is
     * only its top 300, a cap rather than a count, so it shows no number.
     */
    fun withHops(counts: Map<TrustMap.Layer, Int>, outer: TrustMapOuter): Map<TrustMap.Layer, Int> {
        val out = counts.toMutableMap()
        for (item in TrustMap.Layer.entries) {
            val hop = item.hop ?: continue
            if (!outer.unlocks(hop)) continue
            val shown = outer.rings.firstOrNull { it.hop == hop }?.let(TrustMapOuter::shownCount)
            if (shown == null) out.remove(item) else out[item] = shown
        }
        return out
    }

    /** The WOT tab's list for a hop: that ring's best, best first. Else the layer's people. */
    fun listed(layer: TrustMap.Layer, outer: TrustMapOuter, people: () -> TrustMap.LayerPeople): TrustMap.LayerPeople {
        val hop = layer.hop ?: return people()
        return TrustMap.LayerPeople(emptyList(), outer.rings.firstOrNull { it.hop == hop }?.top.orEmpty())
    }
}
