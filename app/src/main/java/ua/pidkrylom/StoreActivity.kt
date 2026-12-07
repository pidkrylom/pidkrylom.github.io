package ua.pidkrylom

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.LinearLayout

/**
 * Дитина почала встановлювати новий додаток, а батьки просили питати дозволу.
 * Бубо вже натиснув «Скасувати» в Play Маркеті і питає батьків.
 * Якщо дозволять — завантаження почнеться знову саме.
 */
class StoreActivity : Activity() {

    companion object {
        const val EXTRA_PACKAGE = "package"
        const val EXTRA_LABEL = "label"
    }

    private var pkg: String? = null
    private var label: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        readIntent(intent)
        showAsk()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        readIntent(intent)
        showAsk()
    }

    private fun readIntent(i: Intent) {
        pkg = i.getStringExtra(EXTRA_PACKAGE)
        label = i.getStringExtra(EXTRA_LABEL)
    }

    private fun page(build: (LinearLayout) -> Unit) {
        val (root, col) = Ui.screen(this)
        col.addView(Ui.header(this))
        build(col)
        setContentView(root)
        Ui.animateIn(col)
    }

    private fun showAsk() {
        val rules = Rules.fromString(Prefs(this).rulesJson)
        val who = if (rules.parentRole == "mom") "Мама просила" else "Тато просив"
        val title = if (!label.isNullOrEmpty()) "Ого, ти хочеш $label!" else "Спершу спитаймо батьків"
        page { col ->
            col.addView(Ui.owl(this, 110))
            col.addView(Ui.bubble(this, title, "$who питати дозволу на нові додатки, тож я поставив завантаження на паузу. Попроси батьків, і якщо вони дозволять, завантаження почнеться саме."))
            Ask.store(this, col, label, pkg, onSent = { showSent() }, onGranted = { startInstall() })
            col.addView(Ui.quiet(this, "Добре, не зараз") { goHome() })
        }
    }

    private fun showSent() {
        page { col ->
            col.addView(Ui.owl(this))
            col.addView(Ui.bubble(this, "Запит надіслано!", "Щойно батьки дозволять, я сам знову запущу завантаження і скажу тобі сповіщенням."))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Добре") { goHome() })
        }
    }

    private fun startInstall() {
        val p = pkg
        if (p != null && GuardService.instance != null) {
            GuardService.instance?.startInstall(p)
        } else {
            packageManager.getLaunchIntentForPackage("com.android.vending")?.let { startActivity(it) }
        }
        finish()
    }

    private fun goHome() {
        startActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        finish()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        goHome()
    }
}
