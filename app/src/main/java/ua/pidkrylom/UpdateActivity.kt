package ua.pidkrylom

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.Executors

/** «Є нова версія!» — одна кнопка, і Бубо сам завантажує й ставить оновлення. */
class UpdateActivity : Activity() {

    companion object {
        const val EXTRA_NAME = "version_name"

        /** Перевірити оновлення у фоні й показати вікно, якщо є нова версія */
        fun checkAndOffer(c: Context, force: Boolean = false) {
            val prefs = Prefs(c)
            if (!force && System.currentTimeMillis() < prefs.updateSnoozeUntil) return
            Thread {
                val info = runCatching { Updater.checkNewer() }.getOrNull() ?: return@Thread
                c.startActivity(
                    Intent(c, UpdateActivity::class.java)
                        .putExtra(EXTRA_NAME, info.versionName)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }.start()
        }
    }

    private val io = Executors.newSingleThreadExecutor()
    private var progress: TextView? = null
    private var waitingPermission = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        showOffer()
    }

    override fun onResume() {
        super.onResume()
        // Повернулися з налаштувань «Встановлення невідомих додатків»
        if (waitingPermission && packageManager.canRequestPackageInstalls()) {
            waitingPermission = false
            startDownload()
        }
    }

    override fun onDestroy() {
        io.shutdownNow()
        super.onDestroy()
    }

    private fun page(build: (LinearLayout) -> Unit) {
        val (root, col) = Ui.screen(this)
        col.addView(Ui.header(this))
        build(col)
        setContentView(root)
        Ui.animateIn(col)
    }

    private fun showOffer() {
        val name = intent.getStringExtra(EXTRA_NAME).orEmpty()
        page { col ->
            col.addView(Ui.owl(this).also { Ui.breathe(it) })
            col.addView(Ui.bubble(this, "Є нова версія!", "Я навчився нових штук. Оновимо «Під Крилом»? Це займе хвилинку, усі налаштування збережуться."))
            col.addView(Ui.label(this, "Зараз: версія ${BuildConfig.VERSION_NAME}" + (if (name.isNotEmpty()) " → нова: $name" else ""), size = 14f).apply {
                gravity = Gravity.CENTER
            })
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Оновити") { begin() })
            col.addView(Ui.quiet(this, "Пізніше") {
                Prefs(this).updateSnoozeUntil = System.currentTimeMillis() + 12 * 3600_000L
                finish()
            })
        }
    }

    private fun begin() {
        if (!packageManager.canRequestPackageInstalls()) {
            page { col ->
                col.addView(Ui.owl(this, 120))
                col.addView(Ui.bubble(this, "Один дозвіл", "Щоб я міг сам ставити оновлення, дозволь «Під Крилом» встановлювати додатки. Це потрібно лише один раз."))
                col.addView(Ui.spacer(this))
                col.addView(Ui.primary(this, "Дозволити") {
                    waitingPermission = true
                    Prefs(this).setupUntil = System.currentTimeMillis() + 120_000L
                    runCatching {
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                    }
                })
                col.addView(Ui.quiet(this, "Пізніше") { finish() })
            }
            return
        }
        startDownload()
    }

    private fun startDownload() {
        page { col ->
            col.addView(Ui.owl(this).also { Ui.breathe(it) })
            col.addView(Ui.bubble(this, "Завантажую оновлення…", "Не закривай цей екран."))
            progress = Ui.label(this, "0%", Ui.TEXT, 22f).apply { gravity = Gravity.CENTER }
            col.addView(progress)
        }
        io.execute {
            try {
                val apk = Updater.download(this) { p ->
                    runOnUiThread { progress?.text = if (p >= 0) "$p%" else "Завантажую…" }
                }
                runOnUiThread {
                    Updater.install(this, apk)
                    finish()
                }
            } catch (e: Exception) {
                runOnUiThread {
                    page { col ->
                        col.addView(Ui.owl(this, 120))
                        col.addView(Ui.bubble(this, "Не вийшло завантажити", "Перевір інтернет і спробуй ще раз."))
                        col.addView(Ui.spacer(this))
                        col.addView(Ui.primary(this, "Спробувати ще") { startDownload() })
                        col.addView(Ui.quiet(this, "Пізніше") { finish() })
                    }
                }
            }
        }
    }
}
