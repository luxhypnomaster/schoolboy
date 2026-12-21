package com.github.futpib.iroh_ssh_app

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Bounded, metadata-only diagnostic journal. No terminal payloads or credentials. */
object ScrollDiagnostics {
    private const val ENABLED = true
    private const val NAME = "SKL-DIAG.txt"
    private const val LIMIT = 5L * 1024 * 1024
    private var target: Uri? = null
    private val io = java.util.concurrent.Executors.newSingleThreadExecutor()

    @Synchronized
    fun record(context: Context, event: String, size: Long? = null) {
        if (!ENABLED || Build.VERSION.SDK_INT < 29) return
        if (!event.matches(Regex("[A-Z0-9_]{1,64}"))) return
        try {
            val resolver = context.contentResolver
            val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
            val uri = target ?: run {
                val existing = resolver.query(collection, arrayOf("_id"),
                    "_display_name = ? AND relative_path = ?",
                    arrayOf(NAME, Environment.DIRECTORY_DOWNLOADS + "/"), null)?.use {
                    if (it.moveToFirst()) android.content.ContentUris.withAppendedId(collection, it.getLong(0)) else null
                }
                (existing ?: resolver.insert(collection, ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, NAME)
                    put(MediaStore.Downloads.MIME_TYPE, "text/plain")
                    put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                }) ?: return).also { target = it }
            }
            val length = resolver.query(uri, arrayOf("_size"), null, null, null)?.use {
                if (it.moveToFirst()) it.getLong(0) else 0L
            } ?: 0L
            val runtime = Runtime.getRuntime()
            val line = "${System.currentTimeMillis()} pid=${android.os.Process.myPid()} $event bytes=${size ?: -1} heap=${runtime.totalMemory()-runtime.freeMemory()}\n"
            resolver.openOutputStream(uri, if (length >= LIMIT) "wt" else "wa")?.use {
                if (length >= LIMIT) it.write("ROTATED\n".toByteArray())
                it.write(line.toByteArray())
                it.flush()
            }
        } catch (e: Exception) {
            target = null
            Log.w("SKL-DIAG", "Journal write failed: ${e.javaClass.simpleName}")
        }
    }

    fun register(messenger: BinaryMessenger, context: Context) {
        MethodChannel(messenger, "schoolboy/diag").setMethodCallHandler { call, result ->
            if (call.method != "record") { result.notImplemented(); return@setMethodCallHandler }
            val event = call.argument<String>("event") ?: ""
            val size = call.argument<Number>("size")?.toLong()
            io.execute {
                record(context.applicationContext, event, size)
                android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(null) }
            }
        }
    }
}
