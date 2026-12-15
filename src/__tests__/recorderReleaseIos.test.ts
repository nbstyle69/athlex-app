import fs from 'fs';
import path from 'path';

/**
 * #691 PR B — caméra et micro iOS jamais relâchés. Le moteur est un singleton :
 * sans relâche, la session de capture (caméra + micro) et la route audio
 * `.playAndRecord` restaient actives après une séance vidéo (pastilles verte /
 * orange allumées, y compris pendant un chrono sans vidéo). Aucun appareil en
 * CI : ce contrôle lit le fichier Swift (même pratique que
 * recorderRotationCoordinator.test.ts) ; le comportement se vérifie sur
 * TestFlight (protocole dans la PR).
 */
const SWIFT = path.join(__dirname, '..', '..', 'modules', 'realtime-recorder', 'ios', 'RealtimeRecorderModule.swift');
const src = fs.readFileSync(SWIFT, 'utf8');
const between = (a: string, b: string) => {
  const i = src.indexOf(a);
  expect(i).toBeGreaterThan(0);
  return src.slice(i, src.indexOf(b, i));
};

describe('RealtimeRecorderModule.swift — relâche de la caméra et du micro (#691)', () => {
  const release = between('func releaseSession(', '// MARK: Recording');
  const view = between('public override func didMoveToWindow()', 'func attachPreview(');
  const setup = between('func setupSession(', '// MARK: Release');

  it('la vue qui quitte la fenêtre relâche la session, seulement si elle est la vue courante', () => {
    expect(view).toMatch(/if window != nil \{[\s\S]*?setupSession\(\)[\s\S]*?\} else if engine\.hostView === self \{[\s\S]*?releaseSession\(view: self\)/);
  });

  it('relâche sur captureQueue : enregistrement terminé d’abord, stopRunning rattrapé, entrées et sorties retirées', () => {
    expect(release).toMatch(/^func releaseSession\(view: RealtimeRecorderHostView\) \{\s*captureQueue\.async/);
    const stop = release.indexOf('self.stopRecording');
    const running = release.indexOf('session.stopRunning()');
    expect(stop).toBeGreaterThan(0);
    expect(running).toBeGreaterThan(stop);
    // #695 : l'arrêt fait par la relâche est marqué (stoppedByRelease) pour que l'arrêt JS qui suit ne soit pas une erreur.
    expect(release).toMatch(/if self\.isRecording \{\s*self\.stoppedByRelease = true\s*self\.stopRecording/);
    expect(release).toMatch(/RTRCatchException\(\{[\s\S]*?session\.stopRunning\(\)[\s\S]*?removeInput[\s\S]*?removeOutput[\s\S]*?\}\)/);
  });

  it('remet captureSession, sorties et caméra à nil, coupe l’observation de rotation, détache l’aperçu', () => {
    for (const nil of ['self.captureSession = nil', 'self.videoOutput = nil', 'self.audioOutput = nil', 'self.currentDevice = nil',
      'self.rotationObservation?.invalidate()', 'self.rotationCoordinator = nil', 'view.detachPreview()']) {
      expect(release).toContain(nil);
    }
    expect(src).toMatch(/func detachPreview\(\) \{\s*currentPreview\?\.removeFromSuperlayer\(\)\s*currentPreview = nil/);
  });

  it('rend la route audio en lecture mélangée, sans la désactiver (bips et musique continuent)', () => {
    expect(release).toContain('setCategory(.playback, mode: .default, options: [.mixWithOthers])');
    expect(release).not.toMatch(/setActive\(false/);
  });

  it('l’aperçu n’ouvre jamais le micro : seule la session de startRecording le peut, et seulement si mic = true', () => {
    expect(setup).toMatch(/func setupSession\(forRecording: Bool = false,/);
    expect(setup).toContain('buildAndStartSession(withMic: self.micEnabled && (forRecording || self.isRecording))');
    const build = between('private func buildAndStartSession(withMic: Bool)', '// MARK: Release');
    expect(build).not.toContain('micEnabled');
    expect(build).toMatch(/if withMic \{\s*try audioSession\.setCategory\(\.playAndRecord/);
    expect(build).toMatch(/if withMic,\s*let mic = AVCaptureDevice\.default\(for: \.audio\)/);
    expect(build).toMatch(/if withMic \{\s*let out = AVCaptureAudioDataOutput\(\)/);
    // Une seule session demandée pour l'enregistrement ; aperçu, bascule et props sans micro.
    expect(src.match(/setupSession\(forRecording: true\)/g)?.length).toBe(1);
    expect(view).toMatch(/engine\.setupSession\(\)/);
  });

  it('Android intact : relâche déjà à onDetachedFromWindow', () => {
    const kt = fs.readFileSync(path.join(__dirname, '..', '..', 'modules', 'realtime-recorder', 'android', 'src', 'main', 'java',
      'expo', 'modules', 'realtimerecorder', 'RealtimeRecorderHostView.kt'), 'utf8');
    expect(kt).toMatch(/override fun onDetachedFromWindow\(\)[\s\S]*?engine\.releaseSession\(\)/);
  });
});
