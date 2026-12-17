/**
 * #715 PR J — bips d'arrière-plan par le module natif (modules/timer-beeps) : planifiés
 * au passage en arrière-plan depuis l'état réel du moteur, annulés au retour et à chaque
 * arrêt ; repli sur les notifications quand le module est absent ou refuse ; un seul bip
 * à la frontière. Calendrier pur : bgBeepSchedule.test.ts. (Banc repris de
 * timerBipsArrierePlan.rn.test.tsx.)
 */
import React from 'react';
import { AppState, Dimensions, Vibration } from 'react-native';
import AsyncStorage from '@react-native-async-storage/async-storage';
import TestRenderer, { act, ReactTestInstance } from 'react-test-renderer';
import { lightTheme } from '../theme/palette';
import type { HomeStackParamList } from '../navigation';
import TimerRunScreen from '../screens/timer/TimerRunScreen';
import i18n from '../i18n';
import { Audio } from 'expo-av';
import { DISPLAY_OPTS_KEY } from '../lib/timerVideoOpts';
import { beepFileName, DEFAULT_BEEP_SET } from '../lib/timerBeeps';
import type { NativeBeep } from '../lib/bgBeepSchedule';

let mockScheduled: number[] = [];
type MockModule = { schedule: jest.Mock; cancel: jest.Mock };
let mockModule: MockModule | null = null;
const mockCalls: string[] = [];
jest.mock('../lib/timerBeepsNative', () => ({ timerBeepsModule: () => mockModule }));
let mockCancelled = 0;
let mockSeq = 0;
jest.mock('expo-notifications', () => ({
  SchedulableTriggerInputTypes: { TIME_INTERVAL: 'timeInterval' },
  scheduleNotificationAsync: jest.fn(async (req: { trigger: { seconds: number } }) => { mockScheduled.push(req.trigger.seconds); mockSeq += 1; return `n${mockSeq}`; }),
  cancelScheduledNotificationAsync: jest.fn(async () => { mockCancelled += 1; }),
  setNotificationHandler: jest.fn(),
}));

let mockTheme = lightTheme;
let mockParams: unknown;
let mockInsets = { top: 0, bottom: 0, left: 0, right: 0 };
const mockNavigation = { navigate: jest.fn(), getParent: () => undefined, addListener: () => () => {}, goBack: jest.fn(), setOptions: jest.fn() };
jest.mock('@react-navigation/native', () => ({
  useNavigation: () => mockNavigation,
  useRoute: () => ({ params: mockParams }),
}));
jest.mock('react-native-safe-area-context', () => {
  const { View } = jest.requireActual('react-native');
  return { useSafeAreaInsets: () => mockInsets, SafeAreaView: View };
});
jest.mock('../context/AuthContext', () => ({ useAuth: () => ({ user: null, currentBox: null }) }));
jest.mock('../context/ThemeContext', () => ({ useTheme: () => ({ theme: mockTheme }) }));
jest.mock('../services/gamification', () => ({ incrementCounter: jest.fn(async () => {}) }));
jest.mock('../lib/sentry', () => ({ captureError: jest.fn() }));
jest.mock('expo-keep-awake', () => ({ useKeepAwake: () => {} }));
jest.mock('expo-blur', () => ({ BlurView: 'BlurView' }));
jest.mock('../components/glass/GlassBackground', () => () => null);
jest.mock('expo-camera', () => ({
  useCameraPermissions: () => [{ granted: true }, jest.fn()],
  useMicrophonePermissions: () => [{ granted: true }, jest.fn()],
}));
jest.mock('expo-media-library', () => ({ usePermissions: () => [{ granted: true }, jest.fn()], saveToLibraryAsync: jest.fn(async () => {}) }));
jest.mock('expo-file-system/legacy', () => ({
  cacheDirectory: '', documentDirectory: 'file:///docs/', EncodingType: { Base64: 'base64' }, writeAsStringAsync: jest.fn(async () => {}),
}));
jest.mock('expo-av', () => ({
  Audio: {
    setAudioModeAsync: jest.fn(async () => {}),
    Sound: { createAsync: jest.fn(async (src: { uri: string }) => ({ sound: {
      setVolumeAsync: jest.fn(async () => {}), unloadAsync: jest.fn(async () => {}),
      replayAsync: jest.fn(async () => { mockCalls.push(`écran:${src.uri.replace(/^.*_|\.wav$/g, '')}`); }),
    } })) },
  },
  InterruptionModeIOS: { MixWithOthers: 0 }, InterruptionModeAndroid: { DuckOthers: 0 },
}));
jest.mock('expo-screen-orientation', () => ({
  OrientationLock: { PORTRAIT_UP: 0, ALL: 1, LANDSCAPE: 2, LANDSCAPE_LEFT: 3, LANDSCAPE_RIGHT: 4 },
  Orientation: { PORTRAIT_UP: 1, LANDSCAPE_LEFT: 3, LANDSCAPE_RIGHT: 4 },
  getOrientationAsync: jest.fn(async () => 1),
  lockAsync: jest.fn(async () => {}), unlockAsync: jest.fn(async () => {}),
}));
jest.mock('realtime-recorder', () => ({
  RealtimeRecorderView: 'Recorder',
  startRecording: jest.fn(async () => {}),
  stopRecording: jest.fn(async () => '/docs/video.mp4'),
  updateOverlayState: jest.fn(),
  getLastRecordingStats: () => ({ expectedFrames: 0, writtenFrames: 0 }),
  markBeep: jest.fn(),
}));
jest.mock('react-native-qrcode-svg', () => 'QRCode');
jest.mock('react-native-view-shot', () => {
  const R = jest.requireActual('react');
  const { View } = jest.requireActual('react-native');
  return class ViewShot extends R.Component { render() { return R.createElement(View, this.props); } };
});

const PORTRAIT = { width: 390, height: 844, scale: 3, fontScale: 1 };
function setWindow(w: typeof PORTRAIT) { act(() => { Dimensions.set({ window: w, screen: w }); }); }

let renderer: TestRenderer.ReactTestRenderer | null = null;
let listeners: Array<(s: string) => void> = [];
beforeEach(async () => {
  jest.useFakeTimers(); setWindow(PORTRAIT); await AsyncStorage.clear();
  jest.spyOn(Vibration, 'vibrate').mockImplementation(() => {});
  listeners = []; mockScheduled = []; mockCancelled = 0; mockCalls.length = 0;
  mockModule = {
    schedule: jest.fn(() => { mockCalls.push('natif:schedule'); return true; }),
    cancel: jest.fn(() => { mockCalls.push('natif:cancel'); }),
  };
  jest.spyOn(AppState, 'addEventListener').mockImplementation(((_t: string, l: (s: string) => void) => {
    listeners.push(l);
    return { remove: () => { listeners = listeners.filter(x => x !== l); } };
  }) as never);
});
afterEach(async () => {
  if (renderer) { const r = renderer; await act(async () => r.unmount()); renderer = null; }
  jest.useRealTimers();
  jest.restoreAllMocks();
});

async function flush() { for (let i = 0; i < 80; i++) await act(async () => { await Promise.resolve(); }); }
async function tick(s: number) { await act(async () => { jest.advanceTimersByTime(s * 1000); }); await flush(); }
async function press(root: ReactTestInstance, id: string) {
  const n = root.findAll((x) => x.props.testID === id && typeof x.props.onPress === 'function')[0];
  if (!n) throw new Error(`rien d'appuyable : ${id}`);
  await act(async () => { n.props.onPress(); });
  await flush();
}
function absence(s: number) { jest.setSystemTime(Date.now() + s * 1000); }
async function retour() { await act(async () => { listeners.forEach(l => l('active')); }); await flush(); }
async function depart(st = 'background') { await act(async () => { listeners.forEach(l => l(st)); }); await flush(); }
async function ms(n: number) { await act(async () => { jest.advanceTimersByTime(n); }); await flush(); }
const plan = () => mockModule!.schedule.mock.calls[0][0] as NativeBeep[];
const court = (bs: NativeBeep[]) => bs.map(b => `${b.atMs}${b.kind[0]}`);
const ecran = () => mockCalls.filter(c => c.startsWith('écran:'));

const params = (p: Partial<HomeStackParamList['TimerRun']>): HomeStackParamList['TimerRun'] => ({
  timerType: 'emom', countdown: 0, totalSeconds: 0, maxTime: 0, interval: 1, rounds: 3, workTime: 0, restTime: 0,
  withCamera: false, videoTitle: '', withTimestamp: false, sequence: '[]', ...p,
});
async function run(p: HomeStackParamList['TimerRun']) {
  mockTheme = lightTheme; mockParams = p;
  await act(async () => { renderer = TestRenderer.create(<TimerRunScreen />); });
  await flush();
  return renderer!.root;
}
const blk = (b: Record<string, unknown>) => ({ id: 'b', durationMin: 0, emomInterval: 1, emomRounds: 1, workSec: 20, restSec: 10, tabRounds: 1, pauseSec: 0, ...b });


describe('#715 : module natif absent (binaires déjà en vente) → notifications à l’identique', () => {
  it('calendrier au GO comme avant, rien de plus au passage en arrière-plan', async () => {
    mockModule = null;
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    expect(mockScheduled).toEqual([57, 58, 59, 60, 117, 118, 119, 120, 177, 178, 179, 180]);
    await tick(2);
    await depart();
    expect(mockScheduled).toHaveLength(12);
    await retour();
    expect(mockScheduled).toHaveLength(12);
    expect(mockCancelled).toBe(0);
  });
});

describe('#715 : module natif présent → planifié au passage en arrière-plan', () => {
  it('EMOM : plus de notification ; état réel du moteur, ms depuis l’appel, fichiers, volume et textes de l’écran', async () => {
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    expect(mockScheduled).toEqual([]);
    expect(mockModule!.schedule).not.toHaveBeenCalled(); // au premier plan, c'est l'écran qui bipe
    await tick(2);
    await ms(300);
    await depart('inactive'); // iOS : dès inactive, avant background
    expect(mockModule!.schedule).toHaveBeenCalledTimes(1);
    await depart('background'); // déjà planifié : pas une seconde fois
    expect(mockModule!.schedule).toHaveBeenCalledTimes(1);
    expect(court(plan())).toEqual(['54700t', '55700t', '56700t', '57700g', '114700t', '115700t', '116700t', '117700g',
      '174700t', '175700t', '176700t', '177700d']);
    expect(mockModule!.schedule.mock.calls[0][1]).toEqual({
      sounds: { tick: beepFileName(DEFAULT_BEEP_SET, 'tick'), go: beepFileName(DEFAULT_BEEP_SET, 'go'), done: beepFileName(DEFAULT_BEEP_SET, 'done') },
      volume: 1,
      notification: {
        channelName: i18n.t('timer.bgBeeps.channelName'), title: i18n.t('timer.bgBeeps.title'), text: i18n.t('timer.bgBeeps.text'),
      },
    });
    expect(mockScheduled).toEqual([]);
  });

  it('Tabata, AMRAP, For Time capé : calendrier complet du moteur', async () => {
    const r1 = await run(params({ timerType: 'tabata', workTime: 20, restTime: 10, rounds: 2 }));
    await press(r1, 'timer-start-stop');
    await depart();
    expect(court(plan())).toEqual(['17000t', '18000t', '19000t', '20000g', '27000t', '28000t', '29000t', '30000g',
      '47000t', '48000t', '49000t', '50000g', '57000t', '58000t', '59000t', '60000d']);
    await act(async () => renderer!.unmount()); renderer = null;
    mockModule!.schedule.mockClear();
    const r2 = await run(params({ timerType: 'amrap', totalSeconds: 120 }));
    await press(r2, 'timer-start-stop');
    await depart();
    expect(court(plan())).toEqual(['117000t', '118000t', '119000t', '120000d']);
    await act(async () => renderer!.unmount()); renderer = null;
    mockModule!.schedule.mockClear();
    const r3 = await run(params({ timerType: 'for-time', maxTime: 90 }));
    await press(r3, 'timer-start-stop');
    await tick(10);
    await depart();
    expect(court(plan())).toEqual(['77000t', '78000t', '79000t', '80000d']);
  });

  it('For Time sans cap, YWYR : rien à jouer, ni natif ni notification', async () => {
    const r = await run(params({ timerType: 'for-time', maxTime: 0 }));
    await press(r, 'timer-start-stop');
    await depart();
    expect(mockModule!.schedule).not.toHaveBeenCalled();
    expect(mockScheduled).toEqual([]);
  });

  it('Splits : le round en cours seulement ; rien pendant l’attente du tap', async () => {
    const r = await run(params({ timerType: 'splits', rounds: 3, workTime: 30 }));
    await press(r, 'timer-start-stop');
    await tick(5);
    await depart();
    expect(court(plan())).toEqual(['22000t', '23000t', '24000t', '25000d']);
    await retour();
    await tick(30); // fin du round → attente du tap
    mockModule!.schedule.mockClear();
    await depart();
    expect(mockModule!.schedule).not.toHaveBeenCalled();
  });

  it('séquence : rien au-delà d’un bloc de durée inconnue ; aucune replanification au début d’un bloc au premier plan', async () => {
    const sequence = JSON.stringify([
      blk({ type: 'emom', emomInterval: 0, emomCustomSec: 40, emomRounds: 1 }),
      blk({ type: 'split', splitExercises: [{ name: 'A', sets: 1, restSec: 0 }] }),
      blk({ type: 'emom', emomInterval: 0, emomCustomSec: 40, emomRounds: 2 }),
    ]);
    const r = await run(params({ timerType: 'libre', sequence }));
    await press(r, 'timer-start-stop');
    await depart();
    expect(court(plan())).toEqual(['37000t', '38000t', '39000t', '40000g']);
    await retour();
    await tick(45);
    mockModule!.schedule.mockClear();
    await press(r, 'timer-split-done'); // début réel du dernier bloc, au premier plan
    expect(mockScheduled).toEqual([]);
    expect(mockModule!.schedule).not.toHaveBeenCalled();
    await depart();
    expect(court(plan())).toEqual(['37000t', '38000t', '39000t', '40000g', '77000t', '78000t', '79000t', '80000d']);
  });

  it('décompte en cours : ses bips puis la séance, comme à l’écran', async () => {
    const r = await run(params({ timerType: 'amrap', totalSeconds: 60, countdown: 5 }));
    await press(r, 'timer-start-stop');
    await depart();
    // iOS (plateforme du banc) : tics à 3, 2, 1, GO à 0.
    expect(court(plan())).toEqual(['2000t', '3000t', '4000t', '5000g', '62000t', '63000t', '64000t', '65000d']);
  });

  it('bips coupés ou volume nul : rien n’est planifié, ni natif ni notification', async () => {
    await AsyncStorage.setItem(DISPLAY_OPTS_KEY, JSON.stringify({ bipsEnabled: false }));
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    await depart();
    expect(mockModule!.schedule).not.toHaveBeenCalled();
    expect(mockScheduled).toEqual([]);
    await act(async () => renderer!.unmount()); renderer = null;
    await AsyncStorage.setItem(DISPLAY_OPTS_KEY, JSON.stringify({ beepVolume: 0 }));
    const r2 = await run(params({}));
    await press(r2, 'timer-start-stop');
    await depart();
    expect(mockModule!.schedule).not.toHaveBeenCalled();
    expect(mockScheduled).toEqual([]);
  });

  it('chrono avec vidéo : le module n’est jamais appelé', async () => {
    const r = await run(params({ withCamera: true }));
    void r;
    await depart();
    await retour();
    await act(async () => renderer!.unmount()); renderer = null;
    expect(mockModule!.schedule).not.toHaveBeenCalled();
    expect(mockModule!.cancel).not.toHaveBeenCalled();
  });

  it('volume et jeu de bips du réglage à cet instant', async () => {
    await AsyncStorage.setItem(DISPLAY_OPTS_KEY, JSON.stringify({ beepVolume: 0.4, beepSet: 'classic' }));
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    await depart();
    const o = mockModule!.schedule.mock.calls[0][1];
    expect(o.volume).toBe(0.4);
    expect(o.sounds).toEqual({ tick: beepFileName('classic', 'tick'), go: beepFileName('classic', 'go'), done: beepFileName('classic', 'done') });
  });

  it('textes de la notification dans la langue de l’app (t())', async () => {
    const avant = i18n.language;
    await act(async () => { await i18n.changeLanguage('en'); });
    try {
      const r = await run(params({}));
      await press(r, 'timer-start-stop');
      await depart();
      expect(mockModule!.schedule.mock.calls[0][1].notification)
        .toEqual({ channelName: 'Timer', title: 'Timer running', text: 'Beeps keep playing in the background.' });
    } finally {
      await act(async () => { await i18n.changeLanguage(avant); });
    }
  });

  it('sans caméra, la session reste active en arrière-plan (sinon expo-av arrêterait le moteur iOS)', async () => {
    (Audio.setAudioModeAsync as jest.Mock).mockClear();
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    const modes = (Audio.setAudioModeAsync as jest.Mock).mock.calls.map(c => c[0]);
    expect(modes.length).toBeGreaterThan(0);
    expect(modes.every(m => m.staysActiveInBackground === true)).toBe(true);
  });
});

describe('#715 : repli sur les notifications quand le module refuse', () => {
  it('schedule rend false : notifications posées aussitôt depuis l’état réel ; annulées au retour', async () => {
    mockModule!.schedule.mockImplementation(() => false);
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    await tick(2);
    await depart();
    expect(mockScheduled).toEqual([55, 56, 57, 58, 115, 116, 117, 118, 175, 176, 177, 178]);
    await retour();
    expect(mockCancelled).toBe(12);
  });

  it('refus pendant le décompte : rien tout de suite, notifications au GO (comme aujourd’hui)', async () => {
    mockModule!.schedule.mockImplementation(() => false);
    const r = await run(params({ countdown: 3 }));
    await press(r, 'timer-start-stop');
    await depart();
    expect(mockScheduled).toEqual([]);
    await tick(3); // GO pendant l'absence (iOS : JS encore actif)
    expect(mockScheduled).toEqual([57, 58, 59, 60, 117, 118, 119, 120, 177, 178, 179, 180]);
  });

  it('schedule lève une exception : même repli, jamais d’erreur remontée', async () => {
    mockModule!.schedule.mockImplementation(() => { throw new Error('refusé'); });
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    await depart();
    expect(mockScheduled).toEqual([57, 58, 59, 60, 117, 118, 119, 120, 177, 178, 179, 180]);
  });
});

describe('#715 : un seul bip à la frontière, jamais deux', () => {
  it('en arrière-plan, l’écran se tait : seul le natif bipe', async () => {
    const r = await run(params({ timerType: 'amrap', totalSeconds: 10 }));
    await press(r, 'timer-start-stop');
    await depart();
    const avant = ecran().length;
    await tick(9); // les tics du moteur tournent encore (iOS : app éveillée par l'audio)
    expect(ecran().length).toBe(avant);
  });

  it('retour : natif annulé avant que l’écran rebipe ; la seconde déjà due n’est pas rejouée', async () => {
    const r = await run(params({ timerType: 'amrap', totalSeconds: 10 }));
    await press(r, 'timer-start-stop');
    await tick(6);
    await depart();
    await ms(950); // seconde 7 due dans 50 ms : le natif la joue
    mockCalls.length = 0;
    await retour();
    expect(mockCalls[0]).toBe('natif:cancel');
    await ms(50); // tic de la seconde 7 (bip) : déjà joué par le natif
    expect(ecran()).toEqual([]);
    await ms(1000); // seconde 8 : l'écran a repris
    expect(ecran()).toEqual(['écran:tick']);
  });

  it('retour loin d’une seconde : l’écran reprend dès le tic suivant', async () => {
    const r = await run(params({ timerType: 'amrap', totalSeconds: 10 }));
    await press(r, 'timer-start-stop');
    await tick(6);
    await depart();
    await ms(300);
    mockCalls.length = 0;
    await retour();
    await ms(700); // seconde 7 : due 700 ms après le retour, annulée côté natif → jouée par l'écran
    expect(ecran()).toEqual(['écran:tick']);
  });
});

describe('#715 : annulation dans chaque cas d’arrêt', () => {
  it('retour au premier plan', async () => {
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    await depart();
    await retour();
    expect(mockModule!.cancel).toHaveBeenCalledTimes(1);
  });

  it('arrêt, réinitialisation, fermeture de l’écran et démontage', async () => {
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    mockModule!.cancel.mockClear();
    await press(r, 'timer-start-stop'); // arrêt
    expect(mockModule!.cancel).toHaveBeenCalled();
    mockModule!.cancel.mockClear();
    await act(async () => renderer!.unmount()); renderer = null;
    expect(mockModule!.cancel).toHaveBeenCalledTimes(1);
  });

  it('fin en arrière-plan : le natif finit seul (pas d’annulation qui couperait le bip de fin) ; annulé au retour', async () => {
    const r = await run(params({ timerType: 'amrap', totalSeconds: 5 }));
    await press(r, 'timer-start-stop');
    await depart();
    await tick(6); // fin de séance appliquée par l'écran (muet) en arrière-plan
    expect(mockModule!.cancel).not.toHaveBeenCalled();
    await retour();
    expect(mockModule!.cancel).toHaveBeenCalledTimes(1);
  });
});
