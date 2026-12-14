package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.HavenConfig
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * A gift wrap the signer opens but that is not a DM for us (an app-data or note
 * rumor, a sealer that isn't the author, the signer's error text) is dropped and
 * the Amber drain moves on. It used to read as "the signer can't decrypt": the
 * drain stopped at the first one, every DM behind it stayed hidden, and the
 * inbox asked to turn on auto-sign in Amber.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GiftWrapDroppedNotBlockedTest {
    private val owner = "npub1owner"
    private val alice = "b".repeat(64)
    private val mallory = "a".repeat(64)
    private val config = MutableStateFlow(HavenConfig(ownerNpub = owner, accountSigningModes = mapOf(owner to "amber")))

    private fun seal(pubkey: String, content: String) = """{"pubkey":"$pubkey","kind":13,"content":"$content"}"""
    private fun rumor(pubkey: String, kind: Int) = """{"pubkey":"$pubkey","kind":$kind,"content":"hi","tags":[]}"""

    /** A signer that opens each layer from a fixed table; null = won't decrypt. */
    private val table = mapOf(
        "wrap-appdata" to seal(alice, "seal-appdata"),
        "seal-appdata" to rumor(alice, 30078),
        "wrap-note" to seal(alice, "seal-note"),
        "seal-note" to rumor(alice, 1),
        "wrap-spoof" to seal(mallory, "seal-spoof"),
        "seal-spoof" to rumor(alice, 14),
        "wrap-error" to "Could not decrypt the message",
        "wrap-dm" to seal(alice, "seal-dm"),
        "seal-dm" to rumor(alice, 14),
        "wrap-halfway" to seal(alice, "seal-locked"),
    )
    private val decrypt: suspend (String, String) -> String? = { ciphertext, _ -> table[ciphertext] }

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkObject(CredentialStore)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
    }

    @After
    fun tearDown() {
        unmockkObject(CredentialStore)
        Dispatchers.resetMain()
    }

    @Test
    fun `a DM opens`() = runTest {
        val r = NIP17Service.unwrapGiftWrap("wrap-dm", "e".repeat(64), decrypt)
        assertTrue(r is GiftWrapUnwrap.Opened)
        assertEquals(rumor(alice, 14), (r as GiftWrapUnwrap.Opened).rumorJson)
    }

    @Test
    fun `wraps that open to something else are dropped, not signer trouble`() = runTest {
        for (w in listOf("wrap-appdata", "wrap-note", "wrap-spoof", "wrap-error")) {
            assertEquals(w, GiftWrapUnwrap.Dropped, NIP17Service.unwrapGiftWrap(w, "e".repeat(64), decrypt))
        }
    }

    @Test
    fun `only a signer that won't decrypt is unavailable`() = runTest {
        assertEquals(GiftWrapUnwrap.SignerUnavailable, NIP17Service.unwrapGiftWrap("wrap-unknown", "e".repeat(64), decrypt))
        assertEquals(GiftWrapUnwrap.SignerUnavailable, NIP17Service.unwrapGiftWrap("wrap-halfway", "e".repeat(64), decrypt))
        val throwing: suspend (String, String) -> String? = { _, _ -> error("binder died") }
        assertEquals(GiftWrapUnwrap.SignerUnavailable, NIP17Service.unwrapGiftWrap("wrap-dm", "e".repeat(64), throwing))
    }

    @Test
    fun `the Amber drain moves past non-DM wraps and shows no banner`() = runTest {
        val amber = mockk<AmberSignerService>(relaxed = true)
        coEvery { amber.nip44Decrypt(any(), any(), any()) } answers { table[firstArg()] }
        val service = DMService(
            configStore = mockk<ConfigStore>(relaxed = true) {
                every { config } returns this@GiftWrapDroppedNotBlockedTest.config
                every { accountSwitches } returns emptyFlow()
            },
            credentialStore = CredentialStore,
            nostrService = mockk(relaxed = true),
            amberSignerService = amber,
            feedService = stubFeedService(),
        )
        listOf("wrap-appdata", "wrap-note", "wrap-spoof", "wrap-error").forEachIndexed { n, content ->
            service.pendingDecryptQueue.add(buildJsonObject {
                put("id", "$n".repeat(64)); put("kind", 1059); put("pubkey", "c".repeat(64)); put("content", content)
            })
        }

        service.decryptPending()

        assertEquals(0, service.pendingDecryptQueue.size)
        assertFalse(service.decryptBlocked.value)
    }
}
