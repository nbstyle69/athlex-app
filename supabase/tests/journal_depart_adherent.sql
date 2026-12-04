-- ═════════════════════════════════════════════════════════════════════════════
-- Journal des actions : arrêt décidé par l'adhérent lui-même, et notification
-- « member_left » au gérant (migration 20270175, athlex-app #673, PR 1)
--
-- Rejoué par `scripts/db-replay.sh`, donc par la CI sur chaque PR.
-- Box B1 : gérant O1, coach C, adhérents M (abonnement sub_M) et M2 (sub_M2),
-- M3 sans abonnement. Super-admin S. Arrêt de box X sur B1. Les écritures
-- passent par `service_role`, comme le Manager (clé serveur).
--   D0  structure figée : colonnes, contraintes, clés étrangères en SET NULL,
--       index, déclencheurs, définitions (md5) de la garde et du dépôt, droits ;
--   D1  l'adhérent est accepté comme auteur seulement pour un arrêt « adherent »,
--       sur sa propre adhésion et l'abonnement qu'elle porte ; un arrêt
--       « adherent » n'a jamais un autre auteur ; forme imposée (fin de
--       période, stop, sans arrêt de box) ; motif inconnu refusé ;
--   D2  un seul arrêt « adherent » par abonnement ; un arrêt du gérant sur le
--       même abonnement, avant ou après, n'entre pas en collision ; le gérant
--       reste unique ;
--   D3  une ligne survit à l'effacement de l'adhésion et à la suppression du
--       compte (membre et auteur) : seules member_id / actor_id deviennent
--       vides ; les arrêts du gérant aussi ;
--   D4  aucun client n'écrit (adhérent connecté, anon), ni dans le journal ni
--       dans la file ; la clé serveur ne supprime pas ; la file reste en
--       lecture seule pour la clé serveur ;
--   D5  suivi : applied_at, email_claimed_at, notified_at une fois chacun,
--       dans l'ordre ; rien d'autre ne change ; une référence ne se vide pas
--       tant que le profil existe ; pas de suivi sur un arrêt du gérant ;
--   D6  file : « member_left » accepté, type inconnu refusé ; un dépôt par
--       arrêt « adherent » fait (à l'insertion déjà faite ou à applied_at),
--       aucun avant, aucun pour un arrêt du gérant, aucun en double ; la
--       notification survit à la suppression du compte du membre ;
--   M   mutations : chaque contrôle ci-dessus échoue quand on retire ce qu'il
--       prouve ; les définitions reviennent ensuite au fichier ;
--   R   retour arrière : refusé tant qu'une ligne porte le suivi du départ ou
--       qu'un « member_left » est en file ; ensuite joué, journal, file et
--       dépôt reviennent à la prod (md5).
-- Tout est joué dans une transaction annulée : rien ne subsiste.
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\echo '==> Journal des actions : arrêt par l''adhérent, notification member_left (athlex-app #673)'

BEGIN;

CREATE FUNCTION pg_temp.u(c text, n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS
  $$ SELECT ('00000000-0000-4000-' || c || '-' || lpad(n::text, 12, '0'))::uuid $$;

-- O1 1, C 3, M 4, M2 5, M3 6, S 7.
INSERT INTO auth.users (id) SELECT pg_temp.u('a175', n) FROM generate_series(1, 7) n;
INSERT INTO public.profiles (id, email, username, role)
SELECT pg_temp.u('a175', n), 'jd-' || n || '@test.invalid', 'jd_' || n,
       CASE n WHEN 7 THEN 'super_admin' WHEN 1 THEN 'box_owner' ELSE 'member' END
  FROM generate_series(1, 7) n;
INSERT INTO public.boxes (id, name, invite_code, owner_id) VALUES
  (pg_temp.u('b175', 1), 'Box D1', 'JD175A', pg_temp.u('a175', 1));
INSERT INTO public.box_members (id, box_id, member_id, role, status, subscription_status, stripe_subscription_id) VALUES
  (pg_temp.u('d175', 1), pg_temp.u('b175', 1), pg_temp.u('a175', 1), 'owner',  'active', NULL, NULL),
  (pg_temp.u('d175', 3), pg_temp.u('b175', 1), pg_temp.u('a175', 3), 'coach',  'active', NULL, NULL),
  (pg_temp.u('d175', 4), pg_temp.u('b175', 1), pg_temp.u('a175', 4), 'member', 'active', 'active', 'sub_M'),
  (pg_temp.u('d175', 5), pg_temp.u('b175', 1), pg_temp.u('a175', 5), 'member', 'active', 'active', 'sub_M2'),
  (pg_temp.u('d175', 6), pg_temp.u('b175', 1), pg_temp.u('a175', 6), 'member', 'active', NULL, NULL);
INSERT INTO internal.box_subscription_stops (id, box_id, rang, stripe_subscription_id, mode, effective_at, created_by, applied_at) VALUES
  (pg_temp.u('e175', 1), pg_temp.u('b175', 1), 1, 'sub_boxD1', 'period_end', now(), pg_temp.u('a175', 7), now());

SAVEPOINT avant_lignes;

-- Ajoute une ligne ; rend 'OK' ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.ajout(p_bm int, p_membre int, p_auteur int, p_motif text, p_sub text,
                              p_mode text DEFAULT 'period_end', p_action text DEFAULT 'stop',
                              p_arret int DEFAULT NULL, p_qui text DEFAULT 'service_role', p_fait boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  v text := 'OK';
  v_box uuid := pg_temp.u('b175', 1);
  v_bm uuid := pg_temp.u('d175', p_bm);
  v_membre uuid := pg_temp.u('a175', p_membre);
  v_auteur uuid := pg_temp.u('a175', p_auteur);
  v_arret uuid := CASE WHEN p_arret IS NULL THEN NULL ELSE pg_temp.u('e175', p_arret) END;
  v_fait timestamptz := CASE WHEN p_fait THEN now() END;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_auteur::text, true);
  PERFORM set_config('role', p_qui, true);
  BEGIN
    INSERT INTO public.box_member_subscription_actions
      (box_id, box_member_id, member_id, action, mode, stripe_subscription_id, actor_id, box_stop_id, motif, applied_at)
    VALUES (v_box, v_bm, v_membre, p_action, p_mode, p_sub, v_auteur, v_arret, p_motif, v_fait);
  EXCEPTION WHEN OTHERS THEN v := SQLSTATE || ': ' || SQLERRM;
  END;
  PERFORM set_config('role', 'none', true);
  RETURN v;
END $$;

-- Exécute une requête sous un rôle ; rend 'OK' ou « SQLSTATE: message ».
CREATE FUNCTION pg_temp.faire(p_sql text, p_qui text DEFAULT 'service_role', p_sub int DEFAULT 4) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text := 'OK'; v_sub uuid := pg_temp.u('a175', p_sub);
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_sub::text, true);
  PERFORM set_config('role', p_qui, true);
  BEGIN EXECUTE p_sql;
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

CREATE FUNCTION pg_temp.def(p_fn text) RETURNS text LANGUAGE sql AS
  $$ SELECT pg_get_functiondef(p_fn::regprocedure) $$;
-- Redéfinit une fonction en remplaçant un passage, qui doit exister.
CREATE FUNCTION pg_temp.muter(p_fn text, p_de text, p_vers text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v text := pg_temp.def(p_fn);
BEGIN
  IF strpos(v, p_de) = 0 THEN RAISE EXCEPTION 'mutation : passage introuvable dans % : %', p_fn, p_de; END IF;
  EXECUTE replace(v, p_de, p_vers);
END $$;

CREATE FUNCTION pg_temp.ligne(p_sub text, p_motif text) RETURNS uuid LANGUAGE sql AS
  $$ SELECT id FROM public.box_member_subscription_actions WHERE stripe_subscription_id = p_sub AND motif IS NOT DISTINCT FROM p_motif $$;

CREATE FUNCTION pg_temp.nb_depart(p_ref uuid) RETURNS int LANGUAGE sql AS
  $$ SELECT count(*)::int FROM public.box_manager_notifications WHERE type = 'member_left' AND event_ref = p_ref::text $$;

-- ── D0 : structure figée ─────────────────────────────────────────────────────
DO $t$
DECLARE v text;
BEGIN
  IF (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
        AND is_nullable = 'YES'
        AND ((column_name = 'motif' AND data_type = 'text') OR (column_name IN ('applied_at', 'email_claimed_at') AND data_type = 'timestamp with time zone')
             OR (column_name IN ('member_id', 'actor_id') AND data_type = 'uuid'))) <> 5
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_manager_notifications'
                     AND column_name = 'member_id' AND is_nullable = 'YES') THEN
    RAISE EXCEPTION 'D0 : colonnes inattendues';
  END IF;
  SELECT string_agg(conname || ' = ' || pg_get_constraintdef(oid), E'\n' ORDER BY conname) INTO v
    FROM pg_constraint
   WHERE (conrelid = 'public.box_member_subscription_actions'::regclass
          AND conname IN ('box_member_subscription_actions_motif_check', 'box_member_subscription_actions_adherent_check',
                          'box_member_subscription_actions_suivi_check', 'box_member_subscription_actions_member_id_fkey',
                          'box_member_subscription_actions_actor_id_fkey'))
      OR (conrelid = 'public.box_manager_notifications'::regclass
          AND conname IN ('box_manager_notifications_type_check', 'box_manager_notifications_member_id_fkey'));
  IF md5(v) IS DISTINCT FROM 'c80d025a66cc21550a89e37312913be0' THEN
    RAISE EXCEPTION 'D0 : contraintes changées (md5 %) :%', md5(v), E'\n' || v;
  END IF;
  -- Le journal n'a de clé étrangère que vers les profils (box, adhésion, arrêt de box : aucune).
  IF (SELECT count(*) FROM pg_constraint WHERE conrelid = 'public.box_member_subscription_actions'::regclass AND contype = 'f') <> 2 THEN
    RAISE EXCEPTION 'D0 : clés étrangères du journal inattendues';
  END IF;
  SELECT string_agg(indexname || ' = ' || indexdef, E'\n' ORDER BY indexname) INTO v
    FROM pg_indexes WHERE schemaname = 'public' AND tablename = 'box_member_subscription_actions';
  IF md5(v) IS DISTINCT FROM '605791bb3df4a995d6991327785fef84' THEN
    RAISE EXCEPTION 'D0 : index du journal changés (md5 %) :%', md5(v), E'\n' || v;
  END IF;
  SELECT string_agg(tgname || ' = ' || pg_get_triggerdef(oid), E'\n' ORDER BY tgname) INTO v
    FROM pg_trigger WHERE tgrelid = 'public.box_member_subscription_actions'::regclass AND NOT tgisinternal AND tgenabled = 'O';
  IF md5(v) IS DISTINCT FROM '6f25287ae9cbcd2f1c1691bcdccc746c' THEN
    RAISE EXCEPTION 'D0 : déclencheurs du journal changés (md5 %) :%', md5(v), E'\n' || v;
  END IF;
  -- Définitions figées : toute retouche passe par une migration.
  IF md5(replace(pg_temp.def('internal.box_member_subscription_actions_gardes()'), chr(13), '')) IS DISTINCT FROM 'cfce448ae8e4c907a0c3b34b0b53b25f'
     OR md5(replace(pg_temp.def('internal.filer_notification_gerant()'), chr(13), '')) IS DISTINCT FROM 'ef6e6ca90dfab7a129f29203a39a2b05' THEN
    RAISE EXCEPTION 'D0 : la garde (md5 %) ou le dépôt (md5 %) ne sont plus ceux de 20270175',
      md5(replace(pg_temp.def('internal.box_member_subscription_actions_gardes()'), chr(13), '')),
      md5(replace(pg_temp.def('internal.filer_notification_gerant()'), chr(13), ''));
  END IF;
  -- Droits : journal en lecture seule pour authenticated, rien pour anon, la clé serveur
  -- ajoute et met à jour sans supprimer ; file en lecture seule pour la clé serveur.
  IF has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'DELETE')
     OR has_table_privilege('anon', 'public.box_member_subscription_actions', 'SELECT')
     OR has_table_privilege('anon', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('service_role', 'public.box_member_subscription_actions', 'DELETE')
     OR has_table_privilege('service_role', 'public.box_member_subscription_actions', 'TRUNCATE')
     OR NOT has_table_privilege('service_role', 'public.box_member_subscription_actions', 'INSERT')
     OR NOT has_table_privilege('service_role', 'public.box_member_subscription_actions', 'UPDATE')
     OR has_table_privilege('service_role', 'public.box_manager_notifications', 'INSERT')
     OR has_table_privilege('authenticated', 'public.box_manager_notifications', 'INSERT')
     OR has_table_privilege('anon', 'public.box_manager_notifications', 'INSERT')
     OR has_function_privilege('authenticated', 'internal.filer_notification_gerant()', 'EXECUTE')
     OR has_function_privilege('anon', 'internal.filer_notification_gerant()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'internal.box_member_subscription_actions_gardes()', 'EXECUTE') THEN
    RAISE EXCEPTION 'D0 : droits du journal ou de la file changés';
  END IF;
END $t$;

-- ── D1 : l'adhérent comme auteur ─────────────────────────────────────────────
SELECT pg_temp.attendre('D1 adhérent, sa propre adhésion, motif adherent', pg_temp.ajout(4, 4, 4, 'adherent', 'sub_M'), 'OK');
SELECT pg_temp.attendre('D1 adhérent sur l''adhésion d''un autre', pg_temp.ajout(5, 5, 4, 'adherent', 'sub_M2'), '42501: JOURNAL_ARRET: un arrêt « adherent » a pour auteur%');
SELECT pg_temp.attendre('D1 adhérent sans motif', pg_temp.ajout(5, 5, 5, NULL, 'sub_M2'), '42501: JOURNAL_ARRET: l''auteur%');
SELECT pg_temp.attendre('D1 adhérent sur un abonnement qui n''est pas celui de l''adhésion', pg_temp.ajout(5, 5, 5, 'adherent', 'sub_M'), '23503: JOURNAL_ARRET: l''abonnement n''est pas celui%');
SELECT pg_temp.attendre('D1 adhérent sans abonnement en ligne', pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3'), '23503: JOURNAL_ARRET: l''abonnement n''est pas celui%');
SELECT pg_temp.attendre('D1 motif adherent, auteur gérant', pg_temp.ajout(5, 5, 1, 'adherent', 'sub_M2'), '42501: JOURNAL_ARRET: un arrêt « adherent » a pour auteur%');
SELECT pg_temp.attendre('D1 motif adherent, auteur super-admin', pg_temp.ajout(5, 5, 7, 'adherent', 'sub_M2'), '42501: JOURNAL_ARRET: un arrêt « adherent » a pour auteur%');
SELECT pg_temp.attendre('D1 motif adherent en arrêt immédiat', pg_temp.ajout(5, 5, 5, 'adherent', 'sub_M2', 'now'), '23514:%adherent_check%');
SELECT pg_temp.attendre('D1 motif adherent sur un arrêt de box', pg_temp.ajout(5, 5, 5, 'adherent', 'sub_M2', 'period_end', 'stop', 1), '23514:%adherent_check%');
SELECT pg_temp.attendre('D1 motif adherent en reprise', pg_temp.ajout(5, 5, 5, 'adherent', 'sub_M2', 'period_end', 'reprise', 1), '23514:%');
SELECT pg_temp.attendre('D1 motif inconnu (auteur gérant)', pg_temp.ajout(5, 5, 1, 'autre', 'sub_M2'), '23514:%motif_check%');
SELECT pg_temp.attendre('D1 le gérant reste auteur sans motif', pg_temp.ajout(6, 6, 1, NULL, NULL, 'now'), 'OK');
SELECT pg_temp.attendre('D1 le coach reste refusé', pg_temp.ajout(6, 6, 3, NULL, NULL, 'now'), '42501: JOURNAL_ARRET: l''auteur%');

-- ── D2 : un seul arrêt « adherent » par abonnement ───────────────────────────
SELECT pg_temp.attendre('D2 second arrêt adherent, même abonnement', pg_temp.ajout(4, 4, 4, 'adherent', 'sub_M'), '23505:%');
SELECT pg_temp.attendre('D2 arrêt du gérant après celui de l''adhérent', pg_temp.ajout(4, 4, 1, NULL, 'sub_M'), 'OK');
SELECT pg_temp.attendre('D2 second arrêt du gérant', pg_temp.ajout(4, 4, 1, NULL, 'sub_M', 'now'), '23505:%stripe_unique%');
SELECT pg_temp.attendre('D2 arrêt du gérant d''abord (sub_M2)', pg_temp.ajout(5, 5, 1, NULL, 'sub_M2'), 'OK');
SELECT pg_temp.attendre('D2 puis l''adhérent complète le journal (déjà fait)', pg_temp.ajout(5, 5, 5, 'adherent', 'sub_M2', p_fait => true), 'OK');
SELECT pg_temp.attendre('D2 arrêt de box du même abonnement', pg_temp.ajout(5, 5, 7, NULL, 'sub_M2', 'period_end', 'stop', 1), 'OK');

-- ── D6 (dépôt) : un par arrêt adherent fait, aucun avant, aucun pour le gérant ─
DO $t$
BEGIN
  IF pg_temp.nb_depart(pg_temp.ligne('sub_M', 'adherent')) <> 0 THEN
    RAISE EXCEPTION 'D6 : notification déposée avant que l''arrêt soit fait';
  END IF;
  IF pg_temp.nb_depart(pg_temp.ligne('sub_M2', 'adherent')) <> 1
     OR (SELECT count(*) FROM public.box_manager_notifications n
          WHERE n.type = 'member_left' AND n.event_ref = pg_temp.ligne('sub_M2', 'adherent')::text
            AND n.box_id = pg_temp.u('b175', 1) AND n.member_id = pg_temp.u('a175', 5) AND n.actor_id = pg_temp.u('a175', 5)) <> 1 THEN
    RAISE EXCEPTION 'D6 : arrêt inséré déjà fait : une notification attendue (box, membre, auteur)';
  END IF;
  IF EXISTS (SELECT 1 FROM public.box_manager_notifications WHERE type = 'member_left'
              AND event_ref IN (SELECT id::text FROM public.box_member_subscription_actions WHERE motif IS NULL)) THEN
    RAISE EXCEPTION 'D6 : notification déposée pour un arrêt du gérant ou de la box';
  END IF;
END $t$;

-- ── D5 : suivi d'un arrêt adherent ───────────────────────────────────────────
DO $t$
DECLARE r uuid := pg_temp.ligne('sub_M', 'adherent'); g uuid := pg_temp.ligne('sub_M', NULL); f text;
BEGIN
  f := 'UPDATE public.box_member_subscription_actions SET %s WHERE id = %L';
  PERFORM pg_temp.attendre('D5 e-mail réservé avant l''arrêt fait', pg_temp.faire(format(f, 'email_claimed_at = now()', r)), '23514:%suivi_check%');
  PERFORM pg_temp.attendre('D5 e-mail parti sans réservation', pg_temp.faire(format(f, 'notified_at = now()', r)), '23514:%suivi_check%');
  PERFORM pg_temp.attendre('D5 arrêt marqué fait', pg_temp.faire(format(f, 'applied_at = now()', r)), 'OK');
  IF pg_temp.nb_depart(r) <> 1 THEN RAISE EXCEPTION 'D6 : arrêt marqué fait : une notification attendue (%)', pg_temp.nb_depart(r); END IF;
  PERFORM pg_temp.attendre('D5 arrêt marqué fait deux fois', pg_temp.faire(format(f, 'applied_at = now() + interval ''1 s''', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 arrêt fait effacé', pg_temp.faire(format(f, 'applied_at = NULL', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 e-mail réservé', pg_temp.faire(format(f, 'email_claimed_at = now()', r)), 'OK');
  PERFORM pg_temp.attendre('D5 e-mail réservé deux fois', pg_temp.faire(format(f, 'email_claimed_at = now() + interval ''1 s''', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 e-mail parti', pg_temp.faire(format(f, 'notified_at = now()', r)), 'OK');
  PERFORM pg_temp.attendre('D5 e-mail parti deux fois', pg_temp.faire(format(f, 'notified_at = now() + interval ''1 s''', r)), '42501: APPEND_ONLY%');
  IF pg_temp.nb_depart(r) <> 1 THEN RAISE EXCEPTION 'D6 : notification en double après le suivi'; END IF;
  PERFORM pg_temp.attendre('D5 motif retiré', pg_temp.faire(format(f, 'motif = NULL', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 abonnement changé', pg_temp.faire(format(f, 'stripe_subscription_id = ''sub_X''', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 membre vidé, profil présent', pg_temp.faire(format(f, 'member_id = NULL', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 auteur vidé, profil présent', pg_temp.faire(format(f, 'actor_id = NULL', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 membre remplacé', pg_temp.faire(format(f, 'member_id = ' || quote_literal(pg_temp.u('a175', 5)), r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 mise à jour sans changement', pg_temp.faire(format(f, 'notified_at = notified_at', r)), '42501: APPEND_ONLY%');
  PERFORM pg_temp.attendre('D5 suivi sur un arrêt du gérant', pg_temp.faire(format(f, 'applied_at = now()', g)), '23514:%suivi_check%');
  PERFORM pg_temp.attendre('D5 notified_at d''un arrêt du gérant (inchangé)', pg_temp.faire(format(f, 'notified_at = now()', g)), 'OK');
END $t$;

-- ── D4 : aucun client n'écrit ────────────────────────────────────────────────
SELECT pg_temp.attendre('D4 adhérent connecté', pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3', p_qui => 'authenticated'), '42501:%');
SELECT pg_temp.attendre('D4 anon', pg_temp.ajout(4, 4, 4, 'adherent', 'sub_M', p_qui => 'anon'), '42501:%');
SELECT pg_temp.attendre('D4 adhérent connecté, mise à jour', pg_temp.faire(format('UPDATE public.box_member_subscription_actions SET notified_at = now() WHERE id = %L', pg_temp.ligne('sub_M2', 'adherent')), 'authenticated', 5), '42501:%');
SELECT pg_temp.attendre('D4 clé serveur, suppression', pg_temp.faire(format('DELETE FROM public.box_member_subscription_actions WHERE id = %L', pg_temp.ligne('sub_M2', 'adherent'))), '42501:%');
SELECT pg_temp.attendre('D4 clé serveur, file', pg_temp.faire(format('INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id) VALUES (%L, ''member_left'', ''d4'', %L)', pg_temp.u('b175', 1), pg_temp.u('a175', 4))), '42501:%');
SELECT pg_temp.attendre('D4 adhérent connecté, file', pg_temp.faire(format('INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id) VALUES (%L, ''member_left'', ''d4'', %L)', pg_temp.u('b175', 1), pg_temp.u('a175', 4)), 'authenticated'), '42501:%');
SELECT pg_temp.attendre('D4 anon, file', pg_temp.faire(format('INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id) VALUES (%L, ''member_left'', ''d4'', %L)', pg_temp.u('b175', 1), pg_temp.u('a175', 4)), 'anon'), '42501:%');

-- ── D6 (types) : member_left accepté, type inconnu refusé ────────────────────
SELECT pg_temp.attendre('D6 member_left accepté', pg_temp.faire(format('INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id) VALUES (%L, ''member_left'', ''d6'', %L)', pg_temp.u('b175', 1), pg_temp.u('a175', 6)), 'none'), 'OK');
SELECT pg_temp.attendre('D6 type inconnu refusé', pg_temp.faire(format('INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id) VALUES (%L, ''member_gone'', ''d6'', %L)', pg_temp.u('b175', 1), pg_temp.u('a175', 6)), 'none'), '23514:%type_check%');

-- ── D3 : la ligne survit à l'adhésion et au compte ───────────────────────────
SAVEPOINT avant_suppressions;
DO $t$
DECLARE
  bm4 uuid := pg_temp.u('d175', 4); m uuid := pg_temp.u('a175', 4); o1 uuid := pg_temp.u('a175', 1);
  r uuid := pg_temp.ligne('sub_M', 'adherent');
  v_m text; v_tout text; v_nb int;
BEGIN
  SELECT md5(string_agg(to_jsonb(a)::text, '|' ORDER BY id)) INTO v_m FROM public.box_member_subscription_actions a WHERE box_member_id = bm4;
  SELECT md5(string_agg((to_jsonb(a) - 'member_id' - 'actor_id')::text, '|' ORDER BY id)), count(*) INTO v_tout, v_nb
    FROM public.box_member_subscription_actions a;
  IF (SELECT count(*) FROM public.box_member_subscription_actions WHERE box_member_id = bm4) <> 2 OR pg_temp.nb_depart(r) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE actor_id = o1) THEN
    RAISE EXCEPTION 'D3 : lignes de départ absentes : le contrôle ne prouverait rien';
  END IF;
  -- M quitte la box (DELETE de l'adhésion) : ses lignes ne changent pas.
  DELETE FROM public.box_members WHERE id = bm4;
  IF (SELECT md5(string_agg(to_jsonb(a)::text, '|' ORDER BY id)) FROM public.box_member_subscription_actions a WHERE box_member_id = bm4)
       IS DISTINCT FROM v_m THEN
    RAISE EXCEPTION 'D3 : les lignes de M ont changé après l''effacement de son adhésion';
  END IF;
  -- Puis supprime son compte : seules ses références deviennent vides.
  DELETE FROM auth.users WHERE id = m;
  IF (SELECT count(*) FROM public.box_member_subscription_actions) <> v_nb
     OR (SELECT md5(string_agg((to_jsonb(a) - 'member_id' - 'actor_id')::text, '|' ORDER BY id)) FROM public.box_member_subscription_actions a) IS DISTINCT FROM v_tout
     OR EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE member_id = m OR actor_id = m)
     OR (SELECT count(*) FROM public.box_member_subscription_actions WHERE box_member_id = bm4 AND member_id IS NULL) <> 2
     OR NOT EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE id = r AND actor_id IS NULL AND member_id IS NULL) THEN
    RAISE EXCEPTION 'D3 : après la suppression du compte, une ligne a disparu ou changé au-delà des références vidées';
  END IF;
  -- D6 : la notification au gérant survit, sans membre.
  IF (SELECT count(*) FROM public.box_manager_notifications
       WHERE type = 'member_left' AND event_ref = r::text AND member_id IS NULL AND actor_id IS NULL) <> 1 THEN
    RAISE EXCEPTION 'D6 : la notification member_left n''a pas survécu à la suppression du compte';
  END IF;
  -- Le gérant O1 supprime aussi son compte (sa box part avec lui) : les arrêts qu'il a décidés restent.
  DELETE FROM auth.users WHERE id = o1;
  IF (SELECT count(*) FROM public.box_member_subscription_actions) <> v_nb
     OR EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE actor_id = o1)
     OR (SELECT md5(string_agg((to_jsonb(a) - 'member_id' - 'actor_id')::text, '|' ORDER BY id)) FROM public.box_member_subscription_actions a) IS DISTINCT FROM v_tout THEN
    RAISE EXCEPTION 'D3 : après la suppression du compte du gérant et de sa box, une ligne a disparu ou changé';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT avant_suppressions;

-- ── M : mutations ────────────────────────────────────────────────────────────
-- Chaque mutation est annulée par ROLLBACK TO SAVEPOINT (définitions comprises).
-- M3 reçoit un abonnement sub_M3 neuf pour les essais.
UPDATE public.box_members SET stripe_subscription_id = 'sub_M3', subscription_status = 'active' WHERE id = pg_temp.u('d175', 6);
SAVEPOINT m;

-- M1 auteur = membre (D1).
DO $t$ BEGIN
  PERFORM pg_temp.muter('internal.box_member_subscription_actions_gardes()', 'IF NEW.actor_id IS DISTINCT FROM NEW.member_id THEN', 'IF false THEN');
  IF pg_temp.ajout(6, 6, 4, 'adherent', 'sub_M3') <> 'OK' THEN RAISE EXCEPTION 'M1 : contrôle auteur = membre retiré, encore refusé : D1 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M2 abonnement de l'adhésion (D1).
DO $t$ BEGIN
  PERFORM pg_temp.muter('internal.box_member_subscription_actions_gardes()',
    'WHERE id = NEW.box_member_id AND stripe_subscription_id = NEW.stripe_subscription_id', 'WHERE id = NEW.box_member_id');
  IF pg_temp.ajout(6, 6, 6, 'adherent', 'sub_autre') <> 'OK' THEN RAISE EXCEPTION 'M2 : contrôle d''abonnement retiré, encore refusé : D1 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M3 la branche « adherent » est ce qui accepte l'adhérent (D1).
DO $t$ BEGIN
  IF pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3') <> 'OK' THEN RAISE EXCEPTION 'M3 : témoin refusé'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
DO $t$ BEGIN
  PERFORM pg_temp.muter('internal.box_member_subscription_actions_gardes()', 'IF NEW.motif = ''adherent'' THEN', 'IF false THEN');
  IF pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3') NOT LIKE '42501: JOURNAL_ARRET: l''auteur%' THEN
    RAISE EXCEPTION 'M3 : branche adherent retirée, l''adhérent est encore accepté : D1 ne prouve rien';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M4 unicité (D2) : les deux index retirés, le second arrêt passe ; l'ancien index
-- sans motif ferait collision entre l'adhérent et le gérant.
DO $t$ BEGIN
  DROP INDEX public.box_member_subscription_actions_adherent_unique;
  IF pg_temp.ajout(4, 4, 4, 'adherent', 'sub_M') NOT LIKE '23505:%stripe_unique%' THEN RAISE EXCEPTION 'M4 : index partiel retiré, l''index de clé devrait encore refuser'; END IF;
  DROP INDEX public.box_member_subscription_actions_stripe_unique;
  IF pg_temp.ajout(4, 4, 4, 'adherent', 'sub_M') <> 'OK' THEN RAISE EXCEPTION 'M4 : index retirés, second arrêt adherent encore refusé : D2 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
DO $t$ BEGIN
  -- Les paires « adhérent + gérant » de D2 (sub_M, sub_M2) ne tiennent pas sous l'ancienne clé.
  DROP INDEX public.box_member_subscription_actions_stripe_unique;
  BEGIN
    CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions
      (stripe_subscription_id, action, box_stop_id) NULLS NOT DISTINCT WHERE stripe_subscription_id IS NOT NULL;
    RAISE EXCEPTION 'M4 : l''index sans motif accepte un arrêt de l''adhérent et un du gérant sur le même abonnement : D2 ne prouve rien';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M5 clés étrangères (D3) : en CASCADE, la ligne serait supprimée, ce que l'ajout seul
-- refuse : la suppression du compte échouerait ; sans clé, la référence reste.
DO $t$ DECLARE v_ok boolean := false; BEGIN
  ALTER TABLE public.box_member_subscription_actions DROP CONSTRAINT box_member_subscription_actions_member_id_fkey,
    ADD CONSTRAINT box_member_subscription_actions_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.profiles (id) ON DELETE CASCADE;
  BEGIN DELETE FROM auth.users WHERE id = pg_temp.u('a175', 4);
  EXCEPTION WHEN insufficient_privilege THEN v_ok := SQLERRM LIKE 'APPEND_ONLY%'; END;
  IF NOT v_ok THEN RAISE EXCEPTION 'M5 : clé en CASCADE, la suppression du compte n''est pas arrêtée par l''ajout seul : D3 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
DO $t$ BEGIN
  ALTER TABLE public.box_member_subscription_actions DROP CONSTRAINT box_member_subscription_actions_member_id_fkey,
    DROP CONSTRAINT box_member_subscription_actions_actor_id_fkey;
  DELETE FROM auth.users WHERE id = pg_temp.u('a175', 4);
  IF NOT EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE member_id = pg_temp.u('a175', 4)) THEN
    RAISE EXCEPTION 'M5 : sans clé, la référence s''est vidée quand même : D3 ne prouve rien';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M6 une référence ne se vide que si le profil n'existe plus (D5).
DO $t$ BEGIN
  PERFORM pg_temp.muter('internal.box_member_subscription_actions_gardes()',
    'OR (NEW.member_id IS NULL AND NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = OLD.member_id)))', 'OR NEW.member_id IS NULL)');
  IF pg_temp.faire(format('UPDATE public.box_member_subscription_actions SET member_id = NULL WHERE id = %L', pg_temp.ligne('sub_M', 'adherent'))) <> 'OK' THEN
    RAISE EXCEPTION 'M6 : contrôle du profil retiré, encore refusé : D5 ne prouve rien';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
-- … et la garde doit laisser la clé étrangère vider la référence (D3).
DO $t$ DECLARE v_ok boolean := false; BEGIN
  PERFORM pg_temp.muter('internal.box_member_subscription_actions_gardes()', 'AND to_jsonb(NEW) <> to_jsonb(OLD)', 'AND false');
  BEGIN DELETE FROM auth.users WHERE id = pg_temp.u('a175', 4);
  EXCEPTION WHEN insufficient_privilege THEN v_ok := SQLERRM LIKE 'APPEND_ONLY%'; END;
  IF NOT v_ok THEN RAISE EXCEPTION 'M6 : garde fermée aux mises à jour, la suppression du compte passe encore : D3 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M7 droits (D4).
DO $t$ BEGIN
  -- Deux verrous : le droit, puis la RLS (seule la règle de lecture existe).
  GRANT INSERT ON public.box_member_subscription_actions TO authenticated;
  IF pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3', p_qui => 'authenticated') NOT LIKE '42501:%row-level security%' THEN
    RAISE EXCEPTION 'M7 : INSERT accordé, la RLS devrait encore refuser';
  END IF;
  ALTER TABLE public.box_member_subscription_actions DISABLE ROW LEVEL SECURITY;
  IF pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3', p_qui => 'authenticated') <> 'OK' THEN RAISE EXCEPTION 'M7 : INSERT accordé et RLS coupée, encore refusé : D4 ne prouve rien'; END IF;
  GRANT INSERT ON public.box_manager_notifications TO service_role;
  IF pg_temp.faire(format('INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id) VALUES (%L, ''member_left'', ''m7'', %L)',
                          pg_temp.u('b175', 1), pg_temp.u('a175', 4))) <> 'OK' THEN
    RAISE EXCEPTION 'M7 : INSERT accordé sur la file, encore refusé : D4 ne prouve rien';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M8 type de la file (D6).
DO $t$ BEGIN
  ALTER TABLE public.box_manager_notifications DROP CONSTRAINT box_manager_notifications_type_check;
  IF pg_temp.faire(format('INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id) VALUES (%L, ''member_gone'', ''m8'', %L)',
                          pg_temp.u('b175', 1), pg_temp.u('a175', 6)), 'none') <> 'OK' THEN
    RAISE EXCEPTION 'M8 : contrainte retirée, type inconnu encore refusé : D6 ne prouve rien';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M9 dépôt (D6) : sans le déclencheur, rien ; branche retirée, rien ; clé de la file
-- en CASCADE, la notification disparaît avec le compte.
DO $t$ DECLARE r uuid; BEGIN
  DROP TRIGGER trg_notif_gerant_depart_adherent ON public.box_member_subscription_actions;
  PERFORM pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3', p_fait => true);
  r := pg_temp.ligne('sub_M3', 'adherent');
  IF r IS NULL OR pg_temp.nb_depart(r) <> 0 THEN RAISE EXCEPTION 'M9 : déclencheur retiré, notification encore déposée : D6 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
DO $t$ DECLARE r uuid; BEGIN
  PERFORM pg_temp.muter('internal.filer_notification_gerant()', 'ELSIF v_type = ''member_left'' THEN', 'ELSIF false THEN');
  PERFORM pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3', p_fait => true);
  r := pg_temp.ligne('sub_M3', 'adherent');
  IF r IS NULL OR pg_temp.nb_depart(r) <> 0 THEN RAISE EXCEPTION 'M9 : branche retirée, notification encore déposée : D6 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
DO $t$ BEGIN
  ALTER TABLE public.box_manager_notifications DROP CONSTRAINT box_manager_notifications_member_id_fkey,
    ADD CONSTRAINT box_manager_notifications_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.profiles (id) ON DELETE CASCADE;
  DELETE FROM auth.users WHERE id = pg_temp.u('a175', 4);
  IF pg_temp.nb_depart(pg_temp.ligne('sub_M', 'adherent')) <> 0 THEN
    RAISE EXCEPTION 'M9 : clé de la file en CASCADE, la notification reste : D6 ne prouve rien';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- M10 forme et suivi (D1, D5).
DO $t$ BEGIN
  ALTER TABLE public.box_member_subscription_actions DROP CONSTRAINT box_member_subscription_actions_suivi_check;
  IF pg_temp.faire(format('UPDATE public.box_member_subscription_actions SET email_claimed_at = now() WHERE id = %L', pg_temp.ligne('sub_M', NULL))) <> 'OK' THEN
    RAISE EXCEPTION 'M10 : contrainte de suivi retirée, encore refusé : D5 ne prouve rien';
  END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
DO $t$ BEGIN
  ALTER TABLE public.box_member_subscription_actions DROP CONSTRAINT box_member_subscription_actions_adherent_check;
  IF pg_temp.ajout(6, 6, 6, 'adherent', 'sub_M3', 'now') <> 'OK' THEN RAISE EXCEPTION 'M10 : forme retirée, arrêt immédiat encore refusé : D1 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;
DO $t$ BEGIN
  ALTER TABLE public.box_member_subscription_actions DROP CONSTRAINT box_member_subscription_actions_motif_check;
  IF pg_temp.ajout(6, 6, 1, 'autre', 'sub_M3') <> 'OK' THEN RAISE EXCEPTION 'M10 : contrainte de motif retirée, encore refusé : D1 ne prouve rien'; END IF;
END $t$;
ROLLBACK TO SAVEPOINT m;

-- Les mutations n'ont rien laissé.
DO $t$ BEGIN
  IF md5(replace(pg_temp.def('internal.box_member_subscription_actions_gardes()'), chr(13), '')) IS DISTINCT FROM 'cfce448ae8e4c907a0c3b34b0b53b25f'
     OR md5(replace(pg_temp.def('internal.filer_notification_gerant()'), chr(13), '')) IS DISTINCT FROM 'ef6e6ca90dfab7a129f29203a39a2b05'
     OR NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_notif_gerant_depart_adherent')
     OR (SELECT count(*) FROM pg_indexes WHERE indexname IN ('box_member_subscription_actions_stripe_unique', 'box_member_subscription_actions_adherent_unique')) <> 2
     OR has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('service_role', 'public.box_manager_notifications', 'INSERT') THEN
    RAISE EXCEPTION 'M : une mutation n''est pas revenue';
  END IF;
END $t$;

-- ── R : retour arrière ───────────────────────────────────────────────────────
-- Refusé dans trois états : arrêts « adherent » au journal (état actuel) ; une
-- référence vidée par la suppression d'un compte ; un « member_left » en file.
SAVEPOINT avant_retour;
\set ON_ERROR_STOP off
\echo '    (R : trois refus attendus du retour arrière suivent)'
\i supabase/retours/20270175000000_journal_depart_adherent.sql
\set ON_ERROR_STOP on
\if :ERROR
ROLLBACK TO SAVEPOINT avant_retour;
\else
\echo 'R : le retour arrière a agi alors que des arrêts « adherent » sont au journal'
SELECT 1 / 0;
\endif

ROLLBACK TO SAVEPOINT avant_lignes;
INSERT INTO public.box_member_subscription_actions (box_id, box_member_id, member_id, action, mode, stripe_subscription_id, actor_id)
VALUES (pg_temp.u('b175', 1), pg_temp.u('d175', 5), pg_temp.u('a175', 5), 'stop', 'period_end', 'sub_M2', pg_temp.u('a175', 1));
DELETE FROM public.box_members WHERE id = pg_temp.u('d175', 5);
DELETE FROM auth.users WHERE id = pg_temp.u('a175', 5);
SAVEPOINT avant_retour;
\set ON_ERROR_STOP off
\i supabase/retours/20270175000000_journal_depart_adherent.sql
\set ON_ERROR_STOP on
\if :ERROR
ROLLBACK TO SAVEPOINT avant_retour;
\else
\echo 'R : le retour arrière a agi alors qu''une référence du journal est vide'
SELECT 1 / 0;
\endif

ROLLBACK TO SAVEPOINT avant_lignes;
INSERT INTO public.box_manager_notifications (box_id, type, event_ref, member_id)
VALUES (pg_temp.u('b175', 1), 'member_left', 'r-file', pg_temp.u('a175', 6));
SAVEPOINT avant_retour;
\set ON_ERROR_STOP off
\i supabase/retours/20270175000000_journal_depart_adherent.sql
\set ON_ERROR_STOP on
\if :ERROR
ROLLBACK TO SAVEPOINT avant_retour;
\else
\echo 'R : le retour arrière a agi alors qu''un « member_left » est en file'
SELECT 1 / 0;
\endif

-- Sans ces lignes, le retour arrière passe : tout revient à la prod.
ROLLBACK TO SAVEPOINT avant_lignes;
INSERT INTO public.box_member_subscription_actions (box_id, box_member_id, member_id, action, mode, stripe_subscription_id, actor_id)
VALUES (pg_temp.u('b175', 1), pg_temp.u('d175', 4), pg_temp.u('a175', 4), 'stop', 'period_end', 'sub_R', pg_temp.u('a175', 1));
\i supabase/retours/20270175000000_journal_depart_adherent.sql
DO $r$
BEGIN
  IF md5(replace(pg_get_functiondef('internal.box_member_subscription_actions_gardes()'::regprocedure), chr(13), '')) IS DISTINCT FROM 'cd4cc821d883e8cc4760c72301f23005'
     OR md5(replace(pg_get_functiondef('internal.filer_notification_gerant()'::regprocedure), chr(13), '')) IS DISTINCT FROM 'df14724f0a600ea18fb1056e7148b940' THEN
    RAISE EXCEPTION 'R : la garde ou le dépôt ne sont pas revenus à la prod';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
               AND column_name IN ('motif', 'applied_at', 'email_claimed_at'))
     OR (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
           AND column_name IN ('member_id', 'actor_id') AND is_nullable = 'NO') <> 2
     OR EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.box_member_subscription_actions'::regclass AND contype = 'f')
     OR EXISTS (SELECT 1 FROM pg_indexes WHERE indexname = 'box_member_subscription_actions_adherent_unique')
     OR (SELECT indexdef FROM pg_indexes WHERE indexname = 'box_member_subscription_actions_stripe_unique')
          IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id, action, box_stop_id) NULLS NOT DISTINCT WHERE (stripe_subscription_id IS NOT NULL)'
     OR (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.box_member_subscription_actions'::regclass AND NOT tgisinternal) <> 2
     OR EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_notif_gerant_depart_adherent')
     OR obj_description('public.box_member_subscription_actions'::regclass, 'pg_class') NOT LIKE '%Sans clé étrangère : l''historique survit%' THEN
    RAISE EXCEPTION 'R : le journal n''est pas revenu à l''état de 20270174';
  END IF;
  IF (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_manager_notifications_type_check')
       IS DISTINCT FROM 'CHECK ((type = ANY (ARRAY[''subscription_paid''::text, ''payment_failed''::text, ''booked_without_plan''::text, ''invitation_accepted''::text, ''plan_change_request''::text])))'
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_manager_notifications_member_id_fkey')
          IS DISTINCT FROM 'FOREIGN KEY (member_id) REFERENCES profiles(id) ON DELETE CASCADE'
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_manager_notifications'
                     AND column_name = 'member_id' AND is_nullable = 'NO') THEN
    RAISE EXCEPTION 'R : la file n''est pas revenue à l''état de 20270147';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE stripe_subscription_id = 'sub_R') THEN
    RAISE EXCEPTION 'R : une ligne a disparu';
  END IF;
END $r$;

\echo '    D0 à D6, M et R : ok'
ROLLBACK;
