package app.phonedive

import android.content.Context
import android.content.res.Configuration
import java.util.Locale

/**
 * Runtime localization helper backed by Android's `values/strings.xml` (EN default)
 * and `values-ar/strings.xml` (AR). Works cleanly in Activity, AccessibilityService,
 * ForegroundService, TileService, and AppWidgetProvider with zero hardcoded UI strings.
 */
object Strings {
    const val LANG_EN = "en"
    const val LANG_AR = "ar"

    fun normalize(code: String?): String = if (code == LANG_AR) LANG_AR else LANG_EN

    fun isRtl(lang: String): Boolean = normalize(lang) == LANG_AR

    fun localizedContext(base: Context, lang: String): Context {
        val code = normalize(lang)
        val locale = Locale.forLanguageTag(code)
        val cfg = Configuration(base.resources.configuration)
        cfg.setLocale(locale)
        cfg.setLayoutDirection(locale)
        return base.createConfigurationContext(cfg)
    }

    fun of(base: Context, prefs: Prefs): Context = localizedContext(base, prefs.appLanguage)

    fun of(base: Context, arabic: Boolean): Context =
        localizedContext(base, if (arabic) LANG_AR else LANG_EN)
}
