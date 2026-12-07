package ua.pidkrylom

import android.content.Context
import android.content.Intent
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.util.concurrent.TimeUnit

/**
 * Автооновлення «Під Крилом»: сайт публікує version.json з номером
 * останньої збірки, а APK лежить у GitHub Releases.
 */
object Updater {
    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    private const val APK_URL = "https://github.com/pidkrylom/pidkrylom.github.io/releases/latest/download/pid-krylom.apk"

    data class Info(val versionCode: Int, val versionName: String)

    fun currentVersion(): Int = BuildConfig.VERSION_CODE

    /** Остання версія на сайті або null, якщо нічого нового */
    fun checkNewer(): Info? {
        val req = Request.Builder()
            .url("${BuildConfig.SITE_URL}/version.json?t=${System.currentTimeMillis()}")
            .header("Cache-Control", "no-cache")
            .build()
        client.newCall(req).execute().use { r ->
            if (!r.isSuccessful) return null
            val j = JSONObject(r.body?.string().orEmpty())
            val code = j.optInt("versionCode", 0)
            return if (code > currentVersion()) Info(code, j.optString("versionName", "")) else null
        }
    }

    /** Завантажити APK; onProgress отримує відсотки 0..100 (або -1, якщо розмір невідомий) */
    fun download(context: Context, onProgress: (Int) -> Unit): File {
        val dir = File(context.cacheDir, "updates").apply { mkdirs() }
        val out = File(dir, "pid-krylom.apk")
        val req = Request.Builder().url(APK_URL).build()
        client.newCall(req).execute().use { r ->
            if (!r.isSuccessful) throw java.io.IOException("HTTP ${r.code}")
            val body = r.body ?: throw java.io.IOException("empty")
            val total = body.contentLength()
            body.byteStream().use { input ->
                out.outputStream().use { output ->
                    val buf = ByteArray(64 * 1024)
                    var read: Int
                    var done = 0L
                    var last = -2
                    while (input.read(buf).also { read = it } >= 0) {
                        output.write(buf, 0, read)
                        done += read
                        val p = if (total > 0) (done * 100 / total).toInt() else -1
                        if (p != last) { last = p; onProgress(p) }
                    }
                }
            }
        }
        return out
    }

    /** Відкрити системне вікно «Оновити додаток?» */
    fun install(context: Context, apk: File) {
        // Дві хвилини Бубо не заважає в установнику
        Prefs(context).setupUntil = System.currentTimeMillis() + 180_000L
        val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.files", apk)
        context.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }
}
