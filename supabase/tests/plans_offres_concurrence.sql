-- ═════════════════════════════════════════════════════════════════════════════
-- Offres Coach / Coach+ / Box : deux adhésions simultanées à la dernière place
-- (migration 20270168, verrou pg_advisory_xact_lock de garder_plan_membre)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Deux sessions réelles (dblink) : la box en plan coach compte 29 athlètes ;
-- A insère le 30e sans valider, B insère un autre 30e (il attend), A valide,
-- B est refusé : une seule adhésion passe.
--   C1  avec le verrou : 30 athlètes à la fin, B refusé (PLAN_LIMITE) ;
--   C2  mutation : le verrou retiré de la fonction, les deux passent (31) ;
--       la fonction est remise à l'identique (md5 vérifié).
-- Les sessions doivent voir des données VALIDÉES : la box de test est créée
-- puis supprimée hors transaction, et dblink est retiré à la fin.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Offres : deux adhésions simultanées (#482)'

CREATE EXTENSION IF NOT EXISTS dblink WITH SCHEMA extensions;

-- Nettoyage d'un passage précédent interrompu, puis données validées.
CREATE TEMP TABLE po_ids AS
SELECT ('00000000-0000-4000-a483-' || lpad(n::text, 12, '0'))::uuid AS id, n FROM generate_series(0, 40) n;
DELETE FROM public.box_members WHERE box_id = '00000000-0000-4000-b483-000000000001';
DELETE FROM public.box_subscriptions WHERE box_id = '00000000-0000-4000-b483-000000000001';
DELETE FROM public.boxes WHERE id = '00000000-0000-4000-b483-000000000001';
DELETE FROM public.profiles WHERE id IN (SELECT id FROM po_ids);
DELETE FROM auth.users WHERE id IN (SELECT id FROM po_ids);

INSERT INTO auth.users (id) SELECT id FROM po_ids;
INSERT INTO public.profiles (id, email, username) SELECT id, 'pc-' || n || '@test.invalid', 'pc_' || n FROM po_ids;
INSERT INTO public.boxes (id, name, invite_code, owner_id)
VALUES ('00000000-0000-4000-b483-000000000001', 'Box concurrence', 'PC483', (SELECT id FROM po_ids WHERE n = 0));
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT '00000000-0000-4000-b483-000000000001', id, 'member', 'active' FROM po_ids WHERE n BETWEEN 1 AND 29;
INSERT INTO public.box_subscriptions (box_id, plan_tier, status, plan)
VALUES ('00000000-0000-4000-b483-000000000001', 'complete', 'active', 'coach');

-- Une manche : A (membre p_a) ouvre, insère, garde la main ; B (membre p_b)
-- insère en asynchrone ; A valide ; rend le résultat de B et le compte final.
CREATE FUNCTION pg_temp.manche(p_a int, p_b int) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  v_conn text := format('host=127.0.0.1 port=%s dbname=%s user=%s password=postgres',
                        current_setting('port'), current_database(), current_user);
  v_ins  text := 'INSERT INTO public.box_members (box_id, member_id, role, status) VALUES '
                 || '(''00000000-0000-4000-b483-000000000001'', %L, ''member'', ''active'')';
  v_b    text;
  v_n    int;
  v_occupe int;
BEGIN
  PERFORM extensions.dblink_connect('po_a', v_conn);
  PERFORM extensions.dblink_connect('po_b', v_conn);
  PERFORM extensions.dblink_exec('po_a', 'BEGIN');
  PERFORM extensions.dblink_exec('po_a', format(v_ins, (SELECT id FROM po_ids WHERE n = p_a)));
  PERFORM extensions.dblink_send_query('po_b', format(v_ins, (SELECT id FROM po_ids WHERE n = p_b)));
  -- Laisse B atteindre le verrou (ou le dépasser, sans verrou).
  PERFORM pg_sleep(1);
  v_occupe := extensions.dblink_is_busy('po_b');
  PERFORM extensions.dblink_exec('po_a', 'COMMIT');
  BEGIN
    SELECT r INTO v_b FROM extensions.dblink_get_result('po_b') AS t(r text);
    v_b := 'OK';
  EXCEPTION WHEN OTHERS THEN v_b := SQLERRM;
  END;
  PERFORM extensions.dblink_disconnect('po_a');
  PERFORM extensions.dblink_disconnect('po_b');
  SELECT count(*) INTO v_n FROM public.box_members
   WHERE box_id = '00000000-0000-4000-b483-000000000001' AND role = 'member' AND status = 'active';
  RETURN format('B attendait=%s ; B=%s ; athletes=%s', v_occupe, v_b, v_n);
END $$;

-- ── C1 : avec le verrou ──────────────────────────────────────────────────────
DO $t$
DECLARE v text := pg_temp.manche(30, 31);
BEGIN
  IF v NOT LIKE 'B attendait=1 ; B=%PLAN_LIMITE%; athletes=30' THEN
    RAISE EXCEPTION 'C1 : une seule adhésion devait passer : %', v;
  END IF;
END $t$;

-- ── C2 : mutation, le verrou retiré ──────────────────────────────────────────
DELETE FROM public.box_members WHERE box_id = '00000000-0000-4000-b483-000000000001' AND member_id IN (SELECT id FROM po_ids WHERE n >= 30);
CREATE TEMP TABLE po_def AS SELECT pg_get_functiondef('internal.garder_plan_membre()'::regprocedure) AS def;
DO $m$
DECLARE v_def text := (SELECT def FROM po_def);
BEGIN
  IF position('PERFORM pg_advisory_xact_lock' IN v_def) = 0 THEN
    RAISE EXCEPTION 'C2 : verrou introuvable dans garder_plan_membre';
  END IF;
  EXECUTE replace(v_def, 'PERFORM pg_advisory_xact_lock', 'PERFORM 0, ');
END $m$;
DO $t$
DECLARE v text := pg_temp.manche(30, 31);
BEGIN
  IF v NOT LIKE '%B=OK ; athletes=31' THEN
    RAISE EXCEPTION 'C2 : sans le verrou les deux adhésions devaient passer : %', v;
  END IF;
END $t$;
DO $m$
BEGIN
  EXECUTE (SELECT def FROM po_def);
  IF md5(pg_get_functiondef('internal.garder_plan_membre()'::regprocedure)) <> (SELECT md5(def) FROM po_def) THEN
    RAISE EXCEPTION 'C2 : garder_plan_membre n''a pas été remise à l''identique';
  END IF;
END $m$;

-- Nettoyage : rien ne subsiste.
DELETE FROM public.box_members WHERE box_id = '00000000-0000-4000-b483-000000000001';
DELETE FROM public.box_subscriptions WHERE box_id = '00000000-0000-4000-b483-000000000001';
DELETE FROM public.boxes WHERE id = '00000000-0000-4000-b483-000000000001';
DELETE FROM public.profiles WHERE id IN (SELECT id FROM po_ids);
DELETE FROM auth.users WHERE id IN (SELECT id FROM po_ids);
DROP EXTENSION dblink;

\echo '    C1 et C2 : ok'
