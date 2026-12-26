package com.nostrvault.data.model

import com.nostrvault.data.model.groups.GroupKinds
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.service.CustomEmoji
import com.nostrvault.service.CustomEmoji.Segment
import com.nostrvault.service.DMMessage
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Test

/** A message's custom emoji: kept with it, and a picture only when this device already has it. */
class MessageEmojiTest {
    private val cat = CustomEmoji("cat", "https://e.example/cat.png")
    private val dog = CustomEmoji("dog", "https://e.example/dog.png")
    private val tags = listOf(cat.tag(), dog.tag(), listOf("emoji", "bad name", "https://e.example/x.png"), listOf("emoji", "file", "file:///x.png"))
    private val json = Json { ignoreUnknownKeys = true }

    @Test fun onlyTheOnesInTheWordsAreKept() {
        assertEquals(listOf(cat), MessageEmoji.of("a :cat: here", tags))
        assertEquals(emptyList<CustomEmoji>(), MessageEmoji.of("no emoji: here", tags))
        assertEquals(emptyList<CustomEmoji>(), MessageEmoji.of(":file: :x:", tags))
        val many = (1..50).map { CustomEmoji("e$it", "https://e.example/$it.png") }
        assertEquals(30, MessageEmoji.of(many.joinToString(" ") { it.content }, many.map { it.tag() }).size)
    }

    @Test fun theyAreSavedWithTheMessageAndAnOldOneHasNone() {
        val message = DMMessage("1", ":cat:", 1, "a", false, emoji = listOf(cat))
        assertEquals(message, json.decodeFromString<DMMessage>(json.encodeToString(DMMessage.serializer(), message)))
        val old = """{"id":"1","content":":cat:","timestamp":1,"senderPubkey":"a","isFromMe":false}"""
        assertEquals(emptyList<CustomEmoji>(), json.decodeFromString<DMMessage>(old).emoji)
    }

    @Test fun aGroupMessageKeepsThemToo() {
        val event = GroupWireEvent("1", "a", 1, GroupKinds.CHAT, listOf(listOf("h", "g")) + tags, "hi :dog:")
        assertEquals(listOf(dog), GroupMessage.from(event, GroupRef("wss://groups.example", "g"), "me")!!.emoji)
    }

    @Test fun aPictureThatIsNotHereStaysItsName() {
        val both = listOf(cat, dog)
        assertEquals(listOf<Segment>(Segment.Text("a :cat: b :dog:")), MessageEmoji.runs("a :cat: b :dog:", both, emptySet()))
        assertEquals(
            listOf(Segment.Text("a "), Segment.Emoji(cat), Segment.Text(" b :dog:")),
            MessageEmoji.runs("a :cat: b :dog:", both, setOf(cat.url)),
        )
    }

    @Test fun aHundredPicturesAtMost() {
        val runs = MessageEmoji.runs(":cat:".repeat(150), listOf(cat), setOf(cat.url))
        assertEquals(100, runs.count { it is Segment.Emoji })
        assertEquals(50, runs.count { it == Segment.Text(":cat:") })
        assertEquals(20, MessageEmoji.runs(":cat:".repeat(150), listOf(cat), setOf(cat.url), drawn = 80).count { it is Segment.Emoji })
    }
}
