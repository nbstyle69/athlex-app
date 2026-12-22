/**
 * Détail d'un WOD en blocs, une information par ligne (nbstyle69/athlex-app#752).
 *
 * Affichage seul : rien n'est calculé ici. Les lignes sont lues par les lecteurs
 * existants (`parseStrengthLine`, `parseCardioLine`, `isFormatHeaderLine`,
 * `parseMovementLine`), les charges viennent de `strengthBase` et
 * `resolveStrengthLoadKg`. Ce qu'ils ne lisent pas avec certitude est rendu mot
 * pour mot : aucune information de la ligne enregistrée ne disparaît.
 */
import i18n from '../i18n';
import { gymRepsForPct } from '../screens/home/gymZones';
import { CardioEntry, parseCardioLine } from './cardioBlock';
import { catalogName, readFreeText } from './freeTextWod';
import { isFormatHeaderLine, parseMovementLine } from './movementParser';
import { OneRepMaxFor } from './oneRepMaxBase';
import {
  annotateGymRepsInText, decimalText, formatRest, missingOneRepMaxText, parseStrengthLine, pctOfBaseText,
  resolveStrengthLoadKg, sideLabel, strengthBase, StrengthEntry,
} from './strengthBlock';

/** Musculation, complexe, gymnastique, cardio. */
export interface WorkBlock {
  kind: 'work';
  /** « Complexe », au-dessus de ses mouvements. */
  overline?: string;
  titles: string[];
  sets: string;
  /** Un % par série : la base, au-dessus des séries. */
  base?: string;
  series?: { label: string; pct?: string; load: string }[];
  /** Charge ou cible en évidence. */
  load?: string;
  /** Sous la charge : % et base, 1RM manquant d'une charge calculée, « Cible ». */
  under: string[];
  /** Repos, tempo, charge libre, puis tout segment non lu, mot pour mot. */
  details: string[];
}

export interface WodLine {
  text: string;
  /** Ligne de format (« 5 rounds for time », « 21-15-9 »). */
  format?: boolean;
  /** « ♂ 43 kg », « ♀ 30 kg », ou « 43 kg ». */
  loads?: string[];
  /** Lignes vides écrites au-dessus par le coach. */
  blanks: number;
}

export type WodBlock = WorkBlock | { kind: 'lines'; lines: WodLine[] } | { kind: 'free'; text: string };

/** Un nombre ne se sépare jamais de son unité ni de son mouvement (« 400 m Run », « 4 × 500 m »). */
export function glueNumbers(text: string): string {
  return text
    .replace(/(\d ?(?:m|km|cal|kcal|kg|s|sec|min|reps?)) (?=\p{L})/giu, '$1\u00a0')
    .replace(/(\d) (?=[^\s\d])/g, '$1\u00a0')
    .replace(/([×@≈♂♀]) (?=\d)/g, '$1\u00a0');
}

/** Même texte pour le lecteur d'écran, signes écrits en mots. */
export function spokenText(parts: string[]): string {
  return parts.join(', ')
    .replace(/\u00a0/g, ' ')
    .replace(/≈/g, i18n.t('wodBlocks.about'))
    .replace(/×/g, i18n.t('wodBlocks.times'))
    .replace(/♂/g, i18n.t('wodBlocks.men'))
    .replace(/♀/g, i18n.t('wodBlocks.women'));
}

const DASH = /\s+[—–-]\s+/;
const pctText = (pct: number) => i18n.t('wodBlocks.pct', { pct: decimalText(pct) });
const kgText = (kg: number) => `${decimalText(kg)} kg`;

/** Repos, tempo, charge libre dans cet ordre, puis les segments non lus tels qu'écrits. `shown` : même segment dans la langue affichée. */
function strengthDetails(tails: string[], shown: string[]): string[] {
  const out: string[][] = [[], [], [], []];
  tails.forEach((tail, i) => {
    const e = parseStrengthLine(`x — 1 × 1 — ${tail}`);
    if (e?.restSec) out[0].push(i18n.t('wodBlocks.rest', { rest: formatRest(e.restSec) }));
    else if (e?.tempo) out[1].push(i18n.t('wodBlocks.tempo', { tempo: e.tempo }));
    else if (e?.loadNote) out[2].push(i18n.t('wodBlocks.loadNote', { note: shown[i] === tail ? e.loadNote : shown[i].replace(/^load\s+/i, '') }));
    else out[3].push(shown[i]);
  });
  return out.flat();
}

function strengthSets(e: StrengthEntry): string {
  if (e.pctOfMax != null || (e.complex && e.reps === 1)) return i18n.t('wodBlocks.sets', { count: e.sets });
  const qty = e.complex ? i18n.t('wodBlocks.complexes', { count: e.reps })
    : (e.repsUnit && e.repsUnit !== 'reps' ? `${e.reps} ${e.repsUnit}` : i18n.t('strengthSession.repsCount', { count: e.reps }))
      + (e.perSide ? ` / ${sideLabel(e.perSide)}` : '');
  return i18n.t('wodBlocks.setsOf', { count: e.sets, qty });
}

function strengthBlock(
  line: string, shownLine: string, e: StrengthEntry, oneRepMaxFor: OneRepMaxFor, gymRecordFor: (name: string) => number | null,
): WorkBlock {
  const from = e.complex ? 3 : 2;
  // Un % du max écrit dans une charge libre garde ses reps (« ≈ 9 reps »).
  const tails = annotateGymRepsInText(line.trim(), gymRecordFor).split(DASH).slice(from);
  const shownParts = shownLine.trim().split(DASH);
  const translated = shownLine !== line && shownParts.length === tails.length + from;
  const b: WorkBlock = {
    kind: 'work',
    titles: e.complex ? e.complex.movements.map(m => `${m.reps} ${m.name}`) : [translated ? shownParts[0] : e.name],
    sets: strengthSets(e),
    under: [],
    details: strengthDetails(tails, translated ? shownParts.slice(from) : tails),
  };
  if (e.complex) b.overline = i18n.t('wodBlocks.complex');

  if (e.pctOfMax != null) {
    const record = gymRecordFor(e.name);
    const reps = gymRepsForPct(record, e.pctOfMax);
    const pct = pctText(e.pctOfMax);
    b.load = reps == null ? pct : `≈ ${i18n.t('strengthSession.repsCount', { count: reps })}`;
    b.under.push(reps == null ? i18n.t('wodBlocks.ofMax')
      : `${pct} ${i18n.t('wodBlocks.ofMax')} (${i18n.t('strengthSession.repsCount', { count: record! })})`);
    if (reps == null) b.details.push(i18n.t('wodBlocks.fillRecord'));
    return b;
  }
  if (e.unit === 'kg') {
    if (e.load != null) b.load = kgText(e.load);
    return b;
  }
  const base = strengthBase(e, oneRepMaxFor);
  const missing = missingOneRepMaxText(base);
  if (e.loads) {
    b.base = pctOfBaseText(null, base.movement);
    b.series = e.loads.map((load, i) => {
      const kg = resolveStrengthLoadKg({ load, unit: e.unit }, base.kg);
      const label = i18n.t('wodBlocks.setN', { index: i + 1 });
      return kg == null ? { label, load: pctText(load) } : { label, pct: pctText(load), load: `≈ ${kgText(kg)}` };
    });
  } else {
    const kg = resolveStrengthLoadKg(e, base.kg);
    b.load = kg == null ? pctText(e.load!) : `≈ ${kgText(kg)}`;
    b.under.push(kg != null ? pctOfBaseText(e.load, base.movement)
      : base.movement == null ? i18n.t('wodBlocks.ofLightest') : i18n.t('wodBlocks.ofBase', { movement: base.movement }));
  }
  if (missing) (base.kg == null ? b.details : b.under).push(missing);
  return b;
}

function cardioBlock(line: string, e: CardioEntry): WorkBlock {
  const targets: string[] = [];
  const rest: string[] = [];
  const others: string[] = [];
  for (const tail of line.trim().split(/\s+~\s+/).slice(2)) {
    const p = parseCardioLine(`x ~ 1 × 1 m ~ ${tail}`);
    if (p?.watts != null) targets.unshift(`${p.watts} W`);
    else if (p?.pace) targets.push(`${p.pace.mmss}/${p.pace.per}`);
    else if (p?.restSec) rest.push(i18n.t('wodBlocks.rest', { rest: formatRest(p.restSec) }));
    else others.push(tail); // RPE compris : « RPE 7 » s'écrit pareil dans les deux langues
  }
  const [load, ...more] = targets;
  return {
    kind: 'work', titles: [e.name], sets: `${e.sets} × ${e.quantity} ${e.unit}`,
    load, under: load ? [i18n.t('wodBlocks.target')] : [], details: [...more, ...rest, ...others],
  };
}

const LOAD_SUFFIX = /^(.*\S)\s*(?:\(|@\s*)(\d+(?:[.,]\d+)?)(?:\s*\/\s*(\d+(?:[.,]\d+)?))?\s*kg(\)?)$/i;
/** En-têtes pour le score, mais pas une ligne de format à lire : minute d'EMOM, repos, équipe. */
const NOT_A_FORMAT = /^(?:min\s+\d|rest\b|repos\b|⟨)/i;
/** « 8 × 20 s / 10 s » : schéma d'intervalles, que le lecteur du score ne connaît pas. */
const INTERVALS = /^\d+\s*[x×]\s*\d+\s*s(?:ec)?\s*\/\s*\d+\s*s(?:ec)?$/i;

function wodLine(text: string, blanks: number): WodLine {
  const s = text.trim();
  if (INTERVALS.test(s) || (isFormatHeaderLine(s) && !NOT_A_FORMAT.test(s))) return { text: s, format: true, blanks };
  const m = isFormatHeaderLine(s) || parseStrengthLine(s) ? null : s.match(LOAD_SUFFIX);
  // Charge en dessous seulement si la ligne est bien un mouvement, avec ou sans quantité (21-15-9).
  if (m && s.includes('(') === (m[4] === ')') && (parseMovementLine(s) || catalogName(m[1]))) {
    const [men, women] = [m[2], m[3]].map(v => v && kgText(parseFloat(v.replace(',', '.'))));
    return { text: m[1], loads: women ? [`♂ ${men}`, `♀ ${women}`] : [men], blanks };
  }
  return { text: text.trimEnd(), blanks };
}

/** Une ligne lue mais dont une valeur est nulle (« 5 × 0 », « @ 0 kg ») reste du texte : rien à mettre en évidence, rien à taire. */
function certainStrength(line: string): StrengthEntry | null {
  const e = parseStrengthLine(line);
  return e && e.sets > 0 && (e.reps > 0 || e.pctOfMax != null) && e.load !== 0 ? e : null;
}

/**
 * Blocs d'un WOD, dans l'ordre du texte enregistré. `shownDescription` : le même
 * texte dans la langue de l'app (`displayRow`), ligne pour ligne ; sinon il est
 * lu pour lui-même. Un texte libre n'est jamais traduit.
 */
export function readWodBlocks(
  wod: { description?: string | null; text_mode?: string | null },
  shownDescription: string,
  oneRepMaxFor: OneRepMaxFor,
  gymRecordFor: (name: string) => number | null,
): WodBlock[] {
  const free = wod.text_mode === 'free' ? readFreeText(wod.description) : null;
  let saved = free ? free.blocks : (wod.description ?? '').split('\n');
  const shown = free ? saved : shownDescription.split('\n');
  if (saved.length !== shown.length) saved = shown;

  const out: WodBlock[] = [];
  let blanks = 0;
  saved.forEach((line, i) => {
    if (!shown[i].trim()) { blanks++; return; }
    const strength = certainStrength(line);
    const cardio = strength ? null : parseCardioLine(line);
    if (strength) out.push(strengthBlock(line, shown[i], strength, oneRepMaxFor, gymRecordFor));
    else if (cardio) out.push(cardioBlock(line, cardio));
    else {
      const last = out[out.length - 1];
      const text = shown[i] === line ? annotateGymRepsInText(line, gymRecordFor) : shown[i];
      if (last?.kind === 'lines') last.lines.push(wodLine(text, blanks));
      else out.push({ kind: 'lines', lines: [wodLine(text, 0)] });
    }
    blanks = 0;
  });
  if (free?.rest) out.push({ kind: 'free', text: free.rest });
  return out;
}
