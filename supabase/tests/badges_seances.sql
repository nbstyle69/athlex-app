-- ═════════════════════════════════════════════════════════════════════════════
-- Badges de régularité et premier score attribués par le serveur (#702,
-- migration 20270177)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR, depuis la
-- racine du dépôt (le retour arrière et la migration sont rejoués par \i).
-- Box X (gérant …90), box Y (gérant …91), box Z (gérant …22, sans ligne de
-- membre). Les séances écrites par les déclencheurs sont datées de now() ; les
-- cas de calendrier écrivent le registre directement, à des dates choisies.
--   D0  définitions figées : badge_condition_met (md5), fonctions du lot
--       fermées à PUBLIC / anon / authenticated / service_role, déclencheur
--       SECURITY DEFINER, quatre déclencheurs (événements et colonnes) ;
--       registre fermé : aucun droit, RLS sans règle, SELECT / INSERT /
--       UPDATE / DELETE refusés à anon et authenticated ;
--   W1  semaine à 2 séances : pas de streak_1w ; 3e séance : streak_1w posé
--       à l'insertion ;
--   W2  3 semaines consécutives : streak_3w ; une semaine vide au milieu : la
--       série repart ;
--   W3  dimanche 23:30 / lundi 00:30 heure de Paris rangés dans la bonne
--       semaine, quel que soit le fuseau de la session ;
--   H   « réalisé » (et score) antidatés de 10 semaines : rangés dans la
--       semaine en cours ;
--   U   UPDATE de submitted_at / completed_at : aucune séance déplacée ;
--       changement de WOD : une nouvelle clé au plus, l'ancienne reste ;
--   S1  chaque source compte (wod_scores y compris 'done', generated_wod_scores,
--       strength_sessions validées, wod_completions), sous la bonne famille ;
--       musculation non validée, score généré sans completed_at, wod_scores
--       sans wod_id, score ou musculation 'generated' sur le WOD généré d'un
--       autre athlète : rien ;
--   S2  dédoublonnage : « réalisé » puis score → 1 séance ; musculation du
--       Whiteboard avec sa ligne wod_scores → 1 ; musculation générée avec son
--       score → 1 ;
--   P   WOD perso : créé par l'athlète → 1 séance ; créé par un autre → rien ;
--       copie d'un WOD généré (lien box_wod_id ou box_wod_ids) → 1 séance
--       'genere' ; lien absent, illisible ou vers le WOD généré d'un autre →
--       séance perso distincte ;
--   F   WOD d'une box étrangère → rien ; membre inactif → compte ; gérant sans
--       ligne de membre → compte ;
--   T1  seuil : formule 1, 2, 3 ; sans formule, sans box, formule illimitée
--       (NULL ou 0), adhésion inactive → 3 ; plusieurs adhésions actives → la
--       plus grande valeur, une adhésion sans formule ou illimitée valant 3 ;
--   A1  attribution : first_score à l'insertion d'un score, pas sur un 'done'
--       ni un « réalisé » seuls ; rappel sans doublon ; musculation validée par
--       UPDATE ; client réel (authenticated) qui coche « réalisé » ;
--   A2  échec simulé de l'attribution : la séance est enregistrée ;
--   A4  échec simulé de l'écriture au registre : la séance est enregistrée,
--       rien n'est compté ;
--   A3  badge conservé : « réalisé » décoché, formule qui monte ensuite ;
--   C1  claim_badge inchangé ;
--   R   retour arrière : badge_condition_met d'avant (md5 prod), déclencheurs,
--       fonctions et registre retirés, badges conservés ; la migration
--       rejouée depuis cet état redonne la même empreinte.
-- Mutations : jouées localement (liste et résultat dans la PR) ; chacune fait
-- échouer ce fichier. Tout est joué dans une transaction annulée.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Badges de régularité et premier score attribués par le serveur (#702)'

BEGIN;

CREATE FUNCTION pg_temp.u(s text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-4000-a702-0000000000' || s)::uuid $$;
GRANT EXECUTE ON FUNCTION pg_temp.u(text) TO PUBLIC; -- appelée sous authenticated et anon

-- Heure de Paris → instant ; lundi 10:00 (Paris) de la semaine en cours − k semaines.
CREATE FUNCTION pg_temp.p(t text) RETURNS timestamptz LANGUAGE sql IMMUTABLE AS $$ SELECT t::timestamp AT TIME ZONE 'Europe/Paris' $$;
CREATE FUNCTION pg_temp.lundi(k integer) RETURNS timestamptz LANGUAGE sql STABLE AS $$
  SELECT (date_trunc('week', now() AT TIME ZONE 'Europe/Paris') - make_interval(weeks => k) + interval '10 hours') AT TIME ZONE 'Europe/Paris'
$$;

CREATE FUNCTION pg_temp.attendu(p_cas text, p_recu anyelement, p_attendu anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_recu IS DISTINCT FROM p_attendu THEN
    RAISE EXCEPTION '% : reçu %, attendu %', p_cas, p_recu, p_attendu;
  END IF;
END $$;

CREATE FUNCTION pg_temp.badges(q text) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(badge_key, ',' ORDER BY badge_key), '')
    FROM public.athlete_badges
   WHERE athlete_id = pg_temp.u(q) AND (badge_key = 'first_score' OR badge_key LIKE 'streak\_%')
$$;

CREATE FUNCTION pg_temp.serie(q text) RETURNS integer LANGUAGE sql AS $$ SELECT internal.plus_longue_serie_semaines(pg_temp.u(q)) $$;

-- Registre de l'athlète : 'famille:n,…'.
CREATE FUNCTION pg_temp.registre(q text) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(famille || ':' || n, ',' ORDER BY famille), '')
    FROM (SELECT famille, count(*) n FROM internal.seances_registre WHERE athlete_id = pg_temp.u(q) GROUP BY 1) x
$$;

-- Séances écrites directement au registre (cas de calendrier), puis attribution.
CREATE FUNCTION pg_temp.reg(q text, quand timestamptz) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO internal.seances_registre (athlete_id, famille, cle, comptee_le)
  VALUES (pg_temp.u(q), 'muscu', gen_random_uuid(), quand);
  PERFORM internal.award_session_badges(pg_temp.u(q));
END $$;

-- Athlètes : 01 A (W1, W2, C1), 02 B (W3), 03 C (S1, F), 05 D (S2), 06…12 et
-- 17…21 (T1), 13 E (A2, A3, A4), 14 F (client réel), 15 G (W2 trou), 16 H (A1),
-- 22 gérant de Z sans ligne de membre (F), 23 P (WOD perso, H, U).
INSERT INTO auth.users (id)
SELECT pg_temp.u(s) FROM unnest(ARRAY['01','02','03','05','06','07','08','09','10','11','12','13','14','15','16','17','18','19','20','21','22','23','90','91']) s;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(s), 'b702-' || s || '@test.invalid', 'b702_' || s
  FROM unnest(ARRAY['01','02','03','05','06','07','08','09','10','11','12','13','14','15','16','17','18','19','20','21','22','23','90','91']) s;
INSERT INTO public.boxes (id, name, invite_code, owner_id) VALUES
  ('00000000-0000-4000-b702-00000000000a', 'Box X', 'B702X', pg_temp.u('90')),
  ('00000000-0000-4000-b702-00000000000b', 'Box Y', 'B702Y', pg_temp.u('91')),
  ('00000000-0000-4000-b702-00000000000c', 'Box Z', 'B702Z', pg_temp.u('22'));

-- Formules : 1, 2, 3 séances, illimitée (NULL) dans X ; 2, 0 (illimitée), 1 et 3 dans Y.
INSERT INTO public.membership_plans (id, box_id, name, max_sessions_per_week) VALUES
  ('00000000-0000-4000-d702-000000000001', '00000000-0000-4000-b702-00000000000a', 'Une', 1),
  ('00000000-0000-4000-d702-000000000002', '00000000-0000-4000-b702-00000000000a', 'Deux', 2),
  ('00000000-0000-4000-d702-000000000003', '00000000-0000-4000-b702-00000000000a', 'Trois', 3),
  ('00000000-0000-4000-d702-000000000004', '00000000-0000-4000-b702-00000000000a', 'Illimitée', NULL),
  ('00000000-0000-4000-d702-000000000005', '00000000-0000-4000-b702-00000000000b', 'Deux Y', 2),
  ('00000000-0000-4000-d702-000000000006', '00000000-0000-4000-b702-00000000000b', 'Zéro Y', 0),
  ('00000000-0000-4000-d702-000000000007', '00000000-0000-4000-b702-00000000000b', 'Une Y', 1),
  ('00000000-0000-4000-d702-000000000008', '00000000-0000-4000-b702-00000000000b', 'Trois Y', 3);

-- Adhésions. 02, 15, 22 : sans ligne de membre. Les autres sont dans X.
INSERT INTO public.box_members (box_id, member_id, role, status, plan_id)
SELECT '00000000-0000-4000-b702-00000000000a', pg_temp.u(m), 'member', 'active', NULL
  FROM unnest(ARRAY['01','03','05','09','13','14','16','23']) m;
INSERT INTO public.box_members (box_id, member_id, role, status, plan_id) VALUES
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('90'), 'owner',  'active', NULL),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('91'), 'owner',  'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('06'), 'member', 'active', '00000000-0000-4000-d702-000000000001'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('07'), 'member', 'active', '00000000-0000-4000-d702-000000000002'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('08'), 'member', 'active', '00000000-0000-4000-d702-000000000003'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('10'), 'member', 'active', '00000000-0000-4000-d702-000000000004'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('10'), 'member', 'active', '00000000-0000-4000-d702-000000000006'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('11'), 'member', 'inactive', '00000000-0000-4000-d702-000000000001'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('12'), 'member', 'active', '00000000-0000-4000-d702-000000000003'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('12'), 'member', 'active', '00000000-0000-4000-d702-000000000005'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('17'), 'member', 'active', '00000000-0000-4000-d702-000000000001'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('17'), 'member', 'active', '00000000-0000-4000-d702-000000000008'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('18'), 'member', 'active', '00000000-0000-4000-d702-000000000004'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('18'), 'member', 'active', '00000000-0000-4000-d702-000000000005'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('19'), 'member', 'active', '00000000-0000-4000-d702-000000000002'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('19'), 'member', 'active', '00000000-0000-4000-d702-000000000007'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('20'), 'member', 'active', '00000000-0000-4000-d702-000000000002'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('20'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('21'), 'member', 'active', '00000000-0000-4000-d702-000000000006');

-- Un WOD de box (X par défaut) ; p_type 'none' = « Sans score » (reçoit un 'done').
CREATE FUNCTION pg_temp.wod(p_type text DEFAULT NULL, p_box text DEFAULT 'a') RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.box_wods (id, box_id, title, wod_type, scheduled_date, is_published, score_type, leaderboard_enabled)
  VALUES (v, ('00000000-0000-4000-b702-00000000000' || p_box)::uuid, 'WOD 702', 'for-time', CURRENT_DATE, true,
          p_type, p_type IS DISTINCT FROM 'none');
  RETURN v;
END $$;

-- WOD perso (sans box) créé par q.
CREATE FUNCTION pg_temp.wod_perso(q text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.box_wods (id, box_id, created_by, title, wod_type, scheduled_date, is_published, leaderboard_enabled)
  VALUES (v, NULL, pg_temp.u(q), 'Perso 702', 'for-time', CURRENT_DATE, true, false);
  RETURN v;
END $$;

-- Score de box (nouveau WOD de X si p_wod est vide) ; rend le WOD.
CREATE FUNCTION pg_temp.score(q text, p_wod uuid DEFAULT NULL, p_type text DEFAULT 'time', p_date timestamptz DEFAULT now()) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := coalesce(p_wod, pg_temp.wod(CASE WHEN p_type = 'done' THEN 'none' END));
BEGIN
  INSERT INTO public.wod_scores (wod_id, member_id, box_id, score_type, score_value, submitted_at)
  VALUES (v, pg_temp.u(q), '00000000-0000-4000-b702-00000000000a', p_type,
          CASE WHEN p_type = 'done' THEN 1 ELSE 100 END, p_date);
  RETURN v;
END $$;

-- « Réalisé » du Whiteboard (nouveau WOD de X si p_wod est vide) ; rend le WOD.
CREATE FUNCTION pg_temp.fait(q text, p_wod uuid DEFAULT NULL, p_date timestamptz DEFAULT now()) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := coalesce(p_wod, pg_temp.wod());
BEGIN
  INSERT INTO public.wod_completions (wod_id, member_id, box_id, completed_at)
  VALUES (v, pg_temp.u(q), '00000000-0000-4000-b702-00000000000a', p_date);
  RETURN v;
END $$;

-- WOD généré (p_json : son wod_json), et son score si p_score.
CREATE FUNCTION pg_temp.genere(q text, p_score boolean DEFAULT true, p_sans_date boolean DEFAULT false, p_json jsonb DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.generated_wods (id, user_id, wod_name, wod_type, movements, wod_json)
  VALUES (v, pg_temp.u(q), 'Généré 702', 'for-time', '[]', p_json);
  IF p_score THEN
    INSERT INTO public.generated_wod_scores (wod_id, user_id, score_type, score_value, completed_at)
    VALUES (v, pg_temp.u(q), 'weight', 100, CASE WHEN p_sans_date THEN NULL ELSE now() END);
  END IF;
  RETURN v;
END $$;

-- Séance de musculation (validée si p_valide, brouillon sinon).
CREATE FUNCTION pg_temp.muscu(q text, p_source text, p_source_id uuid, p_valide boolean) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.strength_sessions (id, user_id, source_type, source_id, status, validated_at, first_validated_at, max_load_kg)
  VALUES (v, pg_temp.u(q), p_source, coalesce(p_source_id, gen_random_uuid()),
          CASE WHEN p_valide THEN 'validated' ELSE 'draft' END,
          CASE WHEN p_valide THEN now() END, CASE WHEN p_valide THEN now() END, CASE WHEN p_valide THEN 80 END);
  RETURN v;
END $$;

-- Exécute comme le vrai client (p_role + auth.uid()), effet GARDÉ.
CREATE FUNCTION pg_temp.faire(p_qui text, p_sql text, p_role text DEFAULT 'authenticated') RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text := 'OK'; r text;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', CASE WHEN p_role = 'anon' THEN '' ELSE pg_temp.u(p_qui)::text END, true);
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

-- ── D0 · définitions figées, registre fermé ──────────────────────────────────
DO $$
DECLARE v text; r text; op text;
BEGIN
  PERFORM pg_temp.attendu('D0 badge_condition_met',
    md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), '')),
    '9142534657ec77de64b6ab22e3b182b1');

  SELECT string_agg(format('%s → %s', x.r, p.oid::regprocedure), ', ') INTO v
    FROM pg_proc p
   CROSS JOIN (VALUES ('public'), ('anon'), ('authenticated'), ('service_role')) AS x(r)
   WHERE p.oid IN ('internal.cle_seance_whiteboard(uuid, uuid)'::regprocedure, 'internal.seuil_semaine_active(uuid)'::regprocedure,
                   'internal.serie_max(integer, timestamptz[])'::regprocedure, 'internal.seances_athlete(uuid)'::regprocedure,
                   'internal.plus_longue_serie_semaines(uuid)'::regprocedure, 'internal.award_session_badges(uuid)'::regprocedure,
                   'internal.attribuer_badges_seance()'::regprocedure)
     AND (CASE WHEN x.r = 'public' THEN EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                                               WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE')
               ELSE has_function_privilege(x.r, p.oid, 'EXECUTE') END);
  IF v IS NOT NULL THEN RAISE EXCEPTION 'D0 : fonction du lot exécutable : %', v; END IF;

  PERFORM pg_temp.attendu('D0 déclencheur SECURITY DEFINER',
    (SELECT prosecdef FROM pg_proc WHERE oid = 'internal.attribuer_badges_seance()'::regprocedure), true);
  PERFORM pg_temp.attendu('D0 calcul sans SECURITY DEFINER',
    (SELECT bool_or(prosecdef) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'internal' AND p.proname IN ('cle_seance_whiteboard', 'seuil_semaine_active', 'serie_max',
            'seances_athlete', 'plus_longue_serie_semaines', 'award_session_badges')), false);

  SELECT string_agg(format('%s:%s', t.tgrelid::regclass, pg_get_triggerdef(t.oid)), E'\n' ORDER BY t.tgrelid::regclass::text) INTO v
    FROM pg_trigger t WHERE t.tgname = 'trg_badges_seance';
  PERFORM pg_temp.attendu('D0 déclencheurs', v, concat_ws(E'\n',
    'generated_wod_scores:CREATE TRIGGER trg_badges_seance AFTER INSERT OR UPDATE OF user_id, wod_id, completed_at ON public.generated_wod_scores FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance()',
    'strength_sessions:CREATE TRIGGER trg_badges_seance AFTER INSERT OR UPDATE OF validated_at, first_validated_at ON public.strength_sessions FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance()',
    'wod_completions:CREATE TRIGGER trg_badges_seance AFTER INSERT OR UPDATE OF member_id, wod_id ON public.wod_completions FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance()',
    'wod_scores:CREATE TRIGGER trg_badges_seance AFTER INSERT OR UPDATE OF member_id, wod_id, score_type ON public.wod_scores FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance()'));

  -- Registre : aucun droit client, RLS active sans règle.
  SELECT string_agg(x.r || ':' || o.p, ', ') INTO v
    FROM (VALUES ('anon'), ('authenticated'), ('service_role')) x(r)
   CROSS JOIN (VALUES ('SELECT'), ('INSERT'), ('UPDATE'), ('DELETE'), ('TRUNCATE'), ('REFERENCES'), ('TRIGGER')) o(p)
   WHERE has_table_privilege(x.r, 'internal.seances_registre', o.p);
  IF v IS NOT NULL THEN RAISE EXCEPTION 'D0 : droits sur le registre : %', v; END IF;
  PERFORM pg_temp.attendu('D0 registre, RLS', (SELECT relrowsecurity FROM pg_class WHERE oid = 'internal.seances_registre'::regclass), true);
  PERFORM pg_temp.attendu('D0 registre, règles', (SELECT count(*) FROM pg_policies WHERE schemaname = 'internal' AND tablename = 'seances_registre'), 0::bigint);
  -- Essais réels : refusés.
  FOREACH r IN ARRAY ARRAY['anon', 'authenticated'] LOOP
    FOREACH op IN ARRAY ARRAY[
      'SELECT count(*)::text FROM internal.seances_registre',
      format('INSERT INTO internal.seances_registre (athlete_id, famille, cle) VALUES (%L, ''muscu'', gen_random_uuid())', pg_temp.u('14')),
      'UPDATE internal.seances_registre SET comptee_le = now() - interval ''70 days''',
      'DELETE FROM internal.seances_registre'] LOOP
      v := pg_temp.faire('14', op, r);
      IF v NOT LIKE '42501:%' THEN RAISE EXCEPTION 'D0 : % a pu exécuter « % » sur le registre : %', r, left(op, 30), v; END IF;
    END LOOP;
  END LOOP;
  RAISE NOTICE 'D0 OK';
END $$;

-- ── W1 · 2 séances : rien ; 3 séances : streak_1w (A, membre de X, seuil 3) ─
DO $$
BEGIN
  PERFORM pg_temp.score('01');
  PERFORM pg_temp.score('01');
  PERFORM pg_temp.attendu('W1 deux séances', pg_temp.badges('01'), 'first_score');
  PERFORM pg_temp.attendu('W1 deux séances, série', pg_temp.serie('01'), 0);
  PERFORM pg_temp.score('01');
  PERFORM pg_temp.attendu('W1 trois séances', pg_temp.badges('01'), 'first_score,streak_1w');
  RAISE NOTICE 'W1 OK';
END $$;

-- ── W2 · semaines consécutives (registre écrit à des dates choisies) ────────
DO $$
BEGIN
  -- A : les deux semaines d'avant la semaine en cours → streak_3w.
  PERFORM pg_temp.reg('01', pg_temp.lundi(k) + make_interval(days => j)) FROM generate_series(1, 2) k, generate_series(0, 2) j;
  PERFORM pg_temp.attendu('W2 trois semaines', pg_temp.badges('01'), 'first_score,streak_1w,streak_3w');
  PERFORM pg_temp.attendu('W2 série A', pg_temp.serie('01'), 3);

  -- G : 02/11, 09/11, (16/11 vide), 23/11, 30/11 → plus longue série 2.
  PERFORM pg_temp.reg('15', pg_temp.p(d)) FROM unnest(ARRAY[
    '2026-11-02 10:00', '2026-11-03 10:00', '2026-11-04 10:00',
    '2026-11-09 10:00', '2026-11-10 10:00', '2026-11-11 10:00',
    '2026-11-23 10:00', '2026-11-24 10:00', '2026-11-25 10:00',
    '2026-11-30 10:00', '2026-12-01 10:00', '2026-12-02 10:00']) d;
  PERFORM pg_temp.attendu('W2 trou, série', pg_temp.serie('15'), 2);
  PERFORM pg_temp.attendu('W2 trou, badges', pg_temp.badges('15'), 'streak_1w');
  PERFORM pg_temp.reg('15', pg_temp.p(d)) FROM unnest(ARRAY['2026-11-16 10:00', '2026-11-17 10:00', '2026-11-18 10:00']) d;
  PERFORM pg_temp.attendu('W2 trou comblé', pg_temp.serie('15'), 5);
  PERFORM pg_temp.attendu('W2 trou comblé, badges', pg_temp.badges('15'), 'streak_1w,streak_3w');
  RAISE NOTICE 'W2 OK';
END $$;

-- ── W3 · dimanche 23:30 / lundi 00:30, heure de Paris ───────────────────────
-- Chaque semaine n'est active qu'avec sa séance de la frontière : lu en UTC ou
-- dans le fuseau de la session, lundi 00:30 (hiver ; 01:30 l'été) passerait
-- dans la semaine d'avant, et la série tomberait à 1.
SET LOCAL timezone = 'America/New_York';
DO $$
BEGIN
  PERFORM pg_temp.reg('02', pg_temp.p(d)) FROM unnest(ARRAY[
    '2026-12-08 10:00', '2026-12-09 10:00', '2026-12-13 23:30',
    '2026-12-14 00:30', '2026-12-15 10:00', '2026-12-16 10:00']) d;
  PERFORM pg_temp.attendu('W3 hiver', pg_temp.serie('02'), 2);
  PERFORM pg_temp.reg('09', pg_temp.p(d)) FROM unnest(ARRAY[
    '2026-06-23 10:00', '2026-06-24 10:00', '2026-06-28 23:30',
    '2026-06-29 01:30', '2026-06-30 10:00', '2026-07-01 10:00']) d;
  PERFORM pg_temp.attendu('W3 été', pg_temp.serie('09'), 2);
  RAISE NOTICE 'W3 OK';
END $$;
SET LOCAL timezone = 'UTC';

-- ── H · antidater ne range rien dans le passé ───────────────────────────────
DO $$
BEGIN
  PERFORM pg_temp.fait('23', NULL, now() - interval '70 days');
  PERFORM pg_temp.score('23', NULL, 'time', now() - interval '70 days');
  PERFORM pg_temp.attendu('H dates de la base',
    (SELECT array_agg(DISTINCT comptee_le) FROM internal.seances_registre WHERE athlete_id = pg_temp.u('23')), ARRAY[now()]);
  RAISE NOTICE 'H OK';
END $$;

-- ── U · un UPDATE ne déplace aucune séance ──────────────────────────────────
DO $$
DECLARE w uuid; w2 uuid; g uuid;
BEGIN
  DELETE FROM internal.seances_registre WHERE athlete_id = pg_temp.u('23');
  w := pg_temp.score('23');
  g := pg_temp.genere('23');
  PERFORM pg_temp.fait('23', w);
  UPDATE public.wod_scores SET submitted_at = now() - interval '70 days', score_type = 'reps' WHERE member_id = pg_temp.u('23') AND wod_id = w;
  UPDATE public.generated_wod_scores SET completed_at = now() - interval '70 days' WHERE user_id = pg_temp.u('23') AND wod_id = g;
  UPDATE public.wod_completions SET completed_at = now() - interval '70 days' WHERE member_id = pg_temp.u('23') AND wod_id = w;
  PERFORM pg_temp.attendu('U dates inchangées',
    (SELECT array_agg(DISTINCT comptee_le) FROM internal.seances_registre WHERE athlete_id = pg_temp.u('23')), ARRAY[now()]);
  PERFORM pg_temp.attendu('U deux séances', pg_temp.registre('23'), 'box:1,genere:1');
  -- Changement de WOD : une clé de plus, l'ancienne reste.
  w2 := pg_temp.wod();
  UPDATE public.wod_scores SET wod_id = w2 WHERE member_id = pg_temp.u('23') AND wod_id = w;
  PERFORM pg_temp.attendu('U changement de WOD', pg_temp.registre('23'), 'box:2,genere:1');
  RAISE NOTICE 'U OK';
END $$;

-- ── S1 · chaque source, sa famille ; ce qui ne compte pas ───────────────────
DO $$
DECLARE g uuid;
BEGIN
  PERFORM pg_temp.score('03', NULL, 'done');                 -- wod_scores 'done' → box
  PERFORM pg_temp.attendu('S1 done', pg_temp.registre('03'), 'box:1');
  PERFORM pg_temp.genere('03');                              -- generated_wod_scores → genere
  PERFORM pg_temp.attendu('S1 généré', pg_temp.registre('03'), 'box:1,genere:1');
  PERFORM pg_temp.muscu('03', 'program', NULL, true);        -- musculation sans WOD → muscu
  PERFORM pg_temp.attendu('S1 musculation', pg_temp.registre('03'), 'box:1,genere:1,muscu:1');
  PERFORM pg_temp.fait('03');                                -- « réalisé » → box
  PERFORM pg_temp.attendu('S1 réalisé', pg_temp.registre('03'), 'box:2,genere:1,muscu:1');
  PERFORM pg_temp.muscu('03', 'whiteboard', pg_temp.wod(), true);              -- musculation du Whiteboard → box
  PERFORM pg_temp.muscu('03', 'generated', pg_temp.genere('03', false), true); -- musculation générée → genere
  PERFORM pg_temp.attendu('S1 musculations liées', pg_temp.registre('03'), 'box:3,genere:2,muscu:1');
  -- Ne comptent pas :
  PERFORM pg_temp.muscu('03', 'program', NULL, false);       -- brouillon
  PERFORM pg_temp.genere('03', true, true);                  -- score généré sans completed_at
  INSERT INTO public.wod_scores (wod_id, member_id, box_id, score_type, score_value)
  VALUES (NULL, pg_temp.u('03'), '00000000-0000-4000-b702-00000000000a', 'time', 100);  -- sans wod_id
  PERFORM pg_temp.attendu('S1 rien de plus', pg_temp.registre('03'), 'box:3,genere:2,muscu:1');
  -- WOD généré d'un autre athlète (…05) : ni son score, ni une musculation qui le cite.
  g := pg_temp.genere('05', false);
  INSERT INTO public.generated_wod_scores (wod_id, user_id, score_type, score_value, completed_at)
  VALUES (g, pg_temp.u('03'), 'weight', 100, now());
  PERFORM pg_temp.attendu('S1 score sur le WOD généré d''un autre', pg_temp.registre('03'), 'box:3,genere:2,muscu:1');
  PERFORM pg_temp.muscu('03', 'generated', g, true);
  PERFORM pg_temp.attendu('S1 musculation sur le WOD généré d''un autre', pg_temp.registre('03'), 'box:3,genere:2,muscu:1');
  PERFORM pg_temp.attendu('S1 rien chez le propriétaire', pg_temp.registre('05'), '');
  PERFORM pg_temp.attendu('S1 badges', pg_temp.badges('03'), 'first_score,streak_1w');
  RAISE NOTICE 'S1 OK';
END $$;

-- ── S2 · dédoublonnage ──────────────────────────────────────────────────────
DO $$
DECLARE w uuid; g uuid;
BEGIN
  w := pg_temp.fait('05');                                   -- « réalisé » puis score
  PERFORM pg_temp.score('05', w);
  w := pg_temp.wod();                                        -- musculation du Whiteboard + sa ligne wod_scores
  PERFORM pg_temp.muscu('05', 'whiteboard', w, true);
  PERFORM pg_temp.score('05', w, 'weight');
  g := pg_temp.genere('05', false);                          -- musculation générée + son score
  PERFORM pg_temp.muscu('05', 'generated', g, true);
  INSERT INTO public.generated_wod_scores (wod_id, user_id, score_type, score_value, completed_at)
  VALUES (g, pg_temp.u('05'), 'weight', 100, now());
  PERFORM pg_temp.attendu('S2 trois séances, pas six', pg_temp.registre('05'), 'box:2,genere:1');
  RAISE NOTICE 'S2 OK';
END $$;

-- ── P · WOD perso et copies de WOD généré (…23) ─────────────────────────────
DO $$
DECLARE w uuid; c uuid; g uuid;
BEGIN
  DELETE FROM internal.seances_registre WHERE athlete_id = pg_temp.u('23');
  -- WOD perso de l'athlète → 1 séance, sous sa propre clé.
  w := pg_temp.wod_perso('23');
  PERFORM pg_temp.fait('23', w);
  PERFORM pg_temp.attendu('P perso', (SELECT string_agg(famille || ':' || (cle = w), ',') FROM internal.seances_registre WHERE athlete_id = pg_temp.u('23')), 'box:true');
  -- WOD perso d'un autre athlète → rien.
  PERFORM pg_temp.fait('23', pg_temp.wod_perso('05'));
  PERFORM pg_temp.score('23', pg_temp.wod_perso('05'));
  PERFORM pg_temp.attendu('P perso d''un autre', pg_temp.registre('23'), 'box:1');

  -- WOD généré avec score, copié sur le Whiteboard avec score (lien box_wod_id) → 1 séance 'genere'.
  c := pg_temp.wod_perso('23');
  g := pg_temp.genere('23', true, false, jsonb_build_object('box_wod_id', c, 'box_wod_ids', jsonb_build_array(c)));
  PERFORM pg_temp.score('23', c);
  PERFORM pg_temp.attendu('P copie (box_wod_id)', pg_temp.registre('23'), 'box:1,genere:1');
  PERFORM pg_temp.attendu('P copie, clé', (SELECT count(*) FROM internal.seances_registre WHERE athlete_id = pg_temp.u('23') AND famille = 'genere' AND cle = g), 1::bigint);
  -- Lien par box_wod_ids seulement (copie en plusieurs blocs) → même séance 'genere'.
  c := pg_temp.wod_perso('23');
  g := pg_temp.genere('23', true, false, jsonb_build_object('box_wod_ids', jsonb_build_array(gen_random_uuid(), c)));
  PERFORM pg_temp.fait('23', c);
  PERFORM pg_temp.attendu('P copie (box_wod_ids)', pg_temp.registre('23'), 'box:1,genere:2');
  -- Lien absent → séance perso distincte.
  c := pg_temp.wod_perso('23');
  g := pg_temp.genere('23', true, false, '{"wod_name": "sans lien"}');
  PERFORM pg_temp.score('23', c);
  PERFORM pg_temp.attendu('P sans lien', pg_temp.registre('23'), 'box:2,genere:3');
  -- Lien illisible (box_wod_ids n'est pas un tableau) → séance perso distincte.
  c := pg_temp.wod_perso('23');
  g := pg_temp.genere('23', true, false, jsonb_build_object('box_wod_ids', c::text));
  PERFORM pg_temp.fait('23', c);
  PERFORM pg_temp.attendu('P lien illisible', pg_temp.registre('23'), 'box:3,genere:4');
  -- Lien vers le WOD généré d'un autre athlète → séance perso distincte.
  c := pg_temp.wod_perso('23');
  g := pg_temp.genere('05', true, false, jsonb_build_object('box_wod_id', c));
  PERFORM pg_temp.fait('23', c);
  PERFORM pg_temp.attendu('P lien d''un autre', pg_temp.registre('23'), 'box:4,genere:4');
  RAISE NOTICE 'P OK';
END $$;

-- ── F · box étrangère, membre inactif, gérant sans ligne de membre ──────────
DO $$
BEGIN
  PERFORM pg_temp.fait('03', pg_temp.wod(NULL, 'b'));        -- C n'est que dans X
  PERFORM pg_temp.score('03', pg_temp.wod(NULL, 'b'));
  PERFORM pg_temp.muscu('03', 'whiteboard', pg_temp.wod(NULL, 'b'), true);
  PERFORM pg_temp.attendu('F box étrangère', pg_temp.registre('03'), 'box:3,genere:2,muscu:1');
  PERFORM pg_temp.fait('11');                                -- membre inactif de X
  PERFORM pg_temp.attendu('F membre inactif', pg_temp.registre('11'), 'box:1');
  PERFORM pg_temp.fait('22', pg_temp.wod(NULL, 'c'));        -- gérant de Z, sans ligne de membre
  PERFORM pg_temp.attendu('F gérant', pg_temp.registre('22'), 'box:1');
  RAISE NOTICE 'F OK';
END $$;

-- ── T1 · seuil de la formule ────────────────────────────────────────────────
DO $$
BEGIN
  PERFORM pg_temp.attendu('T1 formule 1', internal.seuil_semaine_active(pg_temp.u('06')), 1);
  PERFORM pg_temp.attendu('T1 formule 2', internal.seuil_semaine_active(pg_temp.u('07')), 2);
  PERFORM pg_temp.attendu('T1 formule 3', internal.seuil_semaine_active(pg_temp.u('08')), 3);
  PERFORM pg_temp.attendu('T1 sans formule', internal.seuil_semaine_active(pg_temp.u('09')), 3);
  PERFORM pg_temp.attendu('T1 illimitée (NULL et 0)', internal.seuil_semaine_active(pg_temp.u('10')), 3);
  PERFORM pg_temp.attendu('T1 formule à 0 seule', internal.seuil_semaine_active(pg_temp.u('21')), 3);
  PERFORM pg_temp.attendu('T1 adhésion inactive', internal.seuil_semaine_active(pg_temp.u('11')), 3);
  PERFORM pg_temp.attendu('T1 deux adhésions (3 et 2)', internal.seuil_semaine_active(pg_temp.u('12')), 3);
  PERFORM pg_temp.attendu('T1 deux adhésions (1 et 3)', internal.seuil_semaine_active(pg_temp.u('17')), 3);
  PERFORM pg_temp.attendu('T1 deux adhésions (illimitée et 2)', internal.seuil_semaine_active(pg_temp.u('18')), 3);
  PERFORM pg_temp.attendu('T1 deux adhésions (2 et 1)', internal.seuil_semaine_active(pg_temp.u('19')), 2);
  PERFORM pg_temp.attendu('T1 deux adhésions (2 et sans formule)', internal.seuil_semaine_active(pg_temp.u('20')), 3);
  PERFORM pg_temp.attendu('T1 sans box', internal.seuil_semaine_active(pg_temp.u('02')), 3);

  -- Formule 1 : une séance suffit ; formule 2 : deux ; formule 3 et illimitée : deux ne suffisent pas.
  PERFORM pg_temp.score('06');
  PERFORM pg_temp.attendu('T1 formule 1, une séance', pg_temp.badges('06'), 'first_score,streak_1w');
  PERFORM pg_temp.score('07');
  PERFORM pg_temp.attendu('T1 formule 2, une séance', pg_temp.badges('07'), 'first_score');
  PERFORM pg_temp.score('07');
  PERFORM pg_temp.attendu('T1 formule 2, deux séances', pg_temp.badges('07'), 'first_score,streak_1w');
  PERFORM pg_temp.score('08') FROM generate_series(1, 2);
  PERFORM pg_temp.score('10') FROM generate_series(1, 2);
  PERFORM pg_temp.attendu('T1 formule 3, deux séances', pg_temp.badges('08'), 'first_score');
  PERFORM pg_temp.attendu('T1 illimitée, deux séances', pg_temp.badges('10'), 'first_score');
  -- Formule 1 sur trois semaines (deux semaines d'avant au registre) → streak_3w.
  PERFORM pg_temp.reg('06', pg_temp.lundi(k)) FROM generate_series(1, 2) k;
  PERFORM pg_temp.attendu('T1 formule 1, trois semaines', pg_temp.badges('06'), 'first_score,streak_1w,streak_3w');
  RAISE NOTICE 'T1 OK';
END $$;

-- ── A1 · attribution automatique ────────────────────────────────────────────
DO $$
DECLARE m uuid;
BEGIN
  -- 'done' et « réalisé » seuls : séances, mais pas de first_score (règle de 20270162).
  PERFORM pg_temp.score('16', NULL, 'done');
  PERFORM pg_temp.fait('16');
  PERFORM pg_temp.attendu('A1 done et réalisé seuls', pg_temp.badges('16'), '');
  -- Brouillon de musculation puis validation par UPDATE : 3e séance → streak_1w.
  m := pg_temp.muscu('16', 'program', NULL, false);
  PERFORM pg_temp.attendu('A1 brouillon', pg_temp.badges('16'), '');
  UPDATE public.strength_sessions
     SET status = 'validated', validated_at = now(), first_validated_at = now(), max_load_kg = 80
   WHERE id = m;
  PERFORM pg_temp.attendu('A1 validée par UPDATE', pg_temp.badges('16'), 'streak_1w');
  PERFORM pg_temp.attendu('A1 rappel', internal.award_session_badges(pg_temp.u('16')), '{}'::text[]);
  PERFORM pg_temp.attendu('A1 sans doublon',
    (SELECT count(*) FROM public.athlete_badges WHERE athlete_id = pg_temp.u('16')), 1::bigint);
  PERFORM pg_temp.score('16');
  PERFORM pg_temp.attendu('A1 vrai score', pg_temp.badges('16'), 'first_score,streak_1w');

  -- Client réel : F coche « réalisé » sous authenticated (policy de l'app).
  PERFORM pg_temp.fait('14') FROM generate_series(1, 2);
  PERFORM pg_temp.attendu('A1 client réel', pg_temp.faire('14', format(
    'INSERT INTO public.wod_completions (wod_id, member_id, box_id) VALUES (%L, %L, %L)',
    pg_temp.wod(), pg_temp.u('14'), '00000000-0000-4000-b702-00000000000a')), 'OK');
  PERFORM pg_temp.attendu('A1 client réel, badge', pg_temp.badges('14'), 'streak_1w');
  RAISE NOTICE 'A1 OK';
END $$;

-- ── A2 · échec simulé de l'attribution : la séance passe ────────────────────
SAVEPOINT a2;
CREATE OR REPLACE FUNCTION internal.award_session_badges(p_athlete uuid) RETURNS text[]
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  RAISE EXCEPTION 'panne simulée' USING ERRCODE = 'XX000';
END $$;
DO $$
BEGIN
  PERFORM pg_temp.score('13');
  PERFORM pg_temp.attendu('A2 score enregistré',
    (SELECT count(*) FROM public.wod_scores WHERE member_id = pg_temp.u('13')), 1::bigint);
  PERFORM pg_temp.attendu('A2 séance comptée', pg_temp.registre('13'), 'box:1');
  PERFORM pg_temp.attendu('A2 aucun badge', pg_temp.badges('13'), '');
  PERFORM pg_temp.attendu('A2 client réel', pg_temp.faire('13', format(
    'INSERT INTO public.wod_completions (wod_id, member_id, box_id) VALUES (%L, %L, %L)',
    pg_temp.wod(), pg_temp.u('13'), '00000000-0000-4000-b702-00000000000a')), 'OK');
  RAISE NOTICE 'A2 OK';
END $$;
ROLLBACK TO SAVEPOINT a2;

-- ── A4 · échec simulé de l'écriture au registre : la séance passe ───────────
SAVEPOINT a4;
CREATE OR REPLACE FUNCTION internal.cle_seance_whiteboard(p_athlete uuid, p_wod uuid)
RETURNS TABLE (famille text, cle uuid) LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  RAISE EXCEPTION 'registre en panne' USING ERRCODE = 'XX000';
END $$;
DO $$
BEGIN
  PERFORM pg_temp.fait('13');
  PERFORM pg_temp.score('13');
  PERFORM pg_temp.attendu('A4 séances enregistrées',
    (SELECT count(*) FROM public.wod_completions WHERE member_id = pg_temp.u('13'))
    + (SELECT count(*) FROM public.wod_scores WHERE member_id = pg_temp.u('13')), 2::bigint);
  PERFORM pg_temp.attendu('A4 rien de compté', pg_temp.registre('13'), '');
  PERFORM pg_temp.attendu('A4 first_score quand même', pg_temp.badges('13'), 'first_score');
  PERFORM pg_temp.attendu('A4 client réel', pg_temp.faire('13', format(
    'INSERT INTO public.wod_completions (wod_id, member_id, box_id) VALUES (%L, %L, %L)',
    pg_temp.wod(), pg_temp.u('13'), '00000000-0000-4000-b702-00000000000a')), 'OK');
  RAISE NOTICE 'A4 OK';
END $$;
ROLLBACK TO SAVEPOINT a4;

-- ── A3 · badge conservé ; C1 · claim_badge ──────────────────────────────────
INSERT INTO public.badges_catalog (badge_key, title, description, icon, category, sort_order)
SELECT k, k, k, '🏅', 'test', 0
  FROM unnest(ARRAY['first_score', 'streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w']) k
ON CONFLICT (badge_key) DO NOTHING;
DO $$
DECLARE w uuid;
BEGIN
  -- E : trois « réalisé » → streak_1w ; un décoché ensuite : badge conservé.
  w := pg_temp.fait('13');
  PERFORM pg_temp.fait('13') FROM generate_series(1, 2);
  PERFORM pg_temp.attendu('A3 trois réalisés', pg_temp.badges('13'), 'streak_1w');
  DELETE FROM public.wod_completions WHERE wod_id = w AND member_id = pg_temp.u('13');
  PERFORM pg_temp.attendu('A3 décoché, badge conservé', pg_temp.badges('13'), 'streak_1w');
  -- Formule 1 de 06 passée à 3 : ses badges restent.
  UPDATE public.box_members SET plan_id = '00000000-0000-4000-d702-000000000003' WHERE member_id = pg_temp.u('06');
  PERFORM pg_temp.score('06');
  PERFORM pg_temp.attendu('A3 formule montée, série', pg_temp.serie('06'), 0);
  PERFORM pg_temp.attendu('A3 formule montée, badges', pg_temp.badges('06'), 'first_score,streak_1w,streak_3w');

  -- C1 : déjà posé par le serveur → awarded false.
  PERFORM pg_temp.attendu('C1 déjà posé', pg_temp.faire('01',
    'SELECT public.claim_badge(''streak_3w'')->>''awarded'''), 'OK false');
  -- Mérité mais absent (ex. avant rattrapage) → awarded true.
  DELETE FROM public.athlete_badges WHERE athlete_id = pg_temp.u('01') AND badge_key = 'streak_3w';
  PERFORM pg_temp.attendu('C1 mérité', pg_temp.faire('01',
    'SELECT public.claim_badge(''streak_3w'')->>''awarded'''), 'OK true');
  -- Non mérité → condition_non_remplie.
  PERFORM pg_temp.attendu('C1 non mérité', pg_temp.faire('01',
    'SELECT public.claim_badge(''streak_8w'')->>''reason'''), 'OK condition_non_remplie');
  RAISE NOTICE 'A3 C1 OK';
END $$;

-- ── R · retour arrière, puis migration rejouée ──────────────────────────────
\i supabase/retours/20270177000000_badges_seances_serveur.sql
DO $$
BEGIN
  PERFORM pg_temp.attendu('R badge_condition_met d''avant',
    md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), '')),
    '3f1be61bc58cf5a0e831ed7cc3812d23');
  PERFORM pg_temp.attendu('R déclencheurs', (SELECT count(*) FROM pg_trigger WHERE tgname = 'trg_badges_seance'), 0::bigint);
  PERFORM pg_temp.attendu('R registre retiré', to_regclass('internal.seances_registre') IS NULL, true);
  PERFORM pg_temp.attendu('R fonctions', (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'internal' AND p.proname IN ('cle_seance_whiteboard', 'seuil_semaine_active', 'serie_max', 'seances_athlete',
                                                     'plus_longue_serie_semaines', 'award_session_badges', 'attribuer_badges_seance')), 0::bigint);
  PERFORM pg_temp.attendu('R badges conservés', pg_temp.badges('15'), 'streak_1w,streak_3w');
  PERFORM pg_temp.attendu('R streak de nouveau refusé', public.badge_condition_met(pg_temp.u('15'), 'streak_1w'), false);
  RAISE NOTICE 'R retour OK';
END $$;
\i supabase/migrations/20270177000000_badges_seances_serveur.sql
DO $$
BEGIN
  PERFORM pg_temp.attendu('R rejoué, registre vide', (SELECT count(*) FROM internal.seances_registre), 0::bigint);
  PERFORM pg_temp.score('01');
  PERFORM pg_temp.attendu('R rejoué, séance comptée', pg_temp.registre('01'), 'box:1');
  RAISE NOTICE 'R OK';
END $$;

ROLLBACK;
