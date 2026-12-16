-- ═════════════════════════════════════════════════════════════════════════════
-- Badges de régularité et premier score attribués par le serveur (#702,
-- migration 20270177)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR, depuis la
-- racine du dépôt (le retour arrière et la migration sont rejoués par \i).
-- Box X (gérant …90) et box Y (gérant …91). Heures écrites à l'heure de Paris.
--   D0  définitions figées : badge_condition_met (md5), fonctions du lot
--       fermées à PUBLIC / anon / authenticated / service_role, déclencheur
--       SECURITY DEFINER, quatre déclencheurs (événements et colonnes) ;
--   W1  semaine à 2 séances : pas de streak_1w ; 3e séance : streak_1w posé
--       à l'insertion ;
--   W2  3 semaines consécutives : streak_3w ; une semaine vide au milieu : la
--       série repart (plus longue série 2, pas de streak_3w) ;
--   W3  dimanche 23:30 / lundi 00:30 heure de Paris rangés dans la bonne
--       semaine, quel que soit le fuseau de la session ;
--   S1  chaque source compte (wod_scores y compris 'done', generated_wod_scores,
--       strength_sessions validées, wod_completions) ; séance de musculation
--       non validée et score généré sans completed_at : ne comptent pas ;
--   S2  dédoublonnage : « réalisé » puis score → 1 séance ; musculation du
--       Whiteboard avec sa ligne wod_scores → 1 séance ; musculation générée
--       avec son score → 1 séance ; date = la plus ancienne des lignes ;
--   T1  seuil : formule 1, 2, 3 ; sans formule, sans box, formule illimitée
--       (NULL ou 0), adhésion inactive → 3 ; plusieurs adhésions actives → la
--       plus grande valeur, une adhésion sans formule ou illimitée valant 3
--       (1 et 3 → 3 ; 2 et illimitée → 3 ; 2 et sans formule → 3 ; 1 et 2 →
--       2) ; le seuil de la formule s'applique (1 séance par semaine suffit à
--       la formule 1) ;
--   A1  attribution : first_score à l'insertion d'un score, pas sur un 'done'
--       ni un « réalisé » seuls ; rappel sans doublon (rend {}) ; musculation
--       validée par UPDATE (brouillon → validée) ; client réel (authenticated)
--       qui coche « réalisé » : badge posé ;
--   A2  échec simulé de l'attribution : le score est enregistré, aucun badge ;
--   A3  badge conservé : « réalisé » décoché, formule qui monte ensuite ;
--   C1  claim_badge inchangé : awarded = false si le serveur l'a déjà posé ;
--       true pour un streak_* mérité mais absent ; condition_non_remplie sinon ;
--   R   retour arrière : badge_condition_met d'avant (md5 prod), déclencheurs
--       et fonctions retirés, badges posés conservés ; la migration rejouée
--       depuis cet état redonne la même empreinte.
-- Mutations : jouées localement (liste et résultat dans la PR) ; chacune fait
-- échouer ce fichier. Tout est joué dans une transaction annulée.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Badges de régularité et premier score attribués par le serveur (#702)'

BEGIN;

CREATE FUNCTION pg_temp.u(s text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-4000-a702-0000000000' || s)::uuid $$;
GRANT EXECUTE ON FUNCTION pg_temp.u(text) TO PUBLIC; -- appelée sous authenticated

-- Heure de Paris → instant.
CREATE FUNCTION pg_temp.p(t text) RETURNS timestamptz LANGUAGE sql IMMUTABLE AS $$ SELECT t::timestamp AT TIME ZONE 'Europe/Paris' $$;

CREATE FUNCTION pg_temp.attendu(p_cas text, p_recu anyelement, p_attendu anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_recu IS DISTINCT FROM p_attendu THEN
    RAISE EXCEPTION '% : reçu %, attendu %', p_cas, p_recu, p_attendu;
  END IF;
END $$;

-- Badges du lot posés pour l'athlète, triés.
CREATE FUNCTION pg_temp.badges(q text) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(badge_key, ',' ORDER BY badge_key), '')
    FROM public.athlete_badges
   WHERE athlete_id = pg_temp.u(q) AND (badge_key = 'first_score' OR badge_key LIKE 'streak\_%')
$$;

CREATE FUNCTION pg_temp.serie(q text) RETURNS integer LANGUAGE sql AS $$ SELECT internal.plus_longue_serie_semaines(pg_temp.u(q)) $$;

-- Athlètes : 01 A (W1, W2), 02 B (W3), 03 C (S1), 05 D (S2), 06…12 (T1),
-- 13 E (A2, A3, C1), 14 F (client réel), 15 G (W2 trou), 16 H (A1),
-- 17…20 (T1, plusieurs adhésions), 21 (T1, formule à 0 seule).
INSERT INTO auth.users (id)
SELECT pg_temp.u(s) FROM unnest(ARRAY['01','02','03','05','06','07','08','09','10','11','12','13','14','15','16','17','18','19','20','21','90','91']) s;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(s), 'b702-' || s || '@test.invalid', 'b702_' || s
  FROM unnest(ARRAY['01','02','03','05','06','07','08','09','10','11','12','13','14','15','16','17','18','19','20','21','90','91']) s;
INSERT INTO public.boxes (id, name, invite_code, owner_id) VALUES
  ('00000000-0000-4000-b702-00000000000a', 'Box X', 'B702X', pg_temp.u('90')),
  ('00000000-0000-4000-b702-00000000000b', 'Box Y', 'B702Y', pg_temp.u('91'));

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

-- Adhésions. 01, 02, 15 : sans box. 03, 05, 09, 13, 14, 16 : dans X sans formule.
INSERT INTO public.box_members (box_id, member_id, role, status, plan_id) VALUES
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('90'), 'owner',  'active', NULL),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('91'), 'owner',  'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('03'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('05'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('06'), 'member', 'active', '00000000-0000-4000-d702-000000000001'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('07'), 'member', 'active', '00000000-0000-4000-d702-000000000002'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('08'), 'member', 'active', '00000000-0000-4000-d702-000000000003'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('09'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('10'), 'member', 'active', '00000000-0000-4000-d702-000000000004'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('10'), 'member', 'active', '00000000-0000-4000-d702-000000000006'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('11'), 'member', 'inactive', '00000000-0000-4000-d702-000000000001'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('12'), 'member', 'active', '00000000-0000-4000-d702-000000000003'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('12'), 'member', 'active', '00000000-0000-4000-d702-000000000005'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('13'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('14'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('16'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('17'), 'member', 'active', '00000000-0000-4000-d702-000000000001'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('17'), 'member', 'active', '00000000-0000-4000-d702-000000000008'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('18'), 'member', 'active', '00000000-0000-4000-d702-000000000004'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('18'), 'member', 'active', '00000000-0000-4000-d702-000000000005'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('19'), 'member', 'active', '00000000-0000-4000-d702-000000000002'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('19'), 'member', 'active', '00000000-0000-4000-d702-000000000007'),
  ('00000000-0000-4000-b702-00000000000a', pg_temp.u('20'), 'member', 'active', '00000000-0000-4000-d702-000000000002'),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('20'), 'member', 'active', NULL),
  ('00000000-0000-4000-b702-00000000000b', pg_temp.u('21'), 'member', 'active', '00000000-0000-4000-d702-000000000006');

-- Un WOD de la box X ; p_type 'none' = « Sans score » (reçoit un 'done').
CREATE FUNCTION pg_temp.wod(p_type text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.box_wods (id, box_id, title, wod_type, scheduled_date, is_published, score_type, leaderboard_enabled)
  VALUES (v, '00000000-0000-4000-b702-00000000000a', 'WOD 702', 'for-time', CURRENT_DATE, true,
          p_type, p_type IS DISTINCT FROM 'none');
  RETURN v;
END $$;

-- Score de box (nouveau WOD si p_wod est vide) ; rend le WOD.
CREATE FUNCTION pg_temp.score(q text, quand text, p_wod uuid DEFAULT NULL, p_type text DEFAULT 'time') RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := coalesce(p_wod, pg_temp.wod(CASE WHEN p_type = 'done' THEN 'none' END));
BEGIN
  INSERT INTO public.wod_scores (wod_id, member_id, box_id, score_type, score_value, submitted_at)
  VALUES (v, pg_temp.u(q), '00000000-0000-4000-b702-00000000000a', p_type,
          CASE WHEN p_type = 'done' THEN 1 ELSE 100 END, pg_temp.p(quand));
  RETURN v;
END $$;

-- « Réalisé » du Whiteboard ; rend le WOD.
CREATE FUNCTION pg_temp.fait(q text, quand text, p_wod uuid DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := coalesce(p_wod, pg_temp.wod());
BEGIN
  INSERT INTO public.wod_completions (wod_id, member_id, box_id, completed_at)
  VALUES (v, pg_temp.u(q), '00000000-0000-4000-b702-00000000000a', pg_temp.p(quand));
  RETURN v;
END $$;

-- WOD généré (et son score si quand n'est pas vide, completed_at NULL si p_sans_date).
CREATE FUNCTION pg_temp.genere(q text, quand text, p_sans_date boolean DEFAULT false) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.generated_wods (id, user_id, wod_name, wod_type, movements)
  VALUES (v, pg_temp.u(q), 'Généré 702', 'for-time', '[]');
  IF quand IS NOT NULL THEN
    INSERT INTO public.generated_wod_scores (wod_id, user_id, score_type, score_value, completed_at)
    VALUES (v, pg_temp.u(q), 'weight', 100, CASE WHEN p_sans_date THEN NULL ELSE pg_temp.p(quand) END);
  END IF;
  RETURN v;
END $$;

-- Séance de musculation (validée si quand n'est pas vide, brouillon sinon).
CREATE FUNCTION pg_temp.muscu(q text, p_source text, p_source_id uuid, quand text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.strength_sessions (id, user_id, source_type, source_id, status, validated_at, first_validated_at, max_load_kg)
  VALUES (v, pg_temp.u(q), p_source, coalesce(p_source_id, gen_random_uuid()),
          CASE WHEN quand IS NULL THEN 'draft' ELSE 'validated' END,
          pg_temp.p(quand), pg_temp.p(quand), CASE WHEN quand IS NOT NULL THEN 80 END);
  RETURN v;
END $$;

-- Nombre de séances de l'athlète, par lundi (heure de Paris) : 'AAAA-MM-JJ:n,…'.
CREATE FUNCTION pg_temp.semaines(q text) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(l || ':' || n, ',' ORDER BY l), '')
    FROM (SELECT date_trunc('week', faite_le AT TIME ZONE 'Europe/Paris')::date::text l, count(*) n
            FROM internal.seances_athlete(pg_temp.u(q)) GROUP BY 1) x
$$;

-- Exécute comme le vrai client (authenticated + auth.uid()), effet GARDÉ.
CREATE FUNCTION pg_temp.faire(p_qui text, p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text := 'OK'; r text;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', pg_temp.u(p_qui)::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('role', 'authenticated', true);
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

-- ── D0 · définitions figées ─────────────────────────────────────────────────
DO $$
DECLARE v text;
BEGIN
  PERFORM pg_temp.attendu('D0 badge_condition_met',
    md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), '')),
    '9142534657ec77de64b6ab22e3b182b1');

  SELECT string_agg(format('%s → %s', r, p.oid::regprocedure), ', ') INTO v
    FROM pg_proc p
   CROSS JOIN (VALUES ('public'), ('anon'), ('authenticated'), ('service_role')) AS x(r)
   WHERE p.oid IN ('internal.seuil_semaine_active(uuid)'::regprocedure, 'internal.seances_athlete(uuid)'::regprocedure,
                   'internal.plus_longue_serie_semaines(uuid)'::regprocedure, 'internal.award_session_badges(uuid)'::regprocedure,
                   'internal.attribuer_badges_seance()'::regprocedure)
     AND (CASE WHEN x.r = 'public' THEN EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                                               WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE')
               ELSE has_function_privilege(x.r, p.oid, 'EXECUTE') END);
  IF v IS NOT NULL THEN RAISE EXCEPTION 'D0 : fonction du lot exécutable : %', v; END IF;

  PERFORM pg_temp.attendu('D0 déclencheur SECURITY DEFINER',
    (SELECT prosecdef FROM pg_proc WHERE oid = 'internal.attribuer_badges_seance()'::regprocedure), true);
  PERFORM pg_temp.attendu('D0 calcul sans SECURITY DEFINER',
    (SELECT bool_or(prosecdef) FROM pg_proc WHERE oid IN ('internal.seuil_semaine_active(uuid)'::regprocedure,
      'internal.seances_athlete(uuid)'::regprocedure, 'internal.plus_longue_serie_semaines(uuid)'::regprocedure,
      'internal.award_session_badges(uuid)'::regprocedure)), false);

  SELECT string_agg(format('%s:%s', t.tgrelid::regclass, pg_get_triggerdef(t.oid)), E'\n' ORDER BY t.tgrelid::regclass::text) INTO v
    FROM pg_trigger t WHERE t.tgname = 'trg_badges_seance';
  PERFORM pg_temp.attendu('D0 déclencheurs', v, concat_ws(E'\n',
    'generated_wod_scores:CREATE TRIGGER trg_badges_seance AFTER INSERT OR UPDATE OF user_id, wod_id, completed_at ON public.generated_wod_scores FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance(''user_id'')',
    'strength_sessions:CREATE TRIGGER trg_badges_seance AFTER INSERT OR UPDATE OF validated_at, first_validated_at ON public.strength_sessions FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance(''user_id'')',
    'wod_completions:CREATE TRIGGER trg_badges_seance AFTER INSERT ON public.wod_completions FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance(''member_id'')',
    'wod_scores:CREATE TRIGGER trg_badges_seance AFTER INSERT OR UPDATE OF member_id, wod_id, submitted_at, score_type ON public.wod_scores FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance(''member_id'')'));
  RAISE NOTICE 'D0 OK';
END $$;

-- ── W1 · 2 séances : rien ; 3 séances : streak_1w (A, sans box → seuil 3) ──
DO $$
BEGIN
  PERFORM pg_temp.score('01', '2026-11-02 10:00');
  PERFORM pg_temp.score('01', '2026-11-04 10:00');
  PERFORM pg_temp.attendu('W1 deux séances', pg_temp.badges('01'), 'first_score');
  PERFORM pg_temp.attendu('W1 deux séances, série', pg_temp.serie('01'), 0);
  PERFORM pg_temp.score('01', '2026-11-06 10:00');
  PERFORM pg_temp.attendu('W1 trois séances', pg_temp.badges('01'), 'first_score,streak_1w');
  RAISE NOTICE 'W1 OK';
END $$;

-- ── W2 · 3 semaines consécutives → streak_3w ; trou → la série repart ──────
DO $$
BEGIN
  -- A : semaines du 09/11 et du 16/11 en plus de celle du 02/11.
  PERFORM pg_temp.score('01', d) FROM unnest(ARRAY['2026-11-09 10:00', '2026-11-10 10:00', '2026-11-11 10:00']) d;
  PERFORM pg_temp.attendu('W2 deux semaines', pg_temp.badges('01'), 'first_score,streak_1w');
  PERFORM pg_temp.score('01', d) FROM unnest(ARRAY['2026-11-16 10:00', '2026-11-17 10:00', '2026-11-18 10:00']) d;
  PERFORM pg_temp.attendu('W2 trois semaines', pg_temp.badges('01'), 'first_score,streak_1w,streak_3w');
  PERFORM pg_temp.attendu('W2 série A', pg_temp.serie('01'), 3);

  -- G : 02/11, 09/11, (16/11 vide), 23/11, 30/11 → plus longue série 2.
  PERFORM pg_temp.score('15', d) FROM unnest(ARRAY[
    '2026-11-02 10:00', '2026-11-03 10:00', '2026-11-04 10:00',
    '2026-11-09 10:00', '2026-11-10 10:00', '2026-11-11 10:00',
    '2026-11-23 10:00', '2026-11-24 10:00', '2026-11-25 10:00',
    '2026-11-30 10:00', '2026-12-01 10:00', '2026-12-02 10:00']) d;
  PERFORM pg_temp.attendu('W2 trou, série', pg_temp.serie('15'), 2);
  PERFORM pg_temp.attendu('W2 trou, badges', pg_temp.badges('15'), 'first_score,streak_1w');
  -- La semaine manquante comblée : 5 semaines d'affilée.
  PERFORM pg_temp.score('15', d) FROM unnest(ARRAY['2026-11-16 10:00', '2026-11-17 10:00', '2026-11-18 10:00']) d;
  PERFORM pg_temp.attendu('W2 trou comblé', pg_temp.serie('15'), 5);
  PERFORM pg_temp.attendu('W2 trou comblé, badges', pg_temp.badges('15'), 'first_score,streak_1w,streak_3w');
  RAISE NOTICE 'W2 OK';
END $$;

-- ── W3 · dimanche 23:30 / lundi 00:30, heure de Paris ───────────────────────
-- Chaque semaine n'est active qu'avec sa séance de la frontière : lu en UTC ou
-- dans le fuseau de la session, lundi 00:30 (hiver ; 01:30 l'été) passerait
-- dans la semaine d'avant, et la série tomberait à 1.
SET LOCAL timezone = 'America/New_York';
DO $$
BEGIN
  -- B, hiver (UTC+1) : semaines du 07/12 et du 14/12.
  PERFORM pg_temp.score('02', d) FROM unnest(ARRAY[
    '2026-12-08 10:00', '2026-12-09 10:00', '2026-12-13 23:30',
    '2026-12-14 00:30', '2026-12-15 10:00', '2026-12-16 10:00']) d;
  PERFORM pg_temp.attendu('W3 hiver', pg_temp.serie('02'), 2);
  -- 09 (sans formule), été (UTC+2) : semaines du 22/06 et du 29/06.
  PERFORM pg_temp.score('09', d) FROM unnest(ARRAY[
    '2026-06-23 10:00', '2026-06-24 10:00', '2026-06-28 23:30',
    '2026-06-29 01:30', '2026-06-30 10:00', '2026-07-01 10:00']) d;
  PERFORM pg_temp.attendu('W3 été', pg_temp.serie('09'), 2);
  RAISE NOTICE 'W3 OK';
END $$;
SET LOCAL timezone = 'UTC';

-- ── S1 · chaque source compte ; brouillon et score sans date non ────────────
DO $$
DECLARE v text;
BEGIN
  PERFORM pg_temp.score('03', '2026-11-02 10:00', NULL, 'done');                       -- wod_scores 'done'
  PERFORM pg_temp.genere('03', '2026-11-03 10:00');                                    -- generated_wod_scores
  PERFORM pg_temp.muscu('03', 'program', NULL, NULL);                                   -- brouillon : non
  PERFORM pg_temp.genere('03', '2026-11-04 08:00', true);                              -- completed_at NULL : non
  PERFORM pg_temp.attendu('S1 deux séances', pg_temp.semaines('03'), '2026-11-02:2');
  PERFORM pg_temp.attendu('S1 deux séances, badges', pg_temp.badges('03'), 'first_score');
  PERFORM pg_temp.muscu('03', 'program', NULL, '2026-11-04 10:00');                    -- strength_sessions validée
  PERFORM pg_temp.attendu('S1 trois séances', pg_temp.badges('03'), 'first_score,streak_1w');

  -- Une semaine de chaque source seule (09/11, 16/11, 23/11, 30/11) : 3 lignes de la même source.
  PERFORM pg_temp.score('03', d, NULL, 'done') FROM unnest(ARRAY['2026-11-09 10:00', '2026-11-10 10:00', '2026-11-11 10:00']) d;
  PERFORM pg_temp.genere('03', d) FROM unnest(ARRAY['2026-11-16 10:00', '2026-11-17 10:00', '2026-11-18 10:00']) d;
  PERFORM pg_temp.muscu('03', 'program', NULL, d) FROM unnest(ARRAY['2026-11-23 10:00', '2026-11-24 10:00', '2026-11-25 10:00']) d;
  PERFORM pg_temp.fait('03', d) FROM unnest(ARRAY['2026-11-30 10:00', '2026-12-01 10:00', '2026-12-02 10:00']) d;
  PERFORM pg_temp.attendu('S1 par source', pg_temp.semaines('03'),
    '2026-11-02:3,2026-11-09:3,2026-11-16:3,2026-11-23:3,2026-11-30:3');
  PERFORM pg_temp.attendu('S1 série', pg_temp.serie('03'), 5);
  PERFORM pg_temp.attendu('S1 badges', pg_temp.badges('03'), 'first_score,streak_1w,streak_3w');

  -- Familles : un 'program' validé est sa propre séance, le brouillon n'existe pas.
  SELECT string_agg(famille || ':' || n, ',' ORDER BY famille) INTO v
    FROM (SELECT famille, count(*) n FROM internal.seances_athlete(pg_temp.u('03')) GROUP BY 1) x;
  PERFORM pg_temp.attendu('S1 familles', v, 'box:7,genere:4,muscu:4');
  RAISE NOTICE 'S1 OK';
END $$;

-- ── S2 · dédoublonnage par WOD ──────────────────────────────────────────────
DO $$
DECLARE w uuid; g uuid;
BEGIN
  -- « Réalisé » lundi, score du même WOD mercredi : 1 séance, datée de lundi.
  w := pg_temp.fait('05', '2026-11-02 10:00');
  PERFORM pg_temp.score('05', '2026-11-04 10:00', w);
  -- Musculation du Whiteboard et sa ligne wod_scores : 1 séance.
  w := pg_temp.wod();
  PERFORM pg_temp.muscu('05', 'whiteboard', w, '2026-11-03 10:00');
  PERFORM pg_temp.score('05', '2026-11-03 10:00', w, 'weight');
  -- Musculation générée et son score : 1 séance.
  g := pg_temp.genere('05', NULL);
  PERFORM pg_temp.muscu('05', 'generated', g, '2026-11-05 10:00');
  INSERT INTO public.generated_wod_scores (wod_id, user_id, score_type, score_value, completed_at)
  VALUES (g, pg_temp.u('05'), 'weight', 100, pg_temp.p('2026-11-05 10:01'));
  PERFORM pg_temp.attendu('S2 trois séances, pas six', pg_temp.semaines('05'), '2026-11-02:3');
  PERFORM pg_temp.attendu('S2 date la plus ancienne',
    (SELECT min(faite_le) FROM internal.seances_athlete(pg_temp.u('05'))), pg_temp.p('2026-11-02 10:00'));

  -- La date la plus ancienne range la séance : « réalisé » dimanche, score lundi suivant.
  w := pg_temp.fait('05', '2026-11-08 22:00');
  PERFORM pg_temp.score('05', '2026-11-09 09:00', w);
  PERFORM pg_temp.attendu('S2 semaine de la première ligne', pg_temp.semaines('05'), '2026-11-02:4');
  RAISE NOTICE 'S2 OK';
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
  PERFORM pg_temp.attendu('T1 sans box', internal.seuil_semaine_active(pg_temp.u('01')), 3);

  -- Formule 1 : une séance par semaine, trois semaines → streak_3w.
  PERFORM pg_temp.score('06', d) FROM unnest(ARRAY['2026-11-02 10:00', '2026-11-09 10:00', '2026-11-16 10:00']) d;
  PERFORM pg_temp.attendu('T1 formule 1, badges', pg_temp.badges('06'), 'first_score,streak_1w,streak_3w');
  -- Formule 2 : une séance ne suffit pas, deux oui.
  PERFORM pg_temp.score('07', '2026-11-02 10:00');
  PERFORM pg_temp.attendu('T1 formule 2, une séance', pg_temp.badges('07'), 'first_score');
  PERFORM pg_temp.score('07', '2026-11-03 10:00');
  PERFORM pg_temp.attendu('T1 formule 2, deux séances', pg_temp.badges('07'), 'first_score,streak_1w');
  -- Formule 3 et illimitée : deux séances ne suffisent pas.
  PERFORM pg_temp.score('08', d) FROM unnest(ARRAY['2026-11-02 10:00', '2026-11-03 10:00']) d;
  PERFORM pg_temp.score('10', d) FROM unnest(ARRAY['2026-11-02 10:00', '2026-11-03 10:00']) d;
  PERFORM pg_temp.attendu('T1 formule 3, deux séances', pg_temp.badges('08'), 'first_score');
  PERFORM pg_temp.attendu('T1 illimitée, deux séances', pg_temp.badges('10'), 'first_score');
  RAISE NOTICE 'T1 OK';
END $$;

-- ── A1 · attribution automatique ────────────────────────────────────────────
DO $$
DECLARE w uuid; m uuid;
BEGIN
  -- 'done' et « réalisé » seuls : pas de first_score (règle de 20270162).
  PERFORM pg_temp.score('16', '2026-11-02 10:00', NULL, 'done');
  PERFORM pg_temp.fait('16', '2026-11-02 11:00');
  PERFORM pg_temp.attendu('A1 done et réalisé seuls', pg_temp.badges('16'), '');
  -- Brouillon de musculation puis validation par UPDATE : streak_1w à la validation.
  m := pg_temp.muscu('16', 'program', NULL, NULL);
  PERFORM pg_temp.attendu('A1 brouillon', pg_temp.badges('16'), '');
  UPDATE public.strength_sessions
     SET status = 'validated', validated_at = pg_temp.p('2026-11-03 10:00'),
         first_validated_at = pg_temp.p('2026-11-03 10:00'), max_load_kg = 80
   WHERE id = m;
  PERFORM pg_temp.attendu('A1 validée par UPDATE', pg_temp.badges('16'), 'streak_1w');
  -- Rappel : rien de neuf, aucun doublon.
  PERFORM pg_temp.attendu('A1 rappel', internal.award_session_badges(pg_temp.u('16')), '{}'::text[]);
  PERFORM pg_temp.attendu('A1 sans doublon',
    (SELECT count(*) FROM public.athlete_badges WHERE athlete_id = pg_temp.u('16')), 1::bigint);
  -- Un vrai score : first_score, une seule fois.
  PERFORM pg_temp.score('16', '2026-11-04 10:00');
  PERFORM pg_temp.attendu('A1 vrai score', pg_temp.badges('16'), 'first_score,streak_1w');
  -- Un score mis à jour (colonne écoutée) ne repose rien et ne double rien.
  UPDATE public.wod_scores SET submitted_at = submitted_at WHERE member_id = pg_temp.u('16');
  PERFORM pg_temp.attendu('A1 mise à jour, sans doublon',
    (SELECT count(*) FROM public.athlete_badges WHERE athlete_id = pg_temp.u('16')), 2::bigint);

  -- Client réel : F coche « réalisé » trois fois sous authenticated (policy de l'app).
  -- Même semaine que l'insertion du client (completed_at = now() par défaut).
  PERFORM pg_temp.fait('14', (now() AT TIME ZONE 'Europe/Paris')::text) FROM generate_series(1, 2);
  w := pg_temp.wod();
  PERFORM pg_temp.attendu('A1 client réel', pg_temp.faire('14', format(
    'INSERT INTO public.wod_completions (wod_id, member_id, box_id) VALUES (%L, %L, %L)',
    w, pg_temp.u('14'), '00000000-0000-4000-b702-00000000000a')), 'OK');
  PERFORM pg_temp.attendu('A1 client réel, badge', pg_temp.badges('14'), 'streak_1w');
  RAISE NOTICE 'A1 OK';
END $$;

-- ── A2 · échec simulé de l'attribution : le score passe ─────────────────────
SAVEPOINT a2;
CREATE OR REPLACE FUNCTION internal.award_session_badges(p_athlete uuid) RETURNS text[]
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  RAISE EXCEPTION 'panne simulée' USING ERRCODE = 'XX000';
END $$;
DO $$
BEGIN
  PERFORM pg_temp.score('13', '2026-11-02 10:00');
  PERFORM pg_temp.attendu('A2 score enregistré',
    (SELECT count(*) FROM public.wod_scores WHERE member_id = pg_temp.u('13')), 1::bigint);
  PERFORM pg_temp.attendu('A2 aucun badge', pg_temp.badges('13'), '');
  PERFORM pg_temp.attendu('A2 client réel', pg_temp.faire('13', format(
    'INSERT INTO public.wod_completions (wod_id, member_id, box_id) VALUES (%L, %L, %L)',
    pg_temp.wod(), pg_temp.u('13'), '00000000-0000-4000-b702-00000000000a')), 'OK');
  RAISE NOTICE 'A2 OK';
END $$;
ROLLBACK TO SAVEPOINT a2;

-- ── A3 · badge conservé ; C1 · claim_badge ──────────────────────────────────
INSERT INTO public.badges_catalog (badge_key, title, description, icon, category, sort_order)
SELECT k, k, k, '🏅', 'test', 0
  FROM unnest(ARRAY['first_score', 'streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w']) k
ON CONFLICT (badge_key) DO NOTHING;
DO $$
DECLARE w uuid;
BEGIN
  -- E : trois « réalisé » → streak_1w ; un décoché ensuite : badge conservé.
  w := pg_temp.fait('13', '2026-11-02 10:00');
  PERFORM pg_temp.fait('13', d) FROM unnest(ARRAY['2026-11-03 10:00', '2026-11-04 10:00']) d;
  PERFORM pg_temp.attendu('A3 trois réalisés', pg_temp.badges('13'), 'streak_1w');
  DELETE FROM public.wod_completions WHERE wod_id = w AND member_id = pg_temp.u('13');
  PERFORM pg_temp.attendu('A3 décoché, série', pg_temp.serie('13'), 0);
  PERFORM pg_temp.attendu('A3 décoché, badge conservé', pg_temp.badges('13'), 'streak_1w');
  -- Formule 1 de F passée à 3 : son streak_1w reste.
  UPDATE public.box_members SET plan_id = '00000000-0000-4000-d702-000000000003'
   WHERE member_id = pg_temp.u('06');
  PERFORM pg_temp.score('06', '2026-11-23 10:00');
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
  PERFORM pg_temp.attendu('R fonctions', (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'internal' AND p.proname IN ('seuil_semaine_active', 'seances_athlete', 'plus_longue_serie_semaines',
                                                     'award_session_badges', 'attribuer_badges_seance')), 0::bigint);
  PERFORM pg_temp.attendu('R badges conservés', pg_temp.badges('15'), 'first_score,streak_1w,streak_3w');
  PERFORM pg_temp.attendu('R streak de nouveau refusé', public.badge_condition_met(pg_temp.u('15'), 'streak_1w'), false);
  RAISE NOTICE 'R retour OK';
END $$;
\i supabase/migrations/20270177000000_badges_seances_serveur.sql
DO $$
BEGIN
  PERFORM pg_temp.attendu('R rejoué', pg_temp.serie('15'), 5);
  PERFORM pg_temp.attendu('R rejoué, condition', public.badge_condition_met(pg_temp.u('15'), 'streak_3w'), true);
  RAISE NOTICE 'R OK';
END $$;

ROLLBACK;
