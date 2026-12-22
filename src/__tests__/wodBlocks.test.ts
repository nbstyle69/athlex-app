/**
 * Détail d'un WOD en blocs (nbstyle69/athlex-app#752) : une information par ligne, rien ne se perd,
 * l'ordre est celui du texte enregistré. Exemples fictifs.
 */
import i18n from '../i18n';
import { prKey } from '../screens/profile/prStorage';
import { oneRepMaxFromRecords } from '../utils/oneRepMaxBase';
import { glueNumbers, readWodBlocks, spokenText, WodBlock } from '../utils/wodBlocks';
import contract from './fixtures/strength-line-contract.json';
import headers from '../../supabase/seed/wod_header_cases.json';
import { lostInfo } from './helpers/wodInfo';

const ALL = { 'Back Squat': '140', 'Front Squat': '120', 'Squat Snatch': '100', 'Power Clean': '125', 'Split Jerk': '145' };
const rm = (records: Record<string, string>) => {
  const raw = Object.fromEntries(Object.entries(records).map(([m, kg]) => [prKey('weightlifting', m), kg]));
  return (name: string) => oneRepMaxFromRecords(name, raw);
};
const read = (description: string, o: { free?: boolean; shown?: string; records?: Record<string, string>; gym?: number | null } = {}) =>
  readWodBlocks({ description, text_mode: o.free ? 'free' : 'lines' }, o.shown ?? description, rm(o.records ?? ALL), () => o.gym ?? null);
/** Lignes affichées, de haut en bas ; « | » entre les textes d'une même ligne. */
const lines = (b: WodBlock): string[] => b.kind === 'free' ? b.text.split('\n')
  : b.kind === 'lines' ? b.lines.flatMap(l => [l.text, ...(l.loads ? [l.loads.join(' | ')] : [])])
  : [b.overline, ...b.titles, b.sets, b.base, ...(b.series ?? []).map(s => [s.label, s.pct, s.load].filter(Boolean).join(' | ')), b.load, ...b.under, ...b.details]
    .filter((x): x is string => !!x);
const shown = (bs: WodBlock[]) => bs.map(b => lines(b).map(l => l.replace(/\u00a0/g, ' ')));
const one = (line: string, o?: Parameters<typeof read>[1]) => { const r = shown(read(line, o)); expect(r).toHaveLength(1); return r[0]; };

beforeAll(async () => { await i18n.changeLanguage('fr'); });

describe('une information par ligne', () => {
  it('musculation en % : charge, puis % et base, puis repos et tempo', () => {
    expect(one('Back Squat — 5 × 3 @ 80 %1RM — repos 2:00 — tempo 30X1'))
      .toEqual(['Back Squat', '5 séries de 3 reps', '≈ 112,5 kg', '80 % de ton 1RM Back Squat', 'Repos 2:00', 'Tempo 30X1']);
    expect(one('Tall Snatch — 4 × 3 @ 40 %1RM')).toEqual(['Tall Snatch', '4 séries de 3 reps', '≈ 40 kg', '40 % de ton 1RM Squat Snatch']);
  });
  it('charge en kg, charge libre après le repos, côté, durée, une seule série', () => {
    expect(one('Bench Press — 1 × 1 @ 62.5 kg')).toEqual(['Bench Press', '1 série de 1 rep', '62,5 kg']);
    expect(one('Bulgarian Split Squat — 3 × 8 / jambe — charge RPE 8 — repos 1:00'))
      .toEqual(['Bulgarian Split Squat', '3 séries de 8 reps / jambe', 'Repos 1:00', 'Charge : RPE 8']);
    expect(one('Plank Hold — 3 × 30 s')).toEqual(['Plank Hold', '3 séries de 30 s']);
  });
  it('un % par série : la base au-dessus, une ligne par série', () => {
    expect(one('Front Squat — 3 × 2 @ 55 / 65 / 75 %1RM — repos 2:00')).toEqual(['Front Squat', '3 séries de 2 reps', '% de ton 1RM Front Squat',
      'Série 1 | 55 % | ≈ 65 kg', 'Série 2 | 65 % | ≈ 77,5 kg', 'Série 3 | 75 % | ≈ 90 kg', 'Repos 2:00']);
    expect(one('Front Squat — 2 × 2 @ 55 / 65 %1RM', { records: {} })).toEqual(['Front Squat', '2 séries de 2 reps', '% de ton 1RM Front Squat',
      'Série 1 | 55 %', 'Série 2 | 65 %', 'Renseigne ton 1RM Front Squat pour voir ta charge.']);
  });
  it('complexe : un mouvement par ligne, reps du complexe écrites au-delà d’une', () => {
    const c = (sets: string) => `Complexe — 2 Power Clean + 3 Power Clean + 1 Jerk — ${sets} — repos 2:00`;
    const head = ['Complexe', '2 Power Clean', '3 Power Clean', '1 Jerk'];
    expect(one(c('5 × 1 @ 70 %1RM le moins lourd'))).toEqual([...head, '5 séries', '≈ 87,5 kg', '70 % de ton 1RM Power Clean', 'Repos 2:00']);
    expect(one(c('4 × 2 @ 60 kg'))).toEqual([...head, '4 séries de 2 complexes', '60 kg', 'Repos 2:00']);
  });
  it('1RM manquant : sous la charge quand elle est calculée, en fin de bloc sinon', () => {
    const c = 'Complexe — 1 Power Clean + 1 Jerk — 5 × 1 @ 70 %1RM le moins lourd — repos 2:00';
    expect(one(c, { records: { 'Split Jerk': '145' } }).slice(3)).toEqual(['5 séries', '≈ 102,5 kg', '70 % de ton 1RM Split Jerk',
      'Calculé sans ton 1RM Power Clean. Renseigne-le pour une charge plus juste.', 'Repos 2:00']);
    expect(one(c, { records: {} }).slice(3)).toEqual(['5 séries', '70 %', 'de ton 1RM le moins lourd du complexe', 'Repos 2:00',
      'Renseigne tes 1RM Power Clean et Split Jerk pour voir ta charge.']);
    expect(one('Back Squat — 5 × 3 @ 80 %1RM', { records: {} })).toEqual(['Back Squat', '5 séries de 3 reps', '80 %', 'de ton 1RM Back Squat',
      'Renseigne ton 1RM Back Squat pour voir ta charge.']);
  });
  it('gymnastique : reps du record, ou le % et la demande de record', () => {
    const l = 'Pull-ups — 4 × 40 % du max — repos 1:30';
    expect(one(l, { gym: 20 })).toEqual(['Pull-ups', '4 séries', '≈ 8 reps', '40 % de ton max (20 reps)', 'Repos 1:30']);
    expect(one(l)).toEqual(['Pull-ups', '4 séries', '40 %', 'de ton max', 'Repos 1:30', 'Renseigne ton record pour voir tes reps.']);
  });
  it('% du max écrit dans une charge libre ou un metcon : ses reps restent affichées', () => {
    expect(one('Toes-to-Bar — 3 × 8 — charge 60 % du max', { gym: 15 })).toEqual(['Toes-to-Bar', '3 séries de 8 reps', 'Charge : 60 % du max (≈ 9 reps)']);
    expect(one('For time\n60 % du max de Toes-to-Bar', { gym: 15 })).toEqual(['For time', '60 % du max (≈ 9 reps) de Toes-to-Bar']);
  });
  it('cardio : quantité, cible, puis repos et RPE', () => {
    expect(one('Row ~ 4 × 500 m ~ 250 W ~ RPE 7 ~ repos 2:00')).toEqual(['Row', '4 × 500 m', '250 W', 'Cible', 'Repos 2:00', 'RPE 7']);
    expect(one('Run ~ 3 × 800 m ~ 4:00/km')).toEqual(['Run', '3 × 800 m', '4:00/km', 'Cible']);
    expect(one('SkiErg ~ 5 × 15 cal ~ RPE 6')).toEqual(['SkiErg', '5 × 15 cal', 'RPE 6']);
  });
  it('metcon : format, un mouvement par ligne, charges en dessous', () => {
    expect(read('5 rounds for time\n400 m Run\n15 Thruster (43/30 kg)\n12 Deadlift (100 kg)')).toEqual([{ kind: 'lines', lines: [
      { text: '5 rounds for time', format: true, blanks: 0 },
      { text: '400 m Run', blanks: 0 },
      { text: '15 Thruster', loads: ['♂ 43 kg', '♀ 30 kg'], blanks: 0 },
      { text: '12 Deadlift', loads: ['100 kg'], blanks: 0 },
    ] }]);
    expect(one('21-15-9\nThruster (43/30 kg)\nPull-ups')).toEqual(['21-15-9', 'Thruster', '♂ 43 kg | ♀ 30 kg', 'Pull-ups']);
  });
  it('ligne de format : seulement le format, jamais une minute d’EMOM ni un repos', () => {
    const formats = (d: string) => read(d).flatMap(b => b.kind === 'lines' ? b.lines.filter(l => l.format).map(l => l.text) : []);
    expect(formats('EMOM 12\nMin 1 · 10 Burpees\nMin 2 · 12 cal Row\nRest 1 min\nRepos 2 min')).toEqual(['EMOM 12']);
    expect(formats('8 × 20 s / 10 s\nAir Squat')).toEqual(['8 × 20 s / 10 s']);
  });
});

describe('ligne non reconnue avec certitude : mot pour mot', () => {
  it.each([
    'Finir par une marche lestée (10/5 kg)', // pas un mouvement du catalogue
    '12 Box Jumps (60/50 cm)', '15 Thruster (43/30 kg, RPE 7)', '15 Thruster 43/30 kg)', '15 Thruster (43/30 kg',
    'Back Squat 5x3 à 80%', 'Back Squat — 3 × 2 @ 55 / 65 %1RM', 'Complexe — 1 Power Clean — 5 × 1',
    'Back Squat — 5 × 3 @ 0 kg', 'Back Squat — 0 × 3', 'Back Squat — 5 × 0', 'Row ~ 500 m ~ repos 2:00',
    '  - 40 KB swings @ 24/16 kg, sans pause',
  ])('%s', line => {
    expect(read(line)).toEqual([{ kind: 'lines', lines: [{ text: line, blanks: 0 }] }]);
  });
  it('segment inconnu d’une ligne reconnue : affiché tel quel, en fin de bloc', () => {
    expect(one('Back Squat — 5 × 3 @ 100 kg — dos droit — repos 2 min — repos 0:45'))
      .toEqual(['Back Squat', '5 séries de 3 reps', '100 kg', 'Repos 45s', 'dos droit', 'repos 2 min']);
    expect(one('Row ~ 4 × 500 m ~ 1:45/500 m ~ 250 W ~ jambes souples')).toEqual(['Row', '4 × 500 m', '250 W', 'Cible', '1:45/500 m', 'jambes souples']);
  });
  it('lignes vides du coach gardées dans un même bloc', () => {
    expect(read('For time\n21 Pull-ups\n\n\nFinir au calme')).toEqual([{ kind: 'lines', lines: [
      { text: 'For time', format: true, blanks: 0 }, { text: '21 Pull-ups', blanks: 0 }, { text: 'Finir au calme', blanks: 2 }] }]);
  });
  it('texte libre : jamais découpé, jamais traduit ; les séries en tête sont des blocs', () => {
    const libre = 'Par équipe de 2 :\n\n40 KB swings @ 24/16 kg\n15 Thruster (43/30 kg)\n60 % du max de Pull-ups';
    expect(read(libre, { free: true, shown: 'AUTRE LANGUE', gym: 20 })).toEqual([{ kind: 'free', text: libre }]);
    expect(shown(read(`Back Squat — 5 × 3 @ 100 kg\n\n${libre}`, { free: true })).map(b => b[0])).toEqual(['Back Squat', 'Par équipe de 2 :']);
  });
});

describe('rien ne se perd', () => {
  const FORMES = [
    ...(contract as unknown as { cases: { line?: string }[] }).cases.flatMap(c => c.line ? [c.line] : []),
    ...headers.lignes.map(l => l.ligne),
    'Back Squat — 5 × 3 @ 80 % — repos 2:00 — tempo 30X1 — charge ceinture permise — note du coach',
    'Bench Press — 4 × 8 @ 65 kg — charge 72 % 1RM — charge barre fine — repos 1:30 — tempo 20X0 — tempo libre',
    'Complexe — 2 Deadlift + 1 Hang Power Clean — 4 × 3 @ 60 %1RM Power Clean — tempo lent — consigne à part',
    'Complexe — 1 Power Clean + 1 Jerk — 5 × 1 @ 70 %1RM le moins lourd — charge à sentir',
    'Pull-ups — 4 × 40 % du max — charge gilet 5 kg — kipping interdit', 'Toes-to-Bar — 3 × 8 — charge 60 % du max',
    'Front Squat — 3 × 2 @ 55 / 65 / 75 %1RM — charge montée — sans ceinture',
    'Row ~ 4 × 500 m ~ 1:45/500 m ~ 250 W ~ 200 W ~ repos deux minutes ~ RPE 7 à 8 ~ damper 5',
    'Back Squat — 5 × 3 @ — repos', 'Back Squat —', '— 5 × 3', 'Row ~', '((', '15 Thruster ()', '@ 43/30 kg', '(43/30 kg)', '43/30 kg', '%', '1RM',
  ];
  it('couvre le contrat de format et les en-têtes partagés', () => { expect(FORMES.length).toBeGreaterThan(80); });
  it.each([[ALL, 20], [{}, null]] as const)('chaque ligne, records %j', (records, gym) => {
    // Maquette validée : « 5 × 1 » d'un complexe s'affiche « 5 séries », et « le moins lourd » devient le 1RM retenu, nommé.
    const attendu = (l: string) => (l.startsWith('Complexe — ') ? l.replace(/ × 1(?= |$)/, '').replace(records === ALL ? / le moins lourd/ : /$^/, '') : l);
    const perdu = FORMES.map(l => [l, lostInfo(attendu(l), shown(read(l, { records, gym })).flat().join('\n'))] as const).filter(([, p]) => p.length);
    expect(perdu).toEqual([]);
  });
  it('ordre des blocs : celui du texte enregistré, metcon entre deux séries compris', () => {
    const d = 'Row ~ 2 × 500 m\n\n21-15-9\nPull-ups\nBack Squat — 5 × 3 @ 100 kg\nFinir au calme';
    expect(shown(read(d)).map(b => b[0])).toEqual(['Row', '21-15-9', 'Back Squat', 'Finir au calme']);
    expect(shown(read(d.split('\n').reverse().join('\n'))).map(b => b[0])).toEqual(['Finir au calme', 'Back Squat', 'Pull-ups', 'Row']);
  });
  it('description vide : aucun bloc', () => { expect(read('')).toEqual([]); expect(read('\n \n')).toEqual([]); });
});

describe('anglais', () => {
  beforeAll(async () => { await i18n.changeLanguage('en'); });
  afterAll(async () => { await i18n.changeLanguage('fr'); });
  it('mêmes blocs, textes traduits, point décimal ; les mots du coach restent les siens', () => {
    expect(one('Bulgarian Split Squat — 3 × 8 / jambe @ 62.5 kg — charge ceinture permise — repos 1:00'))
      .toEqual(['Bulgarian Split Squat', '3 sets of 8 reps / leg', '62.5 kg', 'Rest 1:00', 'Load: ceinture permise']);
    expect(one('Complexe — 1 Power Clean + 1 Jerk — 5 × 1 @ 70 %1RM le moins lourd', { records: {} })).toEqual(['Complex', '1 Power Clean', '1 Jerk', '5 sets',
      '70%', 'of the lightest 1RM in the complex', 'Enter your Power Clean and Split Jerk 1RMs to see your load.']);
    expect(one('Back Squat — 5 × 3 @ 80 %1RM').slice(2)).toEqual(['≈ 112.5 kg', '80% of your Back Squat 1RM']);
    expect(one('Pull-ups — 4 × 40 % du max', { gym: 20 }).slice(1)).toEqual(['4 sets', '≈ 8 reps', '40% of your max (20 reps)']);
    expect(one('Row ~ 1 × 500 m ~ 250 W')).toEqual(['Row', '1 × 500 m', '250 W', 'Target']);
  });
  it('WOD du moteur : nom et consigne pris dans la ligne anglaise, nombres dans la ligne enregistrée', () => {
    expect(one('Tractions — 4 × 6 — charge poids du corps — repos 1:30', { shown: 'Pull-ups — 4 × 6 — bodyweight — rest 1:30' }))
      .toEqual(['Pull-ups', '4 sets of 6 reps', 'Rest 1:30', 'Load: bodyweight']);
    expect(one('Développé — 4 × 8 @ 65 kg — charge RPE 8 (≈ 70 % du 1RM)', { shown: 'Press — 4 × 8 @ 65 kg — load RPE 8 (≈ 70% of 1RM)' }).slice(2))
      .toEqual(['65 kg', 'Load: RPE 8 (≈ 70% of 1RM)']);
  });
  it('nombre de lignes différent : le texte affiché est lu pour lui-même', () => {
    expect(shown(read('A\nB', { shown: 'For time\n10 Pull-ups\nEasy finish' }))).toEqual([['For time', '10 Pull-ups', 'Easy finish']]);
  });
});

describe('nombre et unité', () => {
  it('jamais séparés de l’unité ni du mouvement', () => {
    const N = '\u00a0';
    expect(glueNumbers('400 m Run puis 15/12 cal Row')).toBe(`400${N}m${N}Run puis 15/12${N}cal${N}Row`);
    expect(glueNumbers('4 × 500 m, 15 Thruster @ 43/30 kg')).toBe(`4${N}×${N}500${N}m, 15${N}Thruster @${N}43/30${N}kg`);
    expect(glueNumbers('≈ 112,5 kg ♂ 43 kg')).toBe(`≈${N}112,5${N}kg ♂${N}43${N}kg`);
    expect(glueNumbers('5 4 3 2 1\n2 lignes')).toBe(`5 4 3 2 1\n2${N}lignes`); // une suite de nombres peut passer à la ligne
  });
  it('lecteur d’écran : signes en mots', () => {
    expect(spokenText(['4 × 500 m', '≈ 90 kg', '♂ 43 kg', '♀ 30 kg'])).toBe('4 fois 500 m, environ 90 kg, hommes 43 kg, femmes 30 kg');
  });
});
