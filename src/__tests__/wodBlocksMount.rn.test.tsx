/** Blocs d'un WOD montés avec le vrai react-native (nbstyle69/athlex-app#752) : styles, lecteur d'écran, largeur. */
import React from 'react';
import { StyleSheet, Text } from 'react-native';
import TestRenderer, { act, ReactTestInstance } from 'react-test-renderer';
import i18n from '../i18n';
import WodBlocks from '../components/wod/WodBlocks';
import { darkTheme, lightTheme } from '../theme/palette';
import { axTypography } from '../theme/axTokens';

let mockTheme = darkTheme;
jest.mock('../context/ThemeContext', () => ({ useTheme: () => ({ theme: mockTheme }) }));

const DESC = [
  'Back Squat — 5 × 3 @ 80 %1RM — repos 2:00', 'Front Squat — 2 × 2 @ 55 / 65 %1RM', 'Row ~ 4 × 500 m ~ 250 W',
  '5 rounds for time', '15 Thruster (43/30 kg)', 'Finir au calme',
].join('\n');
let r: TestRenderer.ReactTestRenderer;
function mount(description = DESC, text_mode = 'lines') {
  act(() => { r = TestRenderer.create(<WodBlocks wod={{ description, text_mode }} shownDescription={description} oneRepMaxFor={m => ({ movement: m, kg: 100 })} gymRecordFor={() => null} />); });
  return r.root;
}
const host = (root: ReactTestInstance, id: string) => root.findAll(n => n.props.testID === id && typeof n.type === 'string');
const text = (root: ReactTestInstance, s: string) => root.findAll(n => n.type === Text && n.props.children === s)[0];
const style = (n: ReactTestInstance) => StyleSheet.flatten(n.props.style);
beforeAll(async () => { await i18n.changeLanguage('fr'); });
afterEach(() => act(() => r.unmount()));

it.each([['sombre', darkTheme], ['clair', lightTheme]])('%s : charge et cible en évidence, format en couleur de texte normale, le reste discret', (_n, theme) => {
  mockTheme = theme;
  const root = mount();
  const c = theme.ax;
  for (const s of ['≈\u00a080\u00a0kg', '≈\u00a055\u00a0kg', '250\u00a0W']) {
    expect(style(text(root, s))).toMatchObject({ ...axTypography.numberM, lineHeight: 36, color: c.accentText }); // 36 : le « g » d'Oswald n'est pas coupé
    // Jamais coupée, même en police très agrandie : elle se réduit.
    expect(text(root, s).props).toMatchObject({ numberOfLines: 1, adjustsFontSizeToFit: true });
  }
  for (const s of ['Back Squat', '5\u00a0rounds for time']) expect(style(text(root, s))).toMatchObject({ ...axTypography.label, color: c.text });
  for (const s of ['5\u00a0séries de 3\u00a0reps', '15\u00a0Thruster', 'Finir au calme']) expect(style(text(root, s))).toMatchObject({ ...axTypography.body, color: c.text });
  for (const s of ['80\u00a0% de ton 1RM Back Squat', 'Repos 2:00', 'Série 1', '55\u00a0%', '♂\u00a043\u00a0kg', '♀\u00a030\u00a0kg', 'Cible']) {
    expect(style(text(root, s))).toMatchObject({ ...axTypography.bodySmall, color: c.textMuted });
  }
});

it('chaque bloc se lit d’un trait : mouvement, séries, charge, base', () => {
  const blocks = host(mount(), 'wod-block');
  expect(blocks.map(b => b.props.accessible)).toEqual([true, true, true, true]);
  expect(blocks.map(b => b.props.accessibilityLabel)).toEqual([
    'Back Squat, 5 séries de 3 reps, environ 80 kg, 80 % de ton 1RM Back Squat, Repos 2:00',
    'Front Squat, 2 séries de 2 reps, % de ton 1RM Front Squat, Série 1, 55 %, environ 55 kg, Série 2, 65 %, environ 65 kg',
    'Row, 4 fois 500 m, 250 W, Cible',
    '5 rounds for time, 15 Thruster, hommes 43 kg, femmes 30 kg, Finir au calme',
  ]);
});

it('séries et charges ♂ / ♀ : passent à la ligne quand la place manque', () => {
  const root = mount();
  const wraps = root.findAll(n => typeof n.type === 'string' && style(n)?.flexWrap === 'wrap');
  expect(wraps).toHaveLength(3); // deux séries, une paire de charges
});

it('texte libre : un seul texte, retours à la ligne gardés', () => {
  const [t] = host(mount('Par équipe :\n\n800 m run\nensemble', 'free'), 'wod-free-text');
  expect(t.children).toEqual(['Par équipe :\n\n800\u00a0m\u00a0run\nensemble']);
});
