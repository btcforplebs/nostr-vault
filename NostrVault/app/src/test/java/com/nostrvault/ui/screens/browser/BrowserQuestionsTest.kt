package com.nostrvault.ui.screens.browser

import com.nostrvault.ui.screens.browser.BrowserQuestions.Kind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** One question at a time, one question a touch. */
class BrowserQuestionsTest {
    @Test fun aQuestionOnScreenIsNeverSwapped() {
        val questions = BrowserQuestions()
        questions.ask(Kind.OpenMesh, "a")
        for (kind in Kind.entries) questions.ask(kind, "b")
        assertEquals("a", questions.url(Kind.OpenMesh))
        for (kind in Kind.entries - Kind.OpenMesh) {
            assertNull(questions.url(kind))
            assertNull(questions.accept(kind))
        }
        assertEquals("a", questions.accept(Kind.OpenMesh))
        assertNull("a yes counts once", questions.accept(Kind.OpenMesh))
        questions.ask(Kind.External, "c")
        assertEquals("c", questions.url(Kind.External))
        questions.dismiss()
        assertNull(questions.accept(Kind.External))
    }

    @Test fun aTouchIsGoodForOne() {
        val touch = BrowserTouch { false }
        assertFalse(touch.take())
        touch.note(); touch.note()
        assertTrue(touch.take())
        assertFalse(touch.take())
        val assisted = BrowserTouch { true }
        assertTrue(assisted.take() && assisted.take())
    }
}
