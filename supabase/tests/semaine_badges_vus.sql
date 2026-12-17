-- ═════════════════════════════════════════════════════════════════════════════
-- Encart « Semaine N · x/y » lu au serveur, et badges vus (#702, migration
-- 20270178)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR, depuis la
-- racine du dépôt (le retour arrière et la migration sont rejoués par \i).
-- Box X (gérant …90). Les séances sont écrites au registre à des dates
-- choisies, relatives à la semaine en cours (heure de Paris).
--   D   définitions : SECURITY DEFINER, volatilité, search_path, EXECUTE à
--       authenticated seulement ; droits d'athlete_badges = relevé prod moins
--       INSERT / UPDATE de table, plus INSERT / UPDATE sur id, athlete_id,
--       badge_key, achieved_at ; seen_at écrivable par aucun client ;
--   S1  seuil et séances de la semaine en cours (formule 2) ;
--   S2  dimanche 23:30 / lundi 00:30 heure de Paris dans la bonne semaine,
--       quel que soit le fuseau de la session ;
--   S3  serie_en_cours : semaine en cours active, pas encore active, semaine
--       précédente inactive ; meilleure_serie, plus longue série passée ;
--   S4  sans paramètre : chacun ne lit que ses séances ;
--   S5  anon refusé, session sans utilisateur refusée (42501) ;
--   M   mark_badges_seen : badges de l'appelant seulement, non vus seulement,
--       pas de re-marquage ; anon et session vide refusés ;
--   W   écritures directes : un admin de box fait toujours l'upsert de podium
--       de BOTournamentScreen.tsx et l'insert de awardBadge ; ni lui ni
--       l'athlète n'écrivent seen_at (UPDATE, INSERT, upsert : 42501) ;
--   R   retour arrière : colonne et fonctions retirées, droits du relevé ;
--   I   valeur initiale de seen_at, migration rejouée sur des badges datés
--       autour de 16/12/2026 20:27:28 heure de Paris.
-- Mutations : jouées localement (liste et résultat dans la PR) ; chacune fait
-- échouer ce fichier. Tout est joué dans une transaction annulée.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Encart de la semaine et badges vus (#702, 20270178)'

BEGIN;

CREATE FUNCTION pg_temp.u(s text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-4000-a703-0000000000' || s)::uuid $$;
GRANT EXECUTE ON FUNCTION pg_temp.u(text) TO PUBLIC;

-- Semaine en cours − k (heure de Paris), lundi 00:00 + décalage.
CREATE FUNCTION pg_temp.sem(k integer, decalage interval) RETURNS timestamptz LANGUAGE sql STABLE AS $$
  SELECT (date_trunc('week', now() AT TIME ZONE 'Europe/Paris') - make_interval(weeks => k) + decalage) AT TIME ZONE 'Europe/Paris'
$$;

CREATE FUNCTION pg_temp.attendu(p_cas text, p_recu anyelement, p_attendu anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_recu IS DISTINCT FROM p_attendu THEN
    RAISE EXCEPTION '% : reçu %, attendu %', p_cas, p_recu, p_attendu;
  END IF;
END $$;

-- n séances de q dans la semaine en cours − k (lundi, mardi… 10:00).
CREATE FUNCTION pg_temp.seances(q text, k integer, n integer) RETURNS void LANGUAGE sql AS $$
  INSERT INTO internal.seances_registre (athlete_id, famille, cle, comptee_le)
  SELECT pg_temp.u(q), 'muscu', gen_random_uuid(), pg_temp.sem(k, make_interval(days => j - 1, hours => 10))
    FROM generate_series(1, n) j
$$;
CREATE FUNCTION pg_temp.seance_a(q text, quand timestamptz) RETURNS void LANGUAGE sql AS $$
  INSERT INTO internal.seances_registre (athlete_id, famille, cle, comptee_le) VALUES (pg_temp.u(q), 'muscu', gen_random_uuid(), quand)
$$;

-- Exécute comme le vrai client (p_role + auth.uid() ; p_qui NULL : session
-- sans utilisateur), effet GARDÉ.
CREATE FUNCTION pg_temp.faire(p_qui text, p_sql text, p_role text DEFAULT 'authenticated') RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text := 'OK'; r text;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', CASE WHEN p_role = 'anon' OR p_qui IS NULL THEN '' ELSE pg_temp.u(p_qui)::text END, true);
  PERFORM set_config('request.jwt.claim.role', p_role, true);
  PERFORM set_config('role', p_role, true);
  BEGIN
    IF p_sql ILIKE 'select%' THEN
      EXECUTE p_sql INTO r;
      v := 'OK ' || coalesce(r, 'NULL');
    ELSE
      EXECUTE p_sql;
    END IF;
  EXCEPTION WHEN OTHERS THEN v := SQLSTATE || ': ' || SQLERRM;
  END;
  PERFORM set_config('role', 'none', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claim.role', '', true);
  RETURN v;
END $$;

-- La semaine de q, lue comme le client ; et ce qu'on en attend.
CREATE FUNCTION pg_temp.semaine(q text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(q, 'SELECT public.my_session_week()::text')
$$;
CREATE FUNCTION pg_temp.vaut(seuil integer, seances integer, en_cours integer, meilleure integer) RETURNS text LANGUAGE sql AS $$
  SELECT 'OK ' || jsonb_build_object('seuil', seuil, 'seances_semaine', seances, 'serie_en_cours', en_cours, 'meilleure_serie', meilleure)::text
$$;

-- Droits d'athlete_badges : table (anon, authenticated, service_role) et colonnes.
CREATE FUNCTION pg_temp.droits_table() RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(r || ':' || p, '|' ORDER BY r)
    FROM (SELECT a.grantee::regrole::text AS r, string_agg(a.privilege_type, ',' ORDER BY a.privilege_type) AS p
            FROM pg_class c, aclexplode(c.relacl) a
           WHERE c.oid = 'public.athlete_badges'::regclass
             AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)
           GROUP BY 1) x
$$;
CREATE FUNCTION pg_temp.droits_colonnes() RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(att.attname || ':' || a.grantee::regrole::text || ':' || a.privilege_type, ',' ORDER BY att.attname, a.privilege_type), '')
    FROM pg_attribute att, aclexplode(att.attacl) a
   WHERE att.attrelid = 'public.athlete_badges'::regclass AND att.attnum > 0
$$;

-- Athlètes : 01 A (formule 2 dans X), 02…10 sans box (seuil 3), 90 gérant de X.
INSERT INTO auth.users (id)
SELECT pg_temp.u(s) FROM unnest(ARRAY['01','02','03','04','05','06','07','08','09','10','90']) s;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(s), 'b703-' || s || '@test.invalid', 'b703_' || s
  FROM unnest(ARRAY['01','02','03','04','05','06','07','08','09','10','90']) s;
INSERT INTO public.boxes (id, name, invite_code, owner_id)
VALUES ('00000000-0000-4000-b703-00000000000a', 'Box X', 'B703X', pg_temp.u('90'));
INSERT INTO public.membership_plans (id, box_id, name, max_sessions_per_week)
VALUES ('00000000-0000-4000-d703-000000000002', '00000000-0000-4000-b703-00000000000a', 'Deux', 2);
INSERT INTO public.box_members (box_id, member_id, role, status, plan_id) VALUES
  ('00000000-0000-4000-b703-00000000000a', pg_temp.u('90'), 'owner',  'active', NULL),
  ('00000000-0000-4000-b703-00000000000a', pg_temp.u('01'), 'member', 'active', '00000000-0000-4000-d703-000000000002');

-- ── D · définitions et droits ───────────────────────────────────────────────
DO $$
DECLARE v text;
BEGIN
  PERFORM pg_temp.attendu('D définitions',
    (SELECT string_agg(format('%s:%s:%s:%s', p.proname, p.prosecdef, p.provolatile, array_to_string(p.proconfig, ';')), ' ' ORDER BY p.proname)
       FROM pg_proc p WHERE p.oid IN ('public.my_session_week()'::regprocedure, 'public.mark_badges_seen(text[])'::regprocedure)),
    'mark_badges_seen:t:v:search_path="" my_session_week:t:s:search_path=""');
  PERFORM pg_temp.attendu('D sans paramètre', (SELECT pronargs FROM pg_proc WHERE oid = 'public.my_session_week()'::regprocedure), 0::smallint);

  -- EXECUTE : authenticated seulement.
  SELECT string_agg(format('%s → %s', x.r, p.oid::regprocedure), ', ' ORDER BY x.r, p.proname) INTO v
    FROM pg_proc p
   CROSS JOIN (VALUES ('public'), ('anon'), ('authenticated'), ('service_role')) AS x(r)
   WHERE p.oid IN ('public.my_session_week()'::regprocedure, 'public.mark_badges_seen(text[])'::regprocedure)
     AND (CASE WHEN x.r = 'public' THEN EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                                               WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE')
               ELSE has_function_privilege(x.r, p.oid, 'EXECUTE') END);
  PERFORM pg_temp.attendu('D EXECUTE', v,
    'authenticated → mark_badges_seen(text[]), authenticated → my_session_week()');

  -- Colonne seen_at, et droits d'athlete_badges.
  PERFORM pg_temp.attendu('D seen_at',
    (SELECT format('%s:%s:%s', format_type(atttypid, atttypmod), attnotnull, atthasdef)
       FROM pg_attribute WHERE attrelid = 'public.athlete_badges'::regclass AND attname = 'seen_at'),
    'timestamp with time zone:f:f');
  PERFORM pg_temp.attendu('D droits de table', pg_temp.droits_table(),
    'anon:MAINTAIN,SELECT|authenticated:DELETE,MAINTAIN,SELECT|service_role:DELETE,INSERT,MAINTAIN,REFERENCES,SELECT,TRIGGER,TRUNCATE,UPDATE');
  PERFORM pg_temp.attendu('D droits de colonne', pg_temp.droits_colonnes(),
    'achieved_at:authenticated:INSERT,achieved_at:authenticated:UPDATE,athlete_id:authenticated:INSERT,athlete_id:authenticated:UPDATE,'
    || 'badge_key:authenticated:INSERT,badge_key:authenticated:UPDATE,id:authenticated:INSERT,id:authenticated:UPDATE');
  SELECT string_agg(x.r || ':' || o.p, ', ') INTO v
    FROM (VALUES ('anon'), ('authenticated')) x(r) CROSS JOIN (VALUES ('INSERT'), ('UPDATE')) o(p)
   WHERE has_column_privilege(x.r, 'public.athlete_badges', 'seen_at', o.p);
  PERFORM pg_temp.attendu('D seen_at sans écriture client', v, NULL::text);
  RAISE NOTICE 'D OK';
END $$;

-- ── S1 · seuil et séances de la semaine en cours (formule 2) ────────────────
DO $$
BEGIN
  PERFORM pg_temp.attendu('S1 rien', pg_temp.semaine('01'), pg_temp.vaut(2, 0, 0, 0));
  PERFORM pg_temp.seances('01', 1, 3);   -- semaine précédente : active, hors semaine en cours
  PERFORM pg_temp.seances('01', 0, 1);
  PERFORM pg_temp.attendu('S1 une séance', pg_temp.semaine('01'), pg_temp.vaut(2, 1, 1, 1));
  PERFORM pg_temp.seances('01', 0, 1);
  PERFORM pg_temp.attendu('S1 deux séances', pg_temp.semaine('01'), pg_temp.vaut(2, 2, 2, 2));
  RAISE NOTICE 'S1 OK';
END $$;

-- ── S2 · frontières de semaine, heure de Paris ──────────────────────────────
-- Lue dans un fuseau à l'ouest de Paris (UTC, New York), la séance du lundi
-- 00:30 passerait dans la semaine d'avant ; à l'est (Tokyo), celle du dimanche
-- 23:30 passerait dans la semaine en cours. Un cas par sens, sans séance qui
-- compenserait l'erreur.
SET LOCAL timezone = 'America/New_York';
DO $$
BEGIN
  PERFORM pg_temp.seance_a('02', pg_temp.sem(0, '30 minutes'));             -- lundi 00:30
  PERFORM pg_temp.seance_a('02', pg_temp.sem(0, '7 days -30 minutes'));     -- dimanche 23:30
  PERFORM pg_temp.attendu('S2 lundi 00:30', pg_temp.semaine('02'), pg_temp.vaut(3, 2, 0, 0));
END $$;
SET LOCAL timezone = 'Asia/Tokyo';
DO $$
BEGIN
  PERFORM pg_temp.seance_a('10', pg_temp.sem(0, '-30 minutes'));            -- dimanche 23:30, semaine d'avant
  PERFORM pg_temp.seance_a('10', pg_temp.sem(0, '30 minutes'));             -- lundi 00:30
  PERFORM pg_temp.attendu('S2 dimanche 23:30', pg_temp.semaine('10'), pg_temp.vaut(3, 1, 0, 0));
  RAISE NOTICE 'S2 OK';
END $$;
SET LOCAL timezone = 'UTC';

-- ── S3 · série en cours, meilleure série (seuil 3) ──────────────────────────
DO $$
BEGIN
  -- Semaine en cours active + 2 précédentes.
  PERFORM pg_temp.seances('03', k, 3) FROM generate_series(0, 2) k;
  PERFORM pg_temp.attendu('S3 en cours active', pg_temp.semaine('03'), pg_temp.vaut(3, 3, 3, 3));
  -- Semaine en cours pas encore active (2/3), 2 précédentes actives.
  PERFORM pg_temp.seances('04', 0, 2);
  PERFORM pg_temp.seances('04', k, 3) FROM generate_series(1, 2) k;
  PERFORM pg_temp.attendu('S3 en cours pas encore active', pg_temp.semaine('04'), pg_temp.vaut(3, 2, 2, 2));
  -- Semaine précédente inactive (2/3), semaine en cours vide, 3 semaines actives avant.
  PERFORM pg_temp.seances('05', 1, 2);
  PERFORM pg_temp.seances('05', k, 3) FROM generate_series(2, 4) k;
  PERFORM pg_temp.attendu('S3 précédente inactive', pg_temp.semaine('05'), pg_temp.vaut(3, 0, 0, 3));
  -- Semaine précédente vide, semaine en cours active, 4 semaines actives avant.
  PERFORM pg_temp.seances('06', 0, 3);
  PERFORM pg_temp.seances('06', k, 3) FROM generate_series(2, 5) k;
  PERFORM pg_temp.attendu('S3 reprise', pg_temp.semaine('06'), pg_temp.vaut(3, 3, 1, 4));
  -- Série en cours de 2 (en cours active), une plus longue (5) avant un trou.
  PERFORM pg_temp.seances('07', k, 3) FROM generate_series(0, 1) k;
  PERFORM pg_temp.seances('07', k, 3) FROM generate_series(3, 7) k;
  PERFORM pg_temp.attendu('S3 série passée plus longue', pg_temp.semaine('07'), pg_temp.vaut(3, 3, 2, 5));
  -- Même chose, semaine en cours pas encore active : 1.
  PERFORM pg_temp.seances('08', 0, 1);
  PERFORM pg_temp.seances('08', 1, 3);
  PERFORM pg_temp.seances('08', k, 3) FROM generate_series(3, 7) k;
  PERFORM pg_temp.attendu('S3 série passée plus longue, en cours pas active', pg_temp.semaine('08'), pg_temp.vaut(3, 1, 1, 5));
  RAISE NOTICE 'S3 OK';
END $$;

-- ── S4 · chacun ses séances ; S5 · refus ────────────────────────────────────
DO $$
BEGIN
  PERFORM pg_temp.attendu('S4 sans séance, les autres en ont', pg_temp.semaine('09'), pg_temp.vaut(3, 0, 0, 0));
  PERFORM pg_temp.attendu('S4 lecture de 03', pg_temp.semaine('03'), pg_temp.vaut(3, 3, 3, 3));
  PERFORM pg_temp.attendu('S5 anon', pg_temp.faire('09', 'SELECT public.my_session_week()::text', 'anon'),
    '42501: permission denied for function my_session_week');
  PERFORM pg_temp.attendu('S5 session vide', pg_temp.faire(NULL, 'SELECT public.my_session_week()::text'), '42501: SEMAINE_SANS_SESSION');
  RAISE NOTICE 'S4 S5 OK';
END $$;

-- ── M · mark_badges_seen ────────────────────────────────────────────────────
DO $$
BEGIN
  INSERT INTO public.athlete_badges (athlete_id, badge_key, seen_at) VALUES
    (pg_temp.u('01'), 'streak_1w', NULL),
    (pg_temp.u('01'), 'streak_3w', NULL),
    (pg_temp.u('01'), 'first_score', '2026-01-01 12:00+00'),
    (pg_temp.u('03'), 'streak_1w', NULL);
  PERFORM pg_temp.attendu('M marque', pg_temp.faire('01',
    'SELECT public.mark_badges_seen(ARRAY[''streak_1w'', ''first_score'', ''inconnu''])::text'), 'OK {streak_1w}');
  PERFORM pg_temp.attendu('M état',
    (SELECT string_agg(right(athlete_id::text, 2) || ':' || badge_key || ':' || coalesce(seen_at::text, '-'), ' ' ORDER BY athlete_id, badge_key)
       FROM public.athlete_badges WHERE athlete_id IN (pg_temp.u('01'), pg_temp.u('03'))),
    '01:first_score:2026-01-01 12:00:00+00 01:streak_1w:' || now()::text || ' 01:streak_3w:- 03:streak_1w:-');
  PERFORM pg_temp.attendu('M pas de re-marquage', pg_temp.faire('01',
    'SELECT public.mark_badges_seen(ARRAY[''streak_1w'', ''first_score''])::text'), 'OK {}');
  PERFORM pg_temp.attendu('M clés nulles', pg_temp.faire('01', 'SELECT public.mark_badges_seen(NULL)::text'), 'OK {}');
  PERFORM pg_temp.attendu('M anon', pg_temp.faire('03',
    'SELECT public.mark_badges_seen(ARRAY[''streak_1w''])::text', 'anon'), '42501: permission denied for function mark_badges_seen');
  PERFORM pg_temp.attendu('M session vide', pg_temp.faire(NULL,
    'SELECT public.mark_badges_seen(ARRAY[''streak_1w''])::text'), '42501: BADGES_VUS_SANS_SESSION');
  PERFORM pg_temp.attendu('M badge de 03 intact',
    (SELECT seen_at FROM public.athlete_badges WHERE athlete_id = pg_temp.u('03') AND badge_key = 'streak_1w'), NULL::timestamptz);
  PERFORM pg_temp.attendu('M 03 marque le sien', pg_temp.faire('03',
    'SELECT public.mark_badges_seen(ARRAY[''streak_1w'', ''streak_3w''])::text'), 'OK {streak_1w}');
  PERFORM pg_temp.attendu('M streak_3w de 01 intact',
    (SELECT seen_at FROM public.athlete_badges WHERE athlete_id = pg_temp.u('01') AND badge_key = 'streak_3w'), NULL::timestamptz);
  RAISE NOTICE 'M OK';
END $$;

-- ── W · écritures directes sur athlete_badges ───────────────────────────────
DO $$
DECLARE v_upsert text := format(
  'INSERT INTO public.athlete_badges (athlete_id, badge_key) VALUES (%L, ''podium'') '
  || 'ON CONFLICT (athlete_id, badge_key) DO UPDATE SET athlete_id = EXCLUDED.athlete_id, badge_key = EXCLUDED.badge_key',
  pg_temp.u('01'));
BEGIN
  -- Admin de box (gérant de X, 01 y est membre actif) : upsert de podium
  -- (BOTournamentScreen.tsx), deux fois pour passer par ON CONFLICT.
  PERFORM pg_temp.attendu('W admin upsert podium', pg_temp.faire('90', v_upsert), 'OK');
  PERFORM pg_temp.attendu('W admin upsert podium, conflit', pg_temp.faire('90', v_upsert), 'OK');
  -- Insert de awardBadge (chemin owner).
  PERFORM pg_temp.attendu('W admin insert', pg_temp.faire('90', format(
    'INSERT INTO public.athlete_badges (athlete_id, badge_key) VALUES (%L, ''first_win'')', pg_temp.u('01'))), 'OK');
  PERFORM pg_temp.attendu('W badges posés',
    (SELECT string_agg(badge_key || ':' || coalesce(seen_at::text, '-'), ',' ORDER BY badge_key)
       FROM public.athlete_badges WHERE athlete_id = pg_temp.u('01') AND badge_key IN ('podium', 'first_win')),
    'first_win:-,podium:-');

  -- seen_at : ni l'admin ni l'athlète.
  PERFORM pg_temp.attendu('W admin UPDATE seen_at', left(pg_temp.faire('90', format(
    'UPDATE public.athlete_badges SET seen_at = now() WHERE athlete_id = %L', pg_temp.u('01'))), 6), '42501:');
  PERFORM pg_temp.attendu('W admin INSERT seen_at', left(pg_temp.faire('90', format(
    'INSERT INTO public.athlete_badges (athlete_id, badge_key, seen_at) VALUES (%L, ''champion_5'', now())', pg_temp.u('01'))), 6), '42501:');
  PERFORM pg_temp.attendu('W admin upsert seen_at', left(pg_temp.faire('90', format(
    'INSERT INTO public.athlete_badges (athlete_id, badge_key) VALUES (%L, ''podium'') '
    || 'ON CONFLICT (athlete_id, badge_key) DO UPDATE SET seen_at = now()', pg_temp.u('01'))), 6), '42501:');
  PERFORM pg_temp.attendu('W athlète UPDATE seen_at', left(pg_temp.faire('01', format(
    'UPDATE public.athlete_badges SET seen_at = now() WHERE athlete_id = %L', pg_temp.u('01'))), 6), '42501:');
  PERFORM pg_temp.attendu('W athlète INSERT seen_at', left(pg_temp.faire('01', format(
    'INSERT INTO public.athlete_badges (athlete_id, badge_key, seen_at) VALUES (%L, ''veteran_10'', now())', pg_temp.u('01'))), 6), '42501:');
  PERFORM pg_temp.attendu('W rien d''écrit',
    (SELECT string_agg(badge_key || ':' || coalesce(seen_at::text, '-'), ',' ORDER BY badge_key)
       FROM public.athlete_badges WHERE athlete_id = pg_temp.u('01') AND badge_key IN ('podium', 'first_win', 'streak_3w', 'champion_5', 'veteran_10')),
    'first_win:-,podium:-,streak_3w:-');
  RAISE NOTICE 'W OK';
END $$;

-- ── R · retour arrière ──────────────────────────────────────────────────────
\i supabase/retours/20270178000000_semaine_badges_vus.sql
DO $$
BEGIN
  PERFORM pg_temp.attendu('R seen_at retirée',
    EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'public.athlete_badges'::regclass AND attname = 'seen_at' AND NOT attisdropped), false);
  PERFORM pg_temp.attendu('R fonctions retirées',
    to_regprocedure('public.my_session_week()') IS NULL AND to_regprocedure('public.mark_badges_seen(text[])') IS NULL, true);
  PERFORM pg_temp.attendu('R droits de table', pg_temp.droits_table(),
    'anon:MAINTAIN,SELECT|authenticated:DELETE,INSERT,MAINTAIN,SELECT,UPDATE|service_role:DELETE,INSERT,MAINTAIN,REFERENCES,SELECT,TRIGGER,TRUNCATE,UPDATE');
  PERFORM pg_temp.attendu('R droits de colonne', pg_temp.droits_colonnes(), '');
  PERFORM pg_temp.attendu('R badges conservés',
    (SELECT count(*) FROM public.athlete_badges WHERE athlete_id = pg_temp.u('01')), 5::bigint);
  RAISE NOTICE 'R OK';
END $$;

-- ── I · valeur initiale de seen_at (migration rejouée) ──────────────────────
INSERT INTO public.athlete_badges (athlete_id, badge_key, achieved_at) VALUES
  (pg_temp.u('09'), 'level_scaled', timestamp '2026-03-01 08:00' AT TIME ZONE 'Europe/Paris'),
  (pg_temp.u('09'), 'level_inter',  timestamp '2026-12-16 20:27:27' AT TIME ZONE 'Europe/Paris'),
  (pg_temp.u('09'), 'level_rx',     timestamp '2026-12-16 20:27:28' AT TIME ZONE 'Europe/Paris'),
  (pg_temp.u('09'), 'streak_1w',    timestamp '2026-12-16 20:29:46' AT TIME ZONE 'Europe/Paris'),  -- rattrapage
  (pg_temp.u('09'), 'social_5',     NULL);
\i supabase/migrations/20270178000000_semaine_badges_vus.sql
DO $$
BEGIN
  PERFORM pg_temp.attendu('I valeur initiale',
    (SELECT string_agg(badge_key || ':' || coalesce((seen_at = achieved_at)::text, '-'), ',' ORDER BY badge_key)
       FROM public.athlete_badges WHERE athlete_id = pg_temp.u('09')),
    'level_inter:true,level_rx:-,level_scaled:true,social_5:-,streak_1w:-');
  PERFORM pg_temp.attendu('I rejouée, semaine', pg_temp.semaine('03'), pg_temp.vaut(3, 3, 3, 3));
  RAISE NOTICE 'I OK';
END $$;

ROLLBACK;
