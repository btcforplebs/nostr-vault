package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** NIP-56: the report type is the 3rd entry of the e/p tag being reported, never a separate `reason` tag. */
class ReportTagsTest {
    private val id = "e".repeat(64)
    private val who = "a".repeat(64)

    @Test fun noteReportPutsTypeOnETag() {
        assertEquals(listOf(listOf("e", id, "spam"), listOf("p", who)), ReportTags.event(id, who, "spam"))
    }

    @Test fun userReportPutsTypeOnPTag() {
        assertEquals(listOf(listOf("p", who, "impersonation")), ReportTags.user(who, "impersonation"))
    }

    @Test fun noSeparateReasonTag() {
        for (reason in listOf("spam", "nudity", "violence", "illegal", "impersonation", "other", "")) {
            val all = ReportTags.event(id, who, reason) + ReportTags.user(who, reason)
            assertTrue(reason, all.none { it.first() == "reason" })
            assertTrue(reason, all.all { it.first() == "e" || it.first() == "p" })
        }
    }

    @Test fun dialogReasonsMapToNip56Types() {
        assertEquals("nudity", ReportTags.type("nudity"))
        assertEquals("illegal", ReportTags.type("illegal"))
        assertEquals("other", ReportTags.type("other"))
        assertEquals("NIP-56 has no violence type", "other", ReportTags.type("violence"))
        assertEquals("other", ReportTags.type(""))
        assertEquals("spam", ReportTags.type(" Spam "))
        assertEquals(listOf(listOf("p", who, "other")), ReportTags.user(who, "violence"))
    }
}
