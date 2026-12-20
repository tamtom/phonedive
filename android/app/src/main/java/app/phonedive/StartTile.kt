package app.phonedive

import android.app.PendingIntent
import android.content.Intent
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/** Quick Settings tile: start listening immediately or end the session from anywhere. */
class StartTile : TileService() {
    override fun onStartListening() = refresh()

    override fun onClick() {
        val svc = AgentService.instance
        if (svc == null) {
            val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
            return
        }
        if (svc.sessionOn) svc.endSession("tile") else svc.startSession(listenNow = true)
        refresh()
    }

    private fun refresh() {
        val tile = qsTile ?: return
        val on = AgentService.instance?.sessionOn == true
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.subtitle = if (AgentService.instance == null) "Set up" else if (on) "Active" else "Tap to talk"
        tile.updateTile()
    }
}
