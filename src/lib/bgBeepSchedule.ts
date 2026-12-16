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
import { stepSecond, type TimerConfig, type TimerState } from './timerEngine';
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

/**
 * @param alreadyElapsedSec secondes déjà courues que l'état ne compte pas encore
 *   (report du décompte dépassé hors de l'app) : les bips passés ne sont pas rendus.
 */
export function bgBeepSchedule(cfg: TimerConfig, start: TimerState, alreadyElapsedSec = 0): number[] {
  const times: number[] = [];
  let s = start;
  for (let sec = 1; sec <= HORIZON_SEC && times.length < MAX_BG_BEEPS; sec++) {
    if (unknownDuration(cfg, s)) break;
    const r = stepSecond(s, cfg);
    s = r.state;
    const at = sec - alreadyElapsedSec;
    if (at >= 1 && r.events.some(e => e.kind === 'beep')) times.push(at);
    if (r.events.some(e => e.kind === 'end' || e.kind === 'waiting')) break;
    // Tabata seul : calendrier inchangé, il s'arrête au début du dernier repos (#693, non-régression).
    if (cfg.timerType === 'tabata' && s.inner === 'rest' && s.round === cfg.rounds) break;
  }
  return times;
}
