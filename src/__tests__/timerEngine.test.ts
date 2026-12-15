/**
 * #691 — moteur du minuteur : au retour d'arrière-plan, l'écart d'horloge est
 * appliqué seconde par seconde (rounds, phases, blocs, pauses, fin), sans bip ;
 * au premier plan (1 s par tick), même suite d'états et de bips qu'avant.
 */
import type { SeqBlock } from '../navigation';
import { blockDurationSec } from '../utils/wodToTimer';
import {
  advance, advanceCountdown, initBlock, type Beep, type TimerConfig, type TimerEvent, type TimerState,
} from '../lib/timerEngine';

const base: TimerState = {
  timerVal: 0, roundTimeLeft: 0, round: 1, inner: 'work', ywyrWork: 0,
  seqIdx: 0, seqPausing: false, seqPauseLeft: 0, sequenceElapsed: 0, splitPos: { ex: 0, set: 1 },
};
const cfg0: TimerConfig = { timerType: 'for-time', maxTime: 0, rounds: 1, interval: 1, workTime: 0, restTime: 0, blocks: [] };

const blk = (b: Partial<SeqBlock> & Pick<SeqBlock, 'type'>): SeqBlock => ({
  id: 'b', durationMin: 0, emomInterval: 1, emomRounds: 1, workSec: 20, restSec: 10, tabRounds: 1, pauseSec: 0, ...b,
});

const beeps = (ev: TimerEvent[]): Beep[] => ev.flatMap(e => (e.kind === 'beep' ? [e.beep] : []));
const ends = (ev: TimerEvent[]) => ev.filter(e => e.kind === 'end').length;

const emom10: TimerConfig = { ...cfg0, timerType: 'emom', rounds: 10, interval: 1 };
const emomStart: TimerState = { ...base, roundTimeLeft: 60 };
const tabata: TimerConfig = { ...cfg0, timerType: 'tabata', rounds: 8, workTime: 20, restTime: 10 };
const tabataStart: TimerState = { ...base, roundTimeLeft: 20 };
const sequence: SeqBlock[] = [
  blk({ type: 'amrap', durationMin: 1, pauseSec: 30 }),
  blk({ type: 'emom', emomInterval: 0, emomCustomSec: 40, emomRounds: 2, pauseSec: 20 }),
  blk({ type: 'tabata', workSec: 20, restSec: 10, tabRounds: 3 }),
];
const libre: TimerConfig = { ...cfg0, timerType: 'libre', blocks: sequence };
const libreStart = (): TimerState => initBlock(base, libre, 0).state;

/** Avance seconde par seconde au premier plan jusqu'à `secs`. */
function foreground(s: TimerState, cfg: TimerConfig, secs: number) {
  const events: TimerEvent[] = [];
  for (let i = 0; i < secs; i++) {
    const r = advance(s, cfg, 1);
    s = r.state; events.push(...r.events);
    if (r.events.some(e => e.kind === 'end' || e.kind === 'waiting')) break;
  }
  return { state: s, events };
}

describe('rattrapage après une absence', () => {
  it('EMOM 10 × 1 min : 150 s d’absence en plein round 2 → round et temps restant exacts', () => {
    // 75 s au premier plan : round 2, 45 s restantes.
    const avant = foreground(emomStart, emom10, 75).state;
    expect([avant.round, avant.roundTimeLeft]).toEqual([2, 45]);
    // 150 s d'absence → 225 s écoulés : round 4, 15 s restantes.
    const r = advance(avant, emom10, 150);
    expect([r.state.round, r.state.roundTimeLeft]).toEqual([4, 15]);
    expect(r.used).toBe(150);
  });

  it('Tabata : une absence traverse travail + repos + travail', () => {
    // 5 s dans le travail du round 1 (15 s restantes), absence de 15 + 10 + 7 = 32 s.
    const avant = foreground(tabataStart, tabata, 5).state;
    const r = advance(avant, tabata, 32);
    expect([r.state.round, r.state.inner, r.state.roundTimeLeft]).toEqual([2, 'work', 13]);
    // Et jusque dans le repos du round 3 : 13 + 10 + 20 + 4 s plus loin.
    const r2 = advance(r.state, tabata, 47);
    expect([r2.state.round, r2.state.inner, r2.state.roundTimeLeft]).toEqual([3, 'rest', 6]);
  });

  it('séquence libre : une absence traverse deux blocs et une pause', () => {
    // AMRAP 60 s + pause 30 s + EMOM 2 × 40 s + pause 20 s + Tabata.
    const avant = foreground(libreStart(), libre, 10).state; // AMRAP, 50 s restantes
    // 50 (AMRAP) + 30 (pause) + 80 (EMOM) + 20 (pause) + 5 (Tabata) = 185 s.
    const r = advance(avant, libre, 185);
    expect(r.state.seqIdx).toBe(2);
    expect(r.state.seqPausing).toBe(false);
    expect([r.state.round, r.state.inner, r.state.roundTimeLeft]).toEqual([1, 'work', 15]);
    expect(r.state.sequenceElapsed).toBe(195);
    // Le début de chaque bloc est daté au temps de séquence où il a commencé.
    expect(r.events.filter(e => e.kind === 'block')).toEqual([
      { kind: 'block', idx: 1, at: 90 }, { kind: 'block', idx: 2, at: 190 },
    ]);
  });

  it('une absence au-delà de la fin → une seule fin, au temps théorique', () => {
    const avant = foreground(emomStart, emom10, 75).state;
    // 525 s restent jusqu'à la fin (600 - 75) ; absence de 900 s.
    const r = advance(avant, emom10, 900);
    expect(ends(r.events)).toBe(1);
    expect(r.used).toBe(525);
    expect([r.state.round, r.state.roundTimeLeft]).toEqual([10, 0]);
    // Séquence libre : même règle.
    const l = advance(libreStart(), libre, 10_000);
    expect(ends(l.events)).toBe(1);
    expect(l.used).toBe(60 + 30 + 80 + 20 + 3 * 30);
  });

  it('aucun bip émis au rattrapage (ticks, go, fin de bloc, pause, fin de séance)', () => {
    expect(beeps(advance(emomStart, emom10, 150).events)).toEqual([]);
    expect(beeps(advance(tabataStart, tabata, 95).events)).toEqual([]);
    expect(beeps(advance(libreStart(), libre, 120).events)).toEqual([]);
    expect(beeps(advance(libreStart(), libre, 10_000).events)).toEqual([]);
    // Au premier plan, ces mêmes secondes sonnent.
    expect(beeps(foreground(libreStart(), libre, 120).events)).toContain('go');
  });

  it('splits : une absence s’arrête à la fin du round (attente du tap)', () => {
    const splits: TimerConfig = { ...cfg0, timerType: 'splits', rounds: 3, workTime: 30 };
    const r = advance({ ...base, roundTimeLeft: 30 }, splits, 100);
    expect(r.used).toBe(30);
    expect(r.events.map(e => e.kind)).toEqual(['splitsRoundEnd', 'waiting']);
  });
});

describe('décompte initial', () => {
  it('au premier plan : un tic par seconde sous le seuil, puis GO', () => {
    expect(advanceCountdown(5, 1, 3)).toEqual({ count: 4, carry: 0, beeps: [] });
    expect(advanceCountdown(4, 1, 3)).toEqual({ count: 3, carry: 0, beeps: ['tick'] });
    expect(advanceCountdown(1, 1, 3)).toEqual({ count: 0, carry: 0, beeps: ['go'] });
  });
  it('avec absence : le décompte avance à l’horloge, sans bip', () => {
    expect(advanceCountdown(10, 6, 3)).toEqual({ count: 4, carry: 0, beeps: [] });
    // Absence au-delà du GO : les secondes en trop sont reprises par le chrono.
    expect(advanceCountdown(10, 25, 3)).toEqual({ count: 0, carry: 15, beeps: [] });
  });
});

/**
 * Non-régression : transcription de l'ancien tick de TimerRunScreen (avant
 * #691). Au premier plan (delta = 1), le moteur doit rendre exactement la même
 * suite d'états et de bips.
 */
function ancienTick(s0: TimerState, cfg: TimerConfig): { state: TimerState; events: TimerEvent[]; shown?: number } {
  const s = { ...s0 };
  const ev: TimerEvent[] = [];
  let shown: number | undefined;
  const b = (x: Beep) => ev.push({ kind: 'beep', beep: x });
  const end = () => ev.push({ kind: 'end' });
  const init = (idx: number) => {
    const k = cfg.blocks[idx];
    if (idx === 0) s.sequenceElapsed = 0;
    ev.push({ kind: 'block', idx, at: s.sequenceElapsed });
    s.inner = 'work'; s.ywyrWork = 0; s.timerVal = 0; shown = 0; s.round = 1; s.seqPausing = false;
    if (k.type === 'amrap') s.roundTimeLeft = blockDurationSec(k);
    else if (k.type === 'emom') s.roundTimeLeft = k.emomInterval === 0 ? (k.emomCustomSec ?? 90) : k.emomInterval * 60;
    else if (k.type === 'tabata') s.roundTimeLeft = k.workSec;
    else { s.roundTimeLeft = 0; if (k.type === 'split') s.splitPos = { ex: 0, set: 1 }; }
  };
  const advanceSeq = () => {
    const next = s.seqIdx + 1;
    if (next >= cfg.blocks.length) { b('done'); end(); return; }
    s.seqIdx = next; init(next); b('go');
  };
  const seqBlockDone = () => {
    const k = cfg.blocks[s.seqIdx];
    if (k && k.pauseSec > 0) { s.seqPausing = true; s.seqPauseLeft = k.pauseSec; s.inner = 'rest'; b('go'); } else advanceSeq();
  };
  switch (cfg.timerType) {
    case 'for-time':
      s.timerVal += 1; shown = s.timerVal;
      if (cfg.maxTime > 0 && s.timerVal >= cfg.maxTime) { b('done'); end(); }
      else if (cfg.maxTime > 0) { const rem = cfg.maxTime - s.timerVal; if (rem === 3 || rem === 2 || rem === 1) b('tick'); }
      break;
    case 'amrap':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft <= 0) { b('done'); end(); } else if (s.roundTimeLeft <= 3) b('tick');
      break;
    case 'emom':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft <= 0) {
        const next = s.round + 1;
        if (next > cfg.rounds) { b('done'); end(); } else { s.round = next; s.roundTimeLeft = cfg.interval * 60; b('go'); }
      } else if (s.roundTimeLeft <= 3) b('tick');
      break;
    case 'tabata':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft <= 0) {
        if (s.inner === 'work') { s.inner = 'rest'; s.roundTimeLeft = cfg.restTime; b('go'); }
        else {
          const next = s.round + 1;
          if (next > cfg.rounds) { b('done'); end(); } else { s.round = next; s.inner = 'work'; s.roundTimeLeft = cfg.workTime; b('go'); }
        }
      } else if (s.roundTimeLeft <= 3) b('tick');
      break;
    case 'splits':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft <= 0) {
        b('done'); ev.push({ kind: 'splitsRoundEnd' });
        ev.push(s.round >= cfg.rounds ? { kind: 'end' } : { kind: 'waiting' });
      } else if (s.roundTimeLeft <= 3) b('tick');
      break;
    case 'ywyr':
      if (s.inner === 'work') { s.ywyrWork += 1; shown = s.ywyrWork; }
      else {
        s.timerVal -= 1; shown = s.timerVal;
        if (s.timerVal <= 0) { s.inner = 'work'; s.ywyrWork = 0; s.timerVal = 0; b('go'); }
        else if (s.timerVal <= 3) b('tick');
      }
      break;
    case 'libre': {
      const k = cfg.blocks[s.seqIdx];
      if (!k) { end(); break; }
      s.sequenceElapsed += 1;
      if (s.seqPausing) {
        s.seqPauseLeft -= 1;
        if (s.seqPauseLeft <= 0) advanceSeq(); else if (s.seqPauseLeft <= 3) b('tick');
        break;
      }
      switch (k.type) {
        case 'amrap':
          s.roundTimeLeft -= 1;
          if (s.roundTimeLeft <= 0) seqBlockDone(); else if (s.roundTimeLeft <= 3) b('tick');
          break;
        case 'for-time': {
          s.timerVal += 1; shown = s.timerVal;
          const cap = blockDurationSec(k);
          if (cap > 0 && s.timerVal >= cap) seqBlockDone();
          break;
        }
        case 'emom':
          s.roundTimeLeft -= 1;
          if (s.roundTimeLeft <= 0) {
            const nxt = s.round + 1;
            if (nxt > k.emomRounds) seqBlockDone();
            else { s.round = nxt; s.roundTimeLeft = k.emomInterval === 0 ? (k.emomCustomSec ?? 90) : k.emomInterval * 60; b('go'); }
          } else if (s.roundTimeLeft <= 3) b('tick');
          break;
        case 'tabata':
          s.roundTimeLeft -= 1;
          if (s.roundTimeLeft <= 0) {
            if (s.inner === 'work') { s.inner = 'rest'; s.roundTimeLeft = k.restSec; b('go'); }
            else { const nxt = s.round + 1; if (nxt > k.tabRounds) seqBlockDone(); else { s.round = nxt; s.inner = 'work'; s.roundTimeLeft = k.workSec; b('go'); } }
          } else if (s.roundTimeLeft <= 3) b('tick');
          break;
        case 'split':
          s.timerVal += 1; shown = s.timerVal;
          if (s.inner === 'rest') {
            s.roundTimeLeft -= 1;
            if (s.roundTimeLeft <= 0) { s.inner = 'work'; s.roundTimeLeft = 0; b('go'); }
            else if (s.roundTimeLeft <= 3) b('tick');
          }
          break;
        case 'ywyr':
          if (s.inner === 'work') { s.ywyrWork += 1; shown = s.ywyrWork; }
          else { s.timerVal -= 1; shown = s.timerVal; if (s.timerVal <= 0) seqBlockDone(); else if (s.timerVal <= 3) b('tick'); }
          break;
      }
      break;
    }
  }
  return { state: s, events: ev, shown };
}

describe('non-régression au premier plan (1 s par tick)', () => {
  const ywyrSeq: SeqBlock[] = [
    blk({ type: 'for-time', durationSec: 45, pauseSec: 15 }),
    blk({ type: 'ywyr', pauseSec: 0 }),
    blk({ type: 'split', splitExercises: [{ name: 'A', sets: 2, restSec: 20 }] }),
  ];
  const cas: Array<[string, TimerConfig, TimerState, (s: TimerState, i: number) => TimerState]> = [
    ['for-time cap 5 min', { ...cfg0, timerType: 'for-time', maxTime: 300 }, base, s => s],
    ['amrap 7 min', { ...cfg0, timerType: 'amrap' }, { ...base, roundTimeLeft: 420 }, s => s],
    ['emom 10 × 1 min', emom10, emomStart, s => s],
    ['emom 4 × 2 min', { ...emom10, rounds: 4, interval: 2 }, { ...base, roundTimeLeft: 120 }, s => s],
    ['tabata 8 × 20/10', tabata, tabataStart, s => s],
    ['splits 3 × 30 s', { ...cfg0, timerType: 'splits', rounds: 3, workTime: 30 }, { ...base, roundTimeLeft: 30 }, s => s],
    // YWYR : l'athlète termine son travail à 40 s (repos 40 s), deux fois.
    ['ywyr', { ...cfg0, timerType: 'ywyr' }, base,
      (s, i) => (i === 40 || i === 120 ? { ...s, inner: 'rest', timerVal: s.ywyrWork } : s)],
    ['libre amrap/emom/tabata + pauses', libre, libreStart(), s => s],
    // Séquence avec for-time capé, ywyr (fin du travail à 30 s), split (repos lancé à 10 s).
    ['libre for-time/ywyr/split', { ...cfg0, timerType: 'libre', blocks: ywyrSeq }, initBlock(base, { ...cfg0, blocks: ywyrSeq }, 0).state,
      (s, i) => (s.seqIdx === 1 && s.inner === 'work' && s.ywyrWork === 30 ? { ...s, inner: 'rest', timerVal: 30 }
        : s.seqIdx === 2 && i % 50 === 10 ? { ...s, inner: 'rest', roundTimeLeft: 20 } : s)],
  ];

  it.each(cas)('%s : mêmes états et mêmes bips que l’ancien code', (_nom, cfg, start, user) => {
    let a = start;
    let b = start;
    for (let i = 1; i <= 2000; i++) {
      a = user(a, i); b = user(b, i);
      const neu = advance(a, cfg, 1);
      const old = ancienTick(b, cfg);
      expect({ i, state: neu.state, events: neu.events, shown: neu.shown }).toEqual({ i, state: old.state, events: old.events, shown: old.shown });
      a = neu.state; b = old.state;
      if (old.events.some(e => e.kind === 'end' || e.kind === 'waiting')) return;
    }
    // ywyr sans fin : 2000 s comparées suffisent.
    expect(cfg.timerType === 'ywyr' || cfg.blocks.some(x => x.type === 'ywyr' || x.type === 'split')).toBe(true);
  });
});
