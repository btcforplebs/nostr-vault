package com.nostrvault.service.nsitehost

/** This phone's one FIPS node, run by the FIPS Node app. Nostr Vault only asks it for ports on its address. */
interface NsiteNode {
    sealed interface Found {
        /** [run] changes with every new connection to the node: what was open on the last one is gone. */
        data class Up(val npub: String, val address: String, val run: Long) : Found
        data class Missing(val why: Why) : Found
    }

    /** Why there is no node to host on, in the words of the page. */
    enum class Why(val line: String) {
        NOT_INSTALLED("FIPS Node isn't on this phone. Install it to host your sites."),
        NOT_FIPS_NODE("Another app on this phone answers in FIPS Node's place. Remove it to host your sites."),
        NEEDS_OK("Nostr Vault needs your OK to use FIPS Node."),
        NOT_SHARED("FIPS Node isn't letting other apps use it. Turn that on in FIPS Node."),
        NOT_RUNNING("FIPS Node isn't running. The site comes back when it is."),
        NO_ANSWER("FIPS Node didn't answer. Is it running and up to date?"),
        NO_LIBRARY("This build can't host sites on this phone's processor."),
    }

    sealed interface Listen {
        data object Ok : Listen
        data class Refused(val why: String) : Listen
        data object None : Listen
    }

    /** What can be said without connecting: null when nothing is known to be missing. */
    fun missing(): Why?

    /** Connects when it isn't, and says whether the node runs. */
    suspend fun find(): Found

    /** Opens [port] at the node, for everyone on the mesh. */
    suspend fun listen(port: Int): Listen
    suspend fun unlisten(port: Int)

    /** Brings [port]'s visitors to 127.0.0.1:[localPort]. */
    suspend fun serve(port: Int, localPort: Int): Boolean
    suspend fun unserve(port: Int)

    /** Lets go of the node. Every port is shut. */
    suspend fun close()
}
