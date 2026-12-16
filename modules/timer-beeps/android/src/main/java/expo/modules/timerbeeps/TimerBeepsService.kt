package expo.modules.timerbeeps

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * Foreground service of type mediaPlayback (#715): its permanent notification
 * says the timer's beeps keep playing; it keeps the process while they do.
 * It plays nothing itself (BeepPlayer does). Texts come from JS. A tap on the
 * notification brings the app back where it was (the running timer). No
 * action button.
 *
 * Never stopped from outside before it is foreground: BeepPlayer only clears
 * `serviceWanted`; the running instance stops itself, or a pending one does
 * right after startForeground.
 */
class TimerBeepsService : Service() {

  companion object {
    private const val TAG = "TimerBeeps"
    private const val CHANNEL_ID = "athlex_timer_beeps"
    private const val NOTIFICATION_ID = 9002
    const val EXTRA_CHANNEL_NAME = "channelName"
    const val EXTRA_TITLE = "title"
    const val EXTRA_TEXT = "text"

    @Volatile private var running: TimerBeepsService? = null

    fun stopRunning() {
      running?.stopNow()
    }
  }

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    try {
      val notification = buildNotification(intent)
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
      } else {
        startForeground(NOTIFICATION_ID, notification)
      }
      running = this
    } catch (e: Exception) {
      Log.e(TAG, "startForeground failed", e)
      BeepPlayer.cancel()
      stopSelf()
      return START_NOT_STICKY
    }
    // Cancelled before this instance came up: foreground first, then stop.
    if (!BeepPlayer.serviceWanted) stopNow()
    return START_NOT_STICKY
  }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onDestroy() {
    if (running === this) running = null
    super.onDestroy()
  }

  private fun stopNow() {
    running = null
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
        stopForeground(STOP_FOREGROUND_REMOVE)
      } else {
        @Suppress("DEPRECATION")
        stopForeground(true)
      }
    } catch (e: Exception) {
      Log.e(TAG, "stopForeground failed", e)
    }
    stopSelf()
  }

  private fun buildNotification(intent: Intent?): Notification {
    val title = intent?.getStringExtra(EXTRA_TITLE).orEmpty()
    val text = intent?.getStringExtra(EXTRA_TEXT).orEmpty()
    val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      // Low importance: no sound, no pop-up.
      val channel = NotificationChannel(
        CHANNEL_ID,
        intent?.getStringExtra(EXTRA_CHANNEL_NAME).orEmpty().ifBlank { title },
        NotificationManager.IMPORTANCE_LOW,
      ).apply { setShowBadge(false) }
      getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
      Notification.Builder(this, CHANNEL_ID)
    } else {
      @Suppress("DEPRECATION")
      Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
    }
    // Same intent as the launcher icon: the existing task comes back, on the running timer.
    val launch = packageManager.getLaunchIntentForPackage(packageName)
    val content = launch?.let {
      PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
    return builder
      .setContentTitle(title)
      .setContentText(text)
      .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
      .setOngoing(true)
      .setOnlyAlertOnce(true)
      .setShowWhen(false)
      .setContentIntent(content)
      .build()
  }
}
