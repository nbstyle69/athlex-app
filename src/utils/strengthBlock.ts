/**
 * Bloc musculation : séries × reps × charge, sérialisé dans `description`.
 *
 * Les mouvements de WOD sont écrits « reps d'abord » (`21 Thruster (43 kg)`) et
 * c'est cette forme que le crédit de badges parse (`parseMovementLine`). Un bloc
 * de force est écrit « nom d'abord » :
 *
 *   Back Squat — 5 × 3 @ 80 %1RM — repos 2:00 — tempo 30X1
 *
 * L'absence de chiffre en tête est ce qui le rend invisible au crédit : les
 * parseurs de l'app déjà installée rendent `null` sur cette ligne, donc un bloc
 * de force n'invente ni reps ni badge, et reste lisible tel quel sans mise à
 * jour. `serializeStrength` garantit cette propriété (le nom est nettoyé de tout
 * chiffre de tête) ; le test de non-crédit la verrouille.
 */

import { annotateGymReps, gymPrLabel } from '../screens/home/gymZones';
import { weightliftingPrLabel } from '../screens/profile/prStorage';
import i18n from '../i18n';
import { oneRepMaxMovement, OneRepMaxFor } from './oneRepMaxBase';

export type StrengthLoadUnit = 'kg' | '%1RM';
/** Unité des « reps » : répétitions (défaut), secondes (gainage) ou mètres (carry). */
export type StrengthRepsUnit = 'reps' | 's' | 'm';
export type StrengthSide = 'jambe' | 'bras' | 'côté';

export interface StrengthEntry {
  name: string;
  sets: number;
  reps: number;
  /** `s` → « 3 × 30 s », `m` → « 3 × 40 m » ; absent = répétitions. */
  repsUnit?: StrengthRepsUnit;
  /** Exercice unilatéral : « 3 × 8 / jambe ». */
  perSide?: StrengthSide | null;
  /** Charge prescrite, dans `unit`. `null` = à l'appréciation de l'athlète. */
  load: number | null;
  /**
   * Un % du 1RM par série (nbstyle69/athlex-app#746) : « Front Squat — 3 × 2 @
   * 55 / 65 / 75 %1RM », autant de valeurs que de séries, deux au moins. Alors
   * `load` vaut `null` et `unit` « %1RM » : un code qui ignore `loads`
   * n'affiche aucune charge, jamais une fausse. Absent pour toute autre ligne.
   */
  loads?: number[];
  unit: StrengthLoadUnit;
  restSec: number | null;
  tempo: string | null;
  /**
   * Charge non numérique (« RPE 8 », « RM du jour », « +2,5 kg »), segment
   * `charge …`. Une ligne sans `load` mais avec `charge` reste un bloc de
   * force : elle commence par le nom, donc jamais créditée comme metcon.
   */
  loadNote?: string | null;
  /**
   * Mouvement de gymnastique prescrit en % du record (max unbroken) :
   * « Ring Muscle-up — 3 × 15 % du max ». Les reps viennent du record de
   * l'athlète (`gymRepsForPct`) ; `reps` vaut alors 0 (inconnues ici).
   */
  pctOfMax?: number;
  /**
   * Complexe (nbstyle69/AthleX-Manager#454) : « Complexe — 1 Deadlift + 1 Power
   * Clean — 5 × 1 @ 75 %1RM Power Clean ». `name` vaut « Complexe », `sets` × `reps`
   * sont les séries × répétitions du complexe entier. Un complexe n'a jamais de
   * 1RM propre : un %1RM se calcule sur celui de `refName`, ou sur `lightest`.
   */
  complex?: StrengthComplex;
}

export interface StrengthComplex {
  movements: { reps: number; name: string }[];
  /**
   * Mouvement de référence d'une charge en %1RM : un des mouvements, ou un autre
   * mouvement à 1RM (« Clean & Jerk ») ; `null` pour une charge en kg, libre ou `lightest`.
   */
  refName: string | null;
  /** « @ 70 %1RM le moins lourd » : la plus petite base des mouvements, propre à chaque athlète. */
  lightest?: true;
}

const SEP = ' — ';

/** Un bloc de force ne doit jamais commencer par un chiffre (cf. en-tête). */
function sanitizeName(name: string): string {
  // Un tiret entouré d'espaces est le séparateur de la ligne : il ne peut pas
  // rester dans le nom (« Toes-to-Bar » n'est pas concerné, son tiret est collé).
  return name.replace(/^[\d\s×x.,:—–-]+/, '').replace(/\s+[—–-]\s+/g, ' ').trim();
}

export function formatRest(sec: number): string {
  const m = Math.floor(sec / 60);
  const s = sec % 60;
  return m > 0 ? `${m}:${String(s).padStart(2, '0')}` : `${s}s`;
}

function parseRest(text: string): number | null {
  const raw = text.trim().toLowerCase().replace(/\s/g, '');
  const mmss = raw.match(/^(\d+):(\d{1,2})$/);
  if (mmss) return parseInt(mmss[1], 10) * 60 + parseInt(mmss[2], 10);
  const sec = raw.match(/^(\d+)s?$/);
  if (sec) return parseInt(sec[1], 10);
  return null;
}

/** Nom d'un complexe dans le texte du WOD (français, relu par le parseur). */
const COMPLEX_NAME = 'Complexe'; // i18n-ignore : texte du WOD enregistré, relu par parseStrengthLine

/** Référence « la plus petite base du complexe », à la place d'un nom de mouvement. */
const LIGHTEST = 'le moins lourd'; // i18n-ignore : texte du WOD enregistré, relu par parseStrengthLine

/** Fin commune : charge libre, repos, tempo (ordre du contrat). */
function serializeTails(e: StrengthEntry): string {
  let out = '';
  const loadNote = (e.loadNote ?? '').trim().replace(/\s+[—–-]\s+/g, ' ');
  if (loadNote) out += `${SEP}charge ${loadNote}`;
  if (e.restSec != null && e.restSec > 0) out += `${SEP}repos ${formatRest(e.restSec)}`;
  const tempo = (e.tempo ?? '').trim();
  if (tempo) out += `${SEP}tempo ${tempo}`;
  return out;
}

/** Référence nommée : un mouvement du complexe d'abord, sinon un mouvement à 1RM connu, sinon `null`. */
function complexRef(moves: StrengthComplex['movements'], name: string): string | null {
  const wanted = name.trim().toLowerCase();
  return moves.find(m => m.name.toLowerCase() === wanted)?.name ?? oneRepMaxMovement(wanted);
}

function serializeComplex(e: StrengthEntry, c: StrengthComplex): string {
  const moves = c.movements
    .map(m => ({ reps: Math.max(1, Math.round(m.reps)), name: sanitizeName(m.name).replace(/\s*\+\s*/g, ' ') }))
    .filter(m => m.name);
  if (moves.length < 2) return '';
  let out = `${COMPLEX_NAME}${SEP}${moves.map(m => `${m.reps} ${m.name}`).join(' + ')}`
    + `${SEP}${Math.max(1, Math.round(e.sets))} × ${Math.max(1, Math.round(e.reps))}`;
  if (e.load != null && e.load > 0) {
    if (e.unit === 'kg') out += ` @ ${e.load} kg`;
    else {
      const ref = c.lightest ? LIGHTEST : complexRef(moves, c.refName ?? '') ?? moves[moves.length - 1].name;
      out += ` @ ${e.load} %1RM ${ref}`;
    }
  }
  return out + serializeTails(e);
}

export function serializeStrength(e: StrengthEntry): string {
  if (e.complex) return serializeComplex(e, e.complex);
  const name = sanitizeName(e.name);
  if (!name) return '';
  const sets = Math.max(1, Math.round(e.sets));
  const reps = Math.max(1, Math.round(e.reps));
  let out = e.pctOfMax != null
    ? `${name}${SEP}${sets} × ${e.pctOfMax} % du max` // i18n-ignore : texte du WOD enregistré, relu par parseStrengthLine
    : `${name}${SEP}${sets} × ${reps}`;
  if (e.pctOfMax == null && e.repsUnit && e.repsUnit !== 'reps') out += ` ${e.repsUnit}`;
  if (e.pctOfMax == null && e.perSide) out += ` / ${e.perSide}`;
  if (e.pctOfMax == null && e.loads?.length) out += ` @ ${e.loads.join(' / ')} %1RM`;
  else if (e.pctOfMax == null && e.load != null && e.load > 0) out += ` @ ${e.load} ${e.unit}`;
  return out + serializeTails(e);
}

/** Repos, tempo et charge libre des segments de fin. */
function parseTails(tails: string[]): { restSec: number | null; tempo: string | null; loadNote: string | null } {
  let restSec: number | null = null;
  let tempo: string | null = null;
  let loadNote: string | null = null;
  for (const tail of tails) {
    const rest = tail.match(/^repos\s+(.+)$/i);
    if (rest) { restSec = parseRest(rest[1]); continue; }
    const tp = tail.match(/^tempo\s+(.+)$/i);
    if (tp) { tempo = tp[1].trim(); continue; }
    const ch = tail.match(/^charge\s+(.+)$/i);
    if (ch) loadNote = ch[1].trim();
  }
  return { restSec, tempo, loadNote };
}

/**
 * « Complexe — 1 Deadlift + 1 Power Clean — 5 × 1 @ 75 %1RM Power Clean ».
 * Deux mouvements au moins, chacun avec ses reps ; charge en kg, en %1RM d'un
 * des mouvements (sans mouvement nommé : le dernier, défaut du Manager), d'un
 * autre mouvement à 1RM ou du « moins lourd », ou aucune. Toute autre forme : `null` (la ligne n'est pas un complexe).
 */
function parseComplexLine(parts: string[]): StrengthEntry | null {
  if (parts.length < 3 || !/^complexe$/i.test(parts[0].trim())) return null;
  const movements: StrengthComplex['movements'] = [];
  for (const raw of parts[1].split('+')) {
    const mv = raw.trim().match(/^(\d+)\s+(\D.*)$/);
    if (!mv || parseInt(mv[1], 10) < 1) return null;
    movements.push({ reps: parseInt(mv[1], 10), name: mv[2].trim() });
  }
  if (movements.length < 2) return null;
  const sc = parts[2].match(/^(\d+)\s*[x×]\s*(\d+)(?:\s*@\s*(\d+(?:[.,]\d+)?)\s*(?:(kg)|%\s*1rm(?:\s+(.+))?))?$/i);
  if (!sc) return null;
  const sets = parseInt(sc[1], 10);
  const reps = parseInt(sc[2], 10);
  if (sets < 1 || reps < 1) return null;
  const load = sc[3] != null ? parseFloat(sc[3].replace(',', '.')) : null;
  const unit: StrengthLoadUnit = load != null && sc[4] == null ? '%1RM' : 'kg';
  let refName: string | null = null;
  const wanted = (sc[5] ?? '').trim();
  const lightest = wanted.toLowerCase() === LIGHTEST;
  if (unit === '%1RM' && !lightest) {
    refName = wanted ? complexRef(movements, wanted) : movements[movements.length - 1].name;
    if (!refName) return null;                 // référence inconnue
  }
  const { restSec, tempo, loadNote } = parseTails(parts.slice(3));
  return {
    name: parts[0].trim(),
    sets,
    reps,
    load,
    unit,
    restSec,
    tempo,
    ...(loadNote ? { loadNote } : {}),
    complex: { movements, refName, ...(lightest ? { lightest } : {}) },
  };
}

const HEAD_RE = /^(\d+)\s*[x×]\s*(\d+)(?:\s*(s|m)\b)?(?:\s*\/\s*(jambe|bras|c[oô]t[eé]))?/i;
const PCT_LIST_RE = /^\s*@\s*(\d+(?:[.,]\d+)?(?:\s*%)?(?:\s*\/\s*\d+(?:[.,]\d+)?(?:\s*%)?)+)(\s*1rm)?$/i;

/**
 * « @ 55 / 65 / 75 %1RM » : un % par série. Tolère « % » seul en fin et un %
 * répété (« 55% / 65% »). `null` si le compte n'est pas celui des séries, s'il
 * n'y a pas de % en fin, ou si une valeur est nulle : la ligne reste du texte.
 */
function parsePctList(text: string, sets: number): number[] | null {
  const m = text.match(PCT_LIST_RE);
  if (!m || !m[1].trim().endsWith('%')) return null;
  const loads = m[1].split('/').map(v => parseFloat(v.replace(',', '.')));
  return loads.length === sets && loads.every(v => v > 0) ? loads : null;
}

export function parseStrengthLine(line: string): StrengthEntry | null {
  const raw = (line ?? '').trim();
  if (!raw || /^\d/.test(raw)) return null;    // « reps d'abord » = mouvement de WOD
  const parts = raw.split(/\s+[—–-]\s+/);
  if (parts.length < 2) return null;
  const name = parts[0].trim();
  if (!name) return null;
  const complex = parseComplexLine(parts);
  if (complex) return complex;

  const head = parts[1].match(HEAD_RE);
  const loads = head ? parsePctList(parts[1].slice(head[0].length), parseInt(head[1], 10)) : null;
  const m = loads ? head : parts[1].match(/^(\d+)\s*[x×]\s*(\d+)(?:\s*(s|m)\b)?(?:\s*\/\s*(jambe|bras|c[oô]t[eé]))?(?:\s*@\s*(\d+(?:[.,]\d+)?)\s*(kg|%\s*1rm|%))?$/i);
  // « 3 × 15 % du max » / « 3 × 15 % » : seulement pour un mouvement de
  // gymnastique (un % de son record). Un mouvement chargé reste non reconnu.
  const pm = m ? null : parts[1].match(/^(\d+)\s*[x×]\s*(\d+(?:[.,]\d+)?)\s*%(?:\s*du\s+max)?$/i);
  if (!m && !(pm && gymPrLabel(name))) return null;

  const repsUnit = (m?.[3]?.toLowerCase() ?? null) as StrengthRepsUnit | null;
  // i18n-ignore : valeur interne relue dans le texte français du WOD (affichée par sideLabel)
  const perSide: StrengthSide | null = m?.[4] ? (/^jambe/i.test(m[4]) ? 'jambe' : /^bras/i.test(m[4]) ? 'bras' : 'côté') : null;
  const load = m?.[5] != null ? parseFloat(m[5].replace(',', '.')) : null;
  const unit: StrengthLoadUnit = m?.[6] != null && m[6].toLowerCase().startsWith('kg') ? 'kg' : '%1RM';

  const { restSec, tempo, loadNote } = parseTails(parts.slice(2));

  return {
    name,
    sets: parseInt((m ?? pm)![1], 10),
    reps: m ? parseInt(m[2], 10) : 0,
    load,
    ...(loads ? { loads } : {}),
    unit: load == null && !loads ? 'kg' : unit,
    restSec,
    tempo,
    ...(loadNote ? { loadNote } : {}),
    ...(repsUnit ? { repsUnit } : {}),
    ...(perSide ? { perSide } : {}),
    ...(pm ? { pctOfMax: parseFloat(pm[2].replace(',', '.')) } : {}),
  };
}

export function isStrengthLine(line: string): boolean {
  return parseStrengthLine(line) !== null;
}

/** Sépare une description en mouvements de WOD (crédités) et blocs de force. */
export function splitStrengthLines(lines: string[]): { wod: string[]; strength: string[] } {
  const wod: string[] = [];
  const strength: string[] = [];
  for (const l of lines) (isStrengthLine(l) ? strength : wod).push(l);
  return { wod, strength };
}

const LOAD_STEP = 2.5;

/** 1RM sur lequel se calcule une ligne en %1RM (nbstyle69/athlex-app#752). */
export interface StrengthBase {
  /** Mouvement de base, toujours nommé à l'écran ; `null` : complexe « le moins lourd » sans aucun 1RM connu. */
  movement: string | null;
  kg: number | null;
  /** Mouvements dont le 1RM manque et peut se renseigner dans la page Records. */
  missing: string[];
}

/**
 * Le mouvement nommé par le coach l'emporte ; `oneRepMaxFor` applique ensuite le
 * record de l'athlète, puis le tableau. « Le moins lourd » : la plus petite base
 * connue parmi les mouvements du complexe.
 */
export function strengthBase(e: StrengthEntry, oneRepMaxFor: OneRepMaxFor): StrengthBase {
  const lightest = e.complex?.lightest === true;
  const names = lightest ? e.complex!.movements.map(m => m.name) : [e.complex?.refName ?? e.name];
  const found = names.map(n => oneRepMaxFor(n));
  let best: { movement: string; kg: number } | null = null;
  const missing = new Set<string>();
  for (const f of found) {
    if (!f) continue;
    if (f.kg == null) missing.add(f.movement);
    else if (!best || f.kg < best.kg) best = { movement: f.movement, kg: f.kg };
  }
  return {
    movement: best?.movement ?? (lightest ? null : found[0]?.movement ?? names[0]),
    kg: best?.kg ?? null,
    missing: [...missing],
  };
}

/** Nombre affiché : virgule en français, point en anglais. */
export function decimalText(n: number | string): string {
  return i18n.language === 'en' ? String(n) : String(n).replace('.', ',');
}

/** « 70 % de ton 1RM Power Clean », « % de ton 1RM Front Squat » (un % par série), « … le moins lourd du complexe ». */
export function pctOfBaseText(pct: number | null, movement: string | null): string {
  if (pct == null) return i18n.t('strengthSession.pctOfBaseBare', { movement });
  return movement == null
    ? i18n.t('strengthSession.pctOfLightest', { pct: decimalText(pct) })
    : i18n.t('strengthSession.complexPctOf', { pct: decimalText(pct), movement });
}

/** « Power Clean et Split Jerk ». */
export function movementsList(names: string[]): string {
  return names.length < 2 ? names.join('')
    : i18n.t('strengthSession.listAnd', { list: names.slice(0, -1).join(', '), last: names[names.length - 1] });
}

/** 1RM à renseigner : pour voir la charge, ou pour la rendre plus juste ; `null` s'il n'en manque aucun. */
export function missingOneRepMaxText(base: StrengthBase): string | null {
  if (!base.missing.length) return null;
  return i18n.t(base.kg == null ? 'strengthSession.fill1Rm' : 'strengthSession.calcWithout1Rm',
    { count: base.missing.length, movements: movementsList(base.missing) });
}

/** « 1 Deadlift + 1 Hang Power Clean + 1 Power Clean » (noms non traduits). */
export function complexMovementsText(c: StrengthComplex): string {
  return c.movements.map(m => `${m.reps} ${m.name}`).join(' + ');
}

/**
 * Détail du WOD (Figma 740:502), deux lignes traduites :
 *   Complexe : 1 Deadlift + 1 Hang Power Clean + 1 Power Clean
 *   5 × 1 @ 75 % de ton 1RM Power Clean (≈ 72,5 kg) — repos 2:00
 * Sans 1RM connu, le pourcentage reste nu (aucune charge inventée). S'il manque
 * un 1RM, une troisième ligne le demande. `base` null : staff, sans athlète.
 */
export function formatComplexLines(e: StrengthEntry, c: StrengthComplex, base: StrengthBase | null): string {
  let scheme = `${e.sets} × ${e.reps}`;
  if (e.load != null && e.load > 0) {
    if (e.unit === 'kg') scheme += ` @ ${decimalText(e.load)} kg`;
    else {
      scheme += ` @ ${pctOfBaseText(e.load, base ? base.movement : c.refName)}`;
      const kg = resolveStrengthLoadKg(e, base?.kg);
      if (kg != null) scheme += ` (≈\u00a0${decimalText(kg)}\u00a0kg)`;
    }
  }
  const note = (e.loadNote ?? '').trim();
  if (note) scheme += `${SEP}${i18n.t('strengthSession.complexLoadNote', { note })}`;
  if (e.restSec != null && e.restSec > 0) scheme += `${SEP}${i18n.t('strengthSession.complexRest', { rest: formatRest(e.restSec) })}`;
  const tempo = (e.tempo ?? '').trim();
  if (tempo) scheme += `${SEP}${i18n.t('strengthSession.complexTempo', { tempo })}`;
  const missing = base && e.load != null && e.unit === '%1RM' ? missingOneRepMaxText(base) : null;
  return `${i18n.t('strengthSession.complexLine', { movements: complexMovementsText(c) })}\n${scheme}${missing ? `\n${missing}` : ''}`;
}

/**
 * Charge réelle d'un bloc, en kg. Une prescription en `%1RM` a besoin du 1RM de
 * l'athlète : sans lui (records vides, mouvement inconnu) elle reste un
 * pourcentage et cette fonction rend `null` — jamais une charge inventée.
 */
export function resolveStrengthLoadKg(
  e: Pick<StrengthEntry, 'load' | 'unit'>,
  oneRepMaxKg: number | null | undefined,
): number | null {
  if (e.load == null || e.load <= 0) return null;
  if (e.unit === 'kg') return e.load;
  if (oneRepMaxKg == null || oneRepMaxKg <= 0) return null;
  return Math.round((oneRepMaxKg * e.load) / 100 / LOAD_STEP) * LOAD_STEP;
}

/** « 65 / 77,5 / 90 » : kilos d'une ligne en %1RM (un, ou un par série) ; `null` sans 1RM connu. */
function strengthKgText(e: StrengthEntry, oneRepMaxKg: number | null | undefined): string | null {
  const kgs = (e.loads ?? [e.load]).map(load => resolveStrengthLoadKg({ load, unit: e.unit }, oneRepMaxKg));
  return kgs.some(kg => kg == null) ? null : kgs.map(kg => decimalText(kg!)).join(' / ');
}

/**
 * Description d'un WOD où chaque bloc en `%1RM` porte la charge de l'athlète
 * et le mouvement dont elle vient (« … @ 40 %1RM (≈ 40 kg, sur ton 1RM Squat
 * Snatch) » ; un % par série : « ≈ 65 / 77,5 / 90 kg »). Les autres lignes sont
 * rendues intactes ; sans 1RM connu, le pourcentage reste nu et une ligne
 * demande le 1RM à renseigner.
 *
 * `oneRepMaxFor` est injecté : ce module ne lit jamais `personal_records`
 * lui-même (l'athlète passe par `get_my_profile()`, le staff par sa RPC).
 */
export function annotateStrengthLoads(
  description: string,
  oneRepMaxFor: OneRepMaxFor,
): string {
  return description
    .split('\n')
    .map(line => {
      const e = parseStrengthLine(line);
      if (e?.complex) return formatComplexLines(e, e.complex, strengthBase(e, oneRepMaxFor));
      if (!e || e.unit !== '%1RM') return line;
      const base = strengthBase(e, oneRepMaxFor);
      const kg = strengthKgText(e, base.kg);
      if (kg != null) return `${line.trimEnd()} (${i18n.t('strengthSession.kgOnBase', { kg, movement: base.movement })})`;
      const missing = missingOneRepMaxText(base);
      return missing ? `${line.trimEnd()}\n${missing}` : line;
    })
    .join('\n');
}

/** Côté d'un exercice unilatéral, traduit (« jambe » / « leg ») ; la valeur interne reste française. */
export function sideLabel(side: StrengthSide): string {
  return i18n.t(`strengthSession.side.${side === 'côté' ? 'cote' : side}`);
}

/** « 5 × 3 @ 80 %1RM » : prescription courte du staff, sans les kilos d'un athlète. */
export function formatStrengthPrescription(e: StrengthEntry): string {
  // Affichage traduit (« 3 × 15 % du max », « 3 × 15% of max ») ; le texte du WOD,
  // lui, reste écrit en français par serializeStrength (c'est ce que lit le parseur).
  if (e.pctOfMax != null) return i18n.t('strengthSession.pctOfMaxScheme', { sets: e.sets, pct: e.pctOfMax });
  if (e.complex) return formatComplexLines(e, e.complex, null).replace('\n', ' · ');
  let out = `${e.sets} × ${e.reps}`;
  if (e.repsUnit && e.repsUnit !== 'reps') out += ` ${e.repsUnit}`;
  if (e.perSide) out += ` / ${sideLabel(e.perSide)}`;
  const note = (e.loadNote ?? '').trim();
  const noteText = note ? ` · ${i18n.t('strengthSession.loadNote', { note })}` : '';
  if (!e.loads && (e.load == null || e.load <= 0)) return `${out}${noteText}`;
  return `${out} @ ${(e.loads ?? [e.load!]).map(decimalText).join(' / ')} ${e.unit}${noteText}`;
}

/**
 * Reps (≈ N reps) des % du max de gymnastique dans un texte de WOD, tous types
 * confondus. Une ligne qui nomme aussi un mouvement à 1RM est laissée telle
 * quelle : le % pourrait être le sien.
 */
export function annotateGymRepsInText(
  description: string,
  gymRecordFor: (movementName: string) => number | null,
): string {
  return annotateGymReps(description, gymRecordFor, name => weightliftingPrLabel(name) != null);
}
