package com.vpsing.vpsing.vpcore

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Parcel
import android.os.ResultReceiver
import androidx.core.content.ContextCompat

/** UI-side IPC. Binding gives queries a live process (not persisted 'running' flags), and
 * guarantees every pending Flutter call fails if that process dies during a command. */
internal class CoreClient(
    private val context: Context,
    private val onPushLost: () -> Unit,
    private val onPush: ((Bundle) -> Unit)? = null,
) : ServiceConnection {
    private val main = Handler(Looper.getMainLooper())
    private var bound = false
    private var closed = false
    private var remote: Messenger? = null
    private var serial = 0L
    private var pushing = false
    private val waiting = linkedMapOf<Long, () -> Unit>()
    private val pending = mutableMapOf<Long, (Result<Bundle>) -> Unit>()
    /** 内核进程主动推来的快照，由 CoreService 通过 replyTo 投递。 */
    private val pushMessenger = Messenger(Handler(Looper.getMainLooper()) { message ->
        @Suppress("DEPRECATION")
        if (pushing && !closed) message.data?.let { onPush?.invoke(it) }
        true
    })

    fun start(intent: Intent, done: (Result<Bundle>) -> Unit) = request(
        done, if (intent.action == VpCoreVpnService.ACTION_START) VpCoreVpnService.START_TIMEOUT_MS + 5_000L else 10_000L
    ) { _, receiver ->
        ContextCompat.startForegroundService(context, intent.putExtra(EXTRA_REPLY, receiver))
    }

    fun query(what: Int, data: Bundle = Bundle(), done: (Result<Bundle>) -> Unit) =
        request(done, if (what == CoreService.GET_STATE) 5_000L else 30_000L) { service, receiver ->
        service.send(Message.obtain(null, what).also {
            data.putParcelable(EXTRA_REPLY, receiver)
            it.data = data
        })
    }

    private fun request(done: (Result<Bundle>) -> Unit, timeoutMs: Long, send: (Messenger, ResultReceiver) -> Unit) {
        if (closed) { done(Result.failure(IllegalStateException("界面已关闭"))); return }
        val id = ++serial
        val deadline = Runnable {
            waiting.remove(id)
            val cause = java.util.concurrent.TimeoutException("内核服务响应超时")
            if (remote == null) disconnected(cause)
            else pending.remove(id)?.invoke(Result.failure(cause))
        }
        pending[id] = { reply ->
            main.removeCallbacks(deadline)
            done(reply)
        }
        main.postDelayed(deadline, timeoutMs)
        val receiver = object : ResultReceiver(main) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                val data = resultData ?: Bundle()
                val result = if (resultCode == 0) Result.success(data)
                    else Result.failure(IllegalStateException(data.getString("message") ?: "内核服务失败"))
                pending.remove(id)?.invoke(result)
            }
        }
        waiting[id] = {
            runCatching {
                // Messenger unparcels Bundles with the framework class loader. Send a plain
                // ResultReceiver binder proxy, not the anonymous UI-side implementation class.
                val parcel = Parcel.obtain()
                val proxy = try {
                    receiver.writeToParcel(parcel, 0)
                    parcel.setDataPosition(0)
                    ResultReceiver.CREATOR.createFromParcel(parcel)
                } finally { parcel.recycle() }
                send(checkNotNull(remote), proxy)
            }.onFailure { pending.remove(id)?.invoke(Result.failure(it)) }
            Unit
        }
        if (remote != null) waiting.remove(id)?.invoke()
        else if (!bound) runCatching {
            bindCore()
            check(bound) { "无法绑定内核服务" }
        }.onFailure(::disconnected)
    }

    override fun onServiceConnected(name: ComponentName, binder: IBinder) {
        if (!bound) return
        remote = Messenger(binder)
        waiting.keys.toList().forEach { waiting.remove(it)?.invoke() }
    }

    fun startPush(traffic: Boolean, done: (Result<Bundle>) -> Unit) {
        pushing = true
        request(done, 3_000L) { service, receiver ->
            service.send(Message.obtain(null, CoreService.REGISTER_PUSH).apply {
                replyTo = pushMessenger
                data = Bundle().apply {
                    putParcelable(EXTRA_REPLY, receiver)
                    putBoolean("traffic", traffic)
                }
            })
        }
    }

    fun stopPush() {
        if (!pushing) return
        pushing = false
        runCatching {
            remote?.send(Message.obtain(null, CoreService.UNREGISTER_PUSH).apply {
                replyTo = pushMessenger
            })
        }
    }

    private fun bindCore() {
        runCatching {
            bound = context.bindService(
                Intent(context, CoreService::class.java), this, Context.BIND_AUTO_CREATE
            )
        }
    }

    override fun onServiceDisconnected(name: ComponentName) = disconnected(IllegalStateException("内核进程已终止"))
    override fun onBindingDied(name: ComponentName) = onServiceDisconnected(name)
    override fun onNullBinding(name: ComponentName) = onServiceDisconnected(name)

    private fun disconnected(cause: Throwable) {
        if (bound) context.unbindService(this)
        bound = false
        remote = null
        waiting.clear()
        val callbacks = pending.values.toList()
        pending.clear()
        callbacks.forEach { it(Result.failure(cause)) }
        if (pushing && !closed) {
            pushing = false
            onPushLost()
        }
    }

    fun close() {
        closed = true
        disconnected(IllegalStateException("界面已关闭"))
    }
}
