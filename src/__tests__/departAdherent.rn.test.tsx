/**
 * #673, PR 4 : « Quitter ma box » et « Supprimer mon compte » appellent d'abord
 * POST /api/me/stop-my-subscriptions (AthleX-Manager#505), avec le vrai
 * AuthProvider. La route est SIMULÉE (fetch), Supabase aussi : aucun réseau.
 *   - rien_a_faire → l'adhésion est effacée (comportement d'avant) ;
 *   - arrete / deja_arrete → rien n'est effacé, message daté (heure de Paris) ;
 *   - fin absente → même message, « à la fin de la période payée » ;
 *   - 409, réseau, autre réponse → rien n'est effacé, message d'erreur ;
 *   - suppression du compte : la RPC n'est appelée que sur un 200 ;
 *   - R6 : quitter une box non active efface CETTE box, la box active reste.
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

/** Effacements et RPC vus par la fausse base. */
const mockDb = { deletes: [] as Array<Record<string, unknown>>, rpcs: [] as string[] };
jest.mock('../lib/supabase', () => {
  const BOXES = [
    { box_id: 'b1', role: 'member', boxes: { id: 'b1', name: 'Box Une', owner_id: 'u9' } },
    { box_id: 'b2', role: 'member', boxes: { id: 'b2', name: 'Box Deux', owner_id: 'u8' } },
    { box_id: 'b3', role: 'member', boxes: { id: 'b3', name: 'Box Trois', owner_id: 'u7' } },
  ];
  const builder = (table: string) => {
    const filtres: Record<string, unknown> = {};
    let efface = false;
    const b: Record<string, unknown> = {};
    for (const m of ['select', 'in', 'order', 'limit', 'maybeSingle', 'single']) b[m] = () => b;
    b.eq = (k: string, v: unknown) => { filtres[k] = v; return b; };
    b.delete = () => { efface = true; return b; };
    b.then = (res: (v: unknown) => unknown) => {
      if (efface) mockDb.deletes.push({ table, ...filtres });
      return Promise.resolve({ data: !efface && table === 'box_members' ? BOXES : [], error: null }).then(res);
    };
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
        mockDb.rpcs.push(fn);
        return { data: fn === 'get_my_profile' ? [{ id: 'me', username: 'Moi', role: 'athlete', level: 'rx' }] : [], error: null };
      },
      from: builder,
      channel: () => ({ on() { return this; }, subscribe() { return this; } }),
      removeChannel: jest.fn(),
    },
  };
});

// ── La route, simulée ─────────────────────────────────────────────────────────
type Reponse = { status: number; body: unknown } | 'reseau';
let reponse: Reponse;
const appels: Array<{ url: string; auth: string | null; body: unknown }> = [];
const fetchOriginal = global.fetch;
beforeEach(async () => {
  await AsyncStorage.clear();
  appels.length = 0;
  mockDb.deletes.length = 0;
  mockDb.rpcs.length = 0;
  global.fetch = jest.fn(async (url: string, init: RequestInit) => {
    appels.push({ url, auth: (init.headers as Record<string, string>).Authorization ?? null, body: JSON.parse(String(init.body)) });
    if (reponse === 'reseau') throw new TypeError('Network request failed');
    const { status, body } = reponse;
    return { ok: status >= 200 && status < 300, status, json: async () => body } as Response;
  }) as unknown as typeof fetch;
});
afterAll(() => { global.fetch = fetchOriginal; });
const box = (o: Record<string, unknown>) => ({ status: 200, body: { ok: true, boxes: [o] } });

let auth: ReturnType<typeof useAuth>;
function Sonde() { auth = useAuth(); return null; }
let renderer: TestRenderer.ReactTestRenderer | undefined;
afterEach(async () => {
  if (renderer) { const r = renderer; renderer = undefined; await act(async () => r.unmount()); }
});
async function monter() {
  await act(async () => { renderer = TestRenderer.create(<AuthProvider><Sonde /></AuthProvider>); });
  for (let i = 0; i < 10 && auth.currentBox?.id !== 'b1'; i++) await act(async () => { await new Promise((r) => setImmediate(r)); });
  expect(auth.currentBox?.id).toBe('b1');
  mockDb.rpcs.length = 0;
}
async function quitter(boxId?: string) {
  let r!: Awaited<ReturnType<typeof auth.leaveBox>>;
  await act(async () => { r = await auth.leaveBox(boxId); });
  return r;
}
const effacements = () => mockDb.deletes.filter((d) => d.table === 'box_members');
const ECHEC = () => i18n.t('profile.alerts.stopSubscriptionFailed');

describe('Quitter ma box : la route d’abord', () => {
  it('appel : Bearer de la session, raison leave_box, box visée', async () => {
    await monter();
    reponse = box({ box_id: 'b1', statut: 'rien_a_faire', fin: null, email: null });
    await quitter('b1');
    expect(appels).toHaveLength(1);
    expect(appels[0].url).toMatch(/\/api\/me\/stop-my-subscriptions$/);
    expect(appels[0].auth).toBe('Bearer jeton-de-session');
    expect(appels[0].body).toEqual({ reason: 'leave_box', box_id: 'b1' });
  });

  it('rien_a_faire (comptoir ou sans abonnement) : l’adhésion est effacée, comme avant', async () => {
    await monter();
    reponse = box({ box_id: 'b1', statut: 'rien_a_faire', fin: null, email: null });
    const r = await quitter('b1');
    expect(r).toEqual({ error: null });
    expect(effacements()).toEqual([{ table: 'box_members', member_id: 'me', box_id: 'b1' }]);
    expect(auth.myBoxes.map((e) => e.box.id)).toEqual(['b2', 'b3']);
    expect(auth.currentBox?.id).toBe('b2');
  });

  it.each(['arrete', 'deja_arrete'])('%s : AUCUN effacement, message daté en heure de Paris', async (statut) => {
    await monter();
    // 2027-01-01T23:30:00Z = le 2 janvier à Paris : la date affichée est celle de Paris.
    reponse = box({ box_id: 'b1', statut, fin: '2027-01-01T23:30:00.000Z', email: 'envoye' });
    const r = await quitter('b1');
    expect(effacements()).toEqual([]);
    expect(r.error).toBeNull();
    expect(r.notice).toBe('Ton abonnement à Box Une prendra fin le 2 janvier 2027. Tu gardes l\'accès à ta box jusqu\'à cette date.');
    expect(auth.myBoxes.map((e) => e.box.id)).toEqual(['b1', 'b2', 'b3']);
    expect(auth.currentBox?.id).toBe('b1');
  });

  it('fin absente : même message, « à la fin de la période payée »', async () => {
    await monter();
    reponse = box({ box_id: 'b1', statut: 'arrete', fin: null, email: 'envoye' });
    const r = await quitter('b1');
    expect(effacements()).toEqual([]);
    expect(r.notice).toBe('Ton abonnement à Box Une prendra fin à la fin de la période payée. Tu gardes l\'accès à ta box jusqu\'à cette date.');
  });

  it.each<[string, Reponse]>([
    ['409 STOP_FAILED', { status: 409, body: { code: 'STOP_FAILED', box_ids: ['b1'], boxes: [{ box_id: 'b1', code: 'STOP_FAILED' }] } }],
    ['erreur réseau', 'reseau'],
    ['500', { status: 500, body: { error: 'x' } }],
    ['404 NOT_MEMBER', { status: 404, body: { error: 'NOT_MEMBER' } }],
    ['200 sans la box visée', { status: 200, body: { ok: true, boxes: [] } }],
    ['200 avec un échec pour la box', { status: 200, body: { ok: true, boxes: [{ box_id: 'b1', code: 'STOP_FAILED' }] } }],
    ['200 avec un statut inconnu', { status: 200, body: { ok: true, boxes: [{ box_id: 'b1', statut: 'autre', fin: null }] } }],
  ])('%s : rien n’est effacé, message d’erreur', async (_nom, rep) => {
    await monter();
    reponse = rep;
    const r = await quitter('b1');
    expect(effacements()).toEqual([]);
    expect(r).toEqual({ error: ECHEC() });
    expect(auth.myBoxes.map((e) => e.box.id)).toEqual(['b1', 'b2', 'b3']);
  });

  it('R6 : quitter une box NON active efface cette box, la box active reste la même', async () => {
    await monter();
    reponse = box({ box_id: 'b2', statut: 'rien_a_faire', fin: null, email: null });
    await quitter('b2');
    expect(appels[0].body).toEqual({ reason: 'leave_box', box_id: 'b2' });
    expect(effacements()).toEqual([{ table: 'box_members', member_id: 'me', box_id: 'b2' }]);
    expect(auth.currentBox?.id).toBe('b1');
    expect(auth.myBoxes.map((e) => e.box.id)).toEqual(['b1', 'b3']);
  });

  it('R6 : box active b2, quitter b3 (non active) : la box active reste b2', async () => {
    await monter();
    await act(async () => { await auth.switchBox('b2'); });
    reponse = box({ box_id: 'b3', statut: 'rien_a_faire', fin: null, email: null });
    await quitter('b3');
    expect(effacements()).toEqual([{ table: 'box_members', member_id: 'me', box_id: 'b3' }]);
    expect(auth.currentBox?.id).toBe('b2');
    expect(auth.myBoxes.map((e) => e.box.id)).toEqual(['b1', 'b2']);
  });

  it('R6 : sans box précisée, c’est la box active (comportement de l’appel existant)', async () => {
    await monter();
    reponse = box({ box_id: 'b1', statut: 'rien_a_faire', fin: null, email: null });
    await quitter();
    expect(effacements()).toEqual([{ table: 'box_members', member_id: 'me', box_id: 'b1' }]);
  });
});

describe('Supprimer mon compte : la route avant la RPC', () => {
  async function supprimer() {
    let r!: { error: string | null };
    await act(async () => { r = await auth.deleteAccount(); });
    return r;
  }

  it('200 : appel delete_account, puis delete_user_account', async () => {
    await monter();
    reponse = { status: 200, body: { ok: true, boxes: [] } };
    const r = await supprimer();
    expect(appels.map((a) => a.body)).toEqual([{ reason: 'delete_account' }]);
    expect(mockDb.rpcs).toContain('delete_user_account');
    expect(r).toEqual({ error: null });
  });

  it.each<[string, Reponse]>([
    ['409 STOP_FAILED', { status: 409, body: { code: 'STOP_FAILED', box_ids: ['b2'] } }],
    ['erreur réseau', 'reseau'],
    ['500', { status: 500, body: {} }],
    ['401', { status: 401, body: {} }],
  ])('%s : AUCUNE suppression, message d’erreur', async (_nom, rep) => {
    await monter();
    reponse = rep;
    const r = await supprimer();
    expect(mockDb.rpcs).not.toContain('delete_user_account');
    expect(r).toEqual({ error: ECHEC() });
  });
});

describe('textes', () => {
  it('anglais complet, sans mot français', () => {
    const en = i18n.getFixedT('en');
    const textes = [
      en('profile.alerts.leaveScheduledTitle'),
      en('profile.alerts.leaveScheduledMsg', { name: 'Box', date: 'January 2, 2027' }),
      en('profile.alerts.leaveScheduledMsgNoDate', { name: 'Box' }),
      en('profile.alerts.stopSubscriptionFailed'),
    ];
    expect(textes).toEqual([
      'Departure recorded',
      'Your membership at Box will end on January 2, 2027. You keep access to your box until that date.',
      'Your membership at Box will end at the end of the paid period. You keep access to your box until then.',
      "We couldn't stop your membership right now. Please try again later or contact your box.",
    ]);
    for (const t of textes) expect(t).not.toMatch(/[àâçéèêëîïôûùü]|abonnement|période/i);
  });
});
