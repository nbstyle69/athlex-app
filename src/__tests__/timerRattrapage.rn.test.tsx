/**
 * #691 — chrono figé au changement de round après un passage en arrière-plan.
 * L'écran rattrape le temps passé hors de l'app : au retour (AppState
 * « active ») sans attendre le prochain tick, ou au tick suivant ; le décompte
 * initial avance aussi à l'horloge. Logique pure : timerEngine.test.ts.
 * (Banc repris de retours1060TempsFinal.rn.test.tsx.)
 */
import React from 'react';
import { AppState, Dimensions, Vibration } from 'react-native';
import AsyncStorage from '@react-native-async-storage/async-storage';
import TestRenderer, { act, ReactTestInstance } from 'react-test-renderer';
import { lightTheme } from '../theme/palette';
import type { HomeStackParamList } from '../navigation';
import TimerRunScreen from '../screens/timer/TimerRunScreen';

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
  listeners = [];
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

const hostText = (n: ReactTestInstance): string => [n.props.children].flat().join('');
const mainTime = (root: ReactTestInstance) =>
  hostText(root.findAll((n) => n.props.testID === 'timer-main-time' && typeof n.type === 'string')[0]);
const texts = (root: ReactTestInstance) =>
  root.findAll((n) => (n.type as unknown) === 'Text').map(hostText).join(' | ');
async function tick(s: number) { await act(async () => { jest.advanceTimersByTime(s * 1000); }); }
async function press(root: ReactTestInstance, id: string) {
  const n = root.findAll((x) => x.props.testID === id && typeof x.props.onPress === 'function')[0];
  if (!n) throw new Error(`rien d'appuyable : ${id}`);
  await act(async () => { n.props.onPress(); });
}
/** Absence de `s` secondes : l'horloge avance, aucun tick ne part (JS suspendu). */
function absence(s: number) { jest.setSystemTime(Date.now() + s * 1000); }
async function retour() { await act(async () => { listeners.forEach(l => l('active')); }); }

const emom = (p: Partial<HomeStackParamList['TimerRun']> = {}): HomeStackParamList['TimerRun'] => ({
  timerType: 'emom', countdown: 0, totalSeconds: 0, maxTime: 0, interval: 1, rounds: 10, workTime: 0, restTime: 0,
  withCamera: false, videoTitle: '', withTimestamp: false, sequence: '[]', ...p,
});
async function run(p: HomeStackParamList['TimerRun']) {
  mockTheme = lightTheme; mockParams = p;
  await act(async () => { renderer = TestRenderer.create(<TimerRunScreen />); });
  await act(async () => { await Promise.resolve(); });
  return renderer!.root;
}

describe('#691 : rattrapage après un passage en arrière-plan', () => {
  it('EMOM 10 × 1 min : 150 s hors de l’app en plein round 2 → round 4, 00:15, dès le retour', async () => {
    const r = await run(emom());
    await press(r, 'timer-start-stop');
    await tick(75);
    expect(mainTime(r)).toBe('00:45');
    absence(150);
    await retour();
    expect(mainTime(r)).toBe('00:15');
    expect(texts(r)).toMatch(/4\s*\/\s*10/);
    // Le tick suivant part une seconde pleine après le rattrapage (pas de seconde comptée deux fois).
    await tick(1);
    expect(mainTime(r)).toBe('00:14');
  });

  it('sans écouteur AppState, le tick suivant rattrape aussi', async () => {
    const r = await run(emom());
    await press(r, 'timer-start-stop');
    await tick(75);
    absence(150);
    await tick(1);
    expect(mainTime(r)).toBe('00:14');
  });

  it('absence au-delà de la fin → temps final', async () => {
    const r = await run(emom({ rounds: 3 }));
    await press(r, 'timer-start-stop');
    await tick(30);
    absence(1000);
    await retour();
    expect(r.findAll((n) => n.props.testID === 'timer-final').length).toBeGreaterThan(0);
  });

  it('décompte : une absence qui dépasse le GO est reprise par le chrono', async () => {
    const r = await run(emom({ countdown: 10 }));
    await press(r, 'timer-start-stop');
    await tick(2);
    absence(20); // 8 s de décompte restantes, 12 s courues au-delà du GO
    await retour();
    expect(mainTime(r)).toBe('00:48');
  });
});
