import {
  Band, Catalog, CatalogMovement, Category, EditorColumns, Family, FormatChoice, GenerateParams, GenerateRequest, GeneratedBlock,
  GeneratedMovement, GeneratedWod, Intention, Modality, NoValidWod, Pattern, RangeFormat, Skeleton, SkeletonBank, SkeletonFormat,
  Slot, SkeletonVariant, Unit,
} from './types';
import {
  categoriesFor, cadenceFor, functionalRef, isFunctionalCategory, loadsFor, movementById, primaryPattern,
  resolveMovement, substitutionFor, weightFor,
} from './catalog';
import { RNG } from './rng';
import { roundCalculatedQuantity } from './quantities';
import { estimateAll, estimateBlock, referenceCategory, roundSeconds, fixedWorkSeconds, TIME_BOUNDED, movementSeconds, TRANSITION_S, ladderStep, deathByMinute } from './estimate';
import { VOLUME_CAP_FACTOR, genericCapFor } from './bank';
import { signature } from './signature';
import { render } from './render';
import { banqueVers, textes } from './i18n';
import type { Langue } from './i18n';

export const ENGINE_VERSION = '1.1.0';
export const MAX_ATTEMPTS = 200;
/** Durée = indicateur, pas obligation (Nab, 19/09/2026) : 15 min → 12 à 18, 30 min → 24 à 36. */
export const TOLERANCE = 0.20;

const DEFAULT_BAND: Record<Intention, Band> = {
  mixed: 'medium', cardio: 'light', force: 'heavy', gym: 'light',
  interval: 'medium', engine: 'light', aerobic: 'light', run: 'light', core: 'light',
};

const FORMAT_CHOICES: Record<Exclude<FormatChoice, 'surprise'>, SkeletonFormat[]> = {
  amrap: ['amrap'],
  for_time: ['for_time', 'rounds_for_time', 'ladder'],
  emom: ['emom', 'death_by'],
  chipper: ['chipper'],
  stations: ['stations', 'continuous'],
  interval: ['interval', 'tabata'],
};

const RANGE_FORMAT: Record<SkeletonFormat, RangeFormat> = {
  amrap: 'amrap', for_time: 'for_time', rounds_for_time: 'for_time', chipper: 'for_time', ladder: 'for_time',
  emom: 'emom', death_by: 'emom', tabata: 'emom', interval: 'interval', stations: 'interval', continuous: 'interval',
};

/** Familles « matériel » exclues après la classe (les familles au poids du corps restent tirables). */
const EQUIPMENT_FAMILIES: ReadonlySet<Family> = new Set<Family>([
  'barbell', 'dumbbell', 'kettlebell', 'erg', 'run', 'sled', 'carry', 'sandbag', 'wallball', 'jump_rope', 'box',
]);
/** Patterns jamais exclus après la classe : ils sont le socle de tout complément. */
const NEVER_EXCLUDED: ReadonlySet<Pattern> = new Set<Pattern>(['core', 'mono']);

/** Version « sans matériel » d'un mouvement dont l'équipement est exclu (§5.12 : on remplace, on ne garde pas). */
export const EQUIPMENT_FALLBACK: Readonly<Record<string, string>> = {
  bar_facing_burpee: 'burpee',
  burpee_over_the_bar: 'burpee',
  burpee_box_jump_over: 'burpee',
  burpee_box_jump: 'burpee',
};

/** Familles chargées qui portent l'intention Force. */
const FORCE_FAMILIES: ReadonlySet<Family> = new Set<Family>(['barbell', 'kettlebell', 'dumbbell', 'sandbag', 'sled']);
/** Skills exclus de l'intention Cardio (liste fermée : burpees, devil press, HSPU kipping restent autorisés). */
export const CARDIO_EXCLUDED_IDS: ReadonlySet<string> = new Set([
  'bar_muscle_up', 'ring_muscle_up', 'rope_climb', 'legless_rope_climb', 'wall_walk', 'handstand_walk',
  'strict_handstand_push_up', 'squat_snatch', 'squat_clean', 'cluster',
]);
/** Formats continus (§5.5) : heavy interdit au-delà de 15'. Les formats à repos intégré gardent heavy à toute durée. */
const CONTINUOUS_FORMATS: ReadonlySet<SkeletonFormat> = new Set<SkeletonFormat>(['amrap', 'for_time', 'rounds_for_time', 'chipper', 'ladder', 'continuous']);
/** Mouvements qui demandent un rack : seulement dans les formats où la barre reste en place. */
export const RACK_ONLY_IDS: ReadonlySet<string> = new Set(['back_squat', 'bench_press']);
const RACK_FORMATS: ReadonlySet<SkeletonFormat> = new Set<SkeletonFormat>(['emom', 'interval', 'stations']);
/** Part minimale du temps estimé portée par les ergs / la course en intention Engine. */
export const ENGINE_MIN_SHARE = 0.4;
/** Segment de course minimal par round en intention Run. */
export const RUN_MIN_M = 200;

export type SkeletonRef = Pick<Skeleton, 'id' | 'format'>;

/** heavy_couplet et les formats à repos intégré (EMOM, intervalles, stations, death by, tabata) acceptent heavy quelle que soit la durée. */
export function heavyAllowed(sk: SkeletonRef, budget_min: number): boolean {
  return budget_min <= 15 || sk.id === 'heavy_couplet' || !CONTINUOUS_FORMATS.has(sk.format);
}

export function rackAllowed(sk: SkeletonRef): boolean {
  return sk.id === 'heavy_couplet' || RACK_FORMATS.has(sk.format);
}

export const VEST_LOAD_KG: Record<Category, number> = {
  scaled: 6, inter: 6, rx: 9, rxplus: 9, elite: 9, pro: 9,
  women: 6, men: 9, women_pro: 6, men_pro: 9,
};

export const AFTER_CLASS_DURATIONS = [10, 15, 20];

// ─── Contexte de tirage ──────────────────────────────────────────────────────

interface AfterClassFilter {
  patterns: Set<Pattern>;
  families: Set<Family>;
  equipment: Set<string>;
  /** Le WOD du jour couvre tous les patterns porteurs de l'intention : le slot porteur est exempté du filtre pattern (jamais du filtre équipement). */
  intentionExempt?: boolean;
}

interface Ctx {
  params: GenerateParams;
  durationRange?: [number, number];
  catalog: Catalog;
  bank: SkeletonBank;
  rng: RNG;
  ref: Category;
  exclude: Set<string>;
  afterClass: AfterClassFilter | null;
  /** ids atteignables seulement par substitution / variante (poids faible + cible d'une autre ligne) */
  subOnly: Set<string>;
}

interface Picked {
  slot: Slot;
  index: number;
  m: CatalogMovement;
  unit: Unit;
  band: Band;
  qty: number;
  scheme?: number[];
  round?: number;
  range?: [number, number];
}

class Reject extends Error {
  constructor(readonly reason: string) { super(reason); }
}

function norm(s: string): string {
  return s.toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '');
}

/** « 20 cal Row (RPE 7) » → « Row » : les blocs du jour arrivent parfois en lignes rendues. */
function stripLine(line: string): string {
  return line
    .replace(/^\s*(?:R\d+|Min \d+|Station \d+)\s*·\s*/i, '')
    .replace(/^\s*\d+(?:\s*\/\s*\d+)?\s*(?:cal|kcal|m|s|sec|reps?)?\.?\s+/i, '')
    .replace(/\s*[(@].*$/, '')
    .trim();
}

export function afterClassFilter(catalog: Catalog, dayMovements: string[]): AfterClassFilter {
  const patterns = new Set<Pattern>();
  const families = new Set<Family>();
  const equipment = new Set<string>();
  for (const raw of dayMovements) {
    const m = resolveMovement(catalog, raw) ?? resolveMovement(catalog, stripLine(raw));
    if (!m) continue;
    for (const p of m.pattern) if (!NEVER_EXCLUDED.has(p)) patterns.add(p);
    if (EQUIPMENT_FAMILIES.has(m.family)) {
      families.add(m.family);
      for (const e of m.equipment) equipment.add(norm(e));
    }
  }
  if (patterns.has('squat')) patterns.add('lunge');
  if (patterns.has('lunge')) patterns.add('squat');
  return { patterns, families, equipment };
}

function substitutionOnlyIds(catalog: Catalog, { discipline, entry }: Pick<GenerateParams, 'discipline' | 'entry'>): Set<string> {
  const targets = new Set<string>();
  for (const m of catalog.movements) {
    if (m.substitutions) for (const id of Object.values(m.substitutions)) if (id && id !== m.id) targets.add(id);
    if (m.variant_up) targets.add(m.variant_up);
  }
  const out = new Set<string>();
  for (const m of catalog.movements) if (targets.has(m.id) && weightFor(m, discipline, entry) <= 3) out.add(m.id);
  return out;
}

/** Exclu par son nom, son id ou sa famille (exclusion utilisateur). */
function isExcluded(ctx: Ctx, m: CatalogMovement): boolean {
  if (ctx.exclude.size === 0) return false;
  return ctx.exclude.has(m.id) || ctx.exclude.has(norm(m.name)) || ctx.exclude.has(m.family);
}

/** Exclu par son matériel (exclusion utilisateur ou matériel du WOD du jour) : remplaçable par `EQUIPMENT_FALLBACK`. */
function equipmentExcluded(ctx: Ctx, m: CatalogMovement): boolean {
  for (const e of m.equipment) {
    const k = norm(e);
    if (ctx.exclude.has(k) || (ctx.afterClass?.equipment.has(k) ?? false)) return true;
  }
  return false;
}

/** §5 : après la classe tout est light ; Force n'est jamais light ; heavy interdit au-delà de 15' en format continu. */
function constrainBand(band: Band, params: GenerateParams, sk: SkeletonRef): Band {
  if (params.entry === 'after_class') return 'light';
  if (params.intention === 'force' && band === 'light') band = 'medium';
  if (band === 'heavy' && !heavyAllowed(sk, params.budget_min)) band = 'medium';
  return band;
}

type IntentionParams = Pick<GenerateParams, 'intention' | 'budget_min' | 'entry'>;

/** Bande que doit porter le slot chargé d'un WOD Force : heavy, ou medium quand heavy est interdit (format continu > 15'). */
export function forceBand(params: Pick<GenerateParams, 'budget_min' | 'entry'>, sk: SkeletonRef): Band {
  if (params.entry === 'after_class') return 'light';
  return heavyAllowed(sk, params.budget_min) ? 'heavy' : 'medium';
}

/** Skill exclu de l'intention Cardio (`CARDIO_EXCLUDED_IDS`). */
export function isSlowSkill(m: CatalogMovement): boolean {
  return CARDIO_EXCLUDED_IDS.has(m.id);
}

/** Intentions qui exigent qu'un slot les porte. */
const SLOT_INTENTIONS: ReadonlySet<Intention> = new Set<Intention>(['force', 'gym', 'core', 'engine', 'run']);

/**
 * Le mouvement (avec sa bande) porte-t-il l'intention ? Toujours `true` pour les intentions sans exigence de slot.
 * Engine et Run ont en plus une exigence de quantité vérifiée après ajustement (`engineShare`, `RUN_MIN_M`).
 */
export function carriesIntention(params: IntentionParams, m: CatalogMovement, band: Band, sk: SkeletonRef): boolean {
  switch (params.intention) {
    case 'force': return FORCE_FAMILIES.has(m.family) && m.loads !== null && band === forceBand(params, sk);
    case 'gym': return m.family === 'gym' && m.pattern.some((p) => p === 'pull_v' || p === 'push_v');
    case 'core': return m.pattern.includes('core');
    case 'engine': return m.family === 'erg' || m.family === 'run';
    case 'run': return m.family === 'run';
    default: return true;
  }
}

/** Part du temps de travail estimé (catégorie donnée) portée par les ergs et la course ; les slots rotatifs pèsent 1/rounds. */
export function engineShare(catalog: Catalog, block: GeneratedBlock, category: Category): number {
  let total = 0;
  let engine = 0;
  const rounds = block.rounds ?? 1;
  for (const gm of block.movements) {
    const w = (gm.round !== undefined ? 1 / rounds : 1) * movementSeconds(gm, category);
    total += w;
    const fam = movementById(catalog, gm.id)?.family;
    if (fam === 'erg' || fam === 'run') engine += w;
  }
  return total > 0 ? engine / total : 0;
}

function effectiveBand(sk: Skeleton, params: GenerateParams): Band {
  return constrainBand(sk.band_by_intention[params.intention] ?? DEFAULT_BAND[params.intention], params, sk);
}

// ─── Sélection des squelettes ────────────────────────────────────────────────

function formatsFor(choice: FormatChoice | undefined): SkeletonFormat[] | null {
  if (!choice || choice === 'surprise') return null;
  return FORMAT_CHOICES[choice];
}

function durationRange(sk: Skeleton, variant: SkeletonVariant | null, entry: GenerateRequest['entry']): [number, number] | null {
  const [declaredMin, declaredMax] = variant?.duration_range ?? sk.duration_range ?? [Math.min(...sk.durations), Math.max(...sk.durations)];
  const min = entry === 'after_class' ? Math.max(15, declaredMin) : declaredMin;
  const max = entry === 'after_class' ? Math.min(20, declaredMax) : declaredMax;
  return min <= max ? [min, max] : null;
}

const USUAL_DURATIONS = [8, 10, 12, 15, 16, 18, 20, 25, 30];

function usualDurations([min, max]: [number, number]): number[] {
  return USUAL_DURATIONS.filter((duration) => duration >= min && duration <= max);
}

/**
 * « Surprends-moi » choisit d'abord une famille d'écran, puis un sous-format,
 * uniformément parmi ceux que la banque sait servir pour l'intention. Ce choix
 * est conservé pendant toute la recherche de composition.
 */
function candidatePool(ctx: Ctx, params: GenerateRequest, bank: SkeletonBank, rng: RNG): Skeleton[] | null {
  const banned = new Set((params.skeleton_not ?? []).map((id) => id.split(':')[0]));
  const all = bank.skeletons.filter((s) =>
    s.discipline === params.discipline
    && !banned.has(s.id)
    && s.intentions.includes(params.intention)
    && durationRange(s, null, params.entry) !== null
    && (!ctx.afterClass && !ctx.exclude.size || (s.variants ?? [null]).some((variant) =>
      durationRange(s, variant, params.entry) !== null && canComposeSlots(ctx, s, variant))));
  const choices = (Object.keys(FORMAT_CHOICES) as Array<Exclude<FormatChoice, 'surprise'>>)
    .filter((choice) => all.some((s) => FORMAT_CHOICES[choice].includes(s.format)));
  const requested = params.format && params.format !== 'surprise' ? params.format : null;
  if (requested && !choices.includes(requested)) return null;
  const choice = requested ?? (choices.length ? rng.pick(choices) : null);
  if (!choice) return null;
  const formats = FORMAT_CHOICES[choice].filter((format) => all.some((s) => s.format === format));
  if (!formats.length) return null;
  const format = rng.pick(formats);
  return all.filter((s) => s.format === format);
}

function canComposeSlots(ctx: Ctx, sk: Skeleton, variant: SkeletonVariant | null): boolean {
  const source = variant?.slots ?? sk.slots;
  const rounds = variant?.rounds ?? sk.rounds;
  const rotations = typeof rounds === 'object' && rounds.min >= 4 ? rounds.min : 1;
  const slots = source.flatMap<{ slot: Slot; index: number; round: number | undefined }>((slot, index) => slot.rotate_per_round && rotations > 1
    ? Array.from({ length: rotations }, (_, r) => ({ slot, index, round: r + 1 }))
    : [{ slot, index, round: undefined }]);
  const band = effectiveBand(sk, ctx.params);
  const small = sk.discipline === 'functional' && slots.length <= 3;
  const pools = slots.map(({ slot }) => ctx.catalog.movements.filter((m) =>
    matchesPick(ctx, slot, m, [], sk, small) === null && !gymRecordMissing(ctx, m)));
  const visit = (index: number, picked: Picked[]): boolean => {
    if (index === slots.length) return !SLOT_INTENTIONS.has(ctx.params.intention)
      || picked.some((p) => carriesIntention(ctx.params, p.m, p.band, sk));
    const { slot, index: slotIndex, round } = slots[index];
    if (slot.optional && sk.station_count && picked.length >= (sk.station_count.min ?? slots.length)
      && visit(index + 1, picked)) return true;
    return pools[index].some((m) => matchesPick(ctx, slot, m, picked, sk, small) === null
      && visit(index + 1, [...picked, { m, slot, index: slotIndex, round, unit: pickUnit(slot, m)!, band, qty: 1 }]));
  };
  return visit(0, []);
}

/** Les appels à durée explicite conservent leurs paliers format, durée ±5, squelette. */
function candidateTiers(params: GenerateParams, bank: SkeletonBank): Array<{ list: Skeleton[]; relaxations: string[] }> {
  const banned = new Set((params.skeleton_not ?? []).map((id) => id.split(':')[0]));
  const all = bank.skeletons.filter((s) => s.discipline === params.discipline && !banned.has(s.id)
    && (s.format !== 'chipper' || s.durations.includes(params.budget_min)));
  const base = all.filter((s) => s.intentions.includes(params.intention));
  const formats = formatsFor(params.format);
  const near = (d: number) => Math.abs(d - params.budget_min) <= 5;
  const acDur = (s: Skeleton) => params.entry !== 'after_class' || s.durations.some((d) => AFTER_CLASS_DURATIONS.includes(d));
  const steps: Array<[string[], Skeleton[], (s: Skeleton) => boolean]> = [
    [[], base, (s) => s.durations.includes(params.budget_min) && (!formats || formats.includes(s.format)) && acDur(s)],
    [['format'], base, (s) => s.durations.includes(params.budget_min) && acDur(s)],
    [['format', 'duration±5'], base, (s) => s.durations.some(near) && acDur(s)],
    [['format', 'skeleton'], all, (s) => s.durations.includes(params.budget_min) && acDur(s)],
    [['format', 'skeleton', 'duration±5'], all, (s) => s.durations.some(near) && acDur(s)],
  ];
  const tiers: Array<{ list: Skeleton[]; relaxations: string[] }> = [];
  for (const [relaxations, pool, keep] of steps) {
    const list = pool.filter(keep);
    const key = list.map((x) => x.id).join(',');
    if (list.length && !tiers.some((t) => t.list.map((x) => x.id).join(',') === key)) tiers.push({ list, relaxations });
  }
  return tiers;
}

/** Tirages consécutifs ratés sur un palier avant de passer au palier plus relâché. */
export const TIER_ATTEMPTS = 50;
/**
 * Même budget quand l'athlète a CHOISI un format (G1). Avec 50 essais, un palier
 * exact à candidat unique — `triplet_rounds_for_time` en Force sur 20 min —
 * abandonnait trois fois sur quatre avant d'avoir trouvé une composition qui
 * tient la durée, et un EMOM sortait à la place d'un For time demandé.
 */
export const TIER_ATTEMPTS_EXPLICIT = 200;

// ─── Tirage des mouvements ───────────────────────────────────────────────────

function pickUnit(slot: Slot, m: CatalogMovement): Unit | null {
  const want = slot.pick.unit ?? (m.family === 'erg' ? slot.pick.erg_unit : undefined);
  if (want) return m.units_allowed.includes(want) ? want : null;
  return m.unit_default;
}

function matchesPick(ctx: Ctx, slot: Slot, m: CatalogMovement, picked: Picked[], sk: SkeletonRef, functionalSmall: boolean): string | null {
  const p = slot.pick;
  const format = sk.format;
  if (!m.active) return 'inactive';
  if (RACK_ONLY_IDS.has(m.id) && !rackAllowed(sk)) return 'rack_format';
  if (weightFor(m, ctx.params.discipline, ctx.params.entry) <= 0) return 'zero_weight';
  if (ctx.subOnly.has(m.id)) return 'substitution_only';
  if (p.ids && !p.ids.includes(m.id)) return 'ids';
  if (p.family && !p.family.includes(m.family)) return 'family';
  if (p.modality && !p.modality.includes(m.modality)) return 'modality';
  if (p.pattern_any && !m.pattern.some((x) => p.pattern_any!.includes(x))) return 'pattern_any';
  if (p.pattern_not && m.pattern.some((x) => p.pattern_not!.includes(x))) return 'pattern_not';
  if (ctx.params.pattern_not && m.pattern.some((x) => ctx.params.pattern_not!.includes(x))) return 'session_pattern_not';
  if (isExcluded(ctx, m)) return 'excluded';
  if (equipmentExcluded(ctx, m)) return 'equipment_excluded';
  if (ctx.params.intention === 'cardio' && isSlowSkill(m)) return 'cardio_slow_skill';
  const unit = pickUnit(slot, m);
  if (unit === null) return 'unit';
  // « Après ma classe » : 21-15-9 et échelles comptent des reps, jamais les secondes d'un mouvement propre à cette entrée
  if (m.weight_after_class && unit === 's' && slot.qty === 'scheme') return 'seconds_in_scheme';
  if (!m.rep_ranges) return 'no_ranges';
  if (ctx.params.intention === 'run' && m.family === 'run' && slot.qty === 'range' && (m.rep_ranges[unit]?.[RANGE_FORMAT[format]]?.[1] ?? 0) < RUN_MIN_M) return 'run_too_short';
  if (ctx.afterClass) {
    const carrier = ctx.afterClass.intentionExempt === true && carriesIntention(ctx.params, m, 'light', sk);
    if (!carrier && m.pattern.some((x) => ctx.afterClass!.patterns.has(x))) return 'after_class_pattern';
    if (!carrier && ctx.afterClass.families.has(m.family)) return 'after_class_family';
  }
  const repeatedRun = format === 'continuous' && m.family === 'run' && picked.at(-1)?.m.family !== 'run';
  if (picked.some((q) => q.m.id === m.id) && !repeatedRun && !slot.allow_repeat) return 'duplicate';
  if (p.pattern_not_of_slot !== undefined) {
    const other = picked.find((q) => q.index === p.pattern_not_of_slot);
    if (other && primaryPattern(other.m) === primaryPattern(m)) return 'pattern_not_of_slot';
  }
  if (p.no_shared_high_grip_with !== undefined) {
    const other = picked.find((q) => q.index === p.no_shared_high_grip_with);
    if (other && other.m.grip === 'high' && m.grip === 'high') return 'shared_high_grip';
  }
  const prev = picked.length ? picked[picked.length - 1] : undefined;
  if (prev && prev.round === undefined) {
    // `mono` exempté : la banque enchaîne volontairement run → erg (Hybrid) ; les ergs sont bornés par `consecutive_erg`.
    if (primaryPattern(prev.m) === primaryPattern(m) && primaryPattern(m) !== 'mono') return 'consecutive_pattern';
    if (prev.m.grip === 'high' && m.grip === 'high') return 'consecutive_grip';
    if ((format === 'stations' || format === 'emom') && prev.m.shoulder_load === 'high' && m.shoulder_load === 'high') return 'consecutive_shoulder';
    if (prev.m.family === 'erg' && m.family === 'erg' && (format === 'stations' || format === 'continuous')) return 'consecutive_erg';
  }
  if (functionalSmall && m.family === 'barbell' && picked.some((q) => q.m.family === 'barbell')) return 'second_barbell';
  return null;
}

/**
 * Tire un mouvement pour le slot. Un mouvement dont le matériel est exclu reste tirable
 * s'il a une version sans matériel (`EQUIPMENT_FALLBACK`) : c'est elle qui est retenue.
 * `need` restreint le tirage aux mouvements qui satisfont l'intention (dernier slot libre).
 */
/**
 * B10 (lot B) — les records gymniques du profil priment sur la catégorie pour
 * les variantes gymniques. Un mouvement dont le record est absent ou à 0 descend
 * sa chaîne de substitution (`rx` → `inter` → `scaled`, un cran à la fois :
 * Ring Muscle-up → Bar Muscle-up → Chest-to-Bar → Pull-ups → Banded Pull-ups)
 * jusqu'au premier mouvement qui a un record, ou qui n'en demande pas.
 *
 * Volume : jamais plus de 50 % du record dans une même série ou un même round
 * (record 30 → 15 par round, record 12 → 6). Le total du WOD n'est borné que
 * par les plafonds de volume existants — un plafond par WOD (60 %) faisait
 * disparaître les tractions strictes sous 50 de record (mesuré le 19/09/2026).
 */
export const GYM_RECORD_FRACTION = 0.5;

function gymRecordMissing(ctx: Ctx, m: CatalogMovement): boolean {
  const rec = ctx.params.gym_records;
  if (!rec || m.family !== 'gym') return false;
  const r = rec[m.id];
  return r !== undefined && r <= 0;
}

function gymSubstitute(ctx: Ctx, m: CatalogMovement): CatalogMovement {
  let cur = m;
  for (let i = 0; i < 8 && gymRecordMissing(ctx, cur); i++) {
    const s = cur.substitutions;
    // un cran vers le bas : la première substitution qui n'est pas le mouvement lui-même
    const nextId = [s?.rx, s?.inter, s?.scaled].find((id) => id && id !== cur.id) ?? null;
    const next = nextId ? movementById(ctx.catalog, nextId) : null;
    if (!next) break;
    cur = next;
  }
  return cur;
}

/** Un cran de substitution vers le bas, même famille, pas déjà tiré, avec record ou sans record demandé. */
function gymDown(ctx: Ctx, m: CatalogMovement, picked: ReadonlyArray<Picked>): CatalogMovement | null {
  const s = m.substitutions;
  const nextId = [s?.rx, s?.inter, s?.scaled].find((id) => id && id !== m.id) ?? null;
  const next = nextId ? movementById(ctx.catalog, nextId) : null;
  if (!next || next.family !== m.family || picked.some((p) => p.m.id === next.id)) return null;
  return gymRecordMissing(ctx, next) ? gymDown(ctx, next, picked) : next;
}

function drawMovement(
  ctx: Ctx, slot: Slot, index: number, picked: Picked[], sk: SkeletonRef, functionalSmall: boolean,
  need?: (m: CatalogMovement) => boolean,
): CatalogMovement {
  const reasons: Record<string, number> = {};
  const resolve = (m: CatalogMovement): CatalogMovement | null => {
    const r = matchesPick(ctx, slot, m, picked, sk, functionalSmall);
    if (r === null) return m;
    if (r === 'equipment_excluded' && EQUIPMENT_FALLBACK[m.id]) {
      const fb = movementById(ctx.catalog, EQUIPMENT_FALLBACK[m.id]);
      if (fb && matchesPick(ctx, slot, fb, picked, sk, functionalSmall) === null) return fb;
    }
    reasons[r] = (reasons[r] ?? 0) + 1;
    return null;
  };
  const pool: Array<{ drawn: CatalogMovement; use: CatalogMovement }> = [];
  const seen = new Set<string>();
  for (const m of ctx.catalog.movements) {
    let use = resolve(m);
    if (!use) continue;
    // B10 : record gymnique absent → variante accessible, qui doit tenir dans le slot elle aussi
    const sub = gymSubstitute(ctx, use);
    // sans record ni variante accessible, le mouvement ne sort pas
    if (gymRecordMissing(ctx, sub)) { reasons.gym_record = (reasons.gym_record ?? 0) + 1; continue; }
    if (sub !== use) {
      if (matchesPick(ctx, slot, sub, picked, sk, functionalSmall) !== null) { reasons.gym_record = (reasons.gym_record ?? 0) + 1; continue; }
      use = sub;
    }
    if (need && !need(use)) { reasons.intention = (reasons.intention ?? 0) + 1; continue; }
    if (seen.has(use.id)) continue;
    seen.add(use.id);
    pool.push({ drawn: m, use });
  }
  const hit = ctx.rng.pickWeighted(pool, (x) => weightFor(x.drawn, ctx.params.discipline, ctx.params.entry));
  if (!hit) throw new Reject(`slot_${index}_empty:${Object.keys(reasons).sort().join(',')}`);
  return hit.use;
}

function calculatedRange(range: [number, number], m: CatalogMovement, unit: Unit): [number, number] {
  const min = roundCalculatedQuantity(Math.max(1, range[0]), unit, m.family, 'up');
  const max = roundCalculatedQuantity(range[1], unit, m.family, 'down');
  if (min > max) throw new Reject(`quantity_range:${m.id}`);
  return [min, max];
}

function calculatedQty(q: number, m: CatalogMovement, unit: Unit, range: [number, number]): number {
  const [min, max] = calculatedRange(range, m, unit);
  return clamp(roundCalculatedQuantity(q, unit, m.family), min, max);
}

function rangeFor(ctx: Ctx, slot: Slot, m: CatalogMovement, unit: Unit, format: SkeletonFormat, band: Band): [number, number] {
  const heavyStation = ctx.params.intention === 'force' && band === 'heavy' && m.loads && unit === 'reps' && RACK_FORMATS.has(format);
  let r = slot.reps_range ?? (heavyStation ? [...HEAVY_STATION_REPS] as [number, number] : m.rep_ranges?.[unit]?.[RANGE_FORMAT[format]]);
  if (!r) throw new Reject(`no_range:${m.id}:${unit}`);
  if (slot.qty_max !== undefined && slot.qty_max < r[1]) r = [Math.min(r[0], slot.qty_max), slot.qty_max];
  if (m.family === 'sled' && unit === 'm' && CONTINUOUS_FORMATS.has(format)) {
    r = [r[0], Math.min(r[1], 50)];
  }
  if (ctx.params.intention === 'run' && m.family === 'run' && unit === 'm') {
    if (r[1] < RUN_MIN_M) throw new Reject(`run_too_short:${m.id}`);
    r = [Math.max(r[0], RUN_MIN_M), r[1]];
  }
  return calculatedRange(r, m, unit);
}

function drawFixed(ctx: Ctx, slot: Slot, m: CatalogMovement, unit: Unit): number {
  if (slot.fixed_by_id && slot.fixed_by_id[m.id] !== undefined) return slot.fixed_by_id[m.id];
  if (slot.fixed !== undefined) return slot.fixed;
  if (slot.fixed_range) return calculatedQty(ctx.rng.int(slot.fixed_range[0], slot.fixed_range[1]), m, unit, slot.fixed_range);
  throw new Reject(`fixed_missing:${m.id}`);
}

function clamp(v: number, lo: number, hi: number): number { return Math.min(hi, Math.max(lo, v)); }

// ─── Construction d'un bloc ──────────────────────────────────────────────────

interface Draft {
  sk: Skeleton;
  variantId: string | null;
  slots: Slot[];
  band: Band;
  picked: Picked[];
  rounds: number | null;
  scheme?: number[];
  ladder?: GeneratedBlock['ladder'];
  rest?: GeneratedBlock['rest'];
  restSpec?: Skeleton['rest'];
  stations?: number;
}

function activeSlots(ctx: Ctx, sk: Skeleton, variant: SkeletonVariant | null): Slot[] {
  const src = variant ? variant.slots : sk.slots;
  const sc = sk.station_count;
  if (!sc) return src;
  let n: number;
  if (sc.by_duration && sc.by_duration[ctx.params.budget_min] !== undefined) n = sc.by_duration[ctx.params.budget_min];
  else if (sc.min !== undefined && sc.max !== undefined) n = ctx.rng.int(sc.min, sc.max);
  else n = src.length;
  const required = src.filter((s) => !s.optional);
  const optional = src.filter((s) => s.optional);
  const chosen = new Set<Slot>(required);
  for (const o of optional) if (chosen.size < n) chosen.add(o);
  return src.filter((s) => chosen.has(s));
}

function pickRounds(ctx: Ctx, sk: Skeleton, variant: SkeletonVariant | null, band: Band): number[] {
  const r = variant?.rounds ?? sk.rounds;
  if (!r || r === 'amrap') return [0];
  if (r === 'scheme') return [(variant?.scheme ?? sk.scheme_by_band?.[band] ?? sk.scheme ?? []).length];
  const max = Math.min(r.max, sk.max_rounds_by_band?.[band] ?? r.max);
  const list: number[] = [];
  for (let i = r.min; i <= max; i++) list.push(i);
  return ctx.rng.shuffle(list);
}

function toGenerated(ctx: Ctx, d: Draft, p: Picked): GeneratedMovement {
  const cats = categoriesFor(ctx.params.discipline);
  const loads: GeneratedMovement['loads_by_category'] = {};
  const subs: GeneratedMovement['substitutions_by_category'] = {};
  const vars: GeneratedMovement['variant_by_category'] = {};
  const cad: GeneratedMovement['cadence_by_category'] = {};
  for (const c of cats) {
    loads[c] = p.m.loads ? loadsFor(p.m, c, p.band) : null;
    const subId = substitutionFor(p.m, c);
    subs[c] = subId && subId !== p.m.id ? (movementById(ctx.catalog, subId)?.name ?? null) : null;
    const ref = functionalRef(c);
    vars[c] = d.sk.allow_variant_up && p.m.variant_up && isFunctionalCategory(c) && (ref === 'elite' || ref === 'pro')
      ? (movementById(ctx.catalog, p.m.variant_up)?.name ?? null)
      : null;
    const cd = cadenceFor(p.m, c, p.unit);
    if (cd === undefined) throw new Reject(`no_cadence:${p.m.id}:${p.unit}`);
    cad[c] = cd;
  }
  return {
    id: p.m.id,
    name: p.m.name,
    unit: p.unit,
    qty: p.qty,
    ...(p.scheme ? { scheme: p.scheme } : {}),
    ...(p.round !== undefined ? { round: p.round } : {}),
    ...(p.slot.qty === 'minute' ? { per_minute: true } : {}),
    cadence_by_category: cad,
    load_band: p.m.loads ? p.band : null,
    loads_by_category: loads,
    substitutions_by_category: subs,
    variant_by_category: vars,
    load_unit: p.m.load_unit,
    badge_key: p.m.badge_key,
  };
}

function blockOf(ctx: Ctx, d: Draft): GeneratedBlock {
  return {
    kind: 'wod',
    format: d.sk.format,
    rounds: d.rounds,
    timecap: null,
    ...(d.scheme ? { scheme: d.scheme } : {}),
    ...(d.ladder ? { ladder: d.ladder } : {}),
    ...(d.rest ? { rest: d.rest } : {}),
    ...(d.stations ? { stations: d.stations } : {}),
    movements: d.picked.map((p) => toGenerated(ctx, d, p)),
  };
}

function within(est: number, budget: number): boolean {
  return Math.abs(est - budget) / budget <= TOLERANCE + 1e-9;
}

/** Ajuste les quantités « range » d'un facteur, bornées par leur plage ; retourne false si rien n'a bougé. */
function scaleRanges(d: Draft, factor: number): boolean {
  let moved = false;
  for (const p of d.picked) {
    if (!p.range) continue;
    const next = calculatedQty(p.qty * factor, p.m, p.unit, p.range);
    if (next !== p.qty) { p.qty = next; moved = true; }
  }
  return moved;
}

function refBlock(ctx: Ctx, d: Draft): GeneratedBlock { return blockOf(ctx, d); }

/** Formats à volume fixe : ajuste rounds et quantités pour tomber dans ±10 % du budget. */
function fitFixedVolume(ctx: Ctx, d: Draft, roundsCandidates: number[]): void {
  const budgetS = ctx.params.budget_min * 60;
  for (const rounds of roundsCandidates) {
    d.rounds = rounds > 1 ? rounds : null;
    for (let iter = 0; iter < 4; iter++) {
      const est = fixedWorkSeconds(refBlock(ctx, d), ctx.ref);
      if (ctx.durationRange) {
        const durations = usualDurations(ctx.durationRange)
          .filter((duration) => within(est / 60, duration));
        if (durations.length) {
          ctx.params.budget_min = ctx.rng.pick(durations);
          return;
        }
      }
      if (within(est / 60, ctx.params.budget_min)) return;
      if (!scaleRanges(d, budgetS / est)) break;
    }
  }
  throw new Reject('duration_fixed');
}

function fitInterval(ctx: Ctx, d: Draft, roundsCandidates: number[]): void {
  const budgetS = ctx.params.budget_min * 60;
  const rest = d.sk.rest ?? {};
  const variantRest = d.variantId ? d.sk.variants?.find((v) => v.id === d.variantId)?.rest : undefined;
  const r = { ...rest, ...variantRest };
  if (r.every_s !== undefined) {
    const everyList = Array.isArray(r.every_s) ? ctx.rng.shuffle([...r.every_s]) : [r.every_s];
    const frac = d.sk.max_work_fraction ?? 0.65;
    for (const every of everyList) {
      for (const rounds of roundsCandidates) {
        d.rounds = rounds;
        d.rest = { every_s: every };
        const total = every * rounds;
        if (total > budgetS || !within(total / 60, ctx.params.budget_min)) continue;
        const targetWork = every * frac * 0.85;
        for (let iter = 0; iter < 4; iter++) {
          const work = roundSeconds(refBlock(ctx, d), ctx.ref);
          if (work <= every * frac) return;
          if (work > every * frac || iter === 0) { if (!scaleRanges(d, targetWork / work)) break; } else break;
        }
      }
    }
    throw new Reject('duration_interval');
  }
  const restS = typeof r.rest_s === 'number' ? r.rest_s : 60;
  for (const rounds of roundsCandidates) {
    d.rounds = rounds;
    d.rest = { rest_s: restS };
    const work = roundSeconds(refBlock(ctx, d), ctx.ref);
    const total = rounds * work + restS * (rounds - 1);
    if (total <= budgetS && within(total / 60, ctx.params.budget_min)) return;
  }
  throw new Reject('duration_interval_rest');
}

function fitAmrap(ctx: Ctx, d: Draft): void {
  const budgetS = ctx.params.budget_min * 60;
  // cible : 3 à 10 rounds attendus pour la catégorie de référence
  for (let iter = 0; iter < 4; iter++) {
    const rs = roundSeconds(refBlock(ctx, d), ctx.ref);
    const rounds = budgetS / rs;
    if (rounds >= 3 && rounds <= 10) return;
    const target = rounds < 3 ? budgetS / 4 : budgetS / 8;
    if (!scaleRanges(d, target / rs)) break;
  }
  throw new Reject('amrap_round_length');
}

/**
 * Reps par station d'un mouvement en bande lourde, en Force, sur un EMOM, des
 * intervalles ou des stations : 3 à 5, quelle que soit l'estimation de cadence.
 * La borne de temps de la station (40 s) laissait passer 7 à 8 front squats
 * lourds par minute ; la cadence par bande n'y suffisait pas. Une station
 * lourde se compte en reps, pas en secondes (Nab, 18/09/2026).
 */
export const HEAVY_STATION_REPS: readonly [number, number] = [3, 5];

function capHeavyStationReps(ctx: Ctx, d: Draft): void {
  if (ctx.params.intention !== 'force') return;
  const [lo, hi] = HEAVY_STATION_REPS;
  for (const p of d.picked) {
    if (p.band !== 'heavy' || p.unit !== 'reps' || !p.m.loads) continue;
    if (p.range && (p.range[0] > hi || p.range[1] < lo)) throw new Reject(`heavy_station_reps:${p.m.id}`);
    p.qty = Math.min(hi, Math.max(lo, p.qty));
  }
}

function fitEmom(ctx: Ctx, d: Draft): void {
  const everyList = Array.isArray(d.restSpec?.every_s) ? d.restSpec.every_s : [d.restSpec?.every_s ?? 60];
  const every = everyList.find((interval) => {
    const cycle = interval * d.picked.length;
    const durations = ctx.durationRange
      ? seq(Math.ceil(ctx.durationRange[0]), Math.floor(ctx.durationRange[1]), 1)
      : [ctx.params.budget_min];
    return durations.some((duration) => duration * 60 % cycle === 0 && duration * 60 >= cycle * 2);
  });
  if (every === undefined) throw new Reject('emom_no_complete_cycles');
  const maxWork = d.sk.max_station_work_s ?? every * 0.65;
  d.rest = { every_s: every };
  const cycle = every * d.picked.length;
  if (ctx.durationRange) {
    const [min, max] = ctx.durationRange;
    const durations = seq(Math.ceil(min), Math.floor(max), 1)
      .filter((duration) => duration * 60 % cycle === 0 && duration * 60 >= cycle * 2);
    if (!durations.length) throw new Reject('emom_no_complete_cycles');
    ctx.params.budget_min = ctx.rng.pick(durations);
  }
  d.rounds = ctx.params.budget_min * 60 / cycle;
  if (!Number.isInteger(d.rounds)) throw new Reject('emom_incomplete_cycle');
  if (d.rounds < 2) throw new Reject('emom_too_short');
  for (const p of d.picked) {
    const m = toGenerated(ctx, d, p);
    for (let iter = 0; iter < 4; iter++) {
      const work = movementSeconds({ ...m, qty: p.qty }, ctx.ref);
      if (work <= maxWork && work >= maxWork * 0.4) break;
      if (!p.range) { if (work > maxWork) throw new Reject('emom_station_too_long'); break; }
      const next = calculatedQty(p.qty * ((maxWork * 0.8) / work), p.m, p.unit, p.range);
      if (next === p.qty) { if (work > maxWork) throw new Reject('emom_station_too_long'); break; }
      p.qty = next;
    }
  }
}

function fitStations(ctx: Ctx, d: Draft): void {
  const rest = d.restSpec ?? {};
  const works = Array.isArray(rest.work_s) ? seq(rest.work_s[0], rest.work_s[1], 15) : [rest.work_s ?? 60];
  const rests = Array.isArray(rest.rest_s) ? seq(rest.rest_s[0], rest.rest_s[1], 15) : [rest.rest_s ?? 15];
  const roundsList = pickRounds(ctx, d.sk, null, d.band);
  const n = d.picked.length;
  const combos: Array<[number, number, number]> = [];
  for (const rounds of roundsList) for (const w of works) for (const r of rests) combos.push([rounds, w, r]);
  for (const [rounds, w, r] of ctx.rng.shuffle(combos)) {
    const total = (rounds * n * (w + r)) / 60;
    if (total <= ctx.params.budget_min && within(total, ctx.params.budget_min)) {
      d.rounds = rounds;
      d.rest = { work_s: w, rest_s: r };
      d.stations = n;
      for (const p of d.picked) {
        const cad = movementSeconds(toGenerated(ctx, d, p), ctx.ref, 1);
        if (p.slot.qty === 'range' || p.slot.qty === 'draw' || p.slot.fixed_range) {
          p.qty = calculatedQty((w * 0.9) / cad, p.m, p.unit, [1, Math.min(w / cad, p.slot.qty_max ?? Infinity)]);
        }
        if (p.qty * cad > w) throw new Reject(`station_target:${p.m.id}`);
      }
      return;
    }
  }
  throw new Reject('duration_stations');
}

function seq(a: number, b: number, step: number): number[] {
  const out: number[] = [];
  for (let v = a; v <= b; v += step) out.push(v);
  return out;
}

/**
 * Ladder ouverte : les paliers montent de `step` jusqu'au temps. `scheme` porte les
 * paliers attendus pour la référence (volume, signature) ; chaque catégorie s'arrête
 * à son propre palier (`ladderStep`), qui doit différer entre la plus basse et la plus haute.
 */
function fitLadder(ctx: Ctx, d: Draft): void {
  const base = d.sk.scheme ?? [];
  if (base.length < 2) throw new Reject('ladder_scheme_missing');
  const start = base[0];
  const step = base[1] - base[0];
  d.ladder = { start, step };
  d.rounds = null;
  d.scheme = [start, start + step];
  for (const p of d.picked) { p.scheme = d.scheme; p.qty = start * 2 + step; }
  const budgetS = ctx.params.budget_min * 60;
  const block = refBlock(ctx, d);
  const refStep = ladderStep(block, ctx.ref, budgetS);
  if (refStep < start + 2 * step) throw new Reject('ladder_too_short');
  const cats = categoriesFor(ctx.params.discipline);
  const lo = ladderStep(block, cats[0], budgetS);
  const hi = ladderStep(block, cats[cats.length - 1], budgetS);
  if (lo >= hi) throw new Reject('ladder_same_step_all_categories');
  d.scheme = [];
  for (let q = start; q <= refStep; q += step) d.scheme.push(q);
  const total = d.scheme.reduce((s, q) => s + q, 0);
  for (const p of d.picked) { p.scheme = d.scheme; p.qty = total; }
}

function fitDeathBy(ctx: Ctx, d: Draft): void {
  const main = d.picked.find((p) => p.slot.qty === 'minute');
  if (!main) throw new Reject('death_by_no_main');
  const cad = cadenceFor(main.m, ctx.ref, main.unit) ?? 0;
  const buy = d.picked.filter((p) => p !== main).reduce((s, p) => s + p.qty * (cadenceFor(p.m, ctx.ref, p.unit) ?? 0) + TRANSITION_S, 0);
  let minute = 0;
  for (let n = 1; n <= ctx.params.budget_min; n++) { if (buy + n * cad > 60) break; minute = n; }
  if (minute < Math.ceil(ctx.params.budget_min * 0.6)) throw new Reject('death_by_too_fast');
  d.rest = { every_s: 60 };
  d.rounds = null;
}

function fitContinuous(ctx: Ctx, d: Draft): void {
  const cycle = roundSeconds(refBlock(ctx, d), ctx.ref);
  const budgetS = ctx.params.budget_min * 60;
  if (budgetS / cycle < 1.5) throw new Reject('continuous_cycle_too_long');
  d.rounds = null;
  d.stations = d.picked.length;
}

function fitTabata(ctx: Ctx, d: Draft): void {
  const transition = ctx.params.budget_min >= 10 ? 60 : 0;
  d.rest = { work_s: 20, rest_s: 10, transition_s: transition };
  d.rounds = 8;
  const total = (2 * 8 * 30 + transition) / 60;
  if (total > ctx.params.budget_min || !within(total, ctx.params.budget_min)) throw new Reject('duration_tabata');
  for (const p of d.picked) p.qty = 0;
}

// ─── Assemblage ──────────────────────────────────────────────────────────────

/** Index du dernier slot dont le `pick` statique admet au moins un mouvement porteur de l'intention (-1 si aucun). */
function lastCarrierSlot(ctx: Ctx, sk: Skeleton, slots: Slot[], band: Band): number {
  if (!SLOT_INTENTIONS.has(ctx.params.intention)) return -1;
  for (let i = slots.length - 1; i >= 0; i--) {
    const p = slots[i].pick;
    const slotBand = p.band ? constrainBand(p.band, ctx.params, sk) : band;
    const ok = ctx.catalog.movements.some((m) =>
      m.active && weightFor(m, ctx.params.discipline, ctx.params.entry) > 0
      && (!p.ids || p.ids.includes(m.id))
      && (!p.family || p.family.includes(m.family))
      && (!p.modality || p.modality.includes(m.modality))
      && (!p.pattern_any || m.pattern.some((x) => p.pattern_any!.includes(x)))
      && (!p.pattern_not || !m.pattern.some((x) => p.pattern_not!.includes(x)))
      && carriesIntention(ctx.params, m, slotBand, sk));
    if (ok) return i;
  }
  return -1;
}

function buildDraft(ctx: Ctx, sk: Skeleton, variant: SkeletonVariant | null = null): Draft {
  const band = effectiveBand(sk, ctx.params);
  const slots = activeSlots(ctx, sk, variant);
  const format = sk.format;
  const functionalSmall = ctx.params.discipline === 'functional' && slots.length <= 3;
  const scheme = variant?.scheme ?? sk.scheme_by_band?.[band] ?? sk.scheme;
  const d: Draft = {
    sk,
    variantId: variant?.id ?? null,
    slots,
    band,
    picked: [],
    rounds: null,
    restSpec: variant?.rest ?? sk.rest,
  };
  const roundsCandidates = pickRounds(ctx, sk, variant, band);
  const rounds = roundsCandidates[0] || null;

  const intentionMet = () => !SLOT_INTENTIONS.has(ctx.params.intention) || d.picked.some((p) => carriesIntention(ctx.params, p.m, p.band, sk));
  const lastCarrier = lastCarrierSlot(ctx, sk, slots, band);
  slots.forEach((slot, index) => {
    const slotBand = slot.pick.band ? constrainBand(slot.pick.band, ctx.params, sk) : band;
    // dernier slot capable de porter l'intention : il doit la porter si aucun autre ne le fait encore
    const need = index === lastCarrier && !intentionMet()
      ? (m: CatalogMovement) => carriesIntention(ctx.params, m, slotBand, sk)
      : undefined;
    const m = drawMovement(ctx, slot, index, d.picked, sk, functionalSmall, need);
    const unit = pickUnit(slot, m)!;
    const base: Picked = { slot, index, m, unit, band: slotBand, qty: 0 };
    switch (slot.qty) {
      case 'range': {
        const r = rangeFor(ctx, slot, m, unit, format, slotBand);
        base.range = r;
        base.qty = calculatedQty(ctx.rng.int(r[0], r[1]), m, unit, r);
        break;
      }
      case 'draw': case 'fixed': base.qty = drawFixed(ctx, slot, m, unit); break;
      case 'scheme': {
        if (!scheme) throw new Reject('scheme_missing');
        if (format === 'chipper') base.qty = scheme[index] ?? scheme[scheme.length - 1];
        else { base.scheme = scheme; base.qty = scheme.reduce((s, q) => s + q, 0); }
        break;
      }
      case 'minute': base.qty = 1; break;
    }
    if (slot.rotate_per_round && rounds && rounds >= 4) {
      // un mouvement différent par round, tirage sans remise
      const extra: Picked[] = [];
      base.round = 1;
      for (let r = 2; r <= rounds; r++) {
        const mm = drawMovement(ctx, slot, index, [...d.picked, base, ...extra], sk, functionalSmall);
        const uu = pickUnit(slot, mm)!;
        const q: Picked = { slot, index, m: mm, unit: uu, band: slotBand, qty: 0, round: r };
        if (slot.qty === 'range') { q.range = rangeFor(ctx, slot, mm, uu, format, slotBand); q.qty = calculatedQty(ctx.rng.int(q.range[0], q.range[1]), mm, uu, q.range); }
        else q.qty = drawFixed(ctx, slot, mm, uu);
        extra.push(q);
      }
      d.picked.push(base, ...extra);
    } else {
      d.picked.push(base);
    }
  });
  if (format !== 'chipper' && scheme && !variant?.scheme) d.scheme = scheme;
  if (variant?.scheme) d.scheme = variant.scheme;
  if (CONTINUOUS_FORMATS.has(format) && d.picked.some((p) => p.m.family === 'sled' && p.unit === 'm' && p.qty > 50)) {
    throw new Reject('sled_passage_over_50m');
  }

  switch (format) {
    case 'amrap': fitAmrap(ctx, d); d.rounds = null; break;
    case 'emom': fitEmom(ctx, d); capHeavyStationReps(ctx, d); break;
    case 'interval': fitInterval(ctx, d, roundsCandidates); capHeavyStationReps(ctx, d); break;
    case 'stations': fitStations(ctx, d); capHeavyStationReps(ctx, d); break;
    case 'ladder':
      if (sk.ladder_mode === 'finite') {
        fitFixedVolume(ctx, d, [1]);
        d.rounds = null;
      } else fitLadder(ctx, d);
      break;
    case 'death_by': fitDeathBy(ctx, d); break;
    case 'continuous': fitContinuous(ctx, d); break;
    case 'tabata': fitTabata(ctx, d); break;
    case 'rounds_for_time': {
      const rotating = d.picked.some((p) => p.round !== undefined);
      fitFixedVolume(ctx, d, rotating ? [rounds ?? 1] : roundsCandidates);
      break;
    }
    case 'chipper':
      // un seul passage, schéma fixe : les stations à quantité libre s'ajustent, sinon le budget colle ou le squelette est rejeté
      fitFixedVolume(ctx, d, [1]);
      d.rounds = null;
      break;
    default:
      // for time à schéma fixe : pas d'alternative, le budget colle ou le squelette est rejeté
      fitFixedVolume(ctx, d, d.scheme ? [d.scheme.length] : [0]);
      d.rounds = null;
  }
  applyVolumeCaps(ctx, d);
  checkComposition(ctx, d);
  if (ctx.params.discipline === 'functional' && (d.picked.length < 2 || d.picked.length > 5)) {
    throw new Reject('functional_movement_count');
  }
  return d;
}

/**
 * §5.6 : un Hybrid contient un erg ou de la course ; un Functional contient de l'haltéro (W) ou de la gym (G).
 * Intention toujours honorée, quel que soit le format ou le palier de relâchement :
 * Force ⇒ un slot barre/KB/DB/sandbag/sled en bande lourde (`forceBand`) ; Gym ⇒ un slot famille gym pull_v / push_v ;
 * Core ⇒ un slot pattern core ; Cardio ⇒ aucun skill de `CARDIO_EXCLUDED_IDS` ; Cardio Functional ⇒ un mono ;
 * Engine ⇒ ergs + course ≥ 40 % du temps estimé ; Run ⇒ un segment de course ≥ 200 m par round.
 */
function checkComposition(ctx: Ctx, d: Draft): void {
  const { intention, discipline } = ctx.params;
  if (discipline === 'hybrid') {
    if (!d.picked.some((p) => p.m.family === 'erg' || p.m.family === 'run')) throw new Reject('hybrid_without_erg_or_run');
  } else {
    const has = (mod: Modality) => d.picked.some((p) => p.m.modality === mod);
    if (!has('W') && !has('G')) throw new Reject('functional_without_W_or_G');
    if (intention === 'cardio' && !has('M')) throw new Reject('intention_without_M');
  }
  if (intention === 'cardio' && d.picked.some((p) => isSlowSkill(p.m))) throw new Reject('cardio_slow_skill');
  if (SLOT_INTENTIONS.has(intention) && !d.picked.some((p) => carriesIntention(ctx.params, p.m, p.band, d.sk))) {
    throw new Reject(`intention_${intention}_unmet`);
  }
  if (intention === 'engine' && engineShare(ctx.catalog, refBlock(ctx, d), ctx.ref) < ENGINE_MIN_SHARE) throw new Reject('engine_share');
  if (intention === 'run' && !d.picked.some((p) => p.m.family === 'run' && p.unit === 'm' && p.qty >= RUN_MIN_M)) throw new Reject('run_segment_short');
}

/** Multiplicateur du volume d'un slot sur l'ensemble du WOD pour la catégorie de référence. */
function volumeMultiplier(ctx: Ctx, d: Draft, p: Picked): number {
  if (p.round !== undefined) return 1;
  const budgetS = ctx.params.budget_min * 60;
  switch (d.sk.format) {
    case 'rounds_for_time': case 'interval': case 'stations': case 'emom': return d.rounds ?? 1;
    case 'amrap': return Math.ceil(budgetS / roundSeconds(refBlock(ctx, d), ctx.ref));
    case 'continuous': return Math.ceil(budgetS / roundSeconds(refBlock(ctx, d), ctx.ref));
    case 'death_by': {
      const n = deathByMinute(refBlock(ctx, d), ctx.ref, ctx.params.budget_min);
      return p.slot.qty === 'minute' ? (n * (n + 1)) / 2 : n;
    }
    case 'tabata': return 0;
    default: return 1;
  }
}

/** Plafond §5.4 applicable à un slot (classe de mouvement × facteur de catégorie), ou `null`. */
export function movementCapFor(bank: SkeletonBank, m: CatalogMovement, band: Band, unit: Unit, category: Category): number | null {
  for (const c of bank.movement_caps) {
    if (c.unit !== unit) continue;
    const hit = c.ids ? c.ids.includes(m.id) : c.family === m.family && (!c.band || c.band === band);
    if (hit) return Math.floor(c.rx * VOLUME_CAP_FACTOR[category]);
  }
  return null;
}

/**
 * §5.4 : volume total par mouvement borné. Plafond générique par unité, modulé par la
 * famille (`FAMILY_CAP_FACTOR`), qu'une entrée de `movement_caps` REMPLACE quand elle
 * existe. Un dépassement réduit d'abord la quantité dans sa plage (formats à quantité
 * libre), sinon rejette le squelette. La durée est revérifiée dans `finalize`.
 */
function applyVolumeCaps(ctx: Ctx, d: Draft): void {
  // réduire un slot raccourcit le round (AMRAP, continu) et relève le multiplicateur des autres : on itère jusqu'à stabilité
  for (let pass = 0; pass < 4; pass++) if (!capPass(ctx, d)) return;
  if (capPass(ctx, d)) throw new Reject('volume_cap_unstable');
}

/** Une passe de plafonnement ; retourne `true` si une quantité a été réduite. */
function capPass(ctx: Ctx, d: Draft): boolean {
  const caps = ctx.bank.volume_caps[ctx.params.discipline][ctx.ref] ?? {};
  const tabata = d.sk.format === 'tabata';
  let changed = false;
  for (const p of d.picked) {
    const mult = volumeMultiplier(ctx, d, p);
    const perWod = tabata ? (8 * 20) / (cadenceFor(p.m, ctx.ref, p.unit) ?? 1) : p.qty * mult;
    // Le plafond de classe REMPLACE le générique : il doit pouvoir le relever
    // autant que le resserrer. Avec l'ancien `Math.min`, écrire 200 dans
    // `movement_caps` pour une famille plafonnée à 100 ne changeait rien.
    const specific = movementCapFor(ctx.bank, p.m, p.band, p.unit, ctx.ref);
    // B10 : jamais plus de 50 % du record gymnique dans une même série ou un même round
    const rec = p.unit === 'reps' ? ctx.params.gym_records?.[p.m.id] : undefined;
    if (rec && rec > 0 && !tabata) {
      const perSet = Math.max(1, Math.floor(rec * GYM_RECORD_FRACTION));
      const biggest = p.scheme ? Math.max(...p.scheme) : p.qty;
      if (biggest > perSet) {
        if (p.range && !p.scheme && perSet >= p.range[0]) {
          p.qty = calculatedQty(perSet, p.m, p.unit, [p.range[0], Math.min(p.range[1], perSet)]);
          changed = true;
          continue;
        }
        // la série minimale du format dépasse le record : la variante accessible prend la place
        const alt = gymDown(ctx, p.m, d.picked);
        if (!alt) throw new Reject(`gym_record:${p.m.id}`);
        p.m = alt;
        if (p.range) p.range = rangeFor(ctx, p.slot, alt, p.unit, d.sk.format, p.band);
        changed = true;
        continue;
      }
    }
    const cap = specific ?? genericCapFor(caps, p.m.family, p.unit) ?? Infinity;
    if (cap === Infinity || perWod <= cap) continue;
    if (!p.range || mult <= 0 || tabata) throw new Reject(`volume_cap:${p.m.id}`);
    const next = roundCalculatedQuantity(Math.floor(cap / mult), p.unit, p.m.family, 'down');
    if (next < p.range[0] || next >= p.qty) throw new Reject(`volume_cap:${p.m.id}`);
    p.qty = next;
    changed = true;
  }
  return changed;
}

function finalize(ctx: Ctx, d: Draft, tierRelaxations: string[], attempts: number, seed: number, langue: Langue): GeneratedWod {
  const block = blockOf(ctx, d);
  const ac = ctx.afterClass;
  const relaxations = ac?.intentionExempt && d.picked.some((p) => p.m.pattern.some((x) => ac.patterns.has(x)) || ac.families.has(p.m.family))
    ? [...tierRelaxations, 'after_class_pattern']
    : tierRelaxations;
  const refEst = estimateBlock(block, ctx.ref, ctx.params.budget_min);
  const finiteLadder = d.sk.format === 'ladder' && d.sk.ladder_mode === 'finite';
  if ((!TIME_BOUNDED.has(d.sk.format) || finiteLadder) && !within(refEst.minutes, ctx.params.budget_min)) throw new Reject('duration_final');
  if (d.sk.format === 'amrap') {
    const rounds = (ctx.params.budget_min * 60) / roundSeconds(block, ctx.ref);
    if (rounds < 3 || rounds > 10) throw new Reject('amrap_round_length');
  }
  const timeBounded = (!finiteLadder && TIME_BOUNDED.has(d.sk.format)) || d.sk.format === 'interval' || d.sk.score_type !== 'time';
  block.timecap = timeBounded ? null : Math.ceil(refEst.minutes * d.sk.cap_factor) * 60;
  const vest = ctx.params.discipline === 'hybrid' && ctx.params.vest && ctx.params.vest !== 'none'
    ? { mode: ctx.params.vest, load_kg_by_category: pickCats(ctx) }
    : null;
  const partial: Omit<GeneratedWod, 'estimate' | 'signature' | keyof EditorColumns> = {
    source: 'generator',
    generator: {
      version: ENGINE_VERSION,
      skeleton_id: d.sk.id + (d.variantId ? `:${d.variantId}` : ''),
      seed,
      catalog_version: ctx.catalog.version,
      bank_version: ctx.bank.version,
      relaxations,
      attempts,
    },
    discipline: ctx.params.discipline,
    entry: ctx.params.entry,
    intention: ctx.params.intention,
    format: d.sk.format,
    budget_min: ctx.params.budget_min,
    vest,
    blocks: [block],
    stimulus: { ...d.sk.stimulus, note: banqueVers(langue)(d.sk.stimulus.note) },
    score_type: d.sk.score_type,
    after_class: ctx.afterClass
      ? { excluded_patterns: [...ctx.afterClass.patterns].sort(), excluded_families: [...ctx.afterClass.families].sort() }
      : null,
  };
  const estimate = estimateAll({ ...partial, ...emptyEditor() }, langue);
  const wod: GeneratedWod = { ...emptyEditor(), ...partial, estimate, signature: '', v: 2 };
  wod.signature = signature(wod);
  return render(wod, langue);
}

function pickCats(ctx: Ctx): Partial<Record<Category, number>> {
  const out: Partial<Record<Category, number>> = {};
  for (const c of categoriesFor(ctx.params.discipline)) out[c] = VEST_LOAD_KG[c];
  return out;
}

function emptyEditor(): EditorColumns {
  return {
    title: '', description: '', wod_type: 'custom', block_name: 'wod', time_cap_seconds: null, rounds: null,
    notes: null, video_url: null, leaderboard_enabled: true, emom_interval_minutes: null,
    tabata_work_seconds: null, tabata_rest_seconds: null,
  };
}

// ─── API publique ────────────────────────────────────────────────────────────

/** `langue` ne change que le texte de la sortie (défaut `fr`, le texte enregistré) : jamais un tirage. */
export function generateBlocC(params: GenerateRequest, catalog: Catalog, bank: SkeletonBank, seed: number, langue: Langue = 'fr'): GeneratedWod {
  const rng = new RNG(seed);
  const ref = params.profile_category ?? referenceCategory({ discipline: params.discipline });
  const refOk = categoriesFor(params.discipline).includes(ref);
  const initialBudget = params.budget_min ?? (params.entry === 'after_class' ? 15 : 10);
  const normalized: GenerateParams = { ...params, budget_min: initialBudget };
  const ctx: Ctx = {
    params: normalized,
    catalog,
    bank,
    rng,
    ref: refOk ? ref : referenceCategory({ discipline: params.discipline }),
    exclude: new Set((params.exclude ?? []).map(norm)),
    afterClass: params.entry === 'after_class' && params.after_class
      ? afterClassFilter(catalog, params.after_class.day_movements)
      : null,
    subOnly: substitutionOnlyIds(catalog, params),
  };
  if (ctx.afterClass && SLOT_INTENTIONS.has(params.intention)) {
    const probe: SkeletonRef = { id: 'probe', format: 'emom' };
    const reachable = catalog.movements.some((m) => m.active && weightFor(m, params.discipline, params.entry) > 0 && !ctx.subOnly.has(m.id)
      && carriesIntention(normalized, m, 'light', probe)
      && !equipmentExcluded(ctx, m)
      && !m.pattern.some((x) => ctx.afterClass!.patterns.has(x))
      && !ctx.afterClass!.families.has(m.family));
    if (!reachable) ctx.afterClass.intentionExempt = true;
  }
  const athlete = params.budget_min === undefined;
  const pool = athlete ? candidatePool(ctx, params, bank, rng) : null;
  const tiers = athlete ? [] : candidateTiers(normalized, bank);
  if (!pool && !tiers.length) throw new NoValidWod(textes(langue).generation.aucunSquelette, { no_skeleton: 1 });
  const recent = new Set(params.recent_signatures ?? []);
  const reasons: Record<string, number> = {};
  let tier = 0;
  let tierFails = 0;
  const explicit = !!params.format && params.format !== 'surprise';
  const tierBudget = explicit ? TIER_ATTEMPTS_EXPLICIT : TIER_ATTEMPTS;
  const maxAttempts = athlete || !explicit ? MAX_ATTEMPTS : MAX_ATTEMPTS + TIER_ATTEMPTS_EXPLICIT;
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    if (!athlete && tierFails >= tierBudget && tier < tiers.length - 1) { tier++; tierFails = 0; }
    const list = pool ?? tiers[tier].list;
    const sk = rng.pick(list);
    const variants = sk.variants?.filter((v) => !athlete || (durationRange(sk, v, params.entry) !== null
      && (!ctx.afterClass && !ctx.exclude.size || canComposeSlots(ctx, sk, v)))) ?? [];
    const variant = variants.length ? rng.pick(variants) : null;
    const range = durationRange(sk, variant, params.entry);
    if (athlete && !range) continue;
    const durations = range
      ? sk.format === 'emom' ? seq(Math.ceil(range[0]), Math.floor(range[1]), 1) : usualDurations(range)
      : [];
    if (athlete && !durations.length) continue;
    const budget = params.budget_min ?? rng.pick(durations);
    ctx.params = { ...normalized, budget_min: budget };
    ctx.durationRange = athlete ? range! : undefined;
    try {
      const d = buildDraft(ctx, sk, variant);
      const wod = finalize(ctx, d, athlete ? [] : tiers[tier].relaxations, attempt, seed, langue);
      if (recent.has(wod.signature)) throw new Reject('recent_signature');
      return wod;
    } catch (e) {
      if (e instanceof Reject) { tierFails++; reasons[`${sk.id}:${e.reason}`] = (reasons[`${sk.id}:${e.reason}`] ?? 0) + 1; continue; }
      throw e;
    }
  }
  throw new NoValidWod(textes(langue).generation.aucunWod(maxAttempts), reasons);
}
