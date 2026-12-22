#!/usr/bin/env node
/* eslint-disable */
// nbstyle69/athlex-app#734 : 17 mouvements du catalogue réglés pour « Après ma classe ».
//
//   node packages/wod-engine/scripts/catalogue-apres-ma-classe.cjs
//
// Source unique des réglages : catalog/apres-ma-classe-v1.csv. Écrit (idempotent, rejouable) :
//   supabase/migrations/20270183000000_apres_ma_classe_poids.sql
//   supabase/retours/20270183000000_apres_ma_classe_poids.sql
//   packages/wod-engine/src/catalog/snapshot.ts : les 17 lignes, et elles seules.
// Les plafonds de volume du CSV sont recopiés à la main dans src/bank/index.ts
// (`MOVEMENT_CAPS`) ; seed-sync.test.ts échoue s'ils divergent.
//
// Script frère de catalogue-clean-snatch.cjs (jamais import-catalog.cjs, qui n'est plus
// reproductible : nbstyle69/athlex-app#736).
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '../../..');
const PKG = path.resolve(__dirname, '..');
const SNAPSHOT = path.join(PKG, 'src/catalog/snapshot.ts');
const STEM = '20270183000000_apres_ma_classe_poids.sql';
const MIGRATION = path.join(ROOT, 'supabase/migrations', STEM);
const RETOUR = path.join(ROOT, 'supabase/retours', STEM);
const BANK_VERSION = 4; // version des plafonds déjà en base : la banque ne change pas de version

const CATEGORIES = { scaled: 1.3, inter: 1.15, rx: 1, rxplus: 0.92, elite: 0.85, pro: 0.8 };
const FORMATS = ['amrap', 'for_time', 'emom', 'interval'];

const [head, ...body] = fs.readFileSync(path.join(PKG, 'catalog/apres-ma-classe-v1.csv'), 'utf8').trim().split(/\r?\n/);
const cols = head.split(',');
const rows = body.map((l) => {
  const v = l.split(',');
  if (v.length !== cols.length) throw new Error(`colonnes : ${l}`);
  return Object.fromEntries(cols.map((c, i) => [c, v[i]]));
});

let snap = fs.readFileSync(SNAPSHOT, 'utf8');
const start = snap.indexOf('Catalog = ') + 'Catalog = '.length;
const end = snap.lastIndexOf(' as Catalog;');
const catalog = JSON.parse(snap.slice(start, end));
const byId = new Map(catalog.movements.map((m) => [m.id, m]));

const settings = rows.map((r) => {
  const m = byId.get(r.id);
  if (!m) throw new Error(`${r.id} : absent du catalogue`);
  if (m.weight_functional !== 0 || m.weight_hybrid !== 0) throw new Error(`${r.id} : déjà tirable ailleurs`);
  if (m.badge_key !== null) throw new Error(`${r.id} : badge_key renseigné`);
  if (m.unit_default !== r.unit) throw new Error(`${r.id} : unité ${r.unit}, catalogue ${m.unit_default}`);
  const weight = Number(r.weight_after_class);
  if (!Number.isInteger(weight) || weight < 1 || weight > 10) throw new Error(`${r.id} : poids hors 1-10`);
  const rx = Number(r.cadence_rx_s_per_unit);
  const cadence = Object.fromEntries(Object.entries(CATEGORIES).map(([c, f]) => [c, { [r.unit]: Math.round(rx * f * 100) / 100 }]));
  const ranges = Object.fromEntries(FORMATS.map((f) => [f, r[f].split('-').map(Number)]));
  for (const [f, [lo, hi]] of Object.entries(ranges)) if (!(lo > 0 && hi >= lo)) throw new Error(`${r.id} : plage ${f}`);
  const subs = {};
  for (const c of ['scaled', 'inter']) if (r[`easier_${c}`]) {
    if (!byId.has(r[`easier_${c}`])) throw new Error(`${r.id} : version facile inconnue`);
    subs[c] = r[`easier_${c}`];
  }
  // après la classe seule la bande légère est lue : même charge dans les trois
  const loads = r.load_rx ? Object.fromEntries(Object.keys(CATEGORIES).map((c) => {
    const pair = r[`load_${c}`].split('/').map(Number);
    if (pair.length !== 2 || !pair.every((n) => n > 0)) throw new Error(`${r.id} : charge ${c}`);
    return [c, { light: pair, medium: pair, heavy: pair }];
  })) : null;
  return {
    id: r.id, family: r.family, equipment: r.equipment ? r.equipment.split('|') : [], weight_after_class: weight,
    cadence, loads, rep_ranges: { [r.unit]: ranges }, substitutions: Object.keys(subs).length ? subs : null,
    cap: { label: m.name, unit: r.unit, rx: Number(r.cap_rx) },
  };
});
if (settings.length !== 17 || new Set(settings.map((s) => s.id)).size !== 17) throw new Error('17 mouvements attendus');

// ── snapshot : seules les 17 lignes changent ─────────────────────────────────
for (const { cap, ...s } of settings) {
  const m = byId.get(s.id);
  const next = {};
  for (const k of Object.keys(m)) {
    if (k === 'weight_after_class') continue;
    next[k] = k in s ? s[k] : m[k];
    if (k === 'weight_hybrid') next.weight_after_class = s.weight_after_class;
  }
  catalog.movements[catalog.movements.indexOf(m)] = next;
}
const nextSnap = snap.slice(0, start) + JSON.stringify(catalog, null, 2) + snap.slice(end);

// ── SQL ──────────────────────────────────────────────────────────────────────
const q = (s) => (s == null ? 'NULL' : `'${String(s).replace(/'/g, "''")}'`);
const arr = (a) => `ARRAY[${a.map(q).join(', ')}]::text[]`;
const jb = (v) => (v == null ? 'NULL::jsonb' : `${q(JSON.stringify(v))}::jsonb`);
const previous = fs.existsSync(MIGRATION) ? fs.readFileSync(MIGRATION, 'utf8').match(/^-- Appliquée en prod : .*$/m)?.[0] : null;
const applied = previous ?? '-- Appliquée en prod : NON.';
const BAR = `-- ${'═'.repeat(77)}`;

// État d'avant, écrit en dur : le retour ne doit pas dépendre du snapshot, déjà réglé.
const AVANT_FAMILLE = { kb_plank_pull_through: 'kettlebell', lu_raise: 'dumbbell' };
const AVANT_MATERIEL = { burpee_pogo: [] };

fs.writeFileSync(MIGRATION, `${BAR}
-- « Après ma classe » : poids dédié et réglages de 17 mouvements (nbstyle69/athlex-app#734)
--
${applied}
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \\i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Généré par packages/wod-engine/scripts/catalogue-apres-ma-classe.cjs depuis
-- catalog/apres-ma-classe-v1.csv ; ne pas éditer hors de la ligne « Appliquée ».
--
--   * colonne weight_after_class, lue seulement par « Après ma classe » en
--     Functional ; weight_functional et weight_hybrid restent à 0 : ni le WOD
--     express ni la programmation ne tirent ces mouvements ;
--   * 17 lignes réglées (cadence, plages, charges, versions faciles) ;
--     kb_plank_pull_through et lu_raise passent en famille bodyweight,
--     burpee_pogo reçoit le matériel barbell ;
--   * 17 plafonds de volume ; badge_key reste NULL.
-- Aucune autre ligne n'est modifiée. Rejouable. Retour : supabase/retours/${STEM}.
${BAR}

ALTER TABLE public.movement_catalog
  ADD COLUMN IF NOT EXISTS weight_after_class smallint NOT NULL DEFAULT 0
    CONSTRAINT movement_catalog_weight_after_class_check CHECK (weight_after_class BETWEEN 0 AND 10);

COMMENT ON COLUMN public.movement_catalog.weight_after_class IS
  'Poids de tirage lu seulement par « Après ma classe » (Functional). 0 : le mouvement garde weight_functional.';

DO $m$
DECLARE v_n int;
BEGIN
  UPDATE public.movement_catalog AS c SET
    weight_after_class = v.weight_after_class, family = v.family, equipment = v.equipment, cadence = v.cadence,
    loads = v.loads, rep_ranges = v.rep_ranges, substitutions = v.substitutions, updated_at = now()
  FROM (VALUES
${settings.map((s) => `    (${[q(s.id), `${s.weight_after_class}::smallint`, q(s.family), arr(s.equipment), jb(s.cadence), jb(s.loads), jb(s.rep_ranges), jb(s.substitutions)].join(', ')})`).join(',\n')}
  ) AS v(id, weight_after_class, family, equipment, cadence, loads, rep_ranges, substitutions)
  WHERE c.id = v.id AND c.active AND c.weight_functional = 0 AND c.weight_hybrid = 0 AND c.badge_key IS NULL;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 17 THEN RAISE EXCEPTION 'apres_ma_classe_poids : % ligne(s) réglée(s), 17 attendues', v_n; END IF;
END $m$;

INSERT INTO public.wod_volume_caps (label, ids, family, band, unit, rx_total, active, version)
VALUES
${settings.map((s) => `  (${q(s.cap.label)}, ${arr([s.id])}, NULL, NULL, ${q(s.cap.unit)}, ${s.cap.rx}, true, ${BANK_VERSION})`).join(',\n')}
ON CONFLICT (label) DO UPDATE SET
  ids = EXCLUDED.ids, family = EXCLUDED.family, band = EXCLUDED.band, unit = EXCLUDED.unit,
  rx_total = EXCLUDED.rx_total, active = EXCLUDED.active, version = EXCLUDED.version, updated_at = now();
`);

const idList = settings.map((s) => q(s.id)).join(', ');
const cas = (o, f) => Object.entries(o).map(([id, v]) => ` WHEN ${q(id)} THEN ${f(v)}`).join('');
fs.writeFileSync(RETOUR, `${BAR}
-- Retour arrière de ${STEM} (nbstyle69/athlex-app#734)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Rend aux 17 lignes leur contenu d'avant (aucun réglage de tirage), retire les
-- 17 plafonds et la colonne. L'app à jour sans la colonne tire comme avant.
-- Généré par packages/wod-engine/scripts/catalogue-apres-ma-classe.cjs.
${BAR}

UPDATE public.movement_catalog SET
  family = CASE id${cas(AVANT_FAMILLE, q)} ELSE family END,
  equipment = CASE id${cas(AVANT_MATERIEL, arr)} ELSE equipment END,
  cadence = NULL, loads = NULL, rep_ranges = NULL, substitutions = NULL, updated_at = now()
 WHERE id IN (${idList});

DELETE FROM public.wod_volume_caps
 WHERE label IN (${settings.map((s) => q(s.cap.label)).join(', ')});

ALTER TABLE public.movement_catalog DROP COLUMN IF EXISTS weight_after_class;
`);
fs.writeFileSync(SNAPSHOT, nextSnap);
console.log(`${settings.length} mouvements réglés ; ${path.relative(ROOT, MIGRATION)}`);
if (process.argv.includes('--plafonds')) for (const s of settings) console.log(`  { label: ${q(s.cap.label)}, ids: [${q(s.id)}], unit: ${q(s.cap.unit)}, rx: ${s.cap.rx} },`);
