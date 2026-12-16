-- ═════════════════════════════════════════════════════════════════════════════
-- Dernière lecture des messages gardée en base (migration 20270176,
-- athlex-app #703, PR 1)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Box B1 : gérant O, adhérents M et N. X n'est membre d'aucune box.
-- Box B2 : gérant principal G (boxes.owner_id), sans aucune ligne box_members.
--   D0  droits figés : anon rien, authenticated SELECT seul sur la table ;
--       fonction SECURITY DEFINER, search_path fixé, EXECUTE à authenticated
--       seul ;
--   C1  M lit sa ligne ;
--   C2  M ne lit pas la ligne de N (0 ligne) ;
--   C3  INSERT et UPDATE directs refusés à M ;
--   C4  la RPC est refusée à un non-membre ;
--   C5  la RPC est refusée sans session, et à anon ;
--   C6  la valeur ne recule jamais ; une première lecture prend l'heure du
--       serveur ;
--   C7  le gérant principal sans ligne box_members marque sa box, pas une
--       autre ;
--   M   mutations : chaque contrôle échoue quand on retire ce qu'il prouve ;
--   R   retour arrière : table et fonction retirées, rien d'autre.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Dernière lecture des messages en base (athlex-app #703)'

BEGIN;

CREATE FUNCTION pg_temp.u(c text, n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-' || c || '-' || lpad(n::text, 12, '0'))::uuid $$;

-- O 1, M 2, N 3, X 4, G 5.
INSERT INTO auth.users (id) SELECT pg_temp.u('a176', n) FROM generate_series(1, 5) n;
INSERT INTO public.profiles (id, email, username, role)
SELECT pg_temp.u('a176', n), 'ml-' || n || '@test.invalid', 'ml_' || n,
       CASE WHEN n IN (1, 5) THEN 'box_owner' ELSE 'member' END
  FROM generate_series(1, 5) n;
INSERT INTO public.boxes (id, name, invite_code, owner_id) VALUES
  (pg_temp.u('b176', 1), 'Box ML1', 'ML176A', pg_temp.u('a176', 1)),
  (pg_temp.u('b176', 2), 'Box ML2', 'ML176B', pg_temp.u('a176', 5));
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES
  (pg_temp.u('b176', 1), pg_temp.u('a176', 1), 'owner',  'active'),
  (pg_temp.u('b176', 1), pg_temp.u('a176', 2), 'member', 'active'),
  (pg_temp.u('b176', 1), pg_temp.u('a176', 3), 'member', 'active');

-- Exécute une requête sous un rôle et une session (NULL : sans session) ;
-- rend 'OK', la valeur lue, ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.faire(p_sql text, p_qui text DEFAULT 'authenticated', p_sub int DEFAULT 2) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', coalesce(pg_temp.u('a176', p_sub)::text, ''), true);
  PERFORM set_config('role', p_qui, true);
  BEGIN EXECUTE p_sql INTO v; v := coalesce(v, 'OK');
  EXCEPTION WHEN OTHERS THEN v := SQLSTATE || ': ' || SQLERRM;
  END;
  PERFORM set_config('role', 'none', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RETURN v;
END $$;

-- Rend NULL si le contrôle tient, sinon ce qui cloche.
CREATE FUNCTION pg_temp.ecart(p_obtenu text, p_attendu text) RETURNS text LANGUAGE sql AS
  $$ SELECT CASE WHEN p_obtenu LIKE p_attendu THEN NULL ELSE 'attendu « ' || p_attendu || ' », obtenu « ' || coalesce(p_obtenu, '∅') || ' »' END $$;

CREATE FUNCTION pg_temp.def(p_fn text) RETURNS text LANGUAGE sql AS
  $$ SELECT pg_get_functiondef(p_fn::regprocedure) $$;
-- Redéfinit une fonction en remplaçant un passage, qui doit exister.
CREATE FUNCTION pg_temp.muter(p_fn text, p_de text, p_vers text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v text := pg_temp.def(p_fn);
BEGIN
  IF strpos(v, p_de) = 0 THEN RAISE EXCEPTION 'mutation : passage introuvable dans % : %', p_fn, p_de; END IF;
  EXECUTE replace(v, p_de, p_vers);
END $$;

-- Lignes de départ, posées par la RPC : M et N ont lu B1.
SELECT pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')', 'authenticated', 2);
SELECT pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')', 'authenticated', 3);

-- ── Les contrôles, chacun rendant NULL s'il tient ──────────────────────────────
CREATE FUNCTION pg_temp.c1() RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.ecart(pg_temp.faire('SELECT count(*) FROM public.message_read_markers WHERE user_id = '''
                                     || pg_temp.u('a176', 2) || ''''), '1') $$;
CREATE FUNCTION pg_temp.c2() RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.ecart(pg_temp.faire('SELECT count(*) FROM public.message_read_markers WHERE user_id = '''
                                     || pg_temp.u('a176', 3) || ''''), '0') $$;
CREATE FUNCTION pg_temp.c3() RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(
    pg_temp.ecart(pg_temp.faire('INSERT INTO public.message_read_markers VALUES (''' || pg_temp.u('a176', 2)
                                || ''', ''' || pg_temp.u('b176', 1) || ''', now() + interval ''1 day'') '
                                || 'ON CONFLICT (user_id, box_id) DO NOTHING RETURNING ''inséré'''), '42501:%'),
    pg_temp.ecart(pg_temp.faire('UPDATE public.message_read_markers SET last_seen_at = now() + interval ''1 day'' '
                                || 'WHERE user_id = ''' || pg_temp.u('a176', 2) || ''' RETURNING ''modifié'''), '42501:%')) $$;
CREATE FUNCTION pg_temp.c4() RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.ecart(pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')', 'authenticated', 4),
                       '42501: MESSAGES_LUS_NON_MEMBRE') $$;
CREATE FUNCTION pg_temp.c5() RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(
    pg_temp.ecart(pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')', 'authenticated', NULL),
                  '42501: MESSAGES_LUS_SANS_SESSION'),
    pg_temp.ecart(pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')', 'anon', NULL),
                  '42501: permission denied for function mark_messages_seen')) $$;
-- La ligne de M est mise dans le futur ; la RPC doit la rendre telle quelle.
CREATE FUNCTION pg_temp.c6() RETURNS text LANGUAGE plpgsql AS $$
DECLARE v_futur timestamptz := now() + interval '1 day'; v text;
BEGIN
  UPDATE public.message_read_markers SET last_seen_at = v_futur
   WHERE user_id = pg_temp.u('a176', 2) AND box_id = pg_temp.u('b176', 1);
  v := pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')::text');
  RETURN coalesce(
    pg_temp.ecart(v, v_futur::text),
    pg_temp.ecart((SELECT last_seen_at::text FROM public.message_read_markers
                    WHERE user_id = pg_temp.u('a176', 2) AND box_id = pg_temp.u('b176', 1)), v_futur::text),
    -- première lecture de O : l'heure du serveur (now() de la transaction)
    pg_temp.ecart(pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')::text', 'authenticated', 1),
                  now()::text));
END $$;

CREATE FUNCTION pg_temp.c7() RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(
    CASE WHEN EXISTS (SELECT 1 FROM public.box_members WHERE member_id = pg_temp.u('a176', 5))
         THEN 'G a une ligne box_members : le cas n''est plus celui du gérant sans ligne' END,
    pg_temp.ecart(pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 2) || ''')::text', 'authenticated', 5),
                  now()::text),
    pg_temp.ecart(pg_temp.faire('SELECT count(*) FROM public.message_read_markers', 'authenticated', 5), '1'),
    pg_temp.ecart(pg_temp.faire('SELECT public.mark_messages_seen(''' || pg_temp.u('b176', 1) || ''')', 'authenticated', 5),
                  '42501: MESSAGES_LUS_NON_MEMBRE')) $$;

CREATE FUNCTION pg_temp.tenir(p_cas text, p_ecart text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ecart IS NOT NULL THEN RAISE EXCEPTION '% : %', p_cas, p_ecart; END IF;
END $$;
CREATE FUNCTION pg_temp.tomber(p_cas text, p_ecart text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ecart IS NULL THEN RAISE EXCEPTION 'mutation non détectée : %', p_cas; END IF;
END $$;

-- ── D0 : droits figés ───────────────────────────────────────────────────────
DO $t$
DECLARE v text;
BEGIN
  IF (SELECT string_agg(r || ':' || p, ',' ORDER BY r, p)
        FROM unnest(array['anon', 'authenticated']) r,
             unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
       WHERE has_table_privilege(r, 'public.message_read_markers', p)) IS DISTINCT FROM 'authenticated:SELECT'
     OR has_any_column_privilege('anon', 'public.message_read_markers', 'SELECT')
     OR has_any_column_privilege('authenticated', 'public.message_read_markers', 'INSERT')
     OR has_any_column_privilege('authenticated', 'public.message_read_markers', 'UPDATE') THEN
    RAISE EXCEPTION 'D0 : droits de table inattendus';
  END IF;
  SELECT string_agg(policyname || '/' || cmd || '/' || array_to_string(roles, ',') || '/' || qual, ';') INTO v
    FROM pg_policies WHERE schemaname = 'public' AND tablename = 'message_read_markers';
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.message_read_markers'::regclass)
     -- `auth.` est omis à l'affichage quand le schéma auth est dans le search_path (image Supabase).
     OR v IS NULL OR v !~ '^message_read_markers_select_own/SELECT/authenticated/\(user_id = (auth\.)?uid\(\)\)$' THEN
    RAISE EXCEPTION 'D0 : RLS ou règle inattendue : %', v;
  END IF;
  IF NOT (SELECT prosecdef AND proconfig = array['search_path=public, pg_temp']
            FROM pg_proc WHERE oid = 'public.mark_messages_seen(uuid)'::regprocedure)
     OR has_function_privilege('anon', 'public.mark_messages_seen(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.mark_messages_seen(uuid)', 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_proc p, aclexplode(p.proacl) a
                 WHERE p.oid = 'public.mark_messages_seen(uuid)'::regprocedure
                   AND a.grantee = 0 AND a.privilege_type = 'EXECUTE') THEN
    RAISE EXCEPTION 'D0 : fonction ou droits d''exécution inattendus';
  END IF;
END $t$;

-- ── C1..C6 ──────────────────────────────────────────────────────────────────
SAVEPOINT avant_controles;
SELECT pg_temp.tenir('C1 lecture de sa ligne', pg_temp.c1());
SELECT pg_temp.tenir('C2 ligne d''un autre invisible', pg_temp.c2());
SELECT pg_temp.tenir('C3 écriture directe refusée', pg_temp.c3());
SELECT pg_temp.tenir('C4 RPC refusée au non-membre', pg_temp.c4());
SELECT pg_temp.tenir('C5 RPC refusée sans session et à anon', pg_temp.c5());
SELECT pg_temp.tenir('C6 valeur jamais reculée, heure du serveur', pg_temp.c6());
SELECT pg_temp.tenir('C7 gérant principal sans ligne box_members', pg_temp.c7());
ROLLBACK TO SAVEPOINT avant_controles;

-- ── M : mutations ───────────────────────────────────────────────────────────
SAVEPOINT m;
DROP POLICY message_read_markers_select_own ON public.message_read_markers;
SELECT pg_temp.tomber('C1 sans la règle de lecture', pg_temp.c1());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
ALTER POLICY message_read_markers_select_own ON public.message_read_markers USING (true);
SELECT pg_temp.tomber('C2 règle de lecture ouverte à tous', pg_temp.c2());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
GRANT INSERT, UPDATE ON public.message_read_markers TO authenticated;
CREATE POLICY mut_ecriture ON public.message_read_markers FOR ALL TO authenticated USING (true) WITH CHECK (true);
SELECT pg_temp.tomber('C3 écriture directe ouverte', pg_temp.c3());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
SELECT pg_temp.muter('public.mark_messages_seen(uuid)', 'AND member_id = v_user)', 'AND member_id = v_user OR true)');
SELECT pg_temp.tomber('C4 sans la garde d''appartenance', pg_temp.c4());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
SELECT pg_temp.muter('public.mark_messages_seen(uuid)', 'AND owner_id = v_user)', 'AND false)');
SELECT pg_temp.tomber('C7 branche owner_id retirée', pg_temp.c7());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
SELECT pg_temp.muter('public.mark_messages_seen(uuid)', 'AND owner_id = v_user)', 'AND owner_id IS NOT NULL)');
SELECT pg_temp.tomber('C7 branche owner_id sans l''appelant', pg_temp.c7());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
SELECT pg_temp.muter('public.mark_messages_seen(uuid)', 'IF v_user IS NULL THEN', 'IF false THEN');
SELECT pg_temp.tomber('C5 sans la garde de session', pg_temp.c5());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
GRANT EXECUTE ON FUNCTION public.mark_messages_seen(uuid) TO anon;
SELECT pg_temp.tomber('C5 EXECUTE rendu à anon', pg_temp.c5());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
SELECT pg_temp.muter('public.mark_messages_seen(uuid)', 'GREATEST(m.last_seen_at, EXCLUDED.last_seen_at)', 'EXCLUDED.last_seen_at');
SELECT pg_temp.tomber('C6 sans GREATEST', pg_temp.c6());
ROLLBACK TO SAVEPOINT m;

SAVEPOINT m;
SELECT pg_temp.muter('public.mark_messages_seen(uuid)', 'VALUES (v_user, p_box_id, now())', 'VALUES (v_user, p_box_id, now() - interval ''1 hour'')');
SELECT pg_temp.tomber('C6 heure qui n''est pas celle du serveur', pg_temp.c6());
ROLLBACK TO SAVEPOINT m;

-- ── R : retour arrière ──────────────────────────────────────────────────────
SAVEPOINT avant_retour;
CREATE TEMP TABLE avant AS
  SELECT (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public') AS rel,
         (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public') AS fn,
         (SELECT count(*) FROM pg_policies WHERE schemaname = 'public') AS pol;
\i supabase/retours/20270176000000_message_read_markers.sql
DO $t$
BEGIN
  IF to_regclass('public.message_read_markers') IS NOT NULL
     OR to_regprocedure('public.mark_messages_seen(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'R : table ou fonction encore présente';
  END IF;
  -- table, sa clé primaire, son index ; une fonction ; une règle.
  IF (SELECT ROW(a.rel, a.fn, a.pol) FROM avant a) IS DISTINCT FROM ROW(
              (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public') + 3,
              (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public') + 1,
              (SELECT count(*) FROM pg_policies WHERE schemaname = 'public') + 1) THEN
    RAISE EXCEPTION 'R : le retour arrière a retiré autre chose que la table et la fonction';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT avant_retour;

ROLLBACK;
\echo '    ok'
