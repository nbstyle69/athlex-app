-- ═════════════════════════════════════════════════════════════════════════════
-- Codes promo et invitations : limites du plan aussi à la modification
-- (migration 20270182, nbstyle69/athlex-app#684)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Gérant G (…000), athlètes …001 à …030, invité …040.
--   BP (…b1) : codes, formule et invitations créés en plan box, puis descente
--              en coach_plus (pas de code promo, pas de comptoir) ;
--   BC (…b2) : invitations créées à 29 athlètes en plan box, puis 30e athlète
--              et descente en coach (box pleine) ;
--   BX (…b3) : reste en plan box (aucune limite).
--   M0  structure : déclencheurs de modification figés (md5), déclencheurs de
--       création et fonctions de garde inchangés, ordre ;
--   M1  code promo, plan inférieur : réactivation refusée (gérant et clé
--       serveur), prolongation et levée de l'expiration refusées, changement
--       de box vers BP refusé ; désactivation, raccourcissement, autre colonne
--       acceptés ; plan box : réactivation acceptée ;
--   M2  invitation, plan inférieur : vers une formule payante à régler à la
--       box, passage au mode box, encaissement : refusés (gérant et clé
--       serveur) ; même geste en plan box accepté ;
--   M3  invitation, box pleine : réouverture refusée PLAN_LIMITE ;
--       consommation par le serveur, révocation, relance, suivi d'envoi
--       acceptés ;
--   R   retour arrière : la réactivation repasse, état de prod contrôlé.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Codes promo et invitations : plan contrôlé à la modification (#684)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a684-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.b(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-b684-' || lpad(n::text, 12, '0'))::uuid $$;
-- Codes promo …c1xx, formules …f1xx, invitations …e1xx.
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-c684-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.f(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-f684-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.i(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-e684-' || lpad(n::text, 12, '0'))::uuid $$;

-- Exécute `p_sql` sous l'identité `p_qui` (« service » ou un numéro
-- d'utilisateur) ; rend le résultat, ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.faire(p_qui text, p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text;
BEGIN
  IF p_qui = 'service' THEN
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', 'service_role', true);
    PERFORM set_config('role', 'service_role', true);
  ELSE
    PERFORM set_config('request.jwt.claim.sub', pg_temp.u(p_qui::int)::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('role', 'authenticated', true);
  END IF;
  BEGIN
    IF p_sql ~* '^\s*select' THEN EXECUTE p_sql INTO v;
    ELSE
      EXECUTE p_sql;
      GET DIAGNOSTICS v = ROW_COUNT;
      v := 'lignes ' || v;
    END IF;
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

-- Un geste sur un code promo / une invitation : UPDATE … SET <p_set> WHERE id.
CREATE FUNCTION pg_temp.code(p_qui text, p_n int, p_set text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('UPDATE public.membership_promo_codes SET %s WHERE id = %L', p_set, pg_temp.c(p_n))) $$;
CREATE FUNCTION pg_temp.inv(p_qui text, p_n int, p_set text) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('UPDATE public.box_invitations SET %s WHERE id = %L', p_set, pg_temp.i(p_n))) $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM generate_series(0, 40) n;
INSERT INTO public.profiles (id, email, username)
SELECT pg_temp.u(n), 'ppi-' || n || '@test.invalid', 'ppi_' || n FROM generate_series(0, 40) n;
INSERT INTO public.boxes (id, name, invite_code, owner_id)
SELECT pg_temp.b(n), 'Box 684 ' || n, 'PPI' || n, pg_temp.u(0) FROM generate_series(1, 3) n;
INSERT INTO public.box_subscriptions (box_id, plan_tier, status)
SELECT pg_temp.b(n), 'complete', 'active' FROM generate_series(1, 3) n;
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(n), pg_temp.u(0), 'owner', 'active' FROM generate_series(1, 3) n;
INSERT INTO public.box_members (box_id, member_id, role, status)
SELECT pg_temp.b(2), pg_temp.u(n), 'member', 'active' FROM generate_series(1, 29) n;

-- En plan box : formules payantes (abonnement) de BP et BX ; codes promo.
INSERT INTO public.membership_plans (id, box_id, name, plan_type, price_cents)
VALUES (pg_temp.f(1), pg_temp.b(1), 'Mensuel BP', 'subscription', 5000),
       (pg_temp.f(3), pg_temp.b(3), 'Mensuel BX', 'subscription', 5000);
INSERT INTO public.membership_promo_codes (id, box_id, code, discount_type, percent_off, duration, is_active, expires_at)
VALUES (pg_temp.c(1), pg_temp.b(1), 'PPI-INACTIF', 'percent', 10, 'once', false, NULL),
       (pg_temp.c(2), pg_temp.b(1), 'PPI-ACTIF',   'percent', 10, 'once', true, now() + interval '10 days'),
       (pg_temp.c(3), pg_temp.b(1), 'PPI-EXPIRE',  'percent', 10, 'once', true, now() - interval '1 day'),
       (pg_temp.c(4), pg_temp.b(3), 'PPI-BX',      'percent', 10, 'once', false, NULL),
       (pg_temp.c(5), pg_temp.b(3), 'PPI-BX-ACT',  'percent', 10, 'once', true, NULL);
-- Invitations, créées en plan box.
INSERT INTO public.box_invitations (id, box_id, email, plan_id, payment_mode, cash_collected, status, token_hash, expires_at, created_by)
VALUES
  (pg_temp.i(1), pg_temp.b(1), 'ppi-i1@test.invalid', NULL,         'box',    false, 'pending', md5('ppi-1'), now() + interval '7 days', pg_temp.u(0)),
  (pg_temp.i(2), pg_temp.b(1), 'ppi-i2@test.invalid', pg_temp.f(1), 'stripe', false, 'pending', md5('ppi-2'), now() + interval '7 days', pg_temp.u(0)),
  (pg_temp.i(3), pg_temp.b(1), 'ppi-i3@test.invalid', NULL,         'box',    false, 'pending', md5('ppi-3'), now() + interval '7 days', pg_temp.u(0)),
  (pg_temp.i(4), pg_temp.b(2), 'ppi-i4@test.invalid', NULL,         'stripe', false, 'revoked', md5('ppi-4'), now() + interval '7 days', pg_temp.u(0)),
  (pg_temp.i(5), pg_temp.b(2), 'ppi-i5@test.invalid', NULL,         'stripe', false, 'pending', md5('ppi-5'), now() + interval '7 days', pg_temp.u(0)),
  (pg_temp.i(6), pg_temp.b(2), 'ppi-i6@test.invalid', NULL,         'stripe', false, 'pending', md5('ppi-6'), now() + interval '7 days', pg_temp.u(0)),
  (pg_temp.i(7), pg_temp.b(3), 'ppi-i7@test.invalid', NULL,         'box',    false, 'pending', md5('ppi-7'), now() + interval '7 days', pg_temp.u(0));

-- 30e athlète de BC, puis descentes (codes promo et invitations existants ne
-- bloquent pas une descente).
INSERT INTO public.box_members (box_id, member_id, role, status) VALUES (pg_temp.b(2), pg_temp.u(30), 'member', 'active');
SELECT pg_temp.attendre('descente BP', pg_temp.faire('service', format('UPDATE public.box_subscriptions SET plan = ''coach_plus'' WHERE box_id = %L', pg_temp.b(1))), 'lignes 1');
SELECT pg_temp.attendre('descente BC', pg_temp.faire('service', format('UPDATE public.box_subscriptions SET plan = ''coach'' WHERE box_id = %L', pg_temp.b(2))), 'lignes 1');
SELECT pg_temp.attendre('BC pleine', (internal.refus_plan(pg_temp.b(2), 'athlete'))->>'code', 'PLAN_LIMITE');

-- ── M0 : structure ───────────────────────────────────────────────────────────
DO $t$
DECLARE v text;
BEGIN
  SELECT string_agg(tgname || '=' || md5(pg_get_triggerdef(oid)), ' ' ORDER BY tgname) INTO v FROM pg_trigger
   WHERE tgname IN ('trg_box_invitations_plan', 'trg_box_invitations_plan_maj',
                    'trg_membership_promo_codes_plan', 'trg_membership_promo_codes_plan_maj')
     AND tgenabled = 'O';
  IF v IS DISTINCT FROM 'trg_box_invitations_plan=d95ae4be3c124cbbeaf4d9f7c434b3c0 trg_box_invitations_plan_maj=5ae3145c74e60c173ee95dce48db9f3c trg_membership_promo_codes_plan=7008246ec6161c94d6ce47f81be0613f trg_membership_promo_codes_plan_maj=704a9345aa9839fcbe70e7d5bd64c8b8' THEN
    RAISE EXCEPTION 'M0 : déclencheurs inattendus : %', v;
  END IF;
  IF md5(pg_get_functiondef('internal.garder_plan_invitation()'::regprocedure)) <> '0d871c7c39b208a0e88ac8e2fa99d52d'
     OR md5(pg_get_functiondef('internal.garder_plan_code_promo()'::regprocedure)) <> 'a9dfb762803fe40c3af612fafdaf96b4' THEN
    RAISE EXCEPTION 'M0 : une fonction de garde a changé';
  END IF;
END $t$;

-- ── M1 : codes promo ─────────────────────────────────────────────────────────
SELECT pg_temp.attendre('M1 réactivation, gérant',       pg_temp.code('0', 1, 'is_active = true'), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M1 réactivation, clé serveur',  pg_temp.code('service', 1, 'is_active = true'), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M1 expiration prolongée',       pg_temp.code('0', 2, 'expires_at = now() + interval ''60 days'''), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M1 expiration levée',           pg_temp.code('service', 2, 'expires_at = NULL'), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M1 code expiré relancé',        pg_temp.code('0', 3, 'expires_at = now() + interval ''5 days'''), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M1 code de BX passé à BP',      pg_temp.code('service', 5, format('box_id = %L', pg_temp.b(1))), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M1 expiration raccourcie',      pg_temp.code('0', 2, 'expires_at = now() + interval ''2 days'''), 'lignes 1');
SELECT pg_temp.attendre('M1 autre colonne',              pg_temp.code('0', 2, 'percent_off = 15'), 'lignes 1');
SELECT pg_temp.attendre('M1 code actif réécrit',         pg_temp.code('service', 2, 'is_active = true'), 'lignes 1');
SELECT pg_temp.attendre('M1 désactivation, gérant',      pg_temp.code('0', 2, 'is_active = false'), 'lignes 1');
SELECT pg_temp.attendre('M1 désactivation, clé serveur', pg_temp.code('service', 3, 'is_active = false'), 'lignes 1');
SELECT pg_temp.attendre('M1 plan box, réactivation',     pg_temp.code('0', 4, 'is_active = true'), 'lignes 1');
SELECT pg_temp.attendre('M1 état des codes',
  (SELECT string_agg(code || '=' || is_active, ' ' ORDER BY code) FROM public.membership_promo_codes WHERE box_id IN (pg_temp.b(1), pg_temp.b(3))),
  'PPI-ACTIF=false PPI-BX=true PPI-BX-ACT=true PPI-EXPIRE=false PPI-INACTIF=false');

-- ── M2 : invitations, plan inférieur (coach_plus : pas de comptoir) ──────────
SELECT pg_temp.attendre('M2 vers une formule payante à régler à la box, gérant',
  pg_temp.inv('0', 1, format('plan_id = %L', pg_temp.f(1))), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M2 vers une formule payante à régler à la box, clé serveur',
  pg_temp.inv('service', 1, format('plan_id = %L', pg_temp.f(1))), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M2 passage au mode box', pg_temp.inv('0', 2, 'payment_mode = ''box'''), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M2 encaissement', pg_temp.inv('service', 3, 'cash_collected = true'), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M2 autre colonne', pg_temp.inv('0', 2, 'first_name = ''Paul'''), 'lignes 1');
SELECT pg_temp.attendre('M2 plan box, même geste', pg_temp.inv('0', 7, format('plan_id = %L', pg_temp.f(3))), 'lignes 1');
SELECT pg_temp.attendre('M2 état des invitations',
  (SELECT string_agg(email || ' ' || payment_mode || ' ' || cash_collected || ' ' || (plan_id IS NOT NULL), ', ' ORDER BY email)
     FROM public.box_invitations WHERE id IN (pg_temp.i(1), pg_temp.i(2), pg_temp.i(3))),
  'ppi-i1@test.invalid box false false, ppi-i2@test.invalid stripe false true, ppi-i3@test.invalid box false false');

-- ── M3 : invitations, box pleine (coach à 30) ────────────────────────────────
SELECT pg_temp.attendre('M3 réouverture, gérant',      pg_temp.inv('0', 4, 'status = ''pending'''), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M3 réouverture, clé serveur', pg_temp.inv('service', 4, 'status = ''pending'''), '23514: PLAN_LIMITE:%');
SELECT pg_temp.attendre('M3 relance (jeton, expiration)',
  pg_temp.inv('service', 5, 'token_hash = md5(''ppi-5-bis''), expires_at = now() + interval ''7 days'''), 'lignes 1');
SELECT pg_temp.attendre('M3 suivi d''envoi', pg_temp.inv('service', 5, 'last_sent_at = now(), send_count = send_count + 1'), 'lignes 1');
SELECT pg_temp.attendre('M3 consommation par le serveur',
  pg_temp.inv('service', 5, format('status = ''accepted'', accepted_by = %L, accepted_at = now()', pg_temp.u(40))), 'lignes 1');
SELECT pg_temp.attendre('M3 révocation, gérant', pg_temp.inv('0', 6, 'status = ''revoked'''), 'lignes 1');
SELECT pg_temp.attendre('M3 état',
  (SELECT string_agg(email || '=' || status, ' ' ORDER BY email) FROM public.box_invitations WHERE box_id = pg_temp.b(2)),
  'ppi-i4@test.invalid=revoked ppi-i5@test.invalid=accepted ppi-i6@test.invalid=revoked');

-- ── R : retour arrière ───────────────────────────────────────────────────────
\i supabase/retours/20270182000000_plan_promo_invitations_modification.sql
SELECT pg_temp.attendre('R réactivation de nouveau possible', pg_temp.code('0', 1, 'is_active = true'), 'lignes 1');
SELECT pg_temp.attendre('R réouverture de nouveau possible', pg_temp.inv('0', 4, 'status = ''pending'''), 'lignes 1');

ROLLBACK;
\echo '    ok'
