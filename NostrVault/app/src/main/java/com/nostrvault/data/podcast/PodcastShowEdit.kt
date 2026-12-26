package com.nostrvault.data.podcast

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

/** The details of a show its editor has a field for. Everything else on the show is kept without being shown. */
@Serializable
data class ShowFields(
    val title: String = "",
    val about: String = "",
    val cover: String = "",
    val website: String = "",
    val category: String = "",
) {
    /** A show that was never out has none of these; one that is has a name. */
    val isOut: Boolean get() = title.isNotBlank()
}

/**
 * An edit of a show that is already out, as changes to what the show says now: only what the person changed changes.
 * Co-hosts, the language, more websites or categories and any tag this app doesn't know stay as they are, in place.
 * Pure. No Apple twin yet: `PodcastShowEditorView` still builds the whole show again.
 */
object PodcastShowEdit {
    /** What the editor starts from: [was] is what the show says, [form] what the fields hold. */
    data class Opened(val was: ShowFields, val form: ShowFields, val event: PodcastDiscoveryEvent?)

    fun fields(e: PodcastDiscoveryEvent) = ShowFields(
        title = e.value("title") ?: e.value("name").orEmpty(),
        about = e.value("description") ?: e.content,
        cover = e.value("image").orEmpty(),
        website = e.value("website").orEmpty(),
        category = e.value("t").orEmpty(),
    )

    fun fields(s: PodcastEventBuilder.Show) = ShowFields(
        s.title, s.description, s.image.orEmpty(), s.websites.firstOrNull().orEmpty(), s.categories.firstOrNull().orEmpty(),
    )

    /**
     * [found] is the show as it is out now. An unfinished edit ([draft], begun when the show said [draftFrom]) goes on
     * top of it. A field a draft holds blank without having blanked it is one an older version of the app couldn't
     * read, so the show's own is used.
     */
    fun open(found: PodcastDiscoveryEvent?, draft: ShowFields?, draftFrom: ShowFields?): Opened {
        val was = found?.let(::fields) ?: ShowFields()
        if (draft == null) return Opened(was, was, found)
        val from = draftFrom ?: ShowFields()
        fun pick(f: (ShowFields) -> String) = if (same(f(draft), f(from))) f(was) else f(draft)
        val form = ShowFields(pick { it.title }, pick { it.about }, pick { it.cover }, pick { it.website }, pick { it.category })
        return Opened(was, form, found)
    }

    /** [base] with the fields that differ between [was] and [now] changed. Doing it twice changes nothing more. */
    fun show(base: PodcastDiscoveryEvent, was: ShowFields, now: ShowFields): AudioEventTemplate {
        val tags = base.tags.toMutableList()
        var content = base.content
        if (!same(was.title, now.title)) {
            val named = base.value("name")
            if (named != null && (base.value("title") == null || same(named, was.title))) set(tags, "name", now.title)
            if (named == null || base.value("title") != null) set(tags, "title", now.title)
            val alt = tags.indexOfFirst { it.size >= 2 && it[0] == "alt" && same(it[1], "Podcast: ${was.title}") }
            if (alt >= 0) tags[alt] = with(tags[alt], "Podcast: ${now.title}")
        }
        if (!same(was.about, now.about)) {
            val inTag = base.value("description") != null
            if (content.isNotEmpty() && (!inTag || same(content, was.about))) content = now.about
            if (inTag || content.isEmpty()) set(tags, "description", now.about)
        }
        if (!same(was.cover, now.cover)) set(tags, "image", now.cover)
        if (!same(was.website, now.website)) swap(tags, "website", was.website, now.website)
        if (!same(was.category, now.category)) swap(tags, "t", was.category, now.category.lowercase())
        return AudioEventTemplate(PodcastDiscoveryKind.NATIVE_SHOW, content, tags)
    }

    /**
     * The show's kind 0 with the same changes, or null when it needs none. [content] and [tags] are the one that is
     * out; a payment address, banner or anything else on it stays.
     */
    fun profile(content: String, tags: List<List<String>>, was: ShowFields, now: ShowFields): AudioEventTemplate? {
        val old = runCatching { Json.parseToJsonElement(content).jsonObject }.getOrNull() ?: JsonObject(emptyMap())
        val new = LinkedHashMap(old)
        fun put(key: String, before: String, after: String) {
            if (same(before, after)) return
            if (after.isBlank()) new.remove(key) else new[key] = JsonPrimitive(after)
        }
        put("name", was.title, now.title)
        for (key in listOf("display_name", "displayName")) {
            if ((old[key] as? JsonPrimitive)?.content?.let { same(it, was.title) } == true) put(key, was.title, now.title)
        }
        put("about", was.about, now.about)
        put("picture", was.cover, now.cover)
        put("website", was.website, now.website)
        return if (new == old) null else AudioEventTemplate(0, JsonObject(new).toString(), tags)
    }

    private fun same(a: String, b: String) = a.trim() == b.trim()

    private fun with(tag: List<String>, value: String) = listOf(tag[0], value) + tag.drop(2)

    private fun first(tags: List<List<String>>, name: String) =
        tags.indexOfFirst { it.size >= 2 && it[0] == name && it[1].isNotEmpty() }

    /** A detail a show has one of. */
    private fun set(tags: MutableList<List<String>>, name: String, value: String) {
        val at = first(tags, name)
        when {
            value.isBlank() -> if (at >= 0) tags.removeAt(at)
            at >= 0 -> tags[at] = with(tags[at], value)
            else -> tags += listOf(name, value)
        }
    }

    /** One of several (websites, categories): only the one that was shown changes or goes. */
    private fun swap(tags: MutableList<List<String>>, name: String, was: String, now: String) {
        fun at(value: String) = tags.indexOfFirst { it.size >= 2 && it[0] == name && it[1].isNotBlank() && same(it[1], value) }
        val old = at(was)
        when {
            now.isBlank() || at(now) >= 0 -> if (old >= 0) tags.removeAt(old)
            old >= 0 -> tags[old] = with(tags[old], now)
            // Changed from another device meanwhile: that one stays too.
            else -> tags += listOf(name, now)
        }
    }
}
