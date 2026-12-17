import AsyncStorage from '@react-native-async-storage/async-storage';

// ── Supabase chainable mock ────────────────────────────────────────────────────
const makeChain = (overrides: Record<string, any> = {}) => {
  const chain: any = {};
  chain.select   = jest.fn(() => chain);
  chain.insert   = jest.fn().mockResolvedValue({ data: null, error: null });
  chain.update   = jest.fn(() => chain);
  chain.delete   = jest.fn(() => chain);
  chain.eq       = jest.fn(() => chain);
  chain.neq      = jest.fn(() => chain);
  chain.in       = jest.fn(() => chain);
  chain.order    = jest.fn(() => chain);
  chain.single   = jest.fn().mockResolvedValue({
    data: { title: 'Badge Test', icon: '🏅', description: 'Test description' },
  });
  chain.maybySingle = jest.fn().mockResolvedValue({ data: null });
  chain.maybeSingle = jest.fn().mockResolvedValue({ data: null });
  Object.assign(chain, overrides);
  return chain;
};

jest.mock('../lib/supabase', () => ({
  supabase: {
    from: jest.fn(() => makeChain()),
    rpc: jest.fn().mockResolvedValue({ data: null, error: null }),
    auth: {
      // Par défaut : session d'un tiers (chemin owner). Les tests du chemin
      // athlète repositionnent l'identifiant sur celui du porteur du badge.
      getSession: jest.fn().mockResolvedValue({ data: { session: { user: { id: 'owner-1' } } } }),
    },
  },
}));

jest.mock('../lib/haptics', () => ({
  hapticHeavy:     jest.fn(),
  hapticLight:     jest.fn(),
  hapticMedium:    jest.fn(),
  hapticSuccess:   jest.fn(),
  hapticError:     jest.fn(),
  hapticSelection: jest.fn(),
}));

jest.mock('../lib/sentry', () => ({
  captureError:      jest.fn(),
  setUserContext:    jest.fn(),
  clearUserContext:  jest.fn(),
}));

import {
  isBadgeUnobtainable,
  getStreak,
  announceUnseenBadges,
  EMPTY_STREAK,
  readBadgeQueue,
  clearBadgeQueue,
  checkAndAwardBadges,
  getBadgesCatalog,
  getEarnedBadges,
  movementBadgesCrossed,
  badgePrefixFor,
  logMovementReps,
  type BadgeQueueItem,
} from '../services/gamification';

// ── readBadgeQueue / clearBadgeQueue ──────────────────────────────────────────

describe('readBadgeQueue', () => {
  beforeEach(() => {
    (AsyncStorage.clear as jest.Mock).mockClear();
    (AsyncStorage.getItem as jest.Mock).mockReset();
    (AsyncStorage.setItem as jest.Mock).mockReset();
    (AsyncStorage.removeItem as jest.Mock).mockReset();
  });

  it('returns empty array when key does not exist', async () => {
    (AsyncStorage.getItem as jest.Mock).mockResolvedValueOnce(null);
    const result = await readBadgeQueue('user-1');
    expect(result).toEqual([]);
  });

  it('returns parsed array when key exists', async () => {
    const items: BadgeQueueItem[] = [
      { badge_key: 'first_score', title: 'First Score', icon: '🏅', description: 'Submit your first score' },
    ];
    (AsyncStorage.getItem as jest.Mock).mockResolvedValueOnce(JSON.stringify(items));
    const result = await readBadgeQueue('user-1');
    expect(result).toHaveLength(1);
    expect(result[0].badge_key).toBe('first_score');
  });

  it('returns empty array on malformed JSON', async () => {
    (AsyncStorage.getItem as jest.Mock).mockRejectedValueOnce(new Error('parse error'));
    const result = await readBadgeQueue('user-1');
    expect(result).toEqual([]);
  });

  it('uses correct storage key per userId', async () => {
    (AsyncStorage.getItem as jest.Mock).mockResolvedValueOnce(null);
    await readBadgeQueue('user-abc');
    expect(AsyncStorage.getItem).toHaveBeenCalledWith('@athlex:badge_queue_user-abc');
  });

  it('returns multiple badges from queue', async () => {
    const items: BadgeQueueItem[] = [
      { badge_key: 'first_score', title: 'First Score', icon: '🏅', description: '' },
      { badge_key: 'wod_gen_100', title: 'Generator', icon: '⚙️', description: '' },
    ];
    (AsyncStorage.getItem as jest.Mock).mockResolvedValueOnce(JSON.stringify(items));
    const result = await readBadgeQueue('user-1');
    expect(result).toHaveLength(2);
    expect(result[1].badge_key).toBe('wod_gen_100');
  });
});

describe('clearBadgeQueue', () => {
  it('calls removeItem with correct key', async () => {
    (AsyncStorage.removeItem as jest.Mock).mockResolvedValueOnce(undefined);
    await clearBadgeQueue('user-42');
    expect(AsyncStorage.removeItem).toHaveBeenCalledWith('@athlex:badge_queue_user-42');
  });

  it('does not throw on error', async () => {
    (AsyncStorage.removeItem as jest.Mock).mockRejectedValueOnce(new Error('storage error'));
    await expect(clearBadgeQueue('user-1')).resolves.not.toThrow();
  });
});

// ── checkAndAwardBadges ───────────────────────────────────────────────────────

describe('checkAndAwardBadges', () => {
  const { supabase } = require('../lib/supabase');

  beforeEach(() => {
    jest.clearAllMocks();
    supabase.from.mockImplementation(() => makeChain());
  });

  it('returns empty array when no conditions met', async () => {
    const result = await checkAndAwardBadges('user-1', {
      total_scores_submitted: 0,
      total_wods_generated: 0,
      total_timer_sessions: 0,
    });
    expect(result).toEqual([]);
  });

  it('awards first_score when total_scores_submitted >= 1', async () => {
    const result = await checkAndAwardBadges('user-1', { total_scores_submitted: 1 });
    expect(result).toContain('first_score');
  });

  it('awards wod_gen_100 when total_wods_generated >= 100', async () => {
    const result = await checkAndAwardBadges('user-1', { total_wods_generated: 100 });
    expect(result).toContain('wod_gen_100');
  });

  it('awards timer_50 when total_timer_sessions >= 50', async () => {
    const result = await checkAndAwardBadges('user-1', { total_timer_sessions: 50 });
    expect(result).toContain('timer_50');
  });

  it('awards chatty_50 when total_messages_sent >= 50', async () => {
    const result = await checkAndAwardBadges('user-1', { total_messages_sent: 50 });
    expect(result).toContain('chatty_50');
  });

  it('awards social_5 when total_friends >= 5', async () => {
    const result = await checkAndAwardBadges('user-1', { total_friends: 5 });
    expect(result).toContain('social_5');
  });

  it('awards veteran_10 when total_tournaments >= 10', async () => {
    const result = await checkAndAwardBadges('user-1', { total_tournaments: 10 });
    expect(result).toContain('veteran_10');
  });

  it('awards first_win when total_tournament_wins >= 1', async () => {
    const result = await checkAndAwardBadges('user-1', { total_tournament_wins: 1 });
    expect(result).toContain('first_win');
  });

  it('awards champion_5 when total_tournament_wins >= 5', async () => {
    const result = await checkAndAwardBadges('user-1', { total_tournament_wins: 5 });
    expect(result).toContain('champion_5');
  });

  it('awards both first_win and champion_5 when wins >= 5', async () => {
    const result = await checkAndAwardBadges('user-1', { total_tournament_wins: 5 });
    expect(result).toContain('first_win');
    expect(result).toContain('champion_5');
  });

  it('awards ELO level badges at correct thresholds', async () => {
    const result1 = await checkAndAwardBadges('user-1', { elo: 1001 });
    expect(result1).toContain('level_inter');

    const result2 = await checkAndAwardBadges('user-2', { elo: 1200 });
    expect(result2).toContain('level_rx');

    const result3 = await checkAndAwardBadges('user-3', { elo: 1600 });
    expect(result3).toContain('level_elite');
  });

  it('does not award ELO badge below threshold', async () => {
    const result = await checkAndAwardBadges('user-1', { elo: 999 });
    expect(result).not.toContain('level_inter');
  });

  it('does not award badge if already earned (maybeSingle returns existing data)', async () => {
    supabase.from.mockImplementation(() =>
      makeChain({ maybeSingle: jest.fn().mockResolvedValue({ data: { id: 'existing-badge' } }) }),
    );
    const result = await checkAndAwardBadges('user-1', { total_scores_submitted: 1 });
    expect(result).not.toContain('first_score');
  });

  it('does not award badge on Supabase insert error', async () => {
    supabase.from.mockImplementation(() =>
      makeChain({ insert: jest.fn().mockResolvedValue({ data: null, error: { message: 'DB error' } }) }),
    );
    const result = await checkAndAwardBadges('user-1', { total_scores_submitted: 1 });
    expect(result).not.toContain('first_score');
  });

  it('awards multiple badges in a single call', async () => {
    const result = await checkAndAwardBadges('user-1', {
      total_scores_submitted: 1,
      total_wods_generated: 100,
      total_friends: 5,
    });
    expect(result).toContain('first_score');
    expect(result).toContain('wod_gen_100');
    expect(result).toContain('social_5');
  });

  it('treats missing counters as 0 (no false positives)', async () => {
    const result = await checkAndAwardBadges('user-1', {});
    expect(result).toEqual([]);
  });
});

// ── Badges sans source d'attribution ──────────────────────────────────────────

describe('isBadgeUnobtainable', () => {
  it('flags the client-counter and tutorial badges', () => {
    ['timer_50', 'wod_gen_100', 'first_step']
      .forEach(k => expect(isBadgeUnobtainable(k)).toBe(true));
  });

  it('leaves every server-verifiable and owner-credited badge visible', () => {
    ['level_scaled', 'level_pro', 'first_score', 'first_win', 'podium',
     'champion_5', 'veteran_10', 'social_5', 'chatty_50', 'mv_thrusters_100']
      .forEach(k => expect(isBadgeUnobtainable(k)).toBe(false));
  });

  // #702 : les badges de régularité sont posés par le serveur (20270177).
  it('shows every streak badge', () => {
    ['streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w']
      .forEach(k => expect(isBadgeUnobtainable(k)).toBe(false));
  });
});

// ── Badges de mouvement crédités par l'owner ──────────────────────────────────

describe('movementBadgesCrossed', () => {
  const { supabase } = require('../lib/supabase');
  const CATALOG = [
    { badge_key: 'mv_thrusters_100',  title: 'Thrusters 100',  icon: '🥉' },
    { badge_key: 'mv_thrusters_500',  title: 'Thrusters 500',  icon: '🥈' },
    { badge_key: 'mv_thrusters_1000', title: 'Thrusters 1000', icon: '🥇' },
    { badge_key: 'mv_ring_mu_50',     title: 'Ring MU 50',     icon: '🥉' },
    { badge_key: 'mv_total_10k',      title: 'Total 10k',      icon: '🏆' },
  ];

  beforeEach(() => {
    supabase.from.mockImplementation(() => makeChain({
      eq: jest.fn().mockResolvedValue({ data: CATALOG, error: null }),
    }));
  });

  it('returns the catalog keys crossed between the two totals', async () => {
    const crossed = await movementBadgesCrossed('thruster', 90, 600);
    expect(crossed.map(b => b.badge_key)).toEqual(['mv_thrusters_100', 'mv_thrusters_500']);
  });

  it('does not re-award a tier already passed', async () => {
    expect(await movementBadgesCrossed('thruster', 600, 700)).toEqual([]);
  });

  it('accepts the plural form written by the back-office', async () => {
    const crossed = await movementBadgesCrossed('thrusters', 0, 150);
    expect(crossed.map(b => b.badge_key)).toEqual(['mv_thrusters_100']);
  });

  it('ignores meta badges and unmapped movements', async () => {
    expect(await movementBadgesCrossed('ring_mu', 0, 99999)).toEqual([]); // non mappé
    const crossed = await movementBadgesCrossed('thruster', 0, 99999);
    expect(crossed.map(b => b.badge_key)).not.toContain('mv_total_10k');
  });
});

// ── Chemin athlète : le serveur décide ────────────────────────────────────────

describe('badge claimed by the athlete themselves', () => {
  const { supabase } = require('../lib/supabase');

  beforeEach(() => {
    supabase.from.mockImplementation(() => makeChain());
    supabase.rpc.mockReset();
    supabase.auth.getSession.mockResolvedValue({ data: { session: { user: { id: 'user-1' } } } });
  });

  afterAll(() => {
    supabase.auth.getSession.mockResolvedValue({ data: { session: { user: { id: 'owner-1' } } } });
  });

  it('goes through claim_badge instead of inserting from the client session', async () => {
    supabase.rpc.mockImplementation(async (fn: string, args: { p_keys?: string[] }) =>
      fn === 'mark_badges_seen' ? { data: args.p_keys, error: null } : { data: { ok: true, awarded: true }, error: null });
    const result = await checkAndAwardBadges('user-1', { total_scores_submitted: 1 });
    expect(supabase.rpc).toHaveBeenCalledWith('claim_badge', { p_badge_key: 'first_score' });
    expect(result).toContain('first_score');
  });

  it('does not report a badge the server refused', async () => {
    supabase.rpc.mockResolvedValue({
      data: { ok: false, awarded: false, reason: 'condition_non_remplie' }, error: null,
    });
    const result = await checkAndAwardBadges('user-1', { total_scores_submitted: 1 });
    expect(result).not.toContain('first_score');
  });

  it('does not report a badge on RPC error', async () => {
    supabase.rpc.mockResolvedValue({ data: null, error: { message: 'permission denied' } });
    const result = await checkAndAwardBadges('user-1', { total_scores_submitted: 1 });
    expect(result).not.toContain('first_score');
  });
});

// ── getBadgesCatalog / getEarnedBadges ────────────────────────────────────────

describe('getBadgesCatalog', () => {
  const { supabase } = require('../lib/supabase');

  beforeEach(() => jest.clearAllMocks());

  it('returns badges from Supabase', async () => {
    const mockBadges = [
      { badge_key: 'first_score', title: 'First Score', icon: '🏅', description: '', category: 'training', sort_order: 1 },
    ];
    supabase.from.mockImplementation(() =>
      makeChain({ order: jest.fn().mockResolvedValue({ data: mockBadges }) }),
    );
    const result = await getBadgesCatalog();
    expect(result).toEqual(mockBadges);
  });

  it('returns empty array when Supabase returns null', async () => {
    supabase.from.mockImplementation(() =>
      makeChain({ order: jest.fn().mockResolvedValue({ data: null }) }),
    );
    const result = await getBadgesCatalog();
    expect(result).toEqual([]);
  });
});

describe('getEarnedBadges', () => {
  const { supabase } = require('../lib/supabase');

  beforeEach(() => jest.clearAllMocks());

  it('returns earned badges for a user', async () => {
    const mockEarned = [{ badge_key: 'first_score', achieved_at: '2026-01-01T00:00:00Z' }];
    supabase.from.mockImplementation(() =>
      makeChain({ eq: jest.fn().mockResolvedValue({ data: mockEarned }) }),
    );
    const result = await getEarnedBadges('user-1');
    expect(result).toHaveLength(1);
    expect(result[0].badge_key).toBe('first_score');
  });

  it('returns empty array when user has no badges', async () => {
    supabase.from.mockImplementation(() =>
      makeChain({ eq: jest.fn().mockResolvedValue({ data: null }) }),
    );
    const result = await getEarnedBadges('user-1');
    expect(result).toEqual([]);
  });
});

// ── Compteurs par unité (reps · m · cal) ──────────────────────────────────────

describe('badgePrefixFor', () => {
  it('sépare les paliers calories et mètres des mouvements cardio', () => {
    expect(badgePrefixFor('row', 'cal')).toBe('mv_row');
    expect(badgePrefixFor('row', 'm')).toBe('mv_row_m');
    expect(badgePrefixFor('bike', 'cal')).toBe('mv_bike');
    expect(badgePrefixFor('bike', 'm')).toBe('mv_bike_m');
    expect(badgePrefixFor('ski_erg', 'cal')).toBe('mv_ski');
    expect(badgePrefixFor('ski_erg', 'm')).toBe('mv_ski_m');
    expect(badgePrefixFor('run', 'm')).toBe('mv_run');
  });

  it('une rep de cardio ou des calories de thruster ne donnent rien', () => {
    expect(badgePrefixFor('row', 'reps')).toBeUndefined();
    expect(badgePrefixFor('row')).toBeUndefined();
    expect(badgePrefixFor('run', 'cal')).toBeUndefined();
    expect(badgePrefixFor('thruster', 'cal')).toBeUndefined();
    expect(badgePrefixFor('thruster')).toBe('mv_thrusters');
  });
});

describe('movementBadgesCrossed par unité', () => {
  const { supabase } = require('../lib/supabase');
  const CATALOG = [
    { badge_key: 'mv_row_500',    title: 'Rameur 500',  icon: '🥉' },
    { badge_key: 'mv_row_m_10000', title: 'Rameur 10K', icon: '🥉' },
    { badge_key: 'mv_row_m_42195', title: 'Rameur Marathon', icon: '🥈' },
  ];
  beforeEach(() => {
    supabase.from.mockImplementation(() => makeChain({
      eq: jest.fn().mockResolvedValue({ data: CATALOG, error: null }),
    }));
  });

  it('les calories franchissent les paliers historiques, les mètres les nouveaux', async () => {
    expect((await movementBadgesCrossed('row', 0, 600, 'cal')).map(b => b.badge_key)).toEqual(['mv_row_500']);
    expect((await movementBadgesCrossed('row', 9000, 50000, 'm')).map(b => b.badge_key)).toEqual(['mv_row_m_10000', 'mv_row_m_42195']);
    expect(await movementBadgesCrossed('row', 0, 99999)).toEqual([]);
  });
});

describe('logMovementReps par unité', () => {
  const { supabase } = require('../lib/supabase');
  const STATS = [
    { movement: 'row',      unit: 'cal',  total_reps: 600 },
    { movement: 'row',      unit: 'm',    total_reps: 12000 },
    { movement: 'thruster', unit: 'reps', total_reps: 150 },
  ];
  const CATALOG = [
    { badge_key: 'mv_row_500' }, { badge_key: 'mv_row_m_10000' }, { badge_key: 'mv_thrusters_100' },
  ];
  let inserted: any[] = [];
  let awarded: string[] = [];

  beforeEach(() => {
    inserted = []; awarded = [];
    supabase.rpc.mockReset();
    supabase.rpc.mockResolvedValue({ data: null, error: null });
    supabase.auth.getSession.mockResolvedValue({ data: { session: { user: { id: 'owner-1' } } } });
    supabase.from.mockImplementation((table: string) => {
      if (table === 'movement_logs') return makeChain({ insert: jest.fn(async (rows: any[]) => { inserted = rows; return { data: null, error: null }; }) });
      if (table === 'user_movement_stats') return makeChain({ eq: jest.fn().mockResolvedValue({ data: STATS, error: null }) });
      if (table === 'badges_catalog') return makeChain({ eq: jest.fn().mockResolvedValue({ data: CATALOG, error: null }) });
      if (table === 'athlete_badges') return makeChain({ insert: jest.fn(async (row: any) => { awarded.push(row.badge_key); return { data: null, error: null }; }) });
      return makeChain();
    });
  });

  it('journalise et incrémente avec l’unité, reps par défaut', async () => {
    await logMovementReps('user-1', [
      { name: 'Row', reps: 20, unit: 'cal' },
      { name: 'Row', reps: 1000, unit: 'm' },
      { name: 'Thrusters', reps: 10, weight_kg: 43 },
    ], 'wod', 'wod-1');

    expect(inserted.map(r => [r.movement, r.unit, r.total_reps])).toEqual([
      ['row', 'cal', 20], ['row', 'm', 1000], ['thruster', 'reps', 10],
    ]);
    const rpcUnits = supabase.rpc.mock.calls
      .filter((c: any[]) => c[0] === 'increment_movement_stats')
      .map((c: any[]) => [c[1].p_movement, c[1].p_unit, c[1].p_reps]);
    expect(rpcUnits).toEqual([['row', 'cal', 20], ['row', 'm', 1000], ['thruster', 'reps', 10]]);
  });

  it('attribue les paliers par unité et garde les méta-badges sur les reps seuls', async () => {
    await logMovementReps('user-1', [{ name: 'Row', reps: 20, unit: 'cal' }]);
    expect(awarded.sort()).toEqual(['mv_row_500', 'mv_row_m_10000', 'mv_thrusters_100']);
    // 12 600 « reps » de Row en cal + m n'atteignent pas mv_total_10k : seules les 150 reps comptent.
    expect(awarded).not.toContain('mv_total_10k');
  });
});

// ── #702 : la semaine lue au serveur ──────────────────────────────────────────

describe('getStreak (my_session_week)', () => {
  const { supabase } = require('../lib/supabase');

  beforeEach(() => {
    jest.clearAllMocks();
    supabase.from.mockImplementation(() => makeChain());
  });

  it('maps the server week and never reads athlete_streaks', async () => {
    supabase.rpc.mockResolvedValue({ data: { seuil: 2, seances_semaine: 1, serie_en_cours: 4, meilleure_serie: 6 }, error: null });
    expect(await getStreak()).toEqual({ current_streak: 4, longest_streak: 6, week_session_count: 1, max_sessions_per_week: 2 });
    expect(supabase.rpc).toHaveBeenCalledWith('my_session_week');
    expect(supabase.from).not.toHaveBeenCalledWith('athlete_streaks');
  });

  it('always gives a number of sessions to reach (no « ∞ »), even when the call fails', async () => {
    supabase.rpc.mockResolvedValue({ data: null, error: { message: 'réseau' } });
    const s = await getStreak();
    expect(s).toEqual(EMPTY_STREAK);
    expect(s.max_sessions_per_week).toBe(3);
  });
});

// ── #702 : alerte « badge obtenu » sur les badges non vus ─────────────────────

describe('alerte badge obtenu (seen_at)', () => {
  const { supabase } = require('../lib/supabase');
  const Notifications = require('expo-notifications');
  // Faux serveur : badges de l'athlète et leur seen_at ; mark_badges_seen ne
  // rend que ce qu'il marque vraiment (non vus de l'appelant).
  let badges: { badge_key: string; seen_at: string | null }[];
  let store: Record<string, string>;
  let claimAwarded: boolean;

  const announced = () => (Notifications.scheduleNotificationAsync as jest.Mock).mock.calls.map(c => c[0].content.data.badgeKey);
  const queued = () => JSON.parse(store['@athlex:badge_queue_user-1'] ?? '[]').map((b: BadgeQueueItem) => b.badge_key);
  const markCalls = () => (supabase.rpc as jest.Mock).mock.calls.filter(c => c[0] === 'mark_badges_seen').map(c => c[1].p_keys);

  beforeEach(() => {
    jest.clearAllMocks();
    store = {};
    claimAwarded = true;
    badges = [{ badge_key: 'streak_1w', seen_at: null }, { badge_key: 'streak_3w', seen_at: null }, { badge_key: 'first_win', seen_at: '2026-12-01T10:00:00Z' }];
    (AsyncStorage.getItem as jest.Mock).mockImplementation(async (k: string) => store[k] ?? null);
    (AsyncStorage.setItem as jest.Mock).mockImplementation(async (k: string, v: string) => { store[k] = v; });
    supabase.auth.getSession.mockResolvedValue({ data: { session: { user: { id: 'user-1' } } } });
    supabase.from.mockImplementation((table: string) => makeChain(table === 'athlete_badges' ? {
      is: jest.fn((col: string, val: null) => Promise.resolve({
        data: col === 'seen_at' && val === null ? badges.filter(b => b.seen_at === null).map(b => ({ badge_key: b.badge_key })) : [],
        error: null,
      })),
    } : {}));
    supabase.rpc.mockImplementation(async (fn: string, args: { p_keys?: string[] }) => {
      if (fn === 'mark_badges_seen') {
        const marked = badges.filter(b => b.seen_at === null && (args.p_keys ?? []).includes(b.badge_key));
        marked.forEach(b => { b.seen_at = '2026-12-17T20:00:00Z'; });
        return { data: marked.map(b => b.badge_key).sort(), error: null };
      }
      if (fn === 'claim_badge') {
        if (!claimAwarded) return { data: { ok: true, awarded: false }, error: null };
        badges.push({ badge_key: 'first_score', seen_at: null });
        return { data: { ok: true, awarded: true }, error: null };
      }
      return { data: null, error: null };
    });
  });

  afterAll(() => {
    supabase.auth.getSession.mockResolvedValue({ data: { session: { user: { id: 'owner-1' } } } });
  });

  it('announces each unseen badge once (window queue + local notification), then marks them seen', async () => {
    expect(await announceUnseenBadges('user-1')).toEqual(['streak_1w', 'streak_3w']);
    expect(markCalls()).toEqual([['streak_1w', 'streak_3w']]);
    expect(announced()).toEqual(['streak_1w', 'streak_3w']);
    expect(queued()).toEqual(['streak_1w', 'streak_3w']);
    expect(badges.every(b => b.seen_at !== null)).toBe(true);
  });

  it('never alerts twice: a second pass (foreground, Home again) finds nothing', async () => {
    await announceUnseenBadges('user-1');
    expect(await announceUnseenBadges('user-1')).toEqual([]);
    expect(announced()).toEqual(['streak_1w', 'streak_3w']);
    expect(markCalls()).toHaveLength(1);
  });

  it('does not alert for a badge already seen', async () => {
    badges = [{ badge_key: 'first_win', seen_at: '2026-12-01T10:00:00Z' }];
    expect(await announceUnseenBadges('user-1')).toEqual([]);
    expect(announced()).toEqual([]);
    expect(markCalls()).toEqual([]);
  });

  it('only alerts for the badges the server actually marked (another device got the rest)', async () => {
    const realRpc = supabase.rpc.getMockImplementation();
    supabase.rpc.mockImplementation(async (fn: string, args: { p_keys?: string[] }) => {
      if (fn === 'mark_badges_seen') badges[0].seen_at = '2026-12-17T19:59:00Z'; // marqué ailleurs entre-temps
      return realRpc(fn, args);
    });
    expect(await announceUnseenBadges('user-1')).toEqual(['streak_3w']);
    expect(announced()).toEqual(['streak_3w']);
  });

  it('does not alert when mark_badges_seen fails (the badge stays unseen for the next pass)', async () => {
    supabase.rpc.mockResolvedValue({ data: null, error: { message: 'réseau' } });
    expect(await announceUnseenBadges('user-1')).toEqual([]);
    expect(announced()).toEqual([]);
    expect(badges.filter(b => b.seen_at === null)).toHaveLength(2);
  });

  it('claim_badge → awarded marks the badge seen and alerts once; the unseen pass does not repeat it', async () => {
    badges = [];
    const result = await checkAndAwardBadges('user-1', { total_scores_submitted: 1 });
    expect(result).toEqual(['first_score']);
    expect(markCalls()).toEqual([['first_score']]);
    expect(announced()).toEqual(['first_score']);
    expect(await announceUnseenBadges('user-1')).toEqual([]);
    expect(announced()).toEqual(['first_score']);
  });

  it('claim_badge → awarded but already marked elsewhere: no second alert', async () => {
    badges = [];
    const realRpc = supabase.rpc.getMockImplementation();
    supabase.rpc.mockImplementation(async (fn: string, args: { p_keys?: string[] }) => {
      const r = await realRpc(fn, args);
      if (fn === 'claim_badge') badges.forEach(b => { b.seen_at = '2026-12-17T19:59:00Z'; });
      return r;
    });
    expect(await checkAndAwardBadges('user-1', { total_scores_submitted: 1 })).toEqual(['first_score']);
    expect(announced()).toEqual([]);
  });
});
