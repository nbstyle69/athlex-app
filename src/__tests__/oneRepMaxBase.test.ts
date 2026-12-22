/**
 * Charges en % (nbstyle69/athlex-app#752) : sur quel 1RM elles se calculent,
 * comment la base est nommée, et ce que les séries n'écrivent jamais.
 * Records fictifs.
 */
import i18n from '../i18n';
import { oneRepMaxFromRecords } from '../utils/oneRepMaxBase';
import { annotateStrengthLoads, formatStrengthPrescription, parseStrengthLine, serializeStrength, strengthBase } from '../utils/strengthBlock';
import { applyGymRecordsToGrid, buildStrengthGrid, strengthRecordsFor } from '../services/strengthSets';
import { WEIGHTLIFTING_PR_MOVEMENTS } from '../screens/profile/prStorage';

jest.mock('../lib/supabase', () => ({ supabase: {} }));

const records = (r: Record<string, number>) => {
  const raw = Object.fromEntries(Object.entries(r).map(([k, v]) => [`weightlifting_${k}`, String(v)]));
  return (name: string) => oneRepMaxFromRecords(name, raw);
};
const ns = (t: string) => t.replace(/\u00a0/g, ' ');
const texte = (ligne: string, r: Record<string, number>) => ns(annotateStrengthLoads(ligne, records(r)));

beforeEach(async () => { await i18n.changeLanguage('fr'); });

describe('mouvement de base', () => {
  const TABLEAU: [string, string[]][] = [
    ...['Snatch', 'Tall Snatch', 'Snatch Pull', 'Snatch High Pull', 'Muscle Snatch', 'Snatch Balance'].map(m => [m, ['Squat Snatch']] as [string, string[]]),
    ...['Hang Snatch', 'High Hang Snatch', 'Low Hang Snatch'].map(m => [m, ['Hang Squat Snatch', 'Squat Snatch']] as [string, string[]]),
    ...['Clean', 'Tall Clean', 'Clean Pull', 'Clean High Pull', 'Muscle Clean'].map(m => [m, ['Squat Clean']] as [string, string[]]),
    ...['Hang Clean', 'High Hang Clean', 'Low Hang Clean'].map(m => [m, ['Hang Squat Clean', 'Squat Clean']] as [string, string[]]),
    ...['Jerk', 'Tall Jerk', 'Power Jerk'].map(m => [m, ['Split Jerk', 'Push Jerk']] as [string, string[]]),
    ['Power Clean & Jerk', ['Clean & Jerk']],
  ];
  it.each(TABLEAU)('%s : tableau, dans l’ordre', (mouvement, bases) => {
    const tous = Object.fromEntries(WEIGHTLIFTING_PR_MOVEMENTS.filter(m => m !== mouvement).map((m, i) => [m, 200 + i]));
    bases.forEach((b, i) => {
      const r = { ...tous };
      for (const avant of bases.slice(0, i)) delete r[avant];
      expect(records(r)(mouvement)).toEqual({ movement: b, kg: r[b] });
    });
    const sans = { ...tous };
    for (const b of bases) delete sans[b];
    expect(records(sans)(mouvement)?.kg).toBeNull(); // jamais un autre mouvement de la famille
  });

  it('le record du mouvement passe avant le tableau, même plus léger', () => {
    expect(records({ 'Muscle Snatch': 60, 'Squat Snatch': 100 })('Muscle Snatch')).toEqual({ movement: 'Muscle Snatch', kg: 60 });
  });
  it('un ancien record « Clean » ou « Snatch » est le record propre du mouvement, et de lui seul', () => {
    const r = records({ Clean: 90, 'Squat Clean': 110, Snatch: 70, 'Squat Snatch': 85 });
    expect(r('Clean')).toEqual({ movement: 'Clean', kg: 90 });
    expect(r('snatch')).toEqual({ movement: 'Snatch', kg: 70 });
    expect(r('Tall Clean')).toEqual({ movement: 'Squat Clean', kg: 110 });
    expect(records({ Clean: 90 })('Squat Clean')?.kg).toBeNull();
  });
  it('mouvement sans 1RM possible : rien', () => {
    expect(records({ 'Back Squat': 140 })('Bulgarian Split Squat')).toBeNull();
  });
  it('5 records ajoutés, sans doublon', () => {
    expect(WEIGHTLIFTING_PR_MOVEMENTS).toHaveLength(25);
    expect(new Set(WEIGHTLIFTING_PR_MOVEMENTS).size).toBe(25);
    expect(WEIGHTLIFTING_PR_MOVEMENTS).toEqual(expect.arrayContaining(['Muscle Snatch', 'Muscle Clean', 'Power Jerk', 'Power Clean & Jerk', 'Snatch Balance']));
  });
});

describe('texte du WOD : la base est nommée partout où il y a des kilos', () => {
  it('ligne simple calculée sur le tableau', () => {
    expect(texte('Tall Snatch — 4 × 3 @ 40 %1RM', { 'Squat Snatch': 100 }))
      .toBe('Tall Snatch — 4 × 3 @ 40 %1RM (≈ 40 kg, sur ton 1RM Squat Snatch)');
  });
  it('sans record : aucun kilo, le 1RM à renseigner', () => {
    expect(texte('Strict Press — 5 × 3 @ 70 %1RM', { 'Push Press': 90 }))
      .toBe('Strict Press — 5 × 3 @ 70 %1RM\nRenseigne ton 1RM Strict Press pour voir ta charge.');
    expect(texte('Tall Snatch — 4 × 3 @ 40 %1RM', {})).toContain('Renseigne ton 1RM Squat Snatch pour voir ta charge.');
  });
  it('records pas encore lus, ou mouvement absent de la page Records : la ligne telle quelle', () => {
    const l = 'Back Squat — 5 × 3 @ 80 %1RM';
    expect(annotateStrengthLoads(l, () => null)).toBe(l);
    expect(texte('Bulgarian Split Squat — 3 × 8 @ 60 %1RM', { 'Back Squat': 140 })).toBe('Bulgarian Split Squat — 3 × 8 @ 60 %1RM');
  });
});

const MOINS_LOURD = 'Complexe — 1 Power Clean + 1 Jerk + 1 Power Clean — 4 × 1 @ 70 %1RM le moins lourd — repos 2:00';

describe('complexe « le moins lourd »', () => {
  const schema = (r: Record<string, number>) => texte(MOINS_LOURD, r).split('\n').slice(1);

  it('la plus petite base connue, propre à chaque athlète', () => {
    expect(schema({ 'Power Clean': 125, 'Split Jerk': 142 })).toEqual(['4 × 1 @ 70 % de ton 1RM Power Clean (≈ 87,5 kg) — repos 2:00']);
    expect(schema({ 'Power Clean': 125, 'Split Jerk': 100 })).toEqual(['4 × 1 @ 70 % de ton 1RM Split Jerk (≈ 70 kg) — repos 2:00']);
  });
  it('un 1RM manque : calcul sur les autres, et le dire', () => {
    expect(schema({ 'Split Jerk': 142 })).toEqual([
      '4 × 1 @ 70 % de ton 1RM Split Jerk (≈ 100 kg) — repos 2:00',
      'Calculé sans ton 1RM Power Clean. Renseigne-le pour une charge plus juste.',
    ]);
    expect(strengthBase(parseStrengthLine(MOINS_LOURD)!, records({ 'Split Jerk': 142 }))).toEqual({ movement: 'Split Jerk', kg: 142, missing: ['Power Clean'] });
  });
  it('aucun 1RM : aucun kilo', () => {
    expect(schema({})).toEqual([
      '4 × 1 @ 70 % de ton 1RM le moins lourd du complexe — repos 2:00',
      'Renseigne tes 1RM Power Clean et Split Jerk pour voir ta charge.',
    ]);
  });
  it('en anglais', async () => {
    await i18n.changeLanguage('en');
    expect(schema({ 'Power Clean': 125, 'Split Jerk': 142 })).toEqual(['4 × 1 @ 70% of your Power Clean 1RM (≈ 87.5 kg) — rest 2:00']);
    expect(schema({})[1]).toBe('Enter your Power Clean and Split Jerk 1RMs to see your load.');
  });
  it('liste du staff : aucune charge, aucun 1RM demandé', () => {
    expect(ns(formatStrengthPrescription(parseStrengthLine(MOINS_LOURD)!)))
      .toBe('Complexe : 1 Power Clean + 1 Jerk + 1 Power Clean · 4 × 1 @ 70 % de ton 1RM le moins lourd du complexe — repos 2:00');
  });
});

describe('le mouvement nommé par le coach l’emporte', () => {
  const r = { 'Squat Clean': 145, 'Front Squat': 120, 'Split Jerk': 142, 'Clean & Jerk': 140 };
  it('hors du complexe : son 1RM, pas le moins lourd', () => {
    expect(texte('Complexe — 1 Squat Clean + 1 Thruster + 1 Split Jerk — 4 × 1 @ 75 %1RM clean & jerk', r).split('\n')[1])
      .toBe('4 × 1 @ 75 % de ton 1RM Clean & Jerk (≈ 105 kg)');
  });
  it('dans le complexe, et sans nom : le dernier, comme avant', () => {
    const c = 'Complexe — 1 Squat Clean + 1 Thruster + 1 Split Jerk — 4 × 1 @ 50 %1RM';
    expect(texte(`${c} Squat Clean`, r)).toContain('1RM Squat Clean (≈ 72,5 kg)');
    expect(texte(c, r)).toContain('1RM Split Jerk (≈ 70 kg)');
    expect(serializeStrength(parseStrengthLine(c)!)).toBe(`${c} Split Jerk`);
  });
});

describe('grille', () => {
  const grille = (l: string, r: Record<string, number>) => buildStrengthGrid([parseStrengthLine(l)!], records(r));

  it('une série sur un mouvement du tableau n’écrit jamais le record de sa base', () => {
    const g = grille('Tall Snatch — 2 × 1 @ 40 %1RM', { 'Squat Snatch': 100 }).map(d => ({ ...d, loadKg: '150' }));
    expect(g[0]).toMatchObject({ name: 'Tall Snatch', prescribedLoadKg: 40, base: { movement: 'Squat Snatch' } });
    expect(strengthRecordsFor(g)).toEqual([]);
    const muscle = grille('Muscle Snatch — 1 × 1 @ 50 %1RM', { 'Squat Snatch': 100 }).map(d => ({ ...d, loadKg: '150' }));
    expect(strengthRecordsFor(muscle).map(x => x.label)).toEqual(['Muscle Snatch']);
  });
  it('un complexe n’écrit aucun record, quelle que soit sa référence', () => {
    for (const l of [MOINS_LOURD, MOINS_LOURD.replace('le moins lourd', 'Clean & Jerk'), MOINS_LOURD.replace('le moins lourd', 'Power Clean')]) {
      const g = grille(l, { 'Power Clean': 125, 'Split Jerk': 142, 'Clean & Jerk': 140 }).map(d => ({ ...d, loadKg: '200' }));
      expect(g).toHaveLength(4);
      expect(strengthRecordsFor(g)).toEqual([]);
    }
  });
  it('record arrivé après l’ouverture : base et charge prévue suivent, la saisie reste', () => {
    const ouverte = grille(MOINS_LOURD, {}).map(d => ({ ...d, loadKg: '80' }));
    const apres = applyGymRecordsToGrid(ouverte, grille(MOINS_LOURD, { 'Power Clean': 125 }));
    expect(apres[0]).toMatchObject({ loadKg: '80', prescribedLoadKg: 87.5, base: { movement: 'Power Clean' } });
    expect(applyGymRecordsToGrid(apres, grille(MOINS_LOURD, { 'Power Clean': 125 }))).toBe(apres);
  });
});
