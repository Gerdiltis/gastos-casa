package com.gastoscasa.push

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SafeRouteTest {
    private val id = "3eef3be4-fdfd-48d6-b61b-c8245cc37ed0"

    @Test fun acceptsOwnNotificationRoutes() {
        listOf("group/$id", "group/$id/recurring/$id/confirm/2026-12-30").forEach { assertEquals(it, Notifications.safeRoute(it)) }
    }

    @Test fun rejectsAnythingElse() {
        listOf(null, "", "settings", "no-existe", "group/1", "group/$id/new", "group/$id/../settings", "x/group/$id", "group/$id\n")
            .forEach { assertNull(Notifications.safeRoute(it)) }
    }

    @Test fun rejectsImpossibleDates() {
        listOf("2026-99-99", "2026-02-30").forEach { assertNull(Notifications.safeRoute("group/$id/recurring/$id/confirm/$it")) }
    }
}
