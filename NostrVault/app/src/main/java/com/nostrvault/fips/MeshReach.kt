package com.nostrvault.fips

import com.nostrvault.relay.HavenConfig

/**
 * How a device of yours is reached, beyond in reach / Offline (iOS MeshReach). A device the engine has no direct
 * link to can still be reached through a public seed both link to, when the direct UDP punch fails (a firewall);
 * the engine lists it under `sessions`, not `peers`. And when this phone has not linked even a seed, with seeds on,
 * its own network blocks the mesh's UDP.
 */
object MeshReach {
    const val VIA_SEED_LINE = "On the mesh through a public seed · slower"
    const val BLOCKED_LINE = "Your network blocks the mesh (UDP)"
    /** Seeds usually link within a few seconds; give a slow network this long before blaming it. */
    const val BLOCKED_AFTER_S = 30L

    /** Reached only through another node: a session, and no direct link. */
    fun viaSeed(npub: String, peers: List<String>, sessions: List<String>): Boolean = npub !in peers && npub in sessions

    /** Up a while with public seeds on, and nothing linked, not even a seed. */
    fun blocked(status: FipsStatus, publicSeeds: Boolean): Boolean =
        status.running && publicSeeds && status.uptimeSeconds >= BLOCKED_AFTER_S && status.peers.isEmpty()

    /** My Devices as the running engine sees them: direct links, seed routes, and a blocked network. */
    fun devices(cfg: HavenConfig, st: FipsStatus): List<MyDevice> = MyDevicesRules.list(
        cfg.fipsPeers, cfg.homeVaultNpub, cfg.fipsMesh.devices, st.peers, cfg.ownerNpub,
        sessions = st.sessions,
        blocked = blocked(st, publicSeeds = cfg.fipsMesh.middleServer == FipsMeshSettings.MIDDLE_PUBLIC),
    )

    /** The device page's dot. */
    fun deviceLine(d: MyDevice): String = when {
        d.inReach -> "In reach"
        d.viaSeed -> "In reach through a public seed"
        d.blocked -> BLOCKED_LINE
        else -> "Not in reach"
    }

    /** The dashboard card's words for a device (read out by TalkBack). */
    fun cardLine(d: MyDevice): String = when {
        d.inReach -> "On the mesh"
        d.viaSeed -> "On the mesh through a public seed"
        d.blocked -> BLOCKED_LINE
        else -> "Not on the mesh"
    }
}
