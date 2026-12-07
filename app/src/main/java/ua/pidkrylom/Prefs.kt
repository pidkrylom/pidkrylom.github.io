package ua.pidkrylom

import android.content.Context
import android.os.Build

/** Те, що додаток пам'ятає на телефоні. */
class Prefs(context: Context) {
    private val sp = context.getSharedPreferences("pid_krylom", Context.MODE_PRIVATE)

    /** "parent" або "child"; null — ще не обрано */
    var mode: String?
        get() = sp.getString("mode", null)
        set(v) = sp.edit().putString("mode", v).apply()

    /** Секретний токен телефону дитини */
    var token: String?
        get() = sp.getString("token", null)
        set(v) = sp.edit().putString("token", v).apply()

    var childName: String
        get() = sp.getString("child_name", "") ?: ""
        set(v) = sp.edit().putString("child_name", v).apply()

    var code: String
        get() = sp.getString("code", "") ?: ""
        set(v) = sp.edit().putString("code", v).apply()

    /** Останні правила з сервера (JSON), щоб працювати й без інтернету */
    var rulesJson: String?
        get() = sp.getString("rules", null)
        set(v) = sp.edit().putString("rules", v).apply()

    /** Додатки, які ми «заморозили» (сірі іконки) як власник пристрою */
    var suspended: Set<String>
        get() = sp.getStringSet("suspended", emptySet()) ?: emptySet()
        set(v) = sp.edit().putStringSet("suspended", v).apply()

    /** До цього часу дитина з батьками вмикає дозволи — налаштування не блокуємо */
    var setupUntil: Long
        get() = sp.getLong("setup_until", 0L)
        set(v) = sp.edit().putLong("setup_until", v).apply()

    fun inSetup(): Boolean = System.currentTimeMillis() < setupUntil

    /** Користувач натиснув «Пізніше» на оновленні — не питати до цього часу */
    var updateSnoozeUntil: Long
        get() = sp.getLong("update_snooze", 0L)
        set(v) = sp.edit().putLong("update_snooze", v).apply()

    /** Коли служба востаннє перевіряла оновлення */
    var lastUpdateCheck: Long
        get() = sp.getLong("update_checked", 0L)
        set(v) = sp.edit().putLong("update_checked", v).apply()

    /** Дитина підтвердила «Так, це мій тато/мама» */
    var parentConfirmed: Boolean
        get() = sp.getBoolean("parent_confirmed", false)
        set(v) = sp.edit().putBoolean("parent_confirmed", v).apply()

    fun clearChild() {
        sp.edit().remove("parent_confirmed").apply()
        sp.edit().remove("token").remove("child_name").remove("code").remove("rules").remove("mode").apply()
    }

    companion object {
        fun deviceName(): String {
            val maker = Build.MANUFACTURER.replaceFirstChar { it.uppercase() }
            return if (Build.MODEL.startsWith(Build.MANUFACTURER, ignoreCase = true)) Build.MODEL else "$maker ${Build.MODEL}"
        }
    }
}
