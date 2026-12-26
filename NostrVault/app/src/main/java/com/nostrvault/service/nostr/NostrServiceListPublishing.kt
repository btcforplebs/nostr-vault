package com.nostrvault.service

import com.nostrvault.relay.blastrRelaysForAccount
import com.nostrvault.relay.desktopVaultMeshNpubs
import com.nostrvault.relay.desktopVaultsInEffect
import com.nostrvault.relay.vaultMediaServers
import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.data.model.MuteList
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.data.model.UnpublishedBlocks
import com.nostrvault.relay.DMInbox
import com.nostrvault.relay.HavenConfig
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import com.nostrvault.service.NostrService.Companion.TAG
import com.nostrvault.service.NostrService.Companion.isLoopbackRelay

    // ══════════════════════════════════════════════════════════════════
    // Specialized event publishing
    // ══════════════════════════════════════════════════════════════════

    /**
     * Which key signs a list "for [accountNpub]": the owner's (forceOwner) or the
     * active account's. null means neither can — another, inactive account —
     * and publishing must be skipped rather than overwrite a different
     * identity's replaceable list with this one's.
     */
    internal fun NostrService.forceOwnerFor(accountNpub: String): Boolean? {
        val cfg = configStore.config.value
        return when (accountNpub) {
            "", cfg.ownerNpub -> true
            cfg.activeOrOwnerNpub() -> false
            else -> null
        }
    }

    /**
     * Takes the owner's newest published DM inbox list (kind 10050) when it
     * is newer than this device's. Never publishes: launch and setup used to
     * publish this device's list, or the app's defaults when the account had
     * none, without the owner saving anything (Logen 2026-10-31). Only Save
     * in Settings > Relays publishes it. See [DMInbox].
     */
    internal suspend fun NostrService.syncOwnerDMInboxList() {
        val owner = ownerHexPubkey
        if (owner.isBlank()) return
        syncAccountDMInboxList(owner, configStore.config.value.ownerNpub)
    }

    /**
     * The owner's published relay list (kind 10002) and DM inbox (kind
     * 10050), for Settings > Relays. A list counts as known when both
     * indexer relays answered ([com.nostrvault.relay.RelayDraft.settled]); otherwise the cached copy
     * is shown and Save won't publish over it.
     */
    internal suspend fun NostrService.lookupOwnerRelayListsImpl(): com.nostrvault.relay.RelayDraft.Published =
        lookupRelayListsImpl(ownerHexPubkey)

    /**
     * The owner's lists as this phone last saw them, with nothing looked up:
     * what Settings > Relays shows while [lookupOwnerRelayListsImpl] waits on
     * slow relays. Never known, so nothing is published from it.
     */
    internal fun NostrService.cachedOwnerRelayListsImpl(): com.nostrvault.relay.RelayDraft.Published = cachedRelayListsImpl(ownerHexPubkey)

    /** [cachedOwnerRelayListsImpl] for any of this device's accounts, by hex pubkey (#3939). */
    internal fun NostrService.cachedRelayListsImpl(owner: String): com.nostrvault.relay.RelayDraft.Published {
        if (owner.isBlank()) return com.nostrvault.relay.RelayDraft.Published()
        // The Vault entries split out as the lookup does, so the dashboard counts them as the Relays page does.
        val (vaultRelays, read, write) = com.nostrvault.relay.DesktopVaultsEditing.splittingCached(
            relayLists.value[owner].orEmpty(), outboxRelays.value[owner].orEmpty(), configStore.config.value.desktopVaultsInEffect,
        )
        return com.nostrvault.relay.RelayDraft.Published(
            read = read.filter(com.nostrvault.relay.RelayDraft::listable),
            write = write.filter(com.nostrvault.relay.RelayDraft::listable),
            dms = deviceDMInbox(owner).filterNot(::isLoopbackRelay),
            relayListAt = relayListCreatedAt[owner],
            vaultRelays = vaultRelays,
        )
    }

    /** [lookupOwnerRelayListsImpl] for any account, by hex pubkey. */
    internal suspend fun NostrService.lookupRelayListsImpl(owner: String): com.nostrvault.relay.RelayDraft.Published = coroutineScope {
        if (owner.isBlank()) return@coroutineScope com.nostrvault.relay.RelayDraft.Published()
        val config = configStore.config.value
        val ask = (config.writeRelays + config.readRelays.take(3) + NostrService.PROFILE_RELAYS + com.nostrvault.relay.RelayDraft.INDEXERS + com.nostrvault.relay.RelayDraft.LIST_LOOKUPS)
            .filterNot { isLoopbackRelay(it) || com.nostrvault.relay.RelayBlocklist.isBlocked(it, config.blockedRelays) }.distinctBy(com.nostrvault.relay.RelayMatrix::key)
        // Up to 10 s; a found copy ends it at once when both indexers answered, else 1 s later (Logen 98fe1822).
        val relayList = async { runCatching { lookupOwnListImpl(10002, owner, ask) }.getOrNull() }
        val dmList = async { runCatching { lookupOwnListImpl(10050, owner, (ask + deviceDMInbox(owner)).filterNot(::isLoopbackRelay).distinctBy(com.nostrvault.relay.RelayMatrix::key)) }.getOrNull() }
        val rl = relayList.await()
        val dl = dmList.await()
        // Desktop Vault entries are their switches' (P7, §2.4): split out, carried through by Save as published.
        val vaults = config.desktopVaultsInEffect
        val (vaultRelays, relayTags) = com.nostrvault.relay.DesktopVaultsEditing.splitting(rl?.event?.tags.orEmpty(), com.nostrvault.relay.DesktopVaultList.RELAYS, vaults)
        val (vaultInboxes, dmTags) = com.nostrvault.relay.DesktopVaultsEditing.splitting(dl?.event?.tags.orEmpty(), com.nostrvault.relay.DesktopVaultList.INBOX, vaults)
        val (read, write) = rl?.event?.let { profileRepository.parseRelayListTags(relayTags) }
            ?: (relayLists.value[owner].orEmpty() to outboxRelays.value[owner].orEmpty())
        val dmKnown = dl != null && com.nostrvault.relay.RelayDraft.known(dl.event != null, dl.answeredBy, dl.ahead)
        // A "none" from a lookup that didn't settle is not an empty list: this device's copy stands in, as the
        // cached lists do, so the screen never strips DM relays it can't see (D2).
        val dms = dl?.event?.let { profileRepository.parseDMRelayListTags(dmTags) }
            ?: if (dmKnown) emptyList() else deviceDMInbox(owner)
        // Entries the screen can't edit (ws://, home network) stay as published; loopback ones are dropped, they
        // never worked for anyone.
        val kept = relayTags.filter {
            it.size >= 2 && it[0] == "r" && !com.nostrvault.relay.RelayDraft.listable(it[1]) && !isLoopbackRelay(it[1])
        }
        com.nostrvault.relay.RelayDraft.Published(
            read = read.filter(com.nostrvault.relay.RelayDraft::listable),
            write = write.filter(com.nostrvault.relay.RelayDraft::listable),
            dms = dms.filterNot(::isLoopbackRelay),
            relayListKnown = rl != null && com.nostrvault.relay.RelayDraft.known(rl.event != null, rl.answeredBy, rl.ahead),
            dmListKnown = dmKnown,
            kept = kept,
            relayListAt = rl?.event?.createdAt ?: relayListCreatedAt[owner],
            dmListAt = dl?.event?.createdAt,
            vaultRelays = vaultRelays.filter { it[0] == "r" },
            vaultInboxes = vaultInboxes.map { it[1] }.filterNot(::isLoopbackRelay),
            relayListNoneFound = rl != null && com.nostrvault.relay.RelayDraft.noneFound(rl.event != null, rl.ahead, rl.answeredBy, relayListCreatedAt[owner]),
            dmListNoneFound = dl != null && com.nostrvault.relay.RelayDraft.noneFound(dl.event != null, dl.ahead, dl.answeredBy, heldAt = null),
        ).also {
            Log.i(TAG, "Relay lists looked up: 10002 ${rl?.answered}/${rl?.asked} found=${rl?.event != null}, " +
                "10050 ${dl?.answered}/${dl?.asked} found=${dl?.event != null}")
        }
    }

    /**
     * The owner's Save in Settings > Relays, the only caller: the change from
     * [before] (the kind 10002 as published when the screen opened) to [tags]
     * goes onto the newest kind 10002, fetched now ([com.nostrvault.relay.RelayDraft.rebaseRelayList]).
     * Nothing is signed when the lookup didn't settle: a list set in another
     * app since would be overwritten. Nor when the screen opened with a list
     * and Save found none or an older copy than [openedAt]
     * ([com.nostrvault.relay.RelayDraft.staleAtSave]).
     * [onDone] gets why not then, on IO, or null once it went out ([RelayListPublish]); a signer that
     * refuses is a why not too.
     */
    internal fun NostrService.publishOwnerRelayListTagsImpl(
        tags: List<List<String>>,
        before: List<List<String>>,
        openedAt: Long?,
        onDone: (String?) -> Unit = {},
        confirmedNoList: Boolean = false,
        account: String = ownerHexPubkey,
    ) {
        val owner = account
        if (owner.isBlank()) return onDone(RelayListPublish.NO_ACCOUNT)
        // The owner's list is signed by the owner's key; an added account's only while it is the active one (#3939).
        scope.launch(Dispatchers.IO) {
            val forceOwner = RelayListPublish.forceOwnerFor(owner, ownerHexPubkey, activeHexPubkey)
                ?: return@launch onDone(RelayListPublish.ACCOUNT_CHANGED)
            val lookup = runCatching { lookupOwnListImpl(10002, owner, relayListLookupRelays(owner)) }.getOrNull()
            // Found anywhere, or a confirmed first list ([publishFirstRelayList]) while still nothing is found.
            if (lookup == null || !com.nostrvault.relay.RelayDraft.saveMaySign(lookup.event != null, lookup.answeredBy, lookup.ahead, confirmedNoList)) {
                Log.w(TAG, "kind 10002: newest copy not settled at Save (${lookup?.answered}/${lookup?.asked}); not published")
                return@launch onDone(RelayListPublish.NOT_READ)
            }
            if (com.nostrvault.relay.RelayDraft.staleAtSave(before.any { it.size >= 2 && it[0] == "r" }, openedAt, lookup.event?.createdAt)) {
                Log.w(TAG, "kind 10002: Save found no copy or one older than the screen's (${lookup.event?.createdAt} < $openedAt); not published")
                return@launch onDone(RelayListPublish.STALE)
            }
            val next = com.nostrvault.relay.RelayDraft.rebaseRelayList(before, tags, lookup.event?.tags.orEmpty())
            if (lookup.event != null && next == lookup.event.tags) return@launch onDone(null)
            val why = RelayListPublish.signThenPost({
                RelayListPublish.signedBy(owner, signEventAsync(kind = 10002, content = lookup.event?.content.orEmpty(), tags = next, forceOwner = forceOwner, notBefore = ListMerge.notBefore(lookup.event)))
            }, ::postEvent)
            if (why != null) Log.w(TAG, "kind 10002: not signed at Save: $why")
            onDone(why)
        }
    }

    /**
     * The account's own relays: the write relays its kind 10002 names, never the app's defaults or its read (inbox)
     * relays, which don't hold its own lists (NIP-65) and would count towards most of them answering. Same set
     * as iOS and web. From the list this device already read, else looked up now. Empty when the account has no relay list, or none of it is
     * reachable from here; a user list is then unknown ([ListMerge.unknownWhy]).
     */
    internal suspend fun NostrService.ownListRelaysImpl(account: String): List<String> {
        if (account.isBlank()) return emptyList()
        val write = outboxRelays.value[account]
        val urls = if (write != null) write else {
            val lookup = runCatching { lookupNewestReplaceable(10002, account, relayListLookupRelays()) }.getOrNull()
            lookup?.event?.takeIf { ListMerge.notAhead(it.createdAt) }?.let { ev ->
                parseRelayListEvent(account, ev.tags, ev.createdAt)
                profileRepository.parseRelayListTags(ev.tags).second
            }.orEmpty()
        }
        return ownRelaysOf(urls)
    }

    /** Where Save looks up the owner's relay lists: the same relays the screen read them from. */
    internal fun NostrService.relayListLookupRelays(account: String = ownerHexPubkey): List<String> {
        val config = configStore.config.value
        return (config.writeRelays + config.readRelays.take(3) + NostrService.PROFILE_RELAYS + com.nostrvault.relay.RelayDraft.INDEXERS +
            com.nostrvault.relay.RelayDraft.LIST_LOOKUPS + deviceDMInbox(account)).filterNot(::isLoopbackRelay).distinctBy(com.nostrvault.relay.RelayMatrix::key)
    }

    /**
     * Takes the owner's published media server list (kind 10063, set in
     * another app) as this device's upload servers, in their order. See
     * [ServerListAdoption]. Nothing is published here.
     */
    internal suspend fun NostrService.syncOwnerServerList() {
        val owner = ownerHexPubkey
        if (owner.isBlank()) return
        val config = configStore.config.value
        val ask = (config.writeRelays + config.readRelays + NostrService.PROFILE_RELAYS).filterNot(::isLoopbackRelay).distinct()
        val event = lookupNewestReplaceable(10063, owner, ask).event ?: return
        val base = config.appSupportDir?.let { ListMerge.Bases(java.io.File(it, ListMerge.BASES_FILE)) }?.get("10063:$owner")
        val own = config.vaultMediaServers
        var added = emptyList<String>()
        configStore.updateAsync { current ->
            val result = ServerListAdoption.adopt(
                current.blossomMirrors, current.blossomMirrorsUpdatedAt,
                profileRepository.parseServerListTags(event.tags), event.createdAt, base, own,
            ) ?: return@updateAsync current
            added = result.added
            current.copy(blossomMirrors = result.mirrors, blossomMirrorsUpdatedAt = result.updatedAt)
        }
        if (added.isNotEmpty()) Log.i(TAG, "Adopted ${added.size} media server(s) from the published kind 10063")
    }

    /**
     * The owner's Save of the DM inbox in Settings > Relays: the relays added
     * and removed since [before] (the kind 10050 as published when the screen
     * opened) go onto the newest kind 10050, fetched now. Nothing is signed
     * when the lookup didn't settle, or when the screen opened with a list
     * and Save found none or an older copy than [openedAt]. [onDone] gets why not then, on IO, or null
     * once it went out ([RelayListPublish]); a signer that refuses is a why not too.
     */
    fun NostrService.publishDMRelayList(
        dmRelays: List<String>,
        before: List<String>,
        openedAt: Long?,
        onDone: (String?) -> Unit = {},
        confirmedNoList: Boolean = false,
        account: String = ownerHexPubkey,
    ) {
        val owner = account
        if (owner.isBlank()) return onDone(RelayListPublish.NO_ACCOUNT)
        // As the kind 10002: the owner's key for the owner, else only the active account's own (#3939).
        scope.launch(Dispatchers.IO) {
            val forceOwner = RelayListPublish.forceOwnerFor(owner, ownerHexPubkey, activeHexPubkey)
                ?: return@launch onDone(RelayListPublish.ACCOUNT_CHANGED)
            val lookup = runCatching { lookupOwnListImpl(10050, owner, relayListLookupRelays(owner)) }.getOrNull()
            if (lookup == null || !com.nostrvault.relay.RelayDraft.saveMaySign(lookup.event != null, lookup.answeredBy, lookup.ahead, confirmedNoList)) {
                Log.w(TAG, "kind 10050: newest copy not settled at Save (${lookup?.answered}/${lookup?.asked}); not published")
                return@launch onDone(RelayListPublish.NOT_READ)
            }
            if (com.nostrvault.relay.RelayDraft.staleAtSave(before.isNotEmpty(), openedAt, lookup.event?.createdAt)) {
                Log.w(TAG, "kind 10050: Save found no copy or one older than the screen's (${lookup.event?.createdAt} < $openedAt); not published")
                return@launch onDone(RelayListPublish.STALE)
            }
            val newest = lookup.event?.tags.orEmpty().filter { !(it.size >= 2 && (it[0] == "relay" || it[0] == "r") && isLoopbackRelay(it[1])) }
            val tags = com.nostrvault.relay.RelayDraft.rebaseDMList(before, dmRelays.filter { !isLoopbackRelay(it) }, newest)
            if (lookup.event != null && tags == lookup.event.tags) return@launch onDone(null)
            val why = signDMRelayList(tags, ListMerge.notBefore(lookup.event), owner, forceOwner)
            if (why != null) Log.w(TAG, "kind 10050: not signed at Save: $why")
            onDone(why)
        }
    }

    /** Signs and posts the kind 10050: null once posted, else why not ([RelayListPublish.signThenPost]). */
    private suspend fun NostrService.signDMRelayList(tags: List<List<String>>, notBefore: Long, account: String, forceOwner: Boolean): String? {
        // A kind 10050 is a PUBLIC announcement of where others should deliver
        // DMs to us. The embedded Haven relay lives on 127.0.0.1 and is never
        // reachable by anyone else, so loopback URLs must be stripped — otherwise
        // senders are told to deliver replies to an address they can't reach.
        // Exactly what the owner saved: an emptied list goes out empty rather
        // than as the app's defaults, or the removed relays come back on the
        // next launch's adopt.
        // NIP-17 tags are ["relay", url]. Builds before this wrote ["r", url],
        // which no other client reads — they saw an empty list and had nowhere
        // to deliver our DMs.
        return RelayListPublish.signThenPost({
            RelayListPublish.signedBy(account, signEventAsync(kind = 10050, content = "", tags = tags, forceOwner = forceOwner, notBefore = notBefore))
        }, ::postEvent)
    }

    /**
     * Blocks ([add]) or unblocks ([remove]) people, by npub, on [accountNpub]'s
     * kind 10000, a list other clients edit too. Only those entries change on
     * the newest list: everyone else on it, the muted words, hashtags and
     * threads, and the encrypted private part are kept. [localBlocks], this
     * device's public blocks after the change, is published only when the
     * account has no list anywhere. Returns what to tell the person when
     * nothing was published (the list couldn't be fetched, wasn't signed, or
     * the active account is no longer [accountNpub]).
     * [privateBefore] is the account's private blocks before an unblock took
     * the person off this device's list.
     * [privately]: [add] goes in the encrypted part only, and out of the
     * public "p" tags. Nothing is kept on this device first, so when it can't
     * be published the person is told it wasn't saved.
     * [onRefused] gets what to tell the person when it went out and no relay took it.
     */
    internal suspend fun NostrService.publishMuteListChangeImpl(
        accountNpub: String,
        add: List<String>,
        remove: List<String>,
        localBlocks: List<String>,
        privateBefore: Collection<String> = emptyList(),
        privately: Boolean = false,
        onRefused: (String) -> Unit = {},
    ): String? {
        val forceOwner = forceOwnerFor(accountNpub) ?: run {
            Log.w(TAG, "publishMuteList: ${accountNpub.take(12)} is not the owner or active account; not published")
            return null
        }
        val author = npubToHex(accountNpub) ?: ownerHexPubkey
        if (author.isBlank()) return null
        val action = if (add.isEmpty()) "Unblock" else "Block"
        val notSaved = if (privately) "Private block not saved" else "$action saved on this device only"
        val switched = "$notSaved: the account changed before your mute list was published."
        // Locked before the lookup, which can wait 6 s: a switch in that time used to sign this account's list with
        // the key of the account switched to. The active account must be the one whose list is fetched, and stay so.
        val lock = lockPostingAccount()
        if (!lock.hex.equals(author, ignoreCase = true)) {
            Log.w(TAG, "publishMuteList: active account is not ${author.take(8)}; not published")
            return switched
        }
        val cfg = configStore.config.value
        val account = accountNpub.ifEmpty { cfg.ownerNpub }
        // Asked for in private: a public block of them still waiting must never go out, whatever happens to this one.
        val wasWaiting = privately && cfg.unpublishedBlocksPerAccount[account].orEmpty().any { it in add }
        // That public block was all that held them, so say what a failure means.
        fun failed(why: String) = if (wasWaiting) "${why.removeSuffix(".")}. ${UnpublishedBlocks.UNBLOCKED_SOON}" else why
        if (privately) configStore.update {
            it.copy(unpublishedBlocksPerAccount = UnpublishedBlocks.without(it, account, add.toSet()))
        }
        // The relays the mute list is read from at sign-in, so a block builds
        // on the list another app last wrote, not an older copy, and the
        // write relays editBase needs to hear from.
        val own = ownListRelays(author)
        val ask = (own + cfg.writeRelays + relayLists.value[author].orEmpty() + cfg.readRelays + NostrService.PROFILE_RELAYS).distinct()
        val lookup = runCatching { lookupNewestReplaceable(10000, author, ask) }
            .getOrElse { NostrService.ReplaceableLookup(null, 0, 0) }
        // Private blocks stay in the encrypted content, never in the "p" tags.
        val private = cfg.privateBlockedNpubsPerAccount[accountNpub.ifEmpty { cfg.ownerNpub }].orEmpty().toSet()
        val editBase = ListMerge.editBase(lookup, heldMuteList(author), own)
        val (baseTags, baseContent) = when (val base = editBase) {
            is ListMerge.EditBase.Found -> base.event.tags to base.event.content
            ListMerge.EditBase.None -> localBlocks.filter { it !in private && it !in unblockedSince(cfg, account) }.mapNotNull { npubToHex(it) }.map { listOf("p", it) } to ""
            is ListMerge.EditBase.Unknown -> {
                Log.w(TAG, "kind 10000: list not known (${lookup.answered}/${lookup.asked} relays answered, ${own.size} own); not published")
                if (base.why == ListMerge.NO_RELAY_LIST) return failed("$notSaved. ${ListMerge.NO_RELAY_LIST}")
                return failed("$notSaved: your relays didn't send your mute list, " +
                    "and publishing without it would erase blocks set in other apps. Try again later.")
            }
        }
        val removeHex = remove.mapNotNull { npubToHex(it) }
        // A private block goes in the encrypted part. An unblock takes the
        // person out of it too, or reading the published list back blocks
        // them again.
        val privateEdit = if (privately) {
            ListMerge.addingPrivate(
                baseContent, add.mapNotNull { npubToHex(it) },
                decrypt = { text, nip04 -> decryptOwnList(author, text, nip04) },
                encrypt = { text, nip04 -> encryptOwnList(author, text, nip04) },
            )
        } else {
            ListMerge.removingPrivate(
                baseContent, removeHex,
                knownPrivate = remove.any { it in private || it in privateBefore },
                decrypt = { text, nip04 -> decryptOwnList(author, text, nip04) },
                encrypt = { text, nip04 -> encryptOwnList(author, text, nip04) },
            )
        }
        val content = when (privateEdit) {
            ListMerge.PrivateEdit.Failed -> return failed("$notSaved: your private blocks couldn't be updated")
            is ListMerge.PrivateEdit.Done -> privateEdit.content
        }
        // Blocks that never went out go with this one (UnpublishedBlocks). Read now, after the lookup and the signer:
        // anyone unblocked or blocked privately meanwhile is off it.
        val unpublished = if (privately) emptyList() else configStore.config.value.let { now ->
            val privateNow = now.privateBlockedNpubsPerAccount[account].orEmpty()
            now.unpublishedBlocksPerAccount[account].orEmpty().filter { it !in private && it !in privateNow && it !in remove }
        }
        val addHex = (add + unpublished).distinct().mapNotNull { npubToHex(it) }
        // A private block also comes out of the public tags.
        val tags = if (privately) ListMerge.edit("p", baseTags, emptyList(), addHex)
        else ListMerge.edit("p", baseTags, addHex, removeHex)
        val event = try {
            signEventAsync(
                kind = 10000, content = content, tags = tags, forceOwner = forceOwner, lockedTo = lock,
                notBefore = ListMerge.notBefore((editBase as? ListMerge.EditBase.Found)?.event),
            )
        } catch (e: CancellationException) {
            throw e
        } catch (e: com.nostrvault.data.model.PostingAccount.AccountChangedException) {
            return failed(switched)
        } catch (e: Exception) {
            Log.e(TAG, "kind 10000 not signed: ${e.message}")
            null
        } ?: return failed("$notSaved: your signer didn't answer")
        // Only the list of the account it was fetched for, whatever the signer did.
        if (!event.pubkey.equals(author, ignoreCase = true)) {
            Log.w(TAG, "kind 10000 signed as ${event.pubkey.take(8)}, list is ${author.take(8)}'s; not published")
            return failed(switched)
        }
        postEvent(event) { outcome ->
            val out = (add + unpublished).toSet()
            if (outcome != BroadcastTally.Outcome.ACCEPTED) onRefused(failed("$notSaved: no relay accepted it. Try again later."))
            else if (out.isNotEmpty()) configStore.update {
                it.copy(unpublishedBlocksPerAccount = UnpublishedBlocks.without(it, account, out))
            }
        }
        // This device's blocks become the published list, so people another
        // app blocked show as blocked here too.
        applyMuteList(author, event.id, event.tags, event.content, event.createdAt)
        return null
    }

    /** Who was publicly blocked in [before] and no longer is. */
    private fun NostrService.unblockedSince(before: com.nostrvault.relay.HavenConfig, account: String): Set<String> =
        before.publicBlockedFor(account).toSet() - configStore.config.value.publicBlockedFor(account).toSet()

    /**
     * Publishes [kind] for [author] built by [build] from the newest
     * published one (null when there is none). Skips when not every one of
     * the account's own relays answered, or none was found and not every relay
     * answered, since publishing then could overwrite a list this device never saw.
     */
    internal fun NostrService.publishMergedList(
        kind: Int,
        author: String,
        forceOwner: Boolean,
        extraRelays: () -> List<String> = { emptyList() },
        onPosted: () -> Unit = {},
        onRefused: (String) -> Unit = {},
        onSigned: (NostrEvent) -> Unit = {},
        onUnchanged: (base: NostrEvent?) -> Unit = {},
        onNotSigned: () -> Unit = {},
        build: suspend (NostrEvent?) -> Pair<List<List<String>>, String>?,
    ) {
        if (author.isBlank()) return
        // An active-account list is locked before the lookup, which can wait 6 s: a switch in that time would
        // otherwise sign this account's list with the key of the account switched to (as publishMuteListChangeImpl).
        val lock = if (forceOwner) null else lockPostingAccount()
        if (lock != null && !lock.hex.equals(author, ignoreCase = true)) {
            Log.w(TAG, "kind $kind: active account is not ${author.take(8)}; not published")
            onRefused(PostingAccount.MESSAGE)
            return
        }
        scope.launch(Dispatchers.IO) {
            val own = ownListRelays(author)
            val lookup = runCatching {
                lookupNewestReplaceable(kind, author, (own + configStore.config.value.readRelays.take(3)).distinct())
            }.getOrElse { NostrService.ReplaceableLookup(null, 0, 0) }
            // Only the account's own relays say whether the list is known (Logen 2026-11-01), and one relay saying
            // "none" is not "you have none" (Logen 2026-10-31): with no copy found, every relay asked must have answered.
            val base = when (val b = ListMerge.editBase(lookup, null, own)) {
                is ListMerge.EditBase.Found -> b.event
                ListMerge.EditBase.None -> null
                is ListMerge.EditBase.Unknown -> {
                    Log.w(TAG, "kind $kind: ${b.why} (${lookup.answered}/${lookup.asked} answered, ${own.size} own); not published")
                    onRefused(b.why)
                    return@launch
                }
            }
            val (tags, content) = build(base) ?: run {
                Log.w(TAG, "kind $kind: nothing that may be published; not published")
                onUnchanged(base)
                return@launch
            }
            val extra = extraRelays()
            val event = try {
                signEventAsync(
                    kind = kind, content = content, tags = tags, forceOwner = forceOwner, lockedTo = lock,
                    notBefore = ListMerge.notBefore(base),
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: PostingAccount.AccountChangedException) {
                onRefused(PostingAccount.MESSAGE)
                return@launch
            } catch (e: Exception) {
                Log.e(TAG, "kind $kind not signed: ${e.message}")
                null
            } ?: run {
                onNotSigned()
                return@launch
            }
            // Only the list of the account it was fetched for, whatever the signer did, for every caller.
            if (!event.pubkey.equals(author, ignoreCase = true)) {
                Log.w(TAG, "kind $kind signed as ${event.pubkey.take(8)}, list is ${author.take(8)}'s; not published")
                onRefused(PostingAccount.MESSAGE)
                return@launch
            }
            postEvent(event)
            extra.forEach { fireAndForgetPublish(event, it) }
            onSigned(event)
            onPosted()
        }
    }

    /**
     * Adds ([on]) or removes one bookmark on [author]'s kind 10003, built on the newest list the account's own
     * relays agree on ([publishMergedList]): every other tag and the encrypted private part go back as they were.
     * Nothing is signed when the list already says so. Twin of iOS NostrService.publishBookmark.
     */
    internal suspend fun NostrService.publishBookmarkImpl(
        entry: BookmarkList.Entry,
        on: Boolean,
        author: String,
        forceOwner: Boolean,
    ): BookmarkList.Publish {
        val done = CompletableDeferred<BookmarkList.Publish>()
        if (author.isBlank()) return BookmarkList.Publish.Failed(null)
        publishMergedList(
            BookmarkList.KIND, author, forceOwner,
            onRefused = { done.complete(BookmarkList.Publish.Failed(it)) },
            onSigned = { done.complete(BookmarkList.Publish.Saved(it)) },
            onUnchanged = { done.complete(BookmarkList.Publish.Unchanged(it)) },
            onNotSigned = { done.complete(BookmarkList.Publish.Failed(null)) },
        ) { published ->
            val tags = published?.tags.orEmpty()
            val next = BookmarkList.toggled(tags, entry, on)
            if (next == tags) null else next to (published?.content ?: "")
        }
        return withTimeoutOrNull(60_000) { done.await() } ?: BookmarkList.Publish.Failed(null)
    }

    /**
     * Publishes [kind] for the owner: [local] as [name] tags, plus the
     * entries other clients added. An entry counts as added elsewhere when
     * it is published but was not in what this device last published (the
     * base kept in [ListMerge.Bases]), so a local removal still removes it.
     */
    private fun NostrService.publishOwnerEntryList(
        kind: Int,
        name: String,
        local: List<String>,
        extraRelays: () -> List<String> = { emptyList() },
        publishedFirst: Boolean = false,
        onPosted: () -> Unit = {},
        onRefused: (String) -> Unit = {},
        onUnchanged: () -> Unit = {},
        keepAlso: (String) -> Boolean = { false },
        dropAlso: (String) -> Boolean = { false },
        adjust: (tags: List<List<String>>, published: List<List<String>>) -> List<List<String>>? = { tags, _ -> tags },
    ) {
        val owner = ownerHexPubkey
        val bases = configStore.config.value.appSupportDir?.let { ListMerge.Bases(java.io.File(it, ListMerge.BASES_FILE)) }
        val baseKey = "$kind:$owner"
        publishMergedList(kind, owner, forceOwner = true, extraRelays = extraRelays, onPosted = onPosted, onRefused = onRefused,
            onUnchanged = { onUnchanged() }, onNotSigned = { onRefused("It wasn't signed. Try again.") }) { published ->
            val base = bases?.get(baseKey)?.map(ListMerge::key)?.toSet()
            val keep = { value: String -> keepAlso(value) || (!dropAlso(value) && (base == null || ListMerge.key(value) !in base)) }
            val tags = if (publishedFirst) {
                ListMerge.tagsPublishedFirst(name, local, published?.tags.orEmpty(), keep)
            } else {
                ListMerge.tags(name, local, published?.tags.orEmpty(), keep)
            }
            // Null: [adjust] refused the list. Nothing goes out, so the base stays what was last published.
            val adjusted = adjust(tags, published?.tags.orEmpty()) ?: return@publishMergedList null
            bases?.put(baseKey, local)
            adjusted to published?.content.orEmpty()
        }
    }


    /**
     * Looks up the owner's newest relay list (kind 10002) and adopts it as
     * the read and write relays (see [adoptOwnerRelayList]). For launch and
     * setup, where nothing may have fetched it yet. Never publishes.
     */
    internal fun NostrService.adoptPublishedRelayListImpl() {
        scope.launch(Dispatchers.IO) {
            runCatching {
                val owner = ownerHexPubkey
                if (owner.isBlank()) return@runCatching
                val lookup = lookupNewestReplaceable(10002, owner, relayListLookupRelays())
                lookup.event?.let { parseRelayListEvent(owner, it.tags, it.createdAt) }
            }.onFailure { Log.w(TAG, "Relay list sync failed: ${it.message}") }
            // The active added account's own list, into its own copy (#3939): parseRelayListEvent adopts it.
            runCatching {
                val (hex, _) = activeAddedAccount() ?: return@runCatching
                val lookup = lookupNewestReplaceable(10002, hex, relayListLookupRelays(hex))
                lookup.event?.let { parseRelayListEvent(hex, it.tags, it.createdAt) }
            }.onFailure { Log.w(TAG, "Account relay list sync failed: ${it.message}") }
        }
    }

    /** Runs [syncOwnerDMInboxList] off the main thread: adopts a newer published 10050, never publishes. */
    internal fun NostrService.adoptPublishedDMRelayListImpl() {
        scope.launch(Dispatchers.IO) {
            runCatching { syncOwnerDMInboxList() }
                .onFailure { Log.w(TAG, "DM inbox sync failed: ${it.message}") }
            runCatching { activeAddedAccount()?.let { (hex, npub) -> syncAccountDMInboxList(hex, npub) } }
                .onFailure { Log.w(TAG, "Account DM inbox sync failed: ${it.message}") }
        }
    }

    /**
     * The owner saved a new Haven relay address: on the published DM inbox
     * list, [oldInbox] becomes [newInbox] and every other entry stays as
     * published. Nothing goes out when no list was found or the indexers
     * didn't both answer, so the app's defaults never reach it and a lagging
     * relay's older copy is never re-signed over a newer one (Tron, #1386).
     */
    internal fun NostrService.publishOwnerDMInboxMoveImpl(oldInbox: String, newInbox: String) {
        val owner = ownerHexPubkey
        if (owner.isBlank()) return
        scope.launch(Dispatchers.IO) {
            val config = configStore.config.value
            val ask = (config.dmInboxRelays + config.writeRelays + com.nostrvault.relay.RelayDraft.INDEXERS)
                .filterNot(::isLoopbackRelay).distinctBy(com.nostrvault.relay.RelayMatrix::key)
            val lookup = runCatching { lookupNewestReplaceable(10050, owner, ask) }.getOrNull()
            val event = lookup?.event?.takeIf { com.nostrvault.relay.RelayDraft.known(true, lookup.answeredBy, lookup.ahead) } ?: run {
                Log.w(TAG, "DM inbox move: no settled published list; not published")
                return@launch
            }
            val tags = ListMerge.edit("relay", event.tags, listOfNotNull(newInbox.ifBlank { null }), listOfNotNull(oldInbox.ifBlank { null }))
            if (tags == event.tags) return@launch
            configStore.update { it.copy(dmRelaysUpdatedAt = System.currentTimeMillis() / 1000, dmRelaysHeldAt = null) }
            signAndPost(kind = 10050, content = "", tags = tags, forceOwner = true, notBefore = ListMerge.notBefore(event))
        }
    }

    /**
     * NIP-51: publishes the owner's blocked relay list (kind 10006), the relays
     * set to Never connect. An empty list is published too, so unblocking the
     * last relay clears it.
     */
    internal fun NostrService.publishBlockedRelayListImpl() {
        val relays = configStore.config.value.blockedRelays.map(DMInbox::normalizedRelayURL)
        publishOwnerEntryList(10006, "relay", relays)
    }

    /**
     * [removed]: the typed servers this Save took off, dropped even when this device never published them itself.
     * [clearing]: that Save removed the last one, so an empty list may go out ([ServerListTags]).
     */
    internal fun NostrService.publishServerListImpl(
        dropMesh: Collection<String> = emptyList(),
        onRefused: (String) -> Unit = {},
        onPosted: () -> Unit = {},
        removed: Collection<String> = emptyList(),
        clearing: Boolean = false,
    ) {
        val config = configStore.config.value
        val mirrors = config.activeBlossomMirrors
        // Only what the owner chose on Media Servers changes the mesh entries (Logen 2026-11-08).
        val add = config.serverListAddMesh
        val drop = (dropMesh + config.serverListDropMesh).distinct()
        if (mirrors.isEmpty() && add.isEmpty() && drop.isEmpty() && !clearing) {
            onRefused(ServerListRelays.NOTHING_TO_LIST)
            return
        }
        // Every write relay the owner's 10002 names, and purplepag.es, not only this phone's broadcast
        // list: readers look a 10063 up on the author's write relays (Logen 2026-10-22: each list landed
        // on one relay). The owner's list, never an added account's while it is active (#3939).
        val extraRelays = {
            ServerListRelays.extra(_outboxRelays.value[ownerHexPubkey], config.blastrRelaysForAccount(config.ownerNpub))
        }
        // Their published order stays first (BUD-03: the first server is their default); a server
        // only this device has goes after it.
        // Cleared only once the list went out, so a Save that published nothing keeps them for the next one.
        // The vaults an empty list had to leave out wait here for the next public server.
        var waiting = emptyList<String>()
        val cleared = {
            configStore.update { it.copy(serverListAddMesh = it.serverListAddMesh - add.toSet() + waiting, serverListDropMesh = it.serverListDropMesh - drop.toSet()) }
            fetchServerList(ownerHexPubkey)
            onPosted()
        }
        // A desktop Vault's entry is its media switch's (Desktop Vaults P7, §2.4): a Save neither adds nor drops it.
        val vaultHosts = config.desktopVaultsInEffect.mapNotNull { it.hostKey }.toSet()
        val isVault = { url: String -> com.nostrvault.relay.DesktopVaultsLists.hostKey(url) in vaultHosts }
        val removedKeys = removed.map(ListMerge::key).toSet()
        publishOwnerEntryList(10063, "server", mirrors.filterNot(isVault), extraRelays, publishedFirst = true, onPosted = cleared, onRefused = onRefused, onUnchanged = { onRefused(if (clearing) ServerListRelays.NOTHING_TO_CLEAR else ServerListRelays.NOTHING_TO_LIST) }, keepAlso = isVault,
            dropAlso = { ListMerge.key(it) in removedKeys }) { tags, published ->
            val next = ServerListTags.next(tags, published, add, drop, clearing) ?: return@publishOwnerEntryList null
            waiting = next.waitingMesh - config.desktopVaultMeshNpubs.toSet()
            next.tags
        }
    }

/** Where a 10063 goes besides the broadcast relays. Pure for the tests. */
internal object ServerListRelays {
    const val INDEX_RELAY = "wss://purplepag.es"

    /** An empty list goes out only when the owner removes the last server ([ServerListTags]); else the old one stays up. */
    const val NOTHING_TO_LIST = "Your public list needs at least one public media server, so it stays as it was."
    const val NOTHING_TO_CLEAR = "Your public list has no media servers on it already."

    /**
     * The owner's published 10002 write relays and purplepag.es, minus what the broadcast already
     * reaches ([broadcast]) and loopback addresses; compared without case or a trailing slash.
     */
    fun extra(publishedWrite: List<String>?, broadcast: List<String>): List<String> {
        fun key(url: String) = url.trim().trimEnd('/').lowercase()
        val sent = broadcast.map(::key).toMutableSet()
        return (publishedWrite.orEmpty() + INDEX_RELAY)
            .filter { it.startsWith("wss://") || it.startsWith("ws://") }
            .filter { !NostrService.isLoopbackRelay(it) }
            .filter { sent.add(key(it)) }
    }
}

/**
 * Merging this device's entries into a list published by any client. NIP-51
 * lists are replaceable, so publishing only what this device holds deletes
 * everything another client added.
 */
/** [urls] as own relays: network relays only (no loopback), each once. Pure for the tests. */
internal fun ownRelaysOf(urls: List<String>): List<String> = urls.map { it.trim() }
    .filter { (it.startsWith("wss://") || it.startsWith("ws://")) && !NostrService.isLoopbackRelay(it) }
    .distinctBy(com.nostrvault.relay.RelayMatrix::key)

internal object ListMerge {
    const val BASES_FILE = "list_publish_bases.json"

    /** Compares entries regardless of case, padding and a trailing slash. */
    fun key(value: String): String = value.trim().trimEnd('/').lowercase()

    /**
     * [local] as `[name, value]` tags, then the [published] tags kept: every
     * tag of another name, and a [name] tag that is not local when
     * [keepPublished] says so.
     */
    fun tags(
        name: String,
        local: List<String>,
        published: List<List<String>>,
        keepPublished: (String) -> Boolean,
    ): List<List<String>> {
        val seen = HashSet<String>()
        val mine = local.filter { it.isNotBlank() && seen.add(key(it)) }.map { listOf(name, it) }
        val kept = published.filter { tag ->
            when {
                tag.isEmpty() -> false
                tag[0] != name -> true
                else -> tag.size >= 2 && keepPublished(tag[1]) && seen.add(key(tag[1]))
            }
        }
        return mine + kept
    }

    /**
     * The [published] tags first, in their order: every tag of another name,
     * a [name] tag that is [local], and one that is not when [keepPublished]
     * says so. Then the [local] entries not already there, in order. For a
     * list whose first entry means something (a 10063's default server), so
     * a device's own order never moves the owner's.
     */
    fun tagsPublishedFirst(
        name: String,
        local: List<String>,
        published: List<List<String>>,
        keepPublished: (String) -> Boolean,
    ): List<List<String>> {
        val localKeys = local.filter { it.isNotBlank() }.map(::key).toSet()
        val seen = HashSet<String>()
        val kept = published.filter { tag ->
            when {
                tag.isEmpty() -> false
                tag[0] != name -> true
                else -> tag.size >= 2 && tag[1].isNotBlank() &&
                    (key(tag[1]) in localKeys || keepPublished(tag[1])) && seen.add(key(tag[1]))
            }
        }
        val mine = local.filter { it.isNotBlank() && seen.add(key(it)) }.map { listOf(name, it) }
        return kept + mine
    }

    /**
     * A block or unblock on a list other clients edit too: every [base] tag
     * kept as it is, the [name] tags for [remove] taken out, and [add] put at
     * the end unless already there. Replacing the whole [name] part with this
     * device's entries dropped people another app had just added.
     */
    fun edit(name: String, base: List<List<String>>, add: List<String>, remove: List<String>): List<List<String>> {
        val removed = remove.map(::key).toSet()
        val out = base.filterNot { it.size >= 2 && it[0] == name && key(it[1]) in removed }.toMutableList()
        val present = out.filter { it.size >= 2 && it[0] == name }.map { key(it[1]) }.toMutableSet()
        for (value in add) {
            if (value.isNotBlank() && key(value) !in removed && present.add(key(value))) out += listOf(name, value)
        }
        return out
    }

    /**
     * The private part of a kind 10000 with people taken out: the decrypted
     * [plaintext] without the "p" entries for [remove] (hex), as JSON again.
     * Null when no one in [remove] is in it, or when it is not exactly a JSON
     * array of string arrays: writing it back would then lose what it holds.
     */
    fun privateRemoved(plaintext: String, remove: List<String>): String? {
        val array = runCatching { Json.parseToJsonElement(plaintext) as? JsonArray }.getOrNull() ?: return null
        val tags = array.map { item ->
            val tag = item as? JsonArray ?: return null
            tag.map { value -> (value as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null }
        }
        val edited = edit("p", tags, emptyList(), remove)
        if (edited.size == tags.size) return null
        return JsonArray(edited.map { tag -> JsonArray(tag.map(::JsonPrimitive)) }).toString()
    }

    /** What an unblock leaves in the encrypted content. */
    sealed interface PrivateEdit {
        data class Done(val content: String) : PrivateEdit
        /**
         * The person may be in the private part but it couldn't be rewritten
         * and checked: publishing would leave them blocked, or lose the part.
         */
        data object Failed : PrivateEdit
    }

    /**
     * [content] with [remove] (hex) taken out of its encrypted "p" entries,
     * encrypted again with the scheme it came in: NIP-04 when it has "?iv=",
     * else NIP-44. [decrypt] and [encrypt] take the text and whether it is
     * NIP-04, and return null when this device can't. Unchanged only when no
     * one in [remove] is in it, or when it can't be opened and [knownPrivate]
     * (this device holds one of them as a private block) is false. The new
     * content is opened again with [decrypt] and must give back the edited
     * part in the same scheme, so a signer that echoes the plaintext or uses
     * another key or account never gets published.
     */
    suspend fun removingPrivate(
        content: String,
        remove: List<String>,
        knownPrivate: Boolean,
        decrypt: suspend (String, Boolean) -> String?,
        encrypt: suspend (String, Boolean) -> String?,
    ): PrivateEdit {
        val ciphertext = content.trim()
        if (remove.isEmpty() || ciphertext.isEmpty()) return PrivateEdit.Done(content)
        val nip04 = MuteList.isNip04(ciphertext)
        val plaintext = attempt { decrypt(ciphertext, nip04) }
            ?: return if (knownPrivate) PrivateEdit.Failed else PrivateEdit.Done(content)
        val edited = privateRemoved(plaintext, remove) ?: run {
            // What reading the list back sees: if it still has them,
            // publishing this content blocks them again.
            val read = MuteList.privateTags(plaintext).orEmpty()
            return if (edit("p", read, emptyList(), remove).size < read.size) PrivateEdit.Failed else PrivateEdit.Done(content)
        }
        val encrypted = attempt { encrypt(edited, nip04) }
        if (encrypted.isNullOrBlank() || MuteList.isNip04(encrypted) != nip04) return PrivateEdit.Failed
        return if (attempt { decrypt(encrypted, nip04) } == edited) PrivateEdit.Done(encrypted) else PrivateEdit.Failed
    }

    /** [block]'s result, or null when it throws; cancellation still cancels. */
    private suspend fun attempt(block: suspend () -> String?): String? = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        null
    }

    /** What an edit builds on. */
    sealed interface EditBase {
        /** The newest list, published or already held here. */
        data class Found(val event: NostrEvent) : EditBase
        /** Every relay answered and none has a list. */
        data object None : EditBase
        /** Not known: publishing could replace a list this device never saw. [why] is what to tell the person. */
        data class Unknown(val why: String = NOT_ANSWERED) : EditBase
    }

    /**
     * A copy dated this far ahead of now (seconds) is skipped, as on the web (follows.js MAX_SKEW): signed at now,
     * the edit would be older than it, relays would keep it, and the change would be lost.
     */
    const val MAX_SKEW = 900L

    /** Said when the account has no relay list (kind 10002), so it has no relays of its own to ask. */
    const val NO_RELAY_LIST = "You have no relay list yet, so your newest list can't be checked. " +
        "Nothing was changed. Add your relays in Settings > Relays first."
    const val NOT_ANSWERED = "Your relays didn't answer, so your newest list isn't known. Nothing was changed. Try again in a moment."

    /**
     * Whether a user list (every kind but 10002 itself) is known, counting only the account's [own] relays: the ones
     * its kind 10002 names, never the app's defaults (Logen 2026-11-01, as web listKnown and iOS editBase). With no
     * own relays nothing is known. A found copy counts once more than half of the own relays answered and at least
     * two relays answered in all ([ownMajority]); the copy is the newest among those that answered. "None" needs every
     * own relay to answer and no copy skipped for being dated ahead ([ahead]): with no base there is nothing to check a
     * first list against. One own relay sending an old copy used to be enough, and the edit dropped what a slower own
     * relay held from other apps (list-wipe audit 2026-11-02); every relay, then most of them (Logen 2026-11-02 13:21Z).
     * Same rule as iOS ListMerge.editBase.
     * Null: known. Otherwise what to tell the person.
     */
    fun unknownWhy(own: Collection<String>, answeredBy: Collection<String>, found: Boolean, ahead: Boolean = false): String? {
        val mine = own.map(::relayKey).toSet()
        if (mine.isEmpty()) return NO_RELAY_LIST
        val answered = answeredBy.map(::relayKey).toSet().count { it in mine }
        val known = if (found) ownMajority(answered, mine.size, answeredBy.map(::relayKey).toSet().size)
        else !ahead && answered >= mine.size
        return if (known) null else NOT_ANSWERED
    }

    /**
     * Whether enough relays answered to edit a found list: more than half of the account's [own] relays
     * ([ownAnswered] of them), and at least two relays in all ([answered], every relay asked). A single answer, or
     * none, never is (Logen 2026-11-02 13:21Z); one own relay plus an indexer is. Same as iOS ListMerge.ownMajority
     * and web follows.js ownMajority.
     */
    fun ownMajority(ownAnswered: Int, own: Int, answered: Int): Boolean = own > 0 && ownAnswered * 2 > own && answered >= 2

    /** The earliest created_at an edit built on [base] may carry: one second after it, so it replaces it (iOS notBefore). */
    fun notBefore(base: NostrEvent?): Long = base?.createdAt?.plus(1) ?: 0

    /** Whether [createdAt] is not too far ahead of [now] to edit on ([MAX_SKEW]). */
    fun notAhead(createdAt: Long, now: Long = System.currentTimeMillis() / 1000): Boolean = createdAt < now + MAX_SKEW

    /**
     * The newest of the list the relays returned and the one this device already [held], for the account's [own]
     * relays ([unknownWhy]). A copy dated [MAX_SKEW] or more ahead is never the base. "None" also needs every relay
     * asked to have answered ([NostrService.ReplaceableLookup.confirmedNone]).
     */
    fun editBase(lookup: NostrService.ReplaceableLookup, held: NostrEvent?, own: Collection<String>, now: Long = System.currentTimeMillis() / 1000): EditBase {
        val newest = listOfNotNull(lookup.event, held).filter { notAhead(it.createdAt, now) }.maxByOrNull { it.createdAt }
        unknownWhy(own, lookup.answeredBy, newest != null, lookup.ahead)?.let { return EditBase.Unknown(it) }
        return when {
            newest != null -> EditBase.Found(newest)
            lookup.confirmedNone -> EditBase.None
            else -> EditBase.Unknown()
        }
    }

    private fun relayKey(url: String): String = url.trim().lowercase().trimEnd('/')

    /**
     * What this device last published per list, so the next publish can tell
     * an entry another client added from one removed here. A list with no
     * base yet (the first publish after this shipped) keeps every published
     * entry: a removal made in that one publish stays on the published list,
     * which only other clients read, rather than another client's entries
     * being wiped.
     */
    class Bases(private val file: java.io.File) {
        private val json = Json { ignoreUnknownKeys = true }
        private val serializer = kotlinx.serialization.serializer<Map<String, List<String>>>()

        fun get(key: String): List<String>? = synchronized(Bases::class) { read()[key] }

        fun put(key: String, entries: List<String>) = synchronized(Bases::class) {
            runCatching { file.writeText(json.encodeToString(serializer, read() + (key to entries))) }
                .onFailure { Log.w(TAG, "list base not saved: ${it.message}") }
            Unit
        }

        private fun read(): Map<String, List<String>> =
            runCatching { json.decodeFromString(serializer, file.readText()) }.getOrDefault(emptyMap())
    }
}
