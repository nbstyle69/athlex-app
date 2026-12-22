import type { Category, Family, MovementCap, SkeletonBank } from '../types';
import { couplet_for_time_21_15_9 } from './functional/couplet_for_time_21_15_9';
import { couplet_amrap_short } from './functional/couplet_amrap_short';
import { triplet_amrap_mid } from './functional/triplet_amrap_mid';
import { triplet_rounds_for_time } from './functional/triplet_rounds_for_time';
import { triplet_for_time_classics } from './functional/triplet_for_time_classics';
import { chipper_descending } from './functional/chipper_descending';
import { chipper_stations_erg } from './functional/chipper_stations_erg';
import { emom_alternating } from './functional/emom_alternating';
import { interval_work_rest } from './functional/interval_work_rest';
import { ladder_ascending } from './functional/ladder_ascending';
import { ladder_finite } from './functional/ladder_finite';
import { death_by } from './functional/death_by';
import { tabata_pair } from './functional/tabata_pair';
import { heavy_couplet } from './functional/heavy_couplet';
import { engine_long_amrap } from './functional/engine_long_amrap';
import { gym_density } from './functional/gym_density';
import { stations_rotation } from './functional/stations_rotation';
import { run_into_station } from './hybrid/run_into_station';
import { stations_interval } from './hybrid/stations_interval';
import { amrap_distances } from './hybrid/amrap_distances';
import { erg_pyramid } from './hybrid/erg_pyramid';
import { sled_repeats } from './hybrid/sled_repeats';
import { compromised_run } from './hybrid/compromised_run';
import { half_sim } from './hybrid/half_sim';
import { engine_continuous } from './hybrid/engine_continuous';
import { core_carry_finisher } from './hybrid/core_carry_finisher';
import { run_intervals } from './hybrid/run_intervals';
import { engine_negative_split } from './hybrid/engine_negative_split';
import { emom_hybrid } from './hybrid/emom_hybrid';
import { chipper_hybrid } from './hybrid/chipper_hybrid';
import { MUSCU_SKELETONS } from './muscu';
import { SESSION_SKELETONS } from './session';
import { HYBRID_SESSION_SKELETONS } from './session-hybrid';

export { MUSCU_SKELETONS, MUSCU_TARGETS, MUSCU_OBJECTIVES, TARGET_MUSCLES } from './muscu';
export { SESSION_SKELETONS, SESSION_BANK_VERSION, FINISHERS, S1_snatch, S2_squat, S3_gym, S4_cj, S5_hinge, S6_long } from './session';
export {
  HYBRID_SESSION_SKELETONS, HYBRID_FORBIDDEN_IDS, HYBRID_JUMP_IDS,
  HYBRID_WEEKLY_JUMP_CAP, HYBRID_WEEKLY_RUN_M, HYBRID_FRIDAY_RUN_M, HYBRID_HARD_RPE, HYBRID_EASY_RPE, HYBRID_TUESDAY_RPE, HYBRID_FRIDAY_RPE,
  H1_intervals, H2_strength_stations, H3_run, H4_engine, H5_compromised, H6_simulation, H6_simulation_full,
} from './session-hybrid';

export const BANK_VERSION = 4;
/** version des squelettes Musculation (lignes `discipline = musculation`) : 1 = seed 20261215, 2 = resynchronisation 20261220 (règles M1–M10 et M2) */
export const MUSCU_BANK_VERSION = 2;

export const FUNCTIONAL_SKELETONS = [
  couplet_for_time_21_15_9, triplet_for_time_classics, couplet_amrap_short, triplet_amrap_mid, triplet_rounds_for_time, chipper_descending,
  chipper_stations_erg, emom_alternating, interval_work_rest, ladder_ascending, ladder_finite, death_by, tabata_pair, heavy_couplet,
  engine_long_amrap, gym_density, stations_rotation,
];

export const HYBRID_SKELETONS = [
  run_into_station, stations_interval, amrap_distances, erg_pyramid, sled_repeats, compromised_run, half_sim,
  engine_continuous, core_carry_finisher, run_intervals, engine_negative_split, emom_hybrid, chipper_hybrid,
];

/**
 * Plafond de volume total par mouvement (qty × rounds) — brief §5.4.
 * Vérifié sur la catégorie de référence (rx / men) : les quantités sont
 * communes à toutes les catégories, seules charges et substitutions varient.
 */
const FUNCTIONAL_CAPS = {
  scaled: { reps: 60, cal: 60, m: 2000, s: 240 },
  inter: { reps: 80, cal: 80, m: 2500, s: 300 },
  rx: { reps: 100, cal: 100, m: 3000, s: 360 },
  rxplus: { reps: 120, cal: 120, m: 3500, s: 420 },
  elite: { reps: 150, cal: 150, m: 4000, s: 480 },
  pro: { reps: 150, cal: 150, m: 4000, s: 480 },
};
const HYBRID_CAPS = {
  women: { reps: 100, cal: 100, m: 6000, s: 360 },
  men: { reps: 100, cal: 100, m: 6000, s: 360 },
  women_pro: { reps: 120, cal: 120, m: 7000, s: 420 },
  men_pro: { reps: 120, cal: 120, m: 7000, s: 420 },
};

/**
 * Facteur appliqué au plafond GÉNÉRIQUE de `volume_caps`, par famille.
 *
 * Le plafond générique est posé par unité : 100 reps en RX. Il régit donc de la
 * même façon un thruster et un double under, alors qu'une rep ne veut pas dire
 * la même chose dans les deux cas. Conséquence mesurée le 17/09/2026 : la corde
 * à sauter ne sortait JAMAIS en Functional. Ses plages partent de 25 à 50 reps
 * par round ; au-delà de deux rounds le minimum dépasse 100, la quantité ne peut
 * pas être réduite sous son plancher, et la tentative entière est rejetée.
 *
 * Une famille absente vaut 1 : son plafond est inchangé. `erg` et `run` ne
 * figurent pas ici parce qu'ils sont régis par leurs unités propres (`cal`,
 * `m`), qui ont leurs propres plafonds génériques.
 */
export const FAMILY_CAP_FACTOR: Partial<Record<Family, number>> = {
  jump_rope: 4,
};

/** Plafond générique d'une famille pour une unité : `undefined` si l'unité n'en a pas. */
export function genericCapFor(caps: Partial<Record<string, number>>, family: Family, unit: string): number | undefined {
  const base = caps[unit];
  return base === undefined ? undefined : base * (FAMILY_CAP_FACTOR[family] ?? 1);
}

/**
 * Plafonds §5.4 par classe de mouvements, total par WOD à la référence RX.
 * Scaled / Inter × 0,7 ; Elite / Pro × 1,3 (`VOLUME_CAP_FACTOR`).
 *
 * Une entrée REMPLACE le plafond générique de la famille, elle ne s'y ajoute
 * pas : elle peut donc le RELEVER autant que le resserrer. C'était un `Math.min`
 * jusqu'au 17/09/2026, et la moitié haute de la table était alors inopérante —
 * on pouvait y écrire 200 sans que rien ne change.
 */
export const MOVEMENT_CAPS: MovementCap[] = [
  { label: 'HSPU', ids: ['handstand_push_up'], unit: 'reps', rx: 45 },
  { label: 'strict HSPU', ids: ['strict_handstand_push_up'], unit: 'reps', rx: 20 },
  { label: 'C2B', ids: ['chest_to_bar'], unit: 'reps', rx: 60 },
  { label: 'pull-ups', ids: ['pull_up'], unit: 'reps', rx: 75 },
  { label: 'T2B', ids: ['toes_to_bar'], unit: 'reps', rx: 60 },
  { label: 'BMU', ids: ['bar_muscle_up'], unit: 'reps', rx: 20 },
  { label: 'RMU', ids: ['ring_muscle_up'], unit: 'reps', rx: 15 },
  { label: 'rope climb', ids: ['rope_climb', 'legless_rope_climb'], unit: 'reps', rx: 8 },
  { label: 'wall walk', ids: ['wall_walk'], unit: 'reps', rx: 12 },
  { label: 'HS walk', ids: ['handstand_walk'], unit: 'm', rx: 60 },
  { label: 'barre heavy', family: 'barbell', band: 'heavy', unit: 'reps', rx: 25 },
  { label: 'barre medium', family: 'barbell', band: 'medium', unit: 'reps', rx: 60 },
  { label: 'barre light', family: 'barbell', band: 'light', unit: 'reps', rx: 90 },
  { label: 'wall balls', ids: ['wall_ball'], unit: 'reps', rx: 150 },
  // Borne le haut de la corde à sauter : sans elle, le facteur de famille
  // laissait passer 300 à 400 double unders dans un WOD de rounds. Le plafond
  // de classe remplace le générique modulé (400 en RX) et le ramène à 200.
  { label: 'corde à sauter', family: 'jump_rope', unit: 'reps', rx: 200 },
  { label: 'devil press', ids: ['devil_press'], unit: 'reps', rx: 30 },
  { label: 'burpee box jump over', ids: ['burpee_box_jump_over'], unit: 'reps', rx: 40 },
  { label: 'box jump over', ids: ['box_jump_over'], unit: 'reps', rx: 60 },
  { label: 'DB snatch', ids: ['db_snatch'], unit: 'reps', rx: 60 },
  { label: 'burpees', ids: ['burpee', 'bar_facing_burpee', 'burpee_over_the_bar', 'burpee_box_jump'], unit: 'reps', rx: 60 },
  // « Après ma classe » (nbstyle69/athlex-app#734) : recopiés de catalog/apres-ma-classe-v1.csv
  { label: 'Dead Bug', ids: ['dead_bug'], unit: 'reps', rx: 100 },
  { label: 'Side Star Plank', ids: ['side_star_plank'], unit: 's', rx: 90 },
  { label: 'Single Arm Plank', ids: ['single_arm_plank'], unit: 's', rx: 90 },
  { label: 'Ring Plank', ids: ['ring_plank'], unit: 's', rx: 120 },
  { label: 'Ring Body Saw', ids: ['ring_body_saw'], unit: 'reps', rx: 50 },
  { label: 'KB Plank Pull Through', ids: ['kb_plank_pull_through'], unit: 'reps', rx: 60 },
  { label: 'L-Sit', ids: ['l_sit_hold'], unit: 's', rx: 60 },
  { label: 'KB Cyclist Squat', ids: ['kb_cyclist_squat'], unit: 'reps', rx: 60 },
  { label: 'Single Leg Wall Sit', ids: ['single_leg_wall_sit'], unit: 's', rx: 90 },
  { label: 'GHD Hip Extensions', ids: ['ghd_hip_extension'], unit: 'reps', rx: 60 },
  { label: 'Ring Push-ups', ids: ['ring_push_up'], unit: 'reps', rx: 60 },
  { label: 'Lu Raises', ids: ['lu_raise'], unit: 'reps', rx: 50 },
  { label: 'Ring Biceps Curls', ids: ['ring_biceps_curl'], unit: 'reps', rx: 50 },
  { label: 'Ring Triceps Extensions', ids: ['ring_triceps_extension'], unit: 'reps', rx: 50 },
  { label: 'Down-ups', ids: ['down_up'], unit: 'reps', rx: 80 },
  { label: 'Broad Jumps', ids: ['broad_jump'], unit: 'reps', rx: 50 },
  { label: 'Burpees Pogo', ids: ['burpee_pogo'], unit: 'reps', rx: 40 },
];

export const VOLUME_CAP_FACTOR: Record<Category, number> = {
  scaled: 0.7, inter: 0.7, rx: 1, rxplus: 1, elite: 1.3, pro: 1.3,
  women: 1, men: 1, women_pro: 1.3, men_pro: 1.3,
};

export const BANK_V1: SkeletonBank = {
  version: BANK_VERSION,
  skeletons: [...FUNCTIONAL_SKELETONS, ...HYBRID_SKELETONS],
  volume_caps: { functional: FUNCTIONAL_CAPS, hybrid: HYBRID_CAPS },
  movement_caps: MOVEMENT_CAPS,
  muscu_skeletons: MUSCU_SKELETONS,
  session_skeletons: [...SESSION_SKELETONS, ...HYBRID_SESSION_SKELETONS],
};
