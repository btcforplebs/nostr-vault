package com.nostrvault.service

import com.nostrvault.service.ContactManager.ListCopy
import java.util.concurrent.ConcurrentHashMap

/**
 * Follow lists signed here that every relay refused, each with the list it was built on. A refused one kept as "the
 * list we know" is newer than the real one, so the next follow was built on it and published it (Tron, #4130).
 */
internal class RefusedLists {
    private val builtOn = ConcurrentHashMap<ListCopy, ListCopy>()

    fun refused(list: ListCopy, base: ListCopy) { builtOn[list] = base }

    /** [known], or the list under it that wasn't refused: two edits in a row can both be. */
    fun settled(known: ListCopy?): ListCopy? {
        var list = known
        while (true) list = builtOn[list ?: return null] ?: return list
    }
}
