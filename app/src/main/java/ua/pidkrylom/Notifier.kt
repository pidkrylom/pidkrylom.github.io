package ua.pidkrylom

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import org.json.JSONObject

/** Сповіщення від Бубо: батьки відповіли на запит дитини. */
object Notifier {
    private const val CHANNEL = "answers"

    private fun ensureChannel(c: Context): NotificationManager {
        val nm = c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Відповіді батьків", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Батьки дозволили або не дозволили те, що ти просив(ла)"
                }
            )
        }
        return nm
    }

    /** Одна відповідь з child_poll → answers */
    fun answer(c: Context, a: JSONObject) {
        val approved = a.optBoolean("approved")
        val label = a.optString("label").takeIf { it.isNotEmpty() && it != "null" } ?: "додаток"
        val minutes = a.optInt("minutes", 0)
        val (title, text) = when (a.optString("kind")) {
            "time" -> if (approved) "Батьки дали ще $minutes хв!" to (if (a.isNull("package")) "Можна користуватися телефоном." else "Можна відкривати $label.")
                      else "Батьки не дали ще часу" to "Можна поговорити з ними про це пізніше."
            "store" -> if (approved) "Можна встановити $label!" to "Батьки дозволили. Завантаження почнеться само, або натисни тут."
                       else "Батьки не дозволили $label" to "Можна поговорити з ними про це пізніше."
            "install" -> if (approved) "$label дозволено!" to "Можеш відкривати." else "Батьки не дозволили $label" to "Додаток залишиться заблокованим."
            else -> return
        }
        val pkg = a.optString("package").takeIf { it.isNotEmpty() && it != "null" }
        val open = if (a.optString("kind") == "store" && approved)
            Intent(Intent.ACTION_VIEW, Uri.parse(if (pkg != null) "market://details?id=$pkg" else "market://search?q=" + Uri.encode(label)))
        else Intent(c, MainActivity::class.java)
        val pi = PendingIntent.getActivity(
            c, (title + text).hashCode(), open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val n = Notification.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build()
        runCatching { ensureChannel(c).notify((title + text).hashCode(), n) }
    }

    /** Вийшла нова версія «Під Крилом» */
    fun update(c: Context, versionName: String) {
        val pi = PendingIntent.getActivity(
            c, 4242, Intent(c, UpdateActivity::class.java).putExtra(UpdateActivity.EXTRA_NAME, versionName)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val n = Notification.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setContentTitle("Є нова версія «Під Крилом»")
            .setContentText("Натисни, щоб оновити. Налаштування збережуться.")
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build()
        runCatching { ensureChannel(c).notify(4242, n) }
    }

    /** Батьки перевірили завдання */
    fun task(c: Context, a: JSONObject) {
        val approved = a.optBoolean("approved")
        val minutes = a.optInt("minutes")
        val label = a.optString("label").takeIf { it.isNotEmpty() && it != "null" }
        val title = if (approved) "Завдання зараховано! +$minutes хв" else "Завдання ще не зараховано"
        val text = if (approved) "«${a.optString("title")}» — молодець! " + (if (label != null) "Можна більше часу в $label." else "Можна більше часу в телефоні.")
                   else "Батьки кажуть, що «${a.optString("title")}» ще не готово. Спробуй ще раз!"
        val pi = PendingIntent.getActivity(
            c, (title + text).hashCode(), Intent(c, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val n = Notification.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build()
        runCatching { ensureChannel(c).notify((title + text).hashCode(), n) }
    }
}
