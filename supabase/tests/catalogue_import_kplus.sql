-- ═════════════════════════════════════════════════════════════════════════════
-- Catalogue : mouvements K+ Perf (nbstyle69/AthleX-Manager#521, lot 15,
-- migration 20270179)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR, depuis la
-- racine du dépôt (la migration et son retour arrière sont rejoués par \i).
--   K1  les 87 lignes sont là, jamais tirables : poids metcon 0, aucune colonne
--       musculation, badge_key NULL, actives ;
--   K2  rejouée une seconde fois : aucune ligne ajoutée, aucune ligne
--       existante modifiée (empreinte md5 des autres lignes) ;
--   R   retour arrière : les 87 lignes, et elles seules, disparaissent ;
--       migration rejouée : les 87 reviennent, à l'identique.
-- Tout se passe dans une transaction annulée.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on

BEGIN;

-- 16 de ces lignes sont réglées ensuite par 20270183 (nbstyle69/athlex-app#734) : on revient ici à l'état de ce lot.
\i supabase/retours/20270183000000_apres_ma_classe_poids.sql

CREATE TEMP TABLE k_ref ON COMMIT DROP AS
SELECT
  (SELECT count(*) FROM public.movement_catalog) AS total,
  (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
    WHERE t.notes IS DISTINCT FROM 'Import PDF K+ Perf (lot 15) : résolu par l''import du Manager, jamais tiré') AS autres,
  (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
    WHERE t.notes = 'Import PDF K+ Perf (lot 15) : résolu par l''import du Manager, jamais tiré') AS ajoutees,
  (SELECT md5(string_agg(row(t.id, t.name, t.family, t.pattern, t.modality, t.grip, t.shoulder_load, t.unit_default,
         t.units_allowed, t.load_unit, t.weight_functional, t.weight_hybrid, t.equipment, t.badge_key, t.active, t.version)::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
    WHERE t.notes = 'Import PDF K+ Perf (lot 15) : résolu par l''import du Manager, jamais tiré') AS contenu;

CREATE FUNCTION pg_temp.ajoutees() RETURNS SETOF public.movement_catalog LANGUAGE sql AS $$
  SELECT * FROM public.movement_catalog
   WHERE notes = 'Import PDF K+ Perf (lot 15) : résolu par l''import du Manager, jamais tiré'
$$;

-- ── K1 ───────────────────────────────────────────────────────────────────────
DO $t$
DECLARE v_n int; v_fautives text;
BEGIN
  SELECT count(*) INTO v_n FROM pg_temp.ajoutees();
  IF v_n <> 87 THEN RAISE EXCEPTION 'K1 : % ligne(s) ajoutée(s), 87 attendues', v_n; END IF;

  SELECT string_agg(id, ', ' ORDER BY id) INTO v_fautives FROM pg_temp.ajoutees()
   WHERE weight_functional <> 0 OR weight_hybrid <> 0
      OR weight_bodyweight <> 0 OR weight_box <> 0 OR weight_gym <> 0 OR discipline_muscu
      OR badge_key IS NOT NULL OR NOT active
      OR cadence IS NOT NULL OR loads IS NOT NULL OR rep_ranges IS NOT NULL
      OR substitutions IS NOT NULL OR variant_up IS NOT NULL;
  IF v_fautives IS NOT NULL THEN RAISE EXCEPTION 'K1 : lignes tirables, badgées ou incomplètes : %', v_fautives; END IF;

  -- « Deadbugs » est un synonyme de la ligne existante, pas une ligne.
  IF EXISTS (SELECT 1 FROM pg_temp.ajoutees() WHERE lower(name) IN ('deadbugs', 'dead bug')) THEN
    RAISE EXCEPTION 'K1 : doublon de Dead Bug ajouté';
  END IF;
END $t$;

-- ── K2 ───────────────────────────────────────────────────────────────────────
\i supabase/migrations/20270179000000_catalogue_import_kplus.sql
DO $t$
DECLARE r k_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM k_ref;
  IF (SELECT count(*) FROM public.movement_catalog) <> r.total THEN RAISE EXCEPTION 'K2 : la migration rejouée ajoute des lignes'; END IF;
  IF (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
       WHERE t.notes IS DISTINCT FROM 'Import PDF K+ Perf (lot 15) : résolu par l''import du Manager, jamais tiré') IS DISTINCT FROM r.autres THEN
    RAISE EXCEPTION 'K2 : une ligne existante a changé';
  END IF;
END $t$;

-- ── R ────────────────────────────────────────────────────────────────────────
\i supabase/retours/20270179000000_catalogue_import_kplus.sql
DO $t$
DECLARE r k_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM k_ref;
  IF EXISTS (SELECT 1 FROM pg_temp.ajoutees()) THEN RAISE EXCEPTION 'R : des lignes ajoutées restent'; END IF;
  IF (SELECT count(*) FROM public.movement_catalog) <> r.total - 87 THEN RAISE EXCEPTION 'R : le retour supprime autre chose'; END IF;
  IF (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM public.movement_catalog t) IS DISTINCT FROM r.autres THEN
    RAISE EXCEPTION 'R : les lignes d''avant ne sont pas intactes';
  END IF;
END $t$;
\i supabase/migrations/20270179000000_catalogue_import_kplus.sql
DO $t$
DECLARE r k_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM k_ref;
  IF (SELECT count(*) FROM pg_temp.ajoutees()) <> 87 THEN RAISE EXCEPTION 'R : la migration rejouée ne remet pas les 87 lignes'; END IF;
  -- created_at / updated_at changent : empreinte sur les colonnes de contenu.
  IF (SELECT md5(string_agg(row(t.id, t.name, t.family, t.pattern, t.modality, t.grip, t.shoulder_load, t.unit_default,
         t.units_allowed, t.load_unit, t.weight_functional, t.weight_hybrid, t.equipment, t.badge_key, t.active, t.version)::text, '|' ORDER BY t.id)) FROM pg_temp.ajoutees() t) IS DISTINCT FROM r.contenu THEN
    RAISE EXCEPTION 'R : les lignes rejouées diffèrent des lignes d''origine';
  END IF;
END $t$;

ROLLBACK;
\echo '    ok'
