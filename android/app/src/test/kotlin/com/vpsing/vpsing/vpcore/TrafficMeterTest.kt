package com.vpsing.vpsing.vpcore

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TrafficMeterTest {
    @Test fun usesElapsedTimeWithoutCountingEarlierTraffic() {
        val meter = TrafficMeter(3_000_000_000L, 25_000, 100)
        assertNull(meter.sample(3_000_000_999L, 26_000, 100))
        assertEquals(TrafficRates(1000, 2_000_000, 1600),
            meter.sample(3_000_001_500L, 3_025_000, 1600))
        assertEquals(TrafficRates(0, 0, 2600), meter.sample(3_000_001_500L, 3_025_000, 2600))
    }

    @Test fun resetRebasesEachDirectionWithoutASpike() {
        val meter = TrafficMeter(500, 100, 0)
        assertEquals(TrafficRates(0, 200, 500), meter.sample(10, 200, 500))
        assertEquals(TrafficRates(15, 0, 1500), meter.sample(25, 1, 1500))
    }

    @Test fun decimalUnitsMatchTheHomeScreen() {
        assertEquals("999 B/s", formatRate(999))
        assertEquals("1.00 KB/s", formatRate(1000))
        assertEquals("1.25 MB/s", formatRate(1_250_000))
    }
}
