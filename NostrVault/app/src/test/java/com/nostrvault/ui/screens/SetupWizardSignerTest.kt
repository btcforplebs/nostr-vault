package com.nostrvault.ui.screens

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.AmberSignerService
import com.nostrvault.service.NIP46Service
import com.nostrvault.service.NIP49Service
import com.nostrvault.setup.IdentityInput
import com.nostrvault.setup.IdentityKeys
import com.nostrvault.ui.screens.settings.AccountAdder
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Collections

/**
 * Sign-in connects a signer, then the person goes Back and is someone else: that signer goes, with its session, and
 * can be added later. A signer of an account already here, and the new owner's own, stay. Made-up keys only.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class SetupWizardSignerTest {
    private val filesDir: File = Files.createTempDirectory("setup-signer").toFile()
    private val context = mockk<Context>(relaxed = true) { every { filesDir } returns this@SetupWizardSignerTest.filesDir }

    private val firstHex = "a1".repeat(32)
    private val first = HavenBridge.encodeNpub(firstHex)!!
    private val secondHex = "b2".repeat(32)
    private val second = HavenBridge.encodeNpub(secondHex)!!
    private val secondKeyHex = "c3".repeat(32)
    private val secondNsec = HavenBridge.encodeNsec(secondKeyHex)!!
    private val firstSigner = "d4".repeat(32)
    private val secondSigner = "e5".repeat(32)
    private val firstLink = "bunker://$firstSigner?relay=wss://r.example"
    private val secondLink = "bunker://$secondSigner?relay=wss://r.example"

    private val appKeys = "f6".repeat(32) + ":" + "07".repeat(32)
    private val live = Collections.synchronizedMap(mutableMapOf<String, String>())
    private fun login(url: String): String? {
        val signer = url.removePrefix("bunker://").substringBefore("?")
        val user = mapOf(firstSigner to firstHex, secondSigner to secondHex)[signer] ?: return null
        live[signer] = user
        return user
    }
    private val bridge = object : NIP46Service.Bridge {
        override fun connect(clientSecretKey: String, bunkerUrl: String) = login(bunkerUrl)
        override fun connectBackground(clientSecretKey: String, bunkerUrl: String) = login(bunkerUrl)
        override fun activate(signerPubkey: String): String? = live[signerPubkey]
        override fun drop(signerPubkey: String) { live.remove(signerPubkey) }
        override fun ping() = 0
        override fun signWith(signerPubkey: String, eventJson: String): String? = null
    }

    private val credentials = mockk<CredentialStore>(relaxed = true) {
        every { getNsec(any()) } returns null
        every { getCredentialHexKey(any()) } returns null
    }
    private val amber = mockk<AmberSignerService>(relaxed = true)
    private lateinit var store: ConfigStore
    private lateinit var viewModel: SetupWizardViewModel
    private val config: HavenConfig get() = store.config.value

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkObject(HavenBridge)
        every { HavenBridge.generateKeypair() } returns appKeys
        mockkObject(IdentityKeys)
        every { IdentityKeys.publicKey(secondKeyHex) } returns secondHex
        mockkObject(NIP49Service)
        every { NIP49Service.encrypt(any(), any()) } returns "ncryptsec1made"
        NIP46Service.bridge = bridge
        store = ConfigStore(context).apply {
            secretVault = object : ConfigStore.SecretVault {
                private val held = Collections.synchronizedMap(mutableMapOf<String, String>())
                override fun read(account: String) = held[account]
                override fun write(account: String, value: String): Boolean { held[account] = value; return true }
                override fun delete(account: String): Boolean { held.remove(account); return true }
            }
            keyVault = object : ConfigStore.KeyVault {
                override fun read(hexPubkey: String): String? = null
                override fun write(hexKey: String, hexPubkey: String) = true
                override fun forgetOwner(hexPubkey: String?, npub: String) {}
            }
            reload()
        }
        viewModel = SetupWizardViewModel(
            configStore = store,
            credentialStore = credentials,
            amberSignerService = amber,
            blossomService = mockk(relaxed = true),
            nostrService = mockk(relaxed = true),
            relayImportService = mockk(relaxed = true),
            statsService = mockk(relaxed = true),
            appContext = context,
            firstRunImport = mockk(relaxed = true) {
                every { state } returns MutableStateFlow(com.nostrvault.service.FirstRunImport.State.Idle)
            },
        )
        viewModel.choosePath(SetupPath.USE_NOSTR)
    }

    @After fun tearDown() {
        NIP46Service.disconnectForTest()
        unmockkObject(HavenBridge, IdentityKeys, NIP49Service)
        Dispatchers.resetMain()
        filesDir.deleteRecursively()
    }

    private fun settle() = runBlocking { withTimeout(10_000) { viewModel.isLoading.first { !it } } }

    private fun signIn(raw: String) {
        viewModel.setUseNostrInput(raw)
        viewModel.setUseNostrPassword("longenough")
        viewModel.setUseNostrConfirm("longenough")
        viewModel.continueUseNostr()
        settle()
        assertNull(viewModel.error.value)
    }

    private fun assertFirstSignerGone() {
        assertNull(config.accountBunkerConfigs[first])
        assertFalse(firstSigner in live)
    }

    @Test fun `a key after Back drops the signer, which can then be added`() {
        signIn(firstLink)
        assertEquals(first, config.ownerNpub)
        assertTrue(firstSigner in live)
        signIn(secondNsec)
        assertEquals(second, config.ownerNpub)
        assertEquals("local", config.signingMode)
        assertFirstSignerGone()
        assertFalse(NIP46Service.isConnected.value)

        assertNull(runBlocking { AccountAdder(store, credentials).add(IdentityInput.parse(firstLink)) })
        assertEquals(listOf(first), config.accountNpubs)
        assertNotNull(config.bunkerConfig(first))
        assertEquals(second, config.ownerNpub)
    }

    @Test fun `a public key after Back drops the signer`() {
        signIn(firstLink)
        signIn(second)
        assertEquals(second, config.ownerNpub)
        assertFirstSignerGone()
    }

    @Test fun `Amber after Back drops the signer`() {
        coEvery { amber.getPublicKey() } returns secondHex
        every { amber.signerPackage } returns "amber"
        signIn(firstLink)
        viewModel.useAmberForUseNostr()
        settle()
        assertEquals(second, config.ownerNpub)
        assertFirstSignerGone()
    }

    @Test fun `another signer after Back drops the first and stays live`() {
        signIn(firstLink)
        signIn(secondLink)
        assertEquals(second, config.ownerNpub)
        assertFirstSignerGone()
        assertNotNull(config.bunkerConfig(second))
        assertEquals(mapOf(secondSigner to secondHex), live.toMap())
        assertEquals(secondHex, NIP46Service.connectedPubkey)
    }

    @Test fun `the new owner's own signer stays`() {
        signIn(firstLink)
        signIn(firstLink)
        assertNotNull(config.bunkerConfig(first))
        assertTrue(firstSigner in live)
        signIn(first)
        assertEquals(first, config.ownerNpub)
        assertNotNull(config.bunkerConfig(first))
        assertTrue(firstSigner in live)
    }

    @Test fun `a signer that was here before this setup stays`() {
        val before = AccountBunkerConfig(firstLink, firstHex, clientSecretKey = "sk", clientPubkey = "pk")
        store.update { it.copy(accountNpubs = listOf(first), accountBunkerConfigs = mapOf(first to before)) }
        signIn(firstLink)
        signIn(secondNsec)
        assertNotNull(config.bunkerConfig(first))
        assertTrue(firstSigner in live)
    }

    @Test fun `an account added since keeps its signer`() {
        signIn(firstLink)
        store.update { it.copy(accountNpubs = listOf(first)) }
        signIn(secondNsec)
        assertNotNull(config.bunkerConfig(first))
        assertTrue(firstSigner in live)
    }

    @Test fun `another way in after Back leaves no owner, never the signer's account without its signer`() {
        for (path in listOf(SetupPath.USE_NOSTR, SetupPath.NEW_TO_NOSTR)) {
            viewModel.choosePath(SetupPath.USE_NOSTR)
            signIn(firstLink)
            // Create an account makes a key at once and owns it: none here, to see what choosePath itself leaves.
            every { HavenBridge.generateKeypair() } returns null
            viewModel.choosePath(path)
            settle()
            every { HavenBridge.generateKeypair() } returns appKeys
            assertEquals("", config.ownerNpub)
            assertEquals("", store.activeAccountHexPubkey.value)
            assertEquals("local", config.signingMode)
            assertFirstSignerGone()
            // They change their mind: the same signer connects again, whole.
            viewModel.choosePath(SetupPath.USE_NOSTR)
            signIn(firstLink)
            assertEquals(first, config.ownerNpub)
            assertEquals("nip46", config.effectiveSigningMode(first))
            assertTrue(firstSigner in live)
        }
    }
}
