/** Grille de saisie : la base du calcul sous le titre (nbstyle69/athlex-app#752, Figma 769:501), avec le vrai react-native. */
import React from 'react';
import { Text } from 'react-native';
import TestRenderer, { act } from 'react-test-renderer';
import { darkTheme } from '../theme/palette';
import i18n from '../i18n';
import StrengthSetGrid from '../components/wod/StrengthSetGrid';
import { buildStrengthGrid } from '../services/strengthSets';
import { parseStrengthLine } from '../utils/strengthBlock';
import { oneRepMaxFromRecords } from '../utils/oneRepMaxBase';

const mockTheme = darkTheme;
jest.mock('../context/ThemeContext', () => ({ useTheme: () => ({ theme: mockTheme, toggleTheme: () => {} }) }));
jest.mock('expo-blur', () => ({ BlurView: 'BlurView' }));
jest.mock('../lib/supabase', () => ({ supabase: {} }));

let renderer: TestRenderer.ReactTestRenderer | null = null;
beforeEach(async () => { await i18n.changeLanguage('fr'); });
afterEach(async () => { if (renderer) await act(async () => renderer!.unmount()); renderer = null; });

async function grille(lignes: string[], records: Record<string, string>) {
  const drafts = buildStrengthGrid(lignes.map(l => parseStrengthLine(l)!), n => oneRepMaxFromRecords(n, records));
  await act(async () => { renderer = TestRenderer.create(<StrengthSetGrid drafts={drafts} onChange={jest.fn()} />); });
  return (id: string) => {
    const n = renderer!.root.findAll(x => x.type === Text && x.props.testID === id)[0];
    return n ? String(n.props.children).replace(/\u00a0/g, ' ') : null;
  };
}
const COMPLEXE = 'Complexe — 1 Power Clean + 1 Jerk + 1 Power Clean — 4 × 1 @ 70 %1RM le moins lourd';

it('complexe : base nommée une fois, « prévu » sans le %', async () => {
  const t = await grille([COMPLEXE], { 'weightlifting_Power Clean': '125', 'weightlifting_Split Jerk': '142' });
  expect(t('strength-base-0')).toBe('70 % de ton 1RM Power Clean (≈ 87,5 kg)');
  expect(t('strength-note-0')).toBe('prévu 1 × 87,5 kg');
  expect(t('strength-missing-1rm-0')).toBeNull();
  expect(renderer!.root.findByProps({ testID: 'strength-kg-0' }).props.value).toBe('87,5');
});
it('complexe, un 1RM manquant puis aucun', async () => {
  let t = await grille([COMPLEXE], { 'weightlifting_Split Jerk': '142' });
  expect(t('strength-missing-1rm-0')).toBe('Calculé sans ton 1RM Power Clean. Renseigne-le pour une charge plus juste.');
  await act(async () => renderer!.unmount());
  t = await grille([COMPLEXE], {});
  expect(t('strength-complex-no-1rm-0')).toBe('Aucun 1RM connu pour ce complexe : charge à ton appréciation. Renseigne tes 1RM Power Clean et Split Jerk pour la voir calculée.');
  expect(t('strength-base-0')).toBe('70 % de ton 1RM le moins lourd du complexe');
  expect(t('strength-note-0')).toBe('prévu 1 · 70 %');
});
it('mouvement du tableau : ses séries ne changent pas le 1RM de base', async () => {
  const t = await grille(['Tall Snatch — 4 × 3 @ 40 %1RM', 'Back Squat — 2 × 3 @ 80 %1RM'], { 'weightlifting_Squat Snatch': '100', 'weightlifting_Back Squat': '140' });
  expect(t('strength-base-0')).toBe('40 % de ton 1RM Squat Snatch (≈ 40 kg)');
  expect(t('strength-keep-1rm-0')).toBe('Ces séries ne changent pas ton 1RM Squat Snatch.');
  expect(t('strength-keep-1rm-1')).toBeNull();
  expect(t('strength-no-load-hint')).toBe('Une série sans charge compte dans tes reps, pas dans ton 1RM.');
});
it('un % par série : la base sans %, le % de chaque série gardé', async () => {
  const t = await grille(['Front Squat — 2 × 2 @ 55 / 65 %1RM'], { 'weightlifting_Front Squat': '120' });
  expect(t('strength-base-0')).toBe('% de ton 1RM Front Squat');
  expect(t('strength-note-1')).toBe('prévu 2 × 77,5 kg (65 %)');
});
it('ligne simple sans 1RM : le 1RM à renseigner', async () => {
  const t = await grille(['Back Squat — 2 × 3 @ 80 %1RM'], {});
  expect(t('strength-base-0')).toBe('80 % de ton 1RM Back Squat');
  expect(t('strength-missing-1rm-0')).toBe('Renseigne ton 1RM Back Squat pour voir ta charge.');
});
