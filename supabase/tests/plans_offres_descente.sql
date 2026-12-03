-- ═════════════════════════════════════════════════════════════════════════════
-- Offres : lecture serveur du plan et descente de plan (migration 20270169)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Gérant G (…000) propriétaire de toutes les box ; athlètes …001 à …080 ;
-- coachs …091 à …094 ; co-gérant …096 ; étranger …099. Box b(1..14) avec une
-- ligne d'abonnement en box ; box b(20) sans ligne.
--   D0  structure : déclencheur BEFORE INSERT OR UPDATE OF plan, ordre des
--       BEFORE de box_subscriptions, droits des fonctions ;
--   D1  toutes les box en box : aucune écriture refusée, rien ne change ;
--   D2  descente refusée pour chaque blocage pris seul, puis acceptée une fois
--       le blocage levé (mutation de la donnée) : 31 athlètes → coach,
--       71 → coach_plus, 1 coach ajouté → coach, 3 → coach_plus, co-gérant,
--       drop_in actif → coach_plus, subscription actif → coach, tournoi
--       bracket ouvert → coach_plus, tournoi simple ouvert → coach ;
--   D3  plusieurs blocages : le refus les liste tous ;
--   D4  existant qui tient : descente acceptée, la box sort de l'annuaire en
--       coach ; tournoi terminé ou archivé, code promo, comptoir : ne bloquent pas ;
--   D5  montée toujours acceptée, même box pleine ou au-delà ; plan inchangé
--       réécrit accepté ;
--   D6  INSERT d'une ligne en coach pour une box à 31 athlètes : refusé ;
--       en coach_plus : accepté ;
--   D7  get_box_plan_serveur et get_refus_changement_plan : contenu, rien
--       d'écrit, box inconnue ;
--   D8  droits : fonctions public fermées à anon et authenticated, internal
--       fermées ;
--   D9  mutation : déclencheur désactivé, la descente refusée passe ;
--   R1  retour arrière joué, objets retirés, la descente refusée passe.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Offres : lecture serveur et descente de plan (#482, lot 3b)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a489-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.b(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-b489-' || lpad(n::text, 12, '0'))::uuid $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM generate_series(0, 99) n;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(n), 'pd-' || n || '@test.invalid', 'pd_' || n FROM generate_series(0, 99) n;
INSERT INTO public.boxes (id, name, invite_code, owner_id)
SELECT pg_temp.b(n), 'Box descente ' || n, 'PD48' || n, pg_temp.u(0) FROM generate_series(1, 20) n;
INSERT INTO public.box_subscriptions (box_id, plan_tier, status)
SELECT pg_temp.b(n), 'complete', 'active' FROM generate_series(1, 14) n;
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(n), pg_temp.u(0), 'owner', 'active' FROM generate_series(1, 20) n;

-- Peuplement (plan box : rien n'est refusé).
CREATE FUNCTION pg_temp.athletes(p_box int, p_n int) RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.box_members (box_id, member_id, role, status)
  SELECT pg_temp.b(p_box), pg_temp.u(n), 'member', 'active' FROM generate_series(1, p_n) n $$;
CREATE FUNCTION pg_temp.coachs(p_box int, p_n int) RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.box_members (box_id, member_id, role, status)
  SELECT pg_temp.b(p_box), pg_temp.u(90 + n), 'coach', 'active' FROM generate_series(1, p_n) n $$;
CREATE FUNCTION pg_temp.formule(p_box int, p_type text) RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.membership_plans (box_id, name, plan_type, price_cents, credits, validity_days)
  VALUES (pg_temp.b(p_box), 'F ' || p_type, p_type, CASE p_type WHEN 'trial' THEN 0 ELSE 3000 END,
          CASE WHEN p_type = 'pack' THEN 10 END, CASE WHEN p_type IN ('pack', 'drop_in', 'trial') THEN 30 END) $$;
CREATE FUNCTION pg_temp.tournoi(p_box int, p_format text, p_status text DEFAULT 'open') RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.tournaments (name, level, format, box_id, created_by, status)
  VALUES ('T ' || p_format, 'rx', p_format, pg_temp.b(p_box), pg_temp.u(0), p_status) $$;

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
    IF p_sql ~* '^\s*select' THEN EXECUTE p_sql INTO v; ELSE EXECUTE p_sql; END IF;
    v := coalesce(v, 'OK');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v = PG_EXCEPTION_DETAIL;
    v := SQLSTATE || ': ' || SQLERRM || CASE WHEN v <> '' THEN ' | ' || v ELSE '' END;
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

-- Écrit le plan par la clé serveur (la route du Manager), rend OK ou le refus.
CREATE FUNCTION pg_temp.plan(p_box int, p_plan text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire('service', format('UPDATE public.box_subscriptions SET plan = %L WHERE box_id = %L', p_plan, pg_temp.b(p_box))) $$;
-- Codes des blocages du refus, dans l'ordre (athletes, coachs, cogerants, formules, tournois).
CREATE FUNCTION pg_temp.codes(p_box int, p_cible text) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(e->>'code', ',' ORDER BY o), '')
    FROM jsonb_array_elements(internal.refus_changement_plan(pg_temp.b(p_box), p_cible)->'blocages') WITH ORDINALITY AS x(e, o) $$;

-- ── D0 : structure et droits ─────────────────────────────────────────────────
DO $t$
DECLARE v text; f text;
BEGIN
  SELECT string_agg(tgname, ',' ORDER BY tgname) INTO v FROM pg_trigger
   WHERE tgrelid = 'public.box_subscriptions'::regclass AND NOT tgisinternal AND (tgtype & 2) = 2;
  IF v <> 'trg_box_subscriptions_plan_descente,trg_box_subscriptions_updated_at,trg_prevent_client_subscription_write' THEN
    RAISE EXCEPTION 'D0 : déclencheurs BEFORE de box_subscriptions inattendus : %', v;
  END IF;
  IF (SELECT pg_get_triggerdef(oid) FROM pg_trigger WHERE tgname = 'trg_box_subscriptions_plan_descente')
     NOT LIKE '%BEFORE INSERT OR UPDATE OF plan ON public.box_subscriptions FOR EACH ROW%' THEN
    RAISE EXCEPTION 'D0 : définition du déclencheur de descente inattendue';
  END IF;
  -- Les déclencheurs de 20270168 sont toujours là.
  IF (SELECT count(*) FROM pg_trigger WHERE tgname IN ('trg_box_subscriptions_plan_annuaire', 'trg_box_subscriptions_plan_annuaire_insert', 'trg_box_members_plan') AND tgenabled = 'O') <> 3 THEN
    RAISE EXCEPTION 'D0 : déclencheurs de 20270168 absents ou inactifs';
  END IF;
  FOREACH f IN ARRAY ARRAY['public.get_box_plan_serveur(uuid)', 'public.get_refus_changement_plan(uuid, text)',
                           'internal.refus_changement_plan(uuid, text)', 'internal.garder_descente_plan()'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'D0 : % exécutable par un client', f;
    END IF;
  END LOOP;
  IF NOT has_function_privilege('service_role', 'public.get_box_plan_serveur(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.get_refus_changement_plan(uuid, text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'D0 : fonctions serveur non exécutables par service_role';
  END IF;
END $t$;

-- ── D1 : toutes les box en box : rien n'est refusé, rien ne change ───────────
SELECT pg_temp.athletes(1, 75), pg_temp.coachs(1, 4), pg_temp.formule(1, 'drop_in'), pg_temp.tournoi(1, 'bracket');
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (pg_temp.b(1), pg_temp.u(96), 'owner', 'active');
DO $t$
BEGIN
  PERFORM pg_temp.attendre('D1 box → box', pg_temp.plan(1, 'box'), 'OK');
  PERFORM pg_temp.attendre('D1 autre colonne', pg_temp.faire('service', format(
    'UPDATE public.box_subscriptions SET status = ''active'', current_period_end = now() WHERE box_id = %L', pg_temp.b(1))), 'OK');
  PERFORM pg_temp.attendre('D1 nouvelle ligne en box', pg_temp.faire('service', format(
    'INSERT INTO public.box_subscriptions (box_id, plan_tier, status) VALUES (%L, ''trial'', ''trialing'')', pg_temp.b(15))), 'OK');
  IF internal.refus_changement_plan(pg_temp.b(1), 'box') IS NOT NULL THEN
    RAISE EXCEPTION 'D1 : un refus vers box';
  END IF;
  IF EXISTS (SELECT 1 FROM public.box_subscriptions WHERE plan <> 'box')
     OR EXISTS (SELECT 1 FROM public.boxes WHERE name LIKE 'Box descente %' AND NOT is_listed) THEN
    RAISE EXCEPTION 'D1 : un plan ou l''annuaire a changé';
  END IF;
END $t$;

-- ── D2 : chaque blocage pris seul, puis levé ─────────────────────────────────
SELECT pg_temp.athletes(2, 31);                                   -- 31 athlètes
SELECT pg_temp.athletes(3, 71);                                   -- 71 athlètes
SELECT pg_temp.coachs(4, 1);                                      -- 1 coach ajouté
SELECT pg_temp.coachs(5, 3);                                      -- 3 coachs ajoutés
INSERT INTO public.box_members (box_id, member_id, role, status)  -- un co-gérant
VALUES (pg_temp.b(6), pg_temp.u(96), 'owner', 'active');
SELECT pg_temp.formule(7, 'drop_in');                             -- drop_in actif
SELECT pg_temp.formule(8, 'subscription');                        -- subscription actif
SELECT pg_temp.tournoi(9, 'bracket');                             -- bracket ouvert
SELECT pg_temp.tournoi(10, 'simple');                             -- simple ouvert

DO $t$
BEGIN
  -- 31 athlètes → coach
  PERFORM pg_temp.attendre('D2 athlètes → coach', pg_temp.codes(2, 'coach'), 'athletes');
  PERFORM pg_temp.attendre('D2 athlètes → coach (écriture)', pg_temp.plan(2, 'coach'),
    '23514: PLAN_DESCENTE: L''existant de ta box dépasse le plan Coach : athletes. | %"compte": 31, "limite": 30%');
  UPDATE public.box_members SET status = 'inactive' WHERE box_id = pg_temp.b(2) AND member_id = pg_temp.u(31);
  PERFORM pg_temp.attendre('D2 athlètes levé', pg_temp.plan(2, 'coach'), 'OK');

  -- 71 athlètes → coach_plus
  PERFORM pg_temp.attendre('D2 athlètes → coach_plus', pg_temp.plan(3, 'coach_plus'), '23514: PLAN_DESCENTE:%"compte": 71, "limite": 70%');
  UPDATE public.box_members SET status = 'inactive' WHERE box_id = pg_temp.b(3) AND member_id = pg_temp.u(71);
  PERFORM pg_temp.attendre('D2 athlètes (70) levé', pg_temp.plan(3, 'coach_plus'), 'OK');

  -- 1 coach ajouté → coach (2 avec le gérant)
  PERFORM pg_temp.attendre('D2 coachs → coach', pg_temp.plan(4, 'coach'), '23514: PLAN_DESCENTE:%"code": "coachs", "compte": 2, "limite": 1%');
  PERFORM pg_temp.attendre('D2 coachs → coach (codes)', pg_temp.codes(4, 'coach'), 'coachs');
  UPDATE public.box_members SET status = 'inactive' WHERE box_id = pg_temp.b(4) AND role = 'coach';
  PERFORM pg_temp.attendre('D2 coachs levé', pg_temp.plan(4, 'coach'), 'OK');

  -- 3 coachs ajoutés → coach_plus (4 avec le gérant) ; 2 tiennent
  PERFORM pg_temp.attendre('D2 coachs → coach_plus', pg_temp.codes(5, 'coach_plus'), 'coachs');
  PERFORM pg_temp.attendre('D2 coachs → coach_plus (écriture)', pg_temp.plan(5, 'coach_plus'), '23514: PLAN_DESCENTE:%');
  UPDATE public.box_members SET status = 'inactive' WHERE box_id = pg_temp.b(5) AND member_id = pg_temp.u(93);
  PERFORM pg_temp.attendre('D2 coachs (3 gérant compris) levé', pg_temp.plan(5, 'coach_plus'), 'OK');

  -- co-gérant → coach_plus
  PERFORM pg_temp.attendre('D2 co-gérant → coach_plus', pg_temp.codes(6, 'coach_plus'), 'cogerants');
  PERFORM pg_temp.attendre('D2 co-gérant → coach_plus (écriture)', pg_temp.plan(6, 'coach_plus'), '23514: PLAN_DESCENTE:%');
  UPDATE public.box_members SET role = 'member' WHERE box_id = pg_temp.b(6) AND member_id = pg_temp.u(96);
  PERFORM pg_temp.attendre('D2 co-gérant levé', pg_temp.plan(6, 'coach_plus'), 'OK');

  -- drop_in actif → coach_plus
  PERFORM pg_temp.attendre('D2 drop_in → coach_plus', pg_temp.plan(7, 'coach_plus'), '23514: PLAN_DESCENTE:%"code": "formules"%"types": ["drop_in"]%');
  UPDATE public.membership_plans SET is_active = false WHERE box_id = pg_temp.b(7);
  PERFORM pg_temp.attendre('D2 drop_in levé', pg_temp.plan(7, 'coach_plus'), 'OK');

  -- subscription actif → coach
  PERFORM pg_temp.attendre('D2 subscription → coach', pg_temp.plan(8, 'coach'), '23514: PLAN_DESCENTE:%"types": ["subscription"]%');
  PERFORM pg_temp.attendre('D2 subscription → coach_plus (permis)', coalesce(pg_temp.codes(8, 'coach_plus'), ''), '');
  UPDATE public.membership_plans SET is_active = false WHERE box_id = pg_temp.b(8);
  PERFORM pg_temp.attendre('D2 subscription levé', pg_temp.plan(8, 'coach'), 'OK');

  -- bracket ouvert → coach_plus
  PERFORM pg_temp.attendre('D2 bracket → coach_plus', pg_temp.plan(9, 'coach_plus'), '23514: PLAN_DESCENTE:%"code": "tournois"%"formats": ["bracket"]%');
  -- Clôture comme la fait la clôture dédiée (drapeau attendu par garder_statut_format_tournoi).
  PERFORM set_config('athlex.cloture_tournoi', (SELECT id::text FROM public.tournaments WHERE box_id = pg_temp.b(9)), true);
  UPDATE public.tournaments SET status = 'completed' WHERE box_id = pg_temp.b(9);
  PERFORM set_config('athlex.cloture_tournoi', '', true);
  PERFORM pg_temp.attendre('D2 bracket terminé levé', pg_temp.plan(9, 'coach_plus'), 'OK');

  -- simple ouvert → coach ; permis en coach_plus
  PERFORM pg_temp.attendre('D2 simple → coach_plus (permis)', pg_temp.codes(10, 'coach_plus'), '');
  PERFORM pg_temp.attendre('D2 simple → coach', pg_temp.plan(10, 'coach'), '23514: PLAN_DESCENTE:%"formats": ["simple"]%');
  UPDATE public.tournaments SET status = 'active' WHERE box_id = pg_temp.b(10);
  PERFORM pg_temp.attendre('D2 simple en cours → coach', pg_temp.plan(10, 'coach'), '23514: PLAN_DESCENTE:%');
  UPDATE public.tournaments SET archived_at = now() WHERE box_id = pg_temp.b(10);
  PERFORM pg_temp.attendre('D2 simple archivé levé', pg_temp.plan(10, 'coach'), 'OK');
END $t$;

-- ── D3 : plusieurs blocages listés ───────────────────────────────────────────
SELECT pg_temp.athletes(11, 31), pg_temp.coachs(11, 1), pg_temp.formule(11, 'drop_in'), pg_temp.tournoi(11, 'bracket');
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (pg_temp.b(11), pg_temp.u(96), 'owner', 'active');
DO $t$
BEGIN
  PERFORM pg_temp.attendre('D3 tous les blocages', pg_temp.codes(11, 'coach'), 'athletes,coachs,cogerants,formules,tournois');
  PERFORM pg_temp.attendre('D3 écriture', pg_temp.plan(11, 'coach'),
    '23514: PLAN_DESCENTE: L''existant de ta box dépasse le plan Coach : athletes, coachs, cogerants, formules, tournois.%');
  PERFORM pg_temp.attendre('D3 vers coach_plus', pg_temp.codes(11, 'coach_plus'), 'cogerants,formules,tournois');
  IF (SELECT plan FROM public.box_subscriptions WHERE box_id = pg_temp.b(11)) <> 'box' THEN
    RAISE EXCEPTION 'D3 : le plan a changé malgré le refus';
  END IF;
END $t$;

-- ── D4 : l'existant tient ────────────────────────────────────────────────────
SELECT pg_temp.athletes(12, 30), pg_temp.tournoi(12, 'simple', 'completed'), pg_temp.tournoi(12, 'bracket', 'completed');
INSERT INTO public.membership_promo_codes (box_id, code, discount_type, percent_off, duration)
VALUES (pg_temp.b(12), 'PD12', 'percent', 10, 'once');
UPDATE public.box_members SET cash_access_until = current_date + 30 WHERE box_id = pg_temp.b(12) AND member_id = pg_temp.u(1);
DO $t$
BEGIN
  IF internal.refus_changement_plan(pg_temp.b(12), 'coach') IS NOT NULL THEN
    RAISE EXCEPTION 'D4 : refus inattendu : %', internal.refus_changement_plan(pg_temp.b(12), 'coach');
  END IF;
  PERFORM pg_temp.attendre('D4 descente acceptée', pg_temp.plan(12, 'coach'), 'OK');
  IF (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(12)) THEN
    RAISE EXCEPTION 'D4 : la box en coach est encore listée (déclencheur d''annuaire de 20270168)';
  END IF;
END $t$;

-- ── D5 : montée toujours acceptée ; plan inchangé accepté ────────────────────
DO $t$
BEGIN
  -- b(12) en coach, pleine (30), puis au-delà par la tolérance « déjà payé ».
  PERFORM pg_temp.attendre('D5 dépassement toléré', pg_temp.faire('service', format(
    'SELECT public.ecrire_adhesion_toleree(%L, %L, ''{}''::jsonb) IS NOT NULL', pg_temp.b(12), pg_temp.u(31))), 'true');
  PERFORM pg_temp.attendre('D5 plan inchangé réécrit', pg_temp.plan(12, 'coach'), 'OK');
  PERFORM pg_temp.attendre('D5 montée coach → coach_plus', pg_temp.plan(12, 'coach_plus'), 'OK');
  IF NOT (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(12)) THEN
    RAISE EXCEPTION 'D5 : la box remontée n''est pas relistée';
  END IF;
  -- b(3) en coach_plus, pleine (70) : montée en box.
  PERFORM pg_temp.attendre('D5 montée coach_plus → box', pg_temp.plan(3, 'box'), 'OK');
  -- b(2) en coach : saut direct vers box.
  PERFORM pg_temp.attendre('D5 montée coach → box', pg_temp.plan(2, 'box'), 'OK');
END $t$;

-- ── D6 : INSERT d'une ligne pour une box qui a déjà 31 athlètes ──────────────
SELECT pg_temp.athletes(20, 31);
DO $t$
BEGIN
  PERFORM pg_temp.attendre('D6 INSERT en coach', pg_temp.faire('service', format(
    'INSERT INTO public.box_subscriptions (box_id, plan_tier, status, plan) VALUES (%L, ''trial'', ''trialing'', ''coach'')', pg_temp.b(20))),
    '23514: PLAN_DESCENTE:%"plan_cible": "coach"%');
  PERFORM pg_temp.attendre('D6 INSERT en coach_plus', pg_temp.faire('service', format(
    'INSERT INTO public.box_subscriptions (box_id, plan_tier, status, plan) VALUES (%L, ''trial'', ''trialing'', ''coach_plus'')', pg_temp.b(20))), 'OK');
END $t$;

-- ── D7 : fonctions serveur ───────────────────────────────────────────────────
DO $t$
DECLARE v jsonb; n int;
BEGIN
  -- b(4) en coach, pleine à 30 athlètes.
  PERFORM pg_temp.athletes(4, 30);
  v := pg_temp.faire('service', format('SELECT public.get_box_plan_serveur(%L)::text', pg_temp.b(4)))::jsonb;
  IF v->>'plan' <> 'coach' OR (v->'usage'->>'athletes')::int <> 30 OR (v->'usage'->>'coachs')::int <> 1
     OR v->'droits'->>'max_athletes' <> '30' OR v->'refus_athlete'->>'code' <> 'PLAN_LIMITE'
     OR v->'refus_athlete'->>'plan_requis' <> 'coach_plus' THEN
    RAISE EXCEPTION 'D7 : lecture serveur inattendue : %', v;
  END IF;
  v := pg_temp.faire('service', format('SELECT public.get_box_plan_serveur(%L)::text', pg_temp.b(1)))::jsonb;
  IF v->>'plan' <> 'box' OR v ? 'refus_athlete' AND jsonb_typeof(v->'refus_athlete') <> 'null' THEN
    RAISE EXCEPTION 'D7 : box en box avec un refus : %', v;
  END IF;
  PERFORM pg_temp.attendre('D7 box inconnue', pg_temp.faire('service',
    'SELECT public.get_box_plan_serveur(''00000000-0000-4000-b489-999999999999'')::text'), 'P0002: BOX_INTROUVABLE%');
  -- Le refus d'un plan cible, sans rien écrire.
  SELECT count(*) INTO n FROM public.box_subscriptions WHERE plan <> 'box';
  PERFORM pg_temp.attendre('D7 refus lu', pg_temp.faire('service', format(
    'SELECT public.get_refus_changement_plan(%L, ''coach'')->>''code''', pg_temp.b(11))), 'PLAN_DESCENTE');
  IF public.get_refus_changement_plan(pg_temp.b(11), 'coach') IS DISTINCT FROM internal.refus_changement_plan(pg_temp.b(11), 'coach') THEN
    RAISE EXCEPTION 'D7 : la fonction public ne rend pas le refus interne';
  END IF;
  PERFORM pg_temp.attendre('D7 existant qui tient', pg_temp.faire('service', format(
    'SELECT coalesce(public.get_refus_changement_plan(%L, ''coach'')::text, ''null'')', pg_temp.b(9))), 'null');
  PERFORM pg_temp.attendre('D7 plan inconnu', pg_temp.faire('service', format(
    'SELECT public.get_refus_changement_plan(%L, ''gold'')::text', pg_temp.b(1))), '23514: PLAN_INCONNU%');
  IF (SELECT count(*) FROM public.box_subscriptions WHERE plan <> 'box') <> n
     OR (SELECT plan FROM public.box_subscriptions WHERE box_id = pg_temp.b(11)) <> 'box' THEN
    RAISE EXCEPTION 'D7 : la lecture du refus a écrit';
  END IF;
END $t$;

-- ── D8 : droits à l'usage ────────────────────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.attendre('D8 gérant → get_box_plan_serveur', pg_temp.faire('0', format(
    'SELECT public.get_box_plan_serveur(%L)::text', pg_temp.b(4))), '42501:%');
  PERFORM pg_temp.attendre('D8 anon → get_refus_changement_plan', pg_temp.faire('anon', format(
    'SELECT public.get_refus_changement_plan(%L, ''coach'')::text', pg_temp.b(4))), '42501:%');
  PERFORM pg_temp.attendre('D8 gérant → internal.refus_changement_plan', pg_temp.faire('0', format(
    'SELECT internal.refus_changement_plan(%L, ''coach'')::text', pg_temp.b(4))), '42501:%');
  PERFORM pg_temp.attendre('D8 gérant écrit le plan', pg_temp.faire('0', format(
    'UPDATE public.box_subscriptions SET plan = ''coach'' WHERE box_id = %L', pg_temp.b(1))), '42501:%');
END $t$;

-- ── D9 : mutation, le déclencheur désactivé ──────────────────────────────────
ALTER TABLE public.box_subscriptions DISABLE TRIGGER trg_box_subscriptions_plan_descente;
SELECT pg_temp.attendre('D9 descente sans garde', pg_temp.plan(11, 'coach'), 'OK');
ALTER TABLE public.box_subscriptions ENABLE TRIGGER trg_box_subscriptions_plan_descente;
UPDATE public.box_subscriptions SET plan = 'box' WHERE box_id = pg_temp.b(11);
SELECT pg_temp.attendre('D9 garde rétablie', pg_temp.plan(11, 'coach'), '23514: PLAN_DESCENTE:%');

-- ── R1 : retour arrière ──────────────────────────────────────────────────────
\i supabase/retours/20270169000000_plans_offres_descente.sql
DO $r$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_box_subscriptions_plan_descente')
     OR to_regprocedure('internal.refus_changement_plan(uuid, text)') IS NOT NULL
     OR to_regprocedure('internal.garder_descente_plan()') IS NOT NULL
     OR to_regprocedure('public.get_box_plan_serveur(uuid)') IS NOT NULL
     OR to_regprocedure('public.get_refus_changement_plan(uuid, text)') IS NOT NULL THEN
    RAISE EXCEPTION 'R1 : le retour arrière a laissé des objets';
  END IF;
  -- 20270168 intacte.
  IF (SELECT count(*) FROM pg_trigger WHERE tgname IN ('trg_box_subscriptions_plan_annuaire', 'trg_box_subscriptions_plan_annuaire_insert', 'trg_box_members_plan')) <> 3
     OR to_regprocedure('internal.refus_plan(uuid, text, text)') IS NULL THEN
    RAISE EXCEPTION 'R1 : le retour arrière a touché 20270168';
  END IF;
END $r$;
SELECT pg_temp.attendre('R1 descente sans garde', pg_temp.plan(11, 'coach'), 'OK');

\echo '    D0 à D9 et R1 : ok'
ROLLBACK;
