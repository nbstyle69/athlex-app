/**
 * Grille d'une montée (nbstyle69/athlex-app#746, Figma 764:683 et 764:752),
 * montée avec le vrai react-native : la mention « prévu … » change à chaque
 * série. Espaces insécables vérifiées telles quelles : « (65 %) » ne se coupe pas.
 */
import React from 'react';
import { Text } from 'react-native';
import TestRenderer, { act, ReactTestInstance } from 'react-test-renderer';
import { lightTheme, darkTheme, type AppTheme } from '../theme/palette';
import i18n from '../i18n';
import StrengthSetGrid from '../components/wod/StrengthSetGrid';
import { addStrengthSet, buildStrengthGrid } from '../services/strengthSets';
import { parseStrengthLine } from '../utils/strengthBlock';

let mockTheme: AppTheme = darkTheme;
jest.mock('../context/ThemeContext', () => ({ useTheme: () => ({ theme: mockTheme, toggleTheme: () => {} }) }));
jest.mock('expo-blur', () => ({ BlurView: 'BlurView' }));
jest.mock('../lib/supabase', () => ({ supabase: {} }));

const NB = '\u00a0';
const grille = (rm: number | null) =>
  buildStrengthGrid([parseStrengthLine('Front Squat — 3 × 2 @ 55 / 65 / 85 %1RM — repos 2:00')!], movement => ({ movement, kg: rm }));

let renderer: TestRenderer.ReactTestRenderer | null = null;
afterEach(async () => {
  if (renderer) await act(async () => renderer!.unmount());
  renderer = null;
  await i18n.changeLanguage('fr');
});

async function notes(drafts: ReturnType<typeof grille>, theme: AppTheme): Promise<string[]> {
  mockTheme = theme;
  await act(async () => { renderer = TestRenderer.create(<StrengthSetGrid drafts={drafts} onChange={jest.fn()} />); });
  const root: ReactTestInstance = renderer!.root;
  return drafts.map((_, i) => root.findAll(n => n.type === Text && n.props.testID === `strength-note-${i}`)[0].props.children);
}

describe.each([['sombre', darkTheme], ['clair', lightTheme]] as const)('un %% par série (%s)', (_n, theme) => {
  it('1RM connu : kilos et % de chaque série, insécables', async () => {
    await i18n.changeLanguage('fr');
    expect(await notes(grille(120), theme)).toEqual([
      `prévu 2 × 65${NB}kg (55${NB}%)`, `prévu 2 × 77,5${NB}kg (65${NB}%)`, `prévu 2 × 102,5${NB}kg (85${NB}%)`,
    ]);
  });
  it('sans 1RM : le % de chaque série ; série ajoutée : aucun %', async () => {
    await i18n.changeLanguage('fr');
    expect(await notes(addStrengthSet(grille(null), 0), theme)).toEqual([
      ...[55, 65, 85].map(p => `prévu 2 × ${p}${NB}%${NB}1RM`), `ajoutée · sans charge`,
    ]);
  });
  it('anglais', async () => {
    await i18n.changeLanguage('en');
    expect(await notes(grille(120), theme)).toEqual(['65', '77.5', '102.5'].map((kg, i) => `planned 2 × ${kg}${NB}kg (${[55, 65, 85][i]}%)`));
  });
});
