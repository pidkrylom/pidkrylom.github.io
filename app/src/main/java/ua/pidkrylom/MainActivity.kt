package ua.pidkrylom

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import java.util.concurrent.Executors

/**
 * Знайомство з Бубо: вибір «батько чи дитина», реєстрація телефону дитини,
 * код для батьків і увімкнення захисту.
 */
class MainActivity : Activity() {

    private lateinit var prefs: Prefs
    private val handler = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private var current: () -> Unit = {}
    private var waitingForParent = false
    private var busy = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = Prefs(this)
        UpdateActivity.checkAndOffer(this)
        if (Build.VERSION.SDK_INT >= 33 && prefs.token != null &&
            checkSelfPermission("android.permission.POST_NOTIFICATIONS") != android.content.pm.PackageManager.PERMISSION_GRANTED
        ) requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), 7)
        route()
    }

    override fun onResume() {
        super.onResume()
        // Повернулися з налаштувань — оновлюємо галочки
        if (prefs.token != null && !waitingForParent) route()
        if (waitingForParent) startWaiting()
    }

    override fun onPause() {
        super.onPause()
        handler.removeCallbacksAndMessages(null)
    }

    override fun onDestroy() {
        io.shutdownNow()
        super.onDestroy()
    }

    private fun route() {
        when {
            prefs.mode == "parent" -> openParent(null, null)
            prefs.token != null -> {
                val rules = Rules.fromString(prefs.rulesJson)
                when {
                    !rules.linked -> showCode()
                    !prefs.parentConfirmed -> showLinked()
                    Usage.allGranted(this) -> {
                        val total = PhoneLock.totalMinutes(this, Usage.todayByApp(this), Usage.homePackages(this), rules)
                        if (PhoneLock.reason(rules, total) != null) startActivity(Intent(this, LockActivity::class.java))
                        showDone()
                    }
                    else -> showPermissions()
                }
            }
            else -> showRole()
        }
    }

    private fun show(build: (LinearLayout) -> Unit) {
        val (root, col) = Ui.screen(this)
        col.addView(Ui.header(this))
        build(col)
        setContentView(root)
        Ui.animateIn(col)
    }

    private fun background(work: () -> Unit, onError: (Exception) -> Unit) {
        if (busy) return
        busy = true
        io.execute {
            try {
                work()
            } catch (e: Exception) {
                runOnUiThread { onError(e) }
            } finally {
                busy = false
            }
        }
    }

    private fun toast(s: String) = Toast.makeText(this, s, Toast.LENGTH_LONG).show()

    // ---------- Перший екран ----------

    private fun showRole() {
        current = ::showRole
        waitingForParent = false
        show { col ->
            col.addView(Ui.owl(this))
            col.addView(Ui.bubble(this, "Привіт! Мене звати Бубо.", "Ти батько чи дитина? Обери знизу."))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Я батько / мама") { showParentName() })
            col.addView(Ui.secondary(this, "Я дитина") { showChildName() })
            col.addView(Ui.quiet(this, "У мене вже є акаунт дитини") { showChildLogin() })
        }
    }

    // ---------- Дитина ----------

    private fun showChildName() {
        current = ::showChildName
        show { col ->
            col.addView(Ui.owl(this, 130))
            col.addView(Ui.bubble(this, "О, класно! А як тебе звати?"))
            col.addView(Ui.spacer(this))
            col.addView(Ui.label(this, "Твоє ім'я"))
            val name = Ui.input(this, "Наприклад, Софійка")
            col.addView(name)
            col.addView(Ui.primary(this, "Далі") {
                val n = name.text.toString().trim()
                if (n.isEmpty()) { toast("Напиши своє ім'я"); return@primary }
                background({
                    val r = Api.register(n, Prefs.deviceName())
                    prefs.mode = "child"
                    prefs.childName = n
                    prefs.code = r.getString("code")
                    prefs.token = r.getString("token")
                    runOnUiThread { showCode() }
                }) { toast("Немає зв'язку з сервером. Перевір інтернет і спробуй ще раз.") }
            })
            col.addView(Ui.quiet(this, "Назад") { showRole() })
        }
    }

    private fun showCode() {
        current = ::showCode
        val name = prefs.childName
        show { col ->
            col.addView(Ui.owl(this, 120))
            col.addView(
                Ui.bubble(
                    this, "Приємно познайомитися, $name!",
                    "Передай цей код одному з батьків. Але нікому, крім своїх батьків, його не кажи!"
                )
            )
            col.addView(Ui.codeCard(this, prefs.code))
            col.addView(Ui.label(this, "Батьки вводять код на сайті або в додатку «Під Крилом». Чекаю…").apply {
                gravity = Gravity.CENTER
            })
        }
        startWaiting()
    }

    private fun startWaiting() {
        waitingForParent = true
        handler.removeCallbacksAndMessages(null)
        val token = prefs.token ?: return
        val check = object : Runnable {
            override fun run() {
                io.execute {
                    val r = runCatching { Api.poll(token) }.getOrNull()
                    if (r != null && r.optBoolean("linked")) {
                        prefs.rulesJson = r.toString()
                        runOnUiThread { waitingForParent = false; handler.removeCallbacksAndMessages(null); showLinked() }
                    }
                }
                handler.postDelayed(this, 3000)
            }
        }
        handler.post(check)
    }

    private fun parentPhrase(rules: Rules): String {
        val n = rules.parentName.ifEmpty { if (rules.parentRole == "mom") "мама" else "тато" }
        return if (rules.parentRole == "mom") "Твою маму звати $n." else "Твого тата звати $n."
    }

    /** Батьки ввели код: Бубо питає, чи це справді тато/мама */
    private fun showLinked() {
        current = ::showLinked
        val rules = Rules.fromString(prefs.rulesJson)
        val who = when {
            rules.parentName.isEmpty() -> if (rules.parentRole == "mom") "твоя мама" else "твій тато"
            rules.parentRole == "mom" -> "твоя мама ${rules.parentName}"
            else -> "твій тато ${rules.parentName}"
        }
        show { col ->
            col.addView(Ui.owl(this))
            col.addView(Ui.bubble(this, "Хтось ввів твій код!", "Це $who?"))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Так") {
                prefs.parentConfirmed = true
                showPermissions()
            })
            col.addView(Ui.secondary(this, "Ні") {
                val token = prefs.token ?: return@secondary
                background({
                    val r = Api.rejectParent(token)
                    prefs.code = r.optString("code", prefs.code)
                    prefs.rulesJson = Api.poll(token).toString()
                    runOnUiThread {
                        toast("Добре, я від'єднав цю людину. Ось новий код — передай його лише своїм батькам.")
                        showCode()
                    }
                }) { toast("Немає зв'язку з сервером. Спробуй ще раз.") }
            })
        }
    }

    private fun showPermissions() {
        current = ::showPermissions
        val rules = Rules.fromString(prefs.rulesJson)
        val who = if (rules.parentRole == "mom") "маму" else "тата"
        val usage = Usage.hasUsageAccess(this)
        val admin = Usage.isAdminActive(this)
        val guard = Usage.isGuardEnabled(this)
        show { col ->
            col.addView(Ui.owl(this, 110))
            col.addView(Ui.bubble(this, "Останній крок!", "Попроси $who допомогти увімкнути захист. Натисни кожен пункт по черзі."))
            col.addView(step(1, "Доступ до статистики", "Знайди «Під Крилом» і дозволь доступ.", usage) {
                startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
            })
            col.addView(step(2, "Адміністратор пристрою", "Натисни «Активувати».", admin) {
                startActivity(
                    Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN)
                        .putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, Usage.adminComponent(this))
                        .putExtra(DevicePolicyManager.EXTRA_ADD_EXPLANATION, getString(R.string.admin_description))
                )
            })
            col.addView(step(3, "Спеціальні можливості", "Встановлені додатки → «Під Крилом» → увімкнути.", guard) {
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            })
            if (Build.VERSION.SDK_INT >= 33 && !guard) {
                col.addView(Ui.label(
                    this,
                    "Якщо «Під Крилом» у списку сірий і не вмикається: відкрий інформацію про додаток → меню ⋮ вгорі → «Дозволити обмежені налаштування». Потім повернись сюди.",
                    size = 14f
                ))
                col.addView(Ui.quiet(this, "Відкрити інформацію про додаток") {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                })
            }
            if (usage && admin && guard) col.addView(Ui.primary(this, "Готово") { showDone() })
        }
    }

    private fun step(n: Int, title: String, hint: String, done: Boolean, onClick: () -> Unit): LinearLayout =
        Ui.card(this).apply {
            addView(TextView(this@MainActivity).apply {
                text = if (done) "✓  $title" else "$n.  $title"
                setTextColor(if (done) Ui.GREEN else Ui.TEXT); textSize = 17f
                typeface = android.graphics.Typeface.DEFAULT_BOLD
            })
            addView(TextView(this@MainActivity).apply {
                text = if (done) "Увімкнено" else hint
                setTextColor(Ui.MUTED); textSize = 14f
                setPadding(0, Ui.dp(this@MainActivity, 4), 0, 0)
            })
            if (!done) {
                isClickable = true
                isFocusable = true
                setOnClickListener {
                    // Дві хвилини Бубо не заважає в налаштуваннях
                    prefs.setupUntil = System.currentTimeMillis() + 120_000L
                    runCatching { onClick() }.onFailure {
                        runCatching { startActivity(Intent(Settings.ACTION_SETTINGS)) }
                            .onFailure { toast("Не вдалося відкрити налаштування") }
                    }
                }
            }
        }

    private var doneTab = 0

    private fun showDone() {
        current = ::showDone
        val rules = Rules.fromString(prefs.rulesJson)
        show { col ->
            col.addView(Ui.owl(this, 96).also { Ui.breathe(it) })
            col.addView(Ui.bubble(this, "Бубо на варті!", "Привіт, ${prefs.childName.ifEmpty { "друже" }}! Я поруч, якщо що — питай."))
            val withTasks = rules.plus || rules.tasks.isNotEmpty()
            val names = if (withTasks) listOf("Сьогодні", "Завдання", "Правила", "Налашт.") else listOf("Сьогодні", "Обмеження", "Налаштування")
            if (doneTab >= names.size) doneTab = 0
            col.addView(Ui.tabs(this, names, doneTab) { doneTab = it; showDone() })
            val tab = if (withTasks) doneTab else listOf(0, 2, 3)[doneTab]
            when (tab) {
                0 -> todayTab(col, rules)
                1 -> tasksTab(col, rules)
                2 -> rulesTab(col, rules)
                else -> settingsTab(col, rules)
            }
        }
    }

    private fun hint(col: LinearLayout, text: String) {
        col.addView(Ui.label(this, "ⓘ  $text", size = 14f))
    }

    private val kidTips = listOf(
        "Кожні 20 хвилин подивись у вікно, на щось далеко, секунд 20. Очі скажуть «дякую»!",
        "Перед сном відклади телефон. Сни без екрана — найкращі.",
        "Нікому не кажи свої паролі. Навіть найкращому другові.",
        "Якщо в мережі хтось пише неприємне чи страшне — одразу розкажи батькам. Ти ні в чому не винен(на).",
        "Не надсилай незнайомим людям фото, адресу чи номер школи.",
        "Погуляй надворі хоч годину на день. Совенята теж люблять свіже повітря!",
        "Пий воду і роби паузи. Після гри зроби кілька присідань.",
        "Потрібно більше часу для домашки? Натисни «Попросити ще часу» і напиши батькам навіщо.",
        "Хочеш новий додаток? Попроси батьків у вкладці «Обмеження». Так швидше, ніж сперечатися.",
        "Сідай рівно і тримай телефон на рівні очей, а не на колінах.",
        "Спробуй сьогодні щось без екрана: малювання, конструктор, книжку чи гру з друзями.",
        "Залишилось мало часу? Збережи гру заздалегідь, щоб нічого не загубити."
    )
    private var tipIndex = (System.currentTimeMillis() / 86_400_000L).toInt()

    private fun tipCard(col: LinearLayout) {
        val card = Ui.card(this)
        val tipText = TextView(this).apply {
            text = kidTips[Math.floorMod(tipIndex, kidTips.size)]
            setTextColor(Ui.TEXT); textSize = 15f
            setPadding(0, Ui.dp(this@MainActivity, 4), 0, 0)
        }
        card.addView(TextView(this).apply {
            text = "Порада від Бубо"; setTextColor(Ui.MUTED); textSize = 13f
            typeface = android.graphics.Typeface.DEFAULT_BOLD
        })
        card.addView(tipText)
        card.addView(TextView(this).apply {
            text = "Натисни, щоб побачити ще одну"; setTextColor(Ui.MUTED); textSize = 12f
            setPadding(0, Ui.dp(this@MainActivity, 6), 0, 0)
        })
        card.isClickable = true
        card.setOnClickListener {
            tipIndex++
            tipText.animate().alpha(0f).setDuration(120).withEndAction {
                tipText.text = kidTips[Math.floorMod(tipIndex, kidTips.size)]
                tipText.animate().alpha(1f).setDuration(180).start()
            }.start()
        }
        col.addView(card)
    }

    private fun todayTab(col: LinearLayout, rules: Rules) {
        hint(col, "Скільки часу ти провів(ла) в телефоні сьогодні і в яких додатках. Смужка показує, скільки лишилося до ліміту.")
        tipCard(col)
        val usage = Usage.todayByApp(this)
        val labels = Usage.launcherApps(this)
        val perApp = labels.keys.map { it to ((usage[it] ?: 0L) / 60_000L).toInt() }
            .filter { it.second > 0 }.sortedByDescending { it.second }
        val total = perApp.filter { it.first !in rules.unlimited }.sumOf { it.second }
        val daily = rules.dailyLimitMin
        col.addView(Ui.card(this).apply {
            addView(Ui.usageRow(this@MainActivity, "Усього сьогодні", if (daily != null) "${fmt(total)} з ${fmt(daily)}" else fmt(total),
                daily?.let { total.toFloat() / it }, daily != null && total >= daily))
        })
        col.addView(Ui.sectionTitle(this, "ДЕ Я СИДІВ(ЛА) СЬОГОДНІ"))
        val card = Ui.card(this)
        if (perApp.isEmpty()) {
            card.addView(Ui.label(this, "Сьогодні ще нічого. Молодець!", size = 15f))
        }
        val max = perApp.firstOrNull()?.second ?: 1
        perApp.take(20).forEach { (pkg, min) ->
            val limit = rules.limits[pkg]
            val value = when {
                pkg in rules.unlimited -> "${fmt(min)} · завжди дозволено"
                pkg in rules.blocked -> "${fmt(min)} · заблоковано"
                limit != null -> "${fmt(min)} з ${fmt(limit)}"
                else -> fmt(min)
            }
            val progress = if (limit != null) min.toFloat() / limit else min.toFloat() / max
            card.addView(Ui.usageRow(this, labels[pkg] ?: pkg, value, progress, (limit != null && min >= limit) || pkg in rules.blocked))
        }
        col.addView(card)
    }

    private fun tasksTab(col: LinearLayout, rules: Rules) {
        hint(col, "Виконай завдання від батьків і натисни «Виконав(ла)!». Коли батьки перевірять, ти отримаєш додатковий час.")
        if (rules.tasks.isEmpty()) {
            col.addView(Ui.card(this).apply { addView(Ui.label(this@MainActivity, "Поки завдань немає. Можеш сам(а) запропонувати батькам, що зробити!", size = 15f)) })
            return
        }
        rules.tasks.forEach { t ->
            val reward = "+${fmt(t.minutes)} " + (if (t.label != null) "для ${t.label}" else "телефону")
            col.addView(Ui.card(this).apply {
                addView(TextView(this@MainActivity).apply {
                    text = t.title; setTextColor(Ui.TEXT); textSize = 17f; typeface = android.graphics.Typeface.DEFAULT_BOLD
                })
                addView(TextView(this@MainActivity).apply {
                    text = "Нагорода: $reward"; setTextColor(Ui.MUTED); textSize = 14f
                    setPadding(0, Ui.dp(this@MainActivity, 4), 0, 0)
                })
                when (t.status) {
                    "open", "rejected" -> {
                        if (t.status == "rejected") addView(Ui.label(this@MainActivity, "Батьки кажуть, що ще не готово. Спробуй ще раз!", Ui.RED, 14f))
                        addView(Ui.primary(this@MainActivity, "Виконав(ла)!") {
                            val token = prefs.token ?: return@primary
                            background({
                                val r = Api.taskDone(token, t.id)
                                prefs.rulesJson = Api.poll(token).toString()
                                GuardService.instance?.reloadRules()
                                runOnUiThread {
                                    if (r.optBoolean("ok")) toast("Супер! Батьки отримали повідомлення.") else toast("Не вдалося. Спробуй ще раз.")
                                    showDone()
                                }
                            }) { toast("Немає зв'язку з сервером") }
                        })
                    }
                    "done" -> addView(Ui.label(this@MainActivity, "Чекає, поки батьки перевірять", Ui.MUTED, 14f))
                    "approved" -> addView(Ui.label(this@MainActivity, "Батьки підтвердили! $reward", Ui.GREEN, 15f))
                }
            })
        }
    }

    private fun rulesTab(col: LinearLayout, rules: Rules) {
        hint(col, "Правила, які встановили батьки. Потрібно більше часу чи новий додаток? Попроси батьків: кнопки є тут і на екрані блокування.")
        if (rules.approveInstalls) {
            col.addView(Ui.secondary(this, if (rules.installWindow()) "Можна встановлювати додатки зараз" else "Попросити новий додаток") {
                if (rules.installWindow()) packageManager.getLaunchIntentForPackage("com.android.vending")?.let { startActivity(it) }
                else startActivity(Intent(this, StoreActivity::class.java))
            })
        }
        val labels = Usage.launcherApps(this)
        fun name(pkg: String) = labels[pkg] ?: rules.labels[pkg] ?: pkg
        fun line(card: LinearLayout, title: String, value: String, warn: Boolean = false) =
            card.addView(Ui.usageRow(this, title, value, null, warn))

        col.addView(Ui.sectionTitle(this, "ТЕЛЕФОН"))
        col.addView(Ui.card(this).apply {
            line(this, "Блокування телефону", if (rules.isLockedNow()) "увімкнено" else "немає", rules.isLockedNow())
            line(this, "Ліміт на сьогодні", rules.dailyLimitMin?.let { fmt(it) } ?: "без ліміту")
            if (rules.hasWeeklyLimits()) {
                val days = listOf("Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Нд")
                line(this, "По днях", days.mapIndexed { i, d -> "$d " + (rules.limitForDay(i + 1)?.let { fmt(it) } ?: "—") }.joinToString(" · "))
            }
            line(this, "Шкільний час", if (rules.schoolEnabled) {
                val days = listOf("Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Нд")
                rules.schoolDays.sorted().joinToString(",") { days[(it - 1).coerceIn(0, 6)] } + " ${rules.schoolStartText}–${rules.schoolEndText}"
            } else "вимкнено")
            line(this, "Нічний режим", if (rules.nightEnabled) "${rules.nightStartText} – ${rules.nightEndText}" else "вимкнено")
            line(this, "Нові додатки", if (!rules.approveInstalls) "можна встановлювати" else if (rules.installWindow()) "можна зараз (дозволено)" else "з дозволу батьків")
            if (rules.isPhoneFree()) line(this, "Додатковий час", "до ${java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(java.util.Date(rules.freeUntilMs ?: 0L))}")
        })

        col.addView(Ui.sectionTitle(this, "ЗАБЛОКОВАНІ ДОДАТКИ"))
        col.addView(Ui.card(this).apply {
            if (rules.blocked.isEmpty() && rules.pending.isEmpty()) addView(Ui.label(this@MainActivity, "Немає", size = 15f))
            rules.blocked.sortedBy { name(it) }.forEach { line(this, name(it), "заблоковано", true) }
            rules.pending.sortedBy { name(it) }.forEach { line(this, name(it), "чекає дозволу") }
        })

        col.addView(Ui.sectionTitle(this, "ЗАВЖДИ ДОЗВОЛЕНІ"))
        col.addView(Ui.card(this).apply {
            if (rules.unlimited.isEmpty()) addView(Ui.label(this@MainActivity, "Немає", size = 15f))
            rules.unlimited.sortedBy { name(it) }.forEach { line(this, name(it), "не входять у ліміт") }
        })

        col.addView(Ui.sectionTitle(this, "ЛІМІТИ НА ДОДАТКИ"))
        col.addView(Ui.card(this).apply {
            if (rules.limits.isEmpty()) addView(Ui.label(this@MainActivity, "Немає", size = 15f))
            rules.limits.entries.sortedBy { name(it.key) }.forEach { (pkg, lim) -> line(this, name(pkg), "${fmt(lim)} на день") }
        })

        col.addView(Ui.sectionTitle(this, "ЗАБОРОНЕНІ САЙТИ"))
        col.addView(Ui.card(this).apply {
            if (rules.sites.isEmpty()) addView(Ui.label(this@MainActivity, "Немає", size = 15f))
            rules.sites.sorted().forEach { line(this, it, "заборонено", true) }
        })
    }

    private fun settingsTab(col: LinearLayout, rules: Rules) {
        hint(col, "Твої дані. Тут же можна попросити батьків вимкнути батьківський контроль.")
        col.addView(Ui.card(this).apply {
            addView(Ui.usageRow(this@MainActivity, "Ім'я", prefs.childName))
            addView(Ui.usageRow(this@MainActivity, "Телефон", Prefs.deviceName()))
            addView(Ui.usageRow(this@MainActivity, "Версія «Під Крилом»", BuildConfig.VERSION_NAME))
            addView(Ui.usageRow(this@MainActivity, if (rules.parentRole == "mom") "Мама" else "Тато", rules.parentName.ifEmpty { "—" }))
        })
        col.addView(Ui.secondary(this, "Перевірити оновлення") {
            Thread {
                val info = runCatching { Updater.checkNewer() }.getOrNull()
                runOnUiThread {
                    if (info == null) toast("У тебе найновіша версія!")
                    else startActivity(Intent(this, UpdateActivity::class.java).putExtra(UpdateActivity.EXTRA_NAME, info.versionName))
                }
            }.start()
        })
        col.addView(Ui.sectionTitle(this, "БАТЬКІВСЬКИЙ КОНТРОЛЬ"))
        if (!rules.removeRequested) {
            col.addView(Ui.label(this, "Щоб видалити «Під Крилом», спершу треба вимкнути батьківський контроль. Батьки отримають запит і код.", size = 14f))
            col.addView(Ui.secondary(this, "Видалити батьківський контроль") {
                val token = prefs.token ?: return@secondary
                background({
                    val r = Api.requestRemoval(token)
                    val poll = Api.poll(token)
                    prefs.rulesJson = poll.toString()
                    runOnUiThread {
                        if (r.optBoolean("ok")) { toast("Запит надіслано батькам"); showDone() }
                        else toast("Не вдалося надіслати запит")
                    }
                }) { toast("Немає зв'язку з сервером") }
            })
        } else {
            col.addView(Ui.label(this, "Запит надіслано батькам. Якщо вони згодні, попроси їх сказати тобі код батьків і введи його тут.", size = 14f))
            val code = Ui.input(this, "Код батьків", InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD).apply {
                textSize = 24f; gravity = Gravity.CENTER; letterSpacing = 0.2f
            }
            col.addView(code)
            col.addView(Ui.primary(this, "Вимкнути контроль") {
                val token = prefs.token ?: return@primary
                val c = code.text.toString().filter { it.isDigit() }
                if (c.length < 4) { toast("Код має щонайменше 4 цифри"); return@primary }
                background({
                    val r = Api.confirmRemoval(token, c)
                    runOnUiThread {
                        when {
                            r.optBoolean("removed") -> finishRemoval()
                            r.optString("error") == "too_many" -> toast("Забагато спроб. Попроси батьків видалити тебе на сайті.")
                            r.optString("error") == "no_pin" -> toast("Батьки ще не створили код батьків. Попроси їх зробити це на сайті.")
                            else -> toast("Неправильний код")
                        }
                    }
                }) { toast("Немає зв'язку з сервером") }
            })
        }
    }

    private fun finishRemoval() {
        GoodbyeActivity.release(this)
        GuardService.instance?.syncSoon()
        startActivity(Intent(this, GoodbyeActivity::class.java))
        finish()
    }

    private fun showRemoved() {
        current = ::showRemoved
        show { col ->
            col.addView(Ui.owl(this))
            col.addView(Ui.bubble(this, "Батьківський контроль вимкнено", "Бубо більше не стежить за телефоном. Тепер «Під Крилом» можна видалити."))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Видалити додаток") {
                runCatching { startActivity(Intent(Intent.ACTION_DELETE, Uri.parse("package:$packageName"))) }
            })
            col.addView(Ui.quiet(this, "На початок") { showRole() })
        }
    }

    private fun fmt(min: Int): String = if (min >= 60) "${min / 60} год ${min % 60} хв" else "$min хв"

    private fun showChildLogin() {
        current = ::showChildLogin
        show { col ->
            col.addView(Ui.owl(this, 110))
            col.addView(Ui.bubble(this, "Привіт ще раз!", "Введи email і пароль, які тобі створили батьки."))
            col.addView(Ui.label(this, "Email"))
            val email = Ui.input(this, "name@gmail.com", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS)
            col.addView(email)
            col.addView(Ui.label(this, "Пароль"))
            val pass = Ui.input(this, "Пароль", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD)
            col.addView(pass)
            col.addView(Ui.primary(this, "Увійти") {
                val e = email.text.toString().trim()
                val p = pass.text.toString()
                if (e.isEmpty() || p.isEmpty()) { toast("Заповни email і пароль"); return@primary }
                background({
                    val r = Api.login(e, p, Prefs.deviceName())
                    if (r.has("error")) {
                        runOnUiThread { toast("Неправильний email або пароль") }
                    } else {
                        prefs.mode = "child"
                        prefs.token = r.getString("token")
                        prefs.parentConfirmed = true
                        val poll = Api.poll(r.getString("token"))
                        prefs.rulesJson = poll.toString()
                        prefs.childName = poll.optString("name")
                        runOnUiThread { showPermissions() }
                    }
                }) { toast("Немає зв'язку з сервером. Перевір інтернет.") }
            })
            col.addView(Ui.quiet(this, "Назад") { showRole() })
        }
    }

    // ---------- Батьки ----------

    private fun showParentName() {
        current = ::showParentName
        show { col ->
            col.addView(Ui.owl(this, 130))
            col.addView(Ui.bubble(this, "Вітаю! А як вас звати?"))
            col.addView(Ui.spacer(this))
            col.addView(Ui.label(this, "Ваше ім'я"))
            val name = Ui.input(this, "Наприклад, Олег")
            col.addView(name)
            col.addView(Ui.primary(this, "Далі") {
                val n = name.text.toString().trim()
                if (n.isEmpty()) { toast("Напишіть своє ім'я"); return@primary }
                showParentRole(n)
            })
            col.addView(Ui.quiet(this, "Назад") { showRole() })
        }
    }

    private fun showParentRole(name: String) {
        show { col ->
            col.addView(Ui.owl(this, 130))
            col.addView(Ui.bubble(this, "А хто ви для дитини?", "Тато чи мама?"))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Тато") { showParentNice(name, "dad") })
            col.addView(Ui.primary(this, "Мама") { showParentNice(name, "mom") })
            col.addView(Ui.quiet(this, "Назад") { showParentName() })
        }
    }

    private fun showParentNice(name: String, role: String) {
        show { col ->
            col.addView(Ui.owl(this))
            col.addView(Ui.bubble(this, "Приємно познайомитися, $name!", "Чудово! Тепер введіть усе, що просять знизу."))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Зареєструватися або увійти") {
                prefs.mode = "parent"
                openParent(name, role)
            })
        }
    }

    private fun openParent(name: String?, role: String?) {
        startActivity(
            Intent(this, ParentActivity::class.java)
                .putExtra(ParentActivity.EXTRA_NAME, name)
                .putExtra(ParentActivity.EXTRA_ROLE, role)
        )
        finish()
    }
}
