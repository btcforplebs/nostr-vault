package com.nostrvault.service

/** Locked file links ([DMFile]) found anywhere in a message's text, however they are typed. */
object DMFileText {
    private const val SCHEME = "https://"
    /** Where DMAttachment ends a word. */
    private const val WORD_ENDS = " \n"
    private const val OPENING = "([{<\"'“‘«*"
    private const val CLOSING = ")]}>\"'”’».,;:!?*"

    /**
     * [text] with each locked file link as a word of its own: spaces around
     * it, and without the brackets, quotes or punctuation right around it.
     */
    fun apart(text: String): String = replace(text, around = true) { it }

    /** [text] with each locked file link as what it is, "Photo", "Video", "Audio" or "File". */
    fun named(text: String): String = replace(text, around = false, DMFile::label)

    /** One walk along [text]: every character is looked at a fixed number of times. */
    private fun replace(text: String, around: Boolean, shown: (String) -> String): String {
        var mark = text.indexOf(DMFile.MARK)
        if (mark < 0) return text
        val out = StringBuilder()
        var done = 0
        while (mark >= 0) {
            var from = mark
            while (from > done && !text[from - 1].isWhitespace() && text[from - 1] != '#') from--
            val scheme = text.substring(from, mark).lastIndexOf(SCHEME)
            var end = mark + DMFile.MARK.length
            while (end < text.length && isKeyText(text[end])) end++
            val link = if (scheme < 0) "" else text.substring(from + scheme, end)
            if (DMFile.isFileLink(link)) {
                var start = from + scheme
                if (around) {
                    while (start > done && text[start - 1] in OPENING) start--
                    while (end < text.length && text[end] in CLOSING) end++
                }
                out.append(text, done, start)
                if (around && out.isNotEmpty() && out.last() !in WORD_ENDS) out.append(' ')
                out.append(shown(link))
                if (around && end < text.length && text[end] !in WORD_ENDS) out.append(' ')
                done = end
            }
            mark = text.indexOf(DMFile.MARK, end)
        }
        return out.append(text, done, text.length).toString()
    }

    private fun isKeyText(c: Char) = c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c == '-' || c == '_'
}
