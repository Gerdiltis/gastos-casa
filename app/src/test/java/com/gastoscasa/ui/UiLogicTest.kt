package com.gastoscasa.ui

import com.gastoscasa.ui.screens.stillMembers
import org.junit.Assert.assertEquals
import org.junit.Test

class UiLogicTest {
    @Test fun sessionSurvivesBackground() {
        assertEquals(Session.LoggedIn, nextSession(Session.LoggedIn, Session.Loading))
        assertEquals(Session.LoggedOut, nextSession(Session.LoggedIn, Session.LoggedOut))
        assertEquals(Session.Loading, nextSession(Session.Loading, Session.Loading))
        assertEquals(Session.LoggedIn, nextSession(Session.LoggedOut, Session.LoggedIn))
    }

    @Test fun peopleWhoLeftAreNotInTheSplit() {
        assertEquals(setOf("a"), stillMembers(listOf("z", "a"), listOf("a", "b")))
        assertEquals(emptySet<String>(), stillMembers(listOf("z"), listOf("a", "b")))
    }

    @Test fun technicalErrorsAreTranslated() {
        assertEquals("El servidor tarda demasiado. Inténtalo de nuevo", Exception("Request timeout has expired").friendly())
        assertEquals("El importe es demasiado alto", Exception("violates check constraint \"expenses_amount_max\"").friendly())
        assertEquals("Tienes un saldo pendiente: sáldalo antes de salir", Exception("Tienes un saldo pendiente: sáldalo antes de salir\nURL: x").friendly())
    }
}
