-- ═════════════════════════════════════════════════════════════════════════════
-- Remise du super-admin sur l'abonnement d'une box (migration 20270172, #482)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Super-admin S (…00), admin simple A (…01), gérant G (…02, propriétaire de B1
-- et B2), athlète M (…03). Toutes les écritures passent par la clé serveur.
--   M0  structure : table fermée (RLS sans règle, aucun droit, même pour
--       service_role), index d'unicité, quatre fonctions à service_role seul ;
--   M1  poser : once, repeating, forever, 100 % acceptés ; rang 1, bon NULL ;
--   M2  poser refusé : pourcentage 0, 101, NULL ; durée inconnue ou NULL ;
--       repeating sans mois ou à 0 mois ; mois hors repeating ; box inconnue ;
--       auteur NULL, admin simple, gérant ; rien n'est écrit ;
--   M3  une seule remise active par box : seconde pose refusée, autre box libre ;
--   M4  attacher le bon : posé, rejoué sans effet, autre bon refusé, remise
--       inconnue ou retirée refusée, bon vide refusé ;
--   M5  retirer : ligne datée et signée, jamais effacée ; rejouable (NULL) ;
--       auteur non super-admin refusé ; nouvelle pose = rang 2 ; get_remise_box
--       rend l'active et l'historique du plus récent au plus ancien ;
--   M6  droits à l'usage : super-admin connecté (authenticated), gérant et anon
--       refusés sur les quatre fonctions ; la table est illisible même pour la
--       clé serveur ;
--   M7  mutations : chaque contrainte de table refuse l'écriture directe, puis
--       la laisse passer une fois retirée ; le contrôle de l'auteur suit le
--       rôle du profil ; sans la garde de la fonction, l'index refuse encore la
--       seconde remise active ;
--   R1  retour arrière : refusé tant que le journal a une ligne, puis joué.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Remise du super-admin sur l''abonnement d''une box (#482)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a472-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.b(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-b472-' || lpad(n::text, 12, '0'))::uuid $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM generate_series(0, 3) n;
INSERT INTO public.profiles (id, email, username, role) VALUES
  (pg_temp.u(0), 'ra-0@test.invalid', 'ra_0', 'super_admin'),
  (pg_temp.u(1), 'ra-1@test.invalid', 'ra_1', 'admin'),
  (pg_temp.u(2), 'ra-2@test.invalid', 'ra_2', 'box_owner'),
  (pg_temp.u(3), 'ra-3@test.invalid', 'ra_3', 'member');
INSERT INTO public.boxes (id, name, invite_code, owner_id)
SELECT pg_temp.b(n), 'Box remise ' || n, 'RA47' || n, pg_temp.u(2) FROM generate_series(1, 2) n;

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
    v := coalesce(v, 'NULL');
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

-- Les gestes, par la clé serveur sauf mention contraire.
CREATE FUNCTION pg_temp.poser(p_box int, p_pct text, p_duree text, p_mois text, p_auteur text, p_qui text DEFAULT 'service')
RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.poser_remise_box(%L, %s, %s, %s, %s)::text',
    pg_temp.b(p_box), p_pct, coalesce(quote_literal(p_duree), 'NULL'), p_mois,
    CASE WHEN p_auteur IS NULL THEN 'NULL' ELSE quote_literal(pg_temp.u(p_auteur::int)) END)) $$;
CREATE FUNCTION pg_temp.retirer(p_box int, p_auteur int, p_qui text DEFAULT 'service') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.retirer_remise_box(%L, %L)::text', pg_temp.b(p_box), pg_temp.u(p_auteur))) $$;
CREATE FUNCTION pg_temp.attacher(p_id uuid, p_bon text, p_qui text DEFAULT 'service') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.attacher_bon_remise_box(%L, %L)::text', p_id, p_bon)) $$;
CREATE FUNCTION pg_temp.lire(p_box int, p_qui text DEFAULT 'service') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.get_remise_box(%L)::text', pg_temp.b(p_box))) $$;
CREATE FUNCTION pg_temp.lignes() RETURNS int LANGUAGE sql AS $$ SELECT count(*)::int FROM internal.box_subscription_discounts $$;

-- ── M0 : structure ───────────────────────────────────────────────────────────
DO $t$
DECLARE f text; r text;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'internal.box_subscription_discounts'::regclass)
     OR EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'internal.box_subscription_discounts'::regclass) THEN
    RAISE EXCEPTION 'M0 : RLS inactive ou règle présente sur le journal';
  END IF;
  FOREACH r IN ARRAY ARRAY['anon', 'authenticated', 'service_role'] LOOP
    IF has_table_privilege(r, 'internal.box_subscription_discounts', 'SELECT')
       OR has_table_privilege(r, 'internal.box_subscription_discounts', 'INSERT')
       OR has_table_privilege(r, 'internal.box_subscription_discounts', 'UPDATE')
       OR has_table_privilege(r, 'internal.box_subscription_discounts', 'DELETE')
       OR has_schema_privilege(r, 'internal', 'USAGE') THEN
      RAISE EXCEPTION 'M0 : % a un droit sur le journal ou sur internal', r;
    END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'internal' AND indexname = 'box_subscription_discounts_une_active'
                   AND indexdef LIKE 'CREATE UNIQUE INDEX%(box_id) WHERE (removed_at IS NULL)') THEN
    RAISE EXCEPTION 'M0 : index « une remise active par box » absent';
  END IF;
  FOREACH f IN ARRAY ARRAY['public.poser_remise_box(uuid, integer, text, integer, uuid)', 'public.attacher_bon_remise_box(uuid, text)',
                           'public.retirer_remise_box(uuid, uuid)', 'public.get_remise_box(uuid)'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')
       OR NOT has_function_privilege('service_role', f, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p, aclexplode(p.proacl) a WHERE p.oid = f::regprocedure AND a.grantee = 0) THEN
      RAISE EXCEPTION 'M0 : droits inattendus sur %', f;
    END IF;
  END LOOP;
  IF has_function_privilege('authenticated', 'internal.remise_en_jsonb(internal.box_subscription_discounts)', 'EXECUTE') THEN
    RAISE EXCEPTION 'M0 : fonction internal ouverte';
  END IF;
END $t$;

-- ── M1 : poser ───────────────────────────────────────────────────────────────
DO $t$
DECLARE v jsonb;
BEGIN
  v := pg_temp.poser(1, '20', 'once', 'NULL', '0')::jsonb;
  IF (v->>'rang')::int <> 1 OR (v->>'percent_off')::int <> 20 OR v->>'duration' <> 'once'
     OR jsonb_typeof(v->'stripe_coupon_id') <> 'null' OR NOT (v->>'active')::boolean
     OR v->>'created_by' <> pg_temp.u(0)::text OR jsonb_typeof(v->'removed_at') <> 'null' THEN
    RAISE EXCEPTION 'M1 : ligne posée inattendue : %', v;
  END IF;
  PERFORM pg_temp.attendre('M1 retrait', pg_temp.retirer(1, 0), '%"active": false%');
  PERFORM pg_temp.attendre('M1 repeating', pg_temp.poser(1, '50', 'repeating', '3', '0'), '%"rang": 2%"duration_months": 3%');
  PERFORM pg_temp.retirer(1, 0);
  PERFORM pg_temp.attendre('M1 forever', pg_temp.poser(1, '1', 'forever', 'NULL', '0'), '%"duration": "forever"%');
  PERFORM pg_temp.retirer(1, 0);
  PERFORM pg_temp.attendre('M1 100 %', pg_temp.poser(1, '100', 'forever', 'NULL', '0'), '%"percent_off": 100%');
  PERFORM pg_temp.retirer(1, 0);
  IF pg_temp.lignes() <> 4 THEN RAISE EXCEPTION 'M1 : 4 lignes attendues au journal, % trouvées', pg_temp.lignes(); END IF;
END $t$;

-- ── M2 : poser refusé, rien n'est écrit ──────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.attendre('M2 0 %',            pg_temp.poser(2, '0', 'once', 'NULL', '0'),      '23514: REMISE_INVALIDE: le pourcentage%');
  PERFORM pg_temp.attendre('M2 101 %',          pg_temp.poser(2, '101', 'once', 'NULL', '0'),    '23514: REMISE_INVALIDE: le pourcentage%');
  PERFORM pg_temp.attendre('M2 % NULL',         pg_temp.poser(2, 'NULL', 'once', 'NULL', '0'),   '23514: REMISE_INVALIDE: le pourcentage%');
  PERFORM pg_temp.attendre('M2 durée inconnue', pg_temp.poser(2, '10', 'yearly', 'NULL', '0'),   '23514: REMISE_INVALIDE: durée%');
  PERFORM pg_temp.attendre('M2 durée NULL',     pg_temp.poser(2, '10', NULL, 'NULL', '0'),       '23514: REMISE_INVALIDE: durée%');
  PERFORM pg_temp.attendre('M2 sans mois',      pg_temp.poser(2, '10', 'repeating', 'NULL', '0'), '23514: REMISE_INVALIDE: le nombre de mois doit%');
  PERFORM pg_temp.attendre('M2 0 mois',         pg_temp.poser(2, '10', 'repeating', '0', '0'),   '23514: REMISE_INVALIDE: le nombre de mois doit%');
  PERFORM pg_temp.attendre('M2 mois hors repeating', pg_temp.poser(2, '10', 'once', '3', '0'),   '23514: REMISE_INVALIDE: le nombre de mois ne vaut%');
  PERFORM pg_temp.attendre('M2 box inconnue',   pg_temp.poser(99, '10', 'once', 'NULL', '0'),    'P0002: BOX_INTROUVABLE%');
  PERFORM pg_temp.attendre('M2 auteur NULL',    pg_temp.poser(2, '10', 'once', 'NULL', NULL),    '42501: REMISE_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M2 auteur admin',   pg_temp.poser(2, '10', 'once', 'NULL', '1'),     '42501: REMISE_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M2 auteur gérant',  pg_temp.poser(2, '10', 'once', 'NULL', '2'),     '42501: REMISE_AUTEUR_REFUSE%');
  IF EXISTS (SELECT 1 FROM internal.box_subscription_discounts WHERE box_id = pg_temp.b(2)) THEN
    RAISE EXCEPTION 'M2 : un refus a écrit une ligne';
  END IF;
END $t$;

-- ── M3 : une seule remise active par box ─────────────────────────────────────
DO $t$
BEGIN
  PERFORM pg_temp.attendre('M3 première', pg_temp.poser(1, '30', 'once', 'NULL', '0'), '%"rang": 5%');
  PERFORM pg_temp.attendre('M3 seconde',  pg_temp.poser(1, '40', 'once', 'NULL', '0'), '23505: REMISE_DEJA_ACTIVE%');
  PERFORM pg_temp.attendre('M3 autre box', pg_temp.poser(2, '40', 'once', 'NULL', '0'), '%"rang": 1%');
  IF (SELECT count(*) FROM internal.box_subscription_discounts WHERE removed_at IS NULL) <> 2 THEN
    RAISE EXCEPTION 'M3 : deux remises actives attendues (une par box)';
  END IF;
END $t$;

-- ── M4 : attacher le bon Stripe ──────────────────────────────────────────────
DO $t$
DECLARE v_id uuid := (SELECT id FROM internal.box_subscription_discounts WHERE box_id = pg_temp.b(1) AND removed_at IS NULL);
        v_vieux uuid := (SELECT id FROM internal.box_subscription_discounts WHERE box_id = pg_temp.b(1) AND rang = 1);
BEGIN
  PERFORM pg_temp.attendre('M4 bon vide',     pg_temp.attacher(v_id, '  '),          '23514: REMISE_INVALIDE%');
  PERFORM pg_temp.attendre('M4 bon posé',     pg_temp.attacher(v_id, 'coupon_test_A'), '%"stripe_coupon_id": "coupon_test_A"%');
  PERFORM pg_temp.attendre('M4 bon rejoué',   pg_temp.attacher(v_id, 'coupon_test_A'), '%"stripe_coupon_id": "coupon_test_A"%');
  PERFORM pg_temp.attendre('M4 autre bon',    pg_temp.attacher(v_id, 'coupon_test_B'), '23505: REMISE_BON_DEJA_POSE%');
  PERFORM pg_temp.attendre('M4 remise retirée', pg_temp.attacher(v_vieux, 'coupon_test_C'), 'P0002: REMISE_INTROUVABLE%');
  PERFORM pg_temp.attendre('M4 remise inconnue', pg_temp.attacher(pg_temp.u(77), 'coupon_test_C'), 'P0002: REMISE_INTROUVABLE%');
  IF (SELECT stripe_coupon_id FROM internal.box_subscription_discounts WHERE id = v_id) <> 'coupon_test_A'
     OR (SELECT stripe_coupon_id FROM internal.box_subscription_discounts WHERE id = v_vieux) IS NOT NULL THEN
    RAISE EXCEPTION 'M4 : bons inattendus au journal';
  END IF;
END $t$;

-- ── M5 : retirer, historique, lecture ────────────────────────────────────────
DO $t$
DECLARE v jsonb; n int := pg_temp.lignes();
BEGIN
  PERFORM pg_temp.attendre('M5 retrait par un admin simple', pg_temp.retirer(1, 1), '42501: REMISE_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M5 retrait par le gérant',       pg_temp.retirer(1, 2), '42501: REMISE_AUTEUR_REFUSE%');
  v := pg_temp.retirer(1, 0)::jsonb;
  IF (v->>'active')::boolean OR v->>'removed_by' <> pg_temp.u(0)::text OR jsonb_typeof(v->'removed_at') = 'null'
     OR v->>'stripe_coupon_id' <> 'coupon_test_A' THEN
    RAISE EXCEPTION 'M5 : ligne retirée inattendue : %', v;
  END IF;
  PERFORM pg_temp.attendre('M5 retrait rejoué', pg_temp.retirer(1, 0), 'NULL');
  PERFORM pg_temp.attendre('M5 box sans remise', pg_temp.retirer(99, 0), 'NULL');
  IF pg_temp.lignes() <> n THEN RAISE EXCEPTION 'M5 : un retrait a effacé ou ajouté une ligne'; END IF;
  -- Modifier = retirer puis poser : deux lignes, la nouvelle au rang suivant.
  PERFORM pg_temp.attendre('M5 nouvelle pose', pg_temp.poser(1, '60', 'repeating', '6', '0'), '%"rang": 6%');
  v := pg_temp.lire(1)::jsonb;
  IF (v->'active'->>'percent_off')::int <> 60 OR jsonb_array_length(v->'historique') <> 6
     OR (v->'historique'->0->>'rang')::int <> 6 OR (v->'historique'->5->>'rang')::int <> 1
     OR (v->'historique'->1->>'stripe_coupon_id') <> 'coupon_test_A' THEN
    RAISE EXCEPTION 'M5 : lecture inattendue : %', v;
  END IF;
  v := pg_temp.lire(99)::jsonb;
  IF jsonb_typeof(v->'active') <> 'null' OR jsonb_array_length(v->'historique') <> 0 THEN
    RAISE EXCEPTION 'M5 : box sans remise : %', v;
  END IF;
END $t$;

-- ── M6 : droits à l'usage ────────────────────────────────────────────────────
DO $t$
DECLARE q text;
        v_id uuid := (SELECT id FROM internal.box_subscription_discounts WHERE box_id = pg_temp.b(1) AND removed_at IS NULL);
BEGIN
  FOREACH q IN ARRAY ARRAY['0', '2', 'anon'] LOOP
    PERFORM pg_temp.attendre('M6 poser ' || q,    pg_temp.poser(2, '10', 'once', 'NULL', '0', q), '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M6 attacher ' || q, pg_temp.attacher(v_id, 'coupon_test_X', q),     '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M6 retirer ' || q,  pg_temp.retirer(1, 0, q),                       '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M6 lire ' || q,     pg_temp.lire(1, q),                             '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M6 table ' || q, pg_temp.faire(q, 'SELECT count(*)::text FROM internal.box_subscription_discounts'), '42501:%');
  END LOOP;
  PERFORM pg_temp.attendre('M6 table, clé serveur', pg_temp.faire('service', 'SELECT count(*)::text FROM internal.box_subscription_discounts'), '42501:%');
  PERFORM pg_temp.attendre('M6 écriture directe, clé serveur', pg_temp.faire('service',
    'UPDATE internal.box_subscription_discounts SET percent_off = 99'), '42501:%');
END $t$;

-- ── M7 : mutations ───────────────────────────────────────────────────────────
-- Une écriture directe (rôle du rejeu) contre chaque contrainte.
CREATE FUNCTION pg_temp.direct(p_pct int, p_duree text, p_mois int, p_rang int DEFAULT 50) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO internal.box_subscription_discounts (box_id, rang, percent_off, duration, duration_months, created_by, removed_by, removed_at)
  VALUES (pg_temp.b(2), p_rang, p_pct, p_duree, p_mois, pg_temp.u(0), pg_temp.u(0), now());
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE || ': ' || SQLERRM;
END $$;

SELECT pg_temp.attendre('M7 contrainte pourcentage (0)',   pg_temp.direct(0, 'once', NULL),      '23514:%percent_check%');
SELECT pg_temp.attendre('M7 contrainte pourcentage (101)', pg_temp.direct(101, 'once', NULL),    '23514:%percent_check%');
SELECT pg_temp.attendre('M7 contrainte durée',             pg_temp.direct(10, 'yearly', NULL),   '23514:%duration_check%');
SELECT pg_temp.attendre('M7 contrainte mois (absent)',     pg_temp.direct(10, 'repeating', NULL), '23514:%months_check%');
SELECT pg_temp.attendre('M7 contrainte mois (0)',          pg_temp.direct(10, 'repeating', 0),   '23514:%months_check%');
SELECT pg_temp.attendre('M7 contrainte mois (hors repeating)', pg_temp.direct(10, 'once', 2),    '23514:%months_check%');
SELECT pg_temp.attendre('M7 contrainte rang',              pg_temp.direct(10, 'once', NULL, 1),  '23505:%rang_unique%');

SAVEPOINT mutation_contraintes;
ALTER TABLE internal.box_subscription_discounts
  DROP CONSTRAINT box_subscription_discounts_percent_check,
  DROP CONSTRAINT box_subscription_discounts_duration_check,
  DROP CONSTRAINT box_subscription_discounts_months_check,
  DROP CONSTRAINT box_subscription_discounts_rang_unique;
SELECT pg_temp.attendre('M7 sans contrainte : 101 %', pg_temp.direct(101, 'once', NULL), 'OK');
SELECT pg_temp.attendre('M7 sans contrainte : durée', pg_temp.direct(10, 'yearly', NULL), 'OK');
SELECT pg_temp.attendre('M7 sans contrainte : mois',  pg_temp.direct(10, 'once', 2), 'OK');
SELECT pg_temp.attendre('M7 sans contrainte : rang',  pg_temp.direct(10, 'once', NULL, 1), 'OK');
ROLLBACK TO SAVEPOINT mutation_contraintes;

-- Le contrôle de l'auteur suit le rôle du profil.
SAVEPOINT mutation_auteur;
UPDATE public.profiles SET role = 'super_admin' WHERE id = pg_temp.u(1);
SELECT pg_temp.attendre('M7 admin promu super-admin : retrait accepté', pg_temp.retirer(2, 1), '%"active": false%');
UPDATE public.profiles SET role = 'admin' WHERE id = pg_temp.u(0);
SELECT pg_temp.attendre('M7 super-admin rétrogradé : pose refusée', pg_temp.poser(2, '10', 'once', 'NULL', '0'), '42501: REMISE_AUTEUR_REFUSE%');
ROLLBACK TO SAVEPOINT mutation_auteur;

-- Sans la garde de la fonction, l'index refuse encore une seconde remise active ;
-- sans l'index non plus, elle passe.
SAVEPOINT mutation_unicite;
DO $m$
BEGIN
  EXECUTE replace(pg_get_functiondef('public.poser_remise_box(uuid, integer, text, integer, uuid)'::regprocedure),
                  'AND removed_at IS NULL) THEN', 'AND removed_at IS NULL AND false) THEN');
END $m$;
SELECT pg_temp.attendre('M7 sans garde : l''index refuse', pg_temp.poser(1, '10', 'once', 'NULL', '0'), '23505:%une_active%');
DROP INDEX internal.box_subscription_discounts_une_active;
SELECT pg_temp.attendre('M7 sans garde ni index : seconde active', pg_temp.poser(1, '10', 'once', 'NULL', '0'), '%"rang": 7%');
ROLLBACK TO SAVEPOINT mutation_unicite;
SELECT pg_temp.attendre('M7 garde rétablie', pg_temp.poser(1, '10', 'once', 'NULL', '0'), '23505: REMISE_DEJA_ACTIVE%');

-- La suppression d'une box emporte son journal (aucune ligne orpheline).
SAVEPOINT suppression_box;
DELETE FROM public.boxes WHERE id = pg_temp.b(2);
DO $t$
BEGIN
  IF EXISTS (SELECT 1 FROM internal.box_subscription_discounts WHERE box_id = pg_temp.b(2)) THEN
    RAISE EXCEPTION 'M7 : journal orphelin après suppression de la box';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT suppression_box;

-- ── R1 : retour arrière ──────────────────────────────────────────────────────
SAVEPOINT avant_retour;
\set ON_ERROR_STOP off
\echo '    (R1 : le refus attendu du retour arrière suit)'
\i supabase/retours/20270172000000_remise_abonnement.sql
\set ON_ERROR_STOP on
\if :ERROR
ROLLBACK TO SAVEPOINT avant_retour;
\else
\echo 'R1 : le retour arrière a agi alors que le journal n''est pas vide'
SELECT 1 / 0;
\endif

DELETE FROM internal.box_subscription_discounts;
\i supabase/retours/20270172000000_remise_abonnement.sql
DO $r$
BEGIN
  IF to_regclass('internal.box_subscription_discounts') IS NOT NULL
     OR to_regprocedure('public.poser_remise_box(uuid, integer, text, integer, uuid)') IS NOT NULL
     OR to_regprocedure('public.attacher_bon_remise_box(uuid, text)') IS NOT NULL
     OR to_regprocedure('public.retirer_remise_box(uuid, uuid)') IS NOT NULL
     OR to_regprocedure('public.get_remise_box(uuid)') IS NOT NULL
     OR EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                 WHERE n.nspname = 'internal' AND p.proname = 'remise_en_jsonb') THEN
    RAISE EXCEPTION 'R1 : le retour arrière a laissé des objets';
  END IF;
END $r$;

\echo '    M0 à M7 et R1 : ok'
ROLLBACK;
