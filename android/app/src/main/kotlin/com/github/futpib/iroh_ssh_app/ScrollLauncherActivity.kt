package com.github.futpib.iroh_ssh_app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import flutter.overlay.window.flutter_overlay_window.OverlayService
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.JSONMessageCodec

class ScrollLauncherActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val engine = FlutterEngineCache.getInstance().get("myCachedEngine")
        if (OverlayService.isRunning && engine != null && MainActivity.hasActivity()) {
            BasicMessageChannel<Any>(engine.dartExecutor, MainActivity.OVERLAY_MESSAGE_CHANNEL, JSONMessageCodec.INSTANCE)
                .send(mapOf("scroll" to "showExisting"))
        } else {
            startActivity(Intent(this, MainActivity::class.java).apply {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            })
        }
        finish()
    }
}
