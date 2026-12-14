package com.nostrvault.service

import android.content.ContentResolver
import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/**
 * A silent-only sign (the dashboard counts' relay AUTH, on every resume) never
 * opens Amber's approval screen: when Amber can't sign in the background, the
 * answer is null. A normal sign still falls back to the screen.
 */
class AmberSilentSignTest {
    private val owner = "a".repeat(64)

    // Amber's ContentProvider can't sign in the background: no grant yet.
    private val resolver = mockk<ContentResolver> {
        every { query(any(), any(), any(), any(), any()) } returns null
    }
    private val context = mockk<Context> { every { contentResolver } returns resolver }
    private val configStore = mockk<ConfigStore> {
        every { config } returns MutableStateFlow(HavenConfig(ownerNpub = owner, signingMode = "amber"))
    }
    // Restores the owner as its pubkey from config (amber mode, hex owner).
    private val amber = AmberSignerService(context, configStore)

    @Before
    fun setUp() {
        mockkObject(AmberResultBridge)
        coEvery { AmberResultBridge.launchAndAwait(any(), any()) } returns null
    }

    @After
    fun tearDown() {
        unmockkObject(AmberResultBridge)
    }

    @Test
    fun `silent only never launches the approval screen and gives null`() = runBlocking {
        assertNull(amber.signEvent("{}", asOwner = true, silentOnly = true))
        coVerify(exactly = 0) { AmberResultBridge.launchAndAwait(any(), any()) }
    }

    /**
     * A normal sign with no silent answer offers the background grant once per
     * session (every signed kind), then the per-sign screen; the next normal
     * sign goes straight to the per-sign screen.
     */
    @Test
    fun `a normal sign offers the grant once, then the approval screen`() = runBlocking {
        assertNull(amber.signEvent("{}", asOwner = true))
        coVerify(exactly = 2) { AmberResultBridge.launchAndAwait(any(), any()) }
        assertNull(amber.signEvent("{}", asOwner = true))
        coVerify(exactly = 3) { AmberResultBridge.launchAndAwait(any(), any()) }
    }

    /** A silent decrypt (DM drain, mute list, drafts) opens nothing, not even the grant screen. */
    @Test
    fun `silent decrypt never opens Amber`() = runBlocking {
        assertNull(amber.nip44Decrypt("x", "b".repeat(64), silentOnly = true))
        assertNull(amber.nip04Decrypt("x", "b".repeat(64), silentOnly = true))
        coVerify(exactly = 0) { AmberResultBridge.launchAndAwait(any(), any()) }
    }

    /** Amber drops a sign_event permission without a kind, so each one names its kind. */
    @Test
    fun `the background grant names a kind for every sign_event`() {
        val perms = kotlinx.serialization.json.Json.parseToJsonElement(AmberSignerService.BACKGROUND_PERMISSIONS_JSON)
            as kotlinx.serialization.json.JsonArray
        val signs = perms.map { it as kotlinx.serialization.json.JsonObject }
            .filter { (it["type"] as kotlinx.serialization.json.JsonPrimitive).content == "sign_event" }
        org.junit.Assert.assertTrue(signs.isNotEmpty())
        signs.forEach { org.junit.Assert.assertNotNull(it.toString(), it["kind"]) }
        val kinds = signs.map { (it["kind"] as kotlinx.serialization.json.JsonPrimitive).content.toInt() }.toSet()
        // AUTH, DM seal, reaction, delete, mute list, DM relays, Blossom auth, group chat.
        listOf(22242, 13, 7, 5, 10000, 10050, 24242, 9).forEach {
            org.junit.Assert.assertTrue("kind $it", it in kinds)
        }
        val types = perms.map { ((it as kotlinx.serialization.json.JsonObject)["type"] as kotlinx.serialization.json.JsonPrimitive).content }
        listOf("nip04_decrypt", "nip44_decrypt", "nip44_encrypt", "nip04_encrypt").forEach {
            org.junit.Assert.assertTrue(it, it in types)
        }
    }

    /** A literal kind handed to signEventAsync must be in the grant, or Amber asks every time. */
    @Test
    fun `every literal signed kind is in the grant`() {
        val root = listOf(java.io.File("src/main/java"), java.io.File("app/src/main/java")).first { it.isDirectory }
        val call = Regex("""signEventAsync\(\s*kind\s*=\s*(\d+)""")
        val missing = root.walkTopDown().filter { it.extension == "kt" }.flatMap { f ->
            call.findAll(f.readText()).map { it.groupValues[1].toInt() to f.name }
        }.filter { it.first !in AmberSignerService.SIGNED_KINDS }.toList()
        org.junit.Assert.assertTrue("kinds signed but not in AmberSignerService.SIGNED_KINDS: $missing", missing.isEmpty())
    }
}
