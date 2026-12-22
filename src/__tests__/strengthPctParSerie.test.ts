/**
 * Un % du 1RM par série (nbstyle69/athlex-app#746) : « Front Squat — 5 × 2 @
 * 55 / 65 / 75 / 80 / 85 %1RM ». Lecture, écriture, kilos de l'athlète, grille
 * série par série, relecture du serveur, aucun crédit de badge.
 */
import i18n from '../i18n';
import {
  annotateStrengthLoads, formatStrengthPrescription, parseStrengthLine, serializeStrength, splitStrengthLines,
} from '../utils/strengthBlock';
import { addStrengthSet, buildStrengthGrid, gridFromServer, type ServerSet } from '../services/strengthSets';
import { parseMovementLine } from '../utils/movementParser';
import { movementCredit } from '../utils/wodCredit';
import { readFreeText } from '../utils/freeTextWod';

jest.mock('../lib/supabase', () => ({ supabase: {} }));

const LIGNE = 'Front Squat — 5 × 2 @ 55 / 65 / 75 / 80 / 85 %1RM — repos 2:00';
const PCTS = [55, 65, 75, 80, 85];
const KILOS = ['65', '77.5', '90', '95', '102.5'];
// 1RM fictif : 120 kg (65 % → 78 → 77,5 ; 85 % → 102 → 102,5, au pas de 2,5).
const rm = (n: string) => (n === 'Front Squat' ? 120 : null);
const sansRm = () => null;
const grille = (lignes: string[], f = rm) => buildStrengthGrid(lignes.map(l => parseStrengthLine(l)!), f);

beforeEach(async () => { await i18n.changeLanguage('fr'); });

describe('lecture', () => {
  it('load null et unité %1RM : un code qui ignore loads n’affiche aucune charge', () => {
    expect(parseStrengthLine(LIGNE)).toEqual({
      name: 'Front Squat', sets: 5, reps: 2, load: null, loads: PCTS, unit: '%1RM', restSec: 120, tempo: null,
    });
  });
  it.each([
    ['Front Squat — 3 × 2 @ 55 / 65 / 75 %', [55, 65, 75]],
    ['Front Squat — 3 × 2 @ 55% / 65 % / 75%', [55, 65, 75]],
    ['Front Squat — 2 x 2 @ 62,5/67.5 %1RM', [62.5, 67.5]],
    ['Front Squat - 2 × 2 @ 55 / 65 % 1rm', [55, 65]],
    ['Split Squat — 2 × 8 / jambe @ 55 / 65 %1RM', [55, 65]],
  ])('tolère « %s »', (l, loads) => {
    expect(parseStrengthLine(l)).toMatchObject({ load: null, loads, unit: '%1RM' });
  });
  it.each([
    'Front Squat — 4 × 2 @ 55 / 65 / 75 %1RM',            // moins de % que de séries
    'Front Squat — 2 × 2 @ 55 / 65 / 75 %1RM',            // plus de % que de séries
    'Front Squat — 3 × 2 @ 55 / 0 / 75 %1RM',             // valeur nulle
    'Front Squat — 3 × 2 @ 55 / 65 / 75',                 // sans %
    'Front Squat — 3 × 2 @ 55% / 65% / 75',               // sans % en fin
    'Front Squat — 3 × 2 @ 60 / 70 / 80 kg',              // liste en kg
    'Pull-ups — 3 × 50 / 60 / 70 % du max',               // % du max de gymnastique
    'Complexe — 1 Deadlift + 1 Power Clean — 2 × 1 @ 70 / 75 %1RM Power Clean',
    'Complexe — 1 Deadlift + 1 Power Clean — 2 × 1 @ 70 / 75 %1RM',
  ])('« %s » reste du texte', l => { expect(parseStrengthLine(l)).toBeNull(); });
  it('un seul % : pas de champ loads, ni en lecture ni en écriture', () => {
    const l = 'Back Squat — 5 × 3 @ 80 %1RM — repos 2:00';
    const e = parseStrengthLine(l)!;
    expect(e).not.toHaveProperty('loads');
    expect(e.load).toBe(80);
    expect(serializeStrength(e)).toBe(l);
    expect(parseStrengthLine('Back Squat — 1 × 3 @ 80 %1RM')).not.toHaveProperty('loads');
  });
});

describe('écriture', () => {
  it('forme canonique : un seul %1RM, à la fin', () => {
    expect(serializeStrength(parseStrengthLine(LIGNE)!)).toBe(LIGNE);
    expect(serializeStrength(parseStrengthLine('Front Squat — 2 x 2 @ 62,5% / 67.5%')!)).toBe('Front Squat — 2 × 2 @ 62.5 / 67.5 %1RM');
  });
});

describe('kilos de l’athlète', () => {
  it('avec 1RM : un kilo par %, dans l’ordre, au pas de 2,5', () => {
    expect(annotateStrengthLoads(LIGNE, rm)).toBe(`${LIGNE} (≈ ${KILOS.join(' / ')} kg)`);
  });
  it('sans 1RM : la ligne telle quelle', () => {
    expect(annotateStrengthLoads(LIGNE, sansRm)).toBe(LIGNE);
  });
  it('prescription courte (gérant), avec et sans 1RM, charge notée gardée', () => {
    const e = parseStrengthLine(`${LIGNE} — charge RPE 8`)!;
    expect(formatStrengthPrescription(e)).toBe('5 × 2 @ 55 / 65 / 75 / 80 / 85 %1RM · charge RPE 8');
    expect(formatStrengthPrescription(e, 120)).toBe('5 × 2 @ 55 / 65 / 75 / 80 / 85 %1RM (≈ 65 / 77.5 / 90 / 95 / 102.5 kg) · charge RPE 8');
  });
});

describe('grille série par série', () => {
  it('chaque série a sa charge et son %', () => {
    const g = grille([LIGNE]);
    expect(g.map(d => d.loadKg)).toEqual(KILOS);
    expect(g.map(d => d.prescribedLoadKg)).toEqual(KILOS.map(Number));
    expect(g.map(d => d.prescribedPct1Rm)).toEqual(PCTS);
    expect(g.every(d => d.loadRequired && d.reps === '2')).toBe(true);
  });
  it('sans 1RM : champs kg vides, % gardés', () => {
    const g = grille([LIGNE], sansRm);
    expect(g.map(d => [d.loadKg, d.prescribedLoadKg])).toEqual(PCTS.map(() => ['', null]));
    expect(g.map(d => d.prescribedPct1Rm)).toEqual(PCTS);
  });
  it('deux blocs du même mouvement : chaque série garde le % de son bloc', () => {
    const g = grille(['Front Squat — 2 × 3 @ 55 / 65 %1RM', 'Front Squat — 3 × 1 @ 75 / 80 / 85 %1RM', 'Front Squat — 2 × 5 @ 50 %1RM']);
    expect(g.map(d => [d.entryIndex, d.setIndex, d.prescribedPct1Rm, d.loadKg])).toEqual([
      [0, 1, 55, '65'], [0, 2, 65, '77.5'], [1, 3, 75, '90'], [1, 4, 80, '95'], [1, 5, 85, '102.5'], [2, 6, 50, '60'], [2, 7, 50, '60'],
    ]);
  });
  it('série ajoutée : aucun % ni charge prévus', () => {
    const a = addStrengthSet(grille([LIGNE]), 0)[5];
    expect(a).toMatchObject({ isAdded: true, setIndex: 6, loadKg: '', prescribedLoadKg: null });
    expect(a.prescribedPct1Rm).toBeUndefined();
  });
  it('relecture du serveur : les charges faites reviennent, le % prévu reste celui de la série', () => {
    const ligne = (set_index: number, load_kg: number | null, plus = {}) => ({
      id: `s${set_index}`, movement: 'Front Squat', set_index, reps: 2, load_kg, prescribed_reps: 2, prescribed_load_kg: null, ...plus,
    }) as unknown as ServerSet;
    const g = gridFromServer(grille([LIGNE]), [
      ligne(1, 65), ligne(2, 80), ligne(4, null), ligne(6, 105, { prescribed_reps: null, is_added: true }),
    ]);
    expect(g.map(d => d.loadKg)).toEqual(['65', '80', '', '', '', '105']);
    expect(g.map(d => d.prescribedPct1Rm)).toEqual([...PCTS, undefined]);
    expect(g.slice(0, 5).map(d => d.prescribedLoadKg)).toEqual(KILOS.map(Number));
  });
});

describe('aucun crédit', () => {
  const wod = (description: string, text_mode: 'free' | 'lines' = 'lines') =>
    ({ description, wod_type: 'for-time', text_mode, score_type: null }) as unknown as Parameters<typeof movementCredit>[0];
  const metcon = '21 Thrusters (43 kg)\n15 Pull-ups';

  it('en lignes : bloc de force, invisible pour le metcon', () => {
    expect(parseMovementLine(LIGNE, { gender: 'male' })).toBeNull();
    expect(splitStrengthLines([LIGNE, '15 Pull-ups'])).toEqual({ wod: ['15 Pull-ups'], strength: [LIGNE] });
    expect(movementCredit(wod(LIGNE), 300, 'time', false)).toEqual([]);
    expect(movementCredit(wod(`${LIGNE}\n${metcon}`), 300, 'time', false)).toEqual(movementCredit(wod(metcon), 300, 'time', false));
  });
  it('texte libre : bloc en tête, à corriger plus loin, jamais crédité', () => {
    const tete = `${LIGNE}\n21 Thrusters @43/29`;
    expect(readFreeText(tete).blocks).toEqual([LIGNE]);
    expect(movementCredit(wod(tete, 'free'), 300, 'time', false).map(m => m.name)).toEqual(['Thruster']);
    const loin = `21 Thrusters @43/29\n${LIGNE}`;
    expect(readFreeText(loin).toFix).toEqual([LIGNE]);
    expect(movementCredit(wod(loin, 'free'), 300, 'time', false).map(m => m.name)).toEqual(['Thruster']);
  });
});
