#!/usr/bin/env node
/* eslint-disable */
// Lot 15 de nbstyle69/AthleX-Manager#521 : mouvements relevés dans les programmes
// K+ Perf, ajoutés au catalogue pour que l'import PDF du Manager les résolve.
//
//   node packages/wod-engine/scripts/catalogue-import-kplus.cjs
//
// Source unique des 87 lignes. Écrit (idempotent, rejouable) :
//   supabase/migrations/20270179000000_catalogue_import_kplus.sql
//   supabase/retours/20270179000000_catalogue_import_kplus.sql
//   packages/wod-engine/src/catalog/snapshot.ts : lignes ajoutées à la fin, les
//     lignes existantes ne sont ni relues ni réécrites.
//
// Pourquoi pas `import-catalog.cjs` : rejoué tel quel, il ramène le snapshot de
// 324 à 269 mouvements (il ne connaît pas les ajouts écrits à la main du lot A)
// et réécrit 20261211 et 20261214, déjà appliquées en prod. Même méthode que
// 20261227 (décision de Nab, 19/12/2026).
//
// Toutes les lignes : weight_functional = weight_hybrid = 0 (jamais tirées en
// metcon : `matchesPick` → zero_weight), pas de colonnes musculation
// (discipline_muscu = false : jamais tirées en musculation), badge_key NULL,
// cadence / loads / rep_ranges / substitutions NULL, active = true.
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '../../..');
const SNAPSHOT = path.join(ROOT, 'packages/wod-engine/src/catalog/snapshot.ts');
const STEM = '20270179000000_catalogue_import_kplus.sql';
const MIGRATION = path.join(ROOT, 'supabase/migrations', STEM);
const RETOUR = path.join(ROOT, 'supabase/retours', STEM);
const NOTE = 'Import PDF K+ Perf (lot 15) : résolu par l\'import du Manager, jamais tiré';

// [id, nom, famille, patterns, modalité, prise, épaules, unité, unités permises, load_unit, matériel]
// Matériel : jetons existants seulement (un jeton nouveau ajouterait une puce au générateur) ;
// disque et D-Ball n'en ont pas, la ligne reste sans matériel déclaré.
const B = (id, name, pattern, grip, shoulder) => [id, name, 'barbell', pattern, 'W', grip, shoulder, 'reps', 'reps', 'kg', 'barbell'];
const ROWS = [
  // ── Haltéro ──────────────────────────────────────────────────────────────
  B('muscle_snatch', 'Muscle Snatch', 'hinge|pull_v', 'high', 'high'),
  B('muscle_clean', 'Muscle Clean', 'hinge|pull_v', 'high', 'low'),
  B('hang_snatch', 'Hang Snatch', 'hinge|squat', 'high', 'high'),
  B('high_hang_snatch', 'High Hang Snatch', 'hinge|squat', 'high', 'high'),
  B('low_hang_snatch', 'Low Hang Snatch', 'hinge|squat', 'high', 'high'),
  B('hang_squat_snatch', 'Hang Squat Snatch', 'hinge|squat', 'high', 'high'),
  B('high_hang_squat_snatch', 'High Hang Squat Snatch', 'hinge|squat', 'high', 'high'),
  B('low_hang_squat_snatch', 'Low Hang Squat Snatch', 'hinge|squat', 'high', 'high'),
  B('high_hang_power_snatch', 'High Hang Power Snatch', 'hinge|pull_v', 'high', 'high'),
  B('low_hang_power_snatch', 'Low Hang Power Snatch', 'hinge|pull_v', 'high', 'high'),
  B('hang_muscle_snatch', 'Hang Muscle Snatch', 'hinge|pull_v', 'high', 'high'),
  B('high_hang_muscle_snatch', 'High Hang Muscle Snatch', 'hinge|pull_v', 'high', 'high'),
  B('hang_clean', 'Hang Clean', 'hinge|squat', 'high', 'low'),
  B('hang_squat_clean', 'Hang Squat Clean', 'hinge|squat', 'high', 'low'),
  B('high_hang_squat_clean', 'High Hang Squat Clean', 'hinge|squat', 'high', 'low'),
  B('low_hang_squat_clean', 'Low Hang Squat Clean', 'hinge|squat', 'high', 'low'),
  B('power_clean_and_jerk', 'Power Clean & Jerk', 'hinge|push_v', 'high', 'high'),
  B('low_hang_power_clean_and_jerk', 'Low Hang Power Clean & Jerk', 'hinge|push_v', 'high', 'high'),
  B('tall_snatch', 'Tall Snatch', 'squat', 'high', 'high'),
  B('tall_jerk', 'Tall Jerk', 'push_v', 'low', 'high'),
  B('tall_split_jerk', 'Tall Split Jerk', 'push_v', 'low', 'high'),
  B('power_snatch_balance', 'Power Snatch Balance', 'squat|push_v', 'low', 'high'),
  B('sots_press', 'Sots Press', 'squat|push_v', 'low', 'high'),
  B('snatch_pull', 'Snatch Pull', 'hinge', 'high', 'low'),
  B('clean_high_pull', 'Clean High Pull', 'hinge|pull_v', 'high', 'low'),
  B('hang_snatch_high_pull', 'Hang Snatch High Pull', 'hinge|pull_v', 'high', 'low'),
  B('low_hang_snatch_high_pull', 'Low Hang Snatch High Pull', 'hinge|pull_v', 'high', 'low'),
  B('low_hang_clean_pull', 'Low Hang Clean Pull', 'hinge', 'high', 'low'),
  B('romanian_deadlift_snatch_grip', 'Romanian Deadlift Snatch Grip', 'hinge', 'high', 'none'),
  // ── Gym ──────────────────────────────────────────────────────────────────
  ['down_up', 'Down-ups', 'bodyweight', 'core|mono', 'M', 'none', 'low', 'reps', 'reps', null, ''],
  ['l_sit_hold', 'L-Sit', 'gym', 'core', 'G', 'none', 'low', 's', 's', null, ''],
  ['hang_l_sit', 'Hang L-Sit', 'gym', 'core|pull_v', 'G', 'high', 'low', 's', 's', null, 'rig'],
  ['knees_to_elbow', 'Knees-to-Elbows', 'gym', 'core|pull_v', 'G', 'high', 'low', 'reps', 'reps', null, 'rig'],
  ['hand_release_push_up', 'Hand Release Push-ups', 'bodyweight', 'push_h', 'G', 'none', 'high', 'reps', 'reps', null, ''],
  ['superman_push_up', 'Superman Push-ups', 'bodyweight', 'push_h', 'G', 'none', 'high', 'reps', 'reps', null, ''],
  ['lateral_push_up', 'Lateral Push-ups', 'bodyweight', 'push_h', 'G', 'none', 'high', 'reps', 'reps', null, ''],
  ['ring_push_up', 'Ring Push-ups', 'gym', 'push_h', 'G', 'low', 'high', 'reps', 'reps', null, 'rings'],
  ['ring_plank', 'Ring Plank', 'gym', 'core', 'G', 'low', 'low', 's', 's', null, 'rings'],
  ['ring_pullover', 'Ring Pull-over', 'gym', 'pull_v|core', 'G', 'high', 'low', 'reps', 'reps', null, 'rings'],
  ['ring_body_saw', 'Ring Body Saw', 'gym', 'core', 'G', 'low', 'low', 'reps', 'reps', null, 'rings'],
  ['tuck_pull_up', 'Tuck Pull-Ups', 'gym', 'pull_v|core', 'G', 'high', 'low', 'reps', 'reps', null, 'rig'],
  ['kipping_chest_to_ring', 'Kipping Chest-to-Ring', 'gym', 'pull_v', 'G', 'high', 'low', 'reps', 'reps', null, 'rings'],
  ['hips_to_bar', 'Hips-to-Bar', 'gym', 'core|pull_v', 'G', 'high', 'low', 'reps', 'reps', null, 'rig'],
  ['weighted_ring_dip', 'Weighted Ring Dips', 'gym', 'push_v', 'W', 'low', 'high', 'reps', 'reps', 'kg', 'rings'],
  ['weighted_pull_up', 'Weighted Pull-Ups', 'gym', 'pull_v', 'W', 'high', 'low', 'reps', 'reps', 'kg', 'rig'],
  ['weighted_chin_up', 'Weighted Chin-Ups', 'gym', 'pull_v', 'W', 'high', 'low', 'reps', 'reps', 'kg', 'rig'],
  // ── Sauts, burpees, course ───────────────────────────────────────────────
  ['burpee_target', 'Burpees Target', 'bodyweight', 'core|mono', 'M', 'none', 'low', 'reps', 'reps', null, ''],
  ['broad_jump', 'Broad Jumps', 'bodyweight', 'squat|mono', 'M', 'none', 'none', 'reps', 'reps', null, ''],
  ['burpee_pogo', 'Burpees Pogo', 'bodyweight', 'core|mono', 'M', 'none', 'low', 'reps', 'reps', null, ''],
  ['lateral_burpee_box_jump_over', 'Lateral Burpee Box Jump Over', 'bodyweight', 'core|mono', 'M', 'none', 'low', 'reps', 'reps', 'cm', 'box'],
  ['seated_box_jump', 'Seated Box Jumps', 'box', 'squat|mono', 'M', 'none', 'none', 'reps', 'reps', 'cm', 'box'],
  ['sprint', 'Sprint', 'run', 'mono', 'M', 'none', 'none', 'm', 'm|cal', null, ''],
  // ── Accessoires (« Deadbugs » existe déjà : Dead Bug ; « Dual KB Swings » sera un synonyme de KB Swing, côté Manager) ─
  ['zombie_squat', 'Zombie Squat', 'barbell', 'squat', 'W', 'low', 'low', 'reps', 'reps', 'kg', 'barbell|rack'],
  ['db_z_press', 'DB Z Press', 'dumbbell', 'push_v', 'W', 'low', 'high', 'reps', 'reps', 'kg', 'dumbbell'],
  ['kb_z_press', 'KB Z Press', 'kettlebell', 'push_v', 'W', 'low', 'high', 'reps', 'reps', 'kg', 'kettlebell'],
  ['lu_raise', 'Lu Raises', 'dumbbell', 'push_v', 'W', 'low', 'low', 'reps', 'reps', 'kg', 'dumbbell'],
  ['db_floor_press', 'DB Floor Press', 'dumbbell', 'push_h', 'W', 'low', 'high', 'reps', 'reps', 'kg', 'dumbbell'],
  ['ring_triceps_extension', 'Ring Triceps Extensions', 'gym', 'push_h', 'G', 'low', 'low', 'reps', 'reps', null, 'rings'],
  ['ring_biceps_curl', 'Ring Biceps Curls', 'gym', 'pull_h', 'G', 'low', 'none', 'reps', 'reps', null, 'rings'],
  ['ring_face_pull', 'Ring Face Pull', 'gym', 'pull_h', 'G', 'low', 'none', 'reps', 'reps', null, 'rings'],
  ['bodyweight_triceps_extension', 'Bodyweight Triceps Extensions', 'bodyweight', 'push_h', 'G', 'none', 'low', 'reps', 'reps', null, ''],
  ['banded_dead_bug', 'Banded Deadbugs', 'bodyweight', 'core', 'G', 'none', 'none', 'reps', 'reps', null, 'band'],
  ['wall_dead_bug', 'Wall Deadbugs', 'bodyweight', 'core', 'G', 'none', 'none', 'reps', 'reps', null, 'wall'],
  ['side_star_plank', 'Side Star Plank', 'bodyweight', 'core', 'G', 'none', 'low', 's', 's', null, ''],
  ['single_arm_plank', 'Single Arm Plank', 'bodyweight', 'core', 'G', 'none', 'low', 's', 's', null, ''],
  ['side_clamshell_plank', 'Side Clamshell Plank', 'bodyweight', 'core', 'G', 'none', 'low', 's', 's', null, ''],
  ['kb_plank_pull_through', 'KB Plank Pull Through', 'kettlebell', 'core', 'W', 'low', 'low', 'reps', 'reps', 'kg', 'kettlebell'],
  ['weighted_elbow_plank', 'Weighted Elbow Plank', 'bodyweight', 'core', 'W', 'none', 'low', 's', 's', 'kg', ''],
  ['ghd_hip_extension', 'GHD Hip Extensions', 'gym', 'hinge', 'G', 'none', 'none', 'reps', 'reps', null, 'ghd'],
  ['ring_assisted_reverse_nordic_curl', 'Ring Assisted Reverse Nordic Curls', 'gym', 'squat', 'G', 'low', 'none', 'reps', 'reps', null, 'rings'],
  ['plate_press', 'Plate Press', 'other', 'push_h', 'W', 'low', 'high', 'reps', 'reps', 'kg', ''],
  ['plate_row', 'Plate Row', 'other', 'pull_h', 'W', 'low', 'none', 'reps', 'reps', 'kg', ''],
  ['db_crush_grip_curl', 'DB Crush Grip Curl', 'dumbbell', 'pull_h', 'W', 'high', 'none', 'reps', 'reps', 'kg', 'dumbbell'],
  ['banded_leg_extension', 'Banded Leg Extensions', 'bodyweight', 'squat', 'G', 'none', 'none', 'reps', 'reps', null, 'band'],
  ['banded_seated_hamstring_curl', 'Banded Seated Hamstring Curls', 'bodyweight', 'hinge', 'G', 'none', 'none', 'reps', 'reps', null, 'band'],
  ['rower_hamstring_curl', 'Rower Hamstring Curls', 'bodyweight', 'hinge', 'G', 'none', 'none', 'reps', 'reps', null, 'rower'],
  ['db_wall_hack_squat', 'DB Wall Hack Squat', 'dumbbell', 'squat', 'W', 'low', 'none', 'reps', 'reps', 'kg', 'dumbbell|wall'],
  ['barbell_split_squat', 'Barbell Split Squat', 'barbell', 'lunge', 'W', 'low', 'low', 'reps', 'reps', 'kg', 'barbell|rack'],
  ['back_rack_reverse_lunge', 'Back Rack Reverse Lunges', 'barbell', 'lunge', 'W', 'low', 'low', 'reps', 'reps', 'kg', 'barbell|rack'],
  ['single_arm_kb_turkish_sit_up', 'Single Arm KB Turkish Sit-ups', 'kettlebell', 'core', 'W', 'low', 'high', 'reps', 'reps', 'kg', 'kettlebell'],
  ['dual_kb_suitcase_wall_sit', 'Dual KB Suitcase Wall Sit', 'kettlebell', 'squat', 'W', 'high', 'none', 's', 's', 'kg', 'kettlebell|wall'],
  ['single_leg_wall_sit', 'Single Leg Wall Sit', 'bodyweight', 'squat', 'G', 'none', 'none', 's', 's', null, 'wall'],
  ['kb_cyclist_squat', 'KB Cyclist Squat', 'kettlebell', 'squat', 'W', 'low', 'low', 'reps', 'reps', 'kg', 'kettlebell'],
  ['kb_goblet_spanish_squat', 'KB Goblet Spanish Squat', 'kettlebell', 'squat', 'W', 'low', 'low', 'reps', 'reps', 'kg', 'kettlebell|band'],
  ['dball_good_morning', 'D-Ball Good Morning', 'other', 'hinge', 'W', 'low', 'none', 'reps', 'reps', 'kg', ''],
  ['dball_carry', 'D-Ball Carry', 'carry', 'carry', 'W', 'low', 'low', 'm', 'm', 'kg', ''],
  ['dball_clean', 'D-Ball Clean', 'other', 'hinge', 'W', 'high', 'low', 'reps', 'reps', 'kg', ''],
];

const split = (s) => (s ? s.split('|') : []);
const movements = ROWS.map(([id, name, family, pattern, modality, grip, shoulder_load, unit, units, load_unit, equipment]) => ({
  id, name, family, pattern: split(pattern), modality, grip, shoulder_load,
  unit_default: unit, units_allowed: split(units), load_unit,
  weight_functional: 0, weight_hybrid: 0, equipment: split(equipment),
  cadence: null, loads: null, rep_ranges: null, substitutions: null, variant_up: null,
  badge_key: null, active: true, version: 1, notes: NOTE, muscu: null,
}));

// ── contrôles ────────────────────────────────────────────────────────────────
const ids = new Set(movements.map((m) => m.id));
const names = new Set(movements.map((m) => m.name));
if (ids.size !== movements.length || names.size !== movements.length) throw new Error('id ou nom dupliqué dans la liste');
for (const m of movements) {
  if (!/^[a-z][a-z0-9_]*$/.test(m.id)) throw new Error(`id hors snake_case : ${m.id}`);
  if (!m.units_allowed.includes(m.unit_default)) throw new Error(`${m.id} : unité par défaut hors des unités permises`);
}

// ── snapshot : ajout en fin de tableau, rien d'existant n'est réécrit ────────
let snap = fs.readFileSync(SNAPSHOT, 'utf8');
const present = new Set([...snap.matchAll(/^      "id": "([^"]+)",$/gm)].map((m) => m[1]));
const presentNames = new Set([...snap.matchAll(/^      "name": "([^"]+)",$/gm)].map((m) => m[1]));
const toAdd = movements.filter((m) => !present.has(m.id));
for (const m of toAdd) if (presentNames.has(m.name)) throw new Error(`nom déjà au catalogue sous un autre id : ${m.name}`);
if (toAdd.length) {
  const end = snap.lastIndexOf('\n  ]\n}');
  if (end < 0) throw new Error('fin du tableau movements introuvable dans snapshot.ts');
  const block = toAdd.map((m) => JSON.stringify(m, null, 2).replace(/^/gm, '    ')).join(',\n');
  snap = `${snap.slice(0, end)},\n${block}${snap.slice(end)}`;
  fs.writeFileSync(SNAPSHOT, snap);
}

// ── noms anglais (D1 : une entrée par id actif) : les noms sont déjà anglais ─
const EN = path.join(ROOT, 'packages/wod-engine/src/i18n/en.ts');
let en = fs.readFileSync(EN, 'utf8');
const head = en.indexOf('export const mouvements: Readonly<Record<string, string>> = {');
const close = en.indexOf('\n};', head);
if (head < 0 || close < 0) throw new Error('dictionnaire mouvements introuvable dans en.ts');
const enMissing = movements.filter((m) => !new RegExp(`^  ${m.id}: `, 'm').test(en.slice(head, close)));
if (enMissing.length) {
  const lines = enMissing.map((m) => `  ${m.id}: '${m.name.replace(/'/g, "\\'")}',`).join('\n');
  en = `${en.slice(0, close)}\n  // Import PDF K+ Perf (nbstyle69/AthleX-Manager#521, lot 15) : nom du catalogue, déjà anglais\n${lines}${en.slice(close)}`;
  fs.writeFileSync(EN, en);
}

// ── migration ────────────────────────────────────────────────────────────────
const q = (s) => (s == null ? 'NULL' : `'${String(s).replace(/'/g, "''")}'`);
const arr = (a) => `ARRAY[${a.map(q).join(', ')}]::text[]`;
const values = movements.map((m) => `  (${[
  q(m.id), q(m.name), q(m.family), arr(m.pattern), q(m.modality), q(m.grip), q(m.shoulder_load), q(m.unit_default),
  arr(m.units_allowed), q(m.load_unit), 0, 0, arr(m.equipment), 'NULL', 'true', 1, q(m.notes),
].join(', ')})`).join(',\n');
const idList = movements.map((m) => q(m.id)).join(',\n    ');

const HEADER_KEEP = /^-- Appliquée en prod : .*$/m;
const previous = fs.existsSync(MIGRATION) ? fs.readFileSync(MIGRATION, 'utf8').match(HEADER_KEEP)?.[0] : null;
const applied = previous ?? '-- Appliquée en prod : NON.';

fs.writeFileSync(MIGRATION, `-- ═════════════════════════════════════════════════════════════════════════════
-- Catalogue : ${movements.length} mouvements relevés dans les programmes K+ Perf
-- (nbstyle69/AthleX-Manager#521, lot 15, PR 1)
--
${applied}
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \\i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Généré par packages/wod-engine/scripts/catalogue-import-kplus.cjs (source
-- unique des lignes ; ne pas éditer à la main hors de l'en-tête « Appliquée »).
--
-- Pourquoi : l'import PDF du Manager résout les mouvements par ce catalogue ;
-- ceux-ci, absents, restaient non résolus. Ce lot ne sert qu'à la résolution :
--   * weight_functional = weight_hybrid = 0 : jamais tirés en metcon ;
--   * discipline_muscu = false (défaut), aucune colonne musculation : jamais
--     tirés en musculation ;
--   * badge_key NULL : aucun badge ni compteur ;
--   * cadence, loads, rep_ranges, substitutions, variant_up NULL.
-- Additif et rejouable (ON CONFLICT (id) DO NOTHING) : aucune ligne existante
-- n'est modifiée, aucune supprimée. Retour arrière : supabase/retours/${STEM}.
-- « Deadbugs » n'y est pas : il existe déjà (dead_bug, « Dead Bug »). « Dual KB Swings »
-- non plus : synonyme de « KB Swing » côté Manager (PR 2), comme « Dual DB » → « DB ».
-- ═════════════════════════════════════════════════════════════════════════════

INSERT INTO public.movement_catalog
  (id, name, family, pattern, modality, grip, shoulder_load, unit_default, units_allowed,
   load_unit, weight_functional, weight_hybrid, equipment, badge_key, active, version, notes)
VALUES
${values}
ON CONFLICT (id) DO NOTHING;
`);

fs.writeFileSync(RETOUR, `-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de ${STEM} (nbstyle69/AthleX-Manager#521, lot 15)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Supprime les seules lignes ajoutées, par id. Généré par
-- packages/wod-engine/scripts/catalogue-import-kplus.cjs.
-- ═════════════════════════════════════════════════════════════════════════════

DELETE FROM public.movement_catalog
 WHERE id IN (
    ${idList}
 );
`);

console.log(`${movements.length} lignes ; snapshot : ${toAdd.length} ajoutée(s), ${movements.length - toAdd.length} déjà présente(s)`);
console.log(`migration : ${path.relative(ROOT, MIGRATION)}`);
console.log(`retour    : ${path.relative(ROOT, RETOUR)}`);
