package com.vpsing.vpsing.vpcore

/** Registration happens on the IPC thread, dispatch on the kernel worker. */
internal class PushSubscriptions<T> {
    private val clients = mutableMapOf<T, Boolean>()

    @Synchronized fun register(client: T, traffic: Boolean) {
        clients[client] = traffic
    }

    @Synchronized fun targets(trafficOnly: Boolean): List<T> =
        clients.filterValues { !trafficOnly || it }.keys.toList()

    @Synchronized fun contains(client: T) = clients.containsKey(client)
    @Synchronized fun remove(client: T) { clients.remove(client) }
    @Synchronized fun clear() = clients.clear()
}
