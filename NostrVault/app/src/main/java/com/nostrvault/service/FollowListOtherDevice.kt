package com.nostrvault.service

/**
 * Whether one of the account's [own] relays has a real follow list, older by date than the last real one under a refused
 * list ([RefusedLists.lastReal]), that this phone never had: another device published it, maybe with a slow clock, and
 * going by the dates would drop who it added. Then the relays' list counts, not the one only this app still has.
 * An old copy of a list this phone saved ([accountKey]'s copies) is only a relay that is behind.
 */
internal fun FeedService.otherDeviceListOn(own: Collection<String>, lookup: NostrService.ReplaceableLookup, owner: String, accountKey: String): Boolean {
    val here = refusedLists.lastReal(owner) ?: return false
    val mine = own.map(ListMerge::key).toSet()
    val theirs = lookup.newestBy.filterKeys { ListMerge.key(it) in mine }.values
        .filter { ListMerge.notAhead(it.createdAt) && !refusedLists.isRefused(it.asListCopy()) }.maxByOrNull { it.createdAt } ?: return false
    if (theirs.createdAt >= here.createdAt) return false
    val people = ContactManager.parseContactList(theirs.tags).pubkeys.toSet()
    if (people == ContactManager.parseContactList(here.tags).pubkeys.toSet()) return false
    // A copy with the same people takes the date of the newest such list.
    return followingBackupService.snapshotsFor(accountKey).none { (it.contactListCreatedAt ?: 0L) >= theirs.createdAt && it.pubkeys.toSet() == people }
}
