-- ═════════════════════════════════════════════════════════════════════════════
-- Codes promo réservés au gérant et au co-gérant (migration 20270171, #482)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Box B : gérant G (…00, owner_id, avec sa ligne owner), co-gérant C (…01),
-- coach K (…02), athlète M (…03). Box B2 : gérant E (…09), étranger à B.
-- Un code promo P existe dans B.
--   Q0  structure : une seule règle, empreinte figée (search_path de la prod),
--       droits de table et déclencheur trg_membership_promo_codes_plan inchangés ;
--   Q1  coach K : lecture vide, INSERT refusé (42501), UPDATE et DELETE sans
--       effet (0 ligne), P intact ;
--   Q2  athlète M, étranger E, anon : idem (anon : INSERT refusé par les droits) ;
--   Q3  gérant G et co-gérant C : lecture, INSERT, UPDATE, DELETE acceptés ;
--   Q4  clé serveur : lecture, INSERT, UPDATE, DELETE acceptés (routes du Manager) ;
--   Q5  le déclencheur de 20270168 agit toujours : B2 en coach, INSERT de son
--       gérant E refusé PLAN_LIMITE ;
--   Q6  mutation : règle de prod remise (retour arrière dans un point de
--       sauvegarde), le coach lit et écrit de nouveau ; annulé ;
--   R1  retour arrière : règle de prod à l'identique (empreinte 9d35004d…).
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Codes promo réservés au gérant et au co-gérant (#482)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a471-' || lpad(n::text, 12, '0'))::uuid $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM unnest(ARRAY[0, 1, 2, 3, 9]) n;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(n), 'pco-' || n || '@test.invalid', 'pco_' || n FROM unnest(ARRAY[0, 1, 2, 3, 9]) n;
INSERT INTO public.boxes (id, name, invite_code, owner_id) VALUES
  ('00000000-0000-4000-b471-000000000001', 'Box promo', 'PCO1', pg_temp.u(0)),
  ('00000000-0000-4000-b471-000000000002', 'Box promo 2', 'PCO2', pg_temp.u(9));
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES
  ('00000000-0000-4000-b471-000000000001', pg_temp.u(0), 'owner',  'active'),
  ('00000000-0000-4000-b471-000000000001', pg_temp.u(1), 'owner',  'active'),
  ('00000000-0000-4000-b471-000000000001', pg_temp.u(2), 'coach',  'active'),
  ('00000000-0000-4000-b471-000000000001', pg_temp.u(3), 'member', 'active'),
  ('00000000-0000-4000-b471-000000000002', pg_temp.u(9), 'owner',  'active');
INSERT INTO public.membership_promo_codes (id, box_id, code, discount_type, percent_off, duration)
VALUES ('00000000-0000-4000-c471-000000000001', '00000000-0000-4000-b471-000000000001', 'PROMO-P', 'percent', 10, 'once');

-- Exécute `p_sql` sous l'identité `p_qui` (numéro, « service » ou « anon ») ;
-- rend le résultat, ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.faire(p_qui text, p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text;
BEGIN
  IF p_qui IN ('service', 'anon') THEN
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', CASE p_qui WHEN 'service' THEN 'service_role' ELSE 'anon' END, true);
    PERFORM set_config('role', CASE p_qui WHEN 'service' THEN 'service_role' ELSE 'anon' END, true);
  ELSE
    PERFORM set_config('request.jwt.claim.sub', pg_temp.u(p_qui::int)::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('role', 'authenticated', true);
  END IF;
  BEGIN
    IF p_sql ~* '^\s*(select|with)' THEN EXECUTE p_sql INTO v; ELSE EXECUTE p_sql; END IF;
    v := coalesce(v, 'OK');
  EXCEPTION WHEN OTHERS THEN v := SQLSTATE || ': ' || SQLERRM;
  END;
  PERFORM set_config('role', 'none', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claim.role', '', true);
  RETURN v;
END $$;

CREATE FUNCTION pg_temp.attendre(p_cas text, p_obtenu text, p_attendu text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_obtenu IS NULL OR p_obtenu NOT LIKE p_attendu THEN
    RAISE EXCEPTION '% : attendu « % », obtenu « % »', p_cas, p_attendu, p_obtenu;
  END IF;
END $$;

-- Les quatre gestes : lecture (nombre de codes vus dans B), création,
-- modification et suppression de P (nombre de lignes touchées).
CREATE FUNCTION pg_temp.lire(p_qui text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, 'SELECT count(*)::text FROM public.membership_promo_codes WHERE box_id = ''00000000-0000-4000-b471-000000000001''') $$;
CREATE FUNCTION pg_temp.creer(p_qui text, p_code text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('INSERT INTO public.membership_promo_codes (box_id, code, discount_type, percent_off, duration)
    VALUES (''00000000-0000-4000-b471-000000000001'', %L, ''percent'', 15, ''once'')', p_code)) $$;
CREATE FUNCTION pg_temp.modifier(p_qui text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, 'WITH m AS (UPDATE public.membership_promo_codes SET is_active = NOT is_active
    WHERE id = ''00000000-0000-4000-c471-000000000001'' RETURNING 1) SELECT count(*)::text FROM m') $$;
CREATE FUNCTION pg_temp.supprimer(p_qui text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, 'WITH d AS (DELETE FROM public.membership_promo_codes
    WHERE id = ''00000000-0000-4000-c471-000000000001'' RETURNING 1) SELECT count(*)::text FROM d') $$;

-- Empreinte des règles, calculée comme en prod.
CREATE FUNCTION pg_temp.empreinte() RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text;
BEGIN
  PERFORM set_config('search_path', '"$user", public, extensions', true);
  SELECT md5(string_agg(concat_ws('|', polname, polcmd, polpermissive,
           (SELECT string_agg(CASE WHEN r = 0 THEN 'public' ELSE pg_get_userbyid(r) END, ',' ORDER BY 1) FROM unnest(polroles) r),
           pg_get_expr(polqual, polrelid), pg_get_expr(polwithcheck, polrelid)), E'\n' ORDER BY polname))
    INTO v FROM pg_policy WHERE polrelid = 'public.membership_promo_codes'::regclass;
  RETURN v;
END $$;

-- ── Q0 : structure ───────────────────────────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.attendre('Q0 empreinte des règles', pg_temp.empreinte(), '1c09aa47e099f36f4cc569a4ea63cb04');
  IF (SELECT count(*) FROM pg_policy WHERE polrelid = 'public.membership_promo_codes'::regclass) <> 1 THEN
    RAISE EXCEPTION 'Q0 : une seule règle attendue';
  END IF;
  IF has_table_privilege('anon', 'public.membership_promo_codes', 'INSERT')
     OR NOT has_table_privilege('authenticated', 'public.membership_promo_codes', 'INSERT,SELECT,UPDATE,DELETE')
     OR NOT has_table_privilege('service_role', 'public.membership_promo_codes', 'INSERT,SELECT,UPDATE,DELETE') THEN
    RAISE EXCEPTION 'Q0 : droits de table changés';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_membership_promo_codes_plan' AND tgenabled = 'O'
                  AND pg_get_triggerdef(oid) = 'CREATE TRIGGER trg_membership_promo_codes_plan BEFORE INSERT ON public.membership_promo_codes FOR EACH ROW EXECUTE FUNCTION internal.garder_plan_code_promo()') THEN
    RAISE EXCEPTION 'Q0 : trg_membership_promo_codes_plan absent ou modifié';
  END IF;
END $t$;

-- ── Q1 : coach ───────────────────────────────────────────────────────────────
-- ── Q2 : athlète, étranger, anon ─────────────────────────────────────────────
DO $t$
DECLARE q text;
BEGIN
  FOREACH q IN ARRAY ARRAY['2', '3', '9'] LOOP
    PERFORM pg_temp.attendre('lecture ' || q, pg_temp.lire(q), '0');
    PERFORM pg_temp.attendre('création ' || q, pg_temp.creer(q, 'X' || q), '42501: new row violates row-level security policy%');
    PERFORM pg_temp.attendre('modification ' || q, pg_temp.modifier(q), '0');
    PERFORM pg_temp.attendre('suppression ' || q, pg_temp.supprimer(q), '0');
  END LOOP;
  PERFORM pg_temp.attendre('lecture anon', pg_temp.lire('anon'), '0');
  PERFORM pg_temp.attendre('création anon', pg_temp.creer('anon', 'XA'), '42501: permission denied%');
  PERFORM pg_temp.attendre('modification anon', pg_temp.modifier('anon'), '42501: permission denied%');
  PERFORM pg_temp.attendre('suppression anon', pg_temp.supprimer('anon'), '42501: permission denied%');
  IF (SELECT count(*) FROM public.membership_promo_codes WHERE box_id = '00000000-0000-4000-b471-000000000001') <> 1
     OR NOT (SELECT is_active FROM public.membership_promo_codes WHERE id = '00000000-0000-4000-c471-000000000001') THEN
    RAISE EXCEPTION 'Q1/Q2 : le code P a bougé';
  END IF;
END $t$;

-- ── Q3 : gérant et co-gérant ─────────────────────────────────────────────────
DO $t$
DECLARE q text;
BEGIN
  FOREACH q IN ARRAY ARRAY['0', '1'] LOOP
    PERFORM pg_temp.attendre('lecture ' || q, pg_temp.lire(q), '1');
    PERFORM pg_temp.attendre('création ' || q, pg_temp.creer(q, 'G' || q), 'OK');
    PERFORM pg_temp.attendre('modification ' || q, pg_temp.modifier(q), '1');
    PERFORM pg_temp.faire('service', 'DELETE FROM public.membership_promo_codes WHERE code = ''G' || q || '''');
  END LOOP;
  PERFORM pg_temp.attendre('suppression co-gérant', pg_temp.supprimer('1'), '1');
  INSERT INTO public.membership_promo_codes (id, box_id, code, discount_type, percent_off, duration)
  VALUES ('00000000-0000-4000-c471-000000000001', '00000000-0000-4000-b471-000000000001', 'PROMO-P', 'percent', 10, 'once');
  PERFORM pg_temp.attendre('suppression gérant', pg_temp.supprimer('0'), '1');
  INSERT INTO public.membership_promo_codes (id, box_id, code, discount_type, percent_off, duration)
  VALUES ('00000000-0000-4000-c471-000000000001', '00000000-0000-4000-b471-000000000001', 'PROMO-P', 'percent', 10, 'once');
END $t$;

-- ── Q4 : clé serveur (routes du Manager) ─────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.attendre('lecture serveur', pg_temp.lire('service'), '1');
  PERFORM pg_temp.attendre('création serveur', pg_temp.creer('service', 'SRV'), 'OK');
  PERFORM pg_temp.attendre('modification serveur', pg_temp.modifier('service'), '1');
  PERFORM pg_temp.attendre('suppression serveur', pg_temp.supprimer('service'), '1');
  DELETE FROM public.membership_promo_codes WHERE code = 'SRV';
  INSERT INTO public.membership_promo_codes (id, box_id, code, discount_type, percent_off, duration)
  VALUES ('00000000-0000-4000-c471-000000000001', '00000000-0000-4000-b471-000000000001', 'PROMO-P', 'percent', 10, 'once');
END $t$;

-- ── Q5 : le déclencheur de 20270168 agit toujours ────────────────────────────
-- Sur B2, qui n'a que son gérant E (la garde de descente de 20270169 refuserait B).
INSERT INTO public.box_subscriptions (box_id, plan_tier, status, plan)
VALUES ('00000000-0000-4000-b471-000000000002', 'complete', 'active', 'coach');
SELECT pg_temp.attendre('Q5 gérant, box en coach', pg_temp.faire('9',
  'INSERT INTO public.membership_promo_codes (box_id, code, discount_type, percent_off, duration)
   VALUES (''00000000-0000-4000-b471-000000000002'', ''COACH'', ''percent'', 15, ''once'')'), '23514: PLAN_LIMITE:%');
DELETE FROM public.box_subscriptions WHERE box_id = '00000000-0000-4000-b471-000000000002';

-- ── Q6 : mutation, la règle de prod remise ───────────────────────────────────
SAVEPOINT mutation;
\i supabase/retours/20270171000000_promo_codes_owner.sql
DO $t$
BEGIN
  PERFORM pg_temp.attendre('Q6 lecture coach (règle de prod)', pg_temp.lire('2'), '1');
  PERFORM pg_temp.attendre('Q6 création coach (règle de prod)', pg_temp.creer('2', 'K'), 'OK');
  PERFORM pg_temp.attendre('Q6 suppression coach (règle de prod)', pg_temp.supprimer('2'), '1');
  PERFORM pg_temp.attendre('Q6 étranger toujours refusé', pg_temp.creer('9', 'E'), '42501:%');
END $t$;
ROLLBACK TO SAVEPOINT mutation;

-- ── R1 : retour arrière, la règle de prod à l'identique ──────────────────────
\i supabase/retours/20270171000000_promo_codes_owner.sql
DO $r$
BEGIN
  PERFORM pg_temp.attendre('R1 empreinte de prod', pg_temp.empreinte(), '9d35004d719e767e37872cd1cdf8a4bb');
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_membership_promo_codes_plan' AND tgenabled = 'O') THEN
    RAISE EXCEPTION 'R1 : le retour arrière a touché le déclencheur de 20270168';
  END IF;
END $r$;

\echo '    Q0 à Q6 et R1 : ok'
ROLLBACK;
