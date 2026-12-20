-- ═════════════════════════════════════════════════════════════════════════════
-- Catalogue : « Clean » et « Snatch » seuls (nbstyle69/AthleX-Manager#521, lot 17,
-- migration 20270180)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR, depuis la
-- racine du dépôt (la migration et son retour arrière sont rejoués par \i).
--   C1  les 2 lignes sont là, jamais tirables : poids metcon 0, aucune colonne
--       musculation, badge_key NULL, actives, aucune ligne movement_stats_keys ;
--   C2  rejouée une seconde fois : aucune ligne ajoutée, aucune ligne
--       existante modifiée (empreinte md5 des autres lignes) ;
--   R   retour arrière : les 2 lignes, et elles seules, disparaissent ;
--       migration rejouée : les 2 reviennent, à l'identique.
-- Tout se passe dans une transaction annulée.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on

BEGIN;

CREATE TEMP TABLE c_ref ON COMMIT DROP AS
SELECT
  (SELECT count(*) FROM public.movement_catalog) AS total,
  (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
    WHERE t.id NOT IN ('clean', 'snatch')) AS autres,
  (SELECT md5(string_agg(row(t.id, t.name, t.family, t.pattern, t.modality, t.grip, t.shoulder_load, t.unit_default,
         t.units_allowed, t.load_unit, t.weight_functional, t.weight_hybrid, t.equipment, t.badge_key, t.active, t.version, t.notes)::text, '|' ORDER BY t.id))
     FROM public.movement_catalog t WHERE t.id IN ('clean', 'snatch')) AS contenu;

-- ── C1 ───────────────────────────────────────────────────────────────────────
DO $t$
DECLARE v_n int; v_fautives text;
BEGIN
  SELECT count(*) INTO v_n FROM public.movement_catalog WHERE id IN ('clean', 'snatch');
  IF v_n <> 2 THEN RAISE EXCEPTION 'C1 : % ligne(s) clean / snatch, 2 attendues', v_n; END IF;
  IF EXISTS (SELECT 1 FROM public.movement_catalog WHERE id = 'clean' AND name <> 'Clean')
     OR EXISTS (SELECT 1 FROM public.movement_catalog WHERE id = 'snatch' AND name <> 'Snatch') THEN
    RAISE EXCEPTION 'C1 : nom inattendu';
  END IF;

  SELECT string_agg(id, ', ' ORDER BY id) INTO v_fautives FROM public.movement_catalog
   WHERE id IN ('clean', 'snatch')
     AND (weight_functional <> 0 OR weight_hybrid <> 0
      OR weight_bodyweight <> 0 OR weight_box <> 0 OR weight_gym <> 0 OR discipline_muscu
      OR badge_key IS NOT NULL OR NOT active
      OR cadence IS NOT NULL OR loads IS NOT NULL OR rep_ranges IS NOT NULL
      OR substitutions IS NOT NULL OR variant_up IS NOT NULL);
  IF v_fautives IS NOT NULL THEN RAISE EXCEPTION 'C1 : lignes tirables, badgées ou incomplètes : %', v_fautives; END IF;

  -- Crédit différé au lot des badges : rien dans movement_stats_keys.
  IF EXISTS (SELECT 1 FROM public.movement_stats_keys WHERE catalog_id IN ('clean', 'snatch')) THEN
    RAISE EXCEPTION 'C1 : clean / snatch crédités par movement_stats_keys';
  END IF;
END $t$;

-- ── C2 ───────────────────────────────────────────────────────────────────────
\i supabase/migrations/20270180000000_catalogue_clean_snatch.sql
DO $t$
DECLARE r c_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM c_ref;
  IF (SELECT count(*) FROM public.movement_catalog) <> r.total THEN RAISE EXCEPTION 'C2 : la migration rejouée ajoute des lignes'; END IF;
  IF (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
       WHERE t.id NOT IN ('clean', 'snatch')) IS DISTINCT FROM r.autres THEN
    RAISE EXCEPTION 'C2 : une ligne existante a changé';
  END IF;
END $t$;

-- ── R ────────────────────────────────────────────────────────────────────────
\i supabase/retours/20270180000000_catalogue_clean_snatch.sql
DO $t$
DECLARE r c_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM c_ref;
  IF EXISTS (SELECT 1 FROM public.movement_catalog WHERE id IN ('clean', 'snatch')) THEN RAISE EXCEPTION 'R : clean / snatch restent'; END IF;
  IF (SELECT count(*) FROM public.movement_catalog) <> r.total - 2 THEN RAISE EXCEPTION 'R : le retour supprime autre chose'; END IF;
  IF (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM public.movement_catalog t) IS DISTINCT FROM r.autres THEN
    RAISE EXCEPTION 'R : les lignes d''avant ne sont pas intactes';
  END IF;
END $t$;
\i supabase/migrations/20270180000000_catalogue_clean_snatch.sql
DO $t$
DECLARE r c_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM c_ref;
  -- created_at / updated_at changent : empreinte sur les colonnes de contenu.
  IF (SELECT md5(string_agg(row(t.id, t.name, t.family, t.pattern, t.modality, t.grip, t.shoulder_load, t.unit_default,
         t.units_allowed, t.load_unit, t.weight_functional, t.weight_hybrid, t.equipment, t.badge_key, t.active, t.version, t.notes)::text, '|' ORDER BY t.id))
       FROM public.movement_catalog t WHERE t.id IN ('clean', 'snatch')) IS DISTINCT FROM r.contenu THEN
    RAISE EXCEPTION 'R : la migration rejouée ne remet pas les 2 lignes à l''identique';
  END IF;
END $t$;

ROLLBACK;
\echo '    ok'
