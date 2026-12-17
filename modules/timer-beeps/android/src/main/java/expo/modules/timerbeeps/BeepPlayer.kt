package expo.modules.timerbeeps

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.SoundPool
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Plays the timer's beeps at the instants JS gives (#715), so they continue
 * while the app is in the background or the phone is locked. No timer logic
 * here: a list of (instant, kind), nothing else. Same API as iOS.
 *
 * While a schedule runs: a mediaPlayback foreground service (its notification,
 * process kept), a partial wake lock (the CPU keeps the beeps' timing with the
 * screen off), the beep files loaded in a SoundPool. All released after the
 * last beep, at cancel, or for good on a call / audio focus loss.
 */
object BeepPlayer {
  private const val TAG = "TimerBeeps"
  val KINDS = listOf("tick", "go", "done")
  /** A beep that cannot play within this delay of its instant is dropped, never played late. */
  const val LATE_MS = 100L
  /** Service and wake lock released this long after the end of the last beep. */
  const val TAIL_MS = 500L
  private const val LOAD_TIMEOUT_MS = 2000L

  private val thread = HandlerThread("timer-beeps").apply { start() }
  private val handler = Handler(thread.looper)
  /** Every posted beep, focus release and end carries it: removed at stop. */
  private val token = Any()

  // State, on `thread` only.
  private var context: Context? = null
  private var pool: SoundPool? = null
  private var soundIds = mapOf<String, Int>()
  private var durationsMs = mapOf<String, Long>()
  private var notificationTexts = mapOf<String, String>()
  private var volume = 1f
  private var wakeLock: PowerManager.WakeLock? = null
  private var focusRequest: AudioFocusRequest? = null

  /** Read by the service: false = the service stops itself as soon as it is foreground. */
  @Volatile var serviceWanted = false
    private set

  private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
    // Call, another app taking the audio: stop for good, nothing replayed.
    if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
      onThread(Unit) { stopLocked("audio focus lost ($change)") }
    }
  }

  /**
   * Replaces any previous schedule. `atMs` counts from this call. Returns
   * false when nothing will play (bad input, files, service refused…).
   */
  fun schedule(ctx: Context, beeps: List<Any?>, options: Map<String, Any?>): Boolean {
    val base = SystemClock.uptimeMillis()
    val loaded = CountDownLatch(KINDS.size)
    val prepared = onThread(false) { prepareLocked(ctx.applicationContext, options, loaded) }
    if (!prepared) return false
    // Waited here, not on `thread`: SoundPool reports loading on that thread's looper.
    val ready = try { loaded.await(LOAD_TIMEOUT_MS, TimeUnit.MILLISECONDS) } catch (e: InterruptedException) { false }
    if (!ready) {
      Log.e(TAG, "schedule refused: sounds not loaded")
      cancel()
      return false
    }
    return onThread(false) { startLocked(base, beeps) }
  }

  /** Stops everything; returns once no beep can play any more. */
  fun cancel() {
    onThread(Unit) { stopLocked(null) }
  }

  /** Runs `block` on `thread` and waits for it; an exception becomes a log line and `fallback`. */
  private fun <T> onThread(fallback: T, block: () -> T): T {
    val run = {
      try { block() } catch (e: Throwable) {
        Log.e(TAG, "failed", e)
        try { stopLocked(null) } catch (e2: Throwable) { Log.e(TAG, "stop failed", e2) }
        fallback
      }
    }
    if (Looper.myLooper() == thread.looper) return run()
    val done = CountDownLatch(1)
    var result = fallback
    handler.post {
      result = run()
      done.countDown()
    }
    done.await()
    return result
  }

  // Locked (on `thread`)

  private fun prepareLocked(ctx: Context, options: Map<String, Any?>, loaded: CountDownLatch): Boolean {
    stopLocked(null)
    val v = (options["volume"] as? Number)?.toFloat() ?: 1f
    if (v.isNaN() || v <= 0f) return false
    val notification = options["notification"] as? Map<*, *>
    if (KEYS_NOTIFICATION.any { (notification?.get(it) as? String).isNullOrBlank() }) {
      Log.e(TAG, "schedule refused: notification texts missing")
      return false
    }
    // The very files the screen plays (written by the screen in its cache).
    val sounds = options["sounds"] as? Map<*, *> ?: return false
    val files = KINDS.mapNotNull { kind ->
      (sounds[kind] as? String)?.let { filePath(it) }?.takeIf { File(it).isFile }?.let { kind to it }
    }.toMap()
    if (files.size != KINDS.size) {
      Log.e(TAG, "schedule refused: missing sound file")
      return false
    }
    val newPool = SoundPool.Builder()
      .setMaxStreams(KINDS.size)
      .setAudioAttributes(AUDIO_ATTRIBUTES)
      .build()
    newPool.setOnLoadCompleteListener { p, _, status ->
      if (p === pool && status == 0) loaded.countDown()
    }
    pool = newPool
    context = ctx
    volume = v.coerceAtMost(1f)
    soundIds = files.mapValues { (_, path) -> newPool.load(path, 1) }
    durationsMs = files.mapValues { (_, path) -> wavDurationMs(path) }
    notificationTexts = KEYS_NOTIFICATION.associateWith { notification?.get(it) as String }
    return true
  }

  private fun startLocked(base: Long, beeps: List<Any?>): Boolean {
    val ctx = context ?: return false
    if (pool == null) return false
    val entries = beeps.mapNotNull { item ->
      val beep = item as? Map<*, *> ?: return@mapNotNull null
      val atMs = (beep["atMs"] as? Number)?.toDouble() ?: return@mapNotNull null
      val kind = beep["kind"] as? String ?: return@mapNotNull null
      if (atMs.isNaN() || atMs.isInfinite() || atMs < 0 || kind !in soundIds) null
      else (base + atMs.toLong()) to kind
    }.sortedBy { it.first }
      // Already past once everything is ready: dropped, never played late.
      .filter { it.first >= SystemClock.uptimeMillis() }
    val last = entries.lastOrNull()
    if (last == null) {
      stopLocked(null)
      return false
    }

    val intent = Intent(ctx, TimerBeepsService::class.java)
    notificationTexts.forEach { (key, value) -> intent.putExtra(key, value) }
    try {
      serviceWanted = true
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) ctx.startForegroundService(intent) else ctx.startService(intent)
    } catch (e: Exception) {
      // Android 12+: ForegroundServiceStartNotAllowedException when the start is not allowed.
      Log.e(TAG, "schedule refused: foreground service not started", e)
      stopLocked(null)
      return false
    }

    val endAt = last.first + (durationsMs[last.second] ?: 0L) + TAIL_MS
    val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
    wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AthleX:timer-beeps").apply {
      setReferenceCounted(false)
      acquire(endAt - SystemClock.uptimeMillis() + 5_000L)
    }
    for ((at, kind) in entries) {
      handler.postAtTime({ playLocked(at, kind) }, token, at)
    }
    handler.postAtTime({ stopLocked(null) }, token, endAt)
    return true
  }

  private fun playLocked(at: Long, kind: String) {
    val p = pool ?: return
    if (SystemClock.uptimeMillis() - at > LATE_MS) {
      Log.e(TAG, "beep dropped: late")
      return
    }
    if (!requestFocusLocked()) {
      // A call holds the audio: stop for good.
      stopLocked("audio focus refused")
      return
    }
    p.play(soundIds.getValue(kind), volume, volume, 1, 0, 1f)
    // Focus given back right after the beep: the user's music comes back up.
    handler.postAtTime({ abandonFocusLocked() }, token, SystemClock.uptimeMillis() + (durationsMs[kind] ?: 0L) + 50L)
  }

  /** Brief, may-duck focus, as the screen's beeps (expo-av DuckOthers): music lowered at most, never stopped. */
  private fun requestFocusLocked(): Boolean {
    val am = context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return false
    val result = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      val request = focusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
        .setAudioAttributes(AUDIO_ATTRIBUTES)
        .setOnAudioFocusChangeListener(focusListener, handler)
        .build()
      focusRequest = request
      am.requestAudioFocus(request)
    } else {
      @Suppress("DEPRECATION")
      am.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
    }
    return result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
  }

  private fun abandonFocusLocked() {
    val am = context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      focusRequest?.let { am.abandonAudioFocusRequest(it) }
    } else {
      @Suppress("DEPRECATION")
      am.abandonAudioFocus(focusListener)
    }
  }

  /** Stops for good: nothing scheduled, sounds released, focus, wake lock and service given back. */
  private fun stopLocked(reason: String?) {
    if (reason != null && pool != null) Log.e(TAG, "stopped: $reason")
    handler.removeCallbacksAndMessages(token)
    pool?.let { p ->
      pool = null
      p.autoPause()
      p.release()
    }
    soundIds = emptyMap()
    durationsMs = emptyMap()
    notificationTexts = emptyMap()
    abandonFocusLocked()
    focusRequest = null
    wakeLock?.let { if (it.isHeld) it.release() }
    wakeLock = null
    serviceWanted = false
    TimerBeepsService.stopRunning()
  }

  /** Notification texts, given by JS (t()): the module ships no displayed text. */
  val KEYS_NOTIFICATION = listOf(
    TimerBeepsService.EXTRA_CHANNEL_NAME, TimerBeepsService.EXTRA_TITLE, TimerBeepsService.EXTRA_TEXT,
  )

  private val AUDIO_ATTRIBUTES: AudioAttributes = AudioAttributes.Builder()
    .setUsage(AudioAttributes.USAGE_MEDIA)
    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
    .build()

  private fun filePath(uri: String): String = if (uri.startsWith("file://")) uri.removePrefix("file://") else uri

  /** WAV written by the screen (buildMultiWAV: 44-byte header, byte rate at offset 28). */
  private fun wavDurationMs(path: String): Long = try {
    RandomAccessFile(path, "r").use { f ->
      f.seek(28)
      val b = ByteArray(4)
      f.readFully(b)
      val byteRate = (b[0].toLong() and 0xff) or ((b[1].toLong() and 0xff) shl 8) or
        ((b[2].toLong() and 0xff) shl 16) or ((b[3].toLong() and 0xff) shl 24)
      if (byteRate > 0) (f.length() - 44) * 1000 / byteRate else 1000L
    }
  } catch (e: Exception) {
    1000L
  }
}
