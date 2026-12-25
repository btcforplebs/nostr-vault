package com.nostrvault.ui.screens.wallet

import androidx.lifecycle.ViewModelStore
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.NwcBackup
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NWCService
import com.nostrvault.service.NostrService
import com.nostrvault.service.NwcBackupService
import com.nostrvault.service.NwcBalanceCache
import com.nostrvault.service.WalletState
import com.nostrvault.service.WalletStatus
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** The Wallet page stays open under the wallet's own page: both show the same balance and saved wallet. */
@OptIn(ExperimentalCoroutinesApi::class)
class WalletPagesAgreeTest {
    private val uri = "nostr+walletconnect://${"a".repeat(64)}?relay=wss://r.example&secret=${"b".repeat(64)}"
    private val old = "nostr+walletconnect://${"c".repeat(64)}?relay=wss://r.example&secret=${"d".repeat(64)}"
    private val me = "f".repeat(64)
    private val config = mockk<ConfigStore>(relaxed = true)
    private val nwc = mockk<NWCService>(relaxed = true)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val backup = mockk<NwcBackupService>(relaxed = true)
    private val written = MutableStateFlow<NwcBackupService.Written?>(null)

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        NwcBalanceCache.clear()
        every { config.config } returns MutableStateFlow(HavenConfig(nwcURI = uri))
        every { nostr.activeHexPubkey } returns me
        every { nostr.lockPostingAccount() } returns PostingAccount.Lock("npub1me", me)
        every { backup.written } returns written
        coEvery { nwc.getBalance() } returns 100_000
        coEvery { backup.status(any(), any()) } returns NwcBackup.Status.Saved(old, 1)
    }

    private val pages = ViewModelStore()

    @After fun tearDown() {
        pages.clear()
        NwcBalanceCache.clear()
        Dispatchers.resetMain()
    }

    private fun page() = WalletViewModel(
        configStore = config, nwcService = nwc, nostrService = nostr, zapHistoryService = mockk(relaxed = true),
        nwcBackupService = backup,
        walletStatus = mockk<WalletStatus>(relaxed = true) { every { state } returns MutableStateFlow(mockk<WalletState>(relaxed = true)) },
        payments = mockk(relaxed = true),
    ).also { pages.put("page ${pages.keys().size}", it) }

    @Test fun `a balance read on one page shows on the other`() {
        val wallet = page()
        val nwcPage = page()
        assertEquals(100L, wallet.lightningBalance.value)
        coEvery { nwc.getBalance() } returns 60_000
        nwcPage.refreshBalance()
        assertEquals(60L, wallet.lightningBalance.value)
    }

    @Test fun `another wallet's balance doesn't`() {
        val wallet = page()
        NwcBalanceCache.put(old, 5)
        assertEquals(100L, wallet.lightningBalance.value)
    }

    @Test fun `the saved wallet one page wrote is the one the other offers`() {
        val wallet = page()
        assertEquals(old, (wallet.backupStatus.value as NwcBackup.Status.Saved).uri)
        written.value = NwcBackupService.Written(me, NwcBackup.Status.Saved(uri, 2))
        assertEquals(uri, (wallet.backupStatus.value as NwcBackup.Status.Saved).uri)
        written.value = NwcBackupService.Written(me, NwcBackup.Status.Empty)
        assertEquals(NwcBackup.Status.Empty, wallet.backupStatus.value)
        written.value = NwcBackupService.Written("9".repeat(64), NwcBackup.Status.Saved(old, 3))
        assertEquals("another account's stays theirs", NwcBackup.Status.Empty, wallet.backupStatus.value)
    }

    @Test fun `a look that began before a save doesn't bring the old one back`() {
        val answer = CompletableDeferred<NwcBackup.Status>()
        val wallet = page()
        coEvery { backup.status(any(), any()) } coAnswers { answer.await() }
        wallet.refreshBackupStatus(askSigner = false)
        written.value = NwcBackupService.Written(me, NwcBackup.Status.Saved(uri, 2))
        answer.complete(NwcBackup.Status.Saved(old, 1))
        assertEquals(uri, (wallet.backupStatus.value as NwcBackup.Status.Saved).uri)
    }

    @Test fun `history says it couldn't load over the payments it still shows`() {
        assertEquals(HistoryNotice(null, null), historyNotice(null, hasRows = true, atEnd = false))
        assertEquals(HistoryNotice("offline", null), historyNotice("offline", hasRows = false, atEnd = false))
        val stale = historyNotice("offline", hasRows = true, atEnd = false)
        assertTrue(stale.above!!.startsWith("offline"))
        assertNull(stale.below)
        assertEquals("Show more failed", HistoryNotice(null, "offline"), historyNotice("offline", hasRows = true, atEnd = true))
    }

    @Test fun `a refresh that fails is an error above, a failed Show more at the end`() {
        val page = page()
        coEvery { nwc.listTransactions(any(), any()) } returns listOf(mockk(relaxed = true) { every { id } returns "1" })
        page.loadHistory(reset = true)
        coEvery { nwc.listTransactions(any(), any()) } throws RuntimeException("offline")
        page.loadHistory(reset = true)
        assertTrue(page.historyError.value!!.contains("offline"))
        assertEquals(false, page.historyErrorAtEnd.value)
        page.loadHistory(reset = false)
        assertEquals(true, page.historyErrorAtEnd.value)
    }

    @Test fun `a link with a broken percent sign isn't a wallet link`() {
        val service = NWCService(config)
        assertNull(service.parseURI("https://x.example/?q=100%"))
        assertNull(service.parseURI(uri + "%"))
        assertEquals("wss://r.example", service.parseURI(uri.replace("wss://", "wss%3A%2F%2F"))?.relayURL)
    }
}
