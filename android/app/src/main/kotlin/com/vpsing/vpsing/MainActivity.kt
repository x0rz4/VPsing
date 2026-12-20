package com.vpsing.vpsing

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import com.vpsing.vpsing.vpcore.CoreClient
import com.vpsing.vpsing.vpcore.CoreService
import com.vpsing.vpsing.vpcore.VpCoreVpnService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.InetSocketAddress

class MainActivity : FlutterActivity() {
    companion object {
        private const val FILE_PICKER_REQUEST_CODE = 4102
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 4103
        private const val VPCORE_PERMISSION_REQUEST_CODE = 4104
        private const val DEVICE_CHANNEL = "vpsing/device"
        private const val NETWORK_CHANNEL = "vpsing/network"
        private const val VPCORE_CHANNEL = "vpsing/vpcore"
    }

    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var connectivityManager: ConnectivityManager? = null

    private var pendingFileResult: MethodChannel.Result? = null
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null
    private var pendingVpCoreStartResult: MethodChannel.Result? = null
    private var pendingVpCoreStartIntent: Intent? = null
    private val coreClient by lazy {
        CoreClient(applicationContext, onPushLost = {
            coreChannel?.invokeMethod("statePushLost", null)
        }) { snapshot -> pushCoreState(snapshot) }
    }
    private var coreChannel: MethodChannel? = null
    private var vpnPermissionDialog = false

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == VPCORE_PERMISSION_REQUEST_CODE) {
            vpnPermissionDialog = false
            val result = pendingVpCoreStartResult ?: return
            val startIntent = pendingVpCoreStartIntent
            pendingVpCoreStartResult = null
            pendingVpCoreStartIntent = null
            if (resultCode == Activity.RESULT_OK && startIntent != null) {
                launchVpCoreService(startIntent, result)
            } else {
                result.error(
                    "VPN_PERMISSION_DENIED",
                    "VPN 授权被拒绝",
                    null,
                )
            }
            return
        }
        if (requestCode != FILE_PICKER_REQUEST_CODE) return
        val result = pendingFileResult ?: return
        pendingFileResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        runCatching { copyToPrivateStorage(uri.toString()) }
            .onSuccess(result::success)
            .onFailure { result.error("FILE_IMPORT_FAILED", it.message, null) }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFICATION_PERMISSION_REQUEST_CODE) return
        val result = pendingNotificationPermissionResult ?: return
        pendingNotificationPermissionResult = null
        result.success(
            grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED,
        )
    }

    override fun onDestroy() {
        networkCallback?.let { callback ->
            runCatching { connectivityManager?.unregisterNetworkCallback(callback) }
        }
        networkCallback = null
        cancelVpnRequest()
        coreClient.stopPush()
        coreClient.close()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vpsing/configuration_file")
            .setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                if (call.method != "pickFile") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (pendingFileResult != null) {
                    result.error("PICKER_BUSY", "已有文件选择请求正在处理", null)
                    return@setMethodCallHandler
                }
                pendingFileResult = result
                startActivityForResult(
                    Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        putExtra(
                            Intent.EXTRA_MIME_TYPES,
                            arrayOf("application/json", "application/yaml", "text/yaml", "text/plain", "application/octet-stream"),
                        )
                    },
                    FILE_PICKER_REQUEST_CODE,
                )
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL)
            .setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "isIgnoringBatteryOptimizations" -> result.success(isIgnoringBatteryOptimizations())
                    "requestIgnoreBatteryOptimizations" -> requestIgnoreBatteryOptimizations(result)
                    "getInstalledApplications" -> getInstalledApplications(result)
                    "isWifiConnection" -> result.success(isWifiConnection())
                    "getSupportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                    "tcpLatency" -> probeTcpLatency(call.arguments, result)
                    "requestNotificationPermission" -> requestNotificationPermission(result)
                    "shareFile" -> shareFile(call.arguments, result)
                    else -> result.notImplemented()
                }
            }
        val vpcoreChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, VPCORE_CHANNEL)
        coreChannel = vpcoreChannel
        vpcoreChannel
            .setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "ensureCore" -> result.success(null)
                    "stopCore" -> result.error("VPCORE_LIFECYCLE", "内核随 VPN 连接运行", null)
                    "start" -> startVpCore(call.arguments, result)
                    "stop" -> {
                        cancelVpnRequest()
                        requestVpnStop(result)
                    }
                    "validate" -> validateVpCore(call.arguments, result)
                    "getState" -> coreClient.query(CoreService.GET_STATE) { reply ->
                        reply.onSuccess { data -> result.success(bundleToMap(data)) }
                            .onFailure { result.error("VPCORE_STATE_FAILED", it.message, null) }
                    }
                    // 状态与流量由内核进程主动推送，界面不再高频轮询 getState。
                    "startStatePush" -> {
                        coreClient.startPush(call.argument<Boolean>("traffic") ?: true) { reply ->
                            reply.onSuccess { result.success(it.getBoolean("registered")) }
                                .onFailure { result.error("VPCORE_PUSH_FAILED", it.message, null) }
                        }
                    }
                    "stopStatePush" -> {
                        coreClient.stopPush()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        registerNetworkRestoredChannel(flutterEngine)
    }

    private fun bundleToMap(data: Bundle): Map<String, Any?> =
        data.keySet().associateWith { data.get(it) }

    /** 原生快照推到 Flutter 侧，走与 getState 相同的结果结构（已在主线程）。 */
    private fun pushCoreState(snapshot: Bundle) {
        runCatching { coreChannel?.invokeMethod("statePush", bundleToMap(snapshot)) }
    }

    private fun registerNetworkRestoredChannel(flutterEngine: FlutterEngine) {
        runCatching {
            val channel = MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                NETWORK_CHANNEL,
            )
            val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return
            connectivityManager = manager
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    Handler(Looper.getMainLooper()).post {
                        runCatching { channel.invokeMethod("networkRestored", null) }
                    }
                }
            }
            manager.registerDefaultNetworkCallback(callback)
            networkCallback = callback
        }.onFailure {
            networkCallback = null
        }
    }

    private fun startVpCore(arguments: Any?, result: MethodChannel.Result) {
        val args = arguments as? Map<*, *> ?: run {
            result.error("VPCORE_START_INVALID", "missing arguments", null)
            return
        }
        val intent = coreIntent(VpCoreVpnService::class.java, VpCoreVpnService.ACTION_START)
            .putExtra(
                VpCoreVpnService.EXTRA_MTU,
                (args["mtu"] as? Number)?.toInt() ?: 1400,
            )
            .putStringArrayListExtra(
                VpCoreVpnService.EXTRA_ADDRESSES,
                stringList(args["addresses"]),
            )
            .putStringArrayListExtra(
                VpCoreVpnService.EXTRA_ROUTES,
                stringList(args["routes"]),
            )
            .putStringArrayListExtra(
                VpCoreVpnService.EXTRA_EXCLUDED_ROUTES,
                stringList(args["excludedRoutes"]),
            )
            .putStringArrayListExtra(
                VpCoreVpnService.EXTRA_DNS_SERVERS,
                stringList(args["dnsServers"]),
            )
            .putExtra(
                VpCoreVpnService.EXTRA_IPV6,
                args["ipv6"] as? Boolean ?: false,
            )
            .putExtra(
                VpCoreVpnService.EXTRA_PER_APP_MODE,
                args["perAppMode"] as? String ?: "disabled",
            )
            .putStringArrayListExtra(
                VpCoreVpnService.EXTRA_PER_APP_PACKAGES,
                stringList(args["perAppPackages"]),
            )
            .putExtra(
                VpCoreVpnService.EXTRA_SYSTEM_PROXY,
                args["systemHttpProxyEnabled"] as? Boolean ?: false,
            )
            .putExtra(
                VpCoreVpnService.EXTRA_DYNAMIC_NOTIFICATION,
                args["dynamicNotification"] as? Boolean ?: true,
            )
            .putExtra(
                VpCoreVpnService.EXTRA_PROFILE_NAME,
                args["profileName"] as? String ?: "",
            )
            .putExtra(VpCoreVpnService.EXTRA_CONFIG_PATH, args["configPath"] as? String)
            .putExtra(VpCoreVpnService.EXTRA_LOG_LEVEL, args["logLevel"] as? String ?: "info")
            .putExtra(VpCoreVpnService.EXTRA_API_PORT, (args["apiPort"] as? Number)?.toInt() ?: 0)
            .putExtra(VpCoreVpnService.EXTRA_MIXED_PORT, (args["mixedPort"] as? Number)?.toInt() ?: 0)
            .putExtra(VpCoreVpnService.EXTRA_API_SECRET, args["apiSecret"] as? String)
            .putExtra(VpCoreVpnService.EXTRA_SESSION, args["session"] as? String ?: java.util.UUID.randomUUID().toString())

        if (vpnPermissionDialog) {
            result.error("VPCORE_PERMISSION_BUSY", "VPN 授权请求正在处理", null)
            return
        }
        runCatching {
            val prepareIntent = VpnService.prepare(this)
            if (prepareIntent == null) launchVpCoreService(intent, result)
            else {
                pendingVpCoreStartResult = result
                pendingVpCoreStartIntent = intent
                vpnPermissionDialog = true
                startActivityForResult(prepareIntent, VPCORE_PERMISSION_REQUEST_CODE)
            }
        }.onFailure {
            pendingVpCoreStartResult = null
            pendingVpCoreStartIntent = null
            vpnPermissionDialog = false
            result.error("VPN_PERMISSION_FAILED", it.message, null)
        }
    }

    private fun cancelVpnRequest() {
        pendingVpCoreStartResult?.error("VPN_START_CANCELLED", "VPN 启动已取消", null)
        pendingVpCoreStartResult = null
        pendingVpCoreStartIntent = null
    }

    private fun coreIntent(target: Class<*>, action: String): Intent =
        Intent(this, target).setAction(action)

    private fun requestVpnStop(result: MethodChannel.Result) {
        val intent = Intent(this, VpCoreVpnService::class.java).setAction(VpCoreVpnService.ACTION_STOP)
        coreClient.start(intent) { reply -> reply.onSuccess { result.success(null) }
            .onFailure { result.error("VPCORE_STOP_FAILED", it.message, null) } }
    }

    private fun launchVpCoreService(intent: Intent, result: MethodChannel.Result) {
        coreClient.start(intent) { reply -> reply.onSuccess { result.success(null) }
            .onFailure {
                val code = when {
                    it is java.util.concurrent.TimeoutException -> "VPCORE_TIMEOUT"
                    it.message?.startsWith(VpCoreVpnService.JNI_MISMATCH) == true -> VpCoreVpnService.JNI_MISMATCH
                    else -> "VPCORE_START_FAILED"
                }
                result.error(code, it.message, null)
            } }
    }

    private fun validateVpCore(arguments: Any?, result: MethodChannel.Result) {
        val args = arguments as? Map<*, *> ?: run {
            result.error("VPCORE_VALIDATE_INVALID", "missing arguments", null)
            return
        }
        val config = args["config"] as? String ?: run {
            result.error("VPCORE_VALIDATE_INVALID", "missing config", null)
            return
        }
        Thread {
            val saved = runCatching {
                val file = File.createTempFile("vpcore_validate_", ".yaml", cacheDir)
                try { file.writeText(config); file } catch (e: Throwable) { file.delete(); throw e }
            }
            runOnUiThread {
                saved.onSuccess { file ->
                    val data = android.os.Bundle().apply {
                        putString(VpCoreVpnService.EXTRA_CONFIG_PATH, file.path)
                    }
                    coreClient.query(CoreService.VALIDATE, data) { reply ->
                        file.delete()
                        reply.onSuccess { result.success(it.getString("validationError")) }
                            .onFailure { result.error("VPCORE_VALIDATE_FAILED", it.message, null) }
                    }
                }.onFailure { result.error("VPCORE_VALIDATE_FAILED", it.message, null) }
            }
        }.start()
    }

    private fun stringList(value: Any?): ArrayList<String> {
        val list = value as? List<*> ?: return ArrayList()
        return list.mapNotNull { it as? String }.toCollection(ArrayList())
    }

    private fun getInstalledApplications(result: MethodChannel.Result) {
        runCatching {
            val apps = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getInstalledApplications(PackageManager.ApplicationInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                packageManager.getInstalledApplications(0)
            }
            apps.asSequence()
                .filter { app ->
                    app.packageName != packageName &&
                        packageManager.getLaunchIntentForPackage(app.packageName) != null
                }
                .map { app ->
                    mapOf(
                        "name" to packageManager.getApplicationLabel(app).toString(),
                        "packageName" to app.packageName,
                        "isSystem" to (app.flags and ApplicationInfo.FLAG_SYSTEM != 0),
                    )
                }
                .sortedBy { item -> (item["name"] as String).lowercase() }
                .toList()
        }.onSuccess(result::success)
            .onFailure { result.error("APP_LIST_FAILED", it.message, null) }
    }

    private fun isWifiConnection(): Boolean {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = manager.activeNetwork ?: return false
        val capabilities = manager.getNetworkCapabilities(network) ?: return false
        return capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }

    /**
     * 选取未经过 VPN 的物理网络。VPN 连接期间默认网络是 TUN，
     * 节点测速必须绕开它，否则握手会被隧道转发到节点再绕一圈。
     */
    private fun physicalNetwork(): Network? {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        return manager.allNetworks
            .filter { network ->
                val capabilities = manager.getNetworkCapabilities(network)
                    ?: return@filter false
                capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            }
            .maxByOrNull { network ->
                val validated = manager.getNetworkCapabilities(network)
                    ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
                if (validated) 1 else 0
            }
    }

    /** 绑定物理网络做 TCP 握手，返回握手耗时（毫秒），失败或超时返回 null。 */
    private fun probeTcpLatency(arguments: Any?, result: MethodChannel.Result) {
        val args = arguments as? Map<*, *>
        val host = args?.get("host") as? String
        val port = (args?.get("port") as? Number)?.toInt()
        val timeoutMs = (args?.get("timeoutMs") as? Number)?.toInt() ?: 5000
        if (host.isNullOrEmpty() || port == null) {
            result.error("TCP_LATENCY_INVALID", "missing host or port", null)
            return
        }
        val network = physicalNetwork()
        if (network == null) {
            result.success(null)
            return
        }
        Thread {
            val latency = runCatching {
                // DNS 解析同样走物理网络，且不计入握手耗时。
                val address = network.getByName(host)
                network.socketFactory.createSocket().use { socket ->
                    val startedAt = SystemClock.elapsedRealtime()
                    socket.connect(InetSocketAddress(address, port), timeoutMs)
                    (SystemClock.elapsedRealtime() - startedAt).toInt()
                }
            }.getOrNull()
            Handler(Looper.getMainLooper()).post { result.success(latency) }
        }.start()
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        if (pendingNotificationPermissionResult != null) {
            result.error("NOTIFICATION_PERMISSION_BUSY", "A permission request is already in progress", null)
            return
        }
        pendingNotificationPermissionResult = result
        requestPermissions(
            arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
            NOTIFICATION_PERMISSION_REQUEST_CODE,
        )
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        val manager = getSystemService(Context.POWER_SERVICE) as PowerManager
        return manager.isIgnoringBatteryOptimizations(packageName)
    }

    private fun requestIgnoreBatteryOptimizations(result: MethodChannel.Result) {
        if (isIgnoringBatteryOptimizations()) {
            result.success(null)
            return
        }
        runCatching {
            startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = android.net.Uri.parse("package:$packageName")
                },
            )
        }.onSuccess { result.success(null) }
            .onFailure { result.error("BATTERY_OPTIMIZATION_REQUEST_FAILED", it.message, null) }
    }

    private fun shareFile(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: run {
            result.error("SHARE_FILE_INVALID", "Missing file arguments", null)
            return
        }
        val file = (values["path"] as? String)?.let(::File)
        if (file == null || !file.isFile) {
            result.error("SHARE_FILE_NOT_FOUND", "The file to share was not found", null)
            return
        }
        val mimeType = values["mimeType"] as? String ?: "text/plain"
        val title = values["title"] as? String ?: "Share"
        runCatching {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            startActivity(
                Intent.createChooser(
                    Intent(Intent.ACTION_SEND).apply {
                        type = mimeType
                        putExtra(Intent.EXTRA_STREAM, uri)
                        clipData = ClipData.newRawUri(file.name, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    },
                    title,
                ),
            )
        }.onSuccess { result.success(null) }
            .onFailure { result.error("SHARE_FILE_FAILED", it.message, null) }
    }

    private fun copyToPrivateStorage(uriString: String): String {
        val uri = android.net.Uri.parse(uriString)
        val filename = contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (cursor.moveToFirst() && index >= 0) cursor.getString(index) else null
        } ?: "subscription.json"
        val importDir = File(filesDir, "imports").apply { mkdirs() }
        val target = File(importDir, "${System.currentTimeMillis()}_${filename.replace(Regex("[^A-Za-z0-9._-]"), "_")}")
        contentResolver.openInputStream(uri).use { input ->
            requireNotNull(input) { "无法读取所选文件" }
            target.outputStream().use(input::copyTo)
        }
        return target.absolutePath
    }
}
