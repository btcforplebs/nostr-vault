package com.nostrvault.ui.navigation

import com.nostrvault.tutorials.TutorialID
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TutorialTabGateTest {
    // V-D8: Feed's first-run tip drew on the Vault tab.
    @Test fun `a tutorial's cards wait while another tab is up`() {
        assertFalse(tutorialShowsOn(TutorialID.FEEDS, Screen.Dashboard.route))
        assertFalse(tutorialShowsOn(TutorialID.VAULT, Screen.Feed.route))
        assertFalse(tutorialShowsOn(TutorialID.WOT, Screen.DMInbox.route))
    }

    @Test fun `on its own tab it shows`() {
        assertTrue(tutorialShowsOn(TutorialID.FEEDS, Screen.Feed.route))
        assertTrue(tutorialShowsOn(TutorialID.VAULT, Screen.Dashboard.route))
        assertTrue(tutorialShowsOn(TutorialID.WOT, Screen.WOT.route))
    }

    @Test fun `off the tabs it shows as before`() {
        assertTrue(tutorialShowsOn(TutorialID.WALLET_CONNECT, Screen.Wallet.route))
        assertTrue(tutorialShowsOn(TutorialID.IMPORT_TOUR, null))
        assertTrue(tutorialShowsOn(null, Screen.Dashboard.route))
    }
}
