/**
 * « Après ma classe » : 17 mouvements tirés par leur poids dédié `weight_after_class`
 * (nbstyle69/athlex-app#734). Rien ne change ailleurs : les autres chemins (WOD express,
 * séances, programmation des trois pistes) sont figés à l'octet par instantane-fr.test.ts.
 */
import { readFileSync } from 'fs';
import path from 'path';
import {
  BANK_V1, CATALOG_SNAPSHOT, FUNCTIONAL_CATEGORIES, catalogFromRows, generateBlocC, movementById, movementCapFor,
  resolveMovement, weightFor,
} from '../src';
import type { Catalog, CatalogMovement, CatalogRow, FunctionalCategory, GenerateRequest, GeneratedMovement, GeneratedWod, Intention } from '../src';
import { violations } from './conformity';

const C = CATALOG_SNAPSHOT;
const ROOT = path.resolve(__dirname, '../../..');
const STEM = '20270183000000_apres_ma_classe_poids.sql';
const migration = readFileSync(path.join(ROOT, 'supabase/migrations', STEM), 'utf8');

/** Le tableau validé par Nab le 22/12/2026, écrit ici en dur : poids, unité, plages AMRAP / for time / EMOM / intervalles, total RX. */
const TABLEAU: Record<string, [number, 'reps' | 's', number[][], number]> = {
  dead_bug: [4, 'reps', [[10, 20], [15, 30], [10, 15], [10, 20]], 100],
  side_star_plank: [3, 's', [[20, 40], [20, 40], [20, 30], [20, 40]], 90],
  single_arm_plank: [3, 's', [[20, 40], [20, 40], [20, 30], [20, 40]], 90],
  ring_plank: [3, 's', [[20, 45], [20, 45], [20, 35], [20, 45]], 120],
  ring_body_saw: [3, 'reps', [[6, 10], [8, 15], [5, 10], [6, 10]], 50],
  kb_plank_pull_through: [2, 'reps', [[8, 15], [10, 20], [6, 10], [8, 15]], 60],
  l_sit_hold: [3, 's', [[10, 20], [10, 20], [10, 20], [10, 20]], 60],
  kb_cyclist_squat: [4, 'reps', [[8, 15], [10, 20], [5, 10], [6, 10]], 60],
  single_leg_wall_sit: [3, 's', [[20, 40], [20, 40], [20, 30], [20, 40]], 90],
  ghd_hip_extension: [6, 'reps', [[8, 15], [10, 20], [6, 10], [8, 15]], 60],
  ring_push_up: [4, 'reps', [[6, 10], [8, 15], [5, 10], [6, 10]], 60],
  lu_raise: [2, 'reps', [[8, 15], [10, 15], [6, 10], [8, 10]], 50],
  ring_biceps_curl: [2, 'reps', [[8, 15], [10, 15], [6, 10], [8, 10]], 50],
  ring_triceps_extension: [3, 'reps', [[8, 15], [10, 15], [6, 10], [8, 10]], 50],
  down_up: [5, 'reps', [[10, 20], [10, 30], [6, 10], [8, 15]], 80],
  broad_jump: [5, 'reps', [[6, 10], [10, 20], [5, 10], [6, 10]], 50],
  burpee_pogo: [3, 'reps', [[5, 10], [8, 15], [3, 6], [4, 8]], 40],
};
const IDS = Object.keys(TABLEAU);

/** Versions faciles et charges (homme / femme) par niveau, dans l'ordre scaled … pro. */
const FACILES: Record<string, [string | null, string | null]> = {
  side_star_plank: ['side_plank', 'side_plank'], ring_body_saw: ['dead_bug', 'dead_bug'], kb_plank_pull_through: ['dead_bug', null],
  l_sit_hold: ['hollow_hold', 'hollow_hold'], kb_cyclist_squat: ['air_squat', null], single_leg_wall_sit: ['wall_sit', 'wall_sit'],
  ghd_hip_extension: ['glute_bridge', null], ring_push_up: ['knee_push_up', 'push_up'], ring_biceps_curl: ['ring_row', 'ring_row'],
  ring_triceps_extension: ['wall_triceps_extension', 'wall_triceps_extension'], broad_jump: ['air_squat', null], burpee_pogo: ['burpee', 'burpee'],
};
const CHARGES: Record<string, number[][]> = {
  kb_plank_pull_through: [[8, 6], [12, 8], [16, 12], [16, 12], [16, 12], [16, 12]],
  kb_cyclist_squat: [[12, 8], [12, 8], [16, 12], [20, 16], [24, 16], [24, 20]],
  lu_raise: [[2.5, 2.5], [2.5, 2.5], [5, 2.5], [5, 2.5], [7.5, 5], [7.5, 5]],
};

/** La table d'avant la migration : pas de colonne, 17 lignes sans réglage, familles et matériel d'origine. */
const AVANT: Catalog = {
  ...C,
  movements: C.movements.map((m) => {
    if (!IDS.includes(m.id)) return m;
    const { weight_after_class: _w, ...reste } = m;
    return {
      ...reste, cadence: null, loads: null, rep_ranges: null, substitutions: null,
      family: ({ kb_plank_pull_through: 'kettlebell', lu_raise: 'dumbbell' } as Record<string, CatalogMovement['family']>)[m.id] ?? m.family,
      equipment: m.id === 'burpee_pogo' ? [] : m.equipment,
    };
  }),
};
const BANQUE_AVANT = { ...BANK_V1, movement_caps: BANK_V1.movement_caps.filter((c) => !c.ids?.some((id) => IDS.includes(id))) };

const INTENTIONS: Intention[] = ['mixed', 'cardio', 'force', 'gym'];
const JOURS: string[][] = [
  ['Back Squat', 'Pull-ups'], ['Power Snatch', 'Box Jumps'], ['KB Swing', 'Push-ups'], ['Alt DB Snatch', 'Run'], ['Run', 'Wall Balls'], ['Row', 'Sit-ups'],
];
const tirer = (p: GenerateRequest, seed: number, c = C, b = BANK_V1): GeneratedWod | null => {
  try { return generateBlocC(p, c, b, seed); } catch { return null; }
};

interface Tirage { p: GenerateRequest; jour: string[]; w: GeneratedWod; nouveaux: GeneratedMovement[] }
const TIRAGES: Tirage[] = [];
beforeAll(() => {
  let seed = 0;
  for (let tour = 0; tour < 25; tour++) for (const jour of JOURS) for (const intention of INTENTIONS) for (const c of FUNCTIONAL_CATEGORIES) {
    seed++;
    const p: GenerateRequest = {
      entry: 'after_class', discipline: 'functional', intention, format: 'surprise', profile_category: c, after_class: { day_movements: jour },
    };
    const w = tirer(p, Math.imul(seed, 2654435761) >>> 0);
    if (w) TIRAGES.push({ p, jour, w, nouveaux: w.blocks[0].movements.filter((m) => IDS.includes(m.id)) });
  }
}, 120_000);

describe('réglages : le tableau validé, et lui seul', () => {
  it('les 17 lignes portent poids, plages, totaux, versions faciles et charges du tableau ; aucun badge', () => {
    expect(C.movements.filter((m) => m.weight_after_class).map((m) => m.id).sort()).toEqual([...IDS].sort());
    for (const id of IDS) {
      const [poids, unite, plages, total] = TABLEAU[id];
      const m = movementById(C, id)!;
      expect({ id, w: m.weight_after_class, f: m.weight_functional, h: m.weight_hybrid, b: m.badge_key }).toEqual({ id, w: poids, f: 0, h: 0, b: null });
      expect({ id, r: m.rep_ranges }).toEqual({ id, r: { [unite]: { amrap: plages[0], for_time: plages[1], emom: plages[2], interval: plages[3] } } });
      expect({ id, cap: movementCapFor(BANK_V1, m, 'light', unite, 'rx') }).toEqual({ id, cap: total });
      const [scaled, inter] = FACILES[id] ?? [null, null];
      expect({ id, s: m.substitutions?.scaled ?? null, i: m.substitutions?.inter ?? null }).toEqual({ id, s: scaled, i: inter });
      expect({ id, l: m.loads && FUNCTIONAL_CATEGORIES.map((c) => m.loads![c]!.light) }).toEqual({ id, l: CHARGES[id] ?? null });
    }
    expect(movementById(C, 'superman_push_up')!.weight_after_class).toBeUndefined();
  });

  it('Burpees Pogo : 6 s en RX, mêmes écarts entre niveaux que Bar Facing Burpees, matériel barre', () => {
    const pogo = movementById(C, 'burpee_pogo')!;
    const bar = movementById(C, 'bar_facing_burpee')!;
    expect(pogo.cadence!.rx!.reps).toBe(6);
    expect(pogo.equipment).toEqual(['barbell']);
    for (const c of FUNCTIONAL_CATEGORIES) expect(pogo.cadence![c]!.reps! / 6).toBeCloseTo(bar.cadence![c]!.reps! / bar.cadence!.rx!.reps!, 2);
  });

  it('la migration écrit les mêmes réglages que le catalogue embarqué', () => {
    const lignes = migration.split('\n').filter((l) => /^ {4}\('[a-z_]+', \d+::smallint/.test(l));
    expect(lignes).toHaveLength(17);
    for (const l of lignes) {
      const m = movementById(C, /^ {4}\('([a-z_]+)'/.exec(l)![1])!;
      const jb = (v: unknown) => (v ? `'${JSON.stringify(v)}'::jsonb` : 'NULL::jsonb');
      expect(l.replace(/,$/, '')).toBe(`    ('${m.id}', ${m.weight_after_class}::smallint, '${m.family}', ARRAY[${m.equipment.map((e) => `'${e}'`).join(', ')}]::text[], `
        + `${jb(m.cadence)}, ${jb(m.loads)}, ${jb(m.rep_ranges)}, ${jb(m.substitutions)})`);
    }
  });
});

describe('le poids dédié ne sert qu\'à « Après ma classe » en Functional', () => {
  it('ailleurs, et pour tout autre mouvement, le poids est celui d\'avant', () => {
    for (const m of C.movements) {
      expect({ id: m.id, w: weightFor(m, 'functional') }).toEqual({ id: m.id, w: m.weight_functional });
      expect({ id: m.id, w: weightFor(m, 'functional', 'express') }).toEqual({ id: m.id, w: m.weight_functional });
      expect({ id: m.id, w: weightFor(m, 'hybrid', 'after_class') }).toEqual({ id: m.id, w: m.weight_hybrid });
      expect({ id: m.id, w: weightFor(m, 'functional', 'after_class') }).toEqual({ id: m.id, w: IDS.includes(m.id) ? TABLEAU[m.id][0] : m.weight_functional });
    }
  });

  it('colonne absente, nulle ou à 0 : poids 0, comme avant', () => {
    const ligne = { ...movementById(C, 'down_up')!, discipline_muscu: false } as unknown as CatalogRow;
    for (const v of [undefined, null, 0]) {
      const m = catalogFromRows([{ ...ligne, weight_after_class: v }]).movements[0];
      expect(weightFor(m, 'functional', 'after_class')).toBe(0);
      expect('weight_after_class' in m).toBe(false);
    }
    expect(weightFor(catalogFromRows([{ ...ligne, weight_after_class: 5 }]).movements[0], 'functional', 'after_class')).toBe(5);
  });

  it('WOD express : mêmes tirages à l\'octet près avec la table d\'avant et la nouvelle ; Hybrid après la classe aussi', () => {
    let n = 0;
    for (let s = 1; s <= 40; s++) {
      for (const intention of INTENTIONS) {
        const p: GenerateRequest = { entry: 'express', discipline: 'functional', intention, format: 'surprise' };
        expect(JSON.stringify(tirer(p, s))).toBe(JSON.stringify(tirer(p, s, AVANT, BANQUE_AVANT)));
      }
      for (const intention of ['interval', 'engine', 'aerobic', 'run', 'core'] as Intention[]) for (const entry of ['express', 'after_class'] as const) {
        const p: GenerateRequest = { entry, discipline: 'hybrid', intention, format: 'surprise', ...(entry === 'after_class' ? { after_class: { day_movements: JOURS[s % 6] } } : {}) };
        const w = tirer(p, s);
        if (w) n++;
        expect(JSON.stringify(w)).toBe(JSON.stringify(tirer(p, s, AVANT, BANQUE_AVANT)));
      }
    }
    expect(n).toBeGreaterThan(300);
  }, 120_000);

  /**
   * Le moteur (celui-ci comme celui d'une app pas à jour ou de generate-box-week non redéployée) retire du tirage
   * toute version facile de poids ≤ 3. Chaque cible doit donc être déjà retirée, jamais tirée, ou au-dessus de 3 :
   * c'est pourquoi Plank Hold n'est la version facile d'aucun des 17.
   */
  it('aucune version facile ne retire un mouvement des autres tirages, même avec un moteur d\'avant', () => {
    const cibles = new Set(IDS.flatMap((id) => Object.values(movementById(C, id)!.substitutions ?? {})));
    const deja = new Set(AVANT.movements.flatMap((m) => [...Object.values(m.substitutions ?? {}).filter((x) => x !== m.id), m.variant_up]));
    expect(cibles.size).toBeGreaterThan(8);
    for (const id of cibles) {
      const m = movementById(C, id!)!;
      for (const w of [m.weight_functional, m.weight_hybrid]) expect({ id, ok: w === 0 || w > 3 || deja.has(id!) }).toEqual({ id, ok: true });
    }
  });
});

describe('tirages d\'« Après ma classe »', () => {
  it('chacun des 17 sort au moins une fois, aucun n\'écrase les autres', () => {
    const n = Object.fromEntries(IDS.map((id) => [id, 0]));
    for (const t of TIRAGES) for (const m of t.nouveaux) n[m.id]++;
    expect(Object.entries(n).filter(([, v]) => v === 0)).toEqual([]);
    for (const [id, v] of Object.entries(n)) expect({ id, trop: v / TIRAGES.length > 0.06 }).toEqual({ id, trop: false });
  });

  it('après un cours avec barre, haltères ou kettlebell, aucun nouveau mouvement n\'utilise ce matériel', () => {
    const sortis = new Set<string>();
    for (const t of TIRAGES) {
      const pris = new Set(t.jour.flatMap((j) => { const m = resolveMovement(C, j)!; return ['barbell', 'dumbbell', 'kettlebell'].includes(m.family) ? m.equipment : []; }));
      for (const m of t.nouveaux) for (const e of movementById(C, m.id)!.equipment) {
        expect({ jour: t.jour, id: m.id, interdit: pris.has(e) }).toEqual({ jour: t.jour, id: m.id, interdit: false });
        sortis.add(e);
      }
    }
    // le contrôle n'est pas vide : les trois matériels sortent bien quand le cours ne les a pas pris
    expect([...sortis]).toEqual(expect.arrayContaining(['barbell', 'dumbbell', 'kettlebell']));
  });

  it('chaque niveau reçoit sa version facile et sa charge', () => {
    const vus = new Set<string>();
    for (const t of TIRAGES) for (const m of t.nouveaux) {
      vus.add(m.id);
      const [scaled, inter] = FACILES[m.id] ?? [null, null];
      const nom = (id: string | null) => (id ? movementById(C, id)!.name : null);
      expect({ id: m.id, s: FUNCTIONAL_CATEGORIES.map((c) => m.substitutions_by_category[c] ?? null) })
        .toEqual({ id: m.id, s: [nom(scaled), nom(inter), null, null, null, null] });
      if (CHARGES[m.id]) {
        expect(m.load_band).toBe('light');
        expect({ id: m.id, l: FUNCTIONAL_CATEGORIES.map((c: FunctionalCategory) => m.loads_by_category[c]) }).toEqual({ id: m.id, l: CHARGES[m.id] });
      }
    }
    expect(vus.size).toBe(17);
  });

  it('jamais un nouveau mouvement en secondes dans un schéma de reps ; Plank Hold y reste', () => {
    let schemas = 0;
    let gainage = 0;
    for (const t of TIRAGES) {
      for (const m of t.nouveaux) { if (m.scheme) { schemas++; expect({ id: m.id, unit: m.unit }).toEqual({ id: m.id, unit: 'reps' }); } }
      if (t.w.blocks[0].movements.some((m) => m.id === 'plank_hold' && m.scheme)) gainage++;
    }
    expect(schemas).toBeGreaterThan(0);
    expect(gainage).toBeGreaterThan(0);
  });

  it('conformité : causes A–K à zéro, totaux et composition respectés', () => {
    const fautes: string[] = [];
    let juges = 0;
    for (const t of TIRAGES) {
      // le vérificateur juge à la référence RX : plafonds et durées des autres niveaux n'y sont pas comparables
      if (!t.nouveaux.length || t.p.profile_category !== 'rx') continue;
      juges++;
      const p = { ...t.p, budget_min: t.w.budget_min };
      for (const v of violations(t.w, p)) fautes.push(`${t.w.generator.skeleton_id} : ${v}`);
    }
    expect(juges).toBeGreaterThan(80);
    expect(fautes.slice(0, 20)).toEqual([]);
  });
});
