package com.vpsing.vpsing.vpcore

import org.junit.Assert.assertEquals
import org.junit.Test

class PushSubscriptionsTest {
    @Test fun backgroundStillReceivesTerminalStates() {
        val clients = PushSubscriptions<String>()
        clients.register("ui", true)
        clients.register("ui", false)
        assertEquals(emptyList<String>(), clients.targets(true))
        assertEquals(listOf("ui"), clients.targets(false))
        clients.register("ui", true)
        assertEquals(listOf("ui"), clients.targets(true))
    }

    @Test fun rebindAndRemovalDoNotDuplicateOrLeakSubscribers() {
        val clients = PushSubscriptions<String>()
        repeat(3) { clients.register("ui", true) }
        clients.register("other", false)
        clients.remove("ui")
        assertEquals(listOf("other"), clients.targets(false))
        clients.clear()
        assertEquals(emptyList<String>(), clients.targets(false))
    }
}
