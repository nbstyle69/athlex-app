/**
 * Badge de messages non lus.
 * 4.2 : le comptage vient de `group_messages` + `box_messages` (la table
 * `messages` n'est plus alimentée).
 * #703 : le point de départ est la dernière lecture gardée en base
 * (`message_read_markers`, écrite par `mark_messages_seen`), qui survit à la
 * purge du cache à la déconnexion ; à défaut le cache, puis `joined_at`,
 * sinon 0 non lu.
 */

const mockStore = new Map<string, string>();
const mockGetItem = jest.fn(async (k: string) => mockStore.get(k) ?? null);
const mockSetItem = jest.fn(async (k: string, v: string) => { mockStore.set(k, v); });

jest.mock('@react-native-async-storage/async-storage', () => ({
  __esModule: true,
  default: {
    getItem: (k: string) => mockGetItem(k),
    setItem: (k: string, v: string) => mockSetItem(k, v),
  },
}));

const mockCaptureError = jest.fn();
jest.mock('../lib/sentry', () => ({ captureError: (...a: unknown[]) => mockCaptureError(...a) }));

/** Fausse base : une box, un utilisateur, des messages datés. */
const db = {
  marker: null as string | null,          // message_read_markers.last_seen_at
  joinedAt: null as string | null,        // box_members.joined_at (null = pas de ligne)
  groups: [] as string[],
  groupMessages: [] as { created_at: string; sender_id: string }[],
  boxMessages: [] as { sent_at: string }[],
  rpcFails: false,
  rpcCalls: 0,
};
const NOW = '2026-12-16T12:00:00.000Z';
const calls: { table: string; filters: string[] }[] = [];

function makeBuilder(table: string) {
  const filters: string[] = [];
  calls.push({ table, filters });
  let since: string | null = null;
  let notSender: string | null = null;
  const result = () => {
    const after = (d: string) => since === null || Date.parse(d) > Date.parse(since);
    switch (table) {
      case 'message_read_markers':
        return { data: db.marker ? { last_seen_at: db.marker } : null, error: null };
      case 'box_members':
        return { data: db.joinedAt ? { joined_at: db.joinedAt } : null, error: null };
      case 'message_groups':
        return { data: db.groups.map(id => ({ id })), error: null };
      case 'group_messages':
        return { count: db.groupMessages.filter(m => after(m.created_at) && m.sender_id !== notSender).length, error: null };
      case 'box_messages':
        return { count: db.boxMessages.filter(m => after(m.sent_at)).length, error: null };
      default:
        throw new Error(`table inattendue ${table}`);
    }
  };
  const builder = {
    select: () => builder,
    eq: (col: string, val: string) => { filters.push(`eq:${col}=${val}`); return builder; },
    neq: (col: string, val: string) => { filters.push(`neq:${col}=${val}`); notSender = val; return builder; },
    is: (col: string, val: null) => { filters.push(`is:${col}=${String(val)}`); return builder; },
    in: (col: string, vals: string[]) => { filters.push(`in:${col}=${vals.join(',')}`); return builder; },
    or: (expr: string) => { filters.push(`or:${expr}`); return builder; },
    gt: (col: string, val: string) => { filters.push(`gt:${col}=${val}`); since = val; return builder; },
    contains: (col: string, vals: string[]) => { filters.push(`contains:${col}=${vals.join(',')}`); return builder; },
    maybeSingle: () => Promise.resolve(result()),
    then: (resolve: (r: unknown) => unknown) => Promise.resolve(result()).then(resolve),
  };
  return builder;
}

/** mark_messages_seen : GREATEST(marqueur, now()) comme en base. */
async function mockRpc(fn: string, args: { p_box_id: string }) {
  db.rpcCalls += 1;
  if (fn !== 'mark_messages_seen' || args.p_box_id !== 'b1') throw new Error('appel inattendu');
  if (db.rpcFails) return { data: null, error: { message: 'Network request failed' } };
  if (!db.marker || Date.parse(NOW) > Date.parse(db.marker)) db.marker = NOW;
  return { data: db.marker, error: null };
}

jest.mock('../lib/supabase', () => ({
  supabase: {
    from: (table: string) => makeBuilder(table),
    rpc: (fn: string, args: { p_box_id: string }) => mockRpc(fn, args),
  },
}));

import {
  countUnreadMessages, lastSeenMessagesKey, markMessagesSeen, recordMessagesRead, subscribeMessagesSeen,
} from '../lib/unreadMessages';
import { isPurgedAtSignOut } from '../lib/storageKeys';

/** Déconnexion : même règle que AuthContext (storageKeys inchangé). */
function signOutPurge() {
  [...mockStore.keys()].filter(isPurgedAtSignOut).forEach(k => mockStore.delete(k));
}

beforeEach(() => {
  jest.useFakeTimers({ now: Date.parse(NOW), doNotFake: ['nextTick', 'setImmediate', 'queueMicrotask'] });
  calls.length = 0;
  mockStore.clear();
  mockGetItem.mockClear();
  mockSetItem.mockClear();
  mockCaptureError.mockClear();
  Object.assign(db, {
    marker: null, joinedAt: '2026-01-01T00:00:00.000Z', groups: [], groupMessages: [], boxMessages: [],
    rpcFails: false, rpcCalls: 0,
  });
});

afterEach(() => { jest.useRealTimers(); });

describe('countUnreadMessages', () => {
  it('compte un nouveau message de groupe posté par un co-membre', async () => {
    db.groups = ['g1'];
    db.marker = '2026-03-01T00:00:00.000Z';
    db.groupMessages = [{ created_at: '2026-03-02T00:00:00.000Z', sender_id: 'u2' }];

    expect(await countUnreadMessages('u1', 'b1')).toBe(1);
    expect(calls.find(c => c.table === 'group_messages')?.filters).toEqual(expect.arrayContaining([
      'in:group_id=g1', 'neq:sender_id=u1', 'gt:created_at=2026-03-01T00:00:00.000Z',
    ]));
    expect(calls.find(c => c.table === 'message_read_markers')?.filters).toEqual(['eq:user_id=u1', 'eq:box_id=b1']);
  });

  it('additionne les annonces box destinées au membre', async () => {
    db.groups = ['g1', 'g2'];
    db.groupMessages = [
      { created_at: '2026-02-01T00:00:00.000Z', sender_id: 'u2' },
      { created_at: '2026-02-02T00:00:00.000Z', sender_id: 'u3' },
    ];
    db.boxMessages = [1, 2, 3].map(d => ({ sent_at: `2026-02-0${d}T00:00:00.000Z` }));

    expect(await countUnreadMessages('u1', 'b1')).toBe(5);
    expect(calls.find(c => c.table === 'box_messages')?.filters).toContain('or:target_group_id.is.null,target_group_id.in.(g1,g2)');
  });

  it('sans groupe, ne compte que les annonces adressées à tous', async () => {
    db.boxMessages = [{ sent_at: '2026-02-01T00:00:00.000Z' }];

    expect(await countUnreadMessages('u1', 'b1')).toBe(1);
    expect(calls.some(c => c.table === 'group_messages')).toBe(false);
    expect(calls.find(c => c.table === 'box_messages')?.filters).toContain('is:target_group_id=null');
  });

  it('#703 : marqueur en base + cache purgé (reconnexion) → l’historique n’est pas recompté', async () => {
    db.groups = ['g1'];
    db.groupMessages = [
      { created_at: '2026-06-01T00:00:00.000Z', sender_id: 'u2' },
      { created_at: '2026-06-02T00:00:00.000Z', sender_id: 'u3' },
    ];
    db.boxMessages = [{ sent_at: '2026-06-03T00:00:00.000Z' }];

    await recordMessagesRead('u1', 'b1');
    expect(mockStore.get(lastSeenMessagesKey('u1', 'b1'))).toBe(NOW);
    signOutPurge();
    expect(mockStore.has(lastSeenMessagesKey('u1', 'b1'))).toBe(false);

    expect(await countUnreadMessages('u1', 'b1')).toBe(0);
  });

  it('#703 : ni marqueur ni cache → comptage depuis box_members.joined_at', async () => {
    db.joinedAt = '2026-06-01T00:00:00.000Z';
    db.boxMessages = [
      { sent_at: '2026-05-01T00:00:00.000Z' }, // avant l'arrivée : jamais compté
      { sent_at: '2026-06-02T00:00:00.000Z' },
    ];

    expect(await countUnreadMessages('u1', 'b1')).toBe(1);
    expect(calls.find(c => c.table === 'box_members')?.filters).toEqual(['eq:box_id=b1', 'eq:member_id=u1']);
  });

  it('#703 : gérant principal sans ligne box_members → RPC acceptée, badge à 0 après reconnexion', async () => {
    db.joinedAt = null;
    db.boxMessages = [{ sent_at: '2026-01-01T00:00:00.000Z' }, { sent_at: '2026-12-01T00:00:00.000Z' }];

    // Avant toute lecture : 0 non lu, jamais tout l'historique.
    expect(await countUnreadMessages('owner', 'b1')).toBe(0);

    const seen = jest.fn();
    const unsubscribe = subscribeMessagesSeen(seen);
    await recordMessagesRead('owner', 'b1');
    unsubscribe();
    expect(db.rpcCalls).toBe(1);
    expect(db.marker).toBe(NOW);
    expect(seen).toHaveBeenCalledTimes(1);
    expect(mockCaptureError).not.toHaveBeenCalled();

    signOutPurge();
    expect(await countUnreadMessages('owner', 'b1')).toBe(0);
  });

  it('#703 : échec de la RPC → pas de plantage, badge à 0, nouvel essai à l’ouverture suivante', async () => {
    db.groups = ['g1'];
    db.marker = '2026-06-01T00:00:00.000Z';
    db.groupMessages = [{ created_at: '2026-06-02T00:00:00.000Z', sender_id: 'u2' }];
    db.rpcFails = true;

    const seen = jest.fn();
    const unsubscribe = subscribeMessagesSeen(seen);
    await expect(recordMessagesRead('u1', 'b1')).resolves.toBeUndefined();
    unsubscribe();

    expect(seen).toHaveBeenCalledTimes(1);
    expect(mockStore.get(lastSeenMessagesKey('u1', 'b1'))).toBe(NOW);
    // Le rafraîchissement suivant du badge reste à 0 : le cache plus récent l'emporte sur le marqueur.
    expect(await countUnreadMessages('u1', 'b1')).toBe(0);
    // Erreur signalée sans identifiant d'utilisateur ni de box.
    expect(mockCaptureError).toHaveBeenCalledWith(expect.anything(), { action: 'recordMessagesRead' });

    db.rpcFails = false;
    await recordMessagesRead('u1', 'b1');
    expect(db.rpcCalls).toBe(2);
    expect(db.marker).toBe(NOW);
  });

  it('#703 : message posté après la lecture → compté', async () => {
    db.groups = ['g1'];
    db.groupMessages = [{ created_at: '2026-06-01T00:00:00.000Z', sender_id: 'u2' }];
    await recordMessagesRead('u1', 'b1');
    signOutPurge();
    expect(await countUnreadMessages('u1', 'b1')).toBe(0);

    db.groupMessages.push({ created_at: '2026-12-16T12:05:00.000Z', sender_id: 'u2' });
    expect(await countUnreadMessages('u1', 'b1')).toBe(1);
  });
});

describe('markMessagesSeen', () => {
  it('notifie les abonnés puis les libère au désabonnement', () => {
    const listener = jest.fn();
    const unsubscribe = subscribeMessagesSeen(listener);
    markMessagesSeen();
    expect(listener).toHaveBeenCalledTimes(1);
    unsubscribe();
    markMessagesSeen();
    expect(listener).toHaveBeenCalledTimes(1);
  });
});
