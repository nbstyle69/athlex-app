/**
 * #702 — alerte « badge obtenu » sur l'Accueil : les badges non vus (dont ceux
 * posés par le serveur) sont annoncés à l'ouverture de l'Accueil et au retour
 * au premier plan ; la fenêtre affiche la file, à la suite d'une fenêtre déjà
 * ouverte. L'encart de la semaine affiche le seuil du serveur, jamais « ∞ ».
 */
import React, { useEffect as mockUseEffect } from 'react';
import { AppState, Text } from 'react-native';
import TestRenderer, { act } from 'react-test-renderer';
import i18n from '../i18n';
import HomeScreen from '../screens/home/HomeScreen';

type Item = { badge_key: string; title: string; icon: string; description: string };
let mockFocused = true;
let mockQueue: Item[] = [];
let mockUnseen: Item[] = [];
const mockAnnounce = jest.fn(async (_id: string) => {
  const keys = mockUnseen.map((b) => b.badge_key);
  mockQueue.push(...mockUnseen);
  mockUnseen = [];
  return keys;
});
const mockReadQueue = jest.fn(async (_id: string) => [...mockQueue]);
// Un seul objet : un `data` neuf à chaque rendu relancerait l'effet de l'Accueil en boucle.
const mockHomeData = {
  rank: 3, news: null, unreadChangelog: 0, competitions: [], pendingFriends: 0, recentScores: [],
  streak: { current_streak: 2, longest_streak: 5, week_session_count: 1, max_sessions_per_week: 3 },
  totalWods: 0, totalScoresGen: 0, favCount: 0, weekActivity: [0, 0, 0, 0, 0, 0, 0], weekReservations: [0, 0, 0, 0, 0, 0, 0],
  weekWodsTotal: 0, weekResTotal: 0, activeDayStreak: 0, totalReservations: 0, genStreak: 0, bestScores: [], physComps: [],
};

jest.mock('@react-navigation/native', () => ({
  useNavigation: () => ({ navigate: jest.fn(), getParent: () => ({ navigate: jest.fn() }), isFocused: () => mockFocused }),
  useFocusEffect: (cb: () => void) => mockUseEffect(cb, [cb]),
}));
jest.mock('react-native-safe-area-context', () => ({ useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }) }));
jest.mock('../navigation/tabBarLayout', () => ({ useTabBarScrollSpace: () => 92 }));
jest.mock('../hooks/useFocusQuery', () => ({
  useFocusQuery: () => ({ data: mockHomeData, isLoading: false, refetch: jest.fn() }),
}));
jest.mock('../context/AuthContext', () => ({
  useAuth: () => ({ user: { id: 'u1', username: 'SAM', elo: 1000, level: 'rx', wins: 0, total_matches: 0 }, currentBox: null, myBoxes: [], switchBox: jest.fn() }),
}));
jest.mock('../context/ThemeContext', () => ({ useTheme: () => ({ theme: jest.requireActual('../theme/palette').lightTheme }) }));
jest.mock('expo-blur', () => ({ BlurView: 'BlurView' }));
jest.mock('../components/InteractiveTour', () => () => null);
jest.mock('../services/gamification', () => ({
  getStreak: jest.fn(),
  EMPTY_STREAK: { current_streak: 0, longest_streak: 0, week_session_count: 0, max_sessions_per_week: 3 },
  announceUnseenBadges: (id: string) => mockAnnounce(id),
  readBadgeQueue: (id: string) => mockReadQueue(id),
  clearBadgeQueue: async () => { mockQueue = []; },
}));
jest.mock('../lib/supabase', () => {
  const chain: Record<string, unknown> = {};
  for (const m of ['select', 'eq', 'gt', 'gte', 'order', 'limit', 'is', 'in']) chain[m] = () => chain;
  chain.then = (res: (v: unknown) => void) => res({ data: [], count: 0, error: null });
  const channel: Record<string, unknown> = {};
  channel.on = () => channel;
  channel.subscribe = () => channel;
  return { supabase: { from: () => chain, channel: () => channel, removeChannel: () => {} } };
});

const badge = (k: string): Item => ({ badge_key: k, title: `Titre ${k}`, icon: '🔥', description: `Desc ${k}` });
let r: TestRenderer.ReactTestRenderer;
let onAppState: ((s: string) => void) | null = null;
const shown = () => r.root.findAll((n) => n.type === Text && /^Titre /.test([n.props.children].flat().join(''))).map((n) => [n.props.children].flat().join(''));
const allText = () => r.root.findAll((n) => n.type === Text).map((n) => [n.props.children].flat().join(''));

beforeAll(async () => { await i18n.changeLanguage('fr'); });
beforeEach(async () => {
  jest.useFakeTimers({ now: new Date('2026-12-17T10:00:00Z') });
  mockFocused = true;
  mockQueue = [];
  mockUnseen = [badge('streak_1w'), badge('streak_3w')];
  mockAnnounce.mockClear();
  mockReadQueue.mockClear();
  jest.spyOn(AppState, 'addEventListener').mockImplementation(((_e: string, h: (s: string) => void) => {
    onAppState = h;
    return { remove: jest.fn() };
  }) as never);
  await act(async () => { r = TestRenderer.create(<HomeScreen />); });
  await act(async () => {});
});
afterEach(async () => { await act(async () => r.unmount()); jest.restoreAllMocks(); jest.useRealTimers(); });

it('à l\'ouverture de l\'Accueil : badges non vus annoncés, fenêtre du premier, puis du suivant', async () => {
  expect(mockAnnounce).toHaveBeenCalledWith('u1');
  expect(allText()).toContain('Badge débloqué !');
  expect(shown()).toEqual(['Titre streak_1w']);
  await act(async () => { jest.advanceTimersByTime(3500); });
  await act(async () => { jest.advanceTimersByTime(500); });
  expect(shown()).toEqual(['Titre streak_3w']);
});

it('retour au premier plan, Accueil à l\'écran : le nouveau badge suit la fenêtre ouverte sans la remplacer', async () => {
  mockUnseen = [badge('streak_8w')];
  await act(async () => { onAppState?.('active'); });
  expect(mockAnnounce).toHaveBeenCalledTimes(2);
  expect(shown()).toEqual(['Titre streak_1w']);
  for (const attendu of ['Titre streak_3w', 'Titre streak_8w']) {
    await act(async () => { jest.advanceTimersByTime(3500); });
    await act(async () => { jest.advanceTimersByTime(500); });
    expect(shown()).toEqual([attendu]);
  }
});

it('retour au premier plan, autre écran : annoncé (notification), la fenêtre attend l\'Accueil', async () => {
  mockFocused = false;
  mockUnseen = [badge('streak_8w')];
  const lectures = mockReadQueue.mock.calls.length;
  await act(async () => { onAppState?.('active'); });
  expect(mockAnnounce).toHaveBeenCalledTimes(2);
  expect(mockReadQueue.mock.calls.length).toBe(lectures);
  expect(mockQueue.map((b) => b.badge_key)).toEqual(['streak_8w']);
});

it('passage en arrière-plan : rien n\'est annoncé', async () => {
  await act(async () => { onAppState?.('background'); });
  expect(mockAnnounce).toHaveBeenCalledTimes(1);
});

it('encart de la semaine : « séances / seuil » du serveur, jamais « ∞ »', () => {
  expect(allText()).toContain('1/3 sem.');
  expect(allText().some((t) => t.includes('∞'))).toBe(false);
});
