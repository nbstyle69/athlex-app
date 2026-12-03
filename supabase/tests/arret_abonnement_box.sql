-- ═════════════════════════════════════════════════════════════════════════════
-- Arrêt de l'abonnement AthleX d'une box par le super-admin
-- (migration 20270173, nbstyle69/AthleX-Manager#501)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Super-admin S (…00), admin simple A (…01), gérant G (…02, propriétaire de B1
-- et B2), athlète M (…03), second super-admin S2 (…04). Toutes les écritures
-- passent par la clé serveur.
--   M0  structure : table fermée (RLS sans règle, aucun droit, même pour
--       service_role), index d'unicité, cinq fonctions à service_role seul,
--       fonctions internes fermées ;
--   M1  poser : period_end et now acceptés ; rang 1, non confirmé ; rejoué
--       avant confirmation : même ligne, réservation reprise ; rejoué après
--       confirmation : ligne inchangée ;
--   M2  poser refusé : box inconnue ; auteur NULL, admin simple, gérant ;
--       abonnement vide ou NULL ; mode inconnu ou NULL ; date NULL ; abonnement
--       déjà journalisé pour une autre box ; rien n'est écrit ;
--   M3  confirmer : date posée une fois, rejouée sans effet, arrêt inconnu
--       refusé ;
--   M4  annuler : seul un arrêt period_end confirmé s'annule ; ligne datée et
--       signée, jamais effacée ; rejouable (NULL) ; auteur non super-admin
--       refusé ; un nouvel arrêt du même abonnement prend le rang suivant ;
--   M5  réserver l'e-mail : refusé (false) avant confirmation ; true une seule
--       fois pour l'arrêt, une seule fois pour l'annulation ; annulation
--       refusée (false) sur un arrêt non annulé ; objet inconnu et arrêt
--       inconnu refusés ;
--   M6  lire : l'arrêt programmé (period_end confirmé non annulé, jamais un
--       arrêt seulement réservé) et
--       l'historique du plus récent au plus ancien ;
--   M7  droits à l'usage : super-admin connecté (authenticated), gérant et anon
--       refusés sur les cinq fonctions ; la table est illisible même pour la
--       clé serveur ;
--   M8  mutations : chaque contrainte de table refuse l'écriture directe, puis
--       la laisse passer une fois retirée ; le contrôle de l'auteur suit le
--       rôle du profil ; sans la reprise de la fonction, l'index refuse encore
--       un second arrêt du même abonnement ; sans la condition de réservation,
--       un second appel réserverait encore ; la suppression d'une box emporte
--       son journal ;
--   R1  retour arrière : refusé tant que le journal a une ligne, puis joué.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Arrêt de l''abonnement AthleX d''une box (AthleX-Manager#501)'

BEGIN;

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-a501-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.b(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-b501-' || lpad(n::text, 12, '0'))::uuid $$;

INSERT INTO auth.users (id) SELECT pg_temp.u(n) FROM generate_series(0, 4) n;
INSERT INTO public.profiles (id, email, username, role) VALUES
  (pg_temp.u(0), 'ar-0@test.invalid', 'ar_0', 'super_admin'),
  (pg_temp.u(1), 'ar-1@test.invalid', 'ar_1', 'admin'),
  (pg_temp.u(2), 'ar-2@test.invalid', 'ar_2', 'box_owner'),
  (pg_temp.u(3), 'ar-3@test.invalid', 'ar_3', 'member'),
  (pg_temp.u(4), 'ar-4@test.invalid', 'ar_4', 'super_admin');
INSERT INTO public.boxes (id, name, invite_code, owner_id)
SELECT pg_temp.b(n), 'Box arret ' || n, 'AR50' || n, pg_temp.u(2) FROM generate_series(1, 2) n;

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

-- Les gestes, par la clé serveur sauf mention contraire. `p_date`, `p_abo` et
-- `p_mode` sont du SQL (NULL possible) ; `p_auteur` un numéro ou NULL.
CREATE FUNCTION pg_temp.poser(p_box int, p_abo text, p_mode text, p_auteur text,
                              p_date text DEFAULT '''2027-01-15 00:00+00''', p_qui text DEFAULT 'service')
RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.poser_arret_abonnement_box(%L, %s, %s, %s, %s)::text',
    pg_temp.b(p_box), coalesce(quote_literal(p_abo), 'NULL'), coalesce(quote_literal(p_mode), 'NULL'), p_date,
    CASE WHEN p_auteur IS NULL THEN 'NULL' ELSE quote_literal(pg_temp.u(p_auteur::int)) END)) $$;
CREATE FUNCTION pg_temp.confirmer(p_id uuid, p_qui text DEFAULT 'service') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.confirmer_arret_abonnement_box(%L)::text', p_id)) $$;
CREATE FUNCTION pg_temp.annuler(p_box int, p_abo text, p_auteur int, p_qui text DEFAULT 'service') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.annuler_arret_abonnement_box(%L, %L, %L)::text',
    pg_temp.b(p_box), p_abo, pg_temp.u(p_auteur))) $$;
CREATE FUNCTION pg_temp.reserver(p_id uuid, p_objet text, p_qui text DEFAULT 'service') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.reserver_notification_arret_box(%L, %s)::text',
    p_id, coalesce(quote_literal(p_objet), 'NULL'))) $$;
CREATE FUNCTION pg_temp.lire(p_box int, p_qui text DEFAULT 'service') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.faire(p_qui, format('SELECT public.get_arret_abonnement_box(%L)::text', pg_temp.b(p_box))) $$;
CREATE FUNCTION pg_temp.lignes() RETURNS int LANGUAGE sql AS $$ SELECT count(*)::int FROM internal.box_subscription_stops $$;
CREATE FUNCTION pg_temp.id_de(p_abo text, p_mode text) RETURNS uuid LANGUAGE sql AS $$
  SELECT id FROM internal.box_subscription_stops WHERE stripe_subscription_id = p_abo AND mode = p_mode AND canceled_at IS NULL $$;

-- ── M0 : structure ───────────────────────────────────────────────────────────
DO $t$
DECLARE f text; r text;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'internal.box_subscription_stops'::regclass)
     OR EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'internal.box_subscription_stops'::regclass) THEN
    RAISE EXCEPTION 'M0 : RLS inactive ou règle présente sur le journal';
  END IF;
  FOREACH r IN ARRAY ARRAY['anon', 'authenticated', 'service_role'] LOOP
    IF has_table_privilege(r, 'internal.box_subscription_stops', 'SELECT')
       OR has_table_privilege(r, 'internal.box_subscription_stops', 'INSERT')
       OR has_table_privilege(r, 'internal.box_subscription_stops', 'UPDATE')
       OR has_table_privilege(r, 'internal.box_subscription_stops', 'DELETE')
       OR has_schema_privilege(r, 'internal', 'USAGE') THEN
      RAISE EXCEPTION 'M0 : % a un droit sur le journal ou sur internal', r;
    END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'internal' AND indexname = 'box_subscription_stops_un_par_abonnement'
                   AND indexdef LIKE 'CREATE UNIQUE INDEX%(stripe_subscription_id, mode) WHERE (canceled_at IS NULL)') THEN
    RAISE EXCEPTION 'M0 : index « un arrêt non annulé par abonnement et par mode » absent';
  END IF;
  FOREACH f IN ARRAY ARRAY['public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid)',
                           'public.confirmer_arret_abonnement_box(uuid)',
                           'public.annuler_arret_abonnement_box(uuid, text, uuid)',
                           'public.reserver_notification_arret_box(uuid, text)',
                           'public.get_arret_abonnement_box(uuid)'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')
       OR NOT has_function_privilege('service_role', f, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p, aclexplode(p.proacl) a WHERE p.oid = f::regprocedure AND a.grantee = 0) THEN
      RAISE EXCEPTION 'M0 : droits inattendus sur %', f;
    END IF;
  END LOOP;
  IF has_function_privilege('authenticated', 'internal.arret_en_jsonb(internal.box_subscription_stops)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'internal.verrou_arret_box(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'internal.verrou_arret_box(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'M0 : fonction internal ouverte';
  END IF;
END $t$;

-- ── M1 : poser ───────────────────────────────────────────────────────────────
DO $t$
DECLARE v jsonb; w jsonb;
BEGIN
  v := pg_temp.poser(1, 'sub_test_A', 'period_end', '0')::jsonb;
  IF (v->>'rang')::int <> 1 OR v->>'mode' <> 'period_end' OR v->>'stripe_subscription_id' <> 'sub_test_A'
     OR (v->>'effective_at')::timestamptz <> '2027-01-15 00:00+00' OR v->>'created_by' <> pg_temp.u(0)::text
     OR v->>'box_id' <> pg_temp.b(1)::text
     OR jsonb_typeof(v->'applied_at') <> 'null' OR jsonb_typeof(v->'notified_at') <> 'null'
     OR jsonb_typeof(v->'canceled_at') <> 'null' OR jsonb_typeof(v->'canceled_by') <> 'null'
     OR jsonb_typeof(v->'canceled_notified_at') <> 'null' THEN
    RAISE EXCEPTION 'M1 : ligne posée inattendue : %', v;
  END IF;
  -- Rejoué avant confirmation (Stripe avait échoué) : même ligne, réservation reprise par l'autre super-admin.
  w := pg_temp.poser(1, '  sub_test_A ', 'period_end', '4', '''2027-02-15 00:00+00''')::jsonb;
  IF w->>'id' <> v->>'id' OR (w->>'rang')::int <> 1 OR w->>'created_by' <> pg_temp.u(4)::text
     OR (w->>'effective_at')::timestamptz <> '2027-02-15 00:00+00' OR pg_temp.lignes() <> 1 THEN
    RAISE EXCEPTION 'M1 : réservation non reprise : %', w;
  END IF;
  -- Rejoué après confirmation : rien ne change.
  PERFORM pg_temp.confirmer((v->>'id')::uuid);
  w := pg_temp.poser(1, 'sub_test_A', 'period_end', '0', '''2028-01-01 00:00+00''')::jsonb;
  IF w->>'id' <> v->>'id' OR w->>'created_by' <> pg_temp.u(4)::text
     OR (w->>'effective_at')::timestamptz <> '2027-02-15 00:00+00' OR jsonb_typeof(w->'applied_at') = 'null' THEN
    RAISE EXCEPTION 'M1 : un arrêt confirmé a été réécrit : %', w;
  END IF;
  -- L'arrêt immédiat du même abonnement est une autre ligne (il prime sur l'arrêt programmé).
  PERFORM pg_temp.attendre('M1 now', pg_temp.poser(1, 'sub_test_A', 'now', '0'), '%"mode": "now"%"rang": 2%');
  PERFORM pg_temp.attendre('M1 autre box', pg_temp.poser(2, 'sub_test_B', 'now', '0'), '%"rang": 1%');
  IF pg_temp.lignes() <> 3 THEN RAISE EXCEPTION 'M1 : 3 lignes attendues au journal, % trouvées', pg_temp.lignes(); END IF;
END $t$;

-- ── M2 : poser refusé, rien n'est écrit ──────────────────────────────────────
DO $t$
DECLARE n int := pg_temp.lignes();
BEGIN
  PERFORM pg_temp.attendre('M2 box inconnue',    pg_temp.poser(99, 'sub_test_C', 'now', '0'),         'P0002: BOX_INTROUVABLE%');
  PERFORM pg_temp.attendre('M2 auteur NULL',     pg_temp.poser(2, 'sub_test_C', 'now', NULL),         '42501: ARRET_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M2 auteur admin',    pg_temp.poser(2, 'sub_test_C', 'now', '1'),          '42501: ARRET_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M2 auteur gérant',   pg_temp.poser(2, 'sub_test_C', 'now', '2'),          '42501: ARRET_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M2 auteur athlète',  pg_temp.poser(2, 'sub_test_C', 'now', '3'),          '42501: ARRET_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M2 abonnement vide', pg_temp.poser(2, '   ', 'now', '0'),                 '23514: ARRET_INVALIDE: identifiant%');
  PERFORM pg_temp.attendre('M2 abonnement NULL', pg_temp.poser(2, NULL, 'now', '0'),                  '23514: ARRET_INVALIDE: identifiant%');
  PERFORM pg_temp.attendre('M2 mode inconnu',    pg_temp.poser(2, 'sub_test_C', 'demain', '0'),       '23514: ARRET_INVALIDE: mode%');
  PERFORM pg_temp.attendre('M2 mode NULL',       pg_temp.poser(2, 'sub_test_C', NULL, '0'),           '23514: ARRET_INVALIDE: mode%');
  PERFORM pg_temp.attendre('M2 date NULL',       pg_temp.poser(2, 'sub_test_C', 'now', '0', 'NULL'),  '23514: ARRET_INVALIDE: date%');
  PERFORM pg_temp.attendre('M2 abonnement d''une autre box', pg_temp.poser(2, 'sub_test_A', 'now', '0'), '23514: ARRET_INVALIDE: cet abonnement%');
  IF pg_temp.lignes() <> n THEN RAISE EXCEPTION 'M2 : un refus a écrit une ligne'; END IF;
END $t$;

-- ── M3 : confirmer ───────────────────────────────────────────────────────────
DO $t$
DECLARE v_id uuid := pg_temp.id_de('sub_test_B', 'now'); v jsonb; w jsonb;
BEGIN
  v := pg_temp.confirmer(v_id)::jsonb;
  IF jsonb_typeof(v->'applied_at') = 'null' THEN RAISE EXCEPTION 'M3 : confirmation non datée : %', v; END IF;
  UPDATE internal.box_subscription_stops SET applied_at = '2026-01-01 00:00+00' WHERE id = v_id;
  w := pg_temp.confirmer(v_id)::jsonb;
  IF (w->>'applied_at')::timestamptz <> '2026-01-01 00:00+00' THEN
    RAISE EXCEPTION 'M3 : confirmation rejouée, date réécrite : %', w;
  END IF;
  PERFORM pg_temp.attendre('M3 arrêt inconnu', pg_temp.confirmer(pg_temp.u(77)), 'P0002: ARRET_INTROUVABLE%');
END $t$;

-- ── M4 : annuler un arrêt programmé ──────────────────────────────────────────
DO $t$
DECLARE v jsonb; n int;
BEGIN
  -- Un arrêt réservé mais non confirmé, et un arrêt immédiat, ne s'annulent pas.
  PERFORM pg_temp.poser(2, 'sub_test_D', 'period_end', '0');
  PERFORM pg_temp.attendre('M4 non confirmé', pg_temp.annuler(2, 'sub_test_D', 0), 'NULL');
  PERFORM pg_temp.attendre('M4 arrêt immédiat', pg_temp.annuler(2, 'sub_test_B', 0), 'NULL');
  PERFORM pg_temp.confirmer(pg_temp.id_de('sub_test_D', 'period_end'));
  n := pg_temp.lignes();
  PERFORM pg_temp.attendre('M4 annulation par un admin simple', pg_temp.annuler(2, 'sub_test_D', 1), '42501: ARRET_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M4 annulation par le gérant',       pg_temp.annuler(2, 'sub_test_D', 2), '42501: ARRET_AUTEUR_REFUSE%');
  PERFORM pg_temp.attendre('M4 autre box',                      pg_temp.annuler(1, 'sub_test_D', 0), 'NULL');
  PERFORM pg_temp.attendre('M4 autre abonnement',               pg_temp.annuler(2, 'sub_test_Z', 0), 'NULL');
  v := pg_temp.annuler(2, 'sub_test_D', 4)::jsonb;
  IF v->>'canceled_by' <> pg_temp.u(4)::text OR jsonb_typeof(v->'canceled_at') = 'null'
     OR v->>'created_by' <> pg_temp.u(0)::text OR v->>'mode' <> 'period_end' THEN
    RAISE EXCEPTION 'M4 : ligne annulée inattendue : %', v;
  END IF;
  PERFORM pg_temp.attendre('M4 annulation rejouée', pg_temp.annuler(2, 'sub_test_D', 0), 'NULL');
  IF pg_temp.lignes() <> n THEN RAISE EXCEPTION 'M4 : une annulation a effacé ou ajouté une ligne'; END IF;
  -- Reprogrammer le même abonnement : nouvelle ligne, rang suivant, l'ancienne reste.
  PERFORM pg_temp.attendre('M4 nouvel arrêt', pg_temp.poser(2, 'sub_test_D', 'period_end', '0'), '%"rang": 3%');
  IF pg_temp.lignes() <> n + 1 THEN RAISE EXCEPTION 'M4 : le nouvel arrêt devait ajouter une ligne'; END IF;
END $t$;

-- ── M5 : réserver l'e-mail au gérant ─────────────────────────────────────────
DO $t$
DECLARE v_neuf uuid := pg_temp.id_de('sub_test_D', 'period_end');
        v_annule uuid := (SELECT id FROM internal.box_subscription_stops WHERE stripe_subscription_id = 'sub_test_D' AND canceled_at IS NOT NULL);
BEGIN
  PERFORM pg_temp.attendre('M5 avant confirmation',     pg_temp.reserver(v_neuf, 'arret'), 'false');
  PERFORM pg_temp.confirmer(v_neuf);
  PERFORM pg_temp.attendre('M5 annulation non annulée', pg_temp.reserver(v_neuf, 'annulation'), 'false');
  PERFORM pg_temp.attendre('M5 arrêt, premier appel',   pg_temp.reserver(v_neuf, 'arret'), 'true');
  PERFORM pg_temp.attendre('M5 arrêt, second appel',    pg_temp.reserver(v_neuf, 'arret'), 'false');
  PERFORM pg_temp.attendre('M5 arrêt, troisième appel', pg_temp.reserver(v_neuf, 'arret'), 'false');
  -- L'arrêt annulé plus haut n'avait pas prévenu le gérant (case décochée) : son annulation peut prévenir, une fois.
  PERFORM pg_temp.attendre('M5 annulation, premier appel', pg_temp.reserver(v_annule, 'annulation'), 'true');
  PERFORM pg_temp.attendre('M5 annulation, second appel',  pg_temp.reserver(v_annule, 'annulation'), 'false');
  PERFORM pg_temp.attendre('M5 objet inconnu', pg_temp.reserver(v_neuf, 'rappel'), '23514: ARRET_INVALIDE: objet%');
  PERFORM pg_temp.attendre('M5 objet NULL',    pg_temp.reserver(v_neuf, NULL),     '23514: ARRET_INVALIDE: objet%');
  PERFORM pg_temp.attendre('M5 arrêt inconnu', pg_temp.reserver(pg_temp.u(77), 'arret'), 'P0002: ARRET_INTROUVABLE%');
  IF (SELECT notified_at IS NULL OR canceled_notified_at IS NOT NULL FROM internal.box_subscription_stops WHERE id = v_neuf)
     OR (SELECT notified_at IS NOT NULL OR canceled_notified_at IS NULL FROM internal.box_subscription_stops WHERE id = v_annule) THEN
    RAISE EXCEPTION 'M5 : dates de réservation inattendues au journal';
  END IF;
END $t$;

-- ── M6 : lire ────────────────────────────────────────────────────────────────
DO $t$
DECLARE v jsonb;
BEGIN
  v := pg_temp.lire(2)::jsonb;
  IF (v->'programme'->>'rang')::int <> 3 OR v->'programme'->>'stripe_subscription_id' <> 'sub_test_D'
     OR jsonb_typeof(v->'programme'->'notified_at') = 'null'
     OR jsonb_array_length(v->'historique') <> 3
     OR (v->'historique'->0->>'rang')::int <> 3 OR (v->'historique'->2->>'rang')::int <> 1
     OR jsonb_typeof(v->'historique'->1->'canceled_at') = 'null' THEN
    RAISE EXCEPTION 'M6 : lecture inattendue : %', v;
  END IF;
  -- Annulé : plus d'arrêt programmé ; l'arrêt immédiat de la box n'en est pas un.
  PERFORM pg_temp.annuler(2, 'sub_test_D', 0);
  v := pg_temp.lire(2)::jsonb;
  IF jsonb_typeof(v->'programme') <> 'null' OR jsonb_array_length(v->'historique') <> 3 THEN
    RAISE EXCEPTION 'M6 : arrêt annulé encore rendu comme programmé : %', v;
  END IF;
  v := pg_temp.lire(1)::jsonb;
  IF (v->'programme'->>'rang')::int <> 1 OR jsonb_array_length(v->'historique') <> 2 THEN
    RAISE EXCEPTION 'M6 : box 1 : %', v;
  END IF;
  -- Un arrêt réservé mais non confirmé (Stripe n'a rien fait) n'est pas « programmé ».
  PERFORM pg_temp.poser(1, 'sub_test_H', 'period_end', '0');
  v := pg_temp.lire(1)::jsonb;
  IF (v->'programme'->>'rang')::int <> 1 OR jsonb_array_length(v->'historique') <> 3
     OR (v->'historique'->0->>'rang')::int <> 3 THEN
    RAISE EXCEPTION 'M6 : arrêt non confirmé rendu comme programmé : %', v;
  END IF;
  v := pg_temp.lire(99)::jsonb;
  IF jsonb_typeof(v->'programme') <> 'null' OR jsonb_array_length(v->'historique') <> 0 THEN
    RAISE EXCEPTION 'M6 : box sans arrêt : %', v;
  END IF;
END $t$;

-- ── M7 : droits à l'usage ────────────────────────────────────────────────────
DO $t$
DECLARE q text; v_id uuid := pg_temp.id_de('sub_test_A', 'period_end');
BEGIN
  FOREACH q IN ARRAY ARRAY['0', '2', 'anon'] LOOP
    PERFORM pg_temp.attendre('M7 poser ' || q,     pg_temp.poser(2, 'sub_test_E', 'now', '0', 'now()', q), '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M7 confirmer ' || q, pg_temp.confirmer(v_id, q),                '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M7 annuler ' || q,   pg_temp.annuler(1, 'sub_test_A', 0, q),    '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M7 réserver ' || q,  pg_temp.reserver(v_id, 'arret', q),        '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M7 lire ' || q,      pg_temp.lire(1, q),                        '42501: permission denied for function%');
    PERFORM pg_temp.attendre('M7 table ' || q, pg_temp.faire(q, 'SELECT count(*)::text FROM internal.box_subscription_stops'), '42501:%');
  END LOOP;
  PERFORM pg_temp.attendre('M7 table, clé serveur', pg_temp.faire('service', 'SELECT count(*)::text FROM internal.box_subscription_stops'), '42501:%');
  PERFORM pg_temp.attendre('M7 écriture directe, clé serveur', pg_temp.faire('service',
    'UPDATE internal.box_subscription_stops SET notified_at = NULL'), '42501:%');
  IF (SELECT notified_at IS NOT NULL OR canceled_at IS NOT NULL FROM internal.box_subscription_stops WHERE id = v_id) THEN
    RAISE EXCEPTION 'M7 : un appel refusé a écrit';
  END IF;
END $t$;

-- ── M8 : mutations ───────────────────────────────────────────────────────────
-- Une écriture directe (rôle du rejeu) contre chaque contrainte.
CREATE FUNCTION pg_temp.direct(p_abo text, p_mode text, p_rang int, p_applique boolean DEFAULT true,
                               p_annule boolean DEFAULT false, p_annule_par boolean DEFAULT false,
                               p_notifie boolean DEFAULT false, p_annul_notifie boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO internal.box_subscription_stops (box_id, rang, stripe_subscription_id, mode, effective_at, created_by,
                                               applied_at, canceled_at, canceled_by, notified_at, canceled_notified_at)
  VALUES (pg_temp.b(2), p_rang, p_abo, p_mode, now(), pg_temp.u(0),
          CASE WHEN p_applique THEN now() END, CASE WHEN p_annule THEN now() END,
          CASE WHEN p_annule_par THEN pg_temp.u(0) END, CASE WHEN p_notifie THEN now() END,
          CASE WHEN p_annul_notifie THEN now() END);
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE || ': ' || SQLERRM;
END $$;

SELECT pg_temp.attendre('M8 contrainte mode',                     pg_temp.direct('sub_m1', 'demain', 50),                          '23514:%mode_check%');
SELECT pg_temp.attendre('M8 contrainte abonnement vide',          pg_temp.direct('  ', 'now', 50),                                 '23514:%abonnement_check%');
SELECT pg_temp.attendre('M8 contrainte rang (0)',                 pg_temp.direct('sub_m1', 'now', 0),                              '23514:%rang_check%');
SELECT pg_temp.attendre('M8 contrainte rang (doublon)',           pg_temp.direct('sub_m1', 'now', 1),                              '23505:%rang_unique%');
SELECT pg_temp.attendre('M8 annulation sans auteur',              pg_temp.direct('sub_m1', 'period_end', 50, true, true, false),   '23514:%annulation_check%');
SELECT pg_temp.attendre('M8 auteur d''annulation sans date',      pg_temp.direct('sub_m1', 'period_end', 50, true, false, true),   '23514:%annulation_check%');
SELECT pg_temp.attendre('M8 annulation d''un arrêt immédiat',     pg_temp.direct('sub_m1', 'now', 50, true, true, true),           '23514:%annulation_check%');
SELECT pg_temp.attendre('M8 annulation d''un arrêt non confirmé', pg_temp.direct('sub_m1', 'period_end', 50, false, true, true),   '23514:%annulation_check%');
SELECT pg_temp.attendre('M8 e-mail sans confirmation',            pg_temp.direct('sub_m1', 'now', 50, false, false, false, true),  '23514:%notification_check%');
SELECT pg_temp.attendre('M8 e-mail d''annulation sans annulation', pg_temp.direct('sub_m1', 'period_end', 50, true, false, false, false, true), '23514:%notification_check%');
SELECT pg_temp.attendre('M8 index : second arrêt du même abonnement', pg_temp.direct('sub_test_A', 'now', 50),                     '23505:%un_par_abonnement%');

SAVEPOINT mutation_contraintes;
ALTER TABLE internal.box_subscription_stops
  DROP CONSTRAINT box_subscription_stops_mode_check,
  DROP CONSTRAINT box_subscription_stops_abonnement_check,
  DROP CONSTRAINT box_subscription_stops_rang_check,
  DROP CONSTRAINT box_subscription_stops_rang_unique,
  DROP CONSTRAINT box_subscription_stops_annulation_check,
  DROP CONSTRAINT box_subscription_stops_notification_check;
SELECT pg_temp.attendre('M8 sans contrainte : mode',        pg_temp.direct('sub_m1', 'demain', 50), 'OK');
SELECT pg_temp.attendre('M8 sans contrainte : abonnement',  pg_temp.direct('  ', 'now', 51), 'OK');
SELECT pg_temp.attendre('M8 sans contrainte : rang 0',      pg_temp.direct('sub_m2', 'now', 0), 'OK');
SELECT pg_temp.attendre('M8 sans contrainte : rang doublon', pg_temp.direct('sub_m3', 'now', 1), 'OK');
SELECT pg_temp.attendre('M8 sans contrainte : annulation',  pg_temp.direct('sub_m4', 'now', 52, false, true, false), 'OK');
SELECT pg_temp.attendre('M8 sans contrainte : e-mail',      pg_temp.direct('sub_m5', 'now', 53, false, false, false, true, true), 'OK');
ROLLBACK TO SAVEPOINT mutation_contraintes;

-- Le contrôle de l'auteur suit le rôle du profil.
SAVEPOINT mutation_auteur;
UPDATE public.profiles SET role = 'super_admin' WHERE id = pg_temp.u(1);
SELECT pg_temp.attendre('M8 admin promu super-admin : annulation acceptée', pg_temp.annuler(1, 'sub_test_A', 1), '%"canceled_by": "%000000000001"%');
UPDATE public.profiles SET role = 'admin' WHERE id = pg_temp.u(0);
SELECT pg_temp.attendre('M8 super-admin rétrogradé : pose refusée', pg_temp.poser(2, 'sub_test_F', 'now', '0'), '42501: ARRET_AUTEUR_REFUSE%');
SELECT pg_temp.attendre('M8 super-admin rétrogradé : annulation refusée', pg_temp.annuler(1, 'sub_test_A', 0), '42501: ARRET_AUTEUR_REFUSE%');
ROLLBACK TO SAVEPOINT mutation_auteur;

-- Sans la reprise de la fonction, l'index refuse encore un second arrêt non
-- annulé du même abonnement et du même mode ; sans l'index non plus, il passe.
SAVEPOINT mutation_unicite;
DO $m$
BEGIN
  EXECUTE replace(pg_get_functiondef('public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid)'::regprocedure),
                  'AND mode = p_mode AND canceled_at IS NULL', 'AND mode = p_mode AND canceled_at IS NULL AND false');
END $m$;
SELECT pg_temp.attendre('M8 sans reprise : l''index refuse', pg_temp.poser(1, 'sub_test_A', 'period_end', '0'), '23505:%un_par_abonnement%');
DROP INDEX internal.box_subscription_stops_un_par_abonnement;
SELECT pg_temp.attendre('M8 sans reprise ni index : second arrêt', pg_temp.poser(1, 'sub_test_A', 'period_end', '0'), '%"rang": 4%');
ROLLBACK TO SAVEPOINT mutation_unicite;
SELECT pg_temp.attendre('M8 reprise rétablie', pg_temp.poser(1, 'sub_test_A', 'period_end', '0'), '%"rang": 1%');

-- Sans la condition « pas encore réservé », un second appel réserverait encore
-- (deux e-mails) ; sans la condition « confirmé », un arrêt non fait préviendrait.
SAVEPOINT mutation_reservation;
SELECT pg_temp.attendre('M8 réservation, avant mutation', pg_temp.reserver(pg_temp.id_de('sub_test_A', 'period_end'), 'arret'), 'true');
SELECT pg_temp.attendre('M8 réservation, second appel',   pg_temp.reserver(pg_temp.id_de('sub_test_A', 'period_end'), 'arret'), 'false');
DO $m$
BEGIN
  EXECUTE replace(pg_get_functiondef('public.reserver_notification_arret_box(uuid, text)'::regprocedure),
                  'AND applied_at IS NOT NULL AND notified_at IS NULL', '');
END $m$;
SELECT pg_temp.attendre('M8 sans condition : second appel réserve encore', pg_temp.reserver(pg_temp.id_de('sub_test_A', 'period_end'), 'arret'), 'true');
ROLLBACK TO SAVEPOINT mutation_reservation;

SAVEPOINT mutation_reservation_annulation;
DO $m$
BEGIN
  EXECUTE replace(pg_get_functiondef('public.reserver_notification_arret_box(uuid, text)'::regprocedure),
                  'AND canceled_at IS NOT NULL AND canceled_notified_at IS NULL', 'AND canceled_at IS NOT NULL');
END $m$;
SELECT pg_temp.attendre('M8 annulation sans condition : rejouée, réserve encore', pg_temp.reserver(
  (SELECT id FROM internal.box_subscription_stops WHERE canceled_notified_at IS NOT NULL LIMIT 1), 'annulation'), 'true');
ROLLBACK TO SAVEPOINT mutation_reservation_annulation;
SELECT pg_temp.attendre('M8 condition rétablie', pg_temp.reserver(
  (SELECT id FROM internal.box_subscription_stops WHERE canceled_notified_at IS NOT NULL LIMIT 1), 'annulation'), 'false');

-- Sans la condition « confirmé » de l'annulation, un arrêt seulement réservé s'annulerait.
SAVEPOINT mutation_annulation;
SELECT pg_temp.poser(2, 'sub_test_G', 'period_end', '0');
SELECT pg_temp.attendre('M8 annulation d''un arrêt réservé, avant mutation', pg_temp.annuler(2, 'sub_test_G', 0), 'NULL');
DO $m$
BEGIN
  EXECUTE replace(pg_get_functiondef('public.annuler_arret_abonnement_box(uuid, text, uuid)'::regprocedure),
                  'AND mode = ''period_end'' AND applied_at IS NOT NULL AND canceled_at IS NULL', 'AND canceled_at IS NULL');
END $m$;
SELECT pg_temp.attendre('M8 sans condition : la contrainte de table refuse encore', pg_temp.annuler(2, 'sub_test_G', 0), '23514:%annulation_check%');
ROLLBACK TO SAVEPOINT mutation_annulation;

-- La suppression d'une box emporte son journal (aucune ligne orpheline).
SAVEPOINT suppression_box;
DELETE FROM public.boxes WHERE id = pg_temp.b(2);
DO $t$
BEGIN
  IF EXISTS (SELECT 1 FROM internal.box_subscription_stops WHERE box_id = pg_temp.b(2))
     OR NOT EXISTS (SELECT 1 FROM internal.box_subscription_stops WHERE box_id = pg_temp.b(1)) THEN
    RAISE EXCEPTION 'M8 : journal orphelin, ou journal d''une autre box emporté';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT suppression_box;

-- ── R1 : retour arrière ──────────────────────────────────────────────────────
SAVEPOINT avant_retour;
\set ON_ERROR_STOP off
\echo '    (R1 : le refus attendu du retour arrière suit)'
\i supabase/retours/20270173000000_arret_abonnement_box.sql
\set ON_ERROR_STOP on
\if :ERROR
ROLLBACK TO SAVEPOINT avant_retour;
\else
\echo 'R1 : le retour arrière a agi alors que le journal n''est pas vide'
SELECT 1 / 0;
\endif

DELETE FROM internal.box_subscription_stops;
\i supabase/retours/20270173000000_arret_abonnement_box.sql
DO $r$
BEGIN
  IF to_regclass('internal.box_subscription_stops') IS NOT NULL
     OR to_regprocedure('public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid)') IS NOT NULL
     OR to_regprocedure('public.confirmer_arret_abonnement_box(uuid)') IS NOT NULL
     OR to_regprocedure('public.annuler_arret_abonnement_box(uuid, text, uuid)') IS NOT NULL
     OR to_regprocedure('public.reserver_notification_arret_box(uuid, text)') IS NOT NULL
     OR to_regprocedure('public.get_arret_abonnement_box(uuid)') IS NOT NULL
     OR EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                 WHERE n.nspname = 'internal' AND p.proname IN ('arret_en_jsonb', 'verrou_arret_box')) THEN
    RAISE EXCEPTION 'R1 : le retour arrière a laissé des objets';
  END IF;
END $r$;
-- La remise (20270172) et son journal ne sont pas touchés par ce retour arrière.
DO $r$
BEGIN
  IF to_regclass('internal.box_subscription_discounts') IS NULL
     OR to_regprocedure('public.retirer_remise_box(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'R1 : le retour arrière a retiré un objet d''un autre lot';
  END IF;
END $r$;

\echo '    M0 à M8 et R1 : ok'
ROLLBACK;
