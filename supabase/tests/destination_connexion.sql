-- ═════════════════════════════════════════════════════════════════════════════
-- Connexion unique : get_my_destination (migration 20270170)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Comptes u(n), box b(n) ; l'âge d'une box est fixé à la main (created_at).
--   u1  athlète de b1                      u2  sans box
--   u3  gérant de b3 (owner_id)            u4  co-gérant de b3
--   u5  coach actif de b3                  u6  coach inactif de b3
--   u7  super_admin, gérant de b7          u8  admin, co-gérant de b3
--   u9  gérant de b9, athlète de b1
--   u10 coach de b10 (la plus ancienne), gérant de b11 puis de b12
--   u11 gérant de b20 (archivée, la plus ancienne), de b21, co-gérant de b22
--   u12 gérant de b30, archivée            u13 coach de b40, athlète de b1
--   u90 gérant des box des autres
--   T0  droits : anon refusé, authenticated autorisé ;
--   T1  chaque rôle seul ;
--   T2  plusieurs rôles, plusieurs box, hint suivi ou ignoré ;
--   T3  aucune fuite : pour chaque compte et chaque hint, une seule ligne, et
--       la box rendue est une box de get_my_admin_boxes() du même titre ;
--   R1  retour arrière joué, fonction retirée, get_my_admin_boxes intacte.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Destination après connexion (#483, lot 3)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a483-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.b(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-b483-' || lpad(n::text, 12, '0'))::uuid $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM generate_series(1, 13) n UNION ALL SELECT pg_temp.u(90);
INSERT INTO public.profiles (id, email, username, role)
SELECT pg_temp.u(n), 'dest-' || n || '@test.invalid', 'dest_' || n,
       CASE n WHEN 7 THEN 'super_admin' WHEN 8 THEN 'admin' ELSE 'athlete' END
  FROM (SELECT generate_series(1, 13) n UNION ALL SELECT 90) s;

CREATE FUNCTION pg_temp.box(p_n int, p_owner int, p_archivee boolean DEFAULT false) RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.boxes (id, name, invite_code, owner_id, created_at, archived_at)
  VALUES (pg_temp.b(p_n), 'Box destination ' || p_n, 'DEST' || p_n, pg_temp.u(p_owner),
          timestamptz '2026-01-01 00:00+00' + p_n * interval '1 day',
          CASE WHEN p_archivee THEN now() END) $$;
CREATE FUNCTION pg_temp.membre(p_box int, p_qui int, p_role text, p_statut text DEFAULT 'active') RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.box_members (box_id, member_id, role, status)
  VALUES (pg_temp.b(p_box), pg_temp.u(p_qui), p_role, p_statut) $$;

SELECT pg_temp.box(1, 90), pg_temp.box(3, 3), pg_temp.box(7, 7), pg_temp.box(9, 9),
       pg_temp.box(10, 90), pg_temp.box(11, 10), pg_temp.box(12, 10),
       pg_temp.box(20, 11, true), pg_temp.box(21, 11), pg_temp.box(22, 90),
       pg_temp.box(30, 12, true), pg_temp.box(40, 90);
SELECT pg_temp.membre(1, 1, 'member'), pg_temp.membre(3, 4, 'owner'),
       pg_temp.membre(3, 5, 'coach'), pg_temp.membre(3, 6, 'coach', 'inactive'),
       pg_temp.membre(3, 8, 'owner'), pg_temp.membre(1, 9, 'member'),
       pg_temp.membre(10, 10, 'coach'), pg_temp.membre(22, 11, 'owner'),
       pg_temp.membre(40, 13, 'coach'), pg_temp.membre(1, 13, 'member');

-- Exécute `p_sql` sous l'identité `p_qui` (numéro ou « anon ») ; rend le
-- résultat, ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.faire(p_qui text, p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text;
BEGIN
  IF p_qui = 'anon' THEN
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', 'anon', true);
    PERFORM set_config('role', 'anon', true);
  ELSE
    PERFORM set_config('request.jwt.claim.sub', pg_temp.u(p_qui::int)::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('role', 'authenticated', true);
  END IF;
  BEGIN
    EXECUTE p_sql INTO v;
    v := coalesce(v, 'NULL');
  EXCEPTION WHEN OTHERS THEN
    v := SQLSTATE || ': ' || SQLERRM;
  END;
  PERFORM set_config('role', 'none', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claim.role', '', true);
  RETURN v;
END $$;

-- Toutes les lignes rendues, « destination|box|titre », la box par son numéro.
CREATE FUNCTION pg_temp.dest(p_qui text, p_hint uuid DEFAULT NULL) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format(
    'SELECT string_agg(d.destination || ''|'' || coalesce(ltrim(right(d.box_id::text, 12), ''0''), '''')'
    ' || ''|'' || coalesce(d.box_role, ''''), '' ; '') FROM public.get_my_destination(%L::uuid) d', p_hint)) $$;

CREATE FUNCTION pg_temp.egal(p_cas text, p_obtenu text, p_attendu text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_obtenu IS DISTINCT FROM p_attendu THEN
    RAISE EXCEPTION '% : attendu « % », obtenu « % »', p_cas, p_attendu, p_obtenu;
  END IF;
END $$;

-- ── T0 : droits ──────────────────────────────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.egal('T0 anon', left(pg_temp.dest('anon'), 6), '42501:');
  PERFORM pg_temp.egal('T0 authenticated', pg_temp.dest('2'), 'compte||');
  IF has_function_privilege('anon', 'public.get_my_destination(uuid)', 'EXECUTE')
     OR has_function_privilege('public', 'public.get_my_destination(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'T0 : anon ou PUBLIC peut exécuter get_my_destination';
  END IF;
END $t$;

-- ── T1 : chaque rôle seul ────────────────────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.egal('T1 athlète', pg_temp.dest('1'), 'compte||');
  PERFORM pg_temp.egal('T1 sans box', pg_temp.dest('2'), 'compte||');
  PERFORM pg_temp.egal('T1 gérant', pg_temp.dest('3'), 'manager_owner|3|owner');
  PERFORM pg_temp.egal('T1 co-gérant', pg_temp.dest('4'), 'manager_owner|3|owner');
  PERFORM pg_temp.egal('T1 coach actif', pg_temp.dest('5'), 'manager_coach|3|coach');
  PERFORM pg_temp.egal('T1 coach inactif', pg_temp.dest('6'), 'compte||');
  PERFORM pg_temp.egal('T1 super_admin gérant', pg_temp.dest('7'), 'admin||');
  PERFORM pg_temp.egal('T1 super_admin, hint sa box', pg_temp.dest('7', pg_temp.b(7)), 'admin||');
  PERFORM pg_temp.egal('T1 admin co-gérant', pg_temp.dest('8'), 'admin||');
  PERFORM pg_temp.egal('T1 gérant d''une box archivée', pg_temp.dest('12'), 'compte||');
  PERFORM pg_temp.egal('T1 gérant archivée, hint sa box', pg_temp.dest('12', pg_temp.b(30)), 'compte||');
END $t$;

-- ── T2 : plusieurs rôles, plusieurs box ──────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.egal('T2 gérant A + athlète B', pg_temp.dest('9'), 'manager_owner|9|owner');
  PERFORM pg_temp.egal('T2 gérant A + athlète B, hint B', pg_temp.dest('9', pg_temp.b(1)), 'manager_owner|9|owner');
  -- Gérant de b11 et b12, coach de b10 (la plus ancienne).
  PERFORM pg_temp.egal('T2 gérant + coach, sans hint', pg_temp.dest('10'), 'manager_owner|11|owner');
  PERFORM pg_temp.egal('T2 gérant + coach, hint coach', pg_temp.dest('10', pg_temp.b(10)), 'manager_owner|11|owner');
  PERFORM pg_temp.egal('T2 gérant + coach, hint autre box gérée', pg_temp.dest('10', pg_temp.b(12)), 'manager_owner|12|owner');
  -- Gérant de b20 (archivée, la plus ancienne), b21 ; co-gérant de b22.
  PERFORM pg_temp.egal('T2 deux box, sans hint', pg_temp.dest('11'), 'manager_owner|21|owner');
  PERFORM pg_temp.egal('T2 deux box, hint valide', pg_temp.dest('11', pg_temp.b(22)), 'manager_owner|22|owner');
  PERFORM pg_temp.egal('T2 deux box, hint d''un autre compte', pg_temp.dest('11', pg_temp.b(3)), 'manager_owner|21|owner');
  PERFORM pg_temp.egal('T2 deux box, hint archivé', pg_temp.dest('11', pg_temp.b(20)), 'manager_owner|21|owner');
  PERFORM pg_temp.egal('T2 deux box, hint inconnu', pg_temp.dest('11', pg_temp.b(999)), 'manager_owner|21|owner');
  PERFORM pg_temp.egal('T2 coach A + athlète B', pg_temp.dest('13'), 'manager_coach|40|coach');
  PERFORM pg_temp.egal('T2 coach A + athlète B, hint B', pg_temp.dest('13', pg_temp.b(1)), 'manager_coach|40|coach');
  PERFORM pg_temp.egal('T2 coach, hint box d''un autre', pg_temp.dest('5', pg_temp.b(11)), 'manager_coach|3|coach');
END $t$;

-- ── T3 : aucune fuite, une seule ligne ───────────────────────────────────────
DO $t$
DECLARE
  v_qui int; v_hint uuid; v_res text;
BEGIN
  FOR v_qui IN SELECT generate_series(1, 13) UNION ALL SELECT 90 LOOP
    FOR v_hint IN SELECT NULL::uuid UNION ALL SELECT id FROM public.boxes WHERE id::text LIKE '00000000-0000-4000-b483-%'
                  UNION ALL SELECT pg_temp.b(999) LOOP
      v_res := pg_temp.faire(v_qui::text, format($q$
        SELECT (count(*) = 1 AND bool_and(
                  CASE d.destination
                    WHEN 'manager_owner' THEN d.box_role = 'owner'
                    WHEN 'manager_coach' THEN d.box_role = 'coach'
                    WHEN 'admin'  THEN d.box_id IS NULL AND d.box_role IS NULL
                    WHEN 'compte' THEN d.box_id IS NULL AND d.box_role IS NULL
                  END
                  AND (d.box_id IS NULL OR EXISTS (
                        SELECT 1 FROM public.get_my_admin_boxes() g
                         WHERE g.id = d.box_id AND g.my_role = d.box_role))))::text
          FROM public.get_my_destination(%L::uuid) d $q$, v_hint));
      IF v_res IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'T3 compte % hint % : %', v_qui, v_hint, v_res;
      END IF;
    END LOOP;
  END LOOP;
END $t$;

-- ── R1 : retour arrière ──────────────────────────────────────────────────────
\i supabase/retours/20270170000000_destination_connexion.sql
DO $r$
BEGIN
  IF to_regprocedure('public.get_my_destination(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'R1 : get_my_destination subsiste';
  END IF;
  IF to_regprocedure('public.get_my_admin_boxes()') IS NULL THEN
    RAISE EXCEPTION 'R1 : get_my_admin_boxes a disparu';
  END IF;
  PERFORM pg_temp.egal('R1 appel après retour', left(pg_temp.dest('3'), 6), '42883:');
  PERFORM pg_temp.egal('R1 get_my_admin_boxes intacte',
    pg_temp.faire('10', 'SELECT string_agg(ltrim(right(id::text, 12), ''0'') || '':'' || my_role, '','' ORDER BY created_at) FROM public.get_my_admin_boxes()'),
    '10:coach,11:owner,12:owner');
END $r$;

\echo '    T0 à T3 et R1 : ok'
ROLLBACK;
