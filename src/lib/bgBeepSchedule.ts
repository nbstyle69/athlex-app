/**
 * Calendrier des bips d'arrière-plan (#693) : instants, en secondes à partir de
 * maintenant, où l'écran du minuteur biperait, pour les planifier en
 * notifications locales (chrono sans vidéo).
 *
 * Règle unique : aucun bip d'arrière-plan à un instant où l'écran ne bipe pas.
 * Le calendrier est donc tiré du moteur lui-même (stepSecond, celui que l'écran
 * applique seconde par seconde) à partir de l'état courant ; il s'arrête à la
 * fin de séance, à l'attente du tap (Splits : seul le round en cours) et au
 * premier bloc de durée inconnue (YWYR, Split, For Time sans cap) — on ne
 * planifie rien au-delà plutôt que planifier faux. L'écran replanifie au début
 * réel du bloc suivant.
 */
import { advanceCountdown, stepSecond, type Beep, type TimerConfig, type TimerState } from './timerEngine';
import { blockDurationSec } from '../utils/wodToTimer';

/** Limite du nombre de notifications planifiées (iOS en garde 64 au plus). */
export const MAX_BG_BEEPS = 56;
/** Garde-fou de la simulation (séance de 6 h). */
const HORIZON_SEC = 6 * 3600;

/** Durée inconnue à partir de cet état : rien ne se planifie au-delà. */
export function unknownDuration(cfg: TimerConfig, s: TimerState): boolean {
  if (cfg.timerType === 'ywyr') return true;
  if (cfg.timerType === 'for-time') return cfg.maxTime <= 0;
  if (cfg.timerType !== 'libre' || s.seqPausing) return false;
  const blk = cfg.blocks[s.seqIdx];
  if (!blk) return false;
  return blk.type === 'ywyr' || blk.type === 'split' || (blk.type === 'for-time' && blockDurationSec(blk) <= 0);
}

/** Secondes (comptées depuis l'état de départ) où l'écran bipe, avec le type de chaque bip (#715). */
function beepSeconds(cfg: TimerConfig, start: TimerState, opts: { maxSec: number; maxBeeps: number; tabataCut: boolean }): { sec: number; kinds: Beep[] }[] {
  const out: { sec: number; kinds: Beep[] }[] = [];
  let s = start;
  for (let sec = 1; sec <= opts.maxSec && out.length < opts.maxBeeps; sec++) {
    if (unknownDuration(cfg, s)) break;
    const r = stepSecond(s, cfg);
    s = r.state;
    const kinds = r.events.flatMap(e => (e.kind === 'beep' ? [e.beep] : []));
    if (kinds.length) out.push({ sec, kinds });
    if (r.events.some(e => e.kind === 'end' || e.kind === 'waiting')) break;
    // Tabata seul : calendrier inchangé, il s'arrête au début du dernier repos (#693, non-régression).
    if (opts.tabataCut && cfg.timerType === 'tabata' && s.inner === 'rest' && s.round === cfg.rounds) break;
  }
  return out;
}

/**
 * Repli par notifications (#693) : secondes à partir de maintenant, plafonnées à MAX_BG_BEEPS.
 * @param alreadyElapsedSec secondes déjà courues que l'état ne compte pas encore
 *   (report du décompte dépassé hors de l'app) : les bips passés ne sont pas rendus.
 */
export function bgBeepSchedule(cfg: TimerConfig, start: TimerState, alreadyElapsedSec = 0): number[] {
  const times: number[] = [];
  // Plafond compté sur les bips gardés, comme avant (ceux déjà passés ne comptent pas).
  for (const { sec } of beepSeconds(cfg, start, { maxSec: HORIZON_SEC, maxBeeps: Infinity, tabataCut: true })) {
    const at = sec - alreadyElapsedSec;
    if (at >= 1) times.push(at);
    if (times.length >= MAX_BG_BEEPS) break;
  }
  return times;
}

/**
 * Horizon de la lecture native (#715) : 2 h. Couvre les plus longues séances de durée
 * connue (chaînes d'EMOM ou d'AMRAP, séquences libres) avec marge ; au-delà rien n'est
 * planifié plutôt que garder le téléphone éveillé sans fin. Pas de plafond en nombre :
 * au pire un instant par seconde, trois types au plus.
 */
export const NATIVE_HORIZON_SEC = 2 * 3600;

export type NativeBeep = { atMs: number; kind: Beep };

/**
 * Calendrier de la lecture native (#715) : mêmes instants que l'écran, en millisecondes
 * à partir de maintenant, avec le type de chaque bip. `elapsedMs` : temps écoulé depuis
 * la dernière seconde appliquée par l'écran. Décompte en cours (`countdown`) : ses bips,
 * tirés d'advanceCountdown comme à l'écran, puis la séance à partir de l'état de départ.
 * Un bip déjà passé (atMs ≤ 0) n'est pas rendu.
 */
export function bgNativeBeeps(
  cfg: TimerConfig, start: TimerState, elapsedMs: number,
  countdown?: { count: number; tickFrom: number },
): NativeBeep[] {
  const out: NativeBeep[] = [];
  const push = (sec: number, kinds: Beep[]) => {
    const atMs = sec * 1000 - elapsedMs;
    if (atMs > 0) kinds.forEach(kind => out.push({ atMs, kind }));
  };
  let offset = 0;
  if (countdown && countdown.count > 0) {
    let count = countdown.count;
    while (count > 0) {
      const r = advanceCountdown(count, 1, countdown.tickFrom);
      offset += 1;
      count = r.count;
      push(offset, r.beeps);
    }
  }
  for (const { sec, kinds } of beepSeconds(cfg, start, { maxSec: NATIVE_HORIZON_SEC - offset, maxBeeps: Infinity, tabataCut: false })) {
    push(offset + sec, kinds);
  }
  return out;
}
