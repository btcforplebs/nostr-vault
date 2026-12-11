package com.nostrvault.fips

import com.nostrvault.relay.HavenConfig
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * FIPS Node bindings (NV FIPS Node P2): the shape the mesh key signs, re-binding when FIPS Node's npub changes, and a
 * paired device's node key reaching own_devices and the relay's paired set (mixed pair). The signature checks are
 * haven-go's (mesh_node_binding_test.go). Twin of Apple's FipsNodeBindingLogicTests.
 */
class FipsNodeBindingTest {
    private val mac = "npub1qgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpq2yz0cn"
    private val nodeA = "npub1qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvps0km4w3"
    private val phone = "npub1qyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqs8j9gdm"
    private val nodeB = "npub1nodeb"

    private fun config(bindings: Map<String, FipsNodeBinding.Record>) =
        HavenConfig(fipsPeers = listOf(mac), fipsMesh = FipsMeshSettings(nodeBindings = bindings))

    @Test
    fun `the binding names only the node`() {
        assertEquals(30078, FipsNodeBinding.KIND)
        assertEquals(listOf(listOf("d", "nostrvault/fips-node-binding"), listOf("node", nodeA)), FipsNodeBinding.tags(nodeA))
    }

    @Test
    fun `a new node npub needs a new binding`() {
        assertTrue(FipsNodeBinding.needsNewBinding(null, nodeA))
        val own = FipsNodeBinding.Record(nodeA, "{}", 1)
        assertFalse("same node: send the old one again", FipsNodeBinding.needsNewBinding(own, nodeA))
        assertTrue("FIPS Node reset or reinstalled", FipsNodeBinding.needsNewBinding(own, nodeB))
    }

    @Test
    fun `the newest binding wins and an unpaired device's goes`() {
        val old = FipsNodeBinding.Record(nodeA, "a", 10)
        val new = FipsNodeBinding.Record(nodeB, "b", 20)
        assertEquals(new, FipsNodeBinding.merged(mapOf(mac to old), mapOf(mac to new), setOf(mac))[mac])
        assertEquals("a slow relay's older one never undoes a newer", new, FipsNodeBinding.merged(mapOf(mac to new), mapOf(mac to old), setOf(mac))[mac])
        assertTrue(FipsNodeBinding.merged(mapOf(mac to new), emptyMap(), setOf(phone)).isEmpty())
    }

    @Test
    fun `a mixed pair reaches own devices and the paired set`() {
        val c = config(mapOf(mac to FipsNodeBinding.Record(nodeA, "{\"k\":1}", 1)))
        assertEquals(listOf(mac, nodeA), MeshEnginePlan.ownDevices(c, phone))
        assertEquals(listOf(mac), MeshEnginePlan.pairedDevices(c, phone))
        val set = Json.parseToJsonElement(MeshDeviceSetSync.json(c, phone)!!) as JsonObject
        val devices = set["devices"] as JsonArray
        assertEquals("the node is not a paired device of its own", 1, devices.size)
        assertEquals("{\"k\":1}", (devices[0] as JsonObject)["binding"]!!.jsonPrimitive.content)
        // Re-bound: own_devices changes, so a running engine restarts with it, and the old node is out.
        val rebound = config(mapOf(mac to FipsNodeBinding.Record(phone, "{}", 2)))
        assertFalse(MeshEnginePlan.ownDevices(rebound, null).contains(nodeA))
    }

    @Test
    fun `a node claimed twice or that is a listed device counts for none`() {
        assertTrue(FipsNodeBinding.boundNodes(listOf(mac, phone), mapOf(mac to FipsNodeBinding.Record(nodeA, "", 1), phone to FipsNodeBinding.Record(nodeA, "", 1))).isEmpty())
        assertTrue(FipsNodeBinding.boundNodes(listOf(mac, phone), mapOf(mac to FipsNodeBinding.Record(phone, "", 1))).isEmpty())
        assertNull(FipsNodeBinding.boundNodes(listOf(mac), mapOf(phone to FipsNodeBinding.Record(nodeA, "", 1)))[phone])
    }

    @Test
    fun `a relay event is kept only when the engine's check passes`() {
        val hex = "01".repeat(32)
        val msg = "[\"EVENT\",\"s1\",{\"id\":\"x\",\"pubkey\":\"$hex\",\"created_at\":5,\"kind\":30078,\"tags\":[],\"content\":\"\",\"sig\":\"y\"}]"
        val got = FipsNodeBindingSync.record(msg, "s1") { _, _ -> nodeA }
        assertEquals(nodeA, got?.second?.node)
        assertEquals(5L, got?.second?.at)
        assertNull(FipsNodeBindingSync.record(msg, "s1") { _, _ -> null })
        assertNull(FipsNodeBindingSync.record(msg, "other") { _, _ -> nodeA })
    }

    @Test
    fun `a foreground fetch is due at most every ten minutes`() {
        assertTrue(FipsNodeBindingSync.dueForRefresh(0, 5))
        assertFalse(FipsNodeBindingSync.dueForRefresh(1_000, 1_000 + FipsNodeBindingSync.REFRESH_EVERY_MS - 1))
        assertTrue(FipsNodeBindingSync.dueForRefresh(1_000, 1_000 + FipsNodeBindingSync.REFRESH_EVERY_MS))
    }
}
