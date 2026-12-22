package com.nostrvault.ui.screens.settings

import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job

/**
 * Settings › Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md, Logen go 2026-12-11): the
 * words, and the pure parts of the page. Three lists answer three questions: where your posts go (10002 write), where
 * you read (10002 read) and where your messages arrive (10050). The draft ([RelayDraft.State]) holds all three until
 * Save; the health line reads the lists as last published or saved ([RelayDraft.State.start]) and the relays' status,
 * never fetched. Twin of web `screens/settings/relays-draft.js` (#3508) and Apple `RelaysSimpleView.swift`.
 */
object RelaysPageModel {

    /** The plan's words (§1.1, §3, §4), the same on every platform. */
    object Words {
        const val INTRO = "Relays are servers that carry your posts and messages. You can use any you like; Nostr Vault starts you with good ones."
        const val MISSING_POSTS = "Missing posts from someone?"
        const val FEED_LINK = "Feed settings can also look on public relays."
        const val ADD = "Add a relay"
        const val ADD_BUTTON = "Add"
        const val ADD_FOOTER = "It goes in this list. Save publishes it so other apps see it too."
        const val ADD_PRIVATE = "This address only works on your own network, so other people can't reach it. It's been added under Advanced › Used only on this device."
        const val NONE = "None yet."
        const val REMOVE = "Remove"
        const val UNDO = "Undo"
        const val VAULT = "Your Vault"
        const val VAULT_HERE = "On this phone"
        const val VAULT_FOOTER = "Keeps a copy of everything you post and receive. Only you can reach it, so it isn't in the lists above."
        const val RECOMMENDED = "Recommended"
        const val RECOMMENDED_FOOTER = "Picked for you: open to everyone, fast from here, or where people you follow post."
        const val STARTER_SUB = "Works for posts, reading and messages"
        fun followsSub(n: Int) = "$n ${if (n == 1) "person" else "people"} you follow post here"
        fun fastSub(ms: Int) = "Fast from here · $ms ms"
        const val ADVANCED = "Advanced"
        const val ADVANCED_SUB = "Relays used only on this device, blocked relays, starting over"
        /** #3939 step 5: the device's copy went over the published lists without them going out. */
        const val USE_PUBLISHED = "Use your published lists"
        const val USE_PUBLISHED_SUB = "This phone's lists differ from the ones your account published. Tap to use the published ones here."
        fun save(n: Int) = "Save ($n ${if (n == 1) "change" else "changes"})"
        const val PUBLISH_TITLE = "Publish your relays?"
        const val PUBLISH_BODY = "Other Nostr apps will use these lists too. Nothing else changes."
        const val PUBLISH = "Publish"
        const val DEVICE_TITLE = "Save on this device"
        const val DEVICE_BODY = "These only change this device. Nothing is published."
        const val KEEP_EDITING = "Keep editing"
        fun discardTitle(n: Int) = "Discard $n ${if (n == 1) "change" else "changes"}?"
        const val DISCARD_BODY = "Nothing has been saved or published."
        const val DISCARD = "Discard"
        // Each list's Save reported on its own, so one that went out is never called unchanged (Tron #3508 1).
        const val RELAY_LIST = "Relay list"
        const val DM_INBOX = "DM inbox"
        fun published(list: String) = "$list: published."
        fun notSaved(list: String, why: String) = "$list not saved: $why"
        const val HELD = "Saved on this device, not published: your relays didn't send your latest list, and publishing now could overwrite one set in another app."
        // Nothing found anywhere (Logen "fix fully" 2026-12-16): one confirm, then the first list goes out.
        const val NO_LIST_CONFIRM = "No relay list found anywhere. Publish this one?"
        const val NO_DM_LIST_CONFIRM = "No DM inbox list found anywhere. Publish this one?"
        const val NO_LISTS_CONFIRM = "No relay list or DM inbox list found anywhere. Publish these?"
        /** The one confirm's question for whichever lists were found nowhere (Logen 98fe1822). */
        fun noListConfirm(plan: RelayDraft.Plan) = when {
            plan.relayListConfirmable && plan.dmListConfirmable -> NO_LISTS_CONFIRM
            plan.dmListConfirmable -> NO_DM_LIST_CONFIRM
            else -> NO_LIST_CONFIRM
        }
        // The Save bar's rules, the web's words (list-edit.js relayProblem, RelayUrlList.jsx NEEDS_ONE).
        const val NO_POSTS = "No relay for your posts. Turn one on, or nobody can read what you post."
        const val NO_MENTIONS = "No relay for mentions. Replies and tags from other people won't reach you."
        const val NEEDS_ONE = "Keep at least one relay, or nobody knows where to send your messages."
    }

    enum class RelayList(val title: String, val nostr: String, val footer: String, val job: Job, val fix: Fix) {
        POSTS("Where your posts go", "Outbox", "People who follow you read your posts here.", Job.WRITE, Fix.POSTS),
        READ("Where you read", "Inbox", "Replies and mentions reach you here. Posts from people you follow come from their own relays.", Job.READ, Fix.ALL),
        MESSAGES("Where your messages arrive", "DM inbox", "Private messages to you are sent here. Two is safer than one.", Job.DMS, Fix.MESSAGES),
    }

    /** What the health fix adds to, and what its confirm says they'll carry. */
    enum class Fix(val carries: String) { POSTS("posts"), MESSAGES("messages"), ALL("posts and messages") }

    /** The relay page's switches (§2). */
    object Page {
        const val SPEED = "Speed from here"
        const val USE_FOR = "Use it for"
        const val POSTS = "My posts go here"
        const val READ = "I read here"
        const val MESSAGES = "My messages arrive here"
        const val USE_FOR_FOOTER = "Changes wait for Save on the Relays page."
        const val REMOVE = "Remove from all lists"
        const val BLOCK = "Block this relay"
        const val BLOCK_FOOTER = "Nostr Vault won't connect to it, even when someone you follow uses it."
        const val DEVICE_FOOTER = "Used only on this device. Never published."
    }

    /** The health line (§3). */
    object Health {
        const val FINE = "Everything's working"
        const val CHECKING = "Checking your relays…"
        const val OFFLINE = "You're offline. Your posts wait in your Vault and go out when you're back."
        const val NO_POSTS = "Your posts aren't going anywhere. Add a relay so people can read you."
        const val NO_INBOX = "Nobody can send you private messages yet."
        const val NONE_ANSWERING = "None of your relays are answering. Your posts and messages can't get through."
        const val UNCHECKED = "Your relays couldn't be checked just now, so this may not be your newest list. Check again before you change it."
        const val FIX = "Add recommended relays"
        const val CHECK_AGAIN = "Check again"
        fun confirmTitle(hosts: List<String>) = "Add ${listWords(hosts)}?"
        fun confirmBody(fix: Fix) = "They'll carry your ${fix.carries}. You can change this any time."
        fun confirmAlso(n: Int) = "Your other $n ${if (n == 1) "change is" else "changes are"} published too."
        const val CONFIRM = "Add and publish"
        const val CANCEL = "Cancel"
    }

    /** Advanced (§4). */
    object Advanced {
        const val TITLE = "Advanced"
        const val DEVICE = "Used only on this device"
        fun deviceFooter(lookupHost: String) =
            "Nostr Vault uses these to look people up, search and fill gaps. They're never published. Look-ups also ask $lookupHost."
        const val DEVICE_EMPTY = "None."
        const val LOOKUPS = "Look-ups"
        const val SEARCH = "Search"
        const val IMPORT = "Import"
        const val NO_SEARCH = "Search won't find people or posts until one is set."
        const val USE_DEFAULT = "Use default"
        const val BLOCKED = "Blocked relays"
        const val BLOCKED_FOOTER = "Nostr Vault never connects to these, even when someone you follow uses them. Other Nostr apps see this list too."
        const val BLOCKED_EMPTY = "No blocked relays."
        const val UNBLOCK = "Unblock"
        const val CERT = "Changed certificate"
        fun certBody(host: String) = "$host has a new security certificate. Trust it only if you reset or reinstalled that relay yourself."
        const val TRUST = "Trust new certificate"
        const val CERT_REMOVE = "Remove"
        const val START_OVER = "Start over with recommended relays"
        const val START_OVER_CONFIRM = "Replace all three lists with the recommended relays? Relays you added are turned off. Saving removes them from your list."
        const val START_OVER_BUTTON = "Start over"
    }

    private fun listWords(items: List<String>) =
        if (items.size < 2) items.joinToString("") else items.dropLast(1).joinToString(", ") + " and " + items.last()

    /** One row of a list: a relay doing that job, or one Save would take out of it (struck through, Undo). */
    data class Entry(val key: String, val url: String, val removed: Boolean)

    /**
     * [list]'s rows: Yours relays doing that job in the draft, in the draft's fixed order, then any that did it at the
     * last open or Save and no longer do (`removed`, Undo until Save). A row removed whole ([RelayDraft.remove]) counts
     * as removed from the lists it was in.
     */
    fun entries(state: RelayDraft.State, list: RelayList): List<Entry> {
        val job = list.job
        val startKeys = state.start[job].map(RelayMatrix::key).toSet()
        return state.layout.filter { it.section == RelayDraft.Section.YOURS }.mapNotNull { e ->
            val wholeRemoved = state.removed[e.key]
            when {
                wholeRemoved != null -> if (job in wholeRemoved) Entry(e.key, e.url, true) else null
                job in RelayDraft.jobs(state.draft, e.key) -> Entry(e.key, e.url, false)
                e.key in startKeys -> Entry(e.key, e.url, true)
                else -> null
            }
        }
    }

    /** Undo on a struck-through row: back in that list. */
    fun undo(state: RelayDraft.State, key: String, list: RelayList): RelayDraft.State =
        if (key in state.removed) RelayDraft.undo(state, key) else RelayDraft.set(state, key, list.job, true)

    /** The relay page's Remove from all lists: off in all three, Search and Import untouched. */
    fun removeFromAll(state: RelayDraft.State, key: String): RelayDraft.State =
        listOf(Job.WRITE, Job.READ, Job.DMS).fold(state) { acc, job -> RelayDraft.set(acc, key, job, false) }

    /** The lists as last published or saved, Yours rows only: what the health line reads. */
    fun saved(state: RelayDraft.State): RelayMatrix.Lists {
        val yours = state.yours
        fun mine(l: List<String>) = l.filter { RelayMatrix.key(it) in yours }
        return state.start.copy(read = mine(state.start.read), write = mine(state.start.write), dms = mine(state.start.dms))
    }

    /** Every relay in the saved lists, once each: the ones the health line asks about. */
    fun listed(state: RelayDraft.State): List<String> {
        val s = saved(state)
        return (s.write + s.read + s.dms).distinctBy(RelayMatrix::key)
    }

    data class HealthLine(val id: String, val dot: Dot, val text: String, val fix: Fix? = null, val check: Boolean = false)
    enum class Dot { OK, PROBING, SLOW, DOWN }

    /**
     * The health line (§3), worst first. [checking]: the published lists are still being looked up. [unchecked]: the
     * lookup didn't settle a list, so an empty one proves nothing and the line asks to check again rather than
     * calling the account broken (Tron #3508 2). [statuses]: each listed relay online (true), not answering (false) or
     * not known yet (null).
     */
    fun health(
        online: Boolean,
        checking: Boolean,
        unchecked: Boolean,
        saved: RelayMatrix.Lists?,
        statuses: List<Boolean?>,
    ): HealthLine = when {
        !online -> HealthLine("offline", Dot.PROBING, Health.OFFLINE)
        checking || saved == null -> HealthLine("checking", Dot.PROBING, Health.CHECKING)
        unchecked -> HealthLine("unchecked", Dot.SLOW, Health.UNCHECKED, check = true)
        saved.write.isEmpty() -> HealthLine("noPosts", Dot.DOWN, Health.NO_POSTS, fix = Fix.POSTS)
        saved.dms.isEmpty() -> HealthLine("noInbox", Dot.DOWN, Health.NO_INBOX, fix = Fix.MESSAGES)
        statuses.any { it == null } -> HealthLine("checking", Dot.PROBING, Health.CHECKING)
        statuses.isNotEmpty() && statuses.all { it == false } ->
            HealthLine("noneAnswering", Dot.DOWN, Health.NONE_ANSWERING, fix = Fix.ALL, check = true)
        else -> HealthLine("fine", Dot.OK, Health.FINE)
    }

    /** The lookup didn't settle one of the lists (relays silent). A list found nowhere is checked: Save asks once. */
    fun unchecked(state: RelayDraft.State): Boolean = state.published.let {
        !(it.relayListKnown || it.relayListNoneFound) || !(it.dmListKnown || it.dmListNoneFound)
    }

    /**
     * The health fix (§3, Logen Q1: publishes after one confirm): the recommended relays missing from the lists [fix]
     * names, added, never replacing anything. -> the next draft and the relays it added.
     */
    fun addRecommended(state: RelayDraft.State, fix: Fix): Pair<RelayDraft.State, List<String>> {
        // An account with no list has no reading relays either: posts alone would stop Save on "needs a relay for
        // mentions", so the posts fix adds reading too when the list started with none (iOS #3796). Reading turned
        // off by hand in this draft is left to Save to refuse (Tron 3508 3).
        val noReading = state.start.read.none { RelayMatrix.key(it) in state.yours } &&
            state.draft.read.none { RelayMatrix.key(it) in state.yours && RelayMatrix.key(it) !in state.removed }
        val jobs = when (fix) {
            Fix.POSTS -> if (noReading) setOf(Job.WRITE, Job.READ) else setOf(Job.WRITE)
            Fix.MESSAGES -> setOf(Job.DMS)
            Fix.ALL -> setOf(Job.WRITE, Job.READ, Job.DMS)
        }
        val added = mutableListOf<String>()
        val next = RelayMatrix.recommendedRelays.fold(state) { acc, url ->
            val key = RelayMatrix.key(url)
            val inYours = key in acc.yours && key !in acc.removed
            val missing = if (inYours) jobs - RelayDraft.jobs(acc.draft, key) else jobs
            if (missing.isEmpty()) acc else { added += url; RelayDraft.add(acc, url, missing) }
        }
        return next to added
    }

    /**
     * Why Save can't go (null when it can), the web's rules: a 10002 edit needs a relay for posts and one for
     * mentions, a 10050 edit needs one relay. Only a list that changed is judged.
     */
    fun saveProblem(state: RelayDraft.State): String? {
        val yours = state.yours
        fun mine(l: List<String>) = l.filter { RelayMatrix.key(it) in yours }.map(RelayMatrix::key).toSet()
        val relayEdited = mine(state.draft.write) != mine(state.start.write) || mine(state.draft.read) != mine(state.start.read)
        val dmEdited = mine(state.draft.dms) != mine(state.start.dms)
        return when {
            relayEdited && mine(state.draft.write).isEmpty() -> Words.NO_POSTS
            relayEdited && mine(state.draft.read).isEmpty() -> Words.NO_MENTIONS
            dmEdited && mine(state.draft.dms).isEmpty() -> Words.NEEDS_ONE
            else -> null
        }
    }

    /**
     * Why the fix can't publish what it would make: Save's rules (Tron #3508 3), and a list the lookup didn't settle,
     * which Save would keep on this device instead of publishing.
     */
    fun fixProblem(next: RelayDraft.State, plan: RelayDraft.Plan): String? = saveProblem(next)
        ?: Health.UNCHECKED.takeIf { (plan.relayListHeld && !plan.relayListConfirmable) || (plan.dmListHeld && !plan.dmListConfirmable) }

    /** What a device-only relay is used for, for its Advanced row: "Look-ups · Search". */
    fun deviceUses(jobs: Set<Job>): String = buildList {
        if (Job.READ in jobs || Job.WRITE in jobs || Job.DMS in jobs) add(Advanced.LOOKUPS)
        if (Job.SEARCH in jobs) add(Advanced.SEARCH)
        if (Job.IMPORT in jobs) add(Advanced.IMPORT)
    }.joinToString(" · ")

    /** Recommended starter relays not already in all three lists, and not blocked. */
    fun starters(state: RelayDraft.State, blocked: (String) -> Boolean): List<String> =
        RelayMatrix.recommendedRelays.filter { url ->
            val key = RelayMatrix.key(url)
            val everywhere = key in state.yours && key !in state.removed &&
                RelayDraft.jobs(state.draft, key).containsAll(listOf(Job.WRITE, Job.READ, Job.DMS))
            !everywhere && !blocked(url)
        }

    /** A typed address for one list: public ones join that list; one only this network reaches goes device-only. */
    sealed class Typed {
        data object Invalid : Typed()
        data class Public(val url: String) : Typed()
        data class DeviceOnly(val url: String) : Typed()
    }

    fun typed(text: String): Typed {
        val url = RelayMatrix.relayURL(text) ?: return Typed.Invalid
        return if (RelayDraft.listable(url)) Typed.Public(url) else Typed.DeviceOnly(url)
    }

    const val FOLLOWS_SHOWN = 3
    const val FAST_SHOWN = 2
}
