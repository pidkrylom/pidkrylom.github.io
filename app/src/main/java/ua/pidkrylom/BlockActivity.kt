package ua.pidkrylom

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.view.Gravity

/**
 * Відкрили заблокований додаток: Бубо каже, що він заблокований.
 * Телефон при цьому працює. Можна попросити ще часу або ввести код батьків.
 */
class BlockActivity : Activity() {

    companion object {
        const val EXTRA_REASON = "reason"
        const val EXTRA_APP = "app"
        const val EXTRA_PACKAGE = "package"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        showMain()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        showMain()
    }

    private val reason get() = intent.getStringExtra(EXTRA_REASON) ?: "Цей додаток зараз недоступний."
    private val app get() = intent.getStringExtra(EXTRA_APP).orEmpty()
    private val pkg get() = intent.getStringExtra(EXTRA_PACKAGE).orEmpty()

    private fun page(build: (android.widget.LinearLayout) -> Unit) {
        val (root, col) = Ui.screen(this)
        col.addView(Ui.header(this))
        build(col)
        setContentView(root)
        Ui.animateIn(col)
    }

    private fun showMain() {
        page { col ->
            col.addView(Ui.owl(this, 150))
            col.addView(Ui.bubble(this, if (app.isNotEmpty()) "$app заблоковано" else "Бубо каже: стоп!", reason))
            col.addView(Ui.label(this, "Решта телефону працює як завжди.", size = 14f).apply { gravity = Gravity.CENTER })
            col.addView(Ui.spacer(this))
            val premium = Rules.fromString(Prefs(this).rulesJson).premium
            if (pkg.isNotEmpty() && premium) col.addView(Ui.primary(this, "Попросити ще часу") { showAsk() })
            col.addView(Ui.secondary(this, "На головний екран") { goHome() })
        }
    }

    private fun showAsk() {
        page { col ->
            col.addView(Ui.owl(this, 100))
            col.addView(Ui.bubble(this, "Ще часу для $app", "Попроси батьків. Вони побачать твій запит і вирішать."))
            Ask.time(this, col, pkg, app.ifEmpty { pkg }, onSent = { showSent() }, onGranted = { showGranted() })
            col.addView(Ui.quiet(this, "Назад") { showMain() })
        }
    }

    private fun showSent() {
        page { col ->
            col.addView(Ui.owl(this))
            col.addView(Ui.bubble(this, "Запит надіслано!", "Щойно батьки відповідять, я скажу тобі сповіщенням."))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Добре") { goHome() })
        }
    }

    private fun showGranted() {
        page { col ->
            col.addView(Ui.owl(this))
            col.addView(Ui.bubble(this, "Ура, час додано!", "Можеш відкривати $app."))
            col.addView(Ui.spacer(this))
            col.addView(Ui.primary(this, "Відкрити $app") {
                packageManager.getLaunchIntentForPackage(pkg)?.let { startActivity(it) }
                finish()
            })
        }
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
