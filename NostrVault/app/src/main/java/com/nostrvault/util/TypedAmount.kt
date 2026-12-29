package com.nostrvault.util

/**
 * Reads an amount someone typed, in any digits and any region's number format. An amount it can't read for sure is
 * null, never a guess: the screen turns its button off. Apple twin `Models/TypedAmount.swift`, same rules.
 */
object TypedAmount {
    private const val ARABIC_DECIMAL = '\u066B'

    /**
     * Whole sats from 1 to [max]. Marks between groups of three are fine ("1,000", "1.000", "1 000"); a fraction of a
     * sat isn't.
     */
    fun sats(text: String, max: Long): Long? {
        val clean = normalized(text) ?: return null
        val digits = if (clean.all(Char::isDigit)) clean else ungrouped(clean) ?: return null
        return digits.toLongOrNull()?.takeIf { it in 1..max }
    }

    /**
     * [text] trimmed, with every digit as 0-9 and every space or apostrophe used between groups as "_". The Arabic
     * decimal mark stays itself: it never groups. Null when anything else but "." and "," is in it.
     */
    fun normalized(text: String): String? {
        val out = StringBuilder()
        val t = text.trim()
        var i = 0
        while (i < t.length) {
            val cp = t.codePointAt(i)
            i += Character.charCount(cp)
            if (Character.getType(cp) == Character.DECIMAL_DIGIT_NUMBER.toInt()) {
                out.append(Character.digit(cp, 10))
                continue
            }
            when (cp) {
                '.'.code, ','.code, ARABIC_DECIMAL.code -> out.append(cp.toChar())
                0x066C, ' '.code, 0x00A0, 0x202F, 0x2009, '\''.code, 0x2019 -> out.append('_')
                else -> return null
            }
        }
        return out.toString().ifEmpty { null }
    }

    /**
     * The digits of a number whose marks can only be group marks: one kind of mark, three digits after the last one,
     * two or three between marks (1,00,000 is one lakh). Null otherwise.
     */
    private fun ungrouped(clean: String): String? {
        val mark = clean.filterNot(Char::isDigit).toSet().singleOrNull()?.takeIf { it != ARABIC_DECIMAL } ?: return null
        val groups = clean.split(mark)
        val first = groups.first()
        if (first.length !in 1..3 || first.startsWith("0") || groups.last().length != 3) return null
        if (groups.drop(1).dropLast(1).any { it.length !in 2..3 }) return null
        return groups.joinToString("")
    }

    /**
     * A price as "1250" or "45.50", read by [decimalMark] (the phone's region). When the marks could mean two
     * different prices, null.
     */
    fun price(text: String, decimalMark: Char): String? {
        val clean = normalized(text) ?: return null
        if (clean.all(Char::isDigit)) return clean
        val marks = clean.filter { it == '.' || it == ',' || it == ARABIC_DECIMAL }
        // One mark before three digits ("1.250") is a group mark, unless this region writes decimals that way: then it
        // could be either, so no price. Both marks, or one after spaces: the last is the decimal mark.
        ungrouped(clean)?.let { whole -> return if (marks == decimalMark.toString()) null else whole }
        val mark = marks.lastOrNull() ?: return null
        if (clean.count { it == mark } != 1) return null
        val before = clean.substringBefore(mark)
        val after = clean.substringAfter(mark)
        if (!after.all(Char::isDigit) || (before.isEmpty() && after.isEmpty())) return null
        val whole = when {
            before.isEmpty() -> "0"
            before.all(Char::isDigit) -> before
            else -> ungrouped(before) ?: return null
        }
        return if (after.isEmpty()) whole else "$whole.$after"
    }
}
