package com.nostrvault.data.podcast

import android.content.Context
import android.content.SharedPreferences
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.podcast.PodcastPublisher
import com.nostrvault.ui.screens.podcasts.publish.PodcastPublishViewModel
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * Editing a podcast show changes only what the person changed. Through the app's own view model, publisher and draft
 * store, the way the editor page calls them; the relays, the two signers and the preferences file are stand-ins.
 */
class PodcastShowEditTest {
    private val owner = "1".repeat(64)
    private val showKey = "4".repeat(64)
    private val cohost = "5".repeat(64)
    private val tags = listOf(
        listOf("title", "Sand In The Streets"), listOf("image", "https://img/a.jpg", "3000x3000"), listOf("description", "Street music."),
        listOf("website", "https://site.example"), listOf("website", "https://second.example"),
        listOf("p", owner, "host"), listOf("p", cohost, "cohost"),
        listOf("i", "podcast:guid:show-guid"), listOf("k", "podcast:guid"),
        listOf("t", "music"), listOf("t", "culture"), listOf("language", "en"),
        listOf("value", "lightning", "keysend", "0.5"), listOf("explicit"), listOf("alt", "Podcast: Sand In The Streets"),
    )
    private val profile = """{"name":"Sand In The Streets","display_name":"Sand In The Streets","about":"Street music.",""" +
        """"picture":"https://img/a.jpg","website":"https://site.example","lud16":"show@pay.example","banner":"https://img/b.jpg"}"""

    private val nostr = mockk<NostrService>(relaxed = true)
    private val signer = mockk<ShowSigner>(relaxed = true)
    private val config = mockk<ConfigStore>(relaxed = true)
    private val loader = mockk<PodcastNostrShowLoader>(relaxed = true)
    private val context = mockk<Context>(relaxed = true)

    /** What the relays hold, by kind and author. */
    private val out = HashMap<Pair<Int, String>, NostrEvent>()
    /** Copies only this relay holds, by relay and kind; the others send [out]. */
    private val copies = HashMap<Pair<String, Int>, NostrEvent>()
    /** The write relays of the show's (or the owner's) own relay list. */
    private var own = mapOf(showKey to listOf("wss://a.example", "wss://b.example"), owner to listOf("wss://o.example"))
    private var down: (String, Int) -> Boolean = { _, _ -> false }
    private var landed = true
    private val signed = mutableListOf<NostrEvent>()
    private val clock = System.currentTimeMillis() / 1000

    @Before fun setUp() {
        val files = HashMap<String, SharedPreferences>()
        every { context.applicationContext } returns context
        every { context.getSharedPreferences(any(), any()) } answers { files.getOrPut(firstArg()) { prefs() } }
        every { config.config } returns MutableStateFlow(HavenConfig())
        every { nostr.outboxRelays } returns MutableStateFlow(emptyMap())
        every { nostr.lockPostingAccount() } returns com.nostrvault.data.model.PostingAccount.Lock("npub1me", owner)
        every { signer.activeOwner } returns owner
        every { loader.show(any()) } returns null
        coEvery { nostr.lookupNewestReplaceable(any(), any(), any(), any(), any()) } answers {
            val kind = firstArg<Int>()
            val asked = thirdArg<List<String>>()
            val up = asked.filterNot { down(it, kind) }
            val newest = up.mapNotNull { copies[it to kind] ?: out[kind to secondArg()] }.maxByOrNull { it.createdAt }
            NostrService.ReplaceableLookup(newest, asked.size, up.size, up.toSet())
        }
        coEvery { nostr.ownListRelays(any()) } answers { own[firstArg()].orEmpty() }
        coEvery { nostr.publishAwaitingOk(any(), any(), any()) } answers { landed to "" }
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            event(firstArg(), thirdArg(), secondArg(), owner, maxOf(clock, arg(7))).also { signed += it }
        }
        every { signer.sign(any(), any(), any(), any(), any(), any()) } answers {
            event(firstArg(), thirdArg(), secondArg(), showKey, maxOf(clock, arg(5))).also { signed += it }
        }
        out[10064 to owner] = event(10064, listOf(listOf("p", showKey), listOf("p", cohost)), "", owner)
    }

    private var made = 0
    private fun event(kind: Int, tags: List<List<String>>, content: String, by: String, at: Long = 1_000) =
        NostrEvent("${made++}".padStart(64, 'e'), by, at, kind, tags, content, "s")

    private fun prefs(): SharedPreferences {
        val held = HashMap<String, Any?>()
        val editor = mockk<SharedPreferences.Editor>()
        every { editor.putString(any(), any()) } answers { held[firstArg()] = secondArg<String>(); editor }
        every { editor.putBoolean(any(), any()) } answers { held[firstArg()] = secondArg<Boolean>(); editor }
        every { editor.remove(any()) } answers { held.remove(firstArg<String>()); editor }
        every { editor.apply() } answers { }
        return mockk {
            every { edit() } returns editor
            every { getString(any(), any()) } answers { held[firstArg()] as String? ?: secondArg() }
            every { getBoolean(any(), any()) } answers { held[firstArg()] as Boolean? ?: secondArg() }
        }
    }

    private fun publish(at: Long = 1_000, tags: List<List<String>> = this.tags, content: String = "", by: String = showKey) {
        out[10154 to by] = event(10154, tags, content, by, at)
    }

    private fun withTheRest() {
        out[0 to showKey] = event(0, listOf(listOf("i", "proof")), profile, showKey)
        out[10002 to showKey] = event(10002, listOf(listOf("r", "wss://picked.example")), "", showKey)
        out[10063 to showKey] = event(10063, listOf(listOf("server", "https://picked.example")), "", showKey)
    }

    private val publisher by lazy { PodcastPublisher(context, nostr, config, signer) }
    private fun model() = PodcastPublishViewModel(context, signer, mockk(relaxed = true), publisher, loader, mockk(relaxed = true), mockk(relaxed = true), nostr, config)

    /** The editor page: open, change the form, save, publish. Null when the show didn't open. */
    private fun edit(key: String = showKey, change: (ShowFields) -> ShowFields): Throwable? = runBlocking {
        val model = model()
        val opened = model.openShow(key) ?: return@runBlocking IllegalStateException("didn't open")
        val f = change(opened.form)
        val show = PodcastEventBuilder.Show(
            f.title.trim(), f.about, f.cover.ifEmpty { null }, listOf(f.website).filter { it.isNotEmpty() }, owner,
            guid = ShowPublishFlow.guid(null), categories = listOf(f.category).filter { it.isNotEmpty() },
        )
        model.drafts.save(show, key, owner, opened.was)
        runCatching { publisher.publishShow(show, key, listOf("https://mine.example"), edit = opened.copy(form = PodcastShowEdit.fields(show))) }
            .onSuccess { model.drafts.clear(key, owner) }.exceptionOrNull()
    }

    private fun sent(kind: Int) = signed.single { it.kind == kind }
    private fun changed(from: List<List<String>>, to: List<List<String>>) = (from - to.toSet()) to (to - from.toSet())

    // ── Only what changed ──

    @Test fun aNewDescriptionChangesNothingElse() {
        publish(); withTheRest()
        assertNull(edit { it.copy(about = "Street music, live.") })
        val e = sent(10154)
        assertEquals(tags.map { if (it[0] == "description") listOf("description", "Street music, live.") else it }, e.tags)
        assertEquals("the lists that are out stay", listOf(10154, 0), signed.map { it.kind })
        val p = Json.parseToJsonElement(sent(0).content).jsonObject
        val before = Json.parseToJsonElement(profile).jsonObject
        assertEquals("Street music, live.", p["about"]!!.jsonPrimitive.content)
        assertEquals(before - "about", p - "about")
        assertEquals(listOf(listOf("i", "proof")), sent(0).tags)
    }

    @Test fun everyFieldChangesItsOwnTagOnly() {
        publish(); withTheRest()
        assertNull(edit { ShowFields("New Name", "New about", "https://img/c.jpg", "https://new.example", "Comedy") })
        val (gone, new) = changed(tags, sent(10154).tags)
        assertEquals(listOf("title", "image", "description", "website", "t", "alt"), gone.map { it[0] })
        assertEquals(
            listOf(
                listOf("title", "New Name"), listOf("image", "https://img/c.jpg", "3000x3000"), listOf("description", "New about"),
                listOf("website", "https://new.example"), listOf("t", "comedy"), listOf("alt", "Podcast: New Name"),
            ), new,
        )
        assertEquals("in place", tags.map { it[0] }, sent(10154).tags.map { it[0] })
        val p = Json.parseToJsonElement(sent(0).content).jsonObject.mapValues { it.value.jsonPrimitive.content }
        assertEquals("New Name", p["display_name"])
        assertEquals("show@pay.example", p["lud16"])
        assertEquals("https://img/b.jpg", p["banner"])
    }

    @Test fun savingWithNoChangeKeepsTheShowAsItIs() {
        publish(content = "Long notes"); withTheRest()
        assertNull(edit { it })
        assertEquals(tags, sent(10154).tags)
        assertEquals("Long notes", sent(10154).content)
        assertEquals("no profile, relay or server list", listOf(10154), signed.map { it.kind })
    }

    @Test fun clearingAFieldTakesOnlyTheShownOne() {
        publish(); withTheRest()
        assertNull(edit { it.copy(cover = "", website = "", category = "") })
        val (gone, new) = changed(tags, sent(10154).tags)
        assertEquals(listOf(listOf("image", "https://img/a.jpg", "3000x3000"), listOf("website", "https://site.example"), listOf("t", "music")), gone)
        assertEquals(emptyList<List<String>>(), new)
        val p = Json.parseToJsonElement(sent(0).content).jsonObject
        assertFalse("picture" in p || "website" in p)
        assertTrue("lud16" in p)
    }

    @Test fun aShowFromAnotherAppKeepsItsOwnShape() {
        val theirs = listOf(listOf("name", "Bee Talk"), listOf("image", "http://img/plain.jpg"), listOf("x-app", "1", "2"))
        publish(tags = theirs, content = "About bees")
        assertNull(edit { it.copy(title = "Bee Talks", about = "All about bees") })
        assertEquals(listOf(listOf("name", "Bee Talks")) + theirs.drop(1), sent(10154).tags)
        assertEquals("All about bees", sent(10154).content)
    }

    @Test fun anAsMeShowKeepsItsDetailsAndTheOwnersProfileIsNeverTouched() {
        publish(by = owner)
        assertNull(edit(owner) { it.copy(about = "x") })
        assertEquals(tags.filter { it[0] != "description" }, sent(10154).tags.filter { it[0] != "description" })
        assertTrue(signed.none { it.kind in listOf(0, 10002, 10063) })
    }

    @Test fun theOwnersListIsLeftAloneUnlessTheShowIsMissing() {
        publish(); withTheRest()
        assertNull(edit { it.copy(about = "x") })
        assertTrue(signed.none { it.kind in listOf(10064, 10164) })
        out[10064 to owner] = event(10064, listOf(listOf("p", cohost)), "", owner)
        assertNull(edit { it.copy(about = "y") })
        assertEquals(setOf(cohost, showKey), sent(10064).tags.map { it[1] }.toSet())
    }

    @Test fun whatTheShowNeverHadIsStillMade() {
        publish(); own = emptyMap()
        assertNull(edit { it.copy(about = "x") })
        assertEquals(setOf(10154, 0, 10002, 10063), signed.map { it.kind }.toSet())
    }

    @Test fun aRelayThatDidNotAnswerMayHoldTheRest() {
        publish(); own = mapOf(showKey to listOf("wss://a.example", "wss://b.example", "wss://c.example"))
        down = { relay, _ -> relay == "wss://c.example" }
        assertNull(edit { it.copy(about = "x") })
        assertEquals(listOf(10154), signed.map { it.kind })
    }

    @Test fun aRelayListThatWasFoundIsNeverRewritten() {
        publish(); withTheRest(); out.remove(10002 to showKey)
        assertNull(edit { it.copy(about = "x") })
        assertTrue(signed.none { it.kind == 10002 })
    }

    // ── The newest copy ──

    @Test fun anEditGoesOnTopOfWhatAnotherDevicePublishedMeanwhile() = runBlocking {
        publish(); withTheRest()
        val opened = model().openShow(showKey)!!
        val ahead = clock + 60
        publish(at = ahead, tags = tags.map { if (it[0] == "title") listOf("title", "Renamed") else it } + listOf(listOf("p", "6".repeat(64), "cohost")))
        val show = PodcastEventBuilder.Show("Sand In The Streets", "Mine", "https://img/a.jpg", listOf("https://site.example"), owner, guid = "g", categories = listOf("music"))
        publisher.publishShow(show, showKey, emptyList(), edit = opened)
        val e = sent(10154)
        assertTrue(listOf("title", "Renamed") in e.tags && listOf("p", "6".repeat(64), "cohost") in e.tags)
        assertTrue(listOf("description", "Mine") in e.tags)
        assertEquals("relays take the later one", ahead + 1, e.createdAt)
    }

    @Test fun aSecondTryDoesNotTakeAnotherWebsite() {
        publish(); withTheRest(); landed = false
        assertTrue(edit { it.copy(website = "", category = "") } is PodcastPublisher.PublishError.NotOnRelays)
        val first = sent(10154)
        out[10154 to showKey] = first // it did arrive; only the answer was lost
        landed = true; signed.clear()
        val opened = PodcastShowEdit.Opened(ShowFields("Sand In The Streets", "Street music.", "https://img/a.jpg", "https://site.example", "music"), ShowFields(), null)
        val show = PodcastEventBuilder.Show("Sand In The Streets", "Street music.", "https://img/a.jpg", owner = owner, guid = "g")
        runBlocking { publisher.publishShow(show, showKey, emptyList(), edit = opened) }
        assertEquals(first.tags, sent(10154).tags)
    }

    /** Changed on another device at 5,000; the relays that have that copy don't answer, one with the copy from 1,000 does. */
    private fun anOlderCopyAnswers(kind: Int) {
        copies["wss://a.example" to kind] = out[kind to showKey]!!.copy(createdAt = 5_000)
        down = { relay, k -> k == kind && relay == "wss://a.example" }
    }

    @Test fun anOldCopyIsNeitherOpenedNorBuiltOn() = runBlocking {
        publish(); withTheRest()
        val opened = model().openShow(showKey)!!
        anOlderCopyAnswers(10154)
        assertNull(model().openShow(showKey))
        val show = PodcastEventBuilder.Show("Mine", owner = owner, guid = "g")
        val e = runCatching { publisher.publishShow(show, showKey, emptyList(), edit = opened) }.exceptionOrNull()
        assertTrue("$e", e is PodcastPublisher.PublishError.ShowUnread)
        assertEquals(emptyList<NostrEvent>(), signed)
    }

    @Test fun anOldProfileIsNotBuiltOnEither() {
        publish(); withTheRest(); anOlderCopyAnswers(0)
        assertTrue(edit { it.copy(about = "Mine") } is PodcastPublisher.PublishError.ShowUnread)
        assertEquals("not half of it", emptyList<NostrEvent>(), signed)
        assertNull("a change the profile doesn't show needs no profile", edit { it.copy(about = "Street music.", category = "talk") })
        assertEquals(listOf(10154), signed.map { it.kind })
    }

    @Test fun aShowWithOneRelayCanBeEditedOnceAnIndexerAnswersToo() {
        publish(); withTheRest(); own = mapOf(showKey to listOf("wss://a.example"))
        down = { relay, kind -> kind != 10064 && kind != 10164 && relay !in listOf("wss://a.example", "wss://purplepag.es") }
        assertNull(edit { it.copy(about = "x") })
        assertEquals("x", PodcastShowEdit.fields(PodcastPublisher.discovered(sent(10154))).about)
        down = { relay, kind -> kind != 10064 && kind != 10164 && relay != "wss://a.example" }
        assertNotNull("a single answer", edit { it.copy(about = "y") })
        down = { relay, kind -> kind != 10064 && kind != 10164 && relay == "wss://a.example" }
        assertNotNull("everyone but its own", edit { it.copy(about = "y") })
    }

    @Test fun anAsMeShowCountsTheOwnersRelays() {
        publish(by = owner)
        down = { relay, _ -> relay in own[showKey]!! }
        assertNull(edit(owner) { it.copy(about = "x") })
        down = { relay, _ -> relay == "wss://o.example" }
        assertNotNull(edit(owner) { it.copy(about = "y") })
    }

    @Test fun aRelayListOnlyTheShowsRelaysHaveStillCounts() {
        publish(); withTheRest(); own = emptyMap()
        down = { relay, kind -> kind == 10154 && relay == "wss://picked.example" }
        assertNotNull("its own relay is silent", edit { it.copy(about = "x") })
        down = { _, _ -> false }
        assertNull(edit { it.copy(about = "x") })
    }

    // ── The owner's list of shows ──

    private val another = "7".repeat(64)
    private fun publishNew(key: String): Throwable? = runBlocking {
        val show = PodcastEventBuilder.Show("Fresh", owner = owner, guid = "g")
        runCatching { publisher.publishShow(show, key, emptyList(), isNew = true) }.exceptionOrNull()
    }
    private fun remove(key: String): Throwable? = runBlocking { runCatching { publisher.removeShow(key, owner) }.exceptionOrNull() }
    private fun listed(kind: Int) = sent(kind).tags.map { it[1] }.toSet()

    /** The owner has three relays; two hold a newer list with one more show, the third the old one. */
    private fun aNewerListOnMostRelays() {
        own = mapOf(owner to listOf("wss://o1.example", "wss://o2.example", "wss://o3.example"), showKey to listOf("wss://a.example"))
        for (r in own[owner]!!.take(2)) {
            copies[r to 10064] = event(10064, listOf(listOf("p", showKey), listOf("p", cohost), listOf("p", another)), "", owner, clock + 60)
        }
    }

    @Test fun anOldListIsNeverAddedToOrTakenFrom() {
        aNewerListOnMostRelays()
        val fresh = "8".repeat(64)
        down = { relay, kind -> kind in listOf(10064, 10164) && relay in own[owner]!!.take(2) }
        assertTrue(publishNew(fresh) is PodcastPublisher.PublishError.ListUnread)
        assertTrue(remove(cohost) is PodcastPublisher.PublishError.ListUnread)
        assertEquals("nothing at all went out", emptyList<NostrEvent>(), signed)
        down = { relay, kind -> kind in listOf(10064, 10164) && relay == "wss://o1.example" }
        assertNull(publishNew(fresh))
        for (kind in listOf(10064, 10164)) {
            assertEquals(setOf(showKey, cohost, another, fresh), listed(kind))
            assertEquals("relays take the later one", clock + 61, sent(kind).createdAt)
        }
        signed.clear()
        assertNull(remove(cohost))
        assertEquals(setOf(showKey, another), listed(10064))
    }

    @Test fun noListTakesEveryOneOfTheOwnersRelays() {
        out.remove(10064 to owner)
        own = mapOf(owner to listOf("wss://o1.example", "wss://o2.example", "wss://o3.example"))
        for (silent in listOf(10064, 10164)) {
            down = { relay, kind -> kind == silent && relay == "wss://o3.example" }
            assertTrue(publishNew(another) is PodcastPublisher.PublishError.ListUnread)
            assertTrue(remove(another) is PodcastPublisher.PublishError.ListUnread)
        }
        assertEquals(emptyList<NostrEvent>(), signed)
        down = { _, _ -> false }
        assertNull(publishNew(another))
        assertEquals(setOf(another), listed(10064))
    }

    @Test fun aFirstShowOnANewAccountWorks() {
        out.clear(); own = emptyMap()
        assertEquals(ShowPublishFlow.AsMeSlot.FREE, runBlocking { publisher.asMeSlot(owner) })
        assertNull(publishNew(owner))
        assertEquals(setOf(owner), listed(10064))
        assertEquals(setOf(10154, 10064, 10164), signed.map { it.kind }.toSet())
    }

    @Test fun anEditOfAListedShowDoesNotWaitForTheList() {
        publish(); withTheRest(); aNewerListOnMostRelays()
        down = { relay, kind -> kind in listOf(10064, 10164) && relay in own[owner]!!.take(2) }
        assertNull(edit { it.copy(about = "x") })
        assertTrue(signed.none { it.kind in listOf(10064, 10164) })
        out[10064 to owner] = event(10064, listOf(listOf("p", cohost)), "", owner)
        signed.clear()
        assertTrue("not listed as far as this phone can tell", edit { it.copy(about = "y") } is PodcastPublisher.PublishError.ListUnread)
        assertEquals(emptyList<NostrEvent>(), signed)
    }

    // ── Is the account already a show? ──

    @Test fun oneRelaySayingNoIsNotAFreeAccount() {
        own = mapOf(owner to listOf("wss://o1.example", "wss://o2.example", "wss://o3.example"))
        copies["wss://o1.example" to 10154] = event(10154, tags, "", owner)
        down = { relay, kind -> kind == 10154 && relay == "wss://o1.example" }
        assertEquals(ShowPublishFlow.AsMeSlot.UNKNOWN, runBlocking { publisher.asMeSlot(owner) })
        assertTrue(publishNew(owner) is PodcastPublisher.PublishError.ShowUnread)
        down = { relay, kind -> kind == 10154 && relay != "wss://o1.example" }
        assertEquals("one that has it is enough", ShowPublishFlow.AsMeSlot.TAKEN, runBlocking { publisher.asMeSlot(owner) })
        assertTrue(publishNew(owner) is PodcastPublisher.PublishError.AsMeTaken)
        assertEquals(emptyList<NostrEvent>(), signed)
    }

    // ── Can't be read ──

    @Test fun nothingIsSignedWhenTheShowCannotBeRead() {
        publish(); withTheRest()
        val opened = runBlocking { model().openShow(showKey)!! }
        down = { _, _ -> true }
        assertNull("doesn't open", runBlocking { model().openShow(showKey) })
        val show = PodcastEventBuilder.Show("x", owner = owner, guid = "g")
        assertNotNull(runBlocking { runCatching { publisher.publishShow(show, showKey, emptyList(), edit = opened) }.exceptionOrNull() })
        down = { _, _ -> false }; out.remove(10154 to showKey)
        val e = runBlocking { runCatching { publisher.publishShow(show, showKey, emptyList(), edit = opened.copy(event = null)) }.exceptionOrNull() }
        assertTrue("$e", e is PodcastPublisher.PublishError.ShowUnread)
        assertEquals(emptyList<NostrEvent>(), signed)
    }

    @Test fun aShowThisPhoneKnowsButNoRelaySentDoesNotOpen() = runBlocking {
        every { loader.show(showKey) } returns DiscoveredNostrShow(showKey, title = "Sand In The Streets")
        assertNull(model().openShow(showKey))
        every { loader.show(showKey) } returns null
        assertNotNull("every relay says there is none", model().openShow(showKey))
        down = { relay, _ -> relay == "wss://a.example" }
        assertNull("one didn't answer", model().openShow(showKey))
    }

    // ── Drafts ──

    @Test fun anUnfinishedEditComesBackOnTopOfTheShow() {
        publish(); withTheRest(); landed = false
        edit { it.copy(about = "Kept", website = "") }
        publish(at = 2_000, tags = tags.map { if (it[0] == "title") listOf("title", "Renamed") else it })
        val again = runBlocking { model().openShow(showKey)!! }
        assertEquals(ShowFields("Renamed", "Kept", "https://img/a.jpg", "", "music"), again.form)
        assertEquals("Renamed", again.was.title)
    }

    @Test fun anOlderAppsDraftDoesNotBlankWhatItCouldNotRead() {
        publish(); withTheRest()
        val old = PodcastEventBuilder.Show("Sand In The Streets", "Changed", "https://img/a.jpg", listOf("https://site.example"), owner, guid = "show-guid")
        context.getSharedPreferences("nv_show_drafts", 0).edit()
            .putString(ShowKeyRules.storeAccount(owner, showKey), Json.encodeToString(PodcastEventBuilder.Show.serializer(), old)).apply()
        val opened = runBlocking { model().openShow(showKey)!! }
        assertEquals("music", opened.form.category)
        assertEquals("Changed", opened.form.about)
    }

    @Test fun aNewShowLeftAtTheCopyStepIsFinishedInFull() {
        own = emptyMap()
        // One of the relays shows go to is down.
        val sentTo = ShowPublishFlow.showRelayListRelays(HavenConfig().blastrRelays)
        assertTrue("$sentTo", sentTo.size > 2)
        down = { relay, kind -> kind == 10154 && relay == sentTo.first() }
        val show = PodcastEventBuilder.Show("Fresh", "New", null, listOf("https://site.example"), owner, guid = "fresh-guid", categories = listOf("Music"))
        model().drafts.save(show, showKey, owner, ShowFields())
        assertEquals("the draft's own details", "fresh-guid", model().drafts.draft(showKey, owner)!!.guid)
        assertNull(edit { it.copy(about = "Newer") })
        assertEquals(setOf(10154, 0, 10002, 10063, 10064, 10164), signed.map { it.kind }.toSet())
        assertEquals("Newer", PodcastShowEdit.fields(PodcastPublisher.discovered(sent(10154))).about)
        assertTrue(listOf("p", owner, "host") in sent(10154).tags)
    }

    @Test fun theEditorPageOpensAndSavesThisWay() {
        val page = File("src/main/java/com/nostrvault/ui/screens/podcasts/publish/PodcastShowEditorPage.kt").readText()
        assertTrue("model.openShow(editing)" in page)
        assertTrue("isNew = editing == null, edit = edit)" in page)
        assertTrue("model.drafts.save(d, key, owner, from = was)" in page)
    }
}
