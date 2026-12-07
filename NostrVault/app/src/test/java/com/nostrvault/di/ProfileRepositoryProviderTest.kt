package com.nostrvault.di

import android.content.Context
import com.nostrvault.data.local.ProfileRepository
import io.mockk.every
import io.mockk.mockk
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * Hilt builds NostrService inside Application.super.onCreate(), and its first
 * act is to read the profile and relay-list cache. The repository it is handed
 * must already point at the cache folder, or that read finds nothing and the
 * next save overwrites the file with only this session's profiles.
 */
class ProfileRepositoryProviderTest {
    private lateinit var filesDir: File

    @Before fun setUp() {
        filesDir = Files.createTempDirectory("profrepo").toFile()
        ProfileRepository.resetForTest()
    }

    @After fun tearDown() {
        ProfileRepository.resetForTest()
        filesDir.deleteRecursively()
    }

    @Test fun providedRepositoryReadsLastSessionsCacheBeforeAppInit() {
        val dir = File(filesDir, "nostrvault_data").apply { mkdirs() }
        File(dir, "profiles.json").writeText("""{"abc":{"pubkey":"abc","name":"Seen before"}}""")
        File(dir, "outbox_relays.json").writeText("""{"abc":["wss://relay.example"]}""")
        val dirForApp = filesDir
        val context = mockk<Context>()
        every { context.filesDir } returns dirForApp

        // What Hilt hands NostrService, before NostrVaultApp calls init itself.
        val repo = AppModule.provideProfileRepository(context)

        assertTrue(repo.isInitialized)
        assertEquals("Seen before", repo.loadProfiles()["abc"]?.name)
        assertEquals(listOf("wss://relay.example"), repo.loadOutboxRelays()["abc"])
    }
}
