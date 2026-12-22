/**
 * R1 (retour 1.0.61) — le 1RM d'un bloc de musculation est d'abord le record
 * de SON libellé de la page Records ; la famille du générateur n'est jamais un repli (#752).
 * Le générateur (parsePersonalRecords / resolveLoad) ne change pas.
 */
import { oneRepMaxFromRecords } from '../utils/oneRepMaxBase';
import { annotateStrengthLoads, parseStrengthLine } from '../utils/strengthBlock';
import { buildStrengthGrid } from '../services/strengthSets';
import { parsePersonalRecords, personalizedLoadDisplay, resolveLoad } from '../utils/wod/movementLoadability';

const forRecords = (records: Record<string, unknown>) => (name: string) => oneRepMaxFromRecords(name, records);

describe('1RM exact du libellé avant la famille', () => {
  // 91 % de 100 = 91, arrondi au pas de 2,5 kg des charges → 90.
  it.each(['Bench Press', 'Hip Thrust'])('%s @ 91 %%1RM avec un 1RM de 100', movement => {
    const oneRepMaxFor = forRecords({ [`weightlifting_${movement}`]: '100' });
    const line = `${movement} — 3 × 2 @ 91 %1RM`;
    expect(annotateStrengthLoads(line, oneRepMaxFor)).toBe(`${line} (≈ 90\u00a0kg, sur ton 1RM ${movement})`);
    const grid = buildStrengthGrid([parseStrengthLine(line)!], oneRepMaxFor);
    expect(grid).toHaveLength(3);
    expect(grid[0]).toMatchObject({ reps: '2', loadKg: '90' });
  });

  it('rapproche le nom comme la gymnastique (casse, tirets, espaces, pluriel)', () => {
    const oneRepMaxFor = forRecords({ 'weightlifting_Hip Thrust': '100', 'Haltérophilie_Bench Press': '80' });
    expect(oneRepMaxFor('hip-thrusts')?.kg).toBe(100);
    expect(oneRepMaxFor('BENCH  PRESS')?.kg).toBe(80); // ancienne clé lue comme readPr
  });

  it('Strict Press utilise son propre record, pas le Push Press plus lourd', () => {
    const oneRepMaxFor = forRecords({ 'weightlifting_Strict Press': '60', 'weightlifting_Push Press': '80' });
    expect(oneRepMaxFor('Strict Press')?.kg).toBe(60);
    expect(annotateStrengthLoads('Strict Press — 5 × 3 @ 50 %1RM', oneRepMaxFor))
      .toBe('Strict Press — 5 × 3 @ 50 %1RM (≈ 30\u00a0kg, sur ton 1RM Strict Press)');
  });

  it('Squat Clean sans record exact : aucune charge prise dans la famille clean', () => {
    const oneRepMaxFor = forRecords({ 'weightlifting_Power Clean': '100', 'weightlifting_Hang Squat Clean': '90' });
    expect(oneRepMaxFor('Squat Clean')).toEqual({ movement: 'Squat Clean', kg: null });
  });

  it('un record exact hors plage est ignoré', () => {
    expect(forRecords({ 'weightlifting_Bench Press': '4' })('Bench Press')?.kg).toBeNull();
    expect(forRecords({})('Bench Press')?.kg).toBeNull();
  });
});

describe('générateur inchangé', () => {
  const records = {
    'weightlifting_Bench Press': '100', 'weightlifting_Hip Thrust': '150',
    'weightlifting_Strict Press': '60', 'weightlifting_Push Press': '80',
  };

  it('parsePersonalRecords garde ses familles (Strict Press fusionné au Push Press, Bench et Hip Thrust ignorés)', () => {
    expect(parsePersonalRecords(records)).toEqual({ push_press: 80 });
    expect(parsePersonalRecords({ 'weightlifting_Strict Press': '60' })).toEqual({ push_press: 60 });
  });

  it('les 5 records ajoutés et la règle des % n’entrent pas dans le générateur', () => {
    const avant = { 'weightlifting_Power Clean': '100', 'weightlifting_Hang Squat Clean': '90', 'weightlifting_Split Jerk': '110', 'weightlifting_Power Snatch': '70' };
    const ajout = { 'weightlifting_Muscle Snatch': '200', 'weightlifting_Muscle Clean': '200', 'weightlifting_Power Jerk': '200', 'weightlifting_Power Clean & Jerk': '200', 'weightlifting_Snatch Balance': '200' };
    const prs = parsePersonalRecords({ ...avant, ...ajout });
    expect(prs).toEqual({ clean: 100, push_jerk: 110, snatch: 70 }); // la famille, au plus lourd
    expect(resolveLoad('clean', 'RX', prs)).toEqual({ kg: 55, source: 'pr' });
    expect(resolveLoad('cleanJerk', 'RX', prs)?.source).toBe('pr');
    expect(personalizedLoadDisplay('Squat Clean', '60/42.5 kg', 'RX', prs)).toBe('55 kg');
    expect(personalizedLoadDisplay('Muscle Snatch', '40/30 kg', 'RX', prs)).toBe('40/30 kg');
  });

  it('resolveLoad calcule toujours sur la famille', () => {
    expect(resolveLoad('pushPress', 'RX', parsePersonalRecords(records))).toEqual({ kg: 40, source: 'pr' });
  });
});
