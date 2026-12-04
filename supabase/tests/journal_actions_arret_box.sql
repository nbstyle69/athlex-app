-- ═════════════════════════════════════════════════════════════════════════════
-- Journal des actions sur les abonnements d'adhérents : arrêts et reprises
-- décidés par l'arrêt de l'abonnement AthleX d'une box
-- (migration 20270174, nbstyle69/AthleX-Manager#501)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Box B1 : gérant O1, coach C, athlètes M et M2. Box B2 : gérant O2, athlète
-- M3. Super-admin S, admin simple A. Arrêts de la box : X1 et X2 sur B1, Y sur
-- B2. Les écritures passent par `service_role`, comme le Manager.
--   K0  structure : colonne facultative sans clé étrangère, contraintes, index
--       NULLS NOT DISTINCT, deux déclencheurs, définition de la garde figée ;
--   K1  un super-admin est accepté comme auteur ; un coach, un admin simple
--       restent refusés ;
--   K2  aucun client n'écrit, pas même un super-admin connecté ;
--   K3  box_stop_id : un arrêt d'une autre box, ou inconnu, est refusé ;
--   K4  une reprise sans box_stop_id est refusée (par la garde, qui passe
--       avant la contrainte de table ; la contrainte est figée en K0) ;
--   K5  une reprise sans arrêt à reprendre est refusée ; une reprise d'un
--       arrêt du gérant est refusée ; d'un arrêt immédiat, d'une autre
--       adhésion, d'un autre abonnement, en mode immédiat : refusée ;
--   K6  un arrêt du gérant reste unique par abonnement ;
--   K7  arrêt (X1) → reprise (X1) → nouvel arrêt (X2) accepté ; seconde
--       reprise de X1 et second arrêt X1 refusés ;
--   K8  ajout seul intact : box_stop_id ne se change pas, une reprise ne se
--       supprime pas, notified_at se renseigne une fois ;
--   R1  retour arrière : refusé tant qu'une ligne porte un arrêt de box ou une
--       reprise ; ensuite joué, la garde redevient celle de la prod.
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Journal des actions : arrêts et reprises décidés par l''arrêt d''une box (AthleX-Manager#501)'

BEGIN;

CREATE FUNCTION pg_temp.u(c text, n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-' || c || '-' || lpad(n::text, 12, '0'))::uuid $$;

-- O1 1, O2 2, C 3, M 4, M2 5, M3 6, S 7, A 8.
INSERT INTO auth.users (id) SELECT pg_temp.u('a174', n) FROM generate_series(1, 8) n;
INSERT INTO public.profiles (id, email, username, role)
SELECT pg_temp.u('a174', n), 'jk-' || n || '@test.invalid', 'jk_' || n,
       CASE n WHEN 7 THEN 'super_admin' WHEN 8 THEN 'admin' WHEN 1 THEN 'box_owner' WHEN 2 THEN 'box_owner' ELSE 'member' END
  FROM generate_series(1, 8) n;
INSERT INTO public.boxes (id, name, invite_code, owner_id) VALUES
  (pg_temp.u('b174', 1), 'Box K1', 'JK174A', pg_temp.u('a174', 1)),
  (pg_temp.u('b174', 2), 'Box K2', 'JK174B', pg_temp.u('a174', 2));
INSERT INTO public.box_members (id, box_id, member_id, role, status) VALUES
  (pg_temp.u('d174', 1), pg_temp.u('b174', 1), pg_temp.u('a174', 1), 'owner',  'active'),
  (pg_temp.u('d174', 3), pg_temp.u('b174', 1), pg_temp.u('a174', 3), 'coach',  'active'),
  (pg_temp.u('d174', 4), pg_temp.u('b174', 1), pg_temp.u('a174', 4), 'member', 'active'),
  (pg_temp.u('d174', 5), pg_temp.u('b174', 1), pg_temp.u('a174', 5), 'member', 'active'),
  (pg_temp.u('d174', 2), pg_temp.u('b174', 2), pg_temp.u('a174', 2), 'owner',  'active'),
  (pg_temp.u('d174', 6), pg_temp.u('b174', 2), pg_temp.u('a174', 6), 'member', 'active');
-- Arrêts de la box : X1 (rang 1) et X2 (rang 2) sur B1, Y sur B2.
INSERT INTO internal.box_subscription_stops (id, box_id, rang, stripe_subscription_id, mode, effective_at, created_by, applied_at) VALUES
  (pg_temp.u('e174', 1), pg_temp.u('b174', 1), 1, 'sub_boxK1', 'period_end', now(), pg_temp.u('a174', 7), now()),
  (pg_temp.u('e174', 2), pg_temp.u('b174', 1), 2, 'sub_boxK1', 'now', now(), pg_temp.u('a174', 7), now()),
  (pg_temp.u('e174', 3), pg_temp.u('b174', 2), 1, 'sub_boxK2', 'period_end', now(), pg_temp.u('a174', 7), now());

SAVEPOINT avant_lignes;

-- Ajoute une ligne par la clé serveur ; rend 'OK' ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.ajout(p_box int, p_bm int, p_membre int, p_action text, p_mode text, p_sub text,
                              p_auteur int, p_arret int, p_qui text DEFAULT 'service_role')
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  v text := 'OK';
  -- Calculés avant le changement de rôle : les fonctions pg_temp ne sont pas ouvertes aux rôles de l'API.
  v_box uuid := pg_temp.u('b174', p_box);
  v_bm uuid := pg_temp.u('d174', p_bm);
  v_membre uuid := pg_temp.u('a174', p_membre);
  v_auteur uuid := pg_temp.u('a174', p_auteur);
  v_arret uuid := CASE WHEN p_arret IS NULL THEN NULL ELSE pg_temp.u('e174', p_arret) END;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_auteur::text, true);
  PERFORM set_config('role', p_qui, true);
  BEGIN
    INSERT INTO public.box_member_subscription_actions
      (box_id, box_member_id, member_id, action, mode, stripe_subscription_id, actor_id, box_stop_id)
    VALUES (v_box, v_bm, v_membre, p_action, p_mode, p_sub, v_auteur, v_arret);
  EXCEPTION WHEN OTHERS THEN v := SQLSTATE || ': ' || SQLERRM;
  END;
  PERFORM set_config('role', 'none', true);
  RETURN v;
END $$;

CREATE FUNCTION pg_temp.attendre(p_cas text, p_obtenu text, p_attendu text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_obtenu IS NULL OR p_obtenu NOT LIKE p_attendu THEN
    RAISE EXCEPTION '% : attendu « % », obtenu « % »', p_cas, p_attendu, p_obtenu;
  END IF;
END $$;

-- ── K0 : structure ───────────────────────────────────────────────────────────
DO $t$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
                   AND column_name = 'box_stop_id' AND data_type = 'uuid' AND is_nullable = 'YES')
     -- 20270175 : seules member_id et actor_id ont une clé étrangère (profils, ON DELETE SET NULL) ; box_stop_id n'en a pas.
     OR EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.box_member_subscription_actions'::regclass AND contype = 'f'
                  AND pg_get_constraintdef(oid) NOT IN ('FOREIGN KEY (member_id) REFERENCES profiles(id) ON DELETE SET NULL',
                                                        'FOREIGN KEY (actor_id) REFERENCES profiles(id) ON DELETE SET NULL')) THEN
    RAISE EXCEPTION 'K0 : colonne box_stop_id absente, obligatoire, ou clé étrangère inattendue';
  END IF;
  IF (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_member_subscription_actions_action_check')
       IS DISTINCT FROM 'CHECK ((action = ANY (ARRAY[''stop''::text, ''reprise''::text])))'
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_member_subscription_actions_reprise_check')
       IS DISTINCT FROM 'CHECK (((action <> ''reprise''::text) OR (box_stop_id IS NOT NULL)))' THEN
    RAISE EXCEPTION 'K0 : contraintes d''action inattendues';
  END IF;
  -- 20270175 : le motif entre dans la clé (vide pour les arrêts du gérant et de la box : unicité inchangée).
  IF (SELECT indexdef FROM pg_indexes WHERE indexname = 'box_member_subscription_actions_stripe_unique')
       IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id, action, box_stop_id, motif) NULLS NOT DISTINCT WHERE (stripe_subscription_id IS NOT NULL)' THEN
    RAISE EXCEPTION 'K0 : index d''unicité inattendu';
  END IF;
  IF (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.box_member_subscription_actions'::regclass AND NOT tgisinternal
        AND tgenabled = 'O' AND tgfoid = 'internal.box_member_subscription_actions_gardes()'::regprocedure) <> 2 THEN
    RAISE EXCEPTION 'K0 : les deux déclencheurs de la garde ne sont plus là, ou plus actifs';
  END IF;
  -- Droits inchangés : lecture seule pour authenticated, rien pour anon, ni DELETE ni TRUNCATE pour la clé serveur.
  IF has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'UPDATE')
     OR has_table_privilege('anon', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('anon', 'public.box_member_subscription_actions', 'SELECT')
     OR has_table_privilege('service_role', 'public.box_member_subscription_actions', 'DELETE')
     OR has_table_privilege('service_role', 'public.box_member_subscription_actions', 'TRUNCATE')
     OR NOT has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.box_member_subscription_actions', 'INSERT') THEN
    RAISE EXCEPTION 'K0 : droits du journal changés';
  END IF;
  -- La définition de la garde est figée : toute retouche passe par une migration (redéfinie par 20270175).
  IF md5(replace(pg_get_functiondef('internal.box_member_subscription_actions_gardes()'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'cfce448ae8e4c907a0c3b34b0b53b25f' THEN
    RAISE EXCEPTION 'K0 : la garde n''est plus celle de 20270175 (md5 %)',
      md5(replace(pg_get_functiondef('internal.box_member_subscription_actions_gardes()'::regprocedure), chr(13), ''));
  END IF;
END $t$;

-- ── K1 : auteurs ─────────────────────────────────────────────────────────────
SELECT pg_temp.attendre('K1 super-admin auteur', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K1', 7, 1), 'OK');
SELECT pg_temp.attendre('K1 super-admin auteur, sans arrêt de box (archivage)', pg_temp.ajout(1, 5, 5, 'stop', 'period_end', 'sub_K1b', 7, NULL), 'OK');
SELECT pg_temp.attendre('K1 gérant auteur', pg_temp.ajout(2, 6, 6, 'stop', 'period_end', 'sub_K1c', 2, NULL), 'OK');
SELECT pg_temp.attendre('K1 coach refusé', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K1d', 3, NULL), '42501: JOURNAL_ARRET: l''auteur%');
SELECT pg_temp.attendre('K1 admin simple refusé', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K1e', 8, 1), '42501: JOURNAL_ARRET: l''auteur%');
SELECT pg_temp.attendre('K1 gérant d''une autre box refusé', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K1f', 2, NULL), '42501: JOURNAL_ARRET: l''auteur%');

-- ── K2 : aucun client n'écrit ────────────────────────────────────────────────
SELECT pg_temp.attendre('K2 super-admin connecté', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K2', 7, 1, 'authenticated'), '42501:%');
SELECT pg_temp.attendre('K2 gérant connecté', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K2', 1, NULL, 'authenticated'), '42501:%');
SELECT pg_temp.attendre('K2 anon', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K2', 7, 1, 'anon'), '42501:%');

-- ── K3 : l'arrêt de box désigné est un arrêt de CETTE box ────────────────────
SELECT pg_temp.attendre('K3 arrêt d''une autre box', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K3', 7, 3), '23503: JOURNAL_ARRET: l''arrêt de box%');
SELECT pg_temp.attendre('K3 arrêt inconnu', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K3', 7, 99), '23503: JOURNAL_ARRET: l''arrêt de box%');

-- ── K4 / K5 : reprises refusées ──────────────────────────────────────────────
SELECT pg_temp.attendre('K4 reprise sans box_stop_id (la garde passe avant la contrainte, figée en K0)', pg_temp.ajout(1, 4, 4, 'reprise', 'period_end', 'sub_K1', 7, NULL), '23514:%');
SELECT pg_temp.attendre('K5 reprise sans arrêt à reprendre', pg_temp.ajout(1, 5, 5, 'reprise', 'period_end', 'sub_K5', 7, 1), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 reprise d''un arrêt du gérant', pg_temp.ajout(2, 6, 6, 'reprise', 'period_end', 'sub_K1c', 7, 3), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 reprise d''un arrêt sans box (archivage)', pg_temp.ajout(1, 5, 5, 'reprise', 'period_end', 'sub_K1b', 7, 1), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 reprise d''une autre adhésion', pg_temp.ajout(1, 5, 5, 'reprise', 'period_end', 'sub_K1', 7, 1), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 reprise d''un autre abonnement', pg_temp.ajout(1, 4, 4, 'reprise', 'period_end', 'sub_autre', 7, 1), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 reprise portant un autre arrêt de la box', pg_temp.ajout(1, 4, 4, 'reprise', 'period_end', 'sub_K1', 7, 2), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 reprise en mode immédiat', pg_temp.ajout(1, 4, 4, 'reprise', 'now', 'sub_K1', 7, 1), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 arrêt immédiat (impayé) par la box', pg_temp.ajout(1, 5, 5, 'stop', 'now', 'sub_K5i', 7, 2), 'OK');
SELECT pg_temp.attendre('K5 reprise d''un arrêt immédiat', pg_temp.ajout(1, 5, 5, 'reprise', 'now', 'sub_K5i', 7, 2), '23514: JOURNAL_ARRET: reprise sans arrêt%');
SELECT pg_temp.attendre('K5 reprise d''un arrêt immédiat, en fin de période', pg_temp.ajout(1, 5, 5, 'reprise', 'period_end', 'sub_K5i', 7, 2), '23514: JOURNAL_ARRET: reprise sans arrêt%');

-- ── K6 : un arrêt du gérant reste unique ─────────────────────────────────────
SELECT pg_temp.attendre('K6 second arrêt du gérant, même abonnement', pg_temp.ajout(2, 6, 6, 'stop', 'now', 'sub_K1c', 2, NULL), '23505:%stripe_unique%');
SELECT pg_temp.attendre('K6 sans abonnement Stripe : plusieurs lignes possibles', pg_temp.ajout(2, 6, 6, 'stop', 'now', NULL, 2, NULL), 'OK');
SELECT pg_temp.attendre('K6 sans abonnement Stripe : encore une', pg_temp.ajout(2, 6, 6, 'stop', 'now', NULL, 2, NULL), 'OK');

-- ── K7 : arrêt → reprise → nouvel arrêt ──────────────────────────────────────
SELECT pg_temp.attendre('K7 reprise de X1', pg_temp.ajout(1, 4, 4, 'reprise', 'period_end', 'sub_K1', 7, 1), 'OK');
SELECT pg_temp.attendre('K7 nouvel arrêt X2 du même abonnement', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K1', 7, 2), 'OK');
SELECT pg_temp.attendre('K7 reprise de X2', pg_temp.ajout(1, 4, 4, 'reprise', 'period_end', 'sub_K1', 7, 2), 'OK');
SELECT pg_temp.attendre('K7 seconde reprise de X1', pg_temp.ajout(1, 4, 4, 'reprise', 'period_end', 'sub_K1', 7, 1), '23505:%stripe_unique%');
SELECT pg_temp.attendre('K7 second arrêt X1', pg_temp.ajout(1, 4, 4, 'stop', 'period_end', 'sub_K1', 7, 1), '23505:%stripe_unique%');
SELECT pg_temp.attendre('K7 le gérant arrête ensuite le même abonnement', pg_temp.ajout(1, 4, 4, 'stop', 'now', 'sub_K1', 1, NULL), 'OK');

-- ── K8 : ajout seul intact ───────────────────────────────────────────────────
DO $t$
DECLARE v_id uuid; v_ok boolean; v_autre uuid := pg_temp.u('e174', 3);  -- arrêt sans reprise : seule la garde peut refuser
BEGIN
  SELECT id INTO v_id FROM public.box_member_subscription_actions WHERE action = 'reprise' AND box_stop_id = pg_temp.u('e174', 1);
  PERFORM set_config('role', 'service_role', true);
  v_ok := false;
  BEGIN UPDATE public.box_member_subscription_actions SET box_stop_id = v_autre WHERE id = v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_ok := SQLERRM LIKE 'APPEND_ONLY%'; END;
  IF NOT v_ok THEN RAISE EXCEPTION 'K8 : box_stop_id a pu changer'; END IF;
  v_ok := false;
  BEGIN UPDATE public.box_member_subscription_actions SET box_stop_id = NULL WHERE id = v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_ok := SQLERRM LIKE 'APPEND_ONLY%'; END;
  IF NOT v_ok THEN RAISE EXCEPTION 'K8 : box_stop_id a pu être effacé'; END IF;
  v_ok := false;
  BEGIN UPDATE public.box_member_subscription_actions SET notified_at = now(), box_stop_id = v_autre WHERE id = v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_ok := SQLERRM LIKE 'APPEND_ONLY%'; END;
  IF NOT v_ok THEN RAISE EXCEPTION 'K8 : box_stop_id a pu changer avec notified_at'; END IF;
  UPDATE public.box_member_subscription_actions SET notified_at = now() WHERE id = v_id;
  PERFORM set_config('role', 'none', true);
  v_ok := false;
  BEGIN DELETE FROM public.box_member_subscription_actions WHERE id = v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_ok := SQLERRM LIKE 'APPEND_ONLY%'; END;
  IF NOT v_ok THEN RAISE EXCEPTION 'K8 : une reprise a pu être supprimée'; END IF;
  IF (SELECT notified_at IS NULL FROM public.box_member_subscription_actions WHERE id = v_id) THEN
    RAISE EXCEPTION 'K8 : notified_at ne s''est pas renseigné';
  END IF;
END $t$;

-- ── R1 : retour arrière ──────────────────────────────────────────────────────
-- Refusé avec un seul arrêt de box au journal (sans reprise : l'ancienne
-- contrainte d'action ne suffirait pas à le refuser, seule la garde le fait).
ROLLBACK TO SAVEPOINT avant_lignes;
INSERT INTO public.box_member_subscription_actions (box_id, box_member_id, member_id, action, mode, stripe_subscription_id, actor_id, box_stop_id)
VALUES (pg_temp.u('b174', 1), pg_temp.u('d174', 4), pg_temp.u('a174', 4), 'stop', 'period_end', 'sub_R1x', pg_temp.u('a174', 7), pg_temp.u('e174', 1));
SAVEPOINT avant_retour;
\set ON_ERROR_STOP off
\echo '    (R1 : le refus attendu du retour arrière suit)'
-- D'abord le retour de 20270175, qui s'appuie sur ce journal (ordre inverse des migrations).
\i supabase/retours/20270175000000_journal_depart_adherent.sql
\i supabase/retours/20270174000000_journal_actions_arret_box.sql
\set ON_ERROR_STOP on
\if :ERROR
ROLLBACK TO SAVEPOINT avant_retour;
\else
\echo 'R1 : le retour arrière a agi alors que des lignes portent un arrêt de box'
SELECT 1 / 0;
\endif

-- Sans ces lignes (retour à l'état d'avant les essais), le retour arrière passe.
ROLLBACK TO SAVEPOINT avant_lignes;
INSERT INTO public.box_member_subscription_actions (box_id, box_member_id, member_id, action, mode, stripe_subscription_id, actor_id)
VALUES (pg_temp.u('b174', 1), pg_temp.u('d174', 4), pg_temp.u('a174', 4), 'stop', 'period_end', 'sub_R1', pg_temp.u('a174', 7));
\i supabase/retours/20270175000000_journal_depart_adherent.sql
\i supabase/retours/20270174000000_journal_actions_arret_box.sql
DO $r$
BEGIN
  IF md5(replace(pg_get_functiondef('internal.box_member_subscription_actions_gardes()'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'd05cf020e67052cc9a408a88bc0d464a' THEN
    RAISE EXCEPTION 'R1 : la garde n''est pas revenue à celle de la prod';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions' AND column_name = 'box_stop_id')
     OR EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'box_member_subscription_actions_reprise_check')
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_member_subscription_actions_action_check') IS DISTINCT FROM 'CHECK ((action = ''stop''::text))'
     OR (SELECT indexdef FROM pg_indexes WHERE indexname = 'box_member_subscription_actions_stripe_unique')
          IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id, action) WHERE (stripe_subscription_id IS NOT NULL)'
     OR (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.box_member_subscription_actions'::regclass AND NOT tgisinternal) <> 2 THEN
    RAISE EXCEPTION 'R1 : le journal n''est pas revenu à l''état de 20270120';
  END IF;
  -- La ligne d'un super-admin sans arrêt de box reste ; l'ancienne garde refuse de nouveau un super-admin.
  IF NOT EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE stripe_subscription_id = 'sub_R1') THEN
    RAISE EXCEPTION 'R1 : une ligne a disparu';
  END IF;
END $r$;
DO $r$
DECLARE v_ok boolean := false;
BEGIN
  BEGIN
    INSERT INTO public.box_member_subscription_actions (box_id, box_member_id, member_id, action, mode, stripe_subscription_id, actor_id)
    VALUES (pg_temp.u('b174', 1), pg_temp.u('d174', 5), pg_temp.u('a174', 5), 'stop', 'period_end', 'sub_R1b', pg_temp.u('a174', 7));
  EXCEPTION WHEN insufficient_privilege THEN v_ok := SQLERRM LIKE 'JOURNAL_ARRET: l''auteur%';
  END;
  IF NOT v_ok THEN RAISE EXCEPTION 'R1 : l''ancienne garde accepte un super-admin'; END IF;
END $r$;

\echo '    K0 à K8 et R1 : ok'
ROLLBACK;
