import fs from 'fs';
import path from 'path';

/**
 * #697 — module iOS : journal unique, repère d'orientation comparé à la prop
 * isLandscape, writer d'un arrêt gardé localement. Aucun appareil ni compilation
 * Swift en CI : contrôle du source, même pratique que recorderReleaseIos.test.ts.
 */
const IOS = path.join(__dirname, '..', '..', 'modules', 'realtime-recorder', 'ios');
const src = fs.readFileSync(path.join(IOS, 'RealtimeRecorderModule.swift'), 'utf8');
const overlay = fs.readFileSync(path.join(IOS, 'OverlayRenderer.swift'), 'utf8');
const block = (from: string, to: string) => {
  const i = src.indexOf(from);
  expect(i).toBeGreaterThan(0);
  const j = src.indexOf(to, i + from.length);
  expect(j).toBeGreaterThan(i);
  return src.slice(i, j);
};
const logCalls = (text: string) => [...text.matchAll(/RecorderLog\.log\((\.error|\.info), "([^\n]*)"\)/g)].map(m => ({ level: m[1], msg: m[2] }));

describe('journal unique du module (#697)', () => {
  it('plus aucun print ; un seul NSLog, dans RecorderLog', () => {
    expect(src).not.toMatch(/\bprint\(/);
    expect(overlay).not.toMatch(/\bprint\(/);
    expect((src + overlay).match(/NSLog\(/g)?.length).toBe(1);
    expect(src).toMatch(/enum RecorderLog \{[\s\S]*?static func log\(_ level: Level, _ message: @autoclosure \(\) -> String\) \{\s*guard level == \.error \|\| RecorderEngine\.orientationDebugLog else \{ return \}\s*NSLog\("\[RealtimeRecorder\] %@", message\(\)\)/);
  });

  it('erreurs toujours écrites, informations seulement avec le diagnostic', () => {
    const calls = logCalls(src + overlay);
    const level = (start: string) => calls.filter(c => c.msg.startsWith(start)).map(c => c.level);
    for (const err of ['Session setup failed', 'stopRunning raised', 'Audio session config error', 'stop on release failed', 'release raised',
      'Audio session release error', 'Recording failed', 'Rebuild without mic failed', 'beep ', 'setDynamicAspectRatio raised',
      'Center Stage not disabled', 'OverlayRenderer: DS-Digital.ttf not found']) {
      expect(level(err)).toEqual(expect.arrayContaining(['.error']));
      expect(level(err)).not.toContain('.info');
    }
    for (const info of ['Audio session configured', 'Session started', 'Session released', 'Recording started', 'Stopping recording',
      'Recording saved', 'Writer session started', '[orientation]']) {
      expect(level(info).length).toBeGreaterThan(0);
      expect(level(info)).not.toContain('.error');
    }
    // Le journal d'orientation passe par le même interrupteur.
    expect(src).toMatch(/static func debugLog\([\s\S]*?guard orientationDebugLog else \{ return \}\s*let text = message\(\)\s*RecorderLog\.log\(\.info,/);
  });

  it('aucun chemin complet de fichier : nom du fichier seulement', () => {
    for (const { msg } of logCalls(src + overlay)) {
      expect(msg).not.toMatch(/absoluteString|\.path\b|outputURL\)|\(url\)|\(path\)/);
    }
    expect(src).toContain('RecorderLog.log(.info, "Recording saved: \\(url?.lastPathComponent ?? "?")")');
    expect(src).toContain('RecorderLog.log(.info, "Recording started → \\(url.lastPathComponent)")');
  });
});

describe('isLandscape du moteur = orientation voulue (#697)', () => {
  it('propriété calculée sur targetLandscape, plus jamais écrite', () => {
    expect(src).toContain('var isLandscape: Bool { targetLandscape }');
    expect(src).not.toMatch(/\bisLandscape = /);
    const refresh = block('private func refreshOutputGeometry(appliedAngle: CGFloat) {', '/// iOS < 17 only');
    expect(refresh).toMatch(/guard RecorderEngine\.orientationDebugLog, let device = currentDevice else \{ return \}/);
  });

  it('prop isLandscape : comparée à l’orientation de l’appareil lue sur le main ; reconstruction seulement si elles diffèrent', () => {
    const prop = block('Prop("isLandscape")', '\n    }\n  }\n');
    expect(prop).toMatch(/let device = UIDevice\.current\.orientation\s*let wanted = device\.isValidInterfaceOrientation \? device\.isLandscape : self\.engine\.isLandscape\s*if landscape != wanted \{\s*self\.engine\.setupSession\(\)\s*\}/);
    expect(prop.match(/setupSession\(/g)?.length).toBe(1);
  });
});

describe('writer d’un arrêt gardé localement (#697)', () => {
  const stop = block('func stopRecording(completion:', 'private func dropMicAfterRecording()');

  it('writer, entrées et fichier de cet arrêt capturés avant la file du writer', () => {
    const captured = stop.indexOf('let writer = assetWriter');
    expect(captured).toBeGreaterThan(0);
    for (const l of ['let videoInput = videoWriterInput', 'let audioInput = audioWriterInput', 'let url = outputURL']) {
      expect(stop.indexOf(l)).toBeGreaterThan(captured);
      expect(stop.indexOf(l)).toBeLessThan(stop.indexOf('writerQueue.async'));
    }
    expect(stop).toContain('writer.finishWriting {');
    expect(stop).toContain('if writer.status == .completed, let path = url?.absoluteString {');
    expect(stop).not.toMatch(/self\.(assetWriter|videoWriterInput|audioWriterInput|outputURL)\?\./);
  });

  it('champs remis à nil seulement s’ils appartiennent encore à cet enregistrement ; micro rendu après', () => {
    expect(stop).toMatch(/if self\.assetWriter === writer \{\s*self\.assetWriter = nil\s*self\.videoWriterInput = nil\s*self\.audioWriterInput = nil\s*self\.pixelBufferAdaptor = nil\s*\}/);
    const guardEnd = stop.indexOf('self.pixelBufferAdaptor = nil');
    expect(stop.indexOf('self.dropMicAfterRecording()')).toBeGreaterThan(guardEnd);
    // Un enregistrement relancé garde son micro : dropMicAfterRecording ne fait rien tant que isRecording.
    expect(src).toMatch(/private func dropMicAfterRecording\(\) \{\s*captureQueue\.async \{ \[weak self\] in\s*guard let self = self, !self\.isRecording,/);
  });
});

/**
 * #697 (revue) — stopRecording ne finalise jamais un writer qui n'écrit pas. Le
 * writer démarre à la première image vidéo (#691) : un arrêt avant elle le trouve
 * en .unknown. La documentation Apple ne nomme aucune exception pour
 * markAsFinished / finishWriting, mais ne pose aucune précondition non plus : les
 * appels restent dans RTRCatchException.
 */
describe('stopRecording selon le statut du writer (#697)', () => {
  const stop = block('func stopRecording(completion:', 'private func dropMicAfterRecording()');
  const sw = stop.slice(stop.indexOf('switch writer.status {'), stop.indexOf('if let raised = RTRCatchException({'));

  it('le statut est lu avant toute finalisation', () => {
    const swi = stop.indexOf('switch writer.status {');
    expect(swi).toBeGreaterThan(0);
    expect(stop.indexOf('markAsFinished()')).toBeGreaterThan(swi);
    expect(stop.indexOf('writer.finishWriting {')).toBeGreaterThan(swi);
  });

  it('.writing : finalisation inchangée (markAsFinished, finishWriting, succès ou échec selon le statut final)', () => {
    expect(sw).toMatch(/case \.writing:\s*break/);
    expect(stop).toMatch(/RTRCatchException\(\{\s*videoInput\?\.markAsFinished\(\)\s*audioInput\?\.markAsFinished\(\)\s*writer\.finishWriting \{/);
  });

  it('.unknown : rien n’est finalisé, échec explicite « No frames recorded », journalisé en erreur', () => {
    expect(sw).toMatch(/case \.unknown:\s*fail\("No frames recorded"\)\s*return/);
    expect(stop).toMatch(/let fail: \(String\) -> Void = \{ message in\s*RecorderLog\.log\(\.error, "Recording failed: \\\(message\)"\)\s*finish\(\.failure\(/);
  });

  it('.failed / .cancelled : pas de finishWriting, échec avec l’erreur du writer', () => {
    expect(sw).toMatch(/default: \/\/ \.failed, \.cancelled[^\n]*\n\s*fail\(writer\.error\?\.localizedDescription \?\? "Writer not writing[^\n]*\)\s*return/);
    expect(sw).not.toContain('finishWriting');
    expect(sw).not.toContain('markAsFinished');
  });

  it('exception de la finalisation : échec renvoyé au JS et ligne de journal, jamais un plantage', () => {
    expect(stop).toMatch(/\}\) \{\s*fail\("finishWriting raised \\\(raised\.name\.rawValue\): /);
  });

  it('une seule réponse et le même nettoyage dans tous les cas', () => {
    expect(stop.match(/completion\(/g)?.length).toBe(4); // relâche, « Not recording », « No writer », finish
    expect(stop).toMatch(/let finish: \(Result<String, Error>\) -> Void = \{ result in\s*completion\(result\)/);
    // Échecs directs seulement sans writer à nettoyer (« Not recording », « No writer ») ; les autres passent par fail → finish.
    expect(stop.match(/completion\(\.failure\(/g)?.length).toBe(2);
  });
});

