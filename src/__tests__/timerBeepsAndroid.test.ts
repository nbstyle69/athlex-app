import fs from 'fs';
import path from 'path';

/**
 * #715 PR I — bips du chrono sans vidéo en arrière-plan, côté Android (module
 * local modules/timer-beeps). Le Kotlin est compilé en local
 * (compileDebugKotlin), pas en CI : ce contrôle lit le source (même pratique
 * que recorderReleaseAndroid.test.ts) ; le comportement se vérifie sur
 * appareil (protocole dans la PR J).
 */
const ROOT = path.join(__dirname, '..', '..');
const MOD = path.join(ROOT, 'modules', 'timer-beeps');
const KT = path.join(MOD, 'android', 'src', 'main', 'java', 'expo', 'modules', 'timerbeeps');
const read = (...p: string[]) => fs.readFileSync(path.join(...p), 'utf8');
const player = read(KT, 'BeepPlayer.kt');
const service = read(KT, 'TimerBeepsService.kt');
const mod = read(KT, 'TimerBeepsModule.kt');
const manifest = read(MOD, 'android', 'src', 'main', 'AndroidManifest.xml');
const block = (src: string, from: string, to: string) => {
  const i = src.indexOf(from);
  expect(i).toBeGreaterThanOrEqual(0);
  const j = src.indexOf(to, i + from.length);
  expect(j).toBeGreaterThan(i);
  return src.slice(i, j);
};

describe('timer-beeps Android — configuration (#715)', () => {
  it('module déclaré pour Android, iOS inchangé', () => {
    expect(JSON.parse(read(MOD, 'expo-module.config.json'))).toEqual({
      platforms: ['ios', 'android'],
      ios: { modules: ['TimerBeepsModule'] },
      android: { modules: ['expo.modules.timerbeeps.TimerBeepsModule'] },
    });
  });

  it('manifeste : service mediaPlayback non exporté, ses permissions et le wake lock, rien d’autre', () => {
    expect(manifest.match(/<uses-permission android:name="([^"]+)"/g)).toEqual([
      '<uses-permission android:name="android.permission.FOREGROUND_SERVICE"',
      '<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"',
      '<uses-permission android:name="android.permission.WAKE_LOCK"',
    ]);
    expect(manifest).toMatch(/<service\s+android:name="\.TimerBeepsService"\s+android:foregroundServiceType="mediaPlayback"\s+android:exported="false" \/>/);
    expect(manifest.match(/<service/g)?.length).toBe(1);
  });

  it('API identique à iOS : schedule et cancel, annulation à la destruction du module', () => {
    expect(mod).toContain('Name("TimerBeeps")');
    expect(mod).toMatch(/Function\("schedule"\) \{ beeps: List<Any\?>, options: Map<String, Any\?> ->/);
    expect(mod).toContain('BeepPlayer.schedule(ctx, beeps, options)');
    expect(mod).toMatch(/Function\("cancel"\) \{\s*BeepPlayer\.cancel\(\)/);
    expect(mod).toMatch(/OnDestroy \{\s*BeepPlayer\.cancel\(\)/);
    expect(mod.match(/Function\(/g)?.length).toBe(2);
  });
});

describe('timer-beeps Android — planification (#715)', () => {
  const schedule = block(player, 'fun schedule(', '/** Stops everything');
  const prepare = block(player, 'private fun prepareLocked(', 'private fun startLocked(');
  const start = block(player, 'private fun startLocked(', 'private fun playLocked(');

  it('instants comptés depuis l’appel, pris à l’entrée ; chargement attendu hors du fil des bips', () => {
    expect(schedule).toMatch(/^fun schedule\(ctx: Context, beeps: List<Any\?>, options: Map<String, Any\?>\): Boolean \{\s*val base = SystemClock\.uptimeMillis\(\)/);
    expect(schedule).toMatch(/loaded\.await\(LOAD_TIMEOUT_MS, TimeUnit\.MILLISECONDS\)/);
    expect(schedule).toMatch(/if \(!ready\) \{[\s\S]*?cancel\(\)\s*return false/);
    expect(start).toContain('(base + atMs.toLong()) to kind');
    expect(start).toContain('handler.postAtTime({ playLocked(at, kind) }, token, at)');
  });

  it('toute planification remplace la précédente ; rien à volume nul, sans textes ou sans fichiers', () => {
    expect(prepare).toMatch(/^private fun prepareLocked\([^)]*\): Boolean \{\s*stopLocked\(null\)/);
    expect(prepare).toContain('if (v.isNaN() || v <= 0f) return false');
    expect(prepare).toMatch(/KEYS_NOTIFICATION\.any \{ \(notification\?\.get\(it\) as\? String\)\.isNullOrBlank\(\) \}\) \{[\s\S]*?return false/);
    expect(prepare).toMatch(/if \(files\.size != KINDS\.size\) \{[\s\S]*?return false/);
  });

  it('les fichiers de l’écran, flux multimédia, volume du réglage ; aucun son embarqué', () => {
    expect(prepare).toMatch(/val sounds = options\["sounds"\] as\? Map<\*, \*> \?: return false/);
    expect(prepare).toContain('soundIds = files.mapValues { (_, path) -> newPool.load(path, 1) }');
    expect(player).toMatch(/AUDIO_ATTRIBUTES: AudioAttributes = AudioAttributes\.Builder\(\)\s*\.setUsage\(AudioAttributes\.USAGE_MEDIA\)/);
    expect(player).toContain('p.play(soundIds.getValue(kind), volume, volume, 1, 0, 1f)');
    expect(fs.existsSync(path.join(MOD, 'android', 'src', 'main', 'res'))).toBe(false);
  });

  it('rien en retard : bips passés retirés une fois prêt, bip de plus de 100 ms de retard abandonné', () => {
    expect(start).toContain('.filter { it.first >= SystemClock.uptimeMillis() }');
    expect(player).toContain('const val LATE_MS = 100L');
    expect(player).toMatch(/if \(SystemClock\.uptimeMillis\(\) - at > LATE_MS\) \{[\s\S]*?return\s*\}/);
  });

  it('service démarré seulement s’il reste un bip ; refus du système → rien ne joue', () => {
    const none = start.indexOf('if (last == null) {');
    const svc = start.indexOf('ctx.startForegroundService(intent)');
    expect(none).toBeGreaterThan(0);
    expect(svc).toBeGreaterThan(none);
    expect(start.slice(none, svc)).toMatch(/stopLocked\(null\)\s*return false/);
    expect(start).toMatch(/serviceWanted = true\s*if \(Build\.VERSION\.SDK_INT >= Build\.VERSION_CODES\.O\) ctx\.startForegroundService\(intent\)/);
    expect(start).toMatch(/\} catch \(e: Exception\) \{[\s\S]*?stopLocked\(null\)\s*return false/);
    // Les bips ne sont posés qu'une fois le service demandé.
    expect(start.indexOf('handler.postAtTime')).toBeGreaterThan(svc);
  });

  it('wake lock partiel borné, fin planifiée après le dernier bip', () => {
    expect(start).toContain('val endAt = last.first + (durationsMs[last.second] ?: 0L) + TAIL_MS');
    expect(start).toMatch(/newWakeLock\(PowerManager\.PARTIAL_WAKE_LOCK, "AthleX:timer-beeps"\)\.apply \{\s*setReferenceCounted\(false\)\s*acquire\(endAt - SystemClock\.uptimeMillis\(\) \+ 5_000L\)/);
    expect(start).toContain('handler.postAtTime({ stopLocked(null) }, token, endAt)');
  });
});

describe('timer-beeps Android — focus audio, arrêt, exceptions (#715)', () => {
  const play = block(player, 'private fun playLocked(', 'private fun abandonFocusLocked(');
  const stop = block(player, 'private fun stopLocked(', '/** Notification texts');

  it('focus bref qui laisse la musique (MAY_DUCK), rendu après chaque bip ; refus (appel) → arrêt définitif', () => {
    expect(play.match(/AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK/g)?.length).toBe(2);
    expect(player).not.toMatch(/AUDIOFOCUS_GAIN[,)]|AUDIOFOCUS_GAIN_TRANSIENT[,)]|AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE/);
    expect(play).toMatch(/if \(!requestFocusLocked\(\)\) \{[\s\S]*?stopLocked\("audio focus refused"\)\s*return/);
    expect(play.indexOf('requestFocusLocked()')).toBeLessThan(play.indexOf('p.play('));
    expect(play).toContain('handler.postAtTime({ abandonFocusLocked() }, token,');
  });

  it('perte du focus (appel, autre app) : arrêt définitif ; atténuation demandée par un tiers : on continue', () => {
    expect(player).toMatch(/if \(change == AudioManager\.AUDIOFOCUS_LOSS \|\| change == AudioManager\.AUDIOFOCUS_LOSS_TRANSIENT\) \{\s*onThread\(Unit\) \{ stopLocked\("audio focus lost \(\$change\)"\) \}/);
    expect(player).not.toContain('AUDIOFOCUS_GAIN ->');
    expect(player).not.toMatch(/LOSS_TRANSIENT_CAN_DUCK/);
  });

  it('arrêt : tout retiré, sons libérés, focus, wake lock et service rendus', () => {
    for (const s of ['handler.removeCallbacksAndMessages(token)', 'p.release()', 'abandonFocusLocked()',
      'wakeLock?.let { if (it.isHeld) it.release() }', 'serviceWanted = false', 'TimerBeepsService.stopRunning()']) {
      expect(stop).toContain(s);
    }
    expect(stop.indexOf('removeCallbacksAndMessages')).toBeLessThan(stop.indexOf('p.release()'));
  });

  it('cancel ne rend la main qu’une fois tout arrêté', () => {
    expect(player).toMatch(/fun cancel\(\) \{\s*onThread\(Unit\) \{ stopLocked\(null\) \}/);
    expect(player).toMatch(/handler\.post \{\s*result = run\(\)\s*done\.countDown\(\)\s*\}\s*done\.await\(\)/);
  });

  it('exceptions : une ligne de journal et l’arrêt, jamais un plantage', () => {
    expect(player).toMatch(/try \{ block\(\) \} catch \(e: Throwable\) \{\s*Log\.e\(TAG, "failed", e\)\s*try \{ stopLocked\(null\) \}/);
    expect(player + service + mod).not.toMatch(/!!|\bthrow\b|println|printStackTrace/);
  });
});

describe('timer-beeps Android — service et notification (#715)', () => {
  it('premier plan de type mediaPlayback, puis arrêt immédiat si la planification a été annulée entre-temps', () => {
    expect(service).toContain('startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)');
    expect(service).not.toMatch(/FOREGROUND_SERVICE_TYPE_(CAMERA|MICROPHONE|DATA_SYNC)/);
    const fg = service.indexOf('running = this');
    const check = service.indexOf('if (!BeepPlayer.serviceWanted) stopNow()');
    expect(fg).toBeGreaterThan(service.indexOf('startForeground(NOTIFICATION_ID'));
    expect(check).toBeGreaterThan(fg);
    expect(service).toMatch(/Log\.e\(TAG, "startForeground failed", e\)\s*BeepPlayer\.cancel\(\)\s*stopSelf\(\)/);
    expect(service).toMatch(/fun stopRunning\(\) \{\s*running\?\.stopNow\(\)/);
    expect(service).toContain('stopForeground(STOP_FOREGROUND_REMOVE)');
  });

  it('canal à faible importance (silencieux), textes venus du JS, aucun texte affiché embarqué', () => {
    expect(service).toContain('NotificationManager.IMPORTANCE_LOW');
    expect(service).toContain('.setContentTitle(title)');
    expect(service).toContain('.setContentText(text)');
    expect(service).toContain('intent?.getStringExtra(EXTRA_CHANNEL_NAME).orEmpty().ifBlank { title }');
    expect(player).toMatch(/KEYS_NOTIFICATION = listOf\(\s*TimerBeepsService\.EXTRA_CHANNEL_NAME, TimerBeepsService\.EXTRA_TITLE, TimerBeepsService\.EXTRA_TEXT,/);
    // Clés documentées pour la PR J : options.notification.{channelName,title,text}.
    expect(service).toMatch(/EXTRA_CHANNEL_NAME = "channelName"\s*const val EXTRA_TITLE = "title"\s*const val EXTRA_TEXT = "text"/);
    expect(player).toContain('val notification = options["notification"] as? Map<*, *>');
    // Seules chaînes du service : tag et lignes de journal, identifiant du canal, clés des extras.
    expect([...new Set(service.match(/"[^"]*"/g))].sort()).toEqual([
      '"DEPRECATION"', '"TimerBeeps"', '"athlex_timer_beeps"', '"channelName"',
      '"startForeground failed"', '"stopForeground failed"', '"text"', '"title"',
    ]);
  });

  it('un appui rouvre l’app où elle était ; aucun bouton d’action', () => {
    expect(service).toContain('packageManager.getLaunchIntentForPackage(packageName)');
    expect(service).toContain('PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT');
    expect(service).toContain('.setContentIntent(content)');
    expect(service).toContain('.setOngoing(true)');
    expect(service).not.toMatch(/addAction|setActions/);
  });

  it('le service caméra n’est pas touché', () => {
    const cam = read(ROOT, 'modules', 'realtime-recorder', 'android', 'src', 'main', 'AndroidManifest.xml');
    expect(cam).toContain('android:foregroundServiceType="camera|microphone"');
    expect(cam).not.toContain('mediaPlayback');
  });
});
