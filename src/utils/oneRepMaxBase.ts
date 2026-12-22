/**
 * 1RM sur lequel se calcule une charge prescrite en % (nbstyle69/athlex-app#752) :
 * le record de l'athlète sur le mouvement, sinon le tableau validé par le
 * propriétaire. Aucun repli sur le plus lourd de la famille : c'est la règle du
 * générateur (`movementLoadability`), pas celle d'un % écrit par un coach.
 */
import { readPr, weightliftingPrLabel, WEIGHTLIFTING_PR_MOVEMENTS } from '../screens/profile/prStorage';
import { movementMatchKey } from '../screens/home/gymZones';
import { PR_SANITY } from './wod/movementLoadability';

/** Sans record sur le mouvement : le premier record connu de la liste. */
const BASES: Record<string, readonly string[]> = {
  'Snatch': ['Squat Snatch'],
  'Tall Snatch': ['Squat Snatch'],
  'Snatch Pull': ['Squat Snatch'],
  'Snatch High Pull': ['Squat Snatch'],
  'Hang Snatch': ['Hang Squat Snatch', 'Squat Snatch'],
  'High Hang Snatch': ['Hang Squat Snatch', 'Squat Snatch'],
  'Low Hang Snatch': ['Hang Squat Snatch', 'Squat Snatch'],
  'Muscle Snatch': ['Squat Snatch'],
  'Snatch Balance': ['Squat Snatch'],
  'Clean': ['Squat Clean'],
  'Tall Clean': ['Squat Clean'],
  'Clean Pull': ['Squat Clean'],
  'Clean High Pull': ['Squat Clean'],
  'Hang Clean': ['Hang Squat Clean', 'Squat Clean'],
  'High Hang Clean': ['Hang Squat Clean', 'Squat Clean'],
  'Low Hang Clean': ['Hang Squat Clean', 'Squat Clean'],
  'Muscle Clean': ['Squat Clean'],
  'Jerk': ['Split Jerk', 'Push Jerk'],
  'Tall Jerk': ['Split Jerk', 'Push Jerk'],
  'Power Jerk': ['Split Jerk', 'Push Jerk'],
  'Power Clean & Jerk': ['Clean & Jerk'],
};

const NAME_BY_KEY: ReadonlyMap<string, string> = new Map(
  [...WEIGHTLIFTING_PR_MOVEMENTS, ...Object.keys(BASES)].map(m => [movementMatchKey(m), m] as [string, string]),
);

/** Nom d'un mouvement à 1RM (page Records ou tableau), casse, tirets et pluriel ignorés ; sinon `null`. */
export function oneRepMaxMovement(name: string): string | null {
  return NAME_BY_KEY.get(movementMatchKey(name ?? '')) ?? null;
}

/** `kg` null : aucun record connu, `movement` est alors celui à renseigner dans la page Records. */
export interface OneRepMax { movement: string; kg: number | null }
/** `null` : mouvement sans 1RM possible, ou records pas encore lus. */
export type OneRepMaxFor = (movementName: string) => OneRepMax | null;

export function oneRepMaxFromRecords(name: string, records: Record<string, unknown>): OneRepMax | null {
  const movement = oneRepMaxMovement(name);
  if (!movement) return null;
  const candidates = [movement, ...(BASES[movement] ?? [])];
  for (const m of candidates) {
    // Un ancien record « Clean » ou « Snatch » compte comme le record propre du mouvement.
    const n = parseFloat(String(readPr(records as Record<string, string>, 'weightlifting', m)).replace(',', '.'));
    if (n >= PR_SANITY[0] && n <= PR_SANITY[1]) return { movement: m, kg: n };
  }
  return { movement: candidates.find(m => weightliftingPrLabel(m))!, kg: null };
}
