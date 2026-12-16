/**
 * #693 — bips d'arrière-plan (notifications locales) planifiés par l'écran depuis
 * bgBeepSchedule : décompte dépassé hors de l'app, Splits (round en cours
 * seulement, rien pendant l'attente du tap), séquence libre replanifiée au début
 * réel du bloc qui suit un bloc de durée inconnue. Calendrier pur : bgBeepSchedule.test.ts.
 * (Banc repris de timerRattrapage.rn.test.tsx.)
 */
import React from 'react';
import { AppState, Dimensions, Vibration } from 'react-native';
import AsyncStorage from '@react-native-async-storage/async-storage';
import TestRenderer, { act, ReactTestInstance } from 'react-test-renderer';
import { lightTheme } from '../theme/palette';
import type { HomeStackParamList } from '../navigation';
import TimerRunScreen from '../screens/timer/TimerRunScreen';

let mockScheduled: number[] = [];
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
    Sound: { createAsync: jest.fn(async () => ({ sound: {
      setVolumeAsync: jest.fn(async () => {}), replayAsync: jest.fn(async () => {}), unloadAsync: jest.fn(async () => {}),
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
  listeners = []; mockScheduled = []; mockCancelled = 0;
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

describe('#693 : bips d’arrière-plan planifiés par l’écran', () => {
  it('EMOM sans absence : calendrier complet dès le GO', async () => {
    const r = await run(params({}));
    await press(r, 'timer-start-stop');
    expect(mockScheduled).toEqual([57, 58, 59, 60, 117, 118, 119, 120, 177, 178, 179, 180]);
  });

  it('décompte dépassé hors de l’app : planifié depuis le temps réellement écoulé, rien dans le passé', async () => {
    const r = await run(params({ countdown: 10 }));
    await press(r, 'timer-start-stop');
    await tick(2);
    expect(mockScheduled).toEqual([]); // rien pendant le décompte
    absence(20); // 8 s de décompte restantes, 12 s courues au-delà du GO
    await retour();
    expect(mockScheduled).toEqual([45, 46, 47, 48, 105, 106, 107, 108, 165, 166, 167, 168]);
  });

  it('Splits : le round en cours seulement ; rien pendant l’attente du tap ; replanifié à la reprise', async () => {
    const r = await run(params({ timerType: 'splits', rounds: 3, workTime: 30 }));
    await press(r, 'timer-start-stop');
    expect(mockScheduled).toEqual([27, 28, 29, 30]);
    mockScheduled = [];
    await tick(30); // fin du round 1 → attente du tap
    await tick(20);
    expect(mockScheduled).toEqual([]);
    const overlay = r.findAll((x) => typeof x.props.onPress === 'function' && x.findAll((y) => y.props.testID === 'timer-splits-play').length > 0)[0];
    await act(async () => { overlay.props.onPress(); });
    await flush();
    expect(mockScheduled).toEqual([27, 28, 29, 30]);
  });

  it('séquence libre Split puis EMOM : rien pendant le Split, replanifié au début réel de l’EMOM', async () => {
    const sequence = JSON.stringify([
      blk({ type: 'split', splitExercises: [{ name: 'A', sets: 1, restSec: 0 }] }),
      blk({ type: 'emom', emomInterval: 0, emomCustomSec: 40, emomRounds: 2 }),
    ]);
    const r = await run(params({ timerType: 'libre', sequence }));
    await press(r, 'timer-start-stop');
    expect(mockScheduled).toEqual([]);
    await tick(95);
    expect(mockScheduled).toEqual([]);
    await press(r, 'timer-split-done'); // dernière série → bloc suivant
    expect(mockScheduled).toEqual([37, 38, 39, 40, 77, 78, 79, 80]);
  });
});
