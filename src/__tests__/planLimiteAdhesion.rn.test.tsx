/**
 * #482 lot 6b : adhésion par code (joinBox du vrai AuthProvider) quand la base refuse
 * PLAN_LIMITE (box pleine, déclencheur trg_box_members_plan, 20270168). Supabase simulé :
 * aucune base, aucune box réelle. L'athlète voit « box pleine », jamais le plan de la box ;
 * les autres refus gardent leur traitement.
 */
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import AsyncStorage from '@react-native-async-storage/async-storage';
import i18n from '../i18n';
import { AuthProvider, useAuth } from '../context/AuthContext';

jest.mock('../navigation/navigationRef', () => ({
  navigationRef: { isReady: jest.fn(() => true), dispatch: jest.fn() },
}));
jest.mock('../lib/sentry', () => ({ captureError: jest.fn(), setUserContext: jest.fn(), clearUserContext: jest.fn() }));
jest.mock('../lib/analytics', () => ({
  identifyUser: jest.fn(), resetUser: jest.fn(), forgetUser: jest.fn(() => ({})), trackLogin: jest.fn(),
  trackSignUp: jest.fn(), trackBoxJoin: jest.fn(), trackDeleteAccount: jest.fn(),
}));
jest.mock('../services/gamification', () => ({ awardLevelBadge: jest.fn(async () => true) }));
jest.mock('../services/notifications', () => ({
  registerForPushNotifications: jest.fn(async () => null), savePushToken: jest.fn(), refreshPushTokenLanguage: jest.fn(async () => undefined), syncAccountLanguage: jest.fn(async () => undefined),
  removePushToken: jest.fn(async () => undefined), scheduleDailyReminder: jest.fn(), scheduleScoreReminder: jest.fn(async () => undefined),
  getNotificationPrefs: jest.fn(async () => ({ daily_reminder: false })), clearCachedPrefs: jest.fn(async () => undefined),
  cancelAllLocalReminders: jest.fn(async () => undefined),
}));

/** Réponse de join_box_by_invite, réglée par chaque test. */
const mockJoin: { result: { data: unknown; error: unknown } } = { result: { data: null, error: null } };
jest.mock('../lib/supabase', () => {
  const builder = () => {
    const b: Record<string, unknown> = {};
    for (const m of ['select', 'in', 'order', 'limit', 'maybeSingle', 'single', 'eq']) b[m] = () => b;
    b.then = (res: (v: unknown) => unknown) => Promise.resolve({ data: [], error: null }).then(res);
    return b;
  };
  const session = { access_token: 'jeton-de-session', user: { id: 'me', email: 'moi@example.test' } };
  return {
    supabase: {
      auth: {
        getSession: async () => ({ data: { session } }),
        getUser: async () => ({ data: { user: session.user } }),
        onAuthStateChange: () => ({ data: { subscription: { unsubscribe: () => {} } } }),
        signOut: async () => ({ error: null }),
      },
      rpc: async (fn: string) => {
        if (fn === 'join_box_by_invite') return mockJoin.result;
        return { data: fn === 'get_my_profile' ? [{ id: 'me', username: 'Moi', role: 'athlete', level: 'rx' }] : [], error: null };
      },
      from: builder,
      channel: () => ({ on() { return this; }, subscribe() { return this; } }),
      removeChannel: jest.fn(),
    },
  };
});

let auth: ReturnType<typeof useAuth>;
function Sonde() { auth = useAuth(); return null; }
let renderer: TestRenderer.ReactTestRenderer | undefined;
beforeEach(async () => { await AsyncStorage.clear(); });
afterEach(async () => {
  if (renderer) { const r = renderer; renderer = undefined; await act(async () => r.unmount()); }
});
afterAll(async () => { await i18n.changeLanguage('fr'); });

async function rejoindre(error: unknown): Promise<string | null> {
  await act(async () => { renderer = TestRenderer.create(<AuthProvider><Sonde /></AuthProvider>); });
  for (let i = 0; i < 10 && !auth.user; i++) await act(async () => { await new Promise((r) => setImmediate(r)); });
  mockJoin.result = { data: null, error };
  let res!: { error: string | null };
  await act(async () => { res = await auth.joinBox('ABC123'); });
  return res.error;
}

const PLAN_ATHLETE = { code: '23514', message: 'PLAN_LIMITE: Plan Coach : ta box compte déjà 30 athlètes actifs, la limite de ton plan.' };

describe.each([
  ['fr', {
    full: "Cette box n'accepte plus de nouveaux membres pour le moment.",
    closed: "Cette box n'accepte plus de nouveaux membres.",
    invalid: 'Code invalide ou box introuvable.',
  }],
  ['en', {
    full: "This gym isn't accepting new members right now.",
    closed: 'This box is no longer accepting new members.',
    invalid: 'Invalid code or box not found.',
  }],
] as const)('adhésion par code (%s)', (lang, attendu) => {
  beforeAll(async () => { await i18n.changeLanguage(lang); });

  it('box pleine (PLAN_LIMITE) : message validé, le plan n’est jamais nommé', async () => {
    const msg = await rejoindre(PLAN_ATHLETE);
    expect(msg).toBe(attendu.full);
    expect(msg).not.toMatch(/plan|coach|PLAN_LIMITE/i);
  });

  it('box archivée : son propre texte, pas « box pleine »', async () => {
    expect(await rejoindre({ code: '23514', message: "BOX_ARCHIVEE: Cette box n'accepte plus de nouveaux membres." })).toBe(attendu.closed);
  });

  it('code invalide : son propre texte, pas « box pleine »', async () => {
    expect(await rejoindre({ code: 'P0001', message: 'Code invalide ou box introuvable' })).toBe(attendu.invalid);
  });

  it('membre banni (même SQLSTATE 23514) : pas confondu avec une box pleine', async () => {
    expect(await rejoindre({ code: '23514', message: 'BANNED: votre acces a cette box a ete revoque' })).toBe(i18n.t('errors.banned'));
  });
});
