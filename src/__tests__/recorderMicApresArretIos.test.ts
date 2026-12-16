import fs from 'fs';
import path from 'path';

/**
 * #695 — micro iOS après « Arrêter la vidéo » et double arrêt à la fermeture.
 * Aucun appareil ni compilation Swift en CI : ce contrôle lit le source (même
 * pratique que recorderReleaseIos.test.ts) ; le comportement se vérifie sur
 * TestFlight (protocole dans la PR).
 */
const src = fs.readFileSync(path.join(__dirname, '..', '..', 'modules', 'realtime-recorder', 'ios', 'RealtimeRecorderModule.swift'), 'utf8');
const block = (from: string, to: string) => {
  const i = src.indexOf(from);
  expect(i).toBeGreaterThan(0);
  const j = src.indexOf(to, i + from.length);
  expect(j).toBeGreaterThan(i);
  return src.slice(i, j);
};

describe('RealtimeRecorderModule.swift — micro rendu après l’enregistrement (#695)', () => {
  const stop = block('func stopRecording(completion:', '// MARK: Delegate');
  const drop = block('private func dropMicAfterRecording() {', '// MARK: Delegate');

  it('reconstruit sans micro seulement une fois le fichier finalisé', () => {
    // #697 : finalisation sur le writer de cet arrêt, gardé localement.
    const finish = stop.indexOf('writer.finishWriting {');
    const nils = stop.indexOf('self.pixelBufferAdaptor = nil', finish);
    const call = stop.indexOf('self.dropMicAfterRecording()');
    expect(finish).toBeGreaterThan(0);
    expect(call).toBeGreaterThan(nils);
    expect(nils).toBeGreaterThan(finish);
    expect(src.match(/dropMicAfterRecording\(\)/g)?.length).toBe(2); // déclaration + un seul appel
  });

  it('un seul bloc sur captureQueue : pas de relâche en file défaite, pas d’enregistrement en cours, micro présent', () => {
    expect(drop).toMatch(/^private func dropMicAfterRecording\(\) \{\s*captureQueue\.async \{ \[weak self\] in/);
    expect(drop).toMatch(/guard let self = self, !self\.isRecording, let session = self\.captureSession,\s*session\.inputs\.contains\(where: \{ \(\$0 as\? AVCaptureDeviceInput\)\?\.device\.hasMediaType\(\.audio\) == true \}\) else \{ return \}/);
    // Reconstruction directe, dans le même bloc (pas de saut par setupSession()).
    expect(drop).toContain('self.buildAndStartSession(withMic: false)');
    expect(drop).not.toContain('setupSession(');
  });
});

describe('RealtimeRecorderModule.swift — un seul arrêt à la fermeture (#695)', () => {
  const release = block('func releaseSession(view: RealtimeRecorderHostView) {', '// MARK: Recording');
  const stop = block('func stopRecording(completion:', '// MARK: Delegate');
  const start = block('func startRecording(url: URL) throws {', 'private func configureWriterInputs(');

  it('la relâche marque l’arrêt qu’elle fait', () => {
    expect(release).toMatch(/if self\.isRecording \{\s*self\.stoppedByRelease = true\s*self\.stopRecording \{/);
  });
  it('arrêt JS après la relâche : succès sans second arrêt ; sinon « Not recording » reste un échec', () => {
    expect(stop).toMatch(/guard isRecording else \{[\s\S]*?if stoppedByRelease, let path = outputURL\?\.absoluteString \{\s*completion\(\.success\(path\)\)\s*return\s*\}\s*completion\(\.failure\(NSError\(domain: "RealtimeRecorder", code: 1, userInfo: \[NSLocalizedDescriptionKey: "Not recording"\]\)\)\)/);
  });
  it('remis à zéro à chaque nouvel enregistrement', () => {
    expect(start).toContain('self.stoppedByRelease = false');
    expect(src.match(/stoppedByRelease = true/g)?.length).toBe(1);
  });
});
