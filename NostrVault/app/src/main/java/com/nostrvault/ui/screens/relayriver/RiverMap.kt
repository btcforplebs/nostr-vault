package com.nostrvault.ui.screens.relayriver

import androidx.compose.runtime.Immutable
import androidx.compose.ui.graphics.vector.ImageVector
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.service.groups.RelayChats

/**
 * What the relay river shows, worked out from what this phone already knows:
 * the account's relay lists, its follows' published relay lists, its own
 * devices and its group relays. Nothing here asks a relay anything, and nothing is
 * made up: a relay no one lists is not on the river. iOS `RiverMap`.
 */
@Immutable
data class RiverMap(
    val sources: List<Source> = emptyList(),
    val outlets: List<Outlet> = emptyList(),
    /** In the order of the row on top of Messages. */
    val groupRelays: List<GroupRelay> = emptyList(),
    /** This phone first; the rest are the account's own paired devices. */
    val devices: List<Device> = emptyList(),
    /** Relays the follows post to in all, drawn or not. */
    val relaysKnown: Int = 0,
) {
    /** A relay notes come in from, at the top. */
    data class Source(
        val id: String,
        val name: String,
        /** The follows who post there, by their published lists. */
        val people: List<String>,
        /** This phone reads it now: a read relay, or picked for follows who post there. */
        val reading: Boolean,
        /** The account's direct messages arrive there. */
        val messages: Boolean,
        /** The account posts there too: it is also an [Outlet]. */
        val postsHere: Boolean = false,
        /** False while the engine picks the follows' relays itself: whether it reads this one isn't known here. */
        val readingKnown: Boolean = true,
        /** On one of the account's own lists; the rest are read only for people it follows, if at all. */
        val mine: Boolean = false,
    ) {
        /** It has a stream; the rest are the faint dots around the river. */
        val flows: Boolean get() = reading || messages
    }

    /** A relay the account's posts go out to, at the bottom. */
    data class Outlet(
        val id: String,
        val name: String,
        /** The follows who read there, by their published lists. */
        val people: List<String>,
        /** This phone reads it too: it is also a [Source] with a stream. */
        val readsHere: Boolean,
    )

    /** A relay the account has groups on: one of the row on top of Messages. */
    data class GroupRelay(
        val id: String,
        val name: String,
        val host: String,
        /** The account's groups there, in Messages' order. */
        val groups: List<Group>,
        /** Everyone in them, each counted once. */
        val people: List<String>,
    ) {
        data class Group(
            val id: String,
            val name: String,
            /** Null until the relay says who is in it (it may hide that). */
            val people: Int?,
            val ref: GroupRef,
        )

        companion object {
            /** [members] is who is in a group, null while unknown; [shown] is Clean mode. */
            fun of(relay: RelayChats, members: (GroupRef) -> List<String>?, shown: (String) -> String = { it }): GroupRelay {
                val everyone = sortedSetOf<String>()
                val groups = relay.chats.distinctBy { it.ref.canonicalId }.map { chat ->
                    val people = members(chat.ref)?.toSet()
                    everyone += people.orEmpty()
                    Group(chat.ref.canonicalId, shown(chat.name), people?.size, chat.ref)
                }
                return GroupRelay(relay.url, shown(relay.name), GroupRef(relay.url, "").host, groups, everyone.toList())
            }
        }
    }

    data class Device(
        val id: String,
        val name: String,
        val icon: ImageVector,
        /** "Connected", "Last seen 2 h ago", in Vault Mesh's words. */
        val status: String,
        val inReach: Boolean,
    )

    data class Lists(
        val read: List<String> = emptyList(),
        val write: List<String> = emptyList(),
        val messages: List<String> = emptyList(),
        /** Extra relays the feed reads for follows (`FeedService.outboxPlan`). */
        val planned: List<String> = emptyList(),
        val blocked: List<String> = emptyList(),
        /** The account's own Vaults: they are devices here, not relays. */
        val own: List<String> = emptyList(),
        /** The engine reads the follows' relays itself, so [planned] can't say which. */
        val engineReadsFollows: Boolean = false,
    )

    data class Ends(val sources: List<Source>, val outlets: List<Outlet>, val known: Int)

    val summary: String
        get() = listOf(
            count(sources.count { it.flows }, "relay flows in", "relays flow in"),
            count(devices.size, "device", "devices"),
            count(groupRelays.size, "group relay", "group relays"),
            "your posts go out to " + count(outlets.size, "relay", "relays"),
        ).joinToString(", ")

    companion object {
        /** Most relays drawn at the top. Past it the least used go undrawn. */
        const val MAX_SOURCES = 160

        /** The two ends of the river. [posts] and [reads] are each person's published write and read relays. */
        fun ends(lists: Lists, follows: List<String>, posts: Map<String, List<String>>, reads: Map<String, List<String>>): Ends {
            val own = lists.own.mapTo(HashSet(), ::key)
            fun usable(urls: Collection<String>): LinkedHashSet<String> = urls.mapTo(LinkedHashSet(), ::key).apply {
                removeAll { it.isEmpty() || it in own || isThisDevice(it) || RelayBlocklist.isBlocked(it, lists.blocked) }
            }
            val read = usable(lists.read + lists.planned)
            val messages = usable(lists.messages)
            val ownRead = usable(lists.read)
            val write = usable(lists.write)
            val writers = people(follows, posts)
            val readers = people(follows, reads)

            val keys = usable(writers.keys.filter(RelayMatrix::isPublicRelay)) + read + messages
            val all = keys.map {
                Source(it, RelayMatrix.label(it), writers[it].orEmpty(), reading = it in read, messages = it in messages,
                    postsHere = it in write, readingKnown = !lists.engineReadsFollows,
                    mine = it in ownRead || it in messages || it in write)
            }.sortedWith(compareByDescending<Source> { it.flows }.thenByDescending { it.people.size }.thenBy { it.id })
            // Everything read is drawn, however long the list.
            val shown = maxOf(MAX_SOURCES, all.count { it.flows })
            val outlets = write.map { Outlet(it, RelayMatrix.label(it), readers[it].orEmpty(), readsHere = it in read) }
            return Ends(all.take(shown), outlets, all.size)
        }

        /** Relay to the follows who list it, sorted, each counted once. */
        private fun people(follows: List<String>, lists: Map<String, List<String>>): Map<String, List<String>> {
            val out = HashMap<String, MutableList<String>>()
            for (person in follows.toSortedSet()) {
                for (relay in lists[person].orEmpty().mapTo(HashSet(), ::key)) out.getOrPut(relay) { ArrayList() }.add(person)
            }
            return out
        }

        /** One spelling per relay, with a Vault's `?pulled=1` mark dropped. */
        fun key(url: String): String = RelayMatrix.key(url.substringBefore('?'))

        /** The app's own relay on this phone. */
        private fun isThisDevice(key: String): Boolean {
            val authority = key.substringAfter("://").substringBefore('/')
            if (authority.startsWith("[::1]")) return true
            val host = authority.substringBefore(':')
            return host == "localhost" || host.startsWith("127.")
        }

        // Words

        fun count(n: Int, one: String, many: String): String = "%,d %s".format(n, if (n == 1) one else many)

        fun line(s: Source): String = sentence(buildList {
            if (s.people.isNotEmpty()) add(count(s.people.size, "person you follow posts here", "people you follow post here"))
            if (s.messages) add("your messages arrive here")
            if (s.postsHere) add("you post here too")
            if (!s.flows && s.readingKnown) add("not read right now")
            if (isEmpty()) add("you read from here")
        })

        fun line(o: Outlet): String = sentence(buildList {
            add(if (o.readsHere) "You read and post here" else "You post here")
            if (o.people.isNotEmpty()) add(count(o.people.size, "person you follow reads here", "people you follow read here"))
        })

        fun line(g: GroupRelay): String =
            count(g.groups.size, "group", "groups") + if (g.name == g.host) "" else " on ${g.host}"

        private fun sentence(parts: List<String>): String = parts.joinToString(". ") { it.replaceFirstChar(Char::uppercase) }
    }
}
