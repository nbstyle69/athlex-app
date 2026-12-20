#!/usr/bin/env node
/* eslint-disable */
// Lot 17 de nbstyle69/AthleX-Manager#521 : « Clean » et « Snatch » seuls, pour que l'import
// PDF du Manager les résolve sur ces lignes et non plus sur Squat Clean / Squat Snatch.
//
//   node packages/wod-engine/scripts/catalogue-clean-snatch.cjs
//
// Script frère de catalogue-import-kplus.cjs (même méthode, cf. nbstyle69/athlex-app#736 :
// jamais import-catalog.cjs). Écrit (idempotent, rejouable) :
//   supabase/migrations/20270180000000_catalogue_clean_snatch.sql
//   supabase/retours/20270180000000_catalogue_clean_snatch.sql
//   packages/wod-engine/src/catalog/snapshot.ts : lignes ajoutées à la fin, les
//     lignes existantes ne sont ni relues ni réécrites.
//
// Toutes les lignes : weight_functional = weight_hybrid = 0 (jamais tirées en
// metcon), pas de colonnes musculation (jamais tirées en musculation), badge_key NULL,
// cadence / loads / rep_ranges / substitutions NULL, active = true.
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '../../..');
const SNAPSHOT = path.join(ROOT, 'packages/wod-engine/src/catalog/snapshot.ts');
const STEM = '20270180000000_catalogue_clean_snatch.sql';
const MIGRATION = path.join(ROOT, 'supabase/migrations', STEM);
const RETOUR = path.join(ROOT, 'supabase/retours', STEM);
const NOTE = 'Import PDF (lot 17) : « Clean » / « Snatch » seuls, résolus par l\'import du Manager, jamais tirés';

// [id, nom, famille, patterns, modalité, prise, épaules, unité, unités permises, load_unit, matériel]
// Matériel : jetons existants seulement (un jeton nouveau ajouterait une puce au générateur).
const B = (id, name, pattern, grip, shoulder) => [id, name, 'barbell', pattern, 'W', grip, shoulder, 'reps', 'reps', 'kg', 'barbell'];
const ROWS = [
  B('clean', 'Clean', 'hinge|squat', 'high', 'low'),
  B('snatch', 'Snatch', 'hinge|squat', 'high', 'high'),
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
  en = `${en.slice(0, close)}\n  // Import PDF (nbstyle69/AthleX-Manager#521, lot 17) : nom du catalogue, déjà anglais\n${lines}${en.slice(close)}`;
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
-- Catalogue : « Clean » et « Snatch » seuls (nbstyle69/AthleX-Manager#521, lot 17, PR 1)
--
${applied}
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \\i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Généré par packages/wod-engine/scripts/catalogue-clean-snatch.cjs (source
-- unique des lignes ; ne pas éditer à la main hors de l'en-tête « Appliquée »).
--
-- Pourquoi : l'import PDF du Manager résolvait « Clean » et « Snatch » seuls sur
-- Squat Clean / Squat Snatch, faute de ligne. Ce lot ne sert qu'à la résolution :
--   * weight_functional = weight_hybrid = 0 : jamais tirés en metcon ;
--   * discipline_muscu = false (défaut), aucune colonne musculation : jamais
--     tirés en musculation ;
--   * badge_key NULL, aucune ligne dans movement_stats_keys : aucun badge ni
--     compteur (crédit différé au lot des badges) ;
--   * cadence, loads, rep_ranges, substitutions, variant_up NULL.
-- Additif et rejouable (ON CONFLICT (id) DO NOTHING) : aucune ligne existante
-- n'est modifiée, aucune supprimée. Retour arrière : supabase/retours/${STEM}.
-- ═════════════════════════════════════════════════════════════════════════════

INSERT INTO public.movement_catalog
  (id, name, family, pattern, modality, grip, shoulder_load, unit_default, units_allowed,
   load_unit, weight_functional, weight_hybrid, equipment, badge_key, active, version, notes)
VALUES
${values}
ON CONFLICT (id) DO NOTHING;
`);

fs.writeFileSync(RETOUR, `-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de ${STEM} (nbstyle69/AthleX-Manager#521, lot 17)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Supprime les seules lignes ajoutées, par id. Généré par
-- packages/wod-engine/scripts/catalogue-clean-snatch.cjs.
-- ═════════════════════════════════════════════════════════════════════════════

DELETE FROM public.movement_catalog
 WHERE id IN (
    ${idList}
 );
`);

console.log(`${movements.length} lignes ; snapshot : ${toAdd.length} ajoutée(s), ${movements.length - toAdd.length} déjà présente(s)`);
console.log(`migration : ${path.relative(ROOT, MIGRATION)}`);
console.log(`retour    : ${path.relative(ROOT, RETOUR)}`);
