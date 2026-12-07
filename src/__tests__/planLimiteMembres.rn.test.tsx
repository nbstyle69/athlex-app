/**
 * #482 lot 6b : écran Membres du gérant, refus PLAN_LIMITE de la base (déclencheur
 * trg_box_members_plan, 20270168) sur une box pleine. Vrai react-native, client Supabase
 * simulé : aucune base, aucune box réelle.
 *   - repasser un coach en athlète, réactiver un athlète → limite d'athlètes du plan ;
 *   - passer un athlète coach (limite de coachs) → texte générique, inchangé ;
 *   - un autre refus de réactivation garde son texte.
 */
import React from 'react';
import { Alert, Text, TouchableOpacity } from 'react-native';
import TestRenderer, { act, ReactTestInstance } from 'react-test-renderer';
import { lightTheme as mockTheme } from '../theme/palette';
import i18n from '../i18n';
import BOMembersScreen from '../screens/backoffice/BOMembersScreen';

type Row = { id: string; box_id: string; member_id: string; joined_at: string; status: string; role: string; profile: { username: string; level: string; elo: number } };
const row = (id: string, role: string, status = 'active'): Row => ({
  id: `r-${id}`, box_id: 'box-1', member_id: id, joined_at: '2026-01-01T00:00:00Z', status, role,
  profile: { username: `user-${id}`, level: 'rx', elo: 1000 },
});

let mockRows: Row[] = [];
let mockWriteResult: { data: unknown; error: unknown } = { data: [{ id: 'x' }], error: null };
const mockWrites: Record<string, unknown>[] = [];

jest.mock('../context/AuthContext', () => {
  const user = { id: 'P' };
  const box = { id: 'box-1', owner_id: 'P' };
  return { useAuth: () => ({ user, currentBox: box }) };
});
jest.mock('../context/ThemeContext', () => ({ useTheme: () => ({ theme: mockTheme }) }));
jest.mock('../lib/sentry', () => ({ captureError: jest.fn() }));
jest.mock('../components/glass/GlassBackground', () => () => null);
jest.mock('expo-blur', () => ({ BlurView: 'BlurView' }));
jest.mock('../lib/supabase', () => {
  function from(table: string) {
    const q: Record<string, unknown> = {};
    let update: Record<string, unknown> | null = null;
    for (const m of ['select', 'eq', 'limit', 'order']) q[m] = () => q;
    q.update = (v: Record<string, unknown>) => { update = v; mockWrites.push(v); return q; };
    q.then = (res: (v: unknown) => unknown, rej: (e: unknown) => unknown) => Promise.resolve(
      update ? mockWriteResult : { data: table === 'box_members' ? mockRows : [], error: null },
    ).then(res, rej);
    return q;
  }
  return {
    supabase: {
      from,
      rpc: async (name: string) => {
        if (name === 'reactivate_box_member') { mockWrites.push({ rpc: name }); return mockWriteResult; }
        return { data: [], error: null };
      },
    },
  };
});

const texts = (root: ReactTestInstance) => root.findAllByType(Text).map(n => {
  const c = n.props.children;
  return Array.isArray(c) ? c.join('') : String(c);
});
const byTestID = (r: TestRenderer.ReactTestRenderer, id: string) => r.root.findAllByType(TouchableOpacity).filter(n => n.props.testID === id);

/** Ouvre la fiche, appuie sur l'action puis confirme ; rend le message d'erreur affiché (ou null). */
async function agir(username: string, action: 'members-toggle-coach' | 'members-toggle-status'): Promise<string | null> {
  let r!: TestRenderer.ReactTestRenderer;
  await act(async () => { r = TestRenderer.create(<BOMembersScreen navigation={{ goBack: jest.fn() }} />); });
  const ligne = r.root.findAllByType(TouchableOpacity).find(b => texts(b).includes(username));
  if (!ligne) throw new Error(`ligne ${username} absente`);
  await act(async () => { ligne.props.onPress(); });
  await act(async () => { byTestID(r, action)[0].props.onPress(); });
  const buttons = (Alert.alert as jest.Mock).mock.calls[0][2] as { onPress?: () => Promise<void> }[];
  await act(async () => { await buttons[1].onPress?.(); });
  const erreur = (Alert.alert as jest.Mock).mock.calls[1];
  await act(async () => r.unmount());
  if (!erreur) return null;
  expect(erreur[0]).toBe(i18n.t('common.error'));
  return erreur[1];
}

const refus = (message: string) => ({ data: null, error: { code: '23514', message } });
const PLAN_ATHLETE = 'PLAN_LIMITE: Plan Coach : ta box compte déjà 30 athlètes actifs, la limite de ton plan.';
const PLAN_COACH = 'PLAN_LIMITE: Plan Coach : ta box compte déjà 1 coach(s), gérant compris, la limite de ton plan.';
const REACT = 'REACTIVATION_ABONNEMENT_EN_COURS: Ce membre a encore un abonnement Stripe en cours : arrête-le depuis le Manager avant de le réactiver.';

beforeEach(() => {
  mockRows = [row('P', 'owner'), row('C', 'coach'), row('M', 'member'), row('X', 'member', 'inactive')];
  mockWriteResult = { data: [{ id: 'x' }], error: null };
  mockWrites.length = 0;
  jest.spyOn(Alert, 'alert').mockImplementation(() => {});
});
afterEach(() => jest.restoreAllMocks());
afterAll(async () => { await i18n.changeLanguage('fr'); });

describe.each([
  ['fr', {
    limit: "Ta box a atteint la limite d'athlètes de ton plan. Passe à un plan supérieur depuis le Manager pour en ajouter.",
    generic: 'Une erreur est survenue. Réessaie dans un instant.',
    react: "Ce membre a encore un abonnement en cours : il ne peut pas être réactivé pour l'instant.",
  }],
  ['en', {
    limit: "Your gym has reached your plan's athlete limit. Upgrade your plan in the Manager to add more.",
    generic: 'Something went wrong. Please try again shortly.',
    react: "This member still has an active membership and can't be reactivated yet.",
  }],
] as const)('box pleine (%s)', (lang, attendu) => {
  beforeAll(async () => { await i18n.changeLanguage(lang); });

  it('coach repassé athlète : limite d’athlètes du plan', async () => {
    mockWriteResult = refus(PLAN_ATHLETE);
    expect(await agir('user-C', 'members-toggle-coach')).toBe(attendu.limit);
    expect(mockWrites).toEqual([{ role: 'member' }]);
  });

  it('athlète réactivé : limite d’athlètes du plan', async () => {
    mockWriteResult = refus(PLAN_ATHLETE);
    expect(await agir('user-X', 'members-toggle-status')).toBe(attendu.limit);
    expect(mockWrites).toEqual([{ rpc: 'reactivate_box_member' }]);
  });

  it('athlète passé coach, limite de coachs : texte générique, jamais la limite d’athlètes', async () => {
    mockWriteResult = refus(PLAN_COACH);
    expect(await agir('user-M', 'members-toggle-coach')).toBe(attendu.generic);
    expect(mockWrites).toEqual([{ role: 'coach' }]);
  });

  it('réactivation refusée pour une autre raison : son texte, pas la limite', async () => {
    mockWriteResult = refus(REACT);
    expect(await agir('user-X', 'members-toggle-status')).toBe(attendu.react);
  });

  it('coach repassé athlète, autre refus : texte générique', async () => {
    mockWriteResult = refus("MEMBRE_FACTURATION_RESERVEE: la facturation d'un membre est écrite par le serveur");
    expect(await agir('user-C', 'members-toggle-coach')).toBe(attendu.generic);
  });

  it('écriture acceptée : aucun message', async () => {
    expect(await agir('user-C', 'members-toggle-coach')).toBeNull();
  });
});
