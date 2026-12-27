package com.nostrvault.ui.screens.settings

import com.nostrvault.relay.WellKnownRelaysBridge
import com.nostrvault.relay.WellKnownRelaysBridge.State
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The switch shows what the engine says, never what was tapped. */
@OptIn(ExperimentalCoroutinesApi::class)
class WellKnownRelaysSettingTest {
    private val relays = listOf("wss://a.example")
    private var engine: State? = State(on = false, ready = true, relays = relays)
    private var saves = true
    private val sets = mutableListOf<Boolean>()

    private fun kotlinx.coroutines.test.TestScope.setting() = WellKnownRelaysSetting(
        read = { engine },
        set = { on -> sets += on; if (saves) engine = engine!!.copy(on = on); saves },
        io = StandardTestDispatcher(testScheduler),
    )

    @Test fun `on and off are the engine's answer`() = runTest {
        val s = setting()
        s.follow()
        assertEquals(false, s.shown.value.state!!.on)
        s.change(true)
        assertEquals(WellKnownRelaysSetting.Shown(State(true, true, relays)), s.shown.value)
        s.change(false)
        assertEquals(false, s.shown.value.state!!.on)
        // Opened again.
        engine = engine!!.copy(on = true)
        assertTrue(setting().also { it.follow() }.shown.value.state!!.on)
    }

    @Test fun `not ready is not off, and it is asked again`() = runTest {
        engine = State(on = false, ready = false, relays = relays)
        val s = setting()
        val following = launch { s.follow() }
        runCurrent()
        assertNull(s.shown.value.state)
        s.change(true)
        assertTrue("nothing to change yet", sets.isEmpty())
        engine = State(on = true, ready = true, relays = relays)
        advanceTimeBy(1_100)
        assertTrue(s.shown.value.state!!.on)
        assertTrue(following.isCompleted)
    }

    @Test fun `a change that isn't saved says so and shows the real state`() = runTest {
        saves = false
        val s = setting()
        s.follow()
        s.change(true)
        assertEquals(WellKnownRelaysSetting.Shown(engine, notSaved = true), s.shown.value)
        saves = true
        s.change(true)
        assertEquals(WellKnownRelaysSetting.Shown(engine), s.shown.value)
        assertTrue(s.shown.value.state!!.on)
    }

    @Test fun `two quick taps save one change`() = runTest {
        val s = setting()
        s.follow()
        launch { s.change(true) }; launch { s.change(false) }
        testScheduler.advanceUntilIdle()
        assertEquals(listOf(true), sets)
    }

    @Test fun `the engine's words`() {
        assertEquals(State(true, true, relays), WellKnownRelaysBridge.parse("""{"on":true,"ready":true,"relays":["wss://a.example"],"new":1}"""))
        assertNull(WellKnownRelaysBridge.parse("{"))
        assertNull(WellKnownRelaysBridge.parse(null))
        // Missing words count as not ready.
        assertEquals(false, WellKnownRelaysBridge.parse("{}")!!.ready)
    }
}
