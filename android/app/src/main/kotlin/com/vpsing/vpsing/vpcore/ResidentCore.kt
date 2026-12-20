package com.vpsing.vpsing.vpcore

import android.os.Bundle
import android.os.SystemClock
import com.vpcore.VPCore
import java.util.concurrent.ScheduledThreadPoolExecutor

/** Process-local snapshot shared by the VPN service and the Flutter IPC service. */
internal object ResidentCore {
    val worker = ScheduledThreadPoolExecutor(1).apply { removeOnCancelPolicy = true }
    @Volatile var startupStage = ""
    @Volatile var stageStartedAt = 0L
    @Volatile var startupTiming = ""

    /** 状态推送钩子：由同进程的 CoreService 在 UI 订阅后设置。 */
    @Volatile var pushHook: ((Boolean) -> Unit)? = null
    private val instance = SystemClock.elapsedRealtimeNanos()
    private var sequence = 0L

    /** 规则加载诊断指标只在内核启动后读一次，状态查询直接复用缓存。 */
    @Volatile private var diagnosticsCache: Bundle? = null

    @Volatile var state = Bundle().apply {
        putString("state", "stopped")
        putString("error", "")
        putString("version", "")
        putString("upload", "0")
        putString("download", "0")
        putBoolean("coreRunning", false)
        putInt("apiPort", 0)
        putInt("mixedPort", 0)
    }
        private set

    @Synchronized
    fun publish(value: String, error: String = "", apiPort: Int = 0, mixedPort: Int = 0, session: String? = null, revoked: Boolean = false) {
        val active = value == "started" || value == "starting"
        // 新一轮启动或断开时丢弃上一次的诊断缓存。
        diagnosticsCache = null
        state = Bundle(state).apply {
            if (value != "started") remove("connectedSince")
            else if (!containsKey("connectedSince")) putLong("connectedSince", SystemClock.elapsedRealtime())
            remove("trafficAtMs")
            remove("uploadRate")
            remove("downloadRate")
            putBoolean("permissionRevoked", revoked)
            putString("state", value)
            putString("session", session)
            putString("error", error.take(4096))
            putBoolean("coreRunning", value == "started")
            putInt("apiPort", if (active) apiPort else 0)
            putInt("mixedPort", if (active) mixedPort else 0)
            putString("upload", if (active) getString("upload", "0") else "0")
            putString("download", if (active) getString("download", "0") else "0")
            if (active) putString("version", VPCore.coreVersion)
        }
        // 状态切换（starting/started/stopped/error）立即推给界面。
        pushHook?.invoke(false)
    }

    @Synchronized
    fun snapshot() = Bundle(state).apply {
        putString("kernelBuildInfo", kernelBuildInfo())
        // Both IPC paths stamp the same state under the same lock.
        putLong("coreInstance", instance)
        putLong("snapshotSequence", ++sequence)
        val stage = startupStage
        val timing = if (getString("state") == "starting" && stage.isNotEmpty()) {
            val elapsed = (SystemClock.elapsedRealtime() - stageStartedAt).coerceAtLeast(0)
            "$startupTiming 当前阶段($stage)=${elapsed}ms"
        } else startupTiming
        putString("startupStage", stage)
        putString("startupTiming", timing)
        if (getString("state") == "started" || stage == "启动内核") {
            putAll(diagnostics(cache = getString("state") == "started"))
        }
        if (containsKey("connectedSince")) {
            putLong("connectedMs", SystemClock.elapsedRealtime() - getLong("connectedSince"))
            remove("connectedSince")
        }
    }

    /**
     * 规则加载诊断。已连接时指标不再变化，只读一次并缓存；启动中的中间
     * 读数（pending/in-progress）不缓存，避免把半成品当成最终结果。
     */
    private fun diagnostics(cache: Boolean): Bundle {
        diagnosticsCache?.let { return it }
        val bundle = readDiagnostics()
        if (cache) diagnosticsCache = bundle
        return bundle
    }

    private fun readDiagnostics(): Bundle = Bundle().apply {
        // Older prebuilt libraries may not expose the diagnostic counters.
        try {
            fun duration(index: Int) = when (val ms = VPCore.ruleStartupMetric(index)) {
                -2L -> "pending"
                -1L -> "in-progress"
                else -> "${ms}ms"
            }
            val rules = VPCore.ruleStartupMetric(7)
            val geo = VPCore.ruleStartupMetric(8)
            val detail = if (rules >= 0 && geo >= 0) {
                putInt("remoteRuleCount", rules.toInt())
                putInt("remoteGeoCount", geo.toInt())
                " cacheRead=${duration(5)} cacheParse=${duration(6)} compile=${duration(4)}"
            } else ""
            putString("ruleTiming", "${duration(0)} cacheHits=${VPCore.ruleStartupMetric(1)} " +
                "fetches=${VPCore.ruleStartupMetric(2)} mirrorEligible=${VPCore.ruleStartupMetric(3)}$detail")
        } catch (_: UnsatisfiedLinkError) {
            putString("ruleTiming", "JNI unavailable (ruleStartupMetric)")
        }
    }

    @Synchronized
    fun traffic(stats: VPCore.TrafficStats, rates: TrafficRates) {
        state = Bundle(state).apply {
            putLong("trafficAtMs", rates.sampledAtMs)
            putLong("uploadRate", rates.upload)
            putLong("downloadRate", rates.download)
            putString("upload", stats.uploadBytes.toString())
            putString("download", stats.downloadBytes.toString())
        }
        pushHook?.invoke(true)
    }
}

/**
 * 内核构建信息 `version|commit|build`。旧库没有该符号时返回空串，
 * 诊断报告据此展示"未知"而不是崩在 JNI 上。
 */
internal fun kernelBuildInfo(): String = try {
    com.vpcore.VPCore.coreBuildInfo.orEmpty()
} catch (_: UnsatisfiedLinkError) {
    ""
}

internal const val EXTRA_REPLY = "coreReply"
@Suppress("DEPRECATION")
internal fun Bundle.reply(error: Throwable? = null, data: Bundle = Bundle()) {
    if (error != null) data.putString("message", (error.message ?: error.toString()).take(4096))
    getParcelable<android.os.ResultReceiver>(EXTRA_REPLY)?.send(if (error == null) 0 else 1, data)
}
