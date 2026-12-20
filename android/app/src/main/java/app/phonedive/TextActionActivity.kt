package app.phonedive

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast

/**
 * Android Text Selection Menu handler ("Ask PhoneDive").
 * Highlight any text in any app -> tap "Ask PhoneDive" -> instant offline math/conversion OR live AI answer!
 */
class TextActionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val selected = intent?.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim().orEmpty()
        if (selected.isEmpty()) { finish(); return }

        // 0ms offline calculation / conversion / world time right from text selection!
        val local = LocalTools.answer(this, selected)
        val svc = AgentService.instance
        if (svc != null) {
            if (!svc.sessionOn) svc.startSession(listenNow = false)
            if (local != null) {
                svc.overlay.showAnswer("$selected\n$local", anchorBounds = null, onFollowUp = { svc.agent.sendFollowUp(it) })
            } else {
                val prompt = if (Words.hasArabic(selected)) "اشرح أو لخّص هذا النص باختصار: $selected"
                else "Briefly explain or answer this selected text: $selected"
                svc.agent.handle(prompt)
            }
        } else {
            Toast.makeText(this, local ?: "Turn on PhoneDive Controls first.", Toast.LENGTH_LONG).show()
        }
        finish()
    }
}
