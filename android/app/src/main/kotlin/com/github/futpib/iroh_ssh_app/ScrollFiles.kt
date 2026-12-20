package com.github.futpib.iroh_ssh_app

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

internal class ScrollFiles(private val activity: MainActivity, private val channel: MethodChannel) {
    companion object {
        const val IMPORT = 59101
        const val EXPORT = 59102
        private const val LIMIT = 8 * 1024 * 1024
    }

    private val executor = Executors.newSingleThreadExecutor()
    private var picker: MethodChannel.Result? = null
    private var exportSource: File? = null
    private var pendingShare: String? = null

    fun takeSharedFile(): String? = pendingShare.also { pendingShare = null }

    fun receive(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND) return
        val uri = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        } ?: intent.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
        val text = if (uri == null) intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString() else null
        if (uri == null && text == null) return
        executor.execute {
            try {
                val path = if (uri != null) readUri(uri) else {
                    val bytes = text!!.toByteArray(Charsets.UTF_8)
                    require(bytes.size <= LIMIT) { "Текст превышает 8 МиБ." }
                    File.createTempFile("scroll-in-", ".txt", activity.cacheDir).apply {
                        writeBytes(bytes)
                    }.absolutePath
                }
                activity.runOnUiThread {
                    pendingShare?.let { File(it).delete() }
                    pendingShare = path
                    channel.invokeMethod("sharedFile", null)
                }
            } catch (error: Exception) {
                activity.runOnUiThread { channel.invokeMethod("fileError", error.message) }
            }
        }
    }

    fun importFile(result: MethodChannel.Result) {
        check(picker == null) { "Диалог файлов уже открыт." }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(
                "text/plain", "text/markdown", "text/x-markdown", "application/octet-stream",
            ))
            addCategory(Intent.CATEGORY_OPENABLE)
        }
        activity.startActivityForResult(intent, IMPORT)
        picker = result
    }

    fun exportFile(path: String, share: Boolean, result: MethodChannel.Result) {
        check(picker == null) { "Диалог файлов уже открыт." }
        val file = File(path).canonicalFile
        val root = File(activity.cacheDir, "scroll-exports").canonicalFile
        require(file.parentFile == root && file.isFile) { "Файл экспорта недоступен." }
        if (share) {
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.scroll.files", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri("Отчёт Свитка", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(Intent.createChooser(send, "Поделиться отчётом"))
            result.success(null)
        } else {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                type = "text/plain"
                addCategory(Intent.CATEGORY_OPENABLE)
                putExtra(Intent.EXTRA_TITLE, file.name)
            }
            activity.startActivityForResult(intent, EXPORT)
            picker = result
            exportSource = file
        }
    }

    fun onResult(request: Int, code: Int, data: Intent?) {
        if (request != IMPORT && request != EXPORT) return
        val result = picker ?: return
        picker = null
        val source = exportSource
        exportSource = null
        val uri = data?.data
        if (code != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        executor.execute {
            try {
                val path = if (request == IMPORT) {
                    readUri(uri)
                } else {
                    val output = activity.contentResolver.openOutputStream(uri, "wt")
                        ?: error("Файл недоступен для записи.")
                    output.use { sink -> checkNotNull(source).inputStream().use { it.copyTo(sink) } }
                    null
                }
                activity.runOnUiThread { result.success(path) }
            } catch (error: Exception) {
                activity.runOnUiThread { result.error("scroll_file", error.message, null) }
            }
        }
    }

    private fun readUri(uri: Uri): String {
        require(uri.scheme == "content") { "Требуется системная ссылка на файл." }
        val input = activity.contentResolver.openInputStream(uri) ?: error("Файл недоступен.")
        val file = File.createTempFile("scroll-in-", ".txt", activity.cacheDir)
        try {
            input.use { stream ->
                file.outputStream().use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    var total = 0
                    while (true) {
                        val count = stream.read(buffer)
                        if (count < 0) break
                        total += count
                        require(total <= LIMIT) { "Файл превышает 8 МиБ." }
                        output.write(buffer, 0, count)
                    }
                }
            }
        } catch (error: Exception) {
            file.delete()
            throw error
        }
        return file.absolutePath
    }

    fun close() = executor.shutdown()
}
