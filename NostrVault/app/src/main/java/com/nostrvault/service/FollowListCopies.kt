package com.nostrvault.service

import com.nostrvault.data.model.FollowingSnapshot

/**
 * The follow lists kept outside the vault, as versions the List backups screens show and restore like any other: the
 * copies this phone saved ([FollowingBackupService]) and what Scan Relays finds ([FollowListScan]). Both can hold a
 * list the vault never had. Twin of iOS `FollowListCopies.swift`.
 */
object FollowListCopies {
    /** The follow list among the lists of List backups. */
    val key = ListHistory.Key(3, "")

    private const val COPY_ID = "copy-"

    /** The lists to show a row for: the follows always, since copies can be here while the vault has none or doesn't answer. */
    fun keys(kept: Collection<ListHistory.Key>): List<ListHistory.Key> = (kept.toSet() + key).sorted()

    /**
     * One saved copy, as a version of [pubkey]'s list: the account whose file it came from, so it can't be restored to
     * another. Dated by the list itself; a copy from before that was recorded, by when it was saved. A `p` tag that
     * names nobody (older builds wrote those) is left out.
     */
    fun version(copy: FollowingSnapshot, pubkey: String) = ListVersion(
        id = COPY_ID + copy.id,
        pubkey = pubkey,
        kind = 3,
        createdAt = copy.contactListCreatedAt ?: (copy.capturedAt / 1000),
        tags = copy.pTags.ifEmpty { copy.pubkeys.map { listOf("p", it) } }
            .filter { it.firstOrNull() != "p" || ContactManager.isFollowTag(it) },
        content = copy.contactListContent,
    )

    private const val LAST_REAL_ID = "last-real"

    /** The last real list under a refused one ([RefusedLists.lastReal]), which may be saved nowhere else. */
    fun lastReal(list: ContactManager.ListCopy) = ListVersion(LAST_REAL_ID, list.owner, 3, list.createdAt, list.tags, list.content)

    /** The id [FollowingBackupService] knows [version] by, or null when it isn't one of this phone's copies. */
    fun copyId(version: ListVersion): String? = version.id.takeIf { it.startsWith(COPY_ID) }?.removePrefix(COPY_ID)

    /**
     * What a restore of [old] over [current] signs. A copy saved when the list was loaded holds only its people, so the
     * list's other tags (hashtags and such) stay as they are now; a whole signed version is taken as it is.
     */
    fun restoring(old: ListVersion, current: ListVersion?): ListVersion =
        if (copyId(old) == null || current == null) old
        else old.copy(tags = old.tags + current.tags.filter { it.isNotEmpty() && it[0] != "p" && it !in old.tags })

    /**
     * The newest of the [known] lists, when a restore of [old] would leave it behind unseen: newer than both [old] and
     * the list the vault and relays gave ([current]), with other people on it than either. The feed reads other relays
     * than a restore asks, so this phone can know a list they don't.
     */
    fun newerThanFound(known: List<ListVersion>, old: ListVersion, current: ListVersion?): ListVersion? {
        val newest = known.maxByOrNull { it.createdAt } ?: return null
        if (newest.createdAt <= maxOf(old.createdAt, current?.createdAt ?: Long.MIN_VALUE)) return null
        return newest.takeIf { n -> listOfNotNull(old, current).none { people(it) == people(n) } }
    }

    /**
     * Whether [here], the last real list under a refused one, is newer than the one [found] and has something that one
     * doesn't: another list would replace it unseen. Not when [old], the one to restore, is that very list.
     */
    fun onlyHere(here: ContactManager.ListCopy, old: ListVersion, found: NostrEvent?): Boolean =
        here.createdAt > (found?.createdAt ?: 0L) && old.tags.toSet() != here.tags.toSet() && found?.tags?.containsAll(here.tags) != true

    /** Said for [onlyHere]. A follow builds on that list and publishes it, but one of someone already on it has nothing to sign. */
    fun onlyHereLine(here: ContactManager.ListCopy): String {
        val people = ContactManager.parseContactList(here.tags).pubkeys.size
        return "Your newest follow list (${if (people == 1) "1 person" else "$people people"}) isn't on your relays or in your vault any more, so it " +
            "couldn't be kept first. Nothing was changed. This app still has it: follow someone new, or unfollow someone, to publish it again. Then try again."
    }

    private fun people(v: ListVersion): Set<String> = v.tags.filter(ContactManager::isFollowTag).mapTo(mutableSetOf()) { it[1] }

    /** Said before the tap for [newerThanFound]. */
    fun newerLine(newer: ListVersion, count: String, date: String): String =
        if (copyId(newer) != null) {
            "This device has a newer copy of your follows, from $date: $count. It wasn't found in your vault or on your " +
                "relays, so the changes below don't count it. A restore replaces that list too; the copy stays under Saved on this device."
        } else if (newer.id == LAST_REAL_ID) {
            "This app still has newer follows, from $date: $count. They weren't found in your vault or on your relays, so the " +
                "changes below don't count them. A restore replaces that list too."
        } else {
            "Scan Relays found newer follows, from $date: $count. The relay that has them didn't answer now, so the " +
                "changes below don't count them. A restore replaces that list too, and your vault may not have a copy of it."
        }

    /** Said once restored. Only a list that was found is in the vault. */
    fun restoredLine(replacedAList: Boolean): String =
        if (replacedAList) "Restored. Your vault still keeps the list it replaced." else "Restored."

    /** A restored follow list no relay took: the screen keeps the list from before (Android hunt 2026-12-22, bug 10). */
    const val NOT_TAKEN =
        "Couldn't restore your follows: every relay refused the list, so the app still shows the follows you had. " +
            "Your vault kept the restored list. Check your relays in Settings › Relays, then restore it again."

    /** [NOT_TAKEN] for a nuclear unfollow. */
    const val UNFOLLOW_NOT_TAKEN =
        "Couldn't unfollow them: every relay refused your new follow list, so nothing has changed and you still follow them. " +
            "Check your relays in Settings › Relays, then try again."

    /** [NOT_TAKEN] for a merge. */
    const val MERGE_NOT_TAKEN =
        "Couldn't save the merge: every relay refused the list, so nothing has changed and the app still shows the follows you had. " +
            "Check your relays in Settings › Relays, then try again."

    /** Undo after a nuclear unfollow, with a newer list only this phone knows of ([newerThanFound]). */
    const val UNDO_NEWER =
        "This device has a newer copy of your follows that isn't in your vault or on your relays. Undo would replace it, " +
            "so nothing was changed. Open Settings › List backups › Follows to compare them and restore the one you want."

    const val CHANGED_HERE =
        "Your follows changed on this phone while this was open. Nothing was changed; look again and retry."

    /** What a finished scan says: how many lists it found, how many the vault keeps already, and whether every relay answered. */
    fun scanSummary(found: Int, held: Int, answered: Int, asked: Int): String {
        if (asked == 0) return "There are no relays to ask."
        val lists = if (found == 1) "1 follow list" else "$found follow lists"
        val text = when {
            found == 0 -> "No follow lists found."
            held == found -> "Found $lists, already in your vault."
            held > 0 -> "Found $lists, $held already in your vault."
            else -> "Found $lists."
        }
        return if (answered < asked) "$text ${asked - answered} of $asked relays didn't answer." else text
    }
}
