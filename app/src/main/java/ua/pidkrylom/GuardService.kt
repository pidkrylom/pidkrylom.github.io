package ua.pidkrylom

import android.accessibilityservice.AccessibilityService
import android.app.admin.DevicePolicyManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * Бубо на варті: служба спеціальних можливостей бачить, який додаток відкрито,
 * і закриває його, якщо так вирішили батьки. Раз на 15 с забирає правила
 * з сервера і раз на хвилину надсилає час використання.
 */
class GuardService : AccessibilityService() {

    companion object {
        @Volatile var running = false
        @Volatile var instance: GuardService? = null

        private const val POLL_MS = 15_000L
        private const val REPORT_MS = 60_000L

        /** Ніколи не блокуємо: системна панель, дзвінки, екстрені виклики */
        val ALWAYS_ALLOWED = setOf(
            "com.android.systemui", "android",
            "com.android.phone", "com.android.server.telecom", "com.android.incallui",
            "com.android.dialer", "com.google.android.dialer", "com.samsung.android.dialer",
            "com.samsung.android.incallui", "com.android.emergency", "com.google.android.apps.safetyhub",
        )

        /** Екрани, з яких можна вимкнути захист */
        private val SETTINGS = setOf(
            "com.android.settings", "com.samsung.android.settings", "com.miui.securitycenter",
            "com.android.packageinstaller", "com.google.android.packageinstaller",
            "com.samsung.android.packageinstaller", "com.google.android.permissioncontroller",
        )

        /** Магазини й установники додатків */
        private val STORES = setOf(
            "com.android.vending", "com.android.packageinstaller", "com.google.android.packageinstaller",
            "com.samsung.android.packageinstaller", "com.sec.android.app.samsungapps", "com.huawei.appmarket",
            "com.xiaomi.market", "com.aurora.store", "com.uptodown", "com.apkpure.aegon",
        )

        private const val PLAY = "com.android.vending"
        private val CANCEL_TEXTS = listOf("Скасувати", "Cancel", "Отмена", "Відмінити")
        private val INSTALL_TEXTS = listOf("Встановити", "Install", "Установить")

        /** Рядок адреси в популярних браузерах */
        private val URL_BARS = mapOf(
            "com.android.chrome" to listOf("com.android.chrome:id/url_bar"),
            "com.chrome.beta" to listOf("com.chrome.beta:id/url_bar"),
            "com.brave.browser" to listOf("com.brave.browser:id/url_bar"),
            "com.microsoft.emmx" to listOf("com.microsoft.emmx:id/url_bar"),
            "com.opera.browser" to listOf("com.opera.browser:id/url_field"),
            "com.opera.mini.native" to listOf("com.opera.mini.native:id/url_field"),
            "org.mozilla.firefox" to listOf("org.mozilla.firefox:id/mozac_browser_toolbar_url_view"),
            "com.sec.android.app.sbrowser" to listOf("com.sec.android.app.sbrowser:id/location_bar_edit_text"),
            "com.yandex.browser" to listOf("com.yandex.browser:id/bro_omnibar_address_title_text"),
            "com.mi.globalbrowser" to listOf("com.mi.globalbrowser:id/url"),
        )
    }

    private val handler = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private lateinit var prefs: Prefs

    @Volatile private var rules = Rules(null)
    @Volatile private var usage: Map<String, Long> = emptyMap()
    private var homes: Set<String> = emptySet()
    private var callApps: Set<String> = emptySet()
    private var currentPkg = ""
    private var lastBlockAt = 0L
    private var lastContentCheck = 0L
    @Volatile private var lastReportAt = 0L
    private var wasLocked = false
    private var connectedAt = 0L
    private val promptedInstalls = mutableSetOf<String>()

    // Перехоплення встановлення: Бубо натискає «Скасувати», а після дозволу — «Встановити»
    @Volatile private var cancelPkg: String? = null
    private var cancelLabel = ""
    private var cancelUntil = 0L
    @Volatile private var installPkg: String? = null
    private var installUntil = 0L
    private val handledSessions = mutableSetOf<Int>()

    private val sessionCallback = object : PackageInstaller.SessionCallback() {
        override fun onCreated(sessionId: Int) = checkSession(sessionId)
        override fun onBadgingChanged(sessionId: Int) = checkSession(sessionId)
        override fun onActiveChanged(sessionId: Int, active: Boolean) = checkSession(sessionId)
        override fun onProgressChanged(sessionId: Int, progress: Float) = checkSession(sessionId)
        override fun onFinished(sessionId: Int, success: Boolean) {
            handledSessions.remove(sessionId)
        }
    }

    private val tick = object : Runnable {
        override fun run() {
            io.execute { sync() }
            handler.postDelayed(this, POLL_MS)
        }
    }

    /** Новий додаток встановлено — одразу повідомляємо сервер */
    private val packageReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val pkg = intent.data?.schemeSpecificPart ?: return
            if (intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)) return
            io.execute {
                lastReportAt = 0L
                sync()
                if (pkg in rules.pending) handler.post { showInstallPrompt(pkg) }
            }
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        running = true
        instance = this
        connectedAt = System.currentTimeMillis()
        prefs = Prefs(this)
        rules = Rules.fromString(prefs.rulesJson)
        wasLocked = rules.isLockedNow()
        homes = Usage.homePackages(this)
        callApps = PhoneLock.callApps(this) + keyboards()
        val filter = IntentFilter(Intent.ACTION_PACKAGE_ADDED).apply { addDataScheme("package") }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(packageReceiver, filter, RECEIVER_EXPORTED)
        else registerReceiver(packageReceiver, filter)
        runCatching { packageManager.packageInstaller.registerSessionCallback(sessionCallback, handler) }
        handler.post(tick)
    }

    /** Клавіатури теж не блокуємо: інакше не написати батькам */
    private fun keyboards(): Set<String> = runCatching {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
        imm.enabledInputMethodList.map { it.packageName }.toSet()
    }.getOrDefault(emptySet())

    override fun onDestroy() {
        running = false
        instance = null
        runCatching { unregisterReceiver(packageReceiver) }
        runCatching { packageManager.packageInstaller.unregisterSessionCallback(sessionCallback) }
        handler.removeCallbacksAndMessages(null)
        io.shutdownNow()
        super.onDestroy()
    }

    override fun onInterrupt() {}

    /** Перечитати правила, збережені щойно (напр. після коду батьків) */
    fun reloadRules() {
        rules = Rules.fromString(prefs.rulesJson)
    }

    /** Негайна синхронізація (напр. після вимкнення контролю) */
    fun syncSoon() {
        io.execute { lastReportAt = 0L; sync() }
    }

    // ---------- Синхронізація з сервером ----------

    private fun sync() {
        val token = prefs.token
        if (token == null) {
            rules = Rules(null)
            applySuspension()
            return
        }
        try {
            val r = Api.poll(token)
            if (r.optString("error") == "unknown_device") {
                // Батьки вимкнули контроль — знімаємо захист і Бубо прощається
                val wasLinked = rules.linked
                applySuspensionOff()
                GoodbyeActivity.release(this)
                rules = Rules(null)
                if (wasLinked) handler.post {
                    startActivity(Intent(this, GoodbyeActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
                }
                return
            }
            val answers = r.optJSONArray("answers")
            if (answers != null) for (i in 0 until answers.length()) {
                val ans = answers.getJSONObject(i)
                Notifier.answer(this, ans)
                val ansPkg = ans.optString("package").takeIf { it.isNotEmpty() && it != "null" }
                if (ans.optString("kind") == "store" && ans.optBoolean("approved") && ansPkg != null) {
                    rules = Rules(r)
                    handler.post { startInstall(ansPkg) }
                }
            }
            val taskAnswers = r.optJSONArray("task_answers")
            if (taskAnswers != null) for (i in 0 until taskAnswers.length()) Notifier.task(this, taskAnswers.getJSONObject(i))
            prefs.rulesJson = r.toString()
            if (r.optString("name").isNotEmpty()) prefs.childName = r.optString("name")
            rules = Rules(r)
        } catch (_: Exception) {
            // Немає інтернету — працюємо за останніми відомими правилами
        }

        usage = Usage.todayByApp(this)

        val lockedNow = rules.isLockedNow()
        if (lockedNow && !wasLocked) lockScreenNow()
        wasLocked = lockedNow

        val now = System.currentTimeMillis()
        if (now - lastReportAt > REPORT_MS) {
            lastReportAt = now
            runCatching { report(token) }
        }
        applySuspension()
        // Раз на 6 годин — чи не вийшла нова версія
        if (now - prefs.lastUpdateCheck > 6 * 3600_000L) {
            prefs.lastUpdateCheck = now
            runCatching { Updater.checkNewer() }.getOrNull()?.let { Notifier.update(this, it.versionName) }
        }
        val whole = phoneLock()
        handler.post {
            if (whole != null) showLock()
            else if (currentPkg.isNotEmpty()) enforce(currentPkg)
        }
    }

    private fun report(token: String) {
        val apps = JSONArray()
        for ((pkg, label) in Usage.launcherApps(this)) {
            apps.put(JSONObject().put("package", pkg).put("label", label).put("used", minutes(pkg)))
        }
        val ok = Usage.hasUsageAccess(this) && Usage.isAdminActive(this)
        val bat = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = bat?.getIntExtra(android.os.BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = bat?.getIntExtra(android.os.BatteryManager.EXTRA_SCALE, 100) ?: 100
        val status = bat?.getIntExtra(android.os.BatteryManager.EXTRA_STATUS, -1) ?: -1
        val percent = if (level >= 0 && scale > 0) level * 100 / scale else -1
        val charging = status == android.os.BatteryManager.BATTERY_STATUS_CHARGING || status == android.os.BatteryManager.BATTERY_STATUS_FULL
        Api.report(token, totalMinutes(), apps, ok, percent, charging)
    }

    private fun minutes(pkg: String): Int = ((usage[pkg] ?: 0L) / 60_000L).toInt()

    private fun totalMinutes(): Int = PhoneLock.totalMinutes(this, usage, homes, rules)

    private fun phoneLock(): PhoneLock? = PhoneLock.reason(rules, totalMinutes())

    private fun lockScreenNow() {
        if (!Usage.isAdminActive(this)) return
        val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        handler.post { runCatching { dpm.lockNow() } }
    }

    private fun applySuspensionOff() {
        val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        if (!dpm.isDeviceOwnerApp(packageName)) return
        runCatching { dpm.setPackagesSuspended(Usage.adminComponent(this), prefs.suspended.toTypedArray(), false) }
        prefs.suspended = emptySet()
    }

    /**
     * Якщо «Під Крилом» — власник пристрою (налаштовується через ADB),
     * заборонені додатки «заморожуються»: іконки стають сірими.
     */
    private fun applySuspension() {
        val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        if (!dpm.isDeviceOwnerApp(packageName)) return
        val admin = Usage.adminComponent(this)
        val installed = Usage.launcherApps(this).keys
        val target = installed.filter { pkg ->
            pkg != packageName && pkg !in homes && pkg !in ALWAYS_ALLOWED && pkg !in callApps && reasonFor(pkg) != null
        }.toSet()
        val prev = prefs.suspended
        val on = target - prev
        val off = prev - target
        runCatching {
            if (on.isNotEmpty()) dpm.setPackagesSuspended(admin, on.toTypedArray(), true)
            if (off.isNotEmpty()) dpm.setPackagesSuspended(admin, off.toTypedArray(), false)
            prefs.suspended = target
        }
    }

    // ---------- Блокування ----------

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        val pkg = event.packageName?.toString() ?: return
        if (prefs.token == null) return
        if (pkg == PLAY) handlePlayStore()

        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            if (pkg != packageName) currentPkg = pkg
            if (pkg in SETTINGS && prefs.inSetup()) return
            val pl = phoneLock()
            if (pl != null && pkg != packageName && pkg !in ALWAYS_ALLOWED && pkg !in callApps &&
                pkg !in PhoneLock.allowed(pl, rules)
            ) {
                showLock()
                return
            }
            if (enforce(pkg)) return
        }

        val now = System.currentTimeMillis()
        if (now - lastContentCheck < 700) return
        if (pkg in URL_BARS || pkg in SETTINGS) {
            lastContentCheck = now
            if (pkg in URL_BARS) checkUrl(pkg)
            if (pkg in SETTINGS) protectSettings()
        }
    }

    /** true — додаток заблоковано */
    private fun enforce(pkg: String): Boolean {
        if (rules.linked && pkg in rules.pending && pkg != packageName) {
            performGlobalAction(GLOBAL_ACTION_HOME)
            showInstallPrompt(pkg)
            return true
        }
        val reason = reasonFor(pkg) ?: return false
        block(reason, pkg)
        return true
    }

    private fun reasonFor(pkg: String): String? {
        if (pkg == packageName || pkg in ALWAYS_ALLOWED || pkg in homes || pkg in callApps) return null
        val r = rules
        if (!r.linked) return null
        val pl = phoneLock()
        if (pl != null && pkg !in PhoneLock.allowed(pl, r)) return when (pl) {
            PhoneLock.LOCKED -> "Батьки заблокували телефон."
            PhoneLock.NIGHT -> "Нічний режим. Час відпочити й поспати!"
            PhoneLock.SCHOOL -> "Зараз шкільний час."
            PhoneLock.DAILY -> "Час у телефоні на сьогодні закінчився."
        }
        if (pkg in r.pending) return "Цей додаток чекає дозволу батьків."
        if (pkg in r.unlimited) return null
        if (r.isAppFree(pkg)) return null
        if (pkg in r.blocked) return "Цей додаток заблокували батьки."
        val limit = r.limits[pkg]
        if (limit != null && minutes(pkg) >= limit) return "Ліміт часу для цього додатку на сьогодні закінчився."
        return null
    }

    // ---------- Новий додаток: скасувати, спитати, після дозволу встановити ----------

    private fun checkSession(sessionId: Int) {
        if (sessionId in handledSessions) return
        val info = runCatching { packageManager.packageInstaller.getSessionInfo(sessionId) }.getOrNull() ?: return
        val pkg = info.appPackageName ?: return
        handledSessions += sessionId
        interceptInstall(pkg, info.appLabel?.toString())
    }

    private fun isInstalled(pkg: String): Boolean =
        runCatching { packageManager.getPackageInfo(pkg, 0); true }.getOrDefault(false)

    /** Почалося встановлення: якщо батьки просили питати — скасовуємо і питаємо */
    private fun interceptInstall(pkg: String, label: String?) {
        val r = rules
        if (prefs.token == null || !r.linked || !r.approveInstalls || r.installWindow()) return
        if (pkg == packageName || isInstalled(pkg)) return  // оновлення не чіпаємо
        if (pkg == installPkg) return                       // це ми встановлюємо дозволений
        val now = System.currentTimeMillis()
        cancelPkg = pkg
        cancelLabel = label?.takeIf { it.isNotBlank() } ?: pkg
        cancelUntil = now + 25_000L
        // Відкриваємо сторінку додатку в Play Маркеті, щоб натиснути «Скасувати»
        runCatching {
            startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$pkg"))
                    .setPackage(PLAY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }
        // Якщо кнопку не знайшли — все одно питаємо батьків
        handler.postDelayed({
            if (cancelPkg == pkg) {
                cancelPkg = null
                showStoreRequest(pkg, cancelLabel)
            }
        }, 25_000L)
    }

    /** Батьки дозволили: відкриваємо Play Маркет і натискаємо «Встановити» */
    fun startInstall(pkg: String) {
        installPkg = pkg
        installUntil = System.currentTimeMillis() + 30_000L
        runCatching {
            startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$pkg"))
                    .setPackage(PLAY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }
    }

    private fun handlePlayStore() {
        val now = System.currentTimeMillis()
        val cancel = cancelPkg
        if (cancel != null && now < cancelUntil && clickByTexts(CANCEL_TEXTS, prefix = true)) {
            cancelPkg = null
            val label = cancelLabel
            handler.postDelayed({ showStoreRequest(cancel, label) }, 700)
        }
        if (installPkg != null && now < installUntil && clickByTexts(INSTALL_TEXTS, prefix = false)) {
            installUntil = now  // натиснули один раз
        }
    }

    /** Знайти на екрані кнопку з таким текстом і натиснути її */
    private fun clickByTexts(texts: List<String>, prefix: Boolean): Boolean {
        val root = rootInActiveWindow ?: return false
        for (t in texts) {
            val nodes = root.findAccessibilityNodeInfosByText(t) ?: continue
            for (n in nodes) {
                val label = (n.text ?: n.contentDescription)?.toString()?.trim() ?: continue
                val match = label.equals(t, ignoreCase = true) || (prefix && label.startsWith(t, ignoreCase = true))
                if (!match || !n.isVisibleToUser) continue
                var c: AccessibilityNodeInfo? = n
                while (c != null && !c.isClickable) c = c.parent
                if (c != null && c.isEnabled && c.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true
            }
        }
        return false
    }

    private fun showStoreRequest(pkg: String, label: String) {
        startActivity(
            Intent(this, StoreActivity::class.java)
                .putExtra(StoreActivity.EXTRA_PACKAGE, pkg)
                .putExtra(StoreActivity.EXTRA_LABEL, label)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        )
    }

    private fun showLock() {
        val now = System.currentTimeMillis()
        if (now - lastBlockAt < 600) return
        lastBlockAt = now
        startActivity(
            Intent(this, LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
        )
    }

    private fun showInstallPrompt(pkg: String) {
        val now = System.currentTimeMillis()
        if (now - lastBlockAt < 800) return
        lastBlockAt = now
        promptedInstalls += pkg
        val label = rules.labels[pkg] ?: Usage.launcherApps(this)[pkg] ?: pkg
        startActivity(
            Intent(this, InstallActivity::class.java)
                .putExtra(InstallActivity.EXTRA_PACKAGE, pkg)
                .putExtra(InstallActivity.EXTRA_LABEL, label)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        )
    }

    private fun block(reason: String, pkg: String) {
        val now = System.currentTimeMillis()
        if (now - lastBlockAt < 800) return
        lastBlockAt = now
        performGlobalAction(GLOBAL_ACTION_HOME)
        val label = rules.labels[pkg] ?: Usage.launcherApps(this)[pkg] ?: ""
        startActivity(
            Intent(this, BlockActivity::class.java)
                .putExtra(BlockActivity.EXTRA_REASON, reason)
                .putExtra(BlockActivity.EXTRA_APP, label)
                .putExtra(BlockActivity.EXTRA_PACKAGE, pkg)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        )
    }

    private fun checkUrl(pkg: String) {
        if (rules.sites.isEmpty()) return
        val root = rootInActiveWindow ?: return
        for (id in URL_BARS[pkg].orEmpty()) {
            val nodes = root.findAccessibilityNodeInfosByViewId(id) ?: continue
            for (node in nodes) {
                val text = node.text?.toString()?.trim().orEmpty()
                if (text.isEmpty() || node.isFocused) continue
                val host = hostOf(text) ?: continue
                if (rules.isSiteBlocked(host)) {
                    performGlobalAction(GLOBAL_ACTION_BACK)
                    block("Сайт $host заборонили батьки.", "")
                    return
                }
            }
        }
    }

    private fun hostOf(text: String): String? {
        val withScheme = if (text.contains("://")) text else "https://$text"
        val host = runCatching { Uri.parse(withScheme).host }.getOrNull() ?: return null
        return if (host.contains('.')) host else null
    }

    /** Не даємо вимкнути захист у налаштуваннях, поки телефон під'єднано до батьків */
    private fun protectSettings() {
        // Хвилина на завершення налаштування, щоб не заважати одразу після увімкнення
        if (System.currentTimeMillis() - connectedAt < 60_000L) return
        if (prefs.inSetup()) return
        if (!rules.linked || !Usage.isAdminActive(this) || !Usage.hasUsageAccess(this)) return
        val root = rootInActiveWindow ?: return
        val found = root.findAccessibilityNodeInfosByText(getString(R.string.app_name))
        if (!found.isNullOrEmpty() && found.any { it.isVisibleToUser }) {
            block("Налаштування захисту змінюють лише батьки. Щоб вимкнути контроль, відкрий «Під Крилом» → Налаштування.", "")
        }
    }
}
