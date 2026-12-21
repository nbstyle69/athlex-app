-- ═════════════════════════════════════════════════════════════════════════════
-- Réclamation d'un droit déjà payé tolérante à la limite du plan
-- (migration 20270181, nbstyle69/athlex-app#664)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Gérant G (…000) ; athlètes …001 à …030 ; acheteurs …041 à …045.
--   BC (…b1) : plan coach, 30 athlètes actifs (box pleine) ;
--   BS (…b2) : plan coach, 10 athlètes actifs (sous la limite) ;
--   BX (…b3) : plan box (aucune limite), un coach inactif.
--   C0  structure : définition figée (md5), ecrire_adhesion_toleree inchangée,
--       droits EXECUTE (service_role seul) ;
--   C1  box pleine, acheteur sans compte : la création du profil réclame le
--       droit, adhésion active, droit marqué réclamé, dépassement journalisé
--       (contexte « reclamation », limite 30, usage 30) ;
--   C2  box pleine, membre inactif existant : réclamation par la clé serveur,
--       ligne réactivée (pas de doublon), dépassement journalisé ;
--   C3  box pleine, adhésion ordinaire (non payée) : refusée PLAN_LIMITE,
--       clé serveur comprise, rien de journalisé ;
--   C4  sous la limite : écriture ordinaire, rien de journalisé ;
--   C5  ligne existante d'un coach : son rôle est gardé ;
--   C6  un client (authenticated, anon) ne peut pas appeler la réclamation ;
--   R   retour arrière : définition de prod remise (md5), et la création du
--       compte box pleine est de nouveau refusée.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Réclamation d''un droit payé, box pleine (#664)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a664-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.b(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-b664-' || lpad(n::text, 12, '0'))::uuid $$;

-- Exécute `p_sql` sous l'identité `p_qui` (« service », « anon » ou un
-- numéro d'utilisateur) ; rend le résultat, ou « SQLSTATE: message ».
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
  RETURN v;
END $$;

CREATE FUNCTION pg_temp.attendre(p_cas text, p_obtenu text, p_attendu text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_obtenu IS NULL OR p_obtenu NOT LIKE p_attendu THEN
    RAISE EXCEPTION '% : attendu « % », obtenu « % »', p_cas, p_attendu, p_obtenu;
  END IF;
END $$;

-- Création d'un compte comme à l'inscription (le profil est écrit par le
-- serveur, sans rôle client) ; rend « OK » ou l'erreur.
CREATE FUNCTION pg_temp.compte(p_n int) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO auth.users (id) VALUES (pg_temp.u(p_n));
  INSERT INTO public.profiles (id, email, username)
  VALUES (pg_temp.u(p_n), 'rdp-' || p_n || '@test.invalid', 'rdp_' || p_n);
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE || ': ' || SQLERRM;
END $$;

-- Droit payé en attente pour l'e-mail de l'utilisateur n, dans la box bx.
CREATE FUNCTION pg_temp.droit(p_n int, p_bx int) RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.pending_entitlements (email, kind, payload, stripe_checkout_session_id, billing_day)
  VALUES ('rdp-' || p_n || '@test.invalid', 'membership',
          jsonb_build_object('box_id', pg_temp.b(p_bx), 'stripe_subscription_id', 'sub_rdp_' || p_n,
                             'subscription_current_period_end', '2027-01-21T10:00:00+00:00',
                             'amount_cents', 5000, 'platform_fee_cents', 150, 'payment_method_type', 'card'),
          'cs_rdp_' || p_n, 5) $$;

CREATE FUNCTION pg_temp.journal(p_bx int, p_n int) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(contexte || ' ' || plan || ' ' || limite || '/' || usage, ','), 'aucun')
    FROM internal.plan_depassements WHERE box_id = pg_temp.b(p_bx) AND member_id = pg_temp.u(p_n) $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM generate_series(0, 30) n;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(n), 'rdp-' || n || '@test.invalid', 'rdp_' || n FROM generate_series(0, 30) n;
INSERT INTO public.boxes (id, name, invite_code, owner_id)
SELECT pg_temp.b(n), 'Box 664 ' || n, 'RDP' || n, pg_temp.u(0) FROM generate_series(1, 3) n;
INSERT INTO public.box_subscriptions (box_id, plan_tier, status, plan) VALUES
  (pg_temp.b(1), 'complete', 'active', 'coach'),
  (pg_temp.b(2), 'complete', 'active', 'coach'),
  (pg_temp.b(3), 'complete', 'active', 'box');
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(n), pg_temp.u(0), 'owner', 'active' FROM generate_series(1, 3) n;
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(1), pg_temp.u(n), 'member', 'active' FROM generate_series(1, 30) n;
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(2), pg_temp.u(n), 'member', 'active' FROM generate_series(1, 10) n;

-- ── C0 : structure ───────────────────────────────────────────────────────────
DO $t$
DECLARE v text;
BEGIN
  IF md5(pg_get_functiondef('public.claim_pending_entitlements(uuid, text)'::regprocedure)) <> 'c7674c56320d34ac36b6e816dfbd3431' THEN
    RAISE EXCEPTION 'C0 : définition de claim_pending_entitlements inattendue (md5 %)',
      md5(pg_get_functiondef('public.claim_pending_entitlements(uuid, text)'::regprocedure));
  END IF;
  IF md5(pg_get_functiondef('public.ecrire_adhesion_toleree(uuid, uuid, jsonb, text)'::regprocedure)) <> '3f32a9b11bacf0b89eb2f0bce7e534e1' THEN
    RAISE EXCEPTION 'C0 : ecrire_adhesion_toleree a changé';
  END IF;
  SELECT string_agg(ro, ',' ORDER BY ro) INTO v FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) ro
   WHERE has_function_privilege(ro, 'public.claim_pending_entitlements(uuid, text)', 'EXECUTE');
  IF v IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'C0 : EXECUTE de claim_pending_entitlements : %', v; END IF;
END $t$;

-- ── C1 : box pleine, acheteur sans compte ────────────────────────────────────
SELECT pg_temp.droit(41, 1);
SELECT pg_temp.attendre('C1 création du compte', pg_temp.compte(41), 'OK');
SELECT pg_temp.attendre('C1 adhésion',
  (SELECT role || ' ' || status || ' ' || subscription_status || ' ' || stripe_subscription_id || ' ' || amount_cents
          || ' ' || platform_fee_cents || ' ' || payment_method_type || ' ' || billing_day || ' ' || stripe_checkout_session_id
          || ' ' || (subscription_current_period_end = '2027-01-21T10:00:00+00:00')
     FROM public.box_members WHERE box_id = pg_temp.b(1) AND member_id = pg_temp.u(41)),
  'member active active sub_rdp_41 5000 150 card 5 cs_rdp_41 true');
SELECT pg_temp.attendre('C1 droit réclamé',
  (SELECT (claimed_by = pg_temp.u(41))::text FROM public.pending_entitlements WHERE email = 'rdp-41@test.invalid'), 'true');
SELECT pg_temp.attendre('C1 journal', pg_temp.journal(1, 41), 'reclamation coach 30/30');

-- ── C2 : box pleine, membre inactif existant ─────────────────────────────────
SELECT pg_temp.compte(42);
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (pg_temp.b(1), pg_temp.u(42), 'member', 'inactive');
SELECT pg_temp.droit(42, 1);
SELECT pg_temp.attendre('C2 réclamation',
  pg_temp.faire('service', format('SELECT public.claim_pending_entitlements(%L, ''rdp-42@test.invalid'')::text', pg_temp.u(42))), '1');
SELECT pg_temp.attendre('C2 ligne réactivée',
  (SELECT count(*) || ' ' || min(status) || ' ' || min(stripe_subscription_id) FROM public.box_members
    WHERE box_id = pg_temp.b(1) AND member_id = pg_temp.u(42)), '1 active sub_rdp_42');
SELECT pg_temp.attendre('C2 journal', pg_temp.journal(1, 42), 'reclamation coach 30/31');

-- ── C3 : adhésion ordinaire (non payée), box pleine ──────────────────────────
SELECT pg_temp.compte(43);
SELECT pg_temp.attendre('C3 adhésion ordinaire, clé serveur',
  pg_temp.faire('service', format('INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (%L, %L, ''member'', ''active'')',
                                  pg_temp.b(1), pg_temp.u(43))), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('C3 réactivation ordinaire',
  pg_temp.faire('service', format('INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (%L, %L, ''member'', ''inactive'');
                                   UPDATE public.box_members SET status = ''active'' WHERE box_id = %L AND member_id = %L',
                                  pg_temp.b(1), pg_temp.u(43), pg_temp.b(1), pg_temp.u(43))), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('C3 rien journalisé', pg_temp.journal(1, 43), 'aucun');

-- ── C4 : sous la limite ──────────────────────────────────────────────────────
SELECT pg_temp.droit(44, 2);
SELECT pg_temp.attendre('C4 création du compte', pg_temp.compte(44), 'OK');
SELECT pg_temp.attendre('C4 adhésion',
  (SELECT status || ' ' || stripe_subscription_id FROM public.box_members WHERE box_id = pg_temp.b(2) AND member_id = pg_temp.u(44)),
  'active sub_rdp_44');
SELECT pg_temp.attendre('C4 rien journalisé', pg_temp.journal(2, 44), 'aucun');

-- ── C5 : ligne existante d'un coach, rôle gardé ──────────────────────────────
SELECT pg_temp.compte(45);
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (pg_temp.b(3), pg_temp.u(45), 'coach', 'inactive');
SELECT pg_temp.droit(45, 3);
SELECT pg_temp.attendre('C5 réclamation',
  pg_temp.faire('service', format('SELECT public.claim_pending_entitlements(%L, ''rdp-45@test.invalid'')::text', pg_temp.u(45))), '1');
SELECT pg_temp.attendre('C5 rôle gardé',
  (SELECT role || ' ' || status || ' ' || stripe_subscription_id FROM public.box_members WHERE box_id = pg_temp.b(3) AND member_id = pg_temp.u(45)),
  'coach active sub_rdp_45');

-- ── C6 : un client ne réclame pas ────────────────────────────────────────────
SELECT pg_temp.attendre('C6 authenticated',
  pg_temp.faire('43', format('SELECT public.claim_pending_entitlements(%L, ''rdp-43@test.invalid'')::text', pg_temp.u(43))), '42501:%');
SELECT pg_temp.attendre('C6 anon',
  pg_temp.faire('anon', format('SELECT public.claim_pending_entitlements(%L, ''rdp-43@test.invalid'')::text', pg_temp.u(43))), '42501:%');

-- ── R : retour arrière ───────────────────────────────────────────────────────
\i supabase/retours/20270181000000_reclamation_droit_paye_tolere.sql
SELECT pg_temp.droit(46, 1);
SELECT pg_temp.attendre('R création du compte, box pleine, définition de prod', pg_temp.compte(46), '23514: PLAN_LIMITE:%');
DO $t$
BEGIN
  IF NOT has_function_privilege('service_role', 'public.claim_pending_entitlements(uuid, text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.claim_pending_entitlements(uuid, text)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.claim_pending_entitlements(uuid, text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'R : droits EXECUTE après retour arrière';
  END IF;
END $t$;

ROLLBACK;
\echo '    ok'
