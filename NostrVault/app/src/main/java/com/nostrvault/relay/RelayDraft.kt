package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.relay.RelayMatrix.Lists

/**
 * Settings > Relays as an unsaved draft (Logen 2026-10-31, option A).
 *
 * Nothing is written or published until Save. Rows come in two sections:
 * "Yours", the relays on the owner's published relay list (kind 10002) and
 * DM inbox (kind 10050) plus any added here, and "App defaults", everything
 * else the app put in the lists. Save publishes only the Yours rows; App
 * defaults stay on this device. Search and Import are never published.
 *
 * The row order is fixed when the screen opens: tapping dots, removing and
 * saving never move a row. Only an explicit add puts a row at the end of Yours.
 */
object RelayDraft {

    enum class Section { YOURS, DEFAULTS }

    data class Entry(val key: String, val url: String, val section: Section)

    /**
     * The owner's published lists. [relayListKnown] / [dmListKnown] are false
     * when the relays didn't settle whether one exists: publishing then could
     * replace a list set in another app, so Save keeps the change on this device.
     */
    data class Published(
        val read: List<String> = emptyList(),
        val write: List<String> = emptyList(),
        val dms: List<String> = emptyList(),
        val relayListKnown: Boolean = false,
        val dmListKnown: Boolean = false,
        /**
         * Published kind 10002 tags this screen can't show or edit (ws://,
         * home network, .local, CGNAT, .ts.net). Save carries them through as
         * published, so editing one relay never drops another app's entries
         * (Tron, #1386; iOS `Published.kept`).
         */
        val kept: List<List<String>> = emptyList(),
        /**
         * created_at of the kind 10002 / 10050 the screen opened with (null
         * when unknown). Save refuses a copy older than this: an indexer's
         * stale copy would drop rows ([staleAtSave], Tron #1458).
         */
        val relayListAt: Long? = null,
        val dmListAt: Long? = null,
        /**
         * The desktop Vault entries of the kind 10002 / 10050, as published ([DesktopVaultsEditing.splitting]).
         * Not rows: only a Vault's own switch adds or removes them, so Save carries them through untouched
         * (Desktop Vaults P7, §2.4; iOS `Published.vaultRelays` / `vaultInboxes`).
         */
        val vaultRelays: List<List<String>> = emptyList(),
        val vaultInboxes: List<String> = emptyList(),
        /**
         * No kind 10002 anywhere: the lookup found none, an indexer answered, and this device holds no signed copy.
         * Still not [relayListKnown] when a settling indexer was too slow, so Save asks once before publishing a
         * first list ([Plan.relayListConfirmable], Logen "fix fully" 2026-12-16; iOS `relayListNoneFound`).
         */
        val relayListNoneFound: Boolean = false,
        /** [relayListNoneFound] for the kind 10050 DM inbox list (Logen 98fe1822, 2026-12-16). */
        val dmListNoneFound: Boolean = false,
    ) {
        /** The 10002 as published, for Save's rebase: the Vault entries first, as [plan] puts them. */
        val relayListBefore: List<List<String>> get() = vaultRelays + PublicRelayList.tags(emptyList(), read, write) + kept

        /** The 10050 as published, for Save's rebase. */
        val dmsBefore: List<String> get() = vaultInboxes + dms
    }

    /** Whether a relay can be a row of the published relay list: a wss:// address others can reach. */
    fun listable(url: String): Boolean = PublicRelayList.tags(listOf(url), emptyList(), emptyList()).isNotEmpty()

    /** The relays that index every account's lists; a "none" counts only when both answered. */
    val SETTLING_INDEXERS = listOf("wss://purplepag.es", "wss://user.kindpag.es")

    /**
     * Asked for lists. index.hzrd149.com keeps only its web of trust, so a new
     * account's list may never be there: it never settles a "none".
     */
    val INDEXERS = SETTLING_INDEXERS + "wss://index.hzrd149.com"

    /**
     * Where a Save also sends its list, besides the account's own relays: the [SETTLING_INDEXERS] lookups trust, or
     * they keep answering with the copy before it. Never one on Never connect ([blocked]).
     */
    fun indexTargets(blocked: List<String>): List<String> = SETTLING_INDEXERS.filterNot { RelayBlocklist.isBlocked(it, blocked) }

    /** A copy signed at [foundAt] is no older than this phone's last Save ([lastSaveAt], null: none): only then may it end a lookup. */
    fun hasLastSave(foundAt: Long?, lastSaveAt: Long?): Boolean = lastSaveAt == null || (foundAt != null && foundAt >= lastSaveAt)

    /** Also asked for the owner's own lists in Settings > Relays: a big relay many apps write to. Never settles a "none". */
    val LIST_LOOKUPS = listOf("wss://relay.primal.net")

    /** How long Settings > Relays waits for the lists: user.kindpag.es takes ~7.4 s to say "none" (2026-12-16). */
    const val LIST_LOOKUP_TIMEOUT_MS = 10_000L

    /** Once a copy is found, how long the lookup still waits for a newer one before silent indexers are given up on. */
    const val FOUND_GRACE_MS = 1_000L

    /**
     * Whether a lookup made the list known (Logen 98fe1822, 2026-12-16): a copy found on any relay, the newest
     * found winning, or none found with every [SETTLING_INDEXERS] answering. A copy dated ahead never is: a Save at now
     * would lose to it.
     */
    fun known(found: Boolean, answeredBy: Collection<String>, ahead: Boolean = false): Boolean =
        !ahead && (found || settled(false, answeredBy))

    /**
     * Whether Save's own lookup lets it sign: the list is [known], or the user confirmed a first list
     * ([Plan.relayListConfirmable] / [Plan.dmListConfirmable]) and still none is found while an indexer answered.
     */
    fun saveMaySign(found: Boolean, answeredBy: Collection<String>, ahead: Boolean, confirmedNoList: Boolean): Boolean =
        known(found, answeredBy, ahead) || confirmedNoList && noneFound(found, ahead, answeredBy, heldAt = null)

    /** Whether a lookup may end early: a copy found and every [SETTLING_INDEXERS] answered. */
    fun canEndEarly(found: Boolean, answeredBy: Collection<String>): Boolean = found && settled(true, answeredBy)

    /** [Published.relayListNoneFound] from one lookup: nothing found, nothing dated ahead, an indexer answered, no copy held. */
    fun noneFound(found: Boolean, ahead: Boolean, answeredBy: Collection<String>, heldAt: Long?): Boolean {
        val answered = answeredBy.map(RelayMatrix::key).toSet()
        return !found && !ahead && heldAt == null && SETTLING_INDEXERS.any { RelayMatrix.key(it) in answered }
    }

    /**
     * Whether a lookup settled the list: every one of the [SETTLING_INDEXERS]
     * answered, found or not. Any other relay answering proves little: most
     * of them are this device's own defaults, a list made in another app may
     * never have reached them (Tron, PR 1378), and one of them may hold an
     * older copy that re-signing would bring back (Tron, #1386). Requiring
     * every relay instead made a new account's empty list "unknown" whenever
     * one relay was rate-limiting. [found] is kept for the iOS twin's shape.
     */
    @Suppress("UNUSED_PARAMETER")
    fun settled(found: Boolean, answeredBy: Collection<String>, ahead: Boolean = false): Boolean {
        // A copy skipped for being dated ahead (MAX_SKEW) is not "no list": a Save at now would lose to it.
        if (ahead) return false
        val answered = answeredBy.map(RelayMatrix::key).toSet()
        return SETTLING_INDEXERS.all { RelayMatrix.key(it) in answered }
    }

    data class State(
        /** The lists when the screen opened, or at the last Save. */
        val start: Lists,
        val draft: Lists,
        val layout: List<Entry>,
        /** Removed rows (by key), with the jobs each had, for Undo. */
        val removed: Map<String, Set<Job>>,
        val published: Published,
        /** App defaults added by hand since the last Save: now Yours. */
        val moved: Set<String> = emptySet(),
    ) {
        val yours: Set<String> get() = layout.filter { it.section == Section.YOURS }.map { it.key }.toSet()
    }

    data class Row(val entry: Entry, val jobs: Set<Job>, val removed: Boolean) {
        fun has(job: Job) = job in jobs
    }

    /**
     * When a Save last kept an edit on this device only (config `relayListHeldAt` /
     * `dmRelaysHeldAt`). Not the `UpdatedAt` stamps: those are also set by the
     * pre-stamp migration, adoption and other publishers, and a device copy that
     * never joined the published relays must not win (Tron #2742).
     */
    data class DeviceStamps(val relayListAt: Long? = null, val dmsAt: Long? = null)

    fun stamps(cfg: HavenConfig) = DeviceStamps(cfg.relayListHeldAt, cfg.dmRelaysHeldAt)

    /**
     * Whether a published list's jobs go over this device's lists. Not when it
     * is neither known nor found (a "none" from a lookup that didn't settle
     * would strip relays, D2), nor when this device changed its own copy after
     * it was published (a Save kept here because the list was unknown; the
     * device is what is in use, and the next Save would undo it, D5).
     */
    internal fun overlays(known: Boolean, found: Boolean, publishedAt: Long?, deviceAt: Long?): Boolean {
        if (!known && !found) return false
        if (deviceAt != null && (publishedAt == null || deviceAt > publishedAt)) return false
        return true
    }

    /**
     * The draft for [lists] (this device's config). The published relays
     * join their jobs, so the screen shows the owner's real lists, unless
     * [overlays] says the device's copy wins. [pinned] (the vault's own relay
     * and inbox) has its own row and is left out.
     */
    fun start(
        lists: Lists,
        published: Published,
        pinned: List<String> = emptyList(),
        device: DeviceStamps = DeviceStamps(),
    ): State {
        val vaultEntries = published.vaultRelays.mapNotNull { it.getOrNull(1) } + published.vaultInboxes
        val pinnedKeys = (pinned + vaultEntries).filter { it.isNotBlank() }.map(RelayMatrix::key).toSet()
        val relayList = overlays(
            published.relayListKnown, (published.read + published.write).isNotEmpty(), published.relayListAt, device.relayListAt,
        )
        val dmList = overlays(published.dmListKnown, published.dms.isNotEmpty(), published.dmListAt, device.dmsAt)
        val read = if (relayList) published.read else emptyList()
        val write = if (relayList) published.write else emptyList()
        val dms = if (dmList) published.dms else emptyList()
        fun join(job: Job, urls: List<String>, into: Lists) = urls
            .filter { DMInbox.normalizedRelayURL(it).isNotEmpty() && RelayMatrix.key(it) !in pinnedKeys }
            .fold(into) { acc, url -> RelayMatrix.setting(job, true, url, acc) }
        val joined = join(Job.DMS, dms, join(Job.WRITE, write, join(Job.READ, read, lists)))
        // Sections still follow what he published, whichever copy the jobs come from.
        val theirs = (published.read + published.write + published.dms).map(RelayMatrix::key).toSet()
        // On his relays, Read, Write and DMs are what he published: a default
        // job the app also gave one of them would otherwise go out with his
        // list at the next Save.
        val publishedJobs = buildMap {
            if (relayList) { put(Job.READ, read); put(Job.WRITE, write) }
            if (dmList) put(Job.DMS, dms)
        }.mapValues { (_, urls) -> urls.map(RelayMatrix::key).toSet() }
        val draft = RelayMatrix.rows(joined, pinned).filter { it.id in theirs }.fold(joined) { acc, row ->
            publishedJobs.entries.fold(acc) { inner, (job, keys) -> RelayMatrix.setting(job, row.id in keys, row.url, inner) }
        }
        val rows = RelayMatrix.rows(draft, pinned)
        val layout = rows.filter { it.id in theirs }.map { Entry(it.id, it.url, Section.YOURS) } +
            rows.filter { it.id !in theirs }.map { Entry(it.id, it.url, Section.DEFAULTS) }
        return State(start = draft, draft = draft, layout = layout, removed = emptyMap(), published = published)
    }

    /**
     * [edits] made on the screen's opening lists, made again on [looked], the
     * lists the lookup found. Each is by key, so one whose relay the lookup
     * dropped changes nothing.
     */
    fun replay(looked: State, edits: List<(State) -> State>): State = edits.fold(looked) { acc, edit -> edit(acc) }

    /**
     * How many relays [state] lists, as the Relays page counts them: every row
     * not removed, plus each desktop Vault relay the published 10002 lists
     * (those are not rows, P7; one switched off is not counted, Tron nit 3 on
     * #2516). The Vault Dashboard's Relays row uses this too, so the two never disagree.
     */
    fun count(state: State): Int {
        val live = rows(state).filter { !it.removed }
        val rowKeys = live.map { it.entry.key }.toSet()
        val vaults = state.published.vaultRelays.mapNotNull { it.getOrNull(1) }.map(RelayMatrix::key).distinct()
        return live.size + vaults.count { it !in rowKeys }
    }

    /** The vault's own relay and DM inbox: rows of their own, left out of the lists. */
    fun pinned(cfg: HavenConfig): List<String> = listOf(cfg.macRelayWssURL, cfg.ownHavenDMInboxURL)

    fun rows(state: State): List<Row> = state.layout.map { entry ->
        val removed = state.removed[entry.key]
        Row(entry, removed ?: jobs(state.draft, entry.key), removed != null)
    }

    fun jobs(lists: Lists, key: String): Set<Job> =
        Job.entries.filter { job -> lists[job].any { RelayMatrix.key(it) == key } }.toSet()

    /** Turns one job on or off. A removed row ignores taps until Undo. */
    fun toggle(state: State, key: String, job: Job): State = set(state, key, job, job !in jobs(state.draft, key))

    /**
     * Sets one job on a row. A tap is recorded as this, with [on] decided when it was made: replayed on
     * the looked-up lists as a toggle, it could land the other way (D1). A removed row ignores it.
     */
    fun set(state: State, key: String, job: Job, on: Boolean): State {
        val entry = state.layout.firstOrNull { it.key == key } ?: return state
        if (key in state.removed) return state
        return state.copy(draft = RelayMatrix.setting(job, on, entry.url, state.draft))
    }

    fun remove(state: State, key: String): State {
        val entry = state.layout.firstOrNull { it.key == key } ?: return state
        if (key in state.removed) return state
        return state.copy(
            draft = RelayMatrix.removing(entry.url, state.draft),
            removed = state.removed + (key to jobs(state.draft, key)),
        )
    }

    fun undo(state: State, key: String): State {
        val entry = state.layout.firstOrNull { it.key == key } ?: return state
        val jobs = state.removed[key] ?: return state
        val draft = jobs.fold(state.draft) { acc, job -> RelayMatrix.setting(job, true, entry.url, acc) }
        return state.copy(draft = draft, removed = state.removed - key)
    }

    /**
     * Adds [url] with [jobs]: a new row at the end of Yours. A relay already
     * listed keeps its row and gets the jobs; an App default someone adds by
     * hand becomes theirs and moves to the end of Yours. One that can't be on
     * a published list ([listable]: ws://, home network) goes in App defaults
     * instead, used on this device only, so Save lists it as kept here (D4).
     */
    fun add(state: State, url: String, jobs: Set<Job>): State {
        val k = RelayMatrix.key(url)
        if (k.isEmpty()) return state
        val s = if (k in state.removed) undo(state, k) else state
        val existing = s.layout.firstOrNull { it.key == k }
        val spelling = existing?.url ?: DMInbox.normalizedRelayURL(url)
        val local = !listable(spelling)
        val layout = when {
            existing == null -> s.layout + Entry(k, spelling, if (local) Section.DEFAULTS else Section.YOURS)
            existing.section == Section.DEFAULTS && !local -> s.layout.filter { it.key != k } + existing.copy(section = Section.YOURS)
            else -> s.layout
        }
        val draft = jobs.fold(s.draft) { acc, job -> RelayMatrix.setting(job, true, spelling, acc) }
        val moved = if (existing?.section == Section.DEFAULTS && !local) s.moved + k else s.moved
        return s.copy(layout = layout, draft = draft, moved = moved)
    }

    /**
     * Sets one job for a relay that may have no row of its own (the vault's
     * relay, pinned at the top). A change shows up as kept on this device.
     */
    fun setJob(state: State, url: String, job: Job, on: Boolean): State =
        state.copy(draft = RelayMatrix.setting(job, on, url, state.draft))

    /**
     * Search goes back to the app's [defaults]. Relays that had no row get
     * one at the end of App defaults, so nothing already shown moves.
     */
    fun resetSearch(state: State, defaults: List<String>, pinned: List<String> = emptyList()): State {
        val draft = state.draft.copy(search = defaults)
        val known = state.layout.map { it.key }.toSet() + pinned.filter { it.isNotBlank() }.map(RelayMatrix::key)
        val added = RelayMatrix.rows(draft).filter { it.id !in known }.map { Entry(it.id, it.url, Section.DEFAULTS) }
        return state.copy(draft = draft, layout = state.layout + added)
    }

    /** Every relay in the start or the draft, first spelling kept: rows and pinned ones alike. */
    private fun allRelays(state: State): List<Pair<String, String>> {
        val seen = LinkedHashMap<String, String>()
        state.layout.forEach { seen.putIfAbsent(it.key, it.url) }
        for (lists in listOf(state.start, state.draft)) for (job in Job.entries) for (url in lists[job]) {
            val k = RelayMatrix.key(url)
            if (k.isNotEmpty()) seen.putIfAbsent(k, DMInbox.normalizedRelayURL(url))
        }
        return seen.entries.map { it.key to it.value }
    }

    /** Relays whose jobs differ from [State.start], counting a default made Yours as a change. */
    fun changeCount(state: State): Int = allRelays(state).count { (k, _) ->
        jobs(state.draft, k) != jobs(state.start, k) || k in state.moved
    }

    private fun movedToYours(state: State, entry: Entry): Boolean = entry.key in state.moved

    // ── Save ──────────────────────────────────────────────────────

    /** One line of the confirm sheet: a relay and the jobs it gains or loses. */
    data class Change(val url: String, val added: Set<Job>, val removed: Set<Job>)

    data class Plan(
        /** Kind 10002 tags to publish, or null when it isn't published. */
        val relayListTags: List<List<String>>?,
        val relayListChanges: List<Change>,
        /** The kind 10050 relays to publish, or null when it isn't published. */
        val dmRelays: List<String>?,
        val dmChanges: List<Change>,
        /** Changes kept on this device: App defaults, Search and Import. */
        val localChanges: List<Change>,
        /** A Yours change that can't be published because the list wasn't loaded. */
        val relayListHeld: Boolean,
        val dmListHeld: Boolean,
        /** Held only because no relay list exists anywhere: Save can publish this one after one confirm. */
        val relayListConfirmable: Boolean = false,
        /** Held only because no DM inbox list exists anywhere: the same one confirm publishes it. */
        val dmListConfirmable: Boolean = false,
    ) {
        /** Save asks "no list found anywhere" once, for either list. */
        val confirmable: Boolean get() = relayListConfirmable || dmListConfirmable
    }

    private fun yoursOnly(list: List<String>, yours: Set<String>) = list.filter { RelayMatrix.key(it) in yours }

    /**
     * What Save does. Kind 10002 goes out only when a Yours row's Read or
     * Write changed, kind 10050 only when a Yours row's DMs changed, and each
     * holds the Yours rows alone ([ownRelay] and [ownInbox] lead, as before).
     * [confirmedNoList]: the user confirmed publishing a first relay list ([Plan.relayListConfirmable]).
     */
    fun plan(state: State, ownRelay: String, ownInbox: String, confirmedNoList: Boolean = false): Plan {
        val yours = state.yours
        val draft = state.draft
        val start = state.start
        val p = state.published

        val readNow = yoursOnly(draft.read, yours)
        val writeNow = yoursOnly(draft.write, yours)
        val relayListEdited = keys(readNow) != keys(yoursOnly(start.read, yours)) ||
            keys(writeNow) != keys(yoursOnly(start.write, yours)) || movedAny(state, setOf(Job.READ, Job.WRITE))
        val vaultKeys = p.vaultRelays.mapNotNull { it.getOrNull(1) }.map(RelayMatrix::key).toSet()
        val shown = PublicRelayList.tags(listOf(ownRelay), readNow, writeNow).filter { RelayMatrix.key(it[1]) !in vaultKeys }
        val shownKeys = shown.map { RelayMatrix.key(it[1]) }.toSet()
        // The Vault entries lead, as published; the published entries the screen can't show go out again untouched.
        val newTags = p.vaultRelays + shown + p.kept.filter { RelayMatrix.key(it[1]) !in shownKeys && RelayMatrix.key(it[1]) !in vaultKeys }
        val relayListChanges = if (relayListEdited) diff(before = p.relayListBefore, after = newTags) else emptyList()
        val relayListKnown = p.relayListKnown || (confirmedNoList && p.relayListNoneFound)
        val publishRelayList = relayListEdited && relayListKnown && relayListChanges.isNotEmpty()

        val dmsNow = yoursOnly(draft.dms, yours)
        val dmEdited = keys(dmsNow) != keys(yoursOnly(start.dms, yours)) || movedAny(state, setOf(Job.DMS))
        val newDMs = DMInbox.merged(p.vaultInboxes, DMInbox.merged(ownInbox, dmsNow))
        val dmChanges = if (dmEdited) setDiff(p.dmsBefore, newDMs, Job.DMS) else emptyList()
        val dmListKnown = p.dmListKnown || (confirmedNoList && p.dmListNoneFound)
        val publishDMs = dmEdited && dmListKnown && dmChanges.isNotEmpty()

        val localChanges = allRelays(state).mapNotNull { (k, url) ->
            val before = jobs(start, k)
            val after = jobs(draft, k)
            val local = if (k in yours) setOf(Job.SEARCH, Job.IMPORT) else Job.entries.toSet()
            val added = (after - before).intersect(local)
            val removed = (before - after).intersect(local)
            if (added.isEmpty() && removed.isEmpty()) null else Change(url, added, removed)
        }

        return Plan(
            relayListTags = if (publishRelayList) newTags else null,
            relayListChanges = relayListChanges,
            dmRelays = if (publishDMs) newDMs else null,
            dmChanges = dmChanges,
            localChanges = localChanges,
            relayListHeld = relayListEdited && !relayListKnown,
            dmListHeld = dmEdited && !dmListKnown,
            relayListConfirmable = relayListEdited && !relayListKnown && p.relayListNoneFound && relayListChanges.isNotEmpty(),
            dmListConfirmable = dmEdited && !dmListKnown && p.dmListNoneFound && dmChanges.isNotEmpty(),
        )
    }

    /**
     * True when Save must not sign: the screen opened with a published list
     * ([openedWithList]) but the lookup at Save found no copy ([foundAt]
     * null), or found one older than the copy the screen opened with
     * ([openedAt]). The indexers can answer "none" or hold an old copy of a
     * list that lives on the owner's own relays; rebasing onto that would
     * drop rows the screen never touched (Tron, #1458). True as well when the
     * copy found is older than this phone's last Save of the list
     * ([lastSaveAt]), or none was: signing from it would undo that Save.
     */
    fun staleAtSave(openedWithList: Boolean, openedAt: Long?, foundAt: Long?, lastSaveAt: Long? = null): Boolean =
        !hasLastSave(foundAt, lastSaveAt) || openedWithList && (foundAt == null || (openedAt != null && foundAt < openedAt))

    /**
     * Save edits the newest kind 10002, fetched right before it is signed,
     * not the copy read when Relays opened (Logen 2026-10-31). The screen's
     * edit is what changed from [before] (the list as published at open) to
     * [after] (what Save would publish), per relay and per Read / Write; it
     * is applied to [newest]. A relay another app added or changed since is
     * kept; every tag that is not an `r` tag stays as published.
     */
    fun rebaseRelayList(before: List<List<String>>, after: List<List<String>>, newest: List<List<String>>): List<List<String>> {
        fun pairs(tags: List<List<String>>) = tags.filter { it.size >= 2 && it[0] == "r" }.flatMap { t ->
            val k = RelayMatrix.key(t[1])
            when (t.getOrNull(2)) {
                "read" -> listOf(k to Job.READ)
                "write" -> listOf(k to Job.WRITE)
                else -> listOf(k to Job.READ, k to Job.WRITE)
            }
        }.toSet()
        val was = pairs(before)
        val now = pairs(after)
        val result = pairs(newest) - (was - now) + (now - was)
        val urls = LinkedHashMap<String, String>()
        for (t in newest + after) if (t.size >= 2 && t[0] == "r") urls.putIfAbsent(RelayMatrix.key(t[1]), t[1])
        val rTags = urls.mapNotNull { (k, url) ->
            val read = (k to Job.READ) in result
            val write = (k to Job.WRITE) in result
            when {
                read && write -> listOf("r", url)
                read -> listOf("r", url, "read")
                write -> listOf("r", url, "write")
                else -> null
            }
        }
        return rTags + newest.filter { it.isNotEmpty() && it[0] != "r" }
    }

    /**
     * [rebaseRelayList] for the DM inbox (kind 10050): the relays added and
     * removed between [before] and [after], applied to the [newest] tags.
     */
    fun rebaseDMList(before: List<String>, after: List<String>, newest: List<List<String>>): List<List<String>> {
        val was = before.map(RelayMatrix::key).toSet()
        val now = after.map(RelayMatrix::key).toSet()
        return com.nostrvault.service.ListMerge.edit(
            "relay", relayTagged(newest),
            add = after.filter { RelayMatrix.key(it) !in was },
            // Each spelling the newest copy has (wss://x:443 is wss://x), or the removal misses it.
            remove = before.filter { RelayMatrix.key(it) !in now }.let { gone ->
                val keys = gone.map(RelayMatrix::key).toSet()
                gone + newest.filter { it.size >= 2 && RelayMatrix.key(it[1]) in keys }.map { it[1] }
            },
        )
    }

    /**
     * A kind 10050 with older builds' `["r", url]` entries as NIP-17 `["relay", url]`, each relay once: the
     * lookup reads both, so a removal must take out both, or it never lands (D3). Other tags stay as they are.
     */
    internal fun relayTagged(tags: List<List<String>>): List<List<String>> {
        val seen = HashSet<String>()
        return tags.mapNotNull { tag ->
            val relay = tag.size >= 2 && (tag[0] == "relay" || tag[0] == "r")
            when {
                !relay -> tag
                seen.add(RelayMatrix.key(tag[1])) -> if (tag[0] == "r") listOf("relay", tag[1]) else tag
                else -> null
            }
        }
    }

    private fun movedAny(state: State, jobs: Set<Job>): Boolean = state.layout.any { entry ->
        movedToYours(state, entry) && jobs(state.draft, entry.key).any { it in jobs }
    }

    /**
     * After Save: the saved lists become the start, removed rows leave, and
     * every other row keeps its place, including defaults now published.
     */
    fun saved(state: State, plan: Plan): State {
        val published = state.published.let { p ->
            var next = p
            if (plan.relayListTags != null) {
                val rows = plan.relayListTags.filter { listable(it[1]) }
                next = next.copy(
                    read = rows.filter { it.size == 2 || it.getOrNull(2) == "read" }.map { it[1] },
                    write = rows.filter { it.size == 2 || it.getOrNull(2) == "write" }.map { it[1] },
                )
            }
            if (plan.dmRelays != null) next = next.copy(dms = plan.dmRelays)
            // The next Save must not edit a copy older than the one just signed.
            val now = System.currentTimeMillis() / 1000
            // A first list published after the confirm is now the published one (relayListNoneFound ends).
            if (plan.relayListTags != null) next = next.copy(relayListAt = now, relayListKnown = true, relayListNoneFound = false)
            if (plan.dmRelays != null) next = next.copy(dmListAt = now, dmListKnown = true, dmListNoneFound = false)
            next
        }
        return state.copy(
            start = state.draft,
            layout = state.layout.filter { it.key !in state.removed },
            removed = emptyMap(),
            published = published,
            moved = emptySet(),
        )
    }

    private fun keys(list: List<String>) = list.map(RelayMatrix::key).toSet()

    /** Read/Write per relay between two kind 10002 tag lists. */
    private fun diff(before: List<List<String>>, after: List<List<String>>): List<Change> {
        fun jobsOf(tags: List<List<String>>): LinkedHashMap<String, Pair<String, Set<Job>>> {
            val out = LinkedHashMap<String, Pair<String, Set<Job>>>()
            for (tag in tags) {
                if (tag.size < 2 || tag[0] != "r") continue
                val jobs = when (tag.getOrNull(2)) {
                    "read" -> setOf(Job.READ)
                    "write" -> setOf(Job.WRITE)
                    else -> setOf(Job.READ, Job.WRITE)
                }
                val k = RelayMatrix.key(tag[1])
                out[k] = (out[k]?.first ?: tag[1]) to (out[k]?.second.orEmpty() + jobs)
            }
            return out
        }
        val b = jobsOf(before)
        val a = jobsOf(after)
        return (a.keys + b.keys).mapNotNull { k ->
            val was = b[k]?.second.orEmpty()
            val now = a[k]?.second.orEmpty()
            if (was == now) null else Change((a[k] ?: b[k])!!.first, now - was, was - now)
        }
    }

    private fun setDiff(before: List<String>, after: List<String>, job: Job): List<Change> {
        val b = keys(before)
        val a = keys(after)
        return after.filter { RelayMatrix.key(it) !in b }.map { Change(it, setOf(job), emptySet()) } +
            before.filter { RelayMatrix.key(it) !in a }.map { Change(it, emptySet(), setOf(job)) }
    }
}
