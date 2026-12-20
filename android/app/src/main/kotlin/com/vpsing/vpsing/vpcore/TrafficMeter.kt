package com.vpsing.vpsing.vpcore

import java.util.Locale
import kotlin.math.roundToLong

/** Payload bytes per second, sampled once for both Android and Flutter. */
internal data class TrafficRates(val upload: Long, val download: Long, val sampledAtMs: Long)

internal class TrafficMeter(
    private var lastUpload: Long,
    private var lastDownload: Long,
    private var lastMs: Long,
) {
    fun sample(upload: Long, download: Long, nowMs: Long): TrafficRates? {
        val elapsed = nowMs - lastMs
        if (elapsed <= 0) return null
        fun rate(total: Long, last: Long): Long =
            if (total <= last) 0L else ((total - last) * 1000.0 / elapsed).roundToLong()

        val rates = TrafficRates(rate(upload, lastUpload), rate(download, lastDownload), nowMs)
        lastUpload = upload
        lastDownload = download
        lastMs = nowMs
        return rates
    }
}

// Decimal units, matching the home screen. Round only after taking the delta.
internal fun formatRate(bytes: Long): String = when {
    bytes >= 1_000_000 -> String.format(Locale.US, "%.2f MB/s", bytes / 1_000_000.0)
    bytes >= 1_000 -> String.format(Locale.US, "%.2f KB/s", bytes / 1_000.0)
    else -> "$bytes B/s"
}
