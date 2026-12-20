package com.vpsing.vpsing.vpcore

import android.app.Service
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import com.vpcore.VPCore
import java.io.File

/** IPC for validation and querying the VPN-owned kernel state. */
class CoreService : Service() {
    companion object {
        const val GET_STATE = 1
        const val VALIDATE = 2
        const val REGISTER_PUSH = 3
        const val UNREGISTER_PUSH = 4
    }

    /** 界面注册的状态推送订阅者；状态与流量变化时主动推快照。 */
    private val subscribers = PushSubscriptions<Messenger>()

    /** 给单个订阅者发一份快照；发送失败返回 false。 */
    private fun deliver(target: Messenger, snapshot: Bundle): Boolean =
        runCatching {
            target.send(Message.obtain(null, GET_STATE).apply { data = snapshot })
        }.isSuccess

    /** 在 worker 线程推送：状态与流量都从 worker 线程产生，避免阻塞主线程。 */
    private fun push(trafficOnly: Boolean) {
        val targets = subscribers.targets(trafficOnly)
        if (targets.isEmpty()) return
        val snapshot = runCatching { ResidentCore.snapshot() }.getOrNull() ?: return
        val dead = targets.filterNot { deliver(it, snapshot) }
        dead.forEach { subscribers.remove(it) }
    }

    override fun onCreate() {
        super.onCreate()
        ResidentCore.pushHook = { trafficOnly ->
            // 状态变化可能来自任意线程，统一丢给单线程 executor 串行推送。
            ResidentCore.worker.execute { push(trafficOnly) }
        }
    }

    override fun onDestroy() {
        ResidentCore.pushHook = null
        subscribers.clear()
        super.onDestroy()
    }

    private val messenger = Messenger(Handler(Looper.getMainLooper()) { message ->
        val request = message.data
        when (message.what) {
            REGISTER_PUSH -> {
                val subscriber = message.replyTo
                if (subscriber == null) {
                    request.reply(IllegalArgumentException("Missing push receiver"))
                } else {
                    subscribers.register(subscriber, request.getBoolean("traffic", true))
                    // Confirm installation over the same ResultReceiver used by GET_STATE.
                    request.reply(data = Bundle().apply { putBoolean("registered", true) })
                    ResidentCore.worker.execute {
                        val active = subscribers.contains(subscriber)
                        if (active) {
                            val snapshot = runCatching { ResidentCore.snapshot() }.getOrNull()
                            if (snapshot != null && !deliver(subscriber, snapshot)) {
                                subscribers.remove(subscriber)
                            }
                        }
                    }
                }
            }
            UNREGISTER_PUSH -> message.replyTo?.let { subscriber ->
                subscribers.remove(subscriber)
            }
            GET_STATE -> request.reply(data = ResidentCore.snapshot())
            VALIDATE -> ResidentCore.worker.execute {
                val result = runCatching {
                    val file = File(requireNotNull(request.getString(VpCoreVpnService.EXTRA_CONFIG_PATH)))
                    val error = try { VPCore.checkConfig(file.readText()).exceptionOrNull()?.message }
                        finally { file.delete() }
                    Bundle().apply { putString("validationError", error?.take(4096)) }
                }
                request.reply(result.exceptionOrNull(), result.getOrNull() ?: Bundle())
            }
        }
        true
    })

    override fun onBind(intent: Intent?): IBinder = messenger.binder
}
