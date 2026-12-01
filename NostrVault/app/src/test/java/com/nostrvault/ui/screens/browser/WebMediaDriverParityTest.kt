package com.nostrvault.ui.screens.browser

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The page media driver is one script on both platforms. Its behaviour is tested on the Swift side
 * (MediaLogicTests/WebMediaDriverTests.swift, JavaScriptCore on fixture pages); this checks Android runs the very
 * same text.
 */
class WebMediaDriverParityTest {
    private val swift = listOf("../../HavenApp", "../HavenApp", "HavenApp").map { File(it, "HavenApp/Views/WebViewer/WebMediaDriver.swift") }
        .first { it.exists() }

    private fun swiftSource(): String =
        swift.readText().substringAfter("static let source = #\"\"\"\n").substringBefore("\n\"\"\"#")

    @Test
    fun androidRunsTheSameScriptAsApple() {
        assertEquals(swiftSource(), WebMediaDriver.SOURCE.removePrefix("\n").removeSuffix("\n"))
    }

    @Test
    fun expressionCallsTheDriverWithItsCommand() {
        val js = WebMediaDriver.expression(WebMediaDriver.Command.SEEK_BY, -15.0)
        assertTrue(js.startsWith("(\n(function (cmd, arg)"))
        assertTrue(js.endsWith(")(\"seekBy\", -15.0)"))
        assertTrue(WebMediaDriver.expression(WebMediaDriver.Command.STATE).endsWith("(\"state\", null)"))
        assertTrue(WebMediaDriver.expression(WebMediaDriver.Command.SEEK_TO, Double.NaN).endsWith("(\"seekTo\", null)"))
    }
}
