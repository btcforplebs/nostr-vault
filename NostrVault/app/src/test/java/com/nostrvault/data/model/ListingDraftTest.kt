package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Same cases as ListingDraftTests.swift. */
class ListingDraftTest {
    private fun draft(
        category: MarketCategory = MarketCategory.ART,
        price: String = "21,000",
        currency: String = "SATS",
    ) = ListingDraft(
        title = "  Sunset print ", summary = "A3 giclée", description = "Signed.\n",
        price = price, currency = currency, category = category, location = "Ohio",
        imageUrls = listOf("https://blossom.example/a.jpg", "https://blossom.example/b.jpg"),
    )

    @Test fun `tags match NIP-99 and the iPhone`() {
        assertEquals(
            listOf(
                listOf("d", "d1"), listOf("title", "Sunset print"), listOf("summary", "A3 giclée"),
                listOf("published_at", "1790000000"), listOf("price", "21000", "SATS"), listOf("location", "Ohio"),
                listOf("image", "https://blossom.example/a.jpg"), listOf("image", "https://blossom.example/b.jpg"),
                listOf("t", "Art"), listOf("status", "active"),
            ),
            draft().tags(1_790_000_000) { "d1" },
        )
        assertEquals("Signed.", draft().content())
    }

    @Test fun `every category round-trips through the parser`() {
        for (category in MarketCategory.entries) {
            val d = draft(category = category).copy(title = "Item", summary = "", description = "")
            val listing = MarketListing.parse("x", "pk", 30402, d.content(), 0, d.tags(0))!!
            assertEquals(category.name, category, listing.category)
            assertEquals("Item", listing.title)
            assertEquals(2, listing.images.size)
            assertEquals("21000", listing.price)
        }
    }

    @Test fun `incomplete drafts`() {
        assertTrue(draft().isComplete)
        assertFalse(draft(price = "").isComplete)
        assertFalse(draft(price = "free").isComplete)
        assertFalse(draft(price = "-5").isComplete)
        assertFalse(draft().copy(imageUrls = emptyList()).isComplete)
        assertFalse(draft().copy(title = "  ").isComplete)
        assertEquals("45.50", draft(price = "45.50", currency = "USD").normalizedPrice)
    }

    private fun price(text: String, mark: Char, currency: String = "EUR") =
        draft(price = text, currency = currency).copy(decimalMark = mark).normalizedPrice

    /** "45,00" was listed as 4500 and "1.250,00" as 1.25. */
    @Test fun `a price means the same in every region`() {
        for (mark in listOf('.', ',')) {
            assertEquals("45.00", price("45,00", mark))
            assertEquals("45.00", price("45.00", mark))
            assertEquals("45.5", price("45,5", mark))
            assertEquals("1250.00", price("1.250,00", mark))
            assertEquals("1250.00", price("1,250.00", mark))
            assertEquals("1250.50", price("1 250,50", mark))
            assertEquals("1250000", price("1.250.000", mark))
            assertEquals("1250", price("1250", mark))
            assertEquals("0.99", price("0,99", mark))
            assertEquals("Arabic digits and mark", "45.5", price("\u0664\u0665\u066B\u0665", mark))
            assertEquals("the Arabic decimal mark never groups", "12.500", price("12\u066B500", mark))
        }
    }

    /**
     * One mark with three digits after it is a group mark where the region uses it as one. Where it is the region's
     * decimal mark it could be 1250 or 1.25, so it isn't listed.
     */
    @Test fun `an unclear price is not listed`() {
        assertEquals("1250", price("1,250", '.'))
        assertEquals("1250", price("1.250", ','))
        assertEquals(null, price("1.250", '.'))
        assertEquals(null, price("1,250", ','))
        for (text in listOf("1,25,0", "1.2.3", "1,2.3,4", "1e5", "Infinity", "NaN", "-5", ".", "12 34,5", "5f")) {
            assertEquals(text, null, price(text, '.'))
        }
    }

    @Test fun `sats are whole`() {
        assertEquals("21000", price("21.000", '.', "SATS"))
        assertEquals("21000", price("21,000", ',', "SATS"))
        assertEquals("0", price("0", '.', "SATS"))
        assertEquals(null, price("45,50", ',', "SATS"))
        assertEquals(null, price("1\u066B000", '.', "SATS"))
    }

    @Test fun `the form says what will be listed`() {
        assertEquals(null, draft(price = "", currency = "EUR").priceNote)
        assertEquals(null, draft(price = "45.50", currency = "EUR").priceNote)
        assertEquals("Listed as 45.50 EUR.", draft(price = "45,50", currency = "EUR").priceNote)
        assertEquals("Can't tell what price this is. Type it like 1250 or 45.50.", draft(price = "free", currency = "EUR").priceNote)
    }

    @Test fun `edit keeps address`() {
        assertEquals(listOf("d", "keep-me"), draft().copy(dTag = "keep-me").tags(0).first())
    }
}
