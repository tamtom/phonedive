package app.phonedive

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder

/** A foreground service of type microphone, so Android lets PhoneDive listen while another app is in front. */
class VoiceService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_END) {
            AgentService.instance?.endSession("notification")
            stopSelf()
            return START_NOT_STICKY
        }
        val res = Strings.of(this, Prefs(this))
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, res.getString(R.string.notif_channel_session), NotificationManager.IMPORTANCE_LOW)
        )
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val end = PendingIntent.getService(this, 1, Intent(this, VoiceService::class.java).setAction(ACTION_END), PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle(res.getString(R.string.notif_listening_title))
            .setContentText(res.getString(R.string.notif_listening_text))
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, res.getString(R.string.notif_action_end), end).build())
            .setOngoing(true)
            .build()
        // Without the microphone permission, Android refuses a microphone service and the app crashed.
        if (checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            L.i("PhoneDive", "voice service not started: the microphone permission is off")
            stopSelf()
            return START_NOT_STICKY
        }
        runCatching { startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE) }
            .onFailure { L.i("PhoneDive", "voice service not started: ${it.message}"); stopSelf() }
        return START_NOT_STICKY
    }

    companion object {
        const val CHANNEL = "session"
        const val ACTION_END = "app.phonedive.END"
    }
}
