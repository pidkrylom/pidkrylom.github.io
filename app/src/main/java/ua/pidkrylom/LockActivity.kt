package ua.pidkrylom

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Повноекранний екран, коли телефон недоступний: батьки заблокували,
 * нічний режим або закінчився час на сьогодні. Вийти не можна —
 * служба одразу повертає цей екран. Працює лише кнопка «Подзвонити».
 */
class LockActivity : Activity() {

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var prefs: Prefs
    private var timer: TextView? = null
    private var shown: PhoneLock? = null
    private var homes: Set<String> = emptySet()
    private var totalMin = 0
    private var lastUsageAt = 0L
    /** "main" — головний екран, "ask" — просимо ще часу, "sent" — запит надіслано */
    private var mode = "main"

    private val tick = object : Runnable {
        override fun run() {
            val rules = Rules.fromString(prefs.rulesJson)
            val now = System.currentTimeMillis()
            if (now - lastUsageAt > 15_000L) {
                lastUsageAt = now
                totalMin = PhoneLock.totalMinutes(this@LockActivity, Usage.todayByApp(this@LockActivity), homes, rules)
            }
            val reason = if (prefs.token == null) null else PhoneLock.reason(rules, totalMin)
            if (reason == null) {
                finish()
                return
            }
            if (mode == "main" && reason != shown) render(rules, reason)
            timer?.text = detail(rules, reason)
            handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = Prefs(this)
        homes = Usage.homePackages(this)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
            View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_FULLSCREEN
        lastUsageAt = System.currentTimeMillis()
        val rules = Rules.fromString(prefs.rulesJson)
        totalMin = PhoneLock.totalMinutes(this, Usage.todayByApp(this), homes, rules)
        render(rules, PhoneLock.reason(rules, totalMin) ?: PhoneLock.LOCKED)
    }

    private fun render(rules: Rules, reason: PhoneLock) {
        shown = reason
        val mom = rules.parentRole == "mom"
        val text = when (reason) {
            PhoneLock.LOCKED -> (if (mom) "Твоя мама заблокувала" else "Твій тато заблокував") +
                " телефон. Відклади його: пограйся, погуляй або почитай."
            PhoneLock.NIGHT -> "Уже пізно, час спати. Телефон теж відпочиває до ранку. Добраніч!"
            PhoneLock.SCHOOL -> "Зараз уроки, тож телефон на паузі. Працюють лише дзвінки й додатки, які батьки дозволили для школи."
            PhoneLock.DAILY -> "Ти використав(ла) весь час, який батьки дозволили на сьогодні. Завтра буде новий день!"
        }
        val (root, col) = Ui.screen(this)
        col.addView(Ui.header(this))
        col.addView(Ui.owl(this, 180).also { Ui.breathe(it) })
        col.addView(Ui.bubble(this, reason.title, text))
        timer = Ui.label(this, detail(rules, reason), Ui.TEXT, 19f).apply { gravity = Gravity.CENTER }
        col.addView(timer)
        col.addView(Ui.spacer(this))
        col.addView(Ui.label(this, "Дзвонити можна завжди. Якщо щось сталося, телефонуй батькам.", size = 14f).apply {
            gravity = Gravity.CENTER
        })
        // Додатки, які можна відкрити навіть зараз
        val allowed = PhoneLock.allowed(reason, rules)
        if (allowed.isNotEmpty()) {
            val names = Usage.launcherApps(this)
            col.addView(Ui.sectionTitle(this, "МОЖНА ВІДКРИТИ"))
            allowed.filter { it in names }.sortedBy { names[it] }.forEach { pkg ->
                col.addView(Ui.secondary(this, names[pkg] ?: pkg) {
                    packageManager.getLaunchIntentForPackage(pkg)?.let { startActivity(it) }
                })
            }
        }
        if (rules.premium) col.addView(Ui.primary(this, "Попросити ще часу") { showAsk() })
        col.addView(Ui.secondary(this, "Подзвонити") { call() })
        setContentView(root)
        Ui.animateIn(col)
    }

    private fun call() {
        runCatching { startActivity(Intent(Intent.ACTION_DIAL).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    private fun showAsk() {
        mode = "ask"
        val (root, col) = Ui.screen(this)
        col.addView(Ui.header(this))
        col.addView(Ui.owl(this, 100))
        col.addView(Ui.bubble(this, "Попросити ще часу", "Обери, скільки часу потрібно, і напиши батькам. Або батьки можуть ввести свій код."))
        Ask.time(this, col, null, "Телефон", onSent = { showSent() }, onGranted = { finish() })
        col.addView(Ui.quiet(this, "Назад") { backToMain() })
        setContentView(root)
        Ui.animateIn(col)
    }

    private fun showSent() {
        mode = "sent"
        val (root, col) = Ui.screen(this)
        col.addView(Ui.header(this))
        col.addView(Ui.owl(this).also { Ui.breathe(it) })
        col.addView(Ui.bubble(this, "Запит надіслано!", "Чекаю відповіді батьків. Якщо вони дадуть ще часу, цей екран зникне сам."))
        col.addView(Ui.spacer(this))
        col.addView(Ui.secondary(this, "Подзвонити") { call() })
        col.addView(Ui.quiet(this, "Назад") { backToMain() })
        setContentView(root)
        Ui.animateIn(col)
    }

    private fun backToMain() {
        mode = "main"
        val rules = Rules.fromString(prefs.rulesJson)
        render(rules, PhoneLock.reason(rules, totalMin) ?: PhoneLock.LOCKED)
    }

    private fun detail(rules: Rules, reason: PhoneLock): String = when (reason) {
        PhoneLock.LOCKED -> {
            val until = rules.lockedUntilMs
            if (until == null) "Поки батьки не розблокують"
            else {
                val left = ((until - System.currentTimeMillis()) / 1000).coerceAtLeast(0)
                val h = left / 3600
                val m = (left % 3600) / 60
                val s = left % 60
                val clock = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(until))
                val rest = if (h > 0) String.format(Locale.US, "%d:%02d:%02d", h, m, s) else String.format(Locale.US, "%02d:%02d", m, s)
                "Розблокується о $clock\nЗалишилось $rest"
            }
        }
        PhoneLock.NIGHT -> "Нічний режим: ${rules.nightStartText} – ${rules.nightEndText}"
        PhoneLock.SCHOOL -> "Шкільний час: ${rules.schoolStartText} – ${rules.schoolEndText}"
        PhoneLock.DAILY -> "Ліміт на день: ${fmt(rules.dailyLimitMin ?: 0)}"
    }

    private fun fmt(min: Int): String =
        if (min >= 60) "${min / 60} год" + (if (min % 60 > 0) " ${min % 60} хв" else "") else "$min хв"

    override fun onResume() {
        super.onResume()
        handler.post(tick)
    }

    override fun onPause() {
        super.onPause()
        handler.removeCallbacks(tick)
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        // Вийти не можна
    }
}
