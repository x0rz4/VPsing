package com.vpsing.vpsing

import android.app.Application
import com.tencent.mmkv.MMKV

class VpsingApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        MMKV.initialize(this)
    }
}
