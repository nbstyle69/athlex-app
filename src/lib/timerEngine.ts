/**
 * Moteur du minuteur (#691) : l'avancement d'une seconde, sans React ni son.
 * L'écran (TimerRunScreen) applique l'écart d'horloge seconde par seconde : au
 * retour d'arrière-plan, autant de frontières (rounds, phases, blocs, pauses,
 * fin) que le temps passé en a franchi, au lieu d'un seul round.
 */
import type { SeqBlock, TimerType } from '../navigation';
import { blockDurationSec } from '../utils/wodToTimer';

export type Beep = 'tick' | 'go' | 'done';

export type TimerState = {
  timerVal: number;
  roundTimeLeft: number;
  round: number;
  inner: 'work' | 'rest';
  ywyrWork: number;
  seqIdx: number;
  seqPausing: boolean;
  seqPauseLeft: number;
  sequenceElapsed: number;
  splitPos: { ex: number; set: number };
};

export type TimerConfig = {
  timerType: TimerType;
  maxTime: number;
  rounds: number;
  /** EMOM : minutes. */
  interval: number;
  workTime: number;
  restTime: number;
  blocks: SeqBlock[];
};

export type TimerEvent =
  | { kind: 'beep'; beep: Beep }
  /** Début d'un bloc de séquence, `at` = temps écoulé de la séquence. */
  | { kind: 'block'; idx: number; at: number }
  /** Splits : fin de round (vibration). */
  | { kind: 'splitsRoundEnd' }
  /** Splits : attente du tap pour le round suivant. */
  | { kind: 'waiting' }
  /** Fin de séance (stopAndSave). */
  | { kind: 'end' };

export type StepResult = {
  state: TimerState;
  events: TimerEvent[];
  /** Dernière valeur affichée du chrono (setTimerVal), si elle a changé. */
  shown?: number;
};

/** Événements après lesquels le minuteur ne tourne plus. */
export function halts(events: TimerEvent[]): boolean {
  return events.some(e => e.kind === 'end' || e.kind === 'waiting');
}

export function emomIntervalSec(blk: SeqBlock): number {
  return blk.emomInterval === 0 ? (blk.emomCustomSec ?? 90) : blk.emomInterval * 60;
}

/** Démarre le bloc `idx` de la séquence (ancien initSeqBlockByIdx). */
export function initBlock(s0: TimerState, cfg: TimerConfig, idx: number): StepResult {
  const blk = cfg.blocks[idx];
  if (!blk) return { state: s0, events: [] };
  const s: TimerState = {
    ...s0,
    sequenceElapsed: idx === 0 ? 0 : s0.sequenceElapsed,
    inner: 'work', ywyrWork: 0, timerVal: 0, round: 1, seqPausing: false,
  };
  switch (blk.type) {
    case 'amrap': s.roundTimeLeft = blockDurationSec(blk); break;
    case 'emom': s.roundTimeLeft = emomIntervalSec(blk); break;
    case 'tabata': s.roundTimeLeft = blk.workSec; break;
    case 'split': s.roundTimeLeft = 0; s.splitPos = { ex: 0, set: 1 }; break;
    default: s.roundTimeLeft = 0;
  }
  return { state: s, events: [{ kind: 'block', idx, at: s.sequenceElapsed }], shown: 0 };
}

/** Bloc suivant de la séquence, ou fin (ancien advanceSeq). */
export function advanceBlock(s: TimerState, cfg: TimerConfig): StepResult {
  const next = s.seqIdx + 1;
  if (next >= cfg.blocks.length) return { state: s, events: [{ kind: 'beep', beep: 'done' }, { kind: 'end' }] };
  const r = initBlock({ ...s, seqIdx: next }, cfg, next);
  return { ...r, events: [...r.events, { kind: 'beep', beep: 'go' }] };
}

/** Bloc terminé : pause inter-blocs s'il y en a une, sinon bloc suivant (ancien seqBlockDone). */
export function blockDone(s: TimerState, cfg: TimerConfig): StepResult {
  const blk = cfg.blocks[s.seqIdx];
  if (blk && blk.pauseSec > 0) {
    return {
      state: { ...s, seqPausing: true, seqPauseLeft: blk.pauseSec, inner: 'rest' },
      events: [{ kind: 'beep', beep: 'go' }],
    };
  }
  return advanceBlock(s, cfg);
}

const tick = (left: number): TimerEvent[] => (left <= 3 ? [{ kind: 'beep', beep: 'tick' }] : []);
const beep = (b: Beep): TimerEvent => ({ kind: 'beep', beep: b });
const FIN: TimerEvent[] = [beep('done'), { kind: 'end' }];

/** Avance le minuteur d'une seconde (phase « running »). */
export function stepSecond(s0: TimerState, cfg: TimerConfig): StepResult {
  const s: TimerState = { ...s0 };
  switch (cfg.timerType) {
    case 'for-time': {
      s.timerVal += 1;
      if (cfg.maxTime > 0 && s.timerVal >= cfg.maxTime) return { state: s, events: FIN, shown: s.timerVal };
      const remaining = cfg.maxTime - s.timerVal;
      const ev = cfg.maxTime > 0 && remaining >= 1 && remaining <= 3 ? [beep('tick')] : [];
      return { state: s, events: ev, shown: s.timerVal };
    }
    case 'amrap':
      s.roundTimeLeft -= 1;
      return { state: s, events: s.roundTimeLeft <= 0 ? FIN : tick(s.roundTimeLeft) };
    case 'emom':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft > 0) return { state: s, events: tick(s.roundTimeLeft) };
      if (s.round + 1 > cfg.rounds) return { state: s, events: FIN };
      s.round += 1; s.roundTimeLeft = cfg.interval * 60;
      return { state: s, events: [beep('go')] };
    case 'tabata':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft > 0) return { state: s, events: tick(s.roundTimeLeft) };
      if (s.inner === 'work') {
        s.inner = 'rest'; s.roundTimeLeft = cfg.restTime;
        return { state: s, events: [beep('go')] };
      }
      if (s.round + 1 > cfg.rounds) return { state: s, events: FIN };
      s.round += 1; s.inner = 'work'; s.roundTimeLeft = cfg.workTime;
      return { state: s, events: [beep('go')] };
    case 'splits':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft > 0) return { state: s, events: tick(s.roundTimeLeft) };
      return {
        state: s,
        events: [beep('done'), { kind: 'splitsRoundEnd' }, s.round >= cfg.rounds ? { kind: 'end' } : { kind: 'waiting' }],
      };
    case 'ywyr':
      return ywyrStep(s, () => {
        s.inner = 'work'; s.ywyrWork = 0; s.timerVal = 0;
        return { state: s, events: [beep('go')], shown: 0 };
      });
    case 'libre':
      return libreStep(s, cfg);
  }
  return { state: s, events: [] };
}

/** YWYR : travail montant, repos descendant ; `restOver` décide de la suite. */
function ywyrStep(s: TimerState, restOver: () => StepResult): StepResult {
  if (s.inner === 'work') {
    s.ywyrWork += 1;
    return { state: s, events: [], shown: s.ywyrWork };
  }
  s.timerVal -= 1;
  if (s.timerVal <= 0) {
    const r = restOver();
    return { ...r, shown: r.shown ?? s.timerVal };
  }
  return { state: s, events: tick(s.timerVal), shown: s.timerVal };
}

function libreStep(s: TimerState, cfg: TimerConfig): StepResult {
  const blk = cfg.blocks[s.seqIdx];
  if (!blk) return { state: s, events: [{ kind: 'end' }] };
  s.sequenceElapsed += 1;
  if (s.seqPausing) {
    s.seqPauseLeft -= 1;
    return s.seqPauseLeft <= 0 ? advanceBlock(s, cfg) : { state: s, events: tick(s.seqPauseLeft) };
  }
  switch (blk.type) {
    case 'amrap':
      s.roundTimeLeft -= 1;
      return s.roundTimeLeft <= 0 ? blockDone(s, cfg) : { state: s, events: tick(s.roundTimeLeft) };
    case 'for-time': {
      s.timerVal += 1;
      const capSec = blockDurationSec(blk);
      if (capSec > 0 && s.timerVal >= capSec) return withShown(blockDone(s, cfg), s.timerVal);
      return { state: s, events: [], shown: s.timerVal };
    }
    case 'emom':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft > 0) return { state: s, events: tick(s.roundTimeLeft) };
      if (s.round + 1 > blk.emomRounds) return blockDone(s, cfg);
      s.round += 1; s.roundTimeLeft = emomIntervalSec(blk);
      return { state: s, events: [beep('go')] };
    case 'tabata':
      s.roundTimeLeft -= 1;
      if (s.roundTimeLeft > 0) return { state: s, events: tick(s.roundTimeLeft) };
      if (s.inner === 'work') {
        s.inner = 'rest'; s.roundTimeLeft = blk.restSec;
        return { state: s, events: [beep('go')] };
      }
      if (s.round + 1 > blk.tabRounds) return blockDone(s, cfg);
      s.round += 1; s.inner = 'work'; s.roundTimeLeft = blk.workSec;
      return { state: s, events: [beep('go')] };
    case 'split':
      // chrono global toujours en marche ; seul le repos compte à rebours
      s.timerVal += 1;
      if (s.inner === 'rest') {
        s.roundTimeLeft -= 1;
        if (s.roundTimeLeft <= 0) {
          s.inner = 'work'; s.roundTimeLeft = 0;
          return { state: s, events: [beep('go')], shown: s.timerVal };
        }
        return { state: s, events: tick(s.roundTimeLeft), shown: s.timerVal };
      }
      return { state: s, events: [], shown: s.timerVal };
    case 'ywyr':
      return ywyrStep(s, () => blockDone(s, cfg));
  }
  return { state: s, events: [] };
}

function withShown(r: StepResult, v: number): StepResult {
  return { ...r, shown: r.shown ?? v };
}

/**
 * Avance de `secs` secondes. Au rattrapage (secs > 1) aucun bip n'est rendu ;
 * l'avancement s'arrête à la fin de séance ou à l'attente d'un tap (splits),
 * `used` = secondes réellement consommées (temps final théorique).
 */
export function advance(s0: TimerState, cfg: TimerConfig, secs: number): StepResult & { used: number } {
  const recovering = secs > 1;
  let s = s0;
  let shown: number | undefined;
  const events: TimerEvent[] = [];
  let used = 0;
  while (used < secs) {
    const r = stepSecond(s, cfg);
    used += 1;
    s = r.state;
    if (r.shown !== undefined) shown = r.shown;
    events.push(...(recovering ? r.events.filter(e => e.kind !== 'beep') : r.events));
    if (halts(r.events)) break;
  }
  return { state: s, events, shown, used };
}

/**
 * Décompte initial : `count` secondes restantes, `secs` écoulées à l'horloge.
 * `carry` = secondes déjà courues au-delà du GO (rattrapage), reprises par la
 * phase running. Aucun bip au rattrapage.
 */
export function advanceCountdown(count: number, secs: number, tickFrom: number): { count: number; carry: number; beeps: Beep[] } {
  const left = count - secs;
  const recovering = secs > 1;
  if (left <= 0) return { count: 0, carry: secs - count, beeps: recovering ? [] : ['go'] };
  return { count: left, carry: 0, beeps: !recovering && left <= tickFrom ? ['tick'] : [] };
}
