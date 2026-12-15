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

  it('iOS 26+, caméra avant seulement : format à ratios dynamiques 9:16 et 16:9, au plus près de 1080p, fps respectés', () => {
    const find = block('private func dynamicAspectFrontCamera()', 'private static func distanceTo1080p(');
    expect(src).toMatch(/@available\(iOS 26\.0, \*\)\s*private func dynamicAspectFrontCamera\(\)/);
    expect(find).toContain('deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera], mediaType: .video, position: .front');
    expect(find).toContain('ratios.contains(.ratio9x16) && ratios.contains(.ratio16x9)');
    expect(find).toMatch(/videoSupportedFrameRateRanges\.contains\(where: \{ \$0\.minFrameRate <= wanted && wanted <= \$0\.maxFrameRate \}\)/);
    expect(find).toContain('candidates.min(by: { RecorderEngine.distanceTo1080p($0) < RecorderEngine.distanceTo1080p($1) })');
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
    expect(src).toMatch(/static func debugLog\([\s\S]*?guard orientationDebugLog else \{ return \}\s*NSLog\("\[RealtimeRecorder\]\[orientation\] %@"/);
    expect(src).toContain('RecorderEngine.orientationDebugLog = options["orientationDebug"] as? Bool ?? false');
    expect(ts).toMatch(/orientationDebug\?: boolean;/);
    for (const field of ['type=\\(camera.deviceType.rawValue)', 'format=\\(dims.width)x\\(dims.height)', 'supported=[',
      'dynamicAspectRatio=\\(ratio.rawValue)', 'captureAngle=\\(captureAngle) appliedAngle=\\(appliedAngle)',
      'first buffer=\\(bufW)x\\(bufH) encoder=\\(vidW)x\\(vidH)']) {
      expect(src).toContain(field);
    }
  });
});
