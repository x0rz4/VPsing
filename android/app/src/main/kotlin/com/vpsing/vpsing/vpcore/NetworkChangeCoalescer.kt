package com.vpsing.vpsing.vpcore

/**
 * 底层网络变化合并器：把 `registerDefaultNetworkCallback` 的抖动
 * （onLost + onAvailable 接连到达、同一网络重复回调）折算成一次清理。
 *
 * 规则：
 * - 首次注册回调得到的 onAvailable 只是"当前默认网络"，不代表变化，不清理；
 * - 记录当前网络标识，只有真的换了网络才进入清理窗口；
 * - 窗口内的连续事件重新计时并递增令牌，旧令牌的到期回调直接作废；
 * - 窗口到期时网络还没稳定（active == null）或者又回到原来的网络，都不清理；
 * - 一次稳定下来的切换只清理一次。
 */
internal class NetworkChangeCoalescer(
    private val quietMs: Long = QUIET_WINDOW_MS,
) {
    internal data class Pending(val dueAtMs: Long, val token: Long)

    private var observed = false
    private var active: Long? = null
    private var settled: Long? = null
    private var pendingDueMs: Long? = null
    private var generation = 0L

    /** 当前活跃的默认网络标识（null = 当前没有可用网络）。 */
    val activeNetwork: Long? get() = active

    /** 已经同步给内核的网络标识。 */
    val settledNetwork: Long? get() = settled

    fun onAvailable(handle: Long, nowMs: Long): Pending? = synchronized(this) {
        val firstObservation = !observed
        observed = true
        if (firstObservation) {
            // 注册回调时的当前默认网络：只是初始化，不算变化
            active = handle
            settled = handle
            return null
        }
        if (active == handle) return null
        active = handle
        arm(nowMs)
    }

    fun onLost(handle: Long, nowMs: Long): Pending? = synchronized(this) {
        if (!observed) return null
        // 过期回调：已经换了网络，旧网络的 onLost 不再有意义
        if (active != handle) return null
        active = null
        arm(nowMs)
    }

    /**
     * 窗口到期。令牌对得上、且网络确实换成了新的可用网络时才返回 true。
     * 返回 false 表示这次到期被合并、作废，或者网络又回到了原样。
     */
    fun flush(token: Long): Boolean = synchronized(this) {
        if (token != generation || pendingDueMs == null) return false
        pendingDueMs = null
        val current = active ?: return false
        if (current == settled) return false
        settled = current
        return true
    }

    fun clear() = synchronized(this) {
        observed = false
        active = null
        settled = null
        pendingDueMs = null
        generation++
    }

    private fun arm(nowMs: Long): Pending {
        generation++
        val due = nowMs + quietMs
        pendingDueMs = due
        return Pending(due, generation)
    }

    companion object {
        /** 抖动窗口：Wi-Fi ↔ 移动切换时 onLost/onAvailable 通常相隔几十到几百毫秒。 */
        const val QUIET_WINDOW_MS = 1_500L
    }
}

/** All calls run on the resident worker. Ignored events leave the existing timer intact. */
internal class NetworkCleanupTimer(
    private val schedule: (Long, () -> Unit) -> (() -> Unit),
) {
    private var cancel: (() -> Unit)? = null

    fun update(pending: NetworkChangeCoalescer.Pending?, flush: (Long) -> Unit) {
        if (pending == null) return
        clear()
        cancel = schedule(pending.dueAtMs) { flush(pending.token) }
    }

    fun clear() {
        cancel?.invoke()
        cancel = null
    }
}
