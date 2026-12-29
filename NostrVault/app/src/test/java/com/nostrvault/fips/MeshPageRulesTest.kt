package com.nostrvault.fips

import com.nostrvault.fips.MeshPageRules.Verdict
import com.nostrvault.relay.DesktopVault
import com.nostrvault.relay.HavenConfig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** When a page may open a mesh site: twin of iOS `MeshPageRules`. */
class MeshPageRulesTest {
    private val npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private val other = "npub1sn0wdenkukak0d9dfczzeacvhkrgz92ak56egt7vdgzn8pv2wfqqhrjdv9"
    private val site = "http://$npub.fips/a"

    @Test fun aSiteMovesFreelyInItself() {
        for (touched in listOf(true, false)) {
            assertEquals(Verdict.Open, MeshPageRules.verdict("http://$npub.fips/b?x=1", site, touched, emptySet()))
        }
    }

    @Test fun anyOtherPageNeedsATouchAndThenTheReadersYes() {
        for (from in listOf("https://example.com/", "http://$other.fips/", "http://$npub.fips:8080/", null)) {
            assertEquals("$from", Verdict.Ask, MeshPageRules.verdict(site, from, touched = true, emptySet()))
            assertEquals("$from", Verdict.Drop, MeshPageRules.verdict(site, from, touched = false, emptySet()))
        }
    }

    @Test fun anotherPortOfYourOwnDeviceMustBeTyped() {
        val own = setOf(npub)
        val port = "http://$npub.fips:8080/"
        for (from in listOf("https://example.com/", site, null)) {
            assertEquals("$from", Verdict.MustType, MeshPageRules.verdict(port, from, touched = true, own))
            assertEquals("$from", Verdict.Drop, MeshPageRules.verdict(port, from, touched = false, own))
        }
        assertEquals("inside the site", Verdict.Open, MeshPageRules.verdict(port, port + "a", touched = false, own))
        assertEquals("its page on port 80", Verdict.Ask, MeshPageRules.verdict(site, null, touched = true, own))
        assertEquals("port 80, written out", Verdict.Ask, MeshPageRules.verdict("http://$npub.fips:80/", null, touched = true, own))
        assertEquals("not yours", Verdict.Ask, MeshPageRules.verdict("http://$other.fips:8080/", null, touched = true, own))
        assertEquals("another spelling", Verdict.MustType, MeshPageRules.verdict("https://${npub.uppercase()}.FIPS:8080/", null, touched = true, own))
        assertTrue(MeshPageRules.mustType(port).startsWith("npub1z2g42ut…8tgcyy.fips:8080/ is one of your own devices, on a port other than 80."))
    }

    @Test fun theAppOpensAnotherPortOfYourOwnDeviceOnlyOnceTyped() {
        val own = setOf(npub)
        val port = "http://$npub.fips:8080/a"
        assertFalse(MeshPageRules.opens(port, null, own))
        assertFalse("another port was typed", MeshPageRules.opens(port, "http://$npub.fips:9090/", own))
        assertFalse(MeshPageRules.opens(port, "http://$npub.fips/", own))
        assertTrue(MeshPageRules.opens(port, "http://$npub.fips:8080/", own))
        assertTrue(MeshPageRules.opens(site, null, own))
        assertTrue(MeshPageRules.opens("http://$other.fips:8080/", null, own))
    }

    @Test fun aTapInSavedSitesOpensOnlyThatExactAddress() {
        val own = setOf(npub)
        val saved = "http://$npub.fips:8080/panel?x=1"
        assertFalse("not without the tap", MeshPageRules.opens(saved, null, own))
        assertTrue(MeshPageRules.opens(saved, null, own, saved))
        for (near in listOf("http://$npub.fips:8080/", "http://$npub.fips:8080/panel", "http://$npub.fips:8080/panel?x=2", "http://$npub.fips:8080/panel?x=1#a",
            "http://$npub.fips:8081/panel?x=1")) assertFalse(near, MeshPageRules.opens(near, null, own, saved))
        for (from in listOf("https://example.com/", site, null)) {
            assertEquals("links keep their rules", Verdict.MustType, MeshPageRules.verdict(saved, from, touched = true, own))
            assertEquals(Verdict.Drop, MeshPageRules.verdict(saved, from, touched = false, own))
        }
    }

    @Test fun everyDeviceSetUpHereIsYourOwnWhoeverLinkedIt() {
        val config = HavenConfig(ownerNpub = "npub1me", fipsPeers = listOf(" a "), homeVaultNpub = "b",
            fipsMesh = FipsMeshSettings(devices = listOf(FipsDevice("c", linkedBy = "npub1them"))),
            desktopVaults = listOf(DesktopVault(id = "v", meshNpub = "d"), DesktopVault(id = "w", httpsURL = "https://x.example")))
        assertEquals(setOf("a", "b", "c", "d", "this"), MeshEnginePlan.everyOwnDevice(config, "this"))
        assertEquals(setOf("a", "b", "c", "d"), MeshEnginePlan.everyOwnDevice(config, null))
    }

    @Test fun theQuestionNamesTheSiteShort() {
        assertEquals("npub1z2g42ut…8tgcyy.fips", MeshPageRules.shown("http://$npub.fips/"))
        assertEquals("npub1z2g42ut…8tgcyy.fips:8080/a", MeshPageRules.shown("http://$npub.fips:8080/a"))
        assertTrue(MeshPageRules.shown("http://$npub.fips/" + "x".repeat(500)).length < 100)
        assertTrue(MeshPageRules.question(site).contains("this device's mesh key"))
    }
}
