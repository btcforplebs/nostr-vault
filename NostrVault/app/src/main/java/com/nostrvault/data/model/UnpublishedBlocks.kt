package com.nostrvault.data.model

import com.nostrvault.relay.HavenConfig

/**
 * Public blocks made on this device that no relay has taken yet ([HavenConfig.unpublishedBlocksPerAccount], by
 * account npub). The published mute list replaces this device's at launch and on an account switch, which used to
 * unblock anyone whose block never went out.
 */
object UnpublishedBlocks {
    /** Added when a private block fails and took the person's waiting public block with it. */
    const val UNBLOCKED_SOON = "They'll be unblocked when the app next opens."

    fun adding(config: HavenConfig, account: String, npub: String): Map<String, List<String>> =
        config.unpublishedBlocksPerAccount + (account to (config.unpublishedBlocksPerAccount[account].orEmpty() + npub).distinct())

    /** The map without [npubs] for [account]: published, or unblocked. */
    fun without(config: HavenConfig, account: String, npubs: Set<String>): Map<String, List<String>> {
        val rest = config.unpublishedBlocksPerAccount[account].orEmpty().filter { it !in npubs }
        return if (rest.isEmpty()) config.unpublishedBlocksPerAccount - account
        else config.unpublishedBlocksPerAccount + (account to rest)
    }

    /** [published], the public blocks of a list just read, with [account]'s unpublished ones. Never one of [private]. */
    fun keptOver(config: HavenConfig, account: String, published: List<String>, private: List<String>): List<String> =
        (published + config.unpublishedBlocksPerAccount[account].orEmpty().filter { it !in private }).distinct()
}
