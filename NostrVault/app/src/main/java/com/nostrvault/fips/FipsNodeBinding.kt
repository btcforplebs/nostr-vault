package com.nostrvault.fips

import kotlinx.serialization.Serializable

/**
 * FIPS Node binding (NV FIPS Node P2; haven-go mesh_node_binding.go has the checks). A device on FIPS Node signs, with
 * its mesh key and never the account key, one kind-30078 event naming its FIPS Node npub, and puts it on the finder
 * relays. Its paired devices check it and let the node's key in as that device (mixed pair: one side on FIPS Node, one
 * still on NV's engine). The pure part, unit-tested. Twin of Apple's `FipsNodeBindingLogic.swift`.
 */
object FipsNodeBinding {
    const val KIND = 30078
    const val D = "nostrvault/fips-node-binding"

    /** One checked binding: the node npub it names, the event's JSON, and its created_at (the newest wins). */
    @Serializable
    data class Record(val node: String, val event: String, val at: Long)

    /** The tags of this device's binding to [node]. */
    fun tags(node: String): List<List<String>> = listOf(listOf("d", D), listOf("node", node))

    /** This device must sign a new binding: none yet, or FIPS Node's npub changed (reset or reinstall). */
    fun needsNewBinding(own: Record?, node: String): Boolean = own?.node != node

    /** [records] with [fetched] merged in, the newest per device winning, limited to [devices]. */
    fun merged(records: Map<String, Record>, fetched: Map<String, Record>, devices: Set<String>): Map<String, Record> =
        devices.mapNotNull { npub ->
            val kept = records[npub]
            val got = fetched[npub]
            val pick = when {
                kept != null && got != null -> if (got.at > kept.at) got else kept
                else -> kept ?: got
            }
            pick?.let { npub to it }
        }.toMap()

    /**
     * Device npub -> bound node npub for [devices]. A node claimed by two devices, or that is itself a listed device,
     * counts for none (haven-go drops it too).
     */
    fun boundNodes(devices: List<String>, records: Map<String, Record>): Map<String, String> {
        val listed = devices.toSet()
        val nodes = listed.mapNotNull { d -> records[d]?.node?.let { d to it } }
        val claims = nodes.groupingBy { it.second }.eachCount()
        return nodes.filter { (_, node) -> claims[node] == 1 && node !in listed }.toMap()
    }
}
