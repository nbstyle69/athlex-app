-- ═════════════════════════════════════════════════════════════════════════════
-- Offres Coach / Coach+ / Box : le plan et ses limites (migration 20270168)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Gérant G (…000) propriétaire des quatre box ; athlètes …001 à …090 ;
-- coachs …091 à …096 ; compte de démo …098 ; étranger …099.
--   BX (…b1) : aucune ligne d'abonnement (donc box) ;
--   BB (…b2) : ligne en plan box ;
--   BC (…b3) : passe en coach, 29 athlètes + 1 compte de démo + 1 inactif ;
--   BP (…b4) : passe en coach_plus, 69 athlètes.
--   P0  structure : colonne, déclencheurs, ordre sur box_members, droits ;
--   P1  plan box (avec ou sans ligne) : aucune écriture refusée (80 athlètes,
--       5 coachs, co-gérant, 4 types de formule, 4 formats, code promo,
--       comptoir, invitation à régler à la box) ;
--   P2  coach : 30e accepté, 31e refusé (clé serveur comprise) ; réactivation
--       refusée à la limite ; membre déjà actif réécrit ; démo non comptée ;
--       1er coach ajouté refusé (le gérant compte pour un coach) ; co-gérant refusé (gérant principal accepté) ; toute
--       formule, tout tournoi, code promo, comptoir refusés ; non listée ;
--   P3  coach_plus : 70 / 71 ; 2e coach ajouté accepté, 3e refusé (gérant compris) ; subscription acceptée,
--       drop_in / pack / trial refusés ; comptoir et invitation à régler à la
--       box refusés ; simple accepté, bracket / swiss / league_div refusés ;
--       listée ; box pleine : invitation refusée ;
--   P4  tolérance : sans drapeau la clé serveur est refusée ; avec
--       ecrire_adhesion_toleree, acceptée et journalisée ; un client qui pose
--       le drapeau lui-même reste refusé ;
--   P5  droits : plan et is_listed non écrits par les clients ; fonctions
--       internal fermées ; get_box_plan_droits (staff seul) ;
--   P6  mutations : chaque déclencheur désactivé, le geste refusé passe ;
--   R1  retour arrière : refusé tant qu'une box n'est pas en box, puis joué.
-- La concurrence (29 / 30) est dans plans_offres_concurrence.sql.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Offres Coach / Coach+ / Box (#482)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a482-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.b(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-b482-' || lpad(n::text, 12, '0'))::uuid $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM generate_series(0, 99) n;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(n), 'po-' || n || '@test.invalid', 'po_' || n FROM generate_series(0, 99) n;
INSERT INTO internal.demo_accounts (user_id) VALUES (pg_temp.u(98));
INSERT INTO public.boxes (id, name, invite_code, owner_id)
SELECT pg_temp.b(n), 'Box plan ' || n, 'PO48' || n, pg_temp.u(0) FROM generate_series(1, 4) n;
INSERT INTO public.box_subscriptions (box_id, plan_tier, status)
SELECT pg_temp.b(n), 'complete', 'active' FROM generate_series(2, 4) n;
-- Le gérant principal a sa ligne owner, comme en prod.
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(n), pg_temp.u(0), 'owner', 'active' FROM generate_series(1, 4) n;
-- BC : 29 athlètes, la démo, un inactif ; BP : 69 athlètes.
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(3), pg_temp.u(n), 'member', 'active' FROM generate_series(1, 29) n;
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES
  (pg_temp.b(3), pg_temp.u(98), 'member', 'active'),
  (pg_temp.b(3), pg_temp.u(50), 'member', 'inactive');
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(4), pg_temp.u(n), 'member', 'active' FROM generate_series(1, 69) n;

-- Exécute `p_sql` sous l'identité `p_qui` (numéro d'utilisateur, « service »
-- ou « anon ») ; rend le résultat, ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.faire(p_qui text, p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text;
BEGIN
  IF p_qui = 'service' THEN
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', 'service_role', true);
    PERFORM set_config('role', 'service_role', true);
  ELSIF p_qui = 'anon' THEN
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', 'anon', true);
    PERFORM set_config('role', 'anon', true);
  ELSE
    PERFORM set_config('request.jwt.claim.sub', pg_temp.u(p_qui::int)::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('role', 'authenticated', true);
  END IF;
  BEGIN
    IF p_sql ~* '^\s*select' THEN EXECUTE p_sql INTO v; ELSE EXECUTE p_sql; END IF;
    v := coalesce(v, 'OK');
  EXCEPTION WHEN OTHERS THEN v := SQLSTATE || ': ' || SQLERRM;
  END;
  PERFORM set_config('role', 'none', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('athlex.plan_tolerance', '', true);
  RETURN v;
END $$;

CREATE FUNCTION pg_temp.attendre(p_cas text, p_obtenu text, p_attendu text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_obtenu NOT LIKE p_attendu THEN
    RAISE EXCEPTION '% : attendu « % », obtenu « % »', p_cas, p_attendu, p_obtenu;
  END IF;
END $$;

-- Les gestes, paramétrés par box et identité.
CREATE FUNCTION pg_temp.athlete(p_qui text, p_box int, p_n int) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (%L, %L, ''member'', ''active'')',
                                     pg_temp.b(p_box), pg_temp.u(p_n))) $$;
CREATE FUNCTION pg_temp.role(p_qui text, p_box int, p_n int, p_role text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (%L, %L, %L, ''active'')
                                      ON CONFLICT (box_id, member_id) DO UPDATE SET role = EXCLUDED.role',
                                     pg_temp.b(p_box), pg_temp.u(p_n), p_role)) $$;
CREATE FUNCTION pg_temp.formule(p_qui text, p_box int, p_type text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('INSERT INTO public.membership_plans (box_id, name, plan_type, price_cents, credits, validity_days)
                                      VALUES (%L, %L, %L, %s, %s, %s)',
                                     pg_temp.b(p_box), 'F ' || p_type, p_type,
                                     CASE p_type WHEN 'trial' THEN 0 ELSE 3000 END,
                                     CASE WHEN p_type IN ('pack') THEN '10' ELSE 'NULL' END,
                                     CASE WHEN p_type IN ('pack', 'drop_in', 'trial') THEN '30' ELSE 'NULL' END)) $$;
CREATE FUNCTION pg_temp.tournoi(p_qui text, p_box int, p_format text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('INSERT INTO public.tournaments (name, level, format, box_id, created_by) VALUES (%L, ''rx'', %L, %L, %L)',
                                     'T ' || p_format, p_format, pg_temp.b(p_box), pg_temp.u(0))) $$;
CREATE FUNCTION pg_temp.promo(p_qui text, p_box int) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('INSERT INTO public.membership_promo_codes (box_id, code, discount_type, percent_off, duration)
                                      VALUES (%L, %L, ''percent'', 10, ''once'')', pg_temp.b(p_box), 'PO' || p_box || md5(random()::text))) $$;
CREATE FUNCTION pg_temp.comptoir(p_box int) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire('service', format('INSERT INTO public.box_cash_payments (box_id, member_id, plan_name, amount_cents, source)
                                          VALUES (%L, %L, ''Mensuel'', 3000, ''renewal'')', pg_temp.b(p_box), pg_temp.u(1))) $$;
CREATE FUNCTION pg_temp.invitation(p_qui text, p_box int, p_mode text, p_plan uuid, p_email text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('INSERT INTO public.box_invitations (box_id, email, plan_id, payment_mode, token_hash, expires_at, created_by)
                                      VALUES (%L, %L, %L, %L, md5(random()::text), now() + interval ''7 days'', %L)',
                                     pg_temp.b(p_box), p_email, p_plan, p_mode, pg_temp.u(0))) $$;

-- ── P0 : structure ───────────────────────────────────────────────────────────
DO $t$
DECLARE v text;
BEGIN
  IF (SELECT column_default FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'box_subscriptions' AND column_name = 'plan') <> '''box''::text'
     OR EXISTS (SELECT 1 FROM public.box_subscriptions WHERE plan <> 'box') THEN
    RAISE EXCEPTION 'P0 : box_subscriptions.plan absente, ou une ligne n''est pas en box';
  END IF;
  -- Ordre des déclencheurs BEFORE de box_members : le garde du plan passe en dernier.
  SELECT string_agg(tgname, ',' ORDER BY tgname) INTO v FROM pg_trigger
   WHERE tgrelid = 'public.box_members'::regclass AND NOT tgisinternal AND (tgtype & 2) = 2;
  IF v <> 'trg_box_members_entree_box,trg_box_members_garde_cogerant,trg_box_members_garde_facturation,trg_box_members_plan' THEN
    RAISE EXCEPTION 'P0 : déclencheurs BEFORE de box_members inattendus : %', v;
  END IF;
  IF (SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN (
        'trg_box_members_plan', 'trg_box_invitations_plan', 'trg_box_cash_payments_plan', 'trg_membership_plans_plan',
        'trg_tournaments_plan', 'trg_membership_promo_codes_plan', 'trg_boxes_garde_annuaire',
        'trg_box_subscriptions_plan_annuaire', 'trg_box_subscriptions_plan_annuaire_insert')) <> 9 THEN
    RAISE EXCEPTION 'P0 : déclencheurs du plan manquants';
  END IF;
  -- Le garde du plan d'abonnement existant couvre toutes les colonnes (sans liste).
  IF (SELECT tgattr::text FROM pg_trigger WHERE tgname = 'trg_prevent_client_subscription_write') <> '' THEN
    RAISE EXCEPTION 'P0 : trg_prevent_client_subscription_write a une liste de colonnes';
  END IF;
END $t$;

-- ── P1 : plan box, avec ou sans ligne : rien n'est refusé ────────────────────
DO $t$
DECLARE v text; t text; f text; b int;
BEGIN
  FOREACH b IN ARRAY ARRAY[1, 2] LOOP
    FOR n IN 1..80 LOOP
      PERFORM pg_temp.attendre('P1 athlète ' || n, pg_temp.athlete(CASE WHEN n % 2 = 0 THEN 'service' ELSE '0' END, b, n), 'OK');
    END LOOP;
    FOR n IN 91..95 LOOP
      PERFORM pg_temp.attendre('P1 coach', pg_temp.role('0', b, n, 'coach'), 'OK');
    END LOOP;
    PERFORM pg_temp.attendre('P1 co-gérant', pg_temp.role('0', b, 96, 'owner'), 'OK');
    FOREACH t IN ARRAY ARRAY['subscription', 'drop_in', 'pack'] LOOP
      PERFORM pg_temp.attendre('P1 formule ' || t, pg_temp.formule('0', b, t), 'OK');
    END LOOP;
    PERFORM pg_temp.attendre('P1 formule trial', pg_temp.formule('service', b, 'trial'), 'OK');
    FOREACH f IN ARRAY ARRAY['simple', 'bracket', 'swiss', 'league_div'] LOOP
      PERFORM pg_temp.attendre('P1 tournoi ' || f, pg_temp.tournoi('0', b, f), 'OK');
    END LOOP;
    PERFORM pg_temp.attendre('P1 code promo', pg_temp.promo('service', b), 'OK');
    PERFORM pg_temp.attendre('P1 comptoir', pg_temp.comptoir(b), 'OK');
    PERFORM pg_temp.attendre('P1 invitation box', pg_temp.invitation('service', b, 'box',
      (SELECT id FROM public.membership_plans WHERE box_id = pg_temp.b(b) AND plan_type = 'subscription'), 'p1-' || b || '@test.invalid'), 'OK');
  END LOOP;
  IF (SELECT count(*) FROM public.boxes WHERE id IN (pg_temp.b(1), pg_temp.b(2)) AND is_listed) <> 2 THEN
    RAISE EXCEPTION 'P1 : une box en plan box n''est pas listée';
  END IF;
END $t$;

-- Passage des plans (clé serveur) : BC en coach, BP en coach_plus.
SELECT pg_temp.attendre('passage BC', pg_temp.faire('service', format('UPDATE public.box_subscriptions SET plan = ''coach'' WHERE box_id = %L', pg_temp.b(3))), 'OK');
SELECT pg_temp.attendre('passage BP', pg_temp.faire('service', format('UPDATE public.box_subscriptions SET plan = ''coach_plus'' WHERE box_id = %L', pg_temp.b(4))), 'OK');

-- ── P2 : coach ───────────────────────────────────────────────────────────────
DO $t$
DECLARE t text; f text;
BEGIN
  IF (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(3)) THEN
    RAISE EXCEPTION 'P2 : box en plan coach encore listée';
  END IF;
  IF internal.athletes_actifs(pg_temp.b(3)) <> 29 THEN
    RAISE EXCEPTION 'P2 : 29 athlètes attendus (démo et inactif exclus), % comptés', internal.athletes_actifs(pg_temp.b(3));
  END IF;
  PERFORM pg_temp.attendre('P2 30e athlète', pg_temp.athlete('0', 3, 30), 'OK');
  PERFORM pg_temp.attendre('P2 31e athlète (gérant)', pg_temp.athlete('0', 3, 31), '23514: PLAN_LIMITE: Plan Coach : ta box compte déjà 30 athlètes actifs%');
  PERFORM pg_temp.attendre('P2 31e athlète (clé serveur)', pg_temp.athlete('service', 3, 31), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P2 réactivation à la limite',
    pg_temp.faire('0', format('SELECT public.reactivate_box_member(%L, %L)::text', pg_temp.b(3), pg_temp.u(50))), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P2 membre déjà actif réécrit',
    pg_temp.faire('service', format('UPDATE public.box_members SET status = ''active'', role = ''member'' WHERE box_id = %L AND member_id = %L', pg_temp.b(3), pg_temp.u(5))), 'OK');
  PERFORM pg_temp.attendre('P2 compte de démo réactivé',
    pg_temp.faire('service', format('UPDATE public.box_members SET status = ''inactive'' WHERE box_id = %L AND member_id = %L', pg_temp.b(3), pg_temp.u(98))), 'OK');
  PERFORM pg_temp.attendre('P2 compte de démo non compté',
    pg_temp.faire('service', format('UPDATE public.box_members SET status = ''active'' WHERE box_id = %L AND member_id = %L', pg_temp.b(3), pg_temp.u(98))), 'OK');
  PERFORM pg_temp.attendre('P2 1er coach ajouté', pg_temp.role('0', 3, 91, 'coach'), '23514: PLAN_LIMITE: Plan Coach : ta box compte déjà 1 coach(s), gérant compris%');
  PERFORM pg_temp.attendre('P2 1er coach ajouté (clé serveur)', pg_temp.role('service', 3, 91, 'coach'), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P2 plan requis (coach)', internal.refus_plan(pg_temp.b(3), 'coach')->>'plan_requis', 'coach_plus');
  PERFORM pg_temp.attendre('P2 athlète promu 2e coach', pg_temp.faire('0',
    format('UPDATE public.box_members SET role = ''coach'' WHERE box_id = %L AND member_id = %L', pg_temp.b(3), pg_temp.u(1))), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P2 co-gérant', pg_temp.role('0', 3, 96, 'owner'), '23514: PLAN_LIMITE: Plan Coach : les co-gérants%');
  PERFORM pg_temp.attendre('P2 ligne du gérant principal réécrite', pg_temp.faire('service',
    format('UPDATE public.box_members SET role = ''owner'', status = ''active'' WHERE box_id = %L AND member_id = %L', pg_temp.b(3), pg_temp.u(0))), 'OK');
  FOREACH t IN ARRAY ARRAY['subscription', 'drop_in', 'pack', 'trial'] LOOP
    PERFORM pg_temp.attendre('P2 formule ' || t, pg_temp.formule('0', 3, t), '23514: PLAN_LIMITE:%');
  END LOOP;
  PERFORM pg_temp.attendre('P2 formule inactive', pg_temp.faire('service', format(
    'INSERT INTO public.membership_plans (box_id, name, plan_type, price_cents, is_active) VALUES (%L, ''Archivée'', ''subscription'', 3000, false)', pg_temp.b(3))), 'OK');
  PERFORM pg_temp.attendre('P2 formule réactivée', pg_temp.faire('service', format(
    'UPDATE public.membership_plans SET is_active = true WHERE box_id = %L', pg_temp.b(3))), '23514: PLAN_LIMITE:%');
  FOREACH f IN ARRAY ARRAY['simple', 'bracket', 'swiss', 'league_div'] LOOP
    PERFORM pg_temp.attendre('P2 tournoi ' || f, pg_temp.tournoi('0', 3, f), '23514: PLAN_LIMITE:%');
  END LOOP;
  PERFORM pg_temp.attendre('P2 code promo', pg_temp.promo('service', 3), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P2 comptoir', pg_temp.comptoir(3), '23514: PLAN_LIMITE: Plan Coach : les ventes au comptoir%');
  PERFORM pg_temp.attendre('P2 invitation box pleine', pg_temp.invitation('service', 3, 'stripe', NULL, 'p2@test.invalid'), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P2 droits lus par le gérant',
    pg_temp.faire('0', format('SELECT (public.get_box_plan_droits(%L) - ''droits'')::text', pg_temp.b(3))),
    '{"plan": "coach", "usage": {"coachs": 1, "athletes": 30}}');
END $t$;

-- ── P3 : coach_plus ──────────────────────────────────────────────────────────
DO $t$
DECLARE t text; f text; v_sub uuid;
BEGIN
  IF NOT (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(4)) THEN
    RAISE EXCEPTION 'P3 : box en plan coach_plus non listée';
  END IF;
  PERFORM pg_temp.attendre('P3 formule subscription', pg_temp.formule('0', 4, 'subscription'), 'OK');
  FOREACH t IN ARRAY ARRAY['drop_in', 'pack', 'trial'] LOOP
    PERFORM pg_temp.attendre('P3 formule ' || t, pg_temp.formule('0', 4, t), '23514: PLAN_LIMITE: Plan Coach+ : les formules Drop-in%');
  END LOOP;
  SELECT id INTO v_sub FROM public.membership_plans WHERE box_id = pg_temp.b(4) AND plan_type = 'subscription';
  PERFORM pg_temp.attendre('P3 formule subscription → drop_in', pg_temp.faire('0', format(
    'UPDATE public.membership_plans SET plan_type = ''drop_in'', validity_days = 30 WHERE id = %L', v_sub)), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P3 formule réécrite', pg_temp.faire('0', format(
    'UPDATE public.membership_plans SET is_active = true, name = ''Mensuel'' WHERE id = %L', v_sub)), 'OK');
  PERFORM pg_temp.attendre('P3 comptoir', pg_temp.comptoir(4), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P3 invitation à régler à la box', pg_temp.invitation('service', 4, 'box', v_sub, 'p3a@test.invalid'), '23514: PLAN_LIMITE: Plan Coach+ : les ventes au comptoir%');
  PERFORM pg_temp.attendre('P3 invitation sans formule', pg_temp.invitation('service', 4, 'box', NULL, 'p3b@test.invalid'), 'OK');
  PERFORM pg_temp.attendre('P3 invitation Stripe', pg_temp.invitation('0', 4, 'stripe', v_sub, 'p3c@test.invalid'), 'OK');
  PERFORM pg_temp.attendre('P3 tournoi simple', pg_temp.tournoi('0', 4, 'simple'), 'OK');
  FOREACH f IN ARRAY ARRAY['bracket', 'swiss', 'league_div'] LOOP
    PERFORM pg_temp.attendre('P3 tournoi ' || f, pg_temp.tournoi('0', 4, f), '23514: PLAN_LIMITE: Plan Coach+ : ce format%');
  END LOOP;
  PERFORM pg_temp.attendre('P3 tournoi simple → bracket', pg_temp.faire('0', format(
    'UPDATE public.tournaments SET format = ''bracket'' WHERE box_id = %L', pg_temp.b(4))), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P3 code promo', pg_temp.promo('service', 4), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P3 droits avant les coachs',
    pg_temp.faire('0', format('SELECT (public.get_box_plan_droits(%L)->''usage''->>''coachs'') || ''/'' || (public.get_box_plan_droits(%L)->''droits''->>''max_coachs'')', pg_temp.b(4), pg_temp.b(4))), '1/3');
  FOR n IN 91..92 LOOP
    PERFORM pg_temp.attendre('P3 coach ajouté ' || n, pg_temp.role('0', 4, n, 'coach'), 'OK');
  END LOOP;
  PERFORM pg_temp.attendre('P3 3e coach ajouté', pg_temp.role('0', 4, 93, 'coach'), '23514: PLAN_LIMITE: Plan Coach+ : ta box compte déjà 3 coach(s), gérant compris%');
  PERFORM pg_temp.attendre('P3 plan requis (coach)', internal.refus_plan(pg_temp.b(4), 'coach')->>'plan_requis', 'box');
  -- Un coach déjà actif réécrit ne prend pas de place.
  PERFORM pg_temp.attendre('P3 coach réécrit', pg_temp.faire('0', format(
    'UPDATE public.box_members SET role = ''coach'', status = ''active'' WHERE box_id = %L AND member_id = %L', pg_temp.b(4), pg_temp.u(91))), 'OK');
  PERFORM pg_temp.attendre('P3 co-gérant', pg_temp.role('0', 4, 96, 'owner'), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P3 70e athlète', pg_temp.athlete('0', 4, 70), 'OK');
  PERFORM pg_temp.attendre('P3 71e athlète', pg_temp.athlete('service', 4, 71), '23514: PLAN_LIMITE: Plan Coach+ : ta box compte déjà 70%');
  PERFORM pg_temp.attendre('P3 invitation box pleine', pg_temp.invitation('service', 4, 'stripe', v_sub, 'p3d@test.invalid'), '23514: PLAN_LIMITE:%');
  -- Le refus porte le plan requis, en clair pour le Manager.
  PERFORM pg_temp.attendre('P3 plan requis', internal.refus_plan(pg_temp.b(4), 'athlete')->>'plan_requis', 'box');
  PERFORM pg_temp.attendre('P3 plan requis (coach)', internal.refus_plan(pg_temp.b(3), 'athlete')->>'plan_requis', 'coach_plus');
END $t$;

-- ── P4 : tolérance « déjà payé » ─────────────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.attendre('P4 sans drapeau', pg_temp.athlete('service', 3, 32), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P4 client qui pose le drapeau', pg_temp.faire('0', format(
    'INSERT INTO public.box_members (box_id, member_id) SELECT %L, %L FROM (SELECT set_config(''athlex.plan_tolerance'', %L, true)) s',
    pg_temp.b(3), pg_temp.u(32), pg_temp.b(3))), '23514: PLAN_LIMITE:%');
  PERFORM pg_temp.attendre('P4 client sans droit sur la fonction', pg_temp.faire('0', format(
    'SELECT public.ecrire_adhesion_toleree(%L, %L, ''{}''::jsonb)::text', pg_temp.b(3), pg_temp.u(32))), '42501:%');
  PERFORM pg_temp.attendre('P4 colonne refusée', pg_temp.faire('service', format(
    'SELECT public.ecrire_adhesion_toleree(%L, %L, ''{"box_id": null}''::jsonb)::text', pg_temp.b(3), pg_temp.u(32))), '23514: ADHESION_TOLEREE_INVALIDE%');
  PERFORM pg_temp.attendre('P4 rôle coach refusé', pg_temp.faire('service', format(
    'SELECT public.ecrire_adhesion_toleree(%L, %L, ''{"role": "coach"}''::jsonb)::text', pg_temp.b(3), pg_temp.u(32))), '23514: ADHESION_TOLEREE_INVALIDE%');
  PERFORM pg_temp.attendre('P4 avec la tolérance (insertion)', pg_temp.faire('service', format(
    'SELECT public.ecrire_adhesion_toleree(%L, %L, ''{"subscription_status": "active", "stripe_subscription_id": "sub_test"}''::jsonb, ''webhook'') IS NOT NULL',
    pg_temp.b(3), pg_temp.u(32))), 'true');
  PERFORM pg_temp.attendre('P4 avec la tolérance (réactivation)', pg_temp.faire('service', format(
    'SELECT public.ecrire_adhesion_toleree(%L, %L, ''{"status": "active"}''::jsonb, ''webhook'') IS NOT NULL',
    pg_temp.b(3), pg_temp.u(50))), 'true');
  IF (SELECT count(*) FROM internal.plan_depassements WHERE box_id = pg_temp.b(3) AND contexte = 'webhook' AND limite = 30) <> 2
     OR (SELECT stripe_subscription_id FROM public.box_members WHERE box_id = pg_temp.b(3) AND member_id = pg_temp.u(32)) <> 'sub_test' THEN
    RAISE EXCEPTION 'P4 : dépassements non journalisés ou ligne non écrite';
  END IF;
  -- Le drapeau ne survit pas à l'écriture tolérée.
  PERFORM pg_temp.attendre('P4 drapeau retombé', pg_temp.faire('service', format(
    'INSERT INTO public.box_members (box_id, member_id) SELECT %L, %L FROM (SELECT public.ecrire_adhesion_toleree(%L, %L, ''{}''::jsonb)) s',
    pg_temp.b(3), pg_temp.u(33), pg_temp.b(3), pg_temp.u(32))), '23514: PLAN_LIMITE:%');
END $t$;

-- ── P5 : droits ──────────────────────────────────────────────────────────────
DO $t$
DECLARE f text;
BEGIN
  PERFORM pg_temp.attendre('P5 plan écrit par le gérant', pg_temp.faire('0', format(
    'UPDATE public.box_subscriptions SET plan = ''box'' WHERE box_id = %L', pg_temp.b(3))), '42501:%');
  PERFORM pg_temp.attendre('P5 plan écrit par anon', pg_temp.faire('anon', format(
    'UPDATE public.box_subscriptions SET plan = ''box'' WHERE box_id = %L', pg_temp.b(3))), '42501:%');
  PERFORM pg_temp.attendre('P5 is_listed écrit par le gérant', pg_temp.faire('0', format(
    'UPDATE public.boxes SET is_listed = true WHERE id = %L', pg_temp.b(3))), '42501: BOX_ANNUAIRE_RESERVE%');
  PERFORM pg_temp.attendre('P5 autre colonne de boxes libre', pg_temp.faire('0', format(
    'UPDATE public.boxes SET tagline = ''ok'' WHERE id = %L', pg_temp.b(3))), 'OK');
  PERFORM pg_temp.attendre('P5 is_listed écrit par le serveur', pg_temp.faire('service', format(
    'UPDATE public.boxes SET is_listed = false WHERE id = %L', pg_temp.b(1))), 'OK');
  UPDATE public.boxes SET is_listed = true WHERE id = pg_temp.b(1);
  FOREACH f IN ARRAY ARRAY['internal.plan_de_box(uuid)', 'internal.plan_droits(text)', 'internal.athletes_actifs(uuid)',
                           'internal.coachs_actifs(uuid)', 'internal.refus_plan(uuid, text, text)', 'internal.lever_refus_plan(jsonb)'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'P5 : % exécutable par un client', f;
    END IF;
  END LOOP;
  PERFORM pg_temp.attendre('P5 internal appelée par un client', pg_temp.faire('0', format(
    'SELECT internal.plan_de_box(%L)', pg_temp.b(3))), '42501:%');
  PERFORM pg_temp.attendre('P5 journal lu par un client', pg_temp.faire('0', 'SELECT count(*)::text FROM internal.plan_depassements'), '42501:%');
  PERFORM pg_temp.attendre('P5 droits lus par un coach', pg_temp.faire('91', format(
    'SELECT public.get_box_plan_droits(%L)->>''plan''', pg_temp.b(4))), 'coach_plus');
  PERFORM pg_temp.attendre('P5 droits lus par le co-gérant', pg_temp.faire('96', format(
    'SELECT public.get_box_plan_droits(%L)->>''plan''', pg_temp.b(1))), 'box');
  PERFORM pg_temp.attendre('P5 droits lus par un athlète', pg_temp.faire('1', format(
    'SELECT public.get_box_plan_droits(%L)::text', pg_temp.b(4))), '42501: FORBIDDEN%');
  PERFORM pg_temp.attendre('P5 droits lus par un étranger', pg_temp.faire('99', format(
    'SELECT public.get_box_plan_droits(%L)::text', pg_temp.b(4))), '42501: FORBIDDEN%');
  PERFORM pg_temp.attendre('P5 droits lus par anon', pg_temp.faire('anon', format(
    'SELECT public.get_box_plan_droits(%L)::text', pg_temp.b(4))), '42501:%');
END $t$;

-- ── P6 : mutations (chaque refus vient bien de son déclencheur) ──────────────
ALTER TABLE public.box_members DISABLE TRIGGER trg_box_members_plan;
SELECT pg_temp.attendre('P6 athlète sans garde', pg_temp.athlete('service', 4, 71), 'OK');
SELECT pg_temp.attendre('P6 coach sans garde (coach_plus, 3e ajouté)', pg_temp.role('0', 4, 93, 'coach'), 'OK');
SELECT pg_temp.attendre('P6 coach sans garde (coach, 1er ajouté)', pg_temp.role('0', 3, 91, 'coach'), 'OK');
SELECT pg_temp.attendre('P6 co-gérant sans garde', pg_temp.role('0', 3, 96, 'owner'), 'OK');
ALTER TABLE public.box_members ENABLE TRIGGER trg_box_members_plan;
ALTER TABLE public.box_invitations DISABLE TRIGGER trg_box_invitations_plan;
SELECT pg_temp.attendre('P6 invitation sans garde', pg_temp.invitation('service', 4, 'box',
  (SELECT id FROM public.membership_plans WHERE box_id = pg_temp.b(4) AND plan_type = 'subscription'), 'p6@test.invalid'), 'OK');
ALTER TABLE public.box_invitations ENABLE TRIGGER trg_box_invitations_plan;
ALTER TABLE public.box_cash_payments DISABLE TRIGGER trg_box_cash_payments_plan;
SELECT pg_temp.attendre('P6 comptoir sans garde', pg_temp.comptoir(3), 'OK');
ALTER TABLE public.box_cash_payments ENABLE TRIGGER trg_box_cash_payments_plan;
ALTER TABLE public.membership_plans DISABLE TRIGGER trg_membership_plans_plan;
SELECT pg_temp.attendre('P6 formule sans garde', pg_temp.formule('0', 4, 'drop_in'), 'OK');
ALTER TABLE public.membership_plans ENABLE TRIGGER trg_membership_plans_plan;
ALTER TABLE public.tournaments DISABLE TRIGGER trg_tournaments_plan;
SELECT pg_temp.attendre('P6 tournoi sans garde', pg_temp.tournoi('0', 4, 'swiss'), 'OK');
ALTER TABLE public.tournaments ENABLE TRIGGER trg_tournaments_plan;
ALTER TABLE public.membership_promo_codes DISABLE TRIGGER trg_membership_promo_codes_plan;
SELECT pg_temp.attendre('P6 code promo sans garde', pg_temp.promo('service', 3), 'OK');
ALTER TABLE public.membership_promo_codes ENABLE TRIGGER trg_membership_promo_codes_plan;
ALTER TABLE public.boxes DISABLE TRIGGER trg_boxes_garde_annuaire;
SELECT pg_temp.attendre('P6 is_listed sans garde', pg_temp.faire('0', format(
  'UPDATE public.boxes SET is_listed = true WHERE id = %L', pg_temp.b(3))), 'OK');
ALTER TABLE public.boxes ENABLE TRIGGER trg_boxes_garde_annuaire;
-- Les box b(2) et b(3) sont surchargées par les mutations ci-dessus : la garde de
-- descente de 20270169 (lot 3b, testée dans plans_offres_descente.sql) refuserait
-- leur passage en coach. Elle est suspendue le temps des contrôles d'annuaire.
ALTER TABLE public.box_subscriptions DISABLE TRIGGER trg_box_subscriptions_plan_descente;
ALTER TABLE public.box_subscriptions DISABLE TRIGGER trg_box_subscriptions_plan_annuaire;
UPDATE public.box_subscriptions SET plan = 'box' WHERE box_id = pg_temp.b(3);
DO $t$
BEGIN
  IF (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(3)) IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'P6 : is_listed devait rester tel quel sans le déclencheur d''annuaire';
  END IF;
END $t$;
ALTER TABLE public.box_subscriptions ENABLE TRIGGER trg_box_subscriptions_plan_annuaire;
UPDATE public.box_subscriptions SET plan = 'coach' WHERE box_id = pg_temp.b(3);
DO $t$
BEGIN
  IF (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(3)) THEN
    RAISE EXCEPTION 'P6 : le déclencheur d''annuaire n''a pas retiré la box';
  END IF;
END $t$;
-- Une nouvelle ligne en coach retire aussi la box de l'annuaire ; une ligne box ne touche rien.
DELETE FROM public.box_subscriptions WHERE box_id = pg_temp.b(2);
INSERT INTO public.box_subscriptions (box_id, plan_tier, status, plan) VALUES (pg_temp.b(2), 'trial', 'trialing', 'coach');
UPDATE public.boxes SET is_listed = false WHERE id = pg_temp.b(1);
INSERT INTO public.box_subscriptions (box_id, plan_tier, status) VALUES (pg_temp.b(1), 'trial', 'trialing');
DO $t$
BEGIN
  IF (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(2))
     OR (SELECT is_listed FROM public.boxes WHERE id = pg_temp.b(1)) THEN
    RAISE EXCEPTION 'P6 : insertion d''une ligne : annuaire inattendu';
  END IF;
END $t$;
ALTER TABLE public.box_subscriptions ENABLE TRIGGER trg_box_subscriptions_plan_descente;

-- ── R1 : retour arrière ──────────────────────────────────────────────────────
SAVEPOINT avant_retour;
\set ON_ERROR_STOP off
\echo '    (R1 : le refus attendu du retour arrière suit)'
\i supabase/retours/20270168000000_plans_offres.sql
\set ON_ERROR_STOP on
\if :ERROR
ROLLBACK TO SAVEPOINT avant_retour;
\else
\echo 'R1 : le retour arrière a agi alors que des box ne sont pas en box'
SELECT 1 / 0;
\endif

UPDATE public.box_subscriptions SET plan = 'box';
DELETE FROM internal.plan_depassements;
-- 20270182 (#684) pose des déclencheurs sur les gardes de 20270168, et 20270169
-- (lot 3b) dépend de box_subscriptions.plan : leurs retours passent d'abord
-- (ordre inverse des migrations).
\i supabase/retours/20270182000000_plan_promo_invitations_modification.sql
\i supabase/retours/20270169000000_plans_offres_descente.sql
\i supabase/retours/20270168000000_plans_offres.sql

DO $r$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'box_subscriptions' AND column_name = 'plan')
     OR to_regclass('internal.plan_depassements') IS NOT NULL
     OR to_regprocedure('public.get_box_plan_droits(uuid)') IS NOT NULL
     OR EXISTS (SELECT 1 FROM pg_trigger WHERE NOT tgisinternal AND tgname IN (
                  'trg_box_members_plan', 'trg_box_invitations_plan', 'trg_box_cash_payments_plan', 'trg_membership_plans_plan',
                  'trg_tournaments_plan', 'trg_membership_promo_codes_plan', 'trg_boxes_garde_annuaire',
                  'trg_box_subscriptions_plan_annuaire', 'trg_box_subscriptions_plan_annuaire_insert')) THEN
    RAISE EXCEPTION 'R1 : le retour arrière a laissé des objets';
  END IF;
END $r$;
-- Après retour : les gestes refusés passent de nouveau (comportement d'avant).
SELECT pg_temp.attendre('R1 athlète', pg_temp.athlete('service', 3, 40), 'OK');
SELECT pg_temp.attendre('R1 tournoi', pg_temp.tournoi('0', 3, 'bracket'), 'OK');

\echo '    P0 à P6 et R1 : ok'
ROLLBACK;
