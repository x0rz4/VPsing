package com.vpsing.vpsing.vpcore

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.IpPrefix
import android.net.Network
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import com.vpsing.vpsing.MainActivity
import com.vpsing.vpsing.R
import com.vpcore.VPCore
import java.io.File
import java.net.InetAddress
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * vp_core 的 Android 宿主。
 *
 * 只做 VpnService 生命周期、Builder 参数、通知和流量轮询；
 * 节点/测速/模式全部由 Dart 通过回环控制器 API 完成。
 */
class VpCoreVpnService : VpnService() {
    companion object {
        const val ACTION_START = "com.vpsing.vpsing.vpcore.START"
        const val ACTION_STOP = "com.vpsing.vpsing.vpcore.STOP"
        const val START_TIMEOUT_MS = 120_000L
        const val JNI_MISMATCH = "VPCORE_JNI_MISMATCH"

        const val EXTRA_MTU = "mtu"
        const val EXTRA_ADDRESSES = "addresses"
        const val EXTRA_ROUTES = "routes"
        const val EXTRA_EXCLUDED_ROUTES = "excludedRoutes"
        const val EXTRA_DNS_SERVERS = "dnsServers"
        const val EXTRA_IPV6 = "ipv6"
        const val EXTRA_PER_APP_MODE = "perAppMode"
        const val EXTRA_PER_APP_PACKAGES = "perAppPackages"
        const val EXTRA_SYSTEM_PROXY = "systemHttpProxy"
        const val EXTRA_DYNAMIC_NOTIFICATION = "dynamicNotification"
        const val EXTRA_PROFILE_NAME = "profileName"
        const val EXTRA_CONFIG_PATH = "configPath"
        const val EXTRA_LOG_LEVEL = "logLevel"
        const val EXTRA_API_PORT = "apiPort"
        const val EXTRA_MIXED_PORT = "coreMixedPort"
        const val EXTRA_API_SECRET = "apiSecret"
        const val EXTRA_SESSION = "vpnSession"

        private const val TAG = "VpCoreVpnService"
        private const val CHANNEL_ID = "vpcore"
        private const val NOTIFICATION_ID = 2
    }

    private val main = Handler(Looper.getMainLooper())
    @Volatile private var latestStart = 0
    @Volatile private var revoked = false
    @Volatile private var destroyed = false
    @Volatile private var profileName = ""
    private var trafficTask: ScheduledFuture<*>? = null
    @Volatile private var lastNotification: String? = null
    private var vpnInterface: ParcelFileDescriptor? = null
    private var runningGeneration: String? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val networkTimer = NetworkCleanupTimer { due, run ->
        val delay = (due - SystemClock.elapsedRealtime()).coerceAtLeast(0)
        val task = ResidentCore.worker.schedule({ run() }, delay, TimeUnit.MILLISECONDS)
        val cancel: () -> Unit = { task.cancel(false) }
        cancel
    }
    private val networkChanges = NetworkChangeCoalescer()
    private var mixedPort = 0

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        latestStart = startId
        val start = intent?.action == ACTION_START
        if (start) revoked = false else cancelPreparation()
        profileName = intent?.getStringExtra(EXTRA_PROFILE_NAME) ?: profileName
        try {
            // STOP can also be delivered via startForegroundService, even if already disconnected.
            val initial = if (start) "正在连接…" else "正在断开…"
            lastNotification = initial
            enterForeground(buildNotification(initial))
        } catch (e: RuntimeException) {
            intent?.extras?.reply(e)
            stopSelfResult(startId)
            return START_NOT_STICKY
        }
        ResidentCore.worker.execute {
            val startedAt = SystemClock.elapsedRealtime()
            var stageAt = startedAt
            val durations = mutableListOf<String>()
            fun recordStage() {
                val now = SystemClock.elapsedRealtime()
                if (ResidentCore.startupStage.isNotEmpty()) {
                    durations.add("${ResidentCore.startupStage}=${now - stageAt}ms")
                }
                stageAt = now
                ResidentCore.startupTiming = "已完成阶段=${now - startedAt}ms " + durations.joinToString(" ")
            }
            val replied = AtomicBoolean()
            fun reply(error: Throwable? = null): Boolean {
                if (!replied.compareAndSet(false, true)) return false
                intent?.extras?.reply(error)
                return true
            }
            fun stage(label: String) {
                recordStage()
                ResidentCore.stageStartedAt = stageAt
                ResidentCore.startupStage = label
                check(!destroyed && !revoked && startId == latestStart && !replied.get()) { "VPN 启动已取消" }
            }
            // JNI runs on the single core worker. A timer on that worker cannot
            // fire if native startup itself blocks.
            val finished = AtomicBoolean()
            val watchdog = Runnable {
                val message = "VPN 启动超时（${ResidentCore.startupStage}）"
                if (!reply(IllegalStateException(message))) return@Runnable
                cancelPreparation()
                Log.e(TAG, message)
                main.postDelayed({
                    // A stuck JNI call cannot be interrupted by a queued STOP.
                    // Only reset the isolated VPN process if cleanup also stalls.
                    if (!finished.get() && inCoreProcess()) {
                        android.os.Process.killProcess(android.os.Process.myPid())
                    }
                }, 2_000L)
            }
            if (start) main.postDelayed(watchdog, START_TIMEOUT_MS)
            val result = runCatching {
                if (start && intent != null) {
                    stage("准备 VPN")
                    val generation = intent.getStringExtra(EXTRA_SESSION) ?: java.util.UUID.randomUUID().toString()
                    check(!destroyed && VpnService.prepare(this) == null) { "VPN 授权已撤销" }
                    if (runningGeneration == generation) {
                        updateNotification("已连接")
                        return@runCatching
                    }
                    cleanupCoreAndTun()
                    ResidentCore.publish("starting", session = generation)
                    stage("校验内核接口 attachTun")
                    VPCore.checkTunBridge()
                    stage("读取配置")
                    val file = File(requireNotNull(intent.getStringExtra(EXTRA_CONFIG_PATH)))
                    val config = file.readText()
                    val apiPort = intent.getIntExtra(EXTRA_API_PORT, 0)
                    val secret = requireNotNull(intent.getStringExtra(EXTRA_API_SECRET))
                    mixedPort = intent.getIntExtra(EXTRA_MIXED_PORT, 0)
                    require(apiPort in 1..65535 && mixedPort in 1..65535) { "内核端口无效" }
                    stage("校验配置")
                    VPCore.checkConfig(config).getOrThrow()
                    stage("绑定 socket 保护器")
                    VPCore.bindVpnService(this).also { check(it) { "绑定 VPN socket protect 失败" } }
                    VPCore.setupLogger(intent.getStringExtra(EXTRA_LOG_LEVEL) ?: "info")
                    stage("启动内核")
                    // No Android routes until the router and local API are usable.
                    VPCore.startCore(config).onFailure {
                        ResidentCore.startupStage = "启动内核/${nativeFailureCategory(it.message.orEmpty())}"
                    }.getOrThrow()
                    stage("等待控制器")
                    awaitController(apiPort, secret)
                    stage("建立 TUN")
                    check(VpnService.prepare(this) == null) { "VPN 授权已撤销" }
                    val iface = establishTun(intent)
                    vpnInterface = iface
                    stage("挂接 TUN")
                    VPCore.attachVpnInterface(iface).getOrThrow()
                    stage("注册网络监听")
                    registerUnderlyingNetworkCallback()
                    stage("确认连接")
                    recordStage()
                    ResidentCore.publish("started", apiPort = apiPort, mixedPort = mixedPort, session = generation)
                    check(reply()) { "VPN 启动超时" }
                    runningGeneration = generation
                    runCatching { scheduleTraffic(intent.getBooleanExtra(EXTRA_DYNAMIC_NOTIFICATION, true)) }
                        .onFailure { Log.w(TAG, "Traffic reporting unavailable", it) }
                    runCatching { updateNotification("已连接") }.onFailure { Log.w(TAG, "Notification failed", it) }
                } else {
                    disconnect(startId)
                }
            }
            val failure = result.exceptionOrNull()?.let {
                if (it is UnsatisfiedLinkError) {
                    IllegalStateException("$JNI_MISMATCH (${ResidentCore.startupStage})")
                } else it
            }
            if (failure != null) {
                Log.w(TAG, "VPN command failed", failure)
                if (runningGeneration == null && failure !is java.util.concurrent.CancellationException) {
                    runCatching { cleanupCoreAndTun() }.onFailure { Log.e(TAG, "VPN cleanup failed", it) }
                    ResidentCore.publish("error", failure.message ?: failure.toString())
                    finish(startId)
                }
            }
            finished.set(true)
            main.removeCallbacks(watchdog)
            reply(failure)
            if (start) {
                if (failure != null) recordStage()
                ResidentCore.startupStage = ""
            }
        }
        return START_NOT_STICKY
    }

    private fun inCoreProcess(): Boolean {
        val name = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            android.app.Application.getProcessName()
        } else {
            getSystemService(android.app.ActivityManager::class.java)?.runningAppProcesses
                ?.firstOrNull { it.pid == android.os.Process.myPid() }?.processName
        }
        return name == "$packageName:vpcore"
    }

    private fun cancelPreparation() {
        if (ResidentCore.startupStage != "启动内核") return
        try {
            VPCore.cancelStartup()
        } catch (_: UnsatisfiedLinkError) {
            // A queued stop or the watchdog still handles cleanup.
            Log.w(TAG, "$JNI_MISMATCH (cancelStartup)")
        }
    }

    // Inherit VpnService.onBind: Android needs its internal binder to deliver onRevoke.
    override fun onRevoke() {
        revoked = true
        cancelPreparation()
        val id = latestStart
        ResidentCore.worker.execute { runCatching { disconnect(id) }.onFailure { Log.e(TAG, "Revoke failed", it) } }
    }

    private fun finish(id: Int) = main.post {
        if (!destroyed && id == latestStart) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelfResult(id)
        }
    }

    // Only called on ResidentCore.worker. Stop native before releasing the host-owned PFD.
    internal fun disconnect(id: Int = latestStart) {
        lastNotification = null
        ResidentCore.publish("stopping")
        trafficTask?.cancel(false)
        trafficTask = null
        val result = runCatching { cleanupCoreAndTun() }
        if (result.isSuccess) ResidentCore.publish("stopped", revoked = revoked)
        else ResidentCore.publish("error", result.exceptionOrNull()?.message ?: "VPN 停止失败", revoked = revoked)
        finish(id)
        result.getOrThrow()
    }

    private fun cleanupCoreAndTun() {
        trafficTask?.cancel(false)
        trafficTask = null
        var failure: Throwable? = null
        unregisterUnderlyingNetworkCallback()
        if (VPCore.active) runCatching { VPCore.stopCore().getOrThrow() }.onFailure { failure = it }
        runCatching { VPCore.bindVpnService(null) }.onFailure { if (failure == null) failure = it }
        runningGeneration = null
        mixedPort = 0
        vpnInterface?.let { iface ->
            runCatching { iface.close() }.onFailure {
                Log.w(TAG, "关闭 TUN 描述符失败", it)
                if (failure == null) failure = it
            }
        }
        vpnInterface = null
        failure?.let { throw it }
    }

    override fun onDestroy() {
        destroyed = true
        cancelPreparation()
        ResidentCore.worker.execute {
            runCatching { cleanupCoreAndTun() }.onFailure { Log.e(TAG, "Core/TUN cleanup on destroy failed", it) }
            runningGeneration = null
            if (ResidentCore.state.getString("state") != "error") ResidentCore.publish("stopped", revoked = revoked)
        }
        super.onDestroy()
    }

    /**
     * 进入前台服务。Android 14 起必须显式声明服务类型，与清单里的
     * specialUse 保持一致；缺失会让服务启动即被系统拒绝。
     */
    private fun enterForeground(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun establishTun(intent: Intent): ParcelFileDescriptor {
        val builder = Builder()
            .setSession(intent.getStringExtra(EXTRA_PROFILE_NAME).orEmpty().ifEmpty { "VPsing" })
            .setMtu(intent.getIntExtra(EXTRA_MTU, 1400))
            .setBlocking(false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)

        addAddresses(builder, intent.getStringArrayListExtra(EXTRA_ADDRESSES))
        addRoutes(builder, intent.getStringArrayListExtra(EXTRA_ROUTES))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            addExcludedRoutes(builder, intent.getStringArrayListExtra(EXTRA_EXCLUDED_ROUTES))
        }
        addDnsServers(builder, intent.getStringArrayListExtra(EXTRA_DNS_SERVERS))
        applyPerApp(builder, intent.getStringExtra(EXTRA_PER_APP_MODE),
            intent.getStringArrayListExtra(EXTRA_PER_APP_PACKAGES))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && intent.getBooleanExtra(EXTRA_SYSTEM_PROXY, false)) {
            val port = intent.getIntExtra(EXTRA_MIXED_PORT, 0)
            if (port in 1..65535) builder.setHttpProxy(ProxyInfo.buildDirectProxy("127.0.0.1", port))
        }
        return builder.establish() ?: error("无法建立 TUN（VPN 授权被拒绝）")
    }

    private fun registerUnderlyingNetworkCallback() {
        val manager = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        networkChanges.clear()
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                ResidentCore.worker.execute {
                    if (networkCallback !== this || destroyed) return@execute
                    scheduleNetworkCleanup(
                        networkChanges.onAvailable(network.networkHandle, SystemClock.elapsedRealtime())
                    )
                }
            }

            override fun onLost(network: Network) {
                ResidentCore.worker.execute {
                    if (networkCallback !== this || destroyed) return@execute
                    scheduleNetworkCleanup(
                        networkChanges.onLost(network.networkHandle, SystemClock.elapsedRealtime())
                    )
                }
            }
        }
        runCatching { manager.registerDefaultNetworkCallback(callback) }
            .onSuccess { connectivityManager = manager; networkCallback = callback }
            .onFailure { Log.w(TAG, "注册底层网络监听失败", it) }
    }

    /**
     * 网络变化按窗口合并后再清理：Wi-Fi ↔ 移动切换时 onLost/onAvailable 会接连
     * 到达，逐个清理会打断刚建立的新连接。窗口内的重复事件只保留最后一次，
     * 旧令牌的到期回调直接作废。
     */
    private fun scheduleNetworkCleanup(pending: NetworkChangeCoalescer.Pending?) {
        networkTimer.update(pending) { token ->
            if (!destroyed && networkChanges.flush(token) && VPCore.active) {
                runCatching { VPCore.notifyNetworkChanged().getOrThrow() }
                    .onFailure { Log.w(TAG, "通知内核底层网络变化失败", it) }
            }
        }
    }

    private fun unregisterUnderlyingNetworkCallback() {
        networkTimer.clear()
        networkChanges.clear()
        val manager = connectivityManager
        val callback = networkCallback
        if (manager != null && callback != null) {
            runCatching { manager.unregisterNetworkCallback(callback) }
                .onFailure { Log.w(TAG, "注销底层网络监听失败", it) }
        }
        connectivityManager = null
        networkCallback = null
    }

    /** Return only fixed labels; native messages can contain subscription credentials. */
    private fun nativeFailureCategory(message: String): String {
        val lower = message.lowercase(java.util.Locale.ROOT)
        return when {
            "no such file" in lower -> "文件不存在"
            "permission denied" in lower || "operation not permitted" in lower -> "权限不足"
            "address already in use" in lower -> "端口被占用"
            "rule-provider" in lower -> "规则集加载失败"
            "规则编译失败" in message -> "规则编译失败"
            "节点" in message || "outbound" in lower -> "出站配置错误"
            "dns" in lower -> "DNS 初始化失败"
            "tun" in lower -> "TUN 初始化失败"
            "已在运行" in message -> "已有内核运行"
            else -> "初始化错误"
        }
    }

    private fun awaitController(port: Int, secret: String) {
        val url = java.net.URL("http://127.0.0.1:$port/version")
        val deadline = SystemClock.elapsedRealtime() + 5000
        while (true) {
            val request = url.openConnection(java.net.Proxy.NO_PROXY) as java.net.HttpURLConnection
            try {
                request.instanceFollowRedirects = false
                request.connectTimeout = 500
                request.readTimeout = 500
                request.setRequestProperty("Authorization", "Bearer $secret")
                check(request.responseCode == 200) { "控制器未就绪 (HTTP ${request.responseCode})" }
                return
            } catch (e: java.io.IOException) {
                if (SystemClock.elapsedRealtime() >= deadline) throw IllegalStateException("内核控制器未就绪", e)
            } finally { request.disconnect() }
            Thread.sleep(50)
        }
    }

    private fun scheduleTraffic(dynamic: Boolean) {
        val initial = VPCore.queryTraffic()
        val meter = TrafficMeter(initial.uploadBytes, initial.downloadBytes, SystemClock.elapsedRealtime())
        trafficTask = ResidentCore.worker.scheduleWithFixedDelay({
            if (!destroyed && VPCore.active) runCatching {
                // The supervisor stays alive throughout backoff. Only release the
                // Android interface after recovery has ended, even with no UI.
                if (VPCore.tunTerminated()) {
                    val id = latestStart
                    runCatching { cleanupCoreAndTun() }
                        .onFailure { Log.e(TAG, "TUN cleanup failed", it) }
                    ResidentCore.publish("error", "隧道恢复失败，已释放 VPN")
                    finish(id)
                    return@runCatching
                }
                val stats = VPCore.queryTraffic()
                val rates = meter.sample(stats.uploadBytes, stats.downloadBytes, SystemClock.elapsedRealtime())
                    ?: return@runCatching
                ResidentCore.traffic(stats, rates)
                if (dynamic) updateNotification("${formatRate(rates.upload)} ↑  ${formatRate(rates.download)} ↓")
            }
        }, 1, 1, TimeUnit.SECONDS)
    }

    private fun addAddresses(builder: Builder, values: List<String>?) {
        values.orEmpty().forEach { value ->
            val (address, prefix) = splitCidr(value)
            builder.addAddress(address, prefix)
        }
    }

    private fun addRoutes(builder: Builder, values: List<String>?) {
        values.orEmpty().forEach { value ->
            val (address, prefix) = splitCidr(value)
            builder.addRoute(address, prefix)
        }
    }

    private fun addExcludedRoutes(builder: Builder, values: List<String>?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        values.orEmpty().forEach { value ->
            val (address, prefix) = splitCidr(value)
            runCatching {
                builder.excludeRoute(
                    IpPrefix(InetAddress.getByName(address), prefix),
                )
            }
        }
    }

    private fun addDnsServers(builder: Builder, values: List<String>?) {
        values.orEmpty().forEach { value ->
            runCatching { builder.addDnsServer(value) }
        }
    }

    private fun applyPerApp(
        builder: Builder,
        mode: String?,
        packages: List<String>?,
    ) {
        val list = packages.orEmpty()

        // Builder 不允许 allowed 与 disallowed 混用（后者会抛异常）。
        // include 模式下宿主不在允许列表里；其他模式同样排除宿主 UID。
        // 内核启动时的规则下载/系统 DNS 不一定经过 socket protect，不能被路由回尚未启动的数据面。
        if (mode == "include") {
            // 导入的名单也可能含宿主或已卸载的包。空允许列表会让所有 UID 进入 VPN。
            var hasAllowedApp = false
            for (pkg in list) {
                try {
                    @Suppress("DEPRECATION")
                    val uid = packageManager.getApplicationInfo(pkg, 0).uid
                    if (uid == applicationInfo.uid) continue
                    builder.addAllowedApplication(pkg)
                    hasAllowedApp = true
                } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
                    // 应用已卸载，继续处理其他包。
                }
            }
            require(hasAllowedApp) { "仅代理所选应用需要至少一个已安装的非 VPN 宿主应用" }
            return
        }
        builder.addDisallowedApplication(packageName)
        if (mode == "exclude") {
            list.filter { it != packageName }.forEach { pkg ->
                runCatching { builder.addDisallowedApplication(pkg) }
            }
        }
    }

    private fun splitCidr(value: String): Pair<String, Int> {
        val parts = value.trim().split('/')
        val address = parts[0]
        val fallback = if (address.contains(':')) 128 else 32
        val prefix = parts.getOrNull(1)?.toIntOrNull()?.coerceIn(0, fallback)
            ?: fallback
        return address to prefix
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "VPN 连接状态",
                NotificationManager.IMPORTANCE_LOW,
            ),
        )
    }

    private fun buildNotification(content: String): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, VpCoreVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("VPsing VPN")
            .setContentText(content)
            .setSubText(profileName.ifEmpty { null })
            .setSmallIcon(R.drawable.ic_stat_vpn)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            // Android 12+ 默认把前台服务通知延迟最多 10 秒才显示。
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(contentIntent)
            .addAction(0, "断开", stopIntent)
            .build()
    }

    @Synchronized
    private fun updateNotification(content: String) {
        // 速率不变时重复 notify 只会唤醒通知栏，内容相同就跳过。
        if (content == lastNotification) return
        lastNotification = content
        val manager = getSystemService(NotificationManager::class.java)
        manager.notify(NOTIFICATION_ID, buildNotification(content))
    }
}
