package com.nostrvault.service

import android.util.Base64
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * saveLocally = false (Tron #3369 L1): the location-stripped copy of a phone-only Vault item goes to the media
 * servers only, never back into this phone's relay as a near-duplicate of the original.
 */
class BlossomSaveLocallyTest {
    private val phone = MockWebServer().apply { start() }
    private val mirror = MockWebServer().apply { start() }
    private val sha = "a".repeat(64)

    init {
        mockkStatic(Base64::class)
        every { Base64.encodeToString(any(), any()) } returns "signed-auth-header"
    }

    @After fun tearDown() { phone.shutdown(); mirror.shutdown() }

    private fun service(): BlossomService {
        val signer = mockk<NostrService>(relaxed = true)
        coEvery { signer.signEventAsync(any(), any(), any(), any(), any()) } returns NostrEvent(
            id = "e".repeat(64), pubkey = "p".repeat(64), createdAt = 1_700_000_000L, kind = 24242,
            tags = listOf(listOf("t", "upload")), content = "Blossom upload", sig = "s".repeat(128),
        )
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns MutableStateFlow(
            HavenConfig(ownerNpub = "npub1owner", relayPort = phone.port, blossomMirrors = listOf(mirror.url("/").toString().trimEnd('/'))),
        )
        return BlossomService(configStore, signer, mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true))
    }

    private fun file() = File.createTempFile("skip_local_", ".jpg").apply { writeBytes(ByteArray(8)); deleteOnExit() }

    private fun ok() = MockResponse().setResponseCode(200).setBody("""{"url":"${mirror.url("/$sha")}","sha256":"$sha"}""")

    @Test fun `the stripped copy goes to the media servers only`() = runBlocking {
        repeat(4) { phone.enqueue(ok()); mirror.enqueue(ok()) }
        service().uploadAndMirror(file(), sha, "image/jpeg", toHomeVault = false, saveLocally = false)
        assertEquals("nothing is saved on this phone's relay", 0, phone.requestCount)
        assertTrue("the media server gets it", mirror.requestCount > 0)
    }

    @Test fun `by default the phone keeps a copy too`() = runBlocking {
        repeat(4) { phone.enqueue(ok()); mirror.enqueue(ok()) }
        service().uploadAndMirror(file(), sha, "image/jpeg", toHomeVault = false)
        assertTrue("positive control: the phone's relay is asked", phone.requestCount > 0)
    }
}
