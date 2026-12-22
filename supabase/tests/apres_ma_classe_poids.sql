-- ═════════════════════════════════════════════════════════════════════════════
-- « Après ma classe » : poids dédié et réglages de 17 mouvements
-- (nbstyle69/athlex-app#734, migration 20270183)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR, depuis la
-- racine du dépôt (migration et retour arrière rejoués par \i).
--   P1  17 lignes réglées, jamais tirables ailleurs (poids metcon 0), aucun
--       badge ; la colonne refuse NULL et toute valeur hors 0-10 ; 17 plafonds ;
--   P2  rejouée : les 17 lignes au même contenu, aucune autre ligne touchée
--       (md5 complet, updated_at compris), clés de badges inchangées ;
--   R   retour arrière : colonne et plafonds retirés, les autres lignes
--       intactes, les 17 identiques aux lignes que créent les migrations
--       d'origine ; migration rejouée : tout revient à l'identique.
-- Tout se passe dans une transaction annulée.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on

BEGIN;

CREATE TEMP TABLE p_ids ON COMMIT DROP AS SELECT unnest(ARRAY[
  'dead_bug', 'side_star_plank', 'single_arm_plank', 'ring_plank', 'ring_body_saw', 'kb_plank_pull_through', 'l_sit_hold',
  'kb_cyclist_squat', 'single_leg_wall_sit', 'ghd_hip_extension', 'ring_push_up', 'lu_raise', 'ring_biceps_curl',
  'ring_triceps_extension', 'down_up', 'broad_jump', 'burpee_pogo']) AS id;

-- Par jsonb : la colonne disparaît au retour, l'empreinte des autres lignes l'ignore.
CREATE FUNCTION pg_temp.autres() RETURNS text LANGUAGE sql AS $$
  SELECT md5(string_agg((to_jsonb(t) - 'weight_after_class')::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
   WHERE t.id NOT IN (SELECT id FROM p_ids)
$$;
CREATE FUNCTION pg_temp.reglees() RETURNS text LANGUAGE sql AS $$
  SELECT md5(string_agg((to_jsonb(t) - 'updated_at' - 'created_at')::text, '|' ORDER BY t.id)) FROM public.movement_catalog t
   WHERE t.id IN (SELECT id FROM p_ids)
$$;
CREATE FUNCTION pg_temp.plafonds() RETURNS text LANGUAGE sql AS $$
  SELECT md5(string_agg((to_jsonb(c) - 'updated_at' - 'created_at')::text, '|' ORDER BY c.label)) FROM public.wod_volume_caps c
$$;

CREATE TEMP TABLE p_ref ON COMMIT DROP AS
SELECT pg_temp.autres() AS autres, pg_temp.reglees() AS reglees, pg_temp.plafonds() AS plafonds,
  (SELECT count(*) FROM public.movement_catalog) AS total, (SELECT count(*) FROM public.wod_volume_caps) AS caps,
  (SELECT md5(string_agg(k::text, '|' ORDER BY k::text)) FROM public.movement_stats_keys k) AS cles;

-- ── P1 ───────────────────────────────────────────────────────────────────────
DO $t$
DECLARE v_n int; v_txt text; v_val smallint;
BEGIN
  SELECT count(*) INTO v_n FROM public.movement_catalog WHERE weight_after_class > 0;
  IF v_n <> 17 THEN RAISE EXCEPTION 'P1 : % ligne(s) à poids dédié, 17 attendues', v_n; END IF;
  SELECT string_agg(id, ', ') INTO v_txt FROM public.movement_catalog
   WHERE (weight_after_class > 0) IS DISTINCT FROM (id IN (SELECT id FROM p_ids));
  IF v_txt IS NOT NULL THEN RAISE EXCEPTION 'P1 : poids dédié sur la mauvaise ligne : %', v_txt; END IF;
  SELECT string_agg(id, ', ') INTO v_txt FROM public.movement_catalog
   WHERE id IN (SELECT id FROM p_ids)
     AND (weight_functional <> 0 OR weight_hybrid <> 0 OR badge_key IS NOT NULL OR NOT active OR cadence IS NULL OR rep_ranges IS NULL);
  IF v_txt IS NOT NULL THEN RAISE EXCEPTION 'P1 : tirables ailleurs, badgées ou incomplètes : %', v_txt; END IF;
  IF (SELECT array_agg(family ORDER BY id) FROM public.movement_catalog WHERE id IN ('kb_plank_pull_through', 'lu_raise'))
     <> ARRAY['bodyweight', 'bodyweight'] THEN RAISE EXCEPTION 'P1 : familles'; END IF;
  SELECT count(*) INTO v_n FROM public.wod_volume_caps c WHERE c.active AND c.ids <@ (SELECT array_agg(id) FROM p_ids) AND cardinality(c.ids) = 1;
  IF v_n <> 17 THEN RAISE EXCEPTION 'P1 : % plafond(s), 17 attendus', v_n; END IF;

  FOREACH v_val IN ARRAY ARRAY[-1, 11, NULL]::smallint[] LOOP
    BEGIN
      UPDATE public.movement_catalog SET weight_after_class = v_val WHERE id = 'down_up';
      RAISE EXCEPTION 'P1 : valeur acceptée : %', v_val;
    EXCEPTION WHEN check_violation OR not_null_violation THEN NULL;
    END;
  END LOOP;
END $t$;

-- ── P2 ───────────────────────────────────────────────────────────────────────
\i supabase/migrations/20270183000000_apres_ma_classe_poids.sql
DO $t$
DECLARE r p_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM p_ref;
  IF (SELECT count(*) FROM public.movement_catalog) <> r.total THEN RAISE EXCEPTION 'P2 : le nombre de lignes change'; END IF;
  IF pg_temp.autres() IS DISTINCT FROM r.autres THEN RAISE EXCEPTION 'P2 : une autre ligne a changé'; END IF;
  IF pg_temp.reglees() IS DISTINCT FROM r.reglees THEN RAISE EXCEPTION 'P2 : les 17 lignes diffèrent'; END IF;
  IF pg_temp.plafonds() IS DISTINCT FROM r.plafonds THEN RAISE EXCEPTION 'P2 : les plafonds diffèrent'; END IF;
END $t$;

-- ── R ────────────────────────────────────────────────────────────────────────
\i supabase/retours/20270183000000_apres_ma_classe_poids.sql
CREATE TEMP TABLE p_retour ON COMMIT DROP AS SELECT pg_temp.reglees() AS reglees;
DO $t$
DECLARE r p_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM p_ref;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'movement_catalog' AND column_name = 'weight_after_class') THEN
    RAISE EXCEPTION 'R : la colonne reste';
  END IF;
  IF (SELECT count(*) FROM public.movement_catalog) <> r.total THEN RAISE EXCEPTION 'R : le nombre de lignes change'; END IF;
  IF pg_temp.autres() IS DISTINCT FROM r.autres THEN RAISE EXCEPTION 'R : une autre ligne a changé'; END IF;
  IF (SELECT count(*) FROM public.wod_volume_caps) <> r.caps - 17 THEN RAISE EXCEPTION 'R : plafonds'; END IF;
  -- dead_bug vient d'une autre migration que les 16 autres (lot A, sans réglage metcon)
  IF NOT EXISTS (SELECT 1 FROM public.movement_catalog WHERE id = 'dead_bug' AND family = 'bodyweight' AND equipment = '{}'
       AND cadence IS NULL AND loads IS NULL AND rep_ranges IS NULL AND substitutions IS NULL) THEN RAISE EXCEPTION 'R : dead_bug'; END IF;
END $t$;
-- Les 16 autres, recréées par leur migration d'origine : le retour doit avoir rendu exactement ces lignes.
\i supabase/retours/20270179000000_catalogue_import_kplus.sql
\i supabase/migrations/20270179000000_catalogue_import_kplus.sql
DO $t$
BEGIN
  IF pg_temp.reglees() IS DISTINCT FROM (SELECT reglees FROM p_retour) THEN RAISE EXCEPTION 'R : les 17 lignes ne sont pas celles d''avant'; END IF;
END $t$;
-- Première application depuis l'état d'avant : aucune autre ligne que les 17 ne bouge.
CREATE TEMP TABLE p_avant ON COMMIT DROP AS SELECT pg_temp.autres() AS autres;
\i supabase/migrations/20270183000000_apres_ma_classe_poids.sql
DO $t$
DECLARE r p_ref%ROWTYPE;
BEGIN
  SELECT * INTO r FROM p_ref;
  IF pg_temp.autres() IS DISTINCT FROM (SELECT autres FROM p_avant) THEN RAISE EXCEPTION 'R : la migration touche une autre ligne'; END IF;
  IF (SELECT count(*) FROM public.movement_catalog) <> r.total THEN RAISE EXCEPTION 'R : le nombre de lignes change'; END IF;
  IF pg_temp.reglees() IS DISTINCT FROM r.reglees THEN RAISE EXCEPTION 'R : la migration rejouée ne remet pas les 17 lignes à l''identique'; END IF;
  IF pg_temp.plafonds() IS DISTINCT FROM r.plafonds THEN RAISE EXCEPTION 'R : la migration rejouée ne remet pas les plafonds'; END IF;
  IF (SELECT md5(string_agg(k::text, '|' ORDER BY k::text)) FROM public.movement_stats_keys k) IS DISTINCT FROM r.cles THEN
    RAISE EXCEPTION 'R : movement_stats_keys a changé';
  END IF;
END $t$;

ROLLBACK;
\echo '    ok'
