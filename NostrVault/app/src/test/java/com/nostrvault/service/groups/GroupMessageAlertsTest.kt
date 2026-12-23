package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.relay.PushPrefs
import com.nostrvault.service.InAppBanners
import com.nostrvault.service.LocalNotificationService
import com.nostrvault.ui.navigation.DeepLinkRouter
import com.nostrvault.ui.navigation.Screen
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Group chat messages ring like DMs, named for the group, and a tap opens it (Logen 283d8461). */
class GroupMessageAlertsTest {
    private val ref = GroupRef("wss://groups.example.com", "studygroup1")
    private fun msg(at: Long, mine: Boolean = false) = GroupMessage("id$at", "c".repeat(64), "hello", at, 9, mine)

    @Test fun alertsOnlyPastTheMarkForOthersAndNotTheOpenChat() {
        assertTrue(GroupMessageAlerts.shouldAlert(ref, msg(200), open = null, mark = 100))
        assertFalse("already read", GroupMessageAlerts.shouldAlert(ref, msg(100), open = null, mark = 100))
        assertFalse("your own", GroupMessageAlerts.shouldAlert(ref, msg(200, mine = true), open = null, mark = 100))
        assertFalse("its chat is on screen", GroupMessageAlerts.shouldAlert(ref, msg(200), open = ref, mark = 100))
        assertTrue("another chat open", GroupMessageAlerts.shouldAlert(ref, msg(200), open = GroupRef(ref.relayUrl, "x"), mark = 100))
        assertFalse("history not loaded yet", GroupMessageAlerts.shouldAlert(ref, msg(200), open = null, mark = null))
    }

    @Test fun groupRoundTripsThroughTheBannerAndTapOpensIt() {
        val author = GroupMessageAlerts.encode(ref)
        assertEquals(ref, GroupMessageAlerts.decode(author))
        assertNull(GroupMessageAlerts.decode("no-separator"))
        assertNull(GroupMessageAlerts.decode(null))
        val target = DeepLinkRouter.fromNotification(GroupMessageAlerts.TYPE, "e".repeat(64), author, "npub1me")
        assertEquals(Screen.GroupChat.createRoute(ref), target?.route)
        assertEquals("npub1me", target?.accountNpub)
        assertEquals(Screen.DMInbox.route, target?.overTab)
    }

    @Test fun gatedByTheDmSwitchAndShownAsAPillWithPushOff() {
        val on = PushPrefs()
        val dmsOff = PushPrefs(dms = false)
        assertTrue(LocalNotificationService.wants(on, GroupMessageAlerts.TYPE, false))
        assertFalse(LocalNotificationService.wants(dmsOff, GroupMessageAlerts.TYPE, false))
        assertTrue(LocalNotificationService.mayShow(GroupMessageAlerts.TYPE, pushOn = false, prefs = on, appInForeground = true))
        assertFalse(LocalNotificationService.mayShow(GroupMessageAlerts.TYPE, pushOn = false, prefs = on, appInForeground = false))
    }

    @Test fun textNamesTheSenderInAppAndHidesTheMessageInTheTrayUnlessAsked() {
        assertEquals("Ann: hello", GroupMessageAlerts.pillText("Ann", "hello"))
        assertEquals("hello", GroupMessageAlerts.trayText("hello", showsText = true))
        assertEquals("New message", GroupMessageAlerts.trayText("Ann: hello", showsText = false))
    }

    @Test fun filedPillKeepsTheGroupNameNeverDm() {
        assertEquals("Study", InAppBanners.filedTitle(GroupMessageAlerts.TYPE, "Study"))
        assertEquals("New message", InAppBanners.filedText(GroupMessageAlerts.TYPE, "Ann: hello"))
    }

    @Test fun foldedPillNamesTheSenderButNotTheWords() {
        val m = GroupMessage("f1", "d".repeat(64), "secret words https://x.example/a.jpg", 5, 9, false)
        val pill = GroupMessageAlerts.foldedPillText("Stranger", m)
        assertEquals("Stranger: Photo and message from outside your web", pill)
        assertFalse(pill.contains("secret"))
    }

    @Test fun aLinkIsNamedInThePill() {
        val note = com.nostrvault.relay.HavenBridge.hexToNote1("ab".repeat(32))!!
        assertEquals("Ann: Post", GroupMessageAlerts.pillText("Ann", "nostr:$note"))
        assertEquals("Ann: Photo", GroupMessageAlerts.pillText("Ann", "https://x.example/a.jpg"))
    }
}
