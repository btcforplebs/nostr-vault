package com.nostrvault.ui.navigation

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import com.nostrvault.data.model.FeedMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Hold-the-Feed-tab: the finger picks the row it is over (iOS #239). */
class FeedTabPickerHitTest {

    private val rows = mapOf(
        FeedPick.Feed(FeedMode.FOLLOWING) to Rect(100f, 900f, 520f, 984f),
        FeedPick.Feed(FeedMode.DISCOVERY) to Rect(100f, 812f, 520f, 896f),
        FeedPick.More to Rect(100f, 724f, 520f, 808f),
    )

    @Test fun `finger over a row picks it`() {
        assertEquals(FeedPick.Feed(FeedMode.FOLLOWING), feedModeAt(rows, Offset(300f, 950f)))
        assertEquals(FeedPick.Feed(FeedMode.DISCOVERY), feedModeAt(rows, Offset(300f, 850f)))
        assertEquals(FeedPick.More, feedModeAt(rows, Offset(300f, 760f)))
    }

    @Test fun `a little to the side still counts`() {
        assertEquals(FeedPick.Feed(FeedMode.FOLLOWING), feedModeAt(rows, Offset(80f, 950f)))
    }

    @Test fun `the gap between rows and far away pick nothing`() {
        assertNull(feedModeAt(rows, Offset(300f, 898f)))
        assertNull(feedModeAt(rows, Offset(300f, 1200f)))
        assertNull(feedModeAt(rows, Offset(10f, 950f)))
    }

    @Test fun `the menu lists the starred feeds then More feeds last`() {
        val rows = FeedTabPicker.rows(listOf(FeedMode.FOLLOWING, FeedMode.LIVE))
        assertEquals(listOf(FeedPick.Feed(FeedMode.FOLLOWING), FeedPick.Feed(FeedMode.LIVE), FeedPick.More), rows)
        assertEquals(listOf(FeedPick.More), FeedTabPicker.rows(emptyList()))
    }

    @Test fun `More feeds asks the feed screen to open the full list`() {
        FeedTabPicker.moreRequest.value = false
        FeedTabPicker.send(FeedPick.More)
        assertEquals(true, FeedTabPicker.moreRequest.value)
        FeedTabPicker.moreRequest.value = false
        FeedTabPicker.request.value = null
        FeedTabPicker.send(FeedPick.Feed(FeedMode.MEDIA))
        assertEquals(FeedMode.MEDIA, FeedTabPicker.request.value)
        FeedTabPicker.request.value = null
    }
}
