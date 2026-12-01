package com.basra.storemanager.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * خطة الاستيراد (المرحلة 5): ملف جدول وصل بـ«مشاركة» أو «فتح بواسطة».
 *
 * ينسخه إلى ذاكرة التطبيق المؤقتة (المصدر content:// لا يُقرأ من Dart)، ثم
 * يحفظ المسار وينبّه Dart، وDart يسحبه بـ takePending فلا يضيع ملف وصل قبل
 * جاهزية الواجهة. Dart يحذف النسخة بعد قراءتها.
 */
object SharedFileChannel {
  private const val CHANNEL = "naboo/shared_file"
  private const val MAX_BYTES = 25L * 1024 * 1024
  private val EXTENSIONS =
    setOf(
      "xlsx", "xlsm", "xls", "csv", "tsv", "txt", "db", "sqlite", "sqlite3",
      "docx", "ods", "htm", "html", "xml", "json", "vcf", "zip",
    )

  private var channel: MethodChannel? = null
  @Volatile private var pendingPath: String? = null
  private val main = Handler(Looper.getMainLooper())

  fun register(engine: FlutterEngine) {
    channel =
      MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
        it.setMethodCallHandler { call, result ->
          if (call.method == "takePending") {
            val p = pendingPath
            pendingPath = null
            result.success(p)
          } else {
            result.notImplemented()
          }
        }
      }
  }

  /** يُستدعى من onCreate وonNewIntent. يعيد true إن كانت النية ملفاً لنا. */
  fun handle(activity: Activity, intent: Intent?): Boolean {
    val uri = fileUri(intent) ?: return false
    val resolver = activity.applicationContext.contentResolver
    val cacheDir = activity.cacheDir
    Thread {
      try {
        val name = safeName(displayName(activity, uri) ?: uri.lastPathSegment ?: "")
        val ext = name.substringAfterLast('.', "").lowercase()
        if (ext !in EXTENSIONS) return@Thread
        val dir = File(cacheDir, "shared_import").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val out = File(dir, name)
        var total = 0L
        resolver.openInputStream(uri)?.use { input ->
          out.outputStream().use { o ->
            val buf = ByteArray(64 * 1024)
            while (true) {
              val n = input.read(buf)
              if (n < 0) break
              total += n
              if (total > MAX_BYTES) break
              o.write(buf, 0, n)
            }
          }
        } ?: return@Thread
        if (total > MAX_BYTES) {
          out.delete()
          return@Thread
        }
        pendingPath = out.absolutePath
        main.post { channel?.invokeMethod("onFile", null) }
      } catch (_: Exception) {
      }
    }.start()
    return true
  }

  private fun fileUri(intent: Intent?): Uri? {
    if (intent == null) return null
    return when (intent.action) {
      Intent.ACTION_SEND -> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
          intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
          @Suppress("DEPRECATION")
          intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }
      }
      Intent.ACTION_VIEW -> intent.data?.takeIf { it.scheme == "content" }
      else -> null
    }
  }

  private fun displayName(activity: Activity, uri: Uri): String? =
    try {
      activity.contentResolver
        .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
        ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
    } catch (_: Exception) {
      null
    }

  private fun safeName(raw: String): String {
    val n = raw.substringAfterLast('/').replace(Regex("[\\\\:*?\"<>|]"), "_").trim()
    return n.ifEmpty { "file" }.take(120)
  }
}
