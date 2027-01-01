package com.gastoscasa.data

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class PagingTest {
    private fun load(total: Int) = runBlocking {
        var calls = 0
        val rows = loadPages { from, to -> calls++; (0 until total).toList().filter { it in from..to } }
        rows to calls
    }

    @Test fun loadsEveryRow() {
        listOf(0, 1, 999, 1000, 1001, 2500).forEach { assertEquals((0 until it).toList(), load(it).first) }
    }

    @Test fun asksOnceWhenItFits() = assertEquals(1, load(72).second)

    @Test fun channelsAreNeverReused() = assertNotEquals(channelName("shopping", "g"), channelName("shopping", "g"))
}
