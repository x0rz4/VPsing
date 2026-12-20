package com.vpsing.vpsing.vpcore

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkChangeCoalescerTest {
    private val wifi = 100L
    private val mobile = 200L

    @Test fun firstAvailabilityIsRegistrationNotAChange() {
        val c = NetworkChangeCoalescer(quietMs = 1_500)
        assertNull(c.onAvailable(wifi, 0))
        assertEquals(wifi, c.activeNetwork)
        assertEquals(wifi, c.settledNetwork)
    }

    @Test fun handoverCoalescesLostAndAvailableIntoOneCleanup() {
        val c = NetworkChangeCoalescer(quietMs = 1_500)
        c.onAvailable(wifi, 0)

        // Wi-Fi 掉线 + 移动网络接管：两个事件只排一次清理
        val lost = c.onLost(wifi, 1_000)!!
        val available = c.onAvailable(mobile, 1_200)!!
        assertTrue(available.token > lost.token)

        // 旧令牌到期作废，新令牌在窗口结束后才生效（一次生效后即失效）
        assertFalse(c.flush(lost.token))
        assertTrue(c.flush(available.token))
        assertEquals(mobile, c.settledNetwork)

        // 同一网络重复回调不再清理
        assertNull(c.onAvailable(mobile, 3_000))
        assertFalse(c.flush(available.token))
    }

    @Test fun windowExpiryWithoutNetworkSkipsCleanup() {
        val c = NetworkChangeCoalescer(quietMs = 1_500)
        c.onAvailable(wifi, 0)
        val lost = c.onLost(wifi, 100)!!
        assertNull(c.activeNetwork)
        assertFalse(c.flush(lost.token))
        assertEquals(wifi, c.settledNetwork)
    }

    @Test fun staleLostOfPreviousNetworkIsIgnored() {
        val c = NetworkChangeCoalescer(quietMs = 1_500)
        c.onAvailable(wifi, 0)
        c.onAvailable(mobile, 100)
        // 现在活跃的是 mobile，wifi 的 onLost 已经过期
        assertNull(c.onLost(wifi, 200))
        assertEquals(mobile, c.activeNetwork)
    }

    @Test fun flappingBackToTheSameNetworkDoesNotClean() {
        val c = NetworkChangeCoalescer(quietMs = 1_500)
        c.onAvailable(wifi, 0)
        val lost = c.onLost(wifi, 100)!!
        val back = c.onAvailable(wifi, 300)!!
        assertTrue(back.token > lost.token)
        assertFalse(c.flush(back.token))
    }

    @Test fun clearDropsPendingAndForgotObservation() {
        val c = NetworkChangeCoalescer(quietMs = 1_500)
        c.onAvailable(wifi, 0)
        val pending = c.onAvailable(mobile, 100)!!
        c.clear()
        assertFalse(c.flush(pending.token))
        assertNull(c.activeNetwork)
        // 重新注册后首个 onAvailable 又不算变化
        assertNull(c.onAvailable(wifi, 3_000))
    }

    @Test fun ignoredCallbacksDoNotCancelPendingHandover() {
        val c = NetworkChangeCoalescer()
        var queued: (() -> Unit)? = null
        val timer = NetworkCleanupTimer { _, run ->
            queued = run
            val cancel: () -> Unit = { queued = null }
            cancel
        }
        var cleaned = 0
        fun dispatch(p: NetworkChangeCoalescer.Pending?) {
            timer.update(p) { if (c.flush(it)) cleaned++ }
        }
        dispatch(c.onAvailable(wifi, 0))
        dispatch(c.onAvailable(mobile, 100))
        dispatch(c.onLost(wifi, 200))
        dispatch(c.onAvailable(mobile, 300))
        requireNotNull(queued).invoke()
        assertEquals(1, cleaned)
        timer.clear()
        assertNull(queued)
    }
}
