package com.nostrvault.service

import android.content.Context
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.MuteList
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.relay.vaultAuthRelayTag
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The active account's list versions kept by the vault (its /lists relay),
 * for the List backups screens and the wipe banner, and the one restore rule.
 * The copies of the follow list saved on this phone are [FollowingBackupService]'s
 * ([followCopies]). Twin of iOS `ListBackupService.swift` and
 * `NostrService+ListRestore.swift`.
 */
@Singleton
class ListBackupService @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val followingBackupService: FollowingBackupService,
) {
    /** [EXTERNAL]: the app uses another relay, so its own vault, which keeps the versions, is off. */
    enum class State { IDLE, LOADING, LOADED, UNAVAILABLE, EXTERNAL }

    /** What a restore would change, against the newest list known when the page opened. */
    data class Preview(
        val current: NostrEvent?,
        val comeBack: Set<String>,
        val go: Set<String>,
        val replacesPrivate: Boolean,
        /** A newer follow list the vault and relays didn't give ([FollowListCopies.newerThanFound]). */
        val newerElsewhere: ListVersion? = null,
    ) {
        val changesSomething get() = comeBack.isNotEmpty() || go.isNotEmpty() || replacesPrivate
    }

    private val _state = MutableStateFlow(State.IDLE)
    val state: StateFlow<State> = _state.asStateFlow()

    /** Every kept version per list, newest first. */
    private val _groups = MutableStateFlow<Map<ListHistory.Key, List<ListVersion>>>(emptyMap())
    val groups: StateFlow<Map<ListHistory.Key, List<ListVersion>>> = _groups.asStateFlow()

    private val prefs = context.getSharedPreferences("list_backups", Context.MODE_PRIVATE)
    private val _dismissed = MutableStateFlow(prefs.getStringSet(DISMISSED, emptySet()).orEmpty().toSet())
    val dismissed: StateFlow<Set<String>> = _dismissed.asStateFlow()

    @Volatile private var events: Map<String, NostrEvent> = emptyMap()

    /** The ids of the versions an import filed ([ListHistoryScan]): shown, never judged by the wipe alarm. */
    private val _importedIds = MutableStateFlow<Set<String>>(emptySet())
    val importedIds: StateFlow<Set<String>> = _importedIds.asStateFlow()
    @Volatile private var author = ""

    private suspend fun signAuth(url: String, challenge: String): NostrEvent? = runCatching {
        nostrService.signEventAsync(
            kind = 22242,
            content = "",
            tags = listOf(listOf("relay", configStore.config.value.vaultAuthRelayTag(url)), listOf("challenge", challenge)),
            forceOwner = true,
        )
    }.getOrNull()

    /** Reads every kept version for the active account from the vault. True when the vault answered. */
    suspend fun load(): Boolean {
        val hex = configStore.activeAccountHexPubkey.value
        if (hex.isEmpty() || !vaultReady()) {
            _state.value = if (configStore.config.value.useExternalRelay) State.EXTERNAL else State.UNAVAILABLE
            return false
        }
        if (author != hex) {
            _groups.value = emptyMap()
            events = emptyMap()
            _importedIds.value = emptySet()
        }
        author = hex
        _state.value = State.LOADING
        val own = fetch(hex)
        // No answer for the imported ones (an older vault): only the own.
        val imported = if (own != null) fetch(hex, imported = true).orEmpty() else emptyList()
        if (configStore.activeAccountHexPubkey.value != hex) return false
        if (own == null) {
            _state.value = State.UNAVAILABLE
            return false
        }
        val ownIds = own.mapTo(HashSet()) { it.id }
        val importedOnly = imported.filter { it.id !in ownIds }
        val found = own + importedOnly
        _importedIds.value = importedOnly.mapTo(HashSet()) { it.id }
        events = found.associateBy { it.id }
        _groups.value = ListHistory.group(found.map(ListVersion::of), hex)
        _state.value = State.LOADED
        return true
    }

    private fun vaultReady(): Boolean =
        !configStore.config.value.useExternalRelay && RelayForegroundService.readyForConnections.value

    /**
     * Every kept version of [hex]'s lists, grouped, for the wipe alarm
     * ([ListWipeWatcher]): any account this vault serves, not only the active
     * one. Null when the vault can't be read. Leaves the banner's state alone.
     */
    suspend fun versionsOf(hex: String): Map<ListHistory.Key, List<ListVersion>>? {
        if (hex.isEmpty() || !vaultReady()) return null
        val found = fetch(hex) ?: return null
        return ListHistory.group(found.map(ListVersion::of), hex)
    }

    /**
     * Every version the vault filed itself for [hex] or, with [imported], every one a moving-in import
     * filed (haven-go wantsImported); null when it can't be read.
     */
    private suspend fun fetch(hex: String, imported: Boolean = false): List<NostrEvent>? {
        val url = configStore.config.value.localRelayURL("lists") ?: return null
        val tag = if (imported) ",\"#v\":[\"${ListHistoryScan.IMPORTED_FILTER_VALUE}\"]" else ""
        // Every version, newest first, paged with `until` past the vault's 1,000 cap (VaultPaging), on the one
        // logged-in /lists socket. It replaces a re-ask per kind whenever the first answer hit the cap, which
        // was one more login per kind (the signer storm, iOS #1739); a pinned list from before a wipe still
        // comes, on a later page (Tron, PR 1568).
        val fields = "\"authors\":[\"$hex\"],\"kinds\":${ListShrinkRule.protectedKinds}$tag"
        return runCatching { VaultSocket.queryAll(url, fields, { signAuth(url, it) }) }.getOrNull()
    }

    /**
     * The wipe alarms for the lists in [groups] the person hasn't dismissed, newest first
     * ([ListWipeAlarmRule]; versions this app signed never alarm). Only the versions the vault
     * filed itself are judged, never the [imported] ones (Tron, PR 1639).
     */
    fun wipes(
        groups: Map<ListHistory.Key, List<ListVersion>>,
        dismissed: Set<String>,
        imported: Set<String> = _importedIds.value,
    ): List<Pair<ListHistory.Key, ListWipeAlarmRule.Alarm>> =
        ListWipeAlarmRule.alarms(ListHistoryScan.alarmInput(groups, imported), OwnListEdits.ids(), dismissed)

    /** Whether [versions] of one list raise a wipe alarm, judging only the vault's own (the list row's mark). */
    fun wiped(versions: List<ListVersion>): Boolean {
        val imported = _importedIds.value
        return ListWipeAlarmRule.alarm(versions.filterNot { it.id in imported }, OwnListEdits.ids(), emptySet()) != null
    }

    /** "Keep the new list": this alarm is not shown again. */
    fun dismiss(alarm: ListWipeAlarmRule.Alarm) {
        _dismissed.update { it + alarm.after.id }
        prefs.edit().putStringSet(DISMISSED, _dismissed.value).apply()
    }

    /**
     * The versions of [v]'s list the vault filed itself, newest first: what a restore or merge counts as
     * held (an imported copy is not the vault's undo copy; web keepUndoCopy reads the same way).
     */
    private fun vaultEvents(v: ListVersion): List<NostrEvent> {
        val imported = _importedIds.value
        return _groups.value[ListHistory.Key(v.kind, v.d)].orEmpty().filterNot { it.id in imported }.mapNotNull { events[it.id] }
    }

    /**
     * The newest copy of [old]'s list from the account's own relays and the
     * vault, with the rule every list edit uses ([ListMerge.editBase]).
     * Failure carries what to tell the person. [alsoAsk]: more relays to look on. A failure too when this app still has
     * a newer follow list under a refused one: it couldn't be kept in the vault first, so it would be replaced unseen.
     */
    private suspend fun currentList(old: ListVersion, alsoAsk: List<String> = emptyList()): Result<NostrEvent?> {
        val own = nostrService.ownListRelays(old.pubkey)
        val lookup = runCatching {
            nostrService.lookupNewestReplaceable(
                old.kind, old.pubkey, (own + configStore.config.value.readRelays.take(3) + alsoAsk).distinct(),
                dTag = if (old.kind >= 30000) old.d else null,
            )
        }.getOrElse { NostrService.ReplaceableLookup(null, 0, 0) }
        // Never a follow list every relay refused: the vault keeps it, and another relay may. Unless an own one has it after all.
        val refused = feedService.refusedLists
        if (old.kind == 3) refused.taken(lookup, own)
        val found = when (val base = ListMerge.editBase(refused.real(lookup), vaultEvents(old).firstOrNull { !refused.isRefused(it.asListCopy()) }, own)) {
            is ListMerge.EditBase.Found -> base.event
            ListMerge.EditBase.None -> null
            is ListMerge.EditBase.Unknown -> return Result.failure(IllegalStateException(base.why))
        }
        val here = if (old.kind == 3) refused.lastReal(old.pubkey) else null
        // Another device's list on an own relay is the newest one: the page names the one here ([knownHere]).
        val theirs = here != null && feedService.otherDeviceListOn(own, lookup, old.pubkey, configStore.config.value.activeOrOwnerNpub())
        if (here != null && !theirs && FollowListCopies.onlyHere(here, old, found)) return Result.failure(IllegalStateException(FollowListCopies.onlyHereLine(here)))
        return Result.success(found)
    }

    /** For a follow list: the relays the feed loads it from too, so the newest list they have counts as the one replaced. */
    private fun feedRelays(kind: Int): List<String> = if (kind == 3) configStore.config.value.inboxRelays.orEmpty() else emptyList()

    /** The follow lists saved on this phone for [pubkey], newest first; none unless it is the active account. */
    fun followCopies(pubkey: String): List<ListVersion> {
        val npub = configStore.config.value.activeOrOwnerNpub()
        if (HavenBridge.decodeNpub(npub) != pubkey) return emptyList()
        return followingBackupService.snapshotsFor(npub).map { FollowListCopies.version(it, pubkey) }
    }

    /**
     * [followCopies] and [scanned] that can be the newest list, so none every relay refused: a copy is saved as it is
     * signed, and a relay that doesn't count can hold one. And the last real one under a refused list.
     */
    private fun knownHere(pubkey: String, scanned: List<ListVersion> = emptyList()): List<ListVersion> = (followCopies(pubkey) + scanned).filterNot {
        feedService.refusedLists.names(pubkey, ContactManager.parseContactList(it.tags).pubkeys, it.createdAt)
    } + listOfNotNull(feedService.refusedLists.lastReal(pubkey)?.let(FollowListCopies::lastReal))

    fun deleteFollowCopy(copy: ListVersion) {
        val npub = configStore.config.value.activeOrOwnerNpub()
        val id = FollowListCopies.copyId(copy) ?: return
        if (HavenBridge.decodeNpub(npub) == copy.pubkey) followingBackupService.deleteSnapshot(id, npub)
    }

    /**
     * [preview] for the restore sheet: reads the vault again first, as its newest version counts too, and without its
     * answer a newer list only it has would be replaced unseen. [scanned]: what Scan Relays found.
     */
    suspend fun previewNow(old: ListVersion, scanned: List<ListVersion> = emptyList()): Result<Preview> {
        val answered = load()
        if (configStore.activeAccountHexPubkey.value != old.pubkey) return Result.failure(IllegalStateException(OTHER_ACCOUNT))
        if (!answered) {
            if (configStore.config.value.useExternalRelay) return Result.failure(IllegalStateException(EXTERNAL_RELAY))
            return Result.failure(IllegalStateException(
                "Your vault didn't answer, so your newest ${ListShrinkRule.name(old.kind)} can't be checked. Nothing was changed. Try again in a moment.",
            ))
        }
        return preview(old, scanned)
    }

    /** What restoring [old] would bring back and take away, against the newest list as fetched now. */
    suspend fun preview(old: ListVersion, scanned: List<ListVersion> = emptyList()): Result<Preview> =
        currentList(old, feedRelays(old.kind)).map { current ->
            val now = current?.let(ListVersion::of)
            val (comeBack, go) = ListHistory.diff(FollowListCopies.restoring(old, now), now)
            Preview(
                current, comeBack, go, ListHistory.replacesPrivatePart(old, now),
                newerElsewhere = if (old.kind != 3) null
                else FollowListCopies.newerThanFound(knownHere(old.pubkey, scanned.filter { it.pubkey == old.pubkey }), old, now),
            )
        }

    /**
     * Restores [old] after the person confirmed [shown]; null when done, else
     * what to tell them. The old tags go through the one safe save ([ListVersionSave]);
     * kind 3 keeps the newest content. Never called without a tap.
     */
    suspend fun restore(old: ListVersion, shown: Preview): String? {
        val error = oneAtATime(old.kind) { restoreList(old, shown) }
        load()
        return error
    }

    /** One follow list signed at a time: a follow tapped just before goes out first, one tapped now waits. */
    private suspend fun <T> oneAtATime(kind: Int, save: suspend () -> T): T =
        if (kind == 3) feedService.contactListPublishMutex.withLock { save() } else save()

    /** Sends a save's new list. A follow list waits for a relay to take it ([postFollows]); [taken] is false when none did. */
    private inner class Sending {
        var taken = true

        /** The list the new one takes the place of, null for none. */
        var replaced: ContactManager.ListCopy? = null

        suspend fun post(signed: NostrEvent): Boolean {
            if (signed.kind == 3) taken = postFollows(signed, replaced) else nostrService.postEvent(signed)
            return taken
        }

        /** [outcome], or what to say ([notTaken]) when no relay took the list. */
        fun said(outcome: ListVersionSave.Outcome, notTaken: String): ListVersionSave.Outcome =
            if (outcome is ListVersionSave.Outcome.Saved && !taken) ListVersionSave.Outcome.Refused(notTaken) else outcome
    }

    private suspend fun restoreList(old: ListVersion, shown: Preview): String? {
        val sending = Sending()
        val saverFor = saver(old.pubkey, feedRelays(old.kind), sending::post).getOrElse { return it.message }
        val outcome = saverFor(old).save(
            old.pubkey, old.kind, shown.current?.id, "restore",
            refuse = { current ->
                val now = current?.let(ListVersion::of)
                when {
                    current != null && current.id == old.id -> "This version is already your newest ${ListShrinkRule.name(old.kind)}."
                    old.kind == 3 && savedSince(shown, old, now) -> FollowListCopies.CHANGED_HERE
                    else -> null
                }
            },
        ) { current ->
            sending.replaced = current?.asListCopy()
            val now = current?.let(ListVersion::of)
            val (tags, content) = ListHistory.restored(FollowListCopies.restoring(old, now), now)
            ListVersionSave.Build.Ready(tags, content)
        }
        return (sending.said(outcome, FollowListCopies.NOT_TAKEN) as? ListVersionSave.Outcome.Refused)?.message
    }

    /** Whether this phone saved a newer follow list than the person was [shown]. */
    private fun savedSince(shown: Preview, old: ListVersion, now: ListVersion?): Boolean {
        val newer = FollowListCopies.newerThanFound(knownHere(old.pubkey), old, now) ?: return false
        return newer.id != shown.newerElsewhere?.id && newer.createdAt > (shown.newerElsewhere?.createdAt ?: Long.MIN_VALUE)
    }

    /**
     * Sends a new follow list and waits until a relay takes it; false when every one refused. Until then a reload
     * can't put the vault's copy on screen, so one nobody took is never shown as saved (bug 10). Refused, it is
     * kept as such with the list it [replaced], so no later follow or restore takes it for the real one.
     */
    private suspend fun postFollows(signed: NostrEvent, replaced: ContactManager.ListCopy?): Boolean {
        feedService.refusedContactListCreatedAt = signed.createdAt
        val before = feedService.followedPubkeys.value
        val outcome = CompletableDeferred<BroadcastTally.Outcome>()
        nostrService.postEvent(signed) { outcome.complete(it) }
        val taken = withTimeoutOrNull(POST_WAIT_MS) { outcome.await() } == BroadcastTally.Outcome.ACCEPTED
        if (!taken) {
            val refused = signed.asListCopy()
            feedService.listRefused(refused, replaced ?: ContactManager.ListCopy(signed.pubkey, emptyList(), "", 0L))
            feedService.showAfterRefusedRestore(refused, before)
        }
        feedService.refusedContactListCreatedAt = null
        return taken
    }

    /**
     * Nuclear unfollow ([NuclearUnfollow]): one new follow list without [remove], built on the
     * newest list, through the one safe save ([ListVersionSave]): the vault keeps the current
     * list first, and nothing is signed if it can't. [onBackedUp] gets that kept list once it
     * is safe (for "Backup saved" and Undo), before signing. Refused by every relay, nothing has changed. Never called
     * without a tap.
     */
    suspend fun unfollowMany(remove: Set<String>, onBackedUp: suspend (ListVersion) -> Unit): ListVersionSave.Outcome {
        val me = configStore.activeAccountHexPubkey.value
        if (me.isEmpty()) return ListVersionSave.Outcome.Refused("No account is signed in. Nothing was changed.")
        load()
        val outcome = oneAtATime(3) { unfollowList(me, remove, onBackedUp) }
        load()
        return outcome
    }

    private suspend fun unfollowList(me: String, remove: Set<String>, onBackedUp: suspend (ListVersion) -> Unit): ListVersionSave.Outcome {
        val ref = ListVersion(id = "", pubkey = me, kind = 3, createdAt = 0, tags = emptyList(), content = "")
        // Starts from the newest list found now, never from the app's copy.
        val shown = currentList(ref).getOrElse {
            return ListVersionSave.Outcome.Refused(it.message ?: "Your newest follow list can't be checked. Nothing was changed.")
        }
        val sending = Sending()
        val saverFor = saver(me, post = sending::post).getOrElse { return ListVersionSave.Outcome.Refused(it.message.orEmpty()) }
        val outcome = NuclearUnfollow.save(saverFor(ref), me, shown?.id, remove) { kept ->
            sending.replaced = ContactManager.ListCopy(kept.pubkey, kept.tags, kept.content, kept.createdAt)
            onBackedUp(kept)
        }
        return sending.said(outcome, FollowListCopies.UNFOLLOW_NOT_TAKEN)
    }

    /**
     * Undo for [unfollowMany]: puts [before] back as the newest follow list, by the same safe save as a restore. Not
     * over a newer list only this phone knows of: its page can't show that one, List backups does.
     */
    suspend fun undoUnfollow(before: ListVersion): String? {
        val shown = preview(before).getOrElse { return it.message ?: "Your newest follow list can't be checked. Nothing was changed." }
        if (shown.newerElsewhere != null) return FollowListCopies.UNDO_NEWER
        return restore(before, shown)
    }

    /** The Merge page's start: the newest list now, opened, and every version of it, older ones locked. */
    data class MergeStart(
        val current: ListVersionMerge.Opened?,
        /** The newest list is known; else [why] says why not and nothing can be merged. */
        val checked: Boolean,
        val why: String,
        /** Newest first, the current one included. */
        val versions: List<ListVersionMerge.Opened>,
        /**
         * The versions the vault keeps with no hole between them ([ListVersionMerge.unbroken]); a current found only on relays isn't one.
         * No default: empty means "nothing unbroken", unlike [ListVersionMerge.buildMerge]'s null ("all").
         */
        val vault: Set<String>,
    )

    /**
     * Opens [key]'s versions for merging. Only the newest list is decrypted here; an older one's private part
     * waits for its tick ([opener]), so a signer isn't asked once per version just to look.
     */
    suspend fun mergeStart(key: ListHistory.Key): MergeStart {
        val kept = _groups.value[key].orEmpty()
        val ref = kept.firstOrNull() ?: return MergeStart(null, false, "No versions of this list are kept yet.", emptyList(), vault = emptySet())
        val found = currentList(ref)
        val now = found.getOrNull()?.let(ListVersion::of)
        val all = (listOfNotNull(now) + kept).distinctBy { it.id }.sortedWith(ListHistory.newerFirst)
        val opener = opener(ref.pubkey)
        val versions = all.map { ListVersionMerge.openVersion(it, if (it.id == now?.id) opener else ListVersionMerge.Opener.Later) }
        return MergeStart(
            current = versions.firstOrNull { it.v.id == now?.id },
            checked = found.isSuccess,
            why = found.exceptionOrNull()?.message.orEmpty(),
            versions = versions,
            // Only the vault's own run has no holes; an imported one may (web unbroken()).
            vault = ListVersionMerge.unbroken(kept.filterNot { it.id in _importedIds.value }),
        )
    }

    /** Opens [pubkey]'s own private list parts, NIP-04 by its "?iv=" marker else NIP-44, as the mute list does. */
    fun opener(pubkey: String): ListVersionMerge.Opener =
        ListVersionMerge.Opener.With { ciphertext -> nostrService.decryptOwnList(pubkey, ciphertext, MuteList.isNip04(ciphertext)) }

    /**
     * Saves the merge [rows] built on [current] (null: there was none) for [key], after the person confirmed it,
     * through the one safe save ([ListVersionSave], [ListMergeSave]). Never called without a tap.
     */
    suspend fun saveMerge(
        key: ListHistory.Key,
        current: ListVersionMerge.Opened?,
        authors: Set<String>,
        rows: List<ListVersionMerge.Row>,
    ): ListVersionSave.Outcome {
        val (tags, privateTags) = ListVersionMerge.mergedTags(rows, current)
        ListMergeSave.refusal(key.kind, current?.v, current != null && !current.unread, tags, privateTags)
            ?.let { return ListVersionSave.Outcome.Refused(it) }
        val list = current?.v ?: _groups.value[key]?.firstOrNull()
            ?: return ListVersionSave.Outcome.Refused("No versions of this list are kept. Nothing was changed.")
        ListMergeSave.authorRefusal(list.pubkey, authors)?.let { return ListVersionSave.Outcome.Refused(it) }
        val sending = Sending()
        val saverFor = saver(list.pubkey, post = sending::post).getOrElse { return ListVersionSave.Outcome.Refused(it.message.orEmpty()) }
        val outcome = oneAtATime(key.kind) {
            saverFor(list).save(list.pubkey, key.kind, current?.v?.id, "merge") { now ->
                sending.replaced = now?.asListCopy()
                ListMergeSave.build(
                    key.kind, now, tags, privateTags,
                    encrypt = { text, nip04 -> nostrService.encryptOwnList(list.pubkey, text, nip04) },
                    decrypt = { text, nip04 -> nostrService.decryptOwnList(list.pubkey, text, nip04) },
                )
            }
        }
        load()
        return sending.said(outcome, FollowListCopies.MERGE_NOT_TAKEN)
    }

    /** Profiles already known to the app, for naming people in a merge. */
    val profiles get() = nostrService.profiles

    /** Asks the relays for the profiles of [pubkeys] the app doesn't know yet, so people show by name and picture. */
    fun fetchProfiles(pubkeys: List<String>) { if (pubkeys.isNotEmpty()) nostrService.fetchMissingProfiles(pubkeys) }

    /**
     * The safe save for a new version of [pubkey]'s list ([ListVersionSave]), wired to this
     * account's signer, vault and relays; a failure carries what to tell the person.
     * [post] sends the signed list, false when no relay took it: then the app keeps its copy.
     */
    private fun saver(
        pubkey: String,
        alsoAsk: List<String> = emptyList(),
        post: suspend (NostrEvent) -> Boolean = { nostrService.postEvent(it); true },
    ): Result<(ListVersion) -> ListVersionSave> {
        val npub = configStore.config.value.activeOrOwnerNpub()
        if (configStore.activeAccountHexPubkey.value != pubkey) return Result.failure(IllegalStateException(OTHER_ACCOUNT))
        val forceOwner = nostrService.forceOwnerFor(npub) ?: return Result.failure(IllegalStateException(OTHER_ACCOUNT))
        val vaultUrl = configStore.config.value.localRelayURL("")
            ?: return Result.failure(IllegalStateException("Your vault isn't running. Nothing was changed."))
        return Result.success { list ->
            ListVersionSave(object : ListVersionSave.Steps {
                override fun activeAccount() = configStore.activeAccountHexPubkey.value
                override suspend fun newest() = currentList(list, alsoAsk)
                override suspend fun keepUndoCopy(current: NostrEvent) =
                    vaultEvents(list).any { it.id == current.id } || VaultSocket.publish(vaultUrl, current, { signAuth(vaultUrl, it) })
                override suspend fun sign(kind: Int, content: String, tags: List<List<String>>, notBefore: Long) = try {
                    val after = if (kind == 3) feedService.refusedLists.notBefore(pubkey, notBefore - 1) else notBefore
                    nostrService.signEventAsync(kind = kind, content = content, tags = tags, forceOwner = forceOwner, notBefore = after)
                } catch (e: Exception) {
                    Log.e(TAG, "new version of kind $kind not signed: ${e.message}")
                    null
                }
                override suspend fun store(signed: NostrEvent) = VaultSocket.publish(vaultUrl, signed, { signAuth(vaultUrl, it) })
                override suspend fun send(signed: NostrEvent) {
                    if (!post(signed)) return
                    when (signed.kind) {
                        3 -> runCatching { feedService.refreshContactList() }
                        10000 -> runCatching { nostrService.applyMuteList(signed.pubkey, signed.id, signed.tags, signed.content, signed.createdAt) }
                    }
                }
            })
        }
    }

    internal companion object {
        private const val TAG = "ListBackupService"
        private const val DISMISSED = "dismissed_wipes"
        /** Trying again never helps: said instead of "your vault didn't answer". */
        const val EXTERNAL_RELAY =
            "You use an external relay, so this app's own vault is off. Restoring a list or re-following from here needs it, " +
                "to keep a copy of the list being replaced. Nothing was changed. To use them, turn off Use External Relay in " +
                "Settings › Database & Reset. You can still follow anyone from their profile."
        const val OTHER_ACCOUNT = "This list belongs to another account. Switch to it first."

        /** Longer than the broadcast's own three tries (about 41 s), which always end in an answer. */
        private const val POST_WAIT_MS = 60_000L
    }
}
