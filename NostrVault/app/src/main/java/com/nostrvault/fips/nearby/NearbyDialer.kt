package com.nostrvault.fips.nearby

/**
 * When to hand the engine a nearby phone's address. Pure, so it is tested without radios: the service feeds it what
 * the lanes see and what the engine has linked, and dials what it returns.
 *
 * Rules (Apple's NearbyCore, plus one fallback): the smaller npub dials; an unlinked peer is tried every
 * [NearbyAdvert.REDIAL_UNLINKED_MS], a linked one refreshed every [NearbyAdvert.REDIAL_LINKED_MS]; a peer that should
 * dial us but has not linked in [NearbyAdvert.FALLBACK_DIAL_MS] is dialed by us; at most [NearbyAdvert.MAX_PEERS].
 */
class NearbyDialer {
    private val firstSeen = HashMap<String, Long>()
    private val lastDial = HashMap<String, Long>()

    /** One dial to make: [npub] at [address]. */
    data class Dial(val npub: String, val address: String, val lane: NearbyLaneKind)

    fun due(ownNpub: String, sightings: List<NearbySighting>, linked: Set<String>, now: Long): List<Dial> {
        val seen = sightings.map { it.npub }.toSet()
        firstSeen.keys.retainAll(seen)
        lastDial.keys.retainAll(seen)
        val out = ArrayList<Dial>()
        for ((npub, list) in sightings.groupBy { it.npub }) {
            val since = firstSeen.getOrPut(npub) { now }
            if (npub !in linked && linked.size + out.size >= NearbyAdvert.MAX_PEERS) continue
            // Wi-Fi Direct first: it is the one link that works with no shared network at all.
            val pick = list.filter { it.address != null }.minByOrNull { it.lane.ordinal } ?: continue
            val ours = pick.mustDial || NearbyAdvert.shouldDial(ownNpub, npub) || now - since >= NearbyAdvert.FALLBACK_DIAL_MS
            if (!ours) continue
            val wait = if (npub in linked) NearbyAdvert.REDIAL_LINKED_MS else NearbyAdvert.REDIAL_UNLINKED_MS
            val last = lastDial[npub]
            if (last != null && now - last < wait) continue
            lastDial[npub] = now
            out += Dial(npub, pick.address!!, pick.lane)
        }
        return out
    }

    fun reset() {
        firstSeen.clear()
        lastDial.clear()
    }
}
