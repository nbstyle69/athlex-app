import fs from 'fs';
import path from 'path';

/**
 * #699 — Android : enregistrement terminé proprement à la relâche de la caméra,
 * un seul arrêt effectif, jamais de succès pour un fichier sans image. Même
 * garantie que iOS (#694, #698, #700). Contrôle du source Kotlin (pas d'appareil
 * en CI), même pratique que recorderReleaseIos.test.ts.
 */
const DIR = path.join(__dirname, '..', '..', 'modules', 'realtime-recorder', 'android', 'src', 'main', 'java', 'expo', 'modules', 'realtimerecorder');
const src = fs.readFileSync(path.join(DIR, 'VideoRecorderEngine.kt'), 'utf8');
const host = fs.readFileSync(path.join(DIR, 'RealtimeRecorderHostView.kt'), 'utf8');
const block = (from: string, to: string) => {
  const i = src.indexOf(from);
  expect(i).toBeGreaterThan(0);
  const j = src.indexOf(to, i + from.length);
  expect(j).toBeGreaterThan(i);
  return src.slice(i, j);
};
const release = block('  fun releaseSession() {', 'private fun endStop(');
const stop = block('  fun stopRecording(callback: (Result<String>) -> Unit) {', 'private fun finishRecording()');
const finish = block('private fun finishRecording(): Result<String> {', '//  QUALITY (R6c)');

describe('relâche pendant un enregistrement (#699)', () => {
  it('la vue qui quitte la fenêtre appelle toujours releaseSession', () => {
    expect(host).toMatch(/override fun onDetachedFromWindow\(\)[\s\S]*?engine\.releaseSession\(\)/);
  });

  it('enregistrement en cours : basculé sous stopLock, marqué « arrêté par la relâche », écran rendu', () => {
    expect(release).toMatch(/synchronized\(stopLock\) \{\s*stoppingNow = isRecording\.getAndSet\(false\)\s*pendingStop = if \(stoppingNow\) CountDownLatch\(1\)\.also \{ stopInFlight = it \} else stopInFlight\s*if \(stoppingNow\) stoppedByRelease = true/);
    expect(release).toContain('if (stoppingNow) setKeepScreenOn(false)');
  });

  it('arrêt terminé AVANT la libération de la caméra et du GL, sur un autre fil que le principal', () => {
    const thread = release.indexOf('Thread({');
    const fin = release.indexOf('finishRecording()', thread);
    const rel = release.indexOf('releaseSessionInternal()', fin);
    expect(thread).toBeGreaterThan(0);
    expect(fin).toBeGreaterThan(thread);
    expect(rel).toBeGreaterThan(fin);
    // Structure exacte du fil de relâche : arrêt (si enregistrement) puis libération, une seule fois.
    expect(release).toMatch(/Thread\(\{\s*synchronized\(setupLock\) \{\s*if \(stoppingNow\) \{\s*try \{\s*finishRecording\(\)\.onFailure \{ Log\.e\(TAG, "Stop on release failed", it\) \}\s*\} finally \{\s*endStop\(pendingStop\)\s*\}\s*\} else \{\s*pendingStop\?\.await\(STOP_WAIT_S, TimeUnit\.SECONDS\)\s*\}\s*releaseSessionInternal\(\)\s*\}\s*\}, "RecorderRelease"\)\.start\(\)/);
    expect(release.match(/releaseSessionInternal\(\)/g)?.length).toBe(2); // immédiate, ou après l'arrêt
    expect(release).toContain('}, "RecorderRelease").start()');
  });

  it('arrêt JS déjà en cours : la relâche l’attend avant de libérer', () => {
    expect(release).toMatch(/\} else \{\s*pendingStop\?\.await\(STOP_WAIT_S, TimeUnit\.SECONDS\)\s*\}\s*releaseSessionInternal\(\)/);
    expect(stop).toMatch(/done = CountDownLatch\(1\)\s*stopInFlight = done/);
    expect(stop).toMatch(/val result = try \{ finishRecording\(\) \} finally \{ endStop\(done\) \}/);
  });

  it('rien à arrêter ni à attendre : relâche immédiate comme avant', () => {
    expect(release).toMatch(/if \(!stoppingNow && pendingStop == null\) \{\s*synchronized\(setupLock\) \{ releaseSessionInternal\(\) \}\s*return\s*\}/);
  });

  it('ordre de la finalisation : audio, EOS sur le fil GL, vidange finale, encodeur, muxer, service', () => {
    const order = ['audioEncoder?.stop()', 'glHandler?.post {', 'videoEncoder?.signalEndOfInputStream()', 'drainVideoEncoder(true)',
      'val frames = writtenFrames', 'videoEncoder?.stop()', 'muxer?.stop()', 'stopForegroundService()'];
    let at = -1;
    for (const step of order) {
      const i = finish.indexOf(step, at + 1);
      expect(i).toBeGreaterThan(at);
      at = i;
    }
  });
});

describe('un seul arrêt effectif (#699, règle de #698)', () => {
  it('arrêt JS après la relâche : succès avec le même fichier ; sinon « Not recording »', () => {
    expect(stop).toMatch(/if \(!isRecording\.getAndSet\(false\)\) \{[\s\S]*?if \(stoppedByRelease && path != null\) \{\s*callback\(Result\.success\("file:\/\/\$path"\)\)\s*\} else \{\s*callback\(Result\.failure\(Exception\("Not recording"\)\)\)/);
  });
  it('repère remis à zéro au démarrage suivant, posé seulement par la relâche', () => {
    expect(block('  fun startRecording(path: String): Boolean {', 'private val drainLock')).toContain('stoppedByRelease = false');
    expect(src.match(/stoppedByRelease = true/g)?.length).toBe(1);
  });
});

describe('jamais de succès sans image (#699, leçon de #700)', () => {
  it('aucune image dans le fichier : échec « No frames recorded », fichier supprimé, même nettoyage', () => {
    expect(finish).toMatch(/if \(frames == 0\) \{\s*try \{ File\(path\)\.delete\(\) \} catch \(_: Exception\) \{\}\s*Log\.e\(TAG, "Recording stopped without frames: \$\{File\(path\)\.name\}"\)\s*Result\.failure\(Exception\("No frames recorded"\)\)/);
    // Le nettoyage (encodeurs, fil de vidange, service) précède la décision.
    expect(finish.indexOf('stopForegroundService()')).toBeLessThan(finish.indexOf('if (frames == 0)'));
  });
  it('le JS reçoit toujours une réponse : succès, échec sans image, ou exception', () => {
    expect(stop).toContain('callback(result)');
    expect(finish).toMatch(/\} catch \(e: Exception\) \{\s*Log\.e\(TAG, "Stop recording error", e\)\s*stopForegroundService\(\)\s*Result\.failure\(e\)/);
  });
});
