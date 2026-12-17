/**
 * #693 — calendrier des bips d'arrière-plan (notifications locales, chrono sans
 * vidéo). Règle : aucun bip d'arrière-plan à un instant où l'écran ne bipe pas ;
 * durée inconnue → rien au-delà. Fonction pure tirée du moteur (timerEngine).
 */
import type { SeqBlock } from '../navigation';
import { blockDurationSec } from '../utils/wodToTimer';
import { advance, initBlock, type TimerConfig, type TimerState } from '../lib/timerEngine';
import { bgBeepSchedule, bgNativeBeeps, MAX_BG_BEEPS, NATIVE_HORIZON_SEC, type NativeBeep } from '../lib/bgBeepSchedule';

const base: TimerState = {
  timerVal: 0, roundTimeLeft: 0, round: 1, inner: 'work', ywyrWork: 0,
  seqIdx: 0, seqPausing: false, seqPauseLeft: 0, sequenceElapsed: 0, splitPos: { ex: 0, set: 1 },
};
const cfg0: TimerConfig = { timerType: 'for-time', maxTime: 0, rounds: 1, interval: 1, workTime: 0, restTime: 0, blocks: [] };
const blk = (b: Partial<SeqBlock> & Pick<SeqBlock, 'type'>): SeqBlock => ({
  id: 'b', durationMin: 0, emomInterval: 1, emomRounds: 1, workSec: 20, restSec: 10, tabRounds: 1, pauseSec: 0, ...b,
});

/** Transcription de l'ancien scheduleBgBeeps (avant #693), toutes les planifications réussies. */
function ancien(type: TimerConfig['timerType'], p: { maxTime?: number; totalSeconds?: number; rounds?: number; interval?: number; workTime?: number; restTime?: number }): number[] {
  const ids: number[] = [];
  const add = (sec: number) => { if (sec < 1 || ids.length > 58) return; ids.push(Math.round(sec)); };
  const ticks = (at: number) => { add(at - 3); add(at - 2); add(at - 1); };
  const { maxTime = 0, totalSeconds = 0, rounds = 1, interval = 1, workTime = 0, restTime = 0 } = p;
  switch (type) {
    case 'for-time': if (maxTime > 0) { ticks(maxTime); add(maxTime); } break;
    case 'amrap': ticks(totalSeconds); add(totalSeconds); break;
    case 'emom': for (let r = 1; r <= rounds && ids.length < 55; r++) { const t = r * interval * 60; ticks(t); add(t); } break;
    case 'tabata': {
      let t = 0;
      for (let r = 1; r <= rounds && ids.length < 55; r++) {
        t += workTime; ticks(t); add(t);
        if (r < rounds) { t += restTime; ticks(t); add(t); }
      }
      break;
    }
  }
  return ids;
}

/** Secondes où l'écran bipe, au premier plan, jusqu'à la fin ou l'attente (moteur seconde par seconde). */
function screenBeeps(cfg: TimerConfig, s: TimerState, limit = 4000): number[] {
  const out: number[] = [];
  for (let sec = 1; sec <= limit; sec++) {
    const r = advance(s, cfg, 1);
    s = r.state;
    if (r.events.some(e => e.kind === 'beep')) out.push(sec);
    if (r.events.some(e => e.kind === 'end' || e.kind === 'waiting')) break;
  }
  return out;
}

describe('non-régression sans absence : même calendrier qu’avant', () => {
  const cas: Array<[string, TimerConfig, TimerState, number[]]> = [
    ['For Time cap 10 min', { ...cfg0, maxTime: 600 }, base, ancien('for-time', { maxTime: 600 })],
    ['For Time sans cap', { ...cfg0, maxTime: 0 }, base, ancien('for-time', { maxTime: 0 })],
    ['AMRAP 12 min', { ...cfg0, timerType: 'amrap' }, { ...base, roundTimeLeft: 720 }, ancien('amrap', { totalSeconds: 720 })],
    ['EMOM 10 × 1 min', { ...cfg0, timerType: 'emom', rounds: 10, interval: 1 }, { ...base, roundTimeLeft: 60 }, ancien('emom', { rounds: 10, interval: 1 })],
    ['EMOM 6 × 3 min', { ...cfg0, timerType: 'emom', rounds: 6, interval: 3 }, { ...base, roundTimeLeft: 180 }, ancien('emom', { rounds: 6, interval: 3 })],
    ['EMOM 30 × 1 min (limite)', { ...cfg0, timerType: 'emom', rounds: 30, interval: 1 }, { ...base, roundTimeLeft: 60 }, ancien('emom', { rounds: 30, interval: 1 })],
    ['Tabata 8 × 20/10', { ...cfg0, timerType: 'tabata', rounds: 8, workTime: 20, restTime: 10 }, { ...base, roundTimeLeft: 20 }, ancien('tabata', { rounds: 8, workTime: 20, restTime: 10 })],
    ['Tabata 4 × 40/20', { ...cfg0, timerType: 'tabata', rounds: 4, workTime: 40, restTime: 20 }, { ...base, roundTimeLeft: 40 }, ancien('tabata', { rounds: 4, workTime: 40, restTime: 20 })],
  ];
  it.each(cas)('%s', (_n, cfg, start, attendu) => {
    expect(bgBeepSchedule(cfg, start)).toEqual(attendu);
  });
  it('la limite reste 56 notifications', () => {
    expect(MAX_BG_BEEPS).toBe(56);
    expect(bgBeepSchedule({ ...cfg0, timerType: 'emom', rounds: 30, interval: 1 }, { ...base, roundTimeLeft: 60 })).toHaveLength(56);
  });
});

describe('1. décompte dépassé hors de l’app : à partir du temps réellement écoulé', () => {
  const emom: TimerConfig = { ...cfg0, timerType: 'emom', rounds: 3, interval: 1 };
  const start: TimerState = { ...base, roundTimeLeft: 60 };
  it('12 s déjà courues après le GO : tout est avancé de 12 s', () => {
    expect(bgBeepSchedule(emom, start, 12)).toEqual(bgBeepSchedule(emom, start).map(t => t - 12));
  });
  it('les bips déjà passés ne sont pas planifiés', () => {
    // 59 s courues : les tics 57, 58 du round 1 sont passés ; 59 → 0 aussi ; il reste 60 → 1 s.
    expect(bgBeepSchedule(emom, start, 59)[0]).toBe(1);
    expect(bgBeepSchedule(emom, start, 59).every(t => t >= 1)).toBe(true);
    expect(bgBeepSchedule(emom, start, 59)).toHaveLength(9);
  });
});

describe('2. Splits : seulement le round en cours', () => {
  const splits: TimerConfig = { ...cfg0, timerType: 'splits', rounds: 3, workTime: 30 };
  it('premier round : tics et fin du round, rien au-delà (l’écran attend le tap)', () => {
    expect(bgBeepSchedule(splits, { ...base, roundTimeLeft: 30 })).toEqual([27, 28, 29, 30]);
  });
  it('reprise au round 2 après le tap : de nouveau son seul round', () => {
    expect(bgBeepSchedule(splits, { ...base, round: 2, roundTimeLeft: 30 })).toEqual([27, 28, 29, 30]);
  });
});

describe('3. séquence libre : arrêt au premier bloc de durée inconnue', () => {
  const seq = (blocks: SeqBlock[]): TimerConfig => ({ ...cfg0, timerType: 'libre', blocks });
  const emom2 = blk({ type: 'emom', emomInterval: 0, emomCustomSec: 40, emomRounds: 2 });

  it('AMRAP 1 min puis YWYR puis EMOM : rien n’est planifié au-delà de l’AMRAP', () => {
    const cfg = seq([blk({ type: 'amrap', durationMin: 1 }), blk({ type: 'ywyr' }), emom2]);
    expect(bgBeepSchedule(cfg, initBlock(base, cfg, 0).state)).toEqual([57, 58, 59, 60]);
  });

  it('bloc Split puis EMOM : rien pendant le Split ; replanifié au début réel de l’EMOM', () => {
    const cfg = seq([blk({ type: 'split', splitExercises: [{ name: 'A', sets: 1, restSec: 0 }] }), emom2]);
    expect(bgBeepSchedule(cfg, initBlock(base, cfg, 0).state)).toEqual([]);
    const debutEmom = initBlock({ ...base, seqIdx: 1, sequenceElapsed: 95 }, cfg, 1).state;
    expect(bgBeepSchedule(cfg, debutEmom)).toEqual([37, 38, 39, 40, 77, 78, 79, 80]);
  });

  it('For Time sans cap : durée inconnue ; avec cap : seul le bip de fin (l’écran ne fait pas de tic)', () => {
    expect(bgBeepSchedule(seq([blk({ type: 'for-time', durationMin: 0 }), emom2]), base)).toEqual([]);
    const capped = seq([blk({ type: 'for-time', durationSec: 90 }), emom2]);
    expect(bgBeepSchedule(capped, base)).toEqual([90, 127, 128, 129, 130, 167, 168, 169, 170]);
  });

  it('pause et dernier repos d’un Tabata comptés : la suite tombe au bon instant', () => {
    const cfg = seq([blk({ type: 'tabata', workSec: 20, restSec: 10, tabRounds: 2, pauseSec: 15 }), emom2]);
    const t = bgBeepSchedule(cfg, initBlock(base, cfg, 0).state);
    // Tabata 2 × (20 + 10) = 60 s, pause 15 s, EMOM à 75 s : fin de son 1er round à 115 s.
    expect(t).toContain(115);
    expect(t).toEqual(screenBeeps(cfg, initBlock(base, cfg, 0).state));
  });
});

describe('règle : aucun bip d’arrière-plan quand l’écran ne bipe pas', () => {
  const seqs: Array<[string, TimerConfig, TimerState]> = [];
  const libre = (blocks: SeqBlock[]) => { const c: TimerConfig = { ...cfg0, timerType: 'libre', blocks }; return [c, initBlock(base, c, 0).state] as const; };
  const [c1, s1] = libre([blk({ type: 'amrap', durationSec: 75, pauseSec: 20 }), blk({ type: 'tabata', workSec: 30, restSec: 15, tabRounds: 3, pauseSec: 10 }), blk({ type: 'emom', emomInterval: 1, emomRounds: 3 })]);
  seqs.push(['AMRAP + pause + Tabata + pause + EMOM', c1, s1]);
  const [c2, s2] = libre([blk({ type: 'for-time', durationSec: 200 }), blk({ type: 'amrap', durationMin: 2 })]);
  seqs.push(['For Time capé + AMRAP', c2, s2]);
  seqs.push(['Splits 4 × 45 s', { ...cfg0, timerType: 'splits', rounds: 4, workTime: 45 }, { ...base, roundTimeLeft: 45 }]);
  seqs.push(['EMOM 5 × 2 min', { ...cfg0, timerType: 'emom', rounds: 5, interval: 2 }, { ...base, roundTimeLeft: 120 }]);
  it.each(seqs)('%s : chaque instant planifié est un instant où l’écran bipe', (_n, cfg, start) => {
    const ecran = new Set(screenBeeps(cfg, start));
    const plan = bgBeepSchedule(cfg, start);
    expect(plan.length).toBeGreaterThan(0);
    for (const t of plan) expect(ecran.has(t)).toBe(true);
  });
  it('YWYR seul : rien (durée inconnue), comme avant — même pendant un repos, que l’athlète peut couper', () => {
    expect(bgBeepSchedule({ ...cfg0, timerType: 'ywyr' }, base)).toEqual([]);
    expect(bgBeepSchedule({ ...cfg0, timerType: 'ywyr' }, { ...base, inner: 'rest', timerVal: 20 })).toEqual([]);
  });
  it('séquence : bloc YWYR ou Split en repos (décompte, mais repos coupable) → rien au-delà', () => {
    const emom2 = blk({ type: 'emom', emomInterval: 0, emomCustomSec: 40, emomRounds: 2 });
    const ywyr: TimerConfig = { ...cfg0, timerType: 'libre', blocks: [blk({ type: 'ywyr' }), emom2] };
    expect(bgBeepSchedule(ywyr, { ...base, inner: 'rest', timerVal: 30 })).toEqual([]);
    const split: TimerConfig = { ...cfg0, timerType: 'libre', blocks: [blk({ type: 'split', splitExercises: [{ name: 'A', sets: 2, restSec: 60 }] }), emom2] };
    expect(bgBeepSchedule(split, { ...base, inner: 'rest', roundTimeLeft: 45 })).toEqual([]);
  });
  it('les durées de bloc viennent de blockDurationSec (cap en secondes)', () => {
    expect(blockDurationSec({ durationMin: 2, durationSec: 90 })).toBe(90);
  });
});

/** « 57t » = tick à 57 s ; g = go, d = done. */
const court = (bs: NativeBeep[]) => bs.map(b => `${b.atMs / 1000}${b.kind[0]}`);
const etat = (p: Partial<TimerState>): TimerState => ({ ...base, ...p });
const cfg = (p: Partial<TimerConfig>): TimerConfig => ({ ...cfg0, ...p });

describe('#715 — calendrier typé de la lecture native (bgNativeBeeps)', () => {
  it('EMOM : mêmes instants que les notifications, avec le type de chaque bip', () => {
    const c = cfg({ timerType: 'emom', rounds: 2, interval: 1 });
    const s = etat({ roundTimeLeft: 60 });
    expect(court(bgNativeBeeps(c, s, 0))).toEqual(['57t', '58t', '59t', '60g', '117t', '118t', '119t', '120d']);
    expect(bgNativeBeeps(c, s, 0).map(b => b.atMs / 1000)).toEqual(bgBeepSchedule(c, s));
  });

  it('Tabata : jusqu’à la fin réelle (le repli par notifications garde sa coupure au dernier repos)', () => {
    const c = cfg({ timerType: 'tabata', rounds: 2, workTime: 20, restTime: 10 });
    const s = etat({ roundTimeLeft: 20 });
    expect(court(bgNativeBeeps(c, s, 0))).toEqual(['17t', '18t', '19t', '20g', '27t', '28t', '29t', '30g', '47t', '48t', '49t', '50g', '57t', '58t', '59t', '60d']);
    expect(bgBeepSchedule(c, s)).toEqual([17, 18, 19, 20, 27, 28, 29, 30, 47, 48, 49, 50]);
  });

  it('AMRAP et For Time capé : 3 tics puis la fin', () => {
    expect(court(bgNativeBeeps(cfg({ timerType: 'amrap' }), etat({ roundTimeLeft: 120 }), 0))).toEqual(['117t', '118t', '119t', '120d']);
    expect(court(bgNativeBeeps(cfg({ timerType: 'for-time', maxTime: 90 }), base, 0))).toEqual(['87t', '88t', '89t', '90d']);
    expect(bgNativeBeeps(cfg({ timerType: 'for-time', maxTime: 0 }), base, 0)).toEqual([]);
    expect(bgNativeBeeps(cfg({ timerType: 'ywyr' }), base, 0)).toEqual([]);
  });

  it('Splits : le round en cours seulement, rien après l’attente du tap', () => {
    expect(court(bgNativeBeeps(cfg({ timerType: 'splits', rounds: 3, workTime: 30 }), etat({ roundTimeLeft: 30 }), 0)))
      .toEqual(['27t', '28t', '29t', '30d']);
  });

  it('séquence : rien au-delà du premier bloc de durée inconnue', () => {
    const blocks = [blk({ type: 'amrap', durationMin: 1 }), blk({ type: 'split', splitExercises: [{ name: 'A', sets: 1, restSec: 0 }] }),
      blk({ type: 'amrap', durationMin: 1 })];
    const c = cfg({ timerType: 'libre', blocks });
    const s = initBlock(base, c, 0).state;
    const plan = bgNativeBeeps(c, s, 0);
    expect(court(plan)).toEqual(['57t', '58t', '59t', '60g']); // fin du bloc = début du Split (go), puis rien
    expect(plan.every(b => b.atMs <= 60_000)).toBe(true);
  });

  it('millisecondes depuis maintenant : temps déjà écoulé dans la seconde retranché, rien dans le passé', () => {
    const c = cfg({ timerType: 'amrap' });
    expect(bgNativeBeeps(c, etat({ roundTimeLeft: 4 }), 300)).toEqual([
      { atMs: 700, kind: 'tick' }, { atMs: 1700, kind: 'tick' }, { atMs: 2700, kind: 'tick' }, { atMs: 3700, kind: 'done' },
    ]);
    // Tic en retard (plus d'une seconde) : son bip est passé, il n'est pas rendu.
    expect(court(bgNativeBeeps(c, etat({ roundTimeLeft: 4 }), 1000))).toEqual(['1t', '2t', '3d']);
  });

  it('décompte en cours : ses bips comme à l’écran (advanceCountdown), puis la séance décalée', () => {
    const c = cfg({ timerType: 'amrap' });
    const s = etat({ roundTimeLeft: 60 });
    expect(court(bgNativeBeeps(c, s, 0, { count: 5, tickFrom: 3 }))).toEqual(['2t', '3t', '4t', '5g', '62t', '63t', '64t', '65d']);
    expect(court(bgNativeBeeps(c, s, 0, { count: 5, tickFrom: 5 })).slice(0, 5)).toEqual(['1t', '2t', '3t', '4t', '5g']);
    expect(court(bgNativeBeeps(c, s, 0, { count: 0, tickFrom: 3 }))).toEqual(['57t', '58t', '59t', '60d']);
  });

  it('pas de plafond de 56 ; horizon de 2 h', () => {
    const c = cfg({ timerType: 'emom', rounds: 200, interval: 1 });
    const s = etat({ roundTimeLeft: 60 });
    expect(bgBeepSchedule(c, s)).toHaveLength(MAX_BG_BEEPS);
    const plan = bgNativeBeeps(c, s, 0);
    expect(NATIVE_HORIZON_SEC).toBe(7200);
    expect(plan).toHaveLength(120 * 4);
    expect(plan[plan.length - 1]).toEqual({ atMs: 7_200_000, kind: 'go' });
    // L'horizon compte le décompte : rien au-delà de 2 h à partir de maintenant.
    const avecDecompte = bgNativeBeeps(c, s, 0, { count: 5, tickFrom: 3 });
    expect(avecDecompte[avecDecompte.length - 1]).toEqual({ atMs: 7_145_000, kind: 'go' });
  });
});
