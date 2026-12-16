import fs from 'fs';
import path from 'path';

/**
 * #691 PR C — iPhone 17 et suivants, caméra avant, téléphone en portrait : fichier
 * 1920×1080 (image droite, cadre paysage), incrustations en paysage. Le capteur
 * avant (Center Stage) est carré : l'angle de capture ne fait plus de quart de
 * tour en portrait, et la géométrie du writer, déduite du format actif tourné par
 * cet angle, concluait à « paysage ».
 *
 * Règle : téléphone en portrait → 1080×1920, en paysage → 1920×1080, avant et
 * arrière, tous les iPhone. Aucun appareil ni compilation Swift en CI : ce
 * contrôle lit le source (même pratique que recorderRotationCoordinator.test.ts),
 * le comportement se vérifie sur TestFlight (protocole dans la PR).
 */
const ROOT = path.join(__dirname, '..', '..', 'modules', 'realtime-recorder');
const src = fs.readFileSync(path.join(ROOT, 'ios', 'RealtimeRecorderModule.swift'), 'utf8');
const ts = fs.readFileSync(path.join(ROOT, 'src', 'RealtimeRecorderModule.ts'), 'utf8');
const block = (from: string, to: string) => {
  const i = src.indexOf(from);
  expect(i).toBeGreaterThan(0);
  const j = src.indexOf(to, i + from.length);
  expect(j).toBeGreaterThan(i);
  return src.slice(i, j);
};

describe('RealtimeRecorderModule.swift — orientation du fichier (#691 PR C)', () => {
  it('orientation voulue = orientation du téléphone, figée à « Démarrer »', () => {
    expect(src).toContain('private var targetLandscape: Bool { currentDeviceOrientation.isLandscape }');
    const start = block('func startRecording(url: URL) throws {', 'private func configureWriterInputs(');
    expect(start).toContain('recordingLandscape = targetLandscape');
    // Plus de géométrie du writer tirée du format tourné par l'angle (isLandscape).
    expect(start).not.toMatch(/isLandscape \? 1920/);
  });

  it('encodeur créé sur la première image vidéo reçue, à 1080p dans l’orientation voulue', () => {
    const cfg = block('private func configureWriterInputs(', 'static func centeredCrop(');
    expect(cfg).toContain('let vidW = recordingLandscape ? 1920 : 1080');
    expect(cfg).toContain('let vidH = recordingLandscape ? 1080 : 1920');
    expect(cfg).toMatch(/CVPixelBufferGetWidth\(firstBuffer\)[\s\S]*CVPixelBufferGetHeight\(firstBuffer\)/);
    const delegate = block('func captureOutput(', '// MARK: Recording stats');
    const guardVideo = delegate.indexOf('guard output == videoOutput, writer.status == .unknown');
    const configure = delegate.indexOf('configureWriterInputs(writer, firstBuffer: first)');
    const startWriting = delegate.indexOf('writer.startWriting()');
    expect(guardVideo).toBeGreaterThan(0);
    expect(configure).toBeGreaterThan(guardVideo);
    expect(startWriting).toBeGreaterThan(configure);
  });

  it('repli : recadrage centré image par image, avant les incrustations, jamais étiré', () => {
    const delegate = block('func captureOutput(', '// MARK: Recording stats');
    expect(delegate).toContain('let sameGeometry = CVPixelBufferGetWidth(cameraBuffer) == encoderWidth && CVPixelBufferGetHeight(cameraBuffer) == encoderHeight');
    expect(delegate).toContain('guard let imageBuffer = sameGeometry ? cameraBuffer : reframe(cameraBuffer) else { return }');
    expect(delegate.indexOf('reframe(cameraBuffer)')).toBeLessThan(delegate.indexOf('renderer.render(onto: imageBuffer'));
    const crop = block('static func centeredCrop(', 'private func reframe(');
    expect(crop).toContain('let ratio = target.width / target.height');
    expect(crop).toMatch(/let w = \(source\.height \* ratio\)\.rounded\(\.down\)[\s\S]*x: \(\(source\.width - w\) \/ 2\)/);
    expect(crop).toMatch(/let h = \(source\.width \/ ratio\)\.rounded\(\.down\)[\s\S]*y: \(\(source\.height - h\) \/ 2\)/);
    const reframe = block('private func reframe(', 'func stopRecording(');
    expect(reframe).toContain('CGAffineTransform(scaleX: scale, y: scale)');
    expect(reframe.match(/scaleX:/g)?.length).toBe(1);
    expect(reframe).toContain('RecorderEngine.centeredCrop(source: source, target: target)');
  });

  it('iOS 26+, caméra avant seulement : format à ratios dynamiques 9:16 et 16:9, choisi par la règle, fps respectés', () => {
    const find = block('private func dynamicAspectFrontCamera()', 'static func dynamicFormatIndex(');
    expect(src).toMatch(/@available\(iOS 26\.0, \*\)\s*private func dynamicAspectFrontCamera\(\)/);
    expect(find).toContain('deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera], mediaType: .video, position: .front');
    expect(find).toContain('ratios.contains(.ratio9x16) && ratios.contains(.ratio16x9)');
    expect(find).toMatch(/videoSupportedFrameRateRanges\.contains\(where: \{ \$0\.minFrameRate <= wanted && wanted <= \$0\.maxFrameRate \}\)/);
    expect(find).toContain('guard let index = RecorderEngine.dynamicFormatIndex(shortSides: candidates.map { RecorderEngine.shortSide($0) }) else { continue }');
    expect(find).toContain('return (device, candidates[index])');
    expect(src).toMatch(/private static func shortSide\(_ format: AVCaptureDevice\.Format\) -> Int \{\s*let d = CMVideoFormatDescriptionGetDimensions\(format\.formatDescription\)\s*return Int\(min\(d\.width, d\.height\)\)/);
    // Journal : formats candidats (dimensions) et format retenu.
    expect(find).toMatch(/debugLog\("dynamic formats type=[\s\S]*candidates=\[[\s\S]*chosen=/);
    expect(src).not.toContain('distanceTo1080p');
    const build = block('private func buildAndStartSession(withMic: Bool)', '// MARK: Release');
    expect(build).toMatch(/if #available\(iOS 26\.0, \*\), currentFacing == \.front \{\s*dynamicChoice = dynamicAspectFrontCamera\(\)/);
    expect(build).toContain('let camera = dynamicChoice?.device ?? defaultCamera');
    expect(build).toContain('session.sessionPreset = dynamicFormat != nil ? .inputPriority : .hd1920x1080');
    expect(build).toMatch(/if let format = dynamicFormat, \(try\? camera\.lockForConfiguration\(\)\) != nil \{\s*camera\.activeFormat = format/);
    expect(build).toContain('if self.fps != 30 || dynamicFormat != nil,');
  });

  it('ratio dynamique selon l’orientation, hors enregistrement, sous verrou et exception rattrapée', () => {
    const apply = block('private func applyDynamicAspectRatio(', '/// Journal: device type');
    expect(src).toMatch(/@available\(iOS 26\.0, \*\)\s*private func applyDynamicAspectRatio\(/);
    expect(apply).toContain('guard !isRecording, dynamicAspectFormat != nil, let device = currentDevice else { return }');
    expect(apply).toContain('let ratio: AVCaptureDevice.AspectRatio = targetLandscape ? .ratio16x9 : .ratio9x16');
    expect(apply).toMatch(/RTRCatchException\(\{\s*guard \(try\? device\.lockForConfiguration\(\)\) != nil else \{ return \}\s*device\.setDynamicAspectRatio\(ratio, completionHandler: nil\)\s*device\.unlockForConfiguration\(\)/);
    // À la construction de la session et à chaque rotation avant l'enregistrement.
    expect(src).toMatch(/if #available\(iOS 26\.0, \*\) \{ applyDynamicAspectRatio\(logReason: "session start"\) \}/);
    expect(src).toMatch(/if #available\(iOS 26\.0, \*\) \{ self\.applyDynamicAspectRatio\(logReason: "rotation"\) \}/);
  });

  it('caméra arrière et modèles antérieurs : appareil, préréglage et miroir inchangés', () => {
    expect(src).toMatch(/private func findCamera\(position: AVCaptureDevice\.Position\) -> AVCaptureDevice\? \{\s*if let device = AVCaptureDevice\.default\(\.builtInWideAngleCamera, for: \.video, position: position\)/);
    expect(src.match(/isVideoMirrored = true/g)?.length).toBe(1);
  });

  it('journal activable, éteint par défaut, avec type, format, ratios, angles, première image et encodeur', () => {
    expect(src).toContain('static var orientationDebugLog = false');
    // #697 : le journal d'orientation passe par le journal unique du module (RecorderLog, niveau info).
    expect(src).toMatch(/static func debugLog\([\s\S]*?guard orientationDebugLog else \{ return \}\s*let text = message\(\)\s*RecorderLog\.log\(\.info, "\[orientation\] /);
    expect(src).toContain('RecorderEngine.orientationDebugLog = options["orientationDebug"] as? Bool ?? false');
    expect(ts).toMatch(/orientationDebug\?: boolean;/);
    for (const field of ['type=\\(camera.deviceType.rawValue)', 'format=\\(dims.width)x\\(dims.height)', 'supported=[',
      'dynamicAspectRatio=\\(ratio.rawValue)', 'captureAngle=\\(captureAngle) appliedAngle=\\(appliedAngle)',
      'first buffer=\\(bufW)x\\(bufH) encoder=\\(vidW)x\\(vidH)']) {
      expect(src).toContain(field);
    }
  });
});

/**
 * Règle de choix du format dynamique, exécutée : la fonction Swift est écrite dans
 * un sous-ensemble commun (parenthèses, while, abs / .count / nil) que ce test
 * convertit en JS. Les formats à ratios dynamiques sont carrés (1280 à 4032) :
 * le plus petit dont le petit côté est >= 1920 (son 9:16 fait au moins
 * 1080×1920, sans agrandissement), sinon le plus grand.
 */
export function swiftDynamicFormatIndex(swift: string): (shortSides: number[]) => number | null {
  const head = 'static func dynamicFormatIndex(shortSides: [Int]) -> Int? {';
  const i = swift.indexOf(head);
  if (i < 0) throw new Error('dynamicFormatIndex absente');
  const end = swift.indexOf('\n  }\n', i);
  const body = swift.slice(i + head.length, end);
  const js = body
    .replace(/\.count\b/g, '.length')
    .replace(/\bnil\b/g, 'null')
    .replace(/(?<![.\w])abs\(/g, 'Math.abs(');
  // eslint-disable-next-line no-new-func
  return new Function('shortSides', js) as (shortSides: number[]) => number | null;
}

describe('choix du format dynamique (dynamicFormatIndex)', () => {
  const pick = swiftDynamicFormatIndex(src);
  const chosen = (sides: number[]) => { const k = pick(sides); return k === null ? null : sides[k]; };

  it('1280, 1440, 1920, 2160, 4032 → 1920, quel que soit l’ordre', () => {
    expect(chosen([1280, 1440, 1920, 2160, 4032])).toBe(1920);
    expect(chosen([4032, 2160, 1920, 1440, 1280])).toBe(1920);
    expect(chosen([2160, 1280, 4032, 1440, 1920])).toBe(1920);
  });
  it('sans 1920 : le plus petit au-dessus (2160), jamais un plus petit agrandi', () => {
    expect(chosen([1280, 1440, 2160, 4032])).toBe(2160);
    expect(chosen([4032, 1280, 2160])).toBe(2160);
  });
  it('aucun >= 1920 : le plus grand disponible', () => {
    expect(chosen([1280, 1440])).toBe(1440);
    expect(chosen([1440, 1280, 1080])).toBe(1440);
  });
  it('un seul candidat : celui-là ; aucun : nil ; égalité : le premier', () => {
    expect(pick([1280])).toBe(0);
    expect(pick([4032])).toBe(0);
    expect(pick([])).toBeNull();
    expect(pick([1920, 1920])).toBe(0);
  });
});

describe('Center Stage coupé pour un cadre fixe (#691 PR C)', () => {
  const cs = block('private func disableCenterStage(_ camera: AVCaptureDevice) {', '// MARK: Helpers');
  const build = block('private func buildAndStartSession(withMic: Bool)', '// MARK: Release');
  const release = block('func releaseSession(view: RealtimeRecorderHostView) {', '// MARK: Recording');

  it('mode .app d’abord, puis isCenterStageEnabled = false, dans RTRCatchException', () => {
    expect(cs).toMatch(/RTRCatchException\(\{\s*AVCaptureDevice\.centerStageControlMode = \.app\s*AVCaptureDevice\.isCenterStageEnabled = false\s*\}\)/);
    // Une seule écriture de chaque réglage dans tout le module : celle du bloc protégé.
    expect(src.match(/AVCaptureDevice\.centerStageControlMode =/g)?.length).toBe(1);
    expect(src.match(/AVCaptureDevice\.isCenterStageEnabled =/g)?.length).toBe(1);
  });
  it('une exception devient une ligne de journal, jamais un échec de session', () => {
    // #697 : erreur → journal unique, niveau error (toujours écrit).
    expect(cs).toMatch(/\) \{\s*RecorderLog\.log\(\.error, "Center Stage not disabled: /);
    expect(cs).not.toMatch(/return sessionError|throw /);
  });
  it('appelé à chaque construction de session, une fois l’appareil configuré', () => {
    const configured = build.indexOf('if let configError = configError { return configError }');
    const call = build.indexOf('disableCenterStage(camera)');
    expect(configured).toBeGreaterThan(0);
    expect(call).toBeGreaterThan(configured);
    expect(build.indexOf('session.startRunning()')).toBeGreaterThan(call);
  });
  it('journal : état avant et après (mode, activé, actif)', () => {
    expect(cs).toContain('let before = "mode=\\(AVCaptureDevice.centerStageControlMode.rawValue) enabled=\\(AVCaptureDevice.isCenterStageEnabled) active=\\(camera.isCenterStageActive)"');
    expect(cs).toMatch(/debugLog\("centerStage before \\\(before\) after mode=/);
  });
  it('non modifié à la relâche de session', () => {
    expect(release).not.toMatch(/centerstage/i);
  });
});
