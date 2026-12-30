package com.nostrvault.ui.navigation

import com.nostrvault.tutorials.TutorialID
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TutorialTabGateTest {
    // V-D8: Feed's first-run tip drew on the Vault tab.
    @Test fun `a tutorial's cards wait while another tab is up`() {
        assertFalse(tutorialShowsOn(TutorialID.FEEDS, Screen.Dashboard.route, Screen.Dashboard.route))
        assertFalse(tutorialShowsOn(TutorialID.VAULT, Screen.Feed.route, Screen.Feed.route))
        assertFalse(tutorialShowsOn(TutorialID.WOT, Screen.DMInbox.route, Screen.DMInbox.route))
    }

    @Test fun `on its own tab it shows`() {
        assertTrue(tutorialShowsOn(TutorialID.FEEDS, Screen.Feed.route, Screen.Feed.route))
        assertTrue(tutorialShowsOn(TutorialID.VAULT, Screen.Dashboard.route, Screen.Dashboard.route))
        assertTrue(tutorialShowsOn(TutorialID.WOT, Screen.WOT.route, Screen.WOT.route))
    }

    @Test fun `off the tabs it shows as before`() {
        assertTrue(tutorialShowsOn(TutorialID.WALLET_CONNECT, Screen.Wallet.route, Screen.Wallet.route))
        assertTrue(tutorialShowsOn(TutorialID.IMPORT_TOUR, null, null))
        assertTrue(tutorialShowsOn(null, Screen.Dashboard.route, Screen.Dashboard.route))
    }

    /** The wallet opens over a tab, which stays lit: from the Vault ("Next") or Settings. */
    @Test fun `the wallet's cards show on the wallet over any tab, and only there`() {
        for (tab in listOf(Screen.Dashboard.route, Screen.Feed.route, null)) {
            assertTrue("$tab", tutorialShowsOn(TutorialID.WALLET_CONNECT, tab, Screen.Wallet.route))
        }
        assertFalse(tutorialShowsOn(TutorialID.WALLET_CONNECT, Screen.Feed.route, Screen.Feed.route))
        assertFalse(tutorialShowsOn(TutorialID.WALLET_CONNECT, Screen.Feed.route, Screen.WalletNwc.route))
    }
}
