import fs from 'fs';
import path from 'path';

/**
 * #715 PR H — bips du chrono sans vidéo en arrière-plan, côté iOS (module
 * local modules/timer-beeps). Aucun appareil ni compilation Swift en CI : ce
 * contrôle lit le source (même pratique que recorderReleaseIos.test.ts) ; le
 * comportement se vérifie sur appareil (protocole dans la PR J).
 */
const ROOT = path.join(__dirname, '..', '..');
const MOD = path.join(ROOT, 'modules', 'timer-beeps');
const read = (...p: string[]) => fs.readFileSync(path.join(...p), 'utf8');
const src = read(MOD, 'ios', 'TimerBeepsModule.swift');
const block = (from: string, to: string) => {
  const i = src.indexOf(from);
  expect(i).toBeGreaterThan(0);
  const j = src.indexOf(to, i + from.length);
  expect(j).toBeGreaterThan(i);
  return src.slice(i, j);
};

describe('timer-beeps iOS — configuration (#715)', () => {
  it('app.json déclare le mode d’arrière-plan audio, et lui seul', () => {
    const app = JSON.parse(read(ROOT, 'app.json'));
    expect(app.expo.ios.infoPlist.UIBackgroundModes).toEqual(['audio']);
  });

  it('module local autolié depuis modules/ : TimerBeepsModule côté iOS (Android ajouté par la PR I)', () => {
    const cfg = JSON.parse(read(MOD, 'expo-module.config.json'));
    expect(cfg.platforms).toContain('ios');
    expect(cfg.ios).toEqual({ modules: ['TimerBeepsModule'] });
    expect(read(MOD, 'ios', 'TimerBeeps.podspec')).toContain("s.source_files = '**/*.{h,m,swift}'");
  });

  it('API minimale : schedule et cancel, annulation à la destruction du module', () => {
    const def = block('public func definition() -> ModuleDefinition {', '\n}\n');
    expect(def).toContain('Name("TimerBeeps")');
    expect(def).toMatch(/Function\("schedule"\) \{ \(beeps: \[Any\], options: \[String: Any\]\) -> Bool in\s*BeepScheduler\.shared\.schedule\(beeps, options: options\)/);
    expect(def).toMatch(/Function\("cancel"\) \{\s*BeepScheduler\.shared\.cancel\(\)/);
    expect(def).toMatch(/OnDestroy \{\s*BeepScheduler\.shared\.cancel\(\)/);
    expect(def.match(/Function\(/g)?.length).toBe(2);
  });
});

describe('timer-beeps iOS — session audio et cohabitation avec la caméra (#715)', () => {
  const start = block('private func startLocked(', 'private func startEngineLocked(');

  it('lecture mélangée, comme l’écran et la relâche de la caméra ; jamais désactivée', () => {
    const cat = 'setCategory(.playback, mode: .default, options: [.mixWithOthers])';
    expect(start).toContain(`try session.${cat}`);
    expect(src.match(/setCategory\(/g)?.length).toBe(1);
    expect(read(ROOT, 'modules', 'realtime-recorder', 'ios', 'RealtimeRecorderModule.swift')).toContain(cat);
    expect(src).not.toMatch(/setActive\(false/);
    expect(src).not.toMatch(/duckOthers|\.playAndRecord, mode/);
  });

  it('ne prend jamais la session de la caméra qui enregistre (.playAndRecord), avant toute modification', () => {
    const guard = start.indexOf('if session.category == .playAndRecord {');
    expect(guard).toBeGreaterThan(0);
    expect(start.slice(guard, start.indexOf('}', guard))).toContain('return false');
    expect(start.indexOf('setCategory')).toBeGreaterThan(guard);
  });

  it('volume du réglage, rien à volume nul ; les fichiers de l’écran, aucun son embarqué', () => {
    expect(start).toMatch(/guard volume\.isFinite, volume > 0 else \{ return false \}/);
    expect(src).toContain('engine.mainMixerNode.outputVolume = volume');
    expect(start).toMatch(/let sounds = options\["sounds"\] as\? \[String: Any\] \?\? \[:\]/);
    expect(start).toContain('try AVAudioFile(forReading: url)');
    expect(fs.existsSync(path.join(MOD, 'ios', 'Resources'))).toBe(false);
  });
});

describe('timer-beeps iOS — instants, fin et annulation (#715)', () => {
  const engine = block('private func startEngineLocked(', 'private func restartLocked(');
  const stop = block('private func stopLocked(', 'private static func fileURL(');

  it('instants comptés depuis l’appel, en temps hôte, pris avant la file', () => {
    expect(src).toMatch(/func schedule\(_ beeps: \[Any\], options: \[String: Any\]\) -> Bool \{\s*let base = mach_absolute_time\(\)\s*return queue\.sync/);
    expect(src).toContain('entries.append((base + AVAudioTime.hostTime(forSeconds: atMs / 1000), kind))');
    expect(engine).toContain('player.scheduleBuffer(buffer, at: AVAudioTime(hostTime: beep.host), options: [], completionHandler: nil)');
  });

  it('rien de joué en retard : bips déjà passés retirés après le démarrage du moteur, avant la planification', () => {
    expect(src).toContain('static let lateToleranceSec = 0.05');
    const started = engine.indexOf('try engine.start()');
    const drop = engine.indexOf('pending.removeAll { $0.host < minHost }');
    const sched = engine.indexOf('scheduleBuffer(');
    expect(started).toBeGreaterThan(0);
    expect(drop).toBeGreaterThan(started);
    expect(sched).toBeGreaterThan(drop);
  });

  it('moteur arrêté après le dernier bip, minuterie ignorée si le moteur a changé', () => {
    expect(engine).toMatch(/let gen = generation[\s\S]*?queue\.asyncAfter\(deadline: \.now\(\) \+ delay\) \{ \[weak self\] in\s*guard let self = self, self\.generation == gen else \{ return \}\s*self\.stopLocked\(reason: nil\)/);
    expect(engine).toContain('let delay = Self.secondsUntil(last.host) + lastSec + Self.tailSec');
  });

  it('cancel synchrone : players arrêtés (bips planifiés effacés) puis moteur, génération changée', () => {
    expect(src).toMatch(/func cancel\(\) \{\s*queue\.sync \{ self\.stopLocked\(reason: nil\) \}/);
    expect(stop).toMatch(/pending = \[\]\s*buffers = \[:\]\s*teardownEngineLocked\(\)/);
    expect(stop).toMatch(/private func teardownEngineLocked\(\) \{\s*generation \+= 1/);
    expect(stop).toMatch(/players\.values\.forEach \{ \$0\.stop\(\) \}\s*engine\.stop\(\)/);
  });

  it('toute nouvelle planification remplace la précédente', () => {
    expect(src).toMatch(/private func scheduleLocked\([^)]*\) -> Bool \{\s*stopLocked\(reason: nil\)/);
  });
});

describe('timer-beeps iOS — interruption, changement de route, exceptions (#715)', () => {
  it('interruption (appel, alarme, Siri) : arrêt définitif, rien de rejoué à la fin', () => {
    expect(src).toMatch(/AVAudioSession\.interruptionNotification[\s\S]*?== \.began else \{ return \}\s*self\?\.queue\.async \{ self\?\.stopLocked\(reason: "interruption began"\) \}/);
    expect(src).not.toMatch(/\.ended|shouldResume/);
    expect(src).toMatch(/mediaServicesWereResetNotification[\s\S]*?stopLocked\(reason: "media services reset"\)/);
  });

  it('changement de configuration : moteur reconstruit hors du rappel, bips à venir seulement', () => {
    expect(src).toMatch(/forName: \.AVAudioEngineConfigurationChange, object: engine, queue: nil\) \{ \[weak self\] _ in[\s\S]*?self\?\.queue\.async \{ self\?\.restartLocked\(\) \}/);
    const restart = block('private func restartLocked() {', 'private func stopLocked(');
    expect(restart).toMatch(/guard engine != nil, !pending\.isEmpty else \{ return \}\s*teardownEngineLocked\(\)/);
    expect(restart).toContain('started = try self.startEngineLocked()');
    expect(restart).toContain('if !started { stopLocked(reason: nil) }');
  });

  it('exceptions Objective-C rattrapées partout où le moteur est touché ; journal NSLog seul', () => {
    expect(src).toMatch(/if let raised = TBCatchException\(\{\s*do \{ started = try self\.startLocked\(/);
    expect(src).toMatch(/if let raised = TBCatchException\(\{\s*do \{ started = try self\.startEngineLocked\(\)/);
    expect(src).toMatch(/if let raised = TBCatchException\(\{\s*players\.values\.forEach \{ \$0\.stop\(\) \}/);
    // Le moteur n'est démarré, arrêté ou nourri que dans ces trois blocs.
    expect(src.match(/try self\.start(Locked|EngineLocked)\(/g)?.length).toBe(2);
    expect(src).not.toMatch(/try!|as!|fatalError|precondition|\bprint\(/);
    expect(src.match(/NSLog\(/g)?.length).toBe(1);
  });

  it('attrapeur à son propre nom : les deux modules sont liés dans le même binaire', () => {
    const m = read(MOD, 'ios', 'TBExceptionCatcher.m');
    expect(m).toMatch(/NSException \*TBCatchException\(void \(NS_NOESCAPE \^block\)\(void\)\) \{\s*@try \{\s*block\(\);\s*return nil;\s*\} @catch \(NSException \*exception\) \{\s*return exception;/);
    expect(src + m + read(MOD, 'ios', 'TBExceptionCatcher.h')).not.toMatch(/RTRCatchException\(/);
  });
});
