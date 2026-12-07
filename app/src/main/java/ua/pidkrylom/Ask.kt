package ua.pidkrylom

import android.app.Activity
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.Toast

/**
 * Спільні шматки інтерфейсу: «Попросити ще часу» та «Ввести код батьків».
 * Використовуються на екрані блокування телефону й на екрані заблокованого додатку.
 */
object Ask {

    private val MINUTES = listOf(15, 30, 60)
    private val LABELS = listOf("15 хв", "30 хв", "1 год")

    private fun toast(a: Activity, s: String) = Toast.makeText(a, s, Toast.LENGTH_LONG).show()

    private fun bg(work: () -> Unit) = Thread { runCatching(work) }.start()

    /** Після коду батьків — одразу забираємо нові правила */
    fun refreshRules(a: Activity) {
        val prefs = Prefs(a)
        val token = prefs.token ?: return
        runCatching { Api.poll(token) }.getOrNull()?.let { prefs.rulesJson = it.toString() }
        GuardService.instance?.reloadRules()
    }

    private fun pinError(a: Activity, r: org.json.JSONObject?) {
        when {
            r == null -> toast(a, "Немає інтернету. Спробуй ще раз.")
            r.optString("error") == "no_pin" -> toast(a, "Батьки ще не створили код батьків.")
            r.optString("error") == "need_premium" -> toast(a, "Ця функція доступна з тарифом Преміум у батьків.")
            r.optString("error") == "too_many" -> toast(a, "Забагато спроб. Попроси батьків на сайті.")
            else -> toast(a, "Неправильний код")
        }
    }

    /**
     * «Попросити ще часу»: вибір хвилин, повідомлення батькам або код батьків.
     * pkg = null — для всього телефону.
     */
    fun time(a: Activity, col: LinearLayout, pkg: String?, label: String, onSent: () -> Unit, onGranted: () -> Unit) {
        var minutes = 30
        col.addView(Ui.label(a, "Скільки ще часу потрібно?", Ui.TEXT, 16f))
        val chips = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        fun drawChips() {
            chips.removeAllViews()
            chips.addView(Ui.tabs(a, LABELS, MINUTES.indexOf(minutes)) { minutes = MINUTES[it]; drawChips() })
        }
        drawChips()
        col.addView(chips)
        col.addView(Ui.label(a, "Повідомлення батькам (необов'язково)"))
        val msg = Ui.input(a, "Наприклад: доробляю домашку", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES)
        col.addView(msg)
        col.addView(Ui.primary(a, "Надіслати батькам") {
            val token = Prefs(a).token ?: return@primary
            val text = msg.text.toString().trim()
            bg {
                val r = runCatching { Api.requestTime(token, pkg, label, minutes, text) }.getOrNull()
                a.runOnUiThread { if (r?.optBoolean("ok") == true) onSent() else toast(a, "Не вдалося надіслати. Перевір інтернет.") }
            }
        })
        pinBlock(a, col, "Код батьків одразу додасть час") { pin ->
            val token = Prefs(a).token ?: return@pinBlock
            bg {
                val r = runCatching { Api.pinGrant(token, "time", pkg, label, minutes, pin) }.getOrNull()
                if (r != null && r.optBoolean("ok")) refreshRules(a)
                a.runOnUiThread { if (r != null && r.optBoolean("ok")) onGranted() else pinError(a, r) }
            }
        }
    }

    /** «Попросити новий додаток» ще до встановлення */
    fun store(a: Activity, col: LinearLayout, presetName: String?, pkg: String?, onSent: () -> Unit, onGranted: () -> Unit) {
        col.addView(Ui.label(a, "Який додаток хочеш встановити?", Ui.TEXT, 16f))
        val name = Ui.input(a, "Наприклад: Minecraft")
        if (!presetName.isNullOrEmpty()) name.setText(presetName)
        col.addView(name)
        col.addView(Ui.label(a, "Навіщо він тобі? (необов'язково)"))
        val msg = Ui.input(a, "Наприклад: грати з другом", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES)
        col.addView(msg)
        col.addView(Ui.primary(a, "Попросити батьків") {
            val n = name.text.toString().trim()
            if (n.isEmpty()) { toast(a, "Напиши назву додатку"); return@primary }
            val token = Prefs(a).token ?: return@primary
            bg {
                val r = runCatching { Api.requestStore(token, n, msg.text.toString().trim(), pkg) }.getOrNull()
                a.runOnUiThread { if (r?.optBoolean("ok") == true) onSent() else toast(a, "Не вдалося надіслати. Перевір інтернет.") }
            }
        })
        pinBlock(a, col, "Або батьки вводять свій код тут") { pin ->
            val token = Prefs(a).token ?: return@pinBlock
            val n = name.text.toString().trim().ifEmpty { "Новий додаток" }
            bg {
                val r = runCatching { Api.pinGrant(token, "store", pkg, n, null, pin) }.getOrNull()
                if (r != null && r.optBoolean("ok")) refreshRules(a)
                a.runOnUiThread { if (r != null && r.optBoolean("ok")) onGranted() else pinError(a, r) }
            }
        }
    }

    /** Кнопка «Ввести код батьків», що розгортає поле для коду */
    private fun pinBlock(a: Activity, col: LinearLayout, hint: String, onPin: (String) -> Unit) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; visibility = View.GONE }
        val pin = Ui.input(a, "Код батьків", InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD).apply {
            textSize = 24f; gravity = Gravity.CENTER; letterSpacing = 0.2f
        }
        box.addView(Ui.label(a, hint, size = 14f))
        box.addView(pin)
        box.addView(Ui.primary(a, "Підтвердити") {
            val p = pin.text.toString().filter { it.isDigit() }
            if (p.length < 4) { toast(a, "Код має щонайменше 4 цифри"); return@primary }
            onPin(p)
        })
        col.addView(Ui.secondary(a, "Ввести код батьків") {
            box.visibility = if (box.visibility == View.VISIBLE) View.GONE else View.VISIBLE
        })
        col.addView(box)
    }
}
