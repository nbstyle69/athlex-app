-- ═════════════════════════════════════════════════════════════════════════════
-- Journal des actions sur les abonnements d'adhérents : départ de l'adhérent
-- (athlex-app #673, PR 1 — migration A)
--
-- Appliquée en prod : OUI, le 04/12/2026 à 14:08:44 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert
-- écrit de Nab (deux choix validés : member_left déposée par la base, member_id
-- de la file en SET NULL ; actor_id de la file déjà en SET NULL, vérifié avant).
-- Dump des schémas public et internal avec droits
-- db-dumps/2026-12-04/athlex-prod-public-internal-20261204T140740Z.dump,
-- sha256 384aeca3ec1ec1caf22099fe9e0bfa6c37f1a5eba2698a0db6218b93812c4332
-- relu depuis le bucket, 145 TABLE DATA, 531 ACL, 349 POLICY ; recontrôle juste
-- avant : précontrôle de ce fichier conforme, garde md5 cd4cc821…, dépôt
-- md5 df14724f…, 20270175 absente du registre ; résultat : garde md5 cfce448a…,
-- dépôt md5 ef6e6ca9…, déclencheur trg_notif_gerant_depart_adherent présent,
-- droits du journal, de la file et des fonctions inchangés ; journal (3 lignes),
-- file (2 lignes) et box_members (58 lignes) inchangés (empreintes) ; reste du
-- catalogue inchangé (fonctions, règles, droits, déclencheurs, contraintes,
-- index, colonnes hors lot) ; audit grants-prod 49/49 (T14 : sept
-- déclencheurs) ; test réel en transaction annulée (4 cas conformes, aucune
-- trace).
--
-- Règle produit (Nab, 04/12/2026) : quitter sa box ou supprimer son compte
-- avec un abonnement en ligne vivant arrête cet abonnement à la fin de la
-- période payée. L'arrêt est fait par le Manager (route de la PR 3, clé
-- serveur), qui le journalise ici AVANT tout appel Stripe (réservation), puis
-- le marque fait, puis réserve l'e-mail avant de l'envoyer. Le gérant est
-- prévenu par la file `box_manager_notifications`, type « member_left ».
--
-- Le journal `public.box_member_subscription_actions` (20270120, 20270174) ne
-- le permettait pas :
--   * sa garde refusait un auteur qui n'est pas gérant ou super-admin ;
--   * rien ne distinguait l'arrêt décidé par l'adhérent ;
--   * une ligne ne pouvait que recevoir notified_at : ni « fait », ni
--     réservation d'e-mail ;
--   * l'index d'unicité (abonnement, action, box_stop_id) aurait fait
--     collision entre l'arrêt de l'adhérent et un arrêt antérieur du gérant ;
--   * member_id / actor_id gardaient pour toujours l'identifiant d'un compte
--     supprimé (aucune clé étrangère).
--
-- Ce que la migration change, et rien d'autre :
--   1. colonnes facultatives :
--        - `motif` : 'adherent' (arrêt décidé par l'adhérent lui-même) ou vide
--          (gérant, super-admin, arrêt de box : lignes existantes inchangées) ;
--        - `applied_at` : l'arrêt est fait chez Stripe (ligne réservée avant
--          l'appel, marquée après) ;
--        - `email_claimed_at` : l'e-mail à l'adhérent est réservé (posé avant
--          l'envoi ; notified_at après l'envoi réussi) ;
--      les deux dernières n'existent que pour un arrêt « adherent » ;
--   2. forme d'un arrêt « adherent » (contrainte de table) : action stop, fin de
--      période, sans remboursement, sans arrêt de box, sur un abonnement Stripe ;
--      e-mail réservé seulement une fois l'arrêt fait, envoyé seulement réservé ;
--   3. unicité : l'index (abonnement, action, box_stop_id) devient
--      (abonnement, action, box_stop_id, motif), les vides égaux ; arrêts du
--      gérant et arrêts de box : unicité inchangée (motif vide). Index partiel
--      en plus : un seul arrêt « adherent » par abonnement ;
--   4. member_id et actor_id : clés étrangères vers `profiles` en ON DELETE SET
--      NULL (NOT NULL retiré). Une ligne survit à l'effacement de l'adhésion
--      (box_member_id sans clé étrangère, inchangé) et à la suppression du
--      compte : seule la référence à l'utilisateur devient vide ;
--   5. garde redéfinie EN PARTANT DE SA DÉFINITION EN PROD (md5 cd4cc821…,
--      lue le 04/12/2026, identique à 20270174) :
--        - mise à jour : en plus de notified_at, applied_at et
--          email_claimed_at se renseignent une fois ; member_id et actor_id
--          ne passent à vide que si le profil n'existe plus (la clé étrangère
--          le fait) ; rien d'autre ne change ;
--        - insertion : l'adhérent est accepté comme auteur seulement pour un
--          arrêt « adherent », seulement sur sa propre adhésion (auteur =
--          membre de la ligne) et sur l'abonnement que porte cette adhésion ;
--          un arrêt « adherent » n'est jamais écrit par un autre auteur ;
--        - le reste (ajout seul, box et adhésion réelles, gérant / super-admin,
--          arrêts et reprises de box) est inchangé ;
--   6. `box_manager_notifications` : type « member_left » ajouté à la
--      contrainte ; les cinq valeurs existantes inchangées ;
--   7. dépôt de « member_left » PAR LA BASE, comme les cinq autres types :
--      `internal.filer_notification_gerant()` redéfinie EN PARTANT DE LA PROD
--      (md5 df14724f…, identique à 20270147) avec une seule branche en plus,
--      et un déclencheur sur le journal quand un arrêt « adherent » est marqué
--      fait (event_ref = id de la ligne du journal : un dépôt par arrêt). La
--      clé serveur du Manager n'a que la lecture sur la file (prod :
--      service_role=r) : aucun droit d'écriture n'est ouvert ;
--   8. `box_manager_notifications.member_id` : ON DELETE CASCADE devient
--      ON DELETE SET NULL (NOT NULL retiré). Sans cela, la suppression du
--      compte, qui suit l'arrêt de quelques secondes, effacerait la
--      notification « member_left » avant sa livraison (minute suivante).
--      Effet sur les autres types : une notification en attente d'un membre
--      dont le compte est supprimé part avec le repli « Un membre » au lieu
--      d'être effacée.
--
-- Écritures fermées au client : AUCUN droit ni fonction exposée ne change.
-- authenticated garde la lecture seule (règle gérant), anon rien ; seule la
-- clé serveur (service_role : INSERT, UPDATE) écrit. La route du Manager vérifie
-- l'appelant (jeton GoTrue) avant d'écrire avec auteur = membre. Une fonction
-- SECURITY DEFINER ouverte à authenticated laisserait l'adhérent réserver un
-- arrêt « adherent » sans arrêt Stripe ; or ce journal sera la preuve exigée
-- par la garde de départ (migration B) : il ne doit être écrit que par le code
-- qui arrête réellement l'abonnement.
--
-- Lecteurs du journal (`get_my_membership_billing` et ses devancières) :
-- inchangés ; un arrêt « adherent » y est un arrêt en fin de période comme un
-- autre.
--
-- Retour arrière : supabase/retours/20270175000000_journal_depart_adherent.sql
-- (refusé si une ligne porte un motif, une date applied / email_claimed, une
-- référence vidée, ou si la file contient un « member_left »).
-- Contrôlée par supabase/tests/journal_depart_adherent.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
BEGIN
  IF md5(replace(pg_get_functiondef('internal.box_member_subscription_actions_gardes()'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'cd4cc821d883e8cc4760c72301f23005' THEN
    RAISE EXCEPTION 'DEPART_PRECONTROLE: la garde du journal n''est pas celle de 20270174 (lue en prod le 04/12/2026)';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
                AND column_name IN ('motif', 'applied_at', 'email_claimed_at'))
     OR EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.box_member_subscription_actions'::regclass AND contype = 'f')
     OR (SELECT count(*) FROM information_schema.columns
          WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
            AND column_name IN ('member_id', 'actor_id') AND is_nullable = 'NO') <> 2
     OR (SELECT indexdef FROM pg_indexes WHERE schemaname = 'public' AND indexname = 'box_member_subscription_actions_stripe_unique')
          IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id, action, box_stop_id) NULLS NOT DISTINCT WHERE (stripe_subscription_id IS NOT NULL)'
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_manager_notifications_type_check')
          IS DISTINCT FROM 'CHECK ((type = ANY (ARRAY[''subscription_paid''::text, ''payment_failed''::text, ''booked_without_plan''::text, ''invitation_accepted''::text, ''plan_change_request''::text])))' THEN
    RAISE EXCEPTION 'DEPART_PRECONTROLE: le journal ou la file ne sont pas dans l''état attendu (20270174 appliquée, rien de ce lot)';
  END IF;
  IF md5(replace(pg_get_functiondef('internal.filer_notification_gerant()'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'df14724f0a600ea18fb1056e7148b940'
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_manager_notifications_member_id_fkey')
          IS DISTINCT FROM 'FOREIGN KEY (member_id) REFERENCES profiles(id) ON DELETE CASCADE'
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'box_manager_notifications'
                     AND column_name = 'member_id' AND is_nullable = 'NO')
     OR EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_notif_gerant_depart_adherent') THEN
    RAISE EXCEPTION 'DEPART_PRECONTROLE: la file des notifications n''est pas dans l''état attendu (20270147, lue en prod le 04/12/2026)';
  END IF;
  -- Les clés étrangères seront validées : chaque référence doit désigner un profil.
  IF EXISTS (SELECT 1 FROM public.box_member_subscription_actions a
              WHERE NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = a.member_id)
                 OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = a.actor_id)) THEN
    RAISE EXCEPTION 'DEPART_PRECONTROLE: une ligne du journal désigne un profil absent';
  END IF;
END $avant$;

-- ── 1. Colonnes et contraintes ───────────────────────────────────────────────
ALTER TABLE public.box_member_subscription_actions
  ADD COLUMN motif text,
  ADD COLUMN applied_at timestamptz,
  ADD COLUMN email_claimed_at timestamptz,
  ADD CONSTRAINT box_member_subscription_actions_motif_check CHECK (motif IS NULL OR motif = 'adherent'),
  ADD CONSTRAINT box_member_subscription_actions_adherent_check CHECK (
    motif IS DISTINCT FROM 'adherent'
    OR (action = 'stop' AND mode = 'period_end' AND refund_cents = 0 AND stripe_refund_id IS NULL
        AND box_stop_id IS NULL AND stripe_subscription_id IS NOT NULL)),
  ADD CONSTRAINT box_member_subscription_actions_suivi_check CHECK (
    (motif IS NOT DISTINCT FROM 'adherent' OR (applied_at IS NULL AND email_claimed_at IS NULL))
    AND (email_claimed_at IS NULL OR applied_at IS NOT NULL)
    AND (motif IS DISTINCT FROM 'adherent' OR notified_at IS NULL OR email_claimed_at IS NOT NULL));

COMMENT ON COLUMN public.box_member_subscription_actions.motif IS
  'Qui a décidé l''arrêt quand ce n''est ni le gérant ni la box : ''adherent'' = l''adhérent lui-même (départ de la box, suppression du compte, #673). Vide sinon.';
COMMENT ON COLUMN public.box_member_subscription_actions.applied_at IS
  'Arrêt « adherent » : l''arrêt est fait chez Stripe. La ligne est réservée avant l''appel, marquée après (une fois).';
COMMENT ON COLUMN public.box_member_subscription_actions.email_claimed_at IS
  'Arrêt « adherent » : l''e-mail à l''adhérent est réservé avant l''envoi (une fois) ; notified_at dit qu''il est parti.';

DROP INDEX public.box_member_subscription_actions_stripe_unique;
CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique
  ON public.box_member_subscription_actions (stripe_subscription_id, action, box_stop_id, motif) NULLS NOT DISTINCT
  WHERE stripe_subscription_id IS NOT NULL;
CREATE UNIQUE INDEX box_member_subscription_actions_adherent_unique
  ON public.box_member_subscription_actions (stripe_subscription_id)
  WHERE motif = 'adherent';

-- ── 2. Références à l'utilisateur : vidées à la suppression du compte ────────
ALTER TABLE public.box_member_subscription_actions
  ALTER COLUMN member_id DROP NOT NULL,
  ALTER COLUMN actor_id DROP NOT NULL,
  ADD CONSTRAINT box_member_subscription_actions_member_id_fkey
    FOREIGN KEY (member_id) REFERENCES public.profiles (id) ON DELETE SET NULL,
  ADD CONSTRAINT box_member_subscription_actions_actor_id_fkey
    FOREIGN KEY (actor_id) REFERENCES public.profiles (id) ON DELETE SET NULL;

COMMENT ON TABLE public.box_member_subscription_actions IS
  'Journal en ajout seul des arrêts d''abonnement d''adhérents décidés par un gérant, un super-admin, l''arrêt de l''abonnement AthleX de la box (box_stop_id) ou l''adhérent lui-même (motif adherent), et des reprises des arrêts de box. L''historique survit à l''effacement de l''adhésion et de la box ; à la suppression d''un compte, seules member_id / actor_id deviennent vides. Écrit par le Manager (clé serveur) ; notified_at, applied_at et email_claimed_at se renseignent une seule fois.';

-- ── 3. Garde (définition prod, ajouts pour l'arrêt de l'adhérent) ────────────
CREATE OR REPLACE FUNCTION internal.box_member_subscription_actions_gardes()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_suivi CONSTANT text[] := ARRAY['notified_at', 'applied_at', 'email_claimed_at', 'member_id', 'actor_id'];
BEGIN
  IF TG_OP = 'TRUNCATE' OR TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'APPEND_ONLY: un arrêt d''abonnement journalisé ne se supprime pas.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    -- #673 : notified_at, applied_at, email_claimed_at se renseignent une fois ;
    -- member_id / actor_id ne passent à vide que si le profil n'existe plus
    -- (ON DELETE SET NULL). Au moins une de ces colonnes change, rien d'autre.
    IF (to_jsonb(NEW) - v_suivi) = (to_jsonb(OLD) - v_suivi)
       AND to_jsonb(NEW) <> to_jsonb(OLD)
       AND (NEW.notified_at IS NOT DISTINCT FROM OLD.notified_at OR (OLD.notified_at IS NULL AND NEW.notified_at IS NOT NULL))
       AND (NEW.applied_at IS NOT DISTINCT FROM OLD.applied_at OR (OLD.applied_at IS NULL AND NEW.applied_at IS NOT NULL))
       AND (NEW.email_claimed_at IS NOT DISTINCT FROM OLD.email_claimed_at OR (OLD.email_claimed_at IS NULL AND NEW.email_claimed_at IS NOT NULL))
       AND (NEW.member_id IS NOT DISTINCT FROM OLD.member_id
            OR (NEW.member_id IS NULL AND NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = OLD.member_id)))
       AND (NEW.actor_id IS NOT DISTINCT FROM OLD.actor_id
            OR (NEW.actor_id IS NULL AND NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = OLD.actor_id))) THEN
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'APPEND_ONLY: un arrêt d''abonnement journalisé ne se modifie pas (seuls notified_at, applied_at et email_claimed_at se renseignent, une fois ; les références à un compte supprimé se vident).'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- INSERT : les identifiants doivent désigner, à cet instant, des objets réels et cohérents.
  IF NOT EXISTS (SELECT 1 FROM public.boxes WHERE id = NEW.box_id) THEN
    RAISE EXCEPTION 'JOURNAL_ARRET: box % inconnue.', NEW.box_id USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.box_members
                  WHERE id = NEW.box_member_id AND box_id = NEW.box_id AND member_id = NEW.member_id) THEN
    RAISE EXCEPTION 'JOURNAL_ARRET: l''adhésion % n''est pas celle de ce membre dans cette box.', NEW.box_member_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF NEW.motif = 'adherent' THEN
    -- #673 : l'adhérent lui-même, sur sa propre adhésion et l'abonnement qu'elle porte.
    IF NEW.actor_id IS DISTINCT FROM NEW.member_id THEN
      RAISE EXCEPTION 'JOURNAL_ARRET: un arrêt « adherent » a pour auteur l''adhérent lui-même.'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.box_members
                    WHERE id = NEW.box_member_id AND stripe_subscription_id = NEW.stripe_subscription_id) THEN
      RAISE EXCEPTION 'JOURNAL_ARRET: l''abonnement n''est pas celui de l''adhésion %.', NEW.box_member_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
  -- #501 : un super-admin peut aussi être l'auteur (arrêt de l'abonnement AthleX de la box, archivage).
  ELSIF NOT (EXISTS (SELECT 1 FROM public.boxes WHERE id = NEW.box_id AND owner_id = NEW.actor_id)
          OR EXISTS (SELECT 1 FROM public.box_members
                      WHERE box_id = NEW.box_id AND member_id = NEW.actor_id
                        AND role = 'owner' AND COALESCE(status, 'active') = 'active')
          OR EXISTS (SELECT 1 FROM public.profiles WHERE id = NEW.actor_id AND role = 'super_admin')) THEN
    RAISE EXCEPTION 'JOURNAL_ARRET: l''auteur % n''est pas gérant de la box.', NEW.actor_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- #501 : l'arrêt de la box désigné est un arrêt de CETTE box.
  IF NEW.box_stop_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM internal.box_subscription_stops WHERE id = NEW.box_stop_id AND box_id = NEW.box_id) THEN
    RAISE EXCEPTION 'JOURNAL_ARRET: l''arrêt de box % n''est pas un arrêt de cette box.', NEW.box_stop_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  -- #501 : une reprise suit un arrêt en fin de période décidé par le même arrêt de la box.
  IF NEW.action = 'reprise' AND NOT EXISTS (
       SELECT 1 FROM public.box_member_subscription_actions a
        WHERE a.action = 'stop' AND a.mode = 'period_end' AND NEW.mode = 'period_end'
          AND a.box_stop_id = NEW.box_stop_id AND a.box_member_id = NEW.box_member_id
          AND a.stripe_subscription_id IS NOT DISTINCT FROM NEW.stripe_subscription_id) THEN
    RAISE EXCEPTION 'JOURNAL_ARRET: reprise sans arrêt de la box à reprendre pour l''adhésion %.', NEW.box_member_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$function$;

-- ── 4. File des notifications du gérant : type « member_left » ───────────────
ALTER TABLE public.box_manager_notifications
  DROP CONSTRAINT box_manager_notifications_type_check,
  ADD CONSTRAINT box_manager_notifications_type_check CHECK (type = ANY (ARRAY[
    'subscription_paid'::text, 'payment_failed'::text, 'booked_without_plan'::text,
    'invitation_accepted'::text, 'plan_change_request'::text, 'member_left'::text]));

-- La notification survit à la suppression du compte du membre (repli « Un membre »).
ALTER TABLE public.box_manager_notifications
  ALTER COLUMN member_id DROP NOT NULL,
  DROP CONSTRAINT box_manager_notifications_member_id_fkey,
  ADD CONSTRAINT box_manager_notifications_member_id_fkey
    FOREIGN KEY (member_id) REFERENCES public.profiles (id) ON DELETE SET NULL;

-- ── 5. Dépôt de « member_left » par la base (définition prod + une branche) ──
CREATE OR REPLACE FUNCTION internal.filer_notification_gerant()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_type   text := TG_ARGV[0];
  v_ref    text;
  v_membre uuid;
  v_plan   uuid;
  v_cours  timestamptz;
  v_auteur uuid;
BEGIN
  BEGIN
    IF v_type = 'subscription_paid' THEN
      v_ref := NEW.stripe_subscription_id;
      v_membre := NEW.member_id;
      v_plan := NEW.plan_id;
    ELSIF v_type = 'payment_failed' THEN
      v_ref := NEW.id::text || '@' || to_char(NEW.past_due_since AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US');
      v_membre := NEW.member_id;
      v_plan := NEW.plan_id;
    ELSIF v_type = 'booked_without_plan' THEN
      v_ref := NEW.id::text;
      v_membre := NEW.member_id;
      v_auteur := NEW.created_by;
      -- Les heures de créneau sont celles de la box, à Paris.
      SELECT (cs.scheduled_date + cs.start_time::time) AT TIME ZONE 'Europe/Paris' INTO v_cours
      FROM class_reservations cr
      JOIN class_schedules cs ON cs.id = cr.schedule_id
      WHERE cr.id = NEW.reservation_id;
    ELSIF v_type = 'invitation_accepted' THEN
      v_ref := NEW.id::text;
      v_membre := NEW.accepted_by;
    ELSIF v_type = 'plan_change_request' THEN
      v_ref := NEW.id::text;
      v_membre := NEW.member_id;
      v_plan := NEW.to_plan_id;
    ELSIF v_type = 'member_left' THEN
      -- #673 : arrêt « adherent » fait, au journal des actions (un dépôt par ligne).
      v_ref := NEW.id::text;
      v_membre := NEW.member_id;
      v_auteur := NEW.member_id;
      SELECT bm.plan_id INTO v_plan FROM box_members bm WHERE bm.id = NEW.box_member_id;
    ELSE
      RAISE EXCEPTION 'type de notification inconnu : %', v_type;
    END IF;

    IF v_membre IS NOT NULL AND EXISTS (
      SELECT 1 FROM boxes WHERE id = NEW.box_id AND archived_at IS NULL
    ) THEN
      INSERT INTO box_manager_notifications (box_id, type, event_ref, member_id, plan_id, class_starts_at, actor_id)
      VALUES (NEW.box_id, v_type, v_ref, v_membre, v_plan, v_cours, v_auteur)
      ON CONFLICT (type, event_ref) DO NOTHING;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    -- Une notification ne bloque jamais un paiement, une réservation ou une invitation.
    RAISE WARNING 'NOTIF_GERANT_NON_FILEE: % (%, %)', v_type, SQLSTATE, SQLERRM;
  END;
  RETURN NULL;
END;
$function$;

-- Un dépôt par arrêt « adherent » fait : à l'insertion déjà faite (abonnement
-- déjà en fin de période), ou quand applied_at se renseigne (une fois, garde).
CREATE TRIGGER trg_notif_gerant_depart_adherent
  AFTER INSERT OR UPDATE OF applied_at ON public.box_member_subscription_actions
  FOR EACH ROW
  WHEN (NEW.motif = 'adherent' AND NEW.applied_at IS NOT NULL)
  EXECUTE FUNCTION internal.filer_notification_gerant('member_left');

-- ── Contrôle après écriture ──────────────────────────────────────────────────
DO $apres$
BEGIN
  IF (SELECT count(*) FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
         AND column_name IN ('motif', 'applied_at', 'email_claimed_at', 'member_id', 'actor_id') AND is_nullable = 'YES') <> 5
     OR (SELECT count(*) FROM pg_constraint WHERE conrelid = 'public.box_member_subscription_actions'::regclass
           AND contype = 'f' AND confrelid = 'public.profiles'::regclass AND confdeltype = 'n' AND convalidated) <> 2
     OR (SELECT count(*) FROM pg_constraint WHERE conrelid = 'public.box_member_subscription_actions'::regclass AND contype = 'f') <> 2
     OR (SELECT indexdef FROM pg_indexes WHERE schemaname = 'public' AND indexname = 'box_member_subscription_actions_stripe_unique')
          IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id, action, box_stop_id, motif) NULLS NOT DISTINCT WHERE (stripe_subscription_id IS NOT NULL)'
     OR (SELECT indexdef FROM pg_indexes WHERE schemaname = 'public' AND indexname = 'box_member_subscription_actions_adherent_unique')
          IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_adherent_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id) WHERE (motif = ''adherent''::text)'
     OR (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.box_member_subscription_actions'::regclass
           AND NOT tgisinternal AND tgfoid = 'internal.box_member_subscription_actions_gardes()'::regprocedure) <> 2
     OR has_function_privilege('authenticated', 'internal.box_member_subscription_actions_gardes()', 'EXECUTE')
     OR has_function_privilege('anon', 'internal.box_member_subscription_actions_gardes()', 'EXECUTE')
     OR has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'UPDATE')
     OR has_table_privilege('anon', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('service_role', 'public.box_member_subscription_actions', 'DELETE')
     OR has_table_privilege('authenticated', 'public.box_manager_notifications', 'INSERT')
     OR has_table_privilege('anon', 'public.box_manager_notifications', 'INSERT')
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_manager_notifications_type_check')
          IS DISTINCT FROM 'CHECK ((type = ANY (ARRAY[''subscription_paid''::text, ''payment_failed''::text, ''booked_without_plan''::text, ''invitation_accepted''::text, ''plan_change_request''::text, ''member_left''::text])))' THEN
    RAISE EXCEPTION 'DEPART_CONTROLE: le journal ou la file ne sont pas dans l''état attendu après écriture';
  END IF;
  IF (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_manager_notifications_member_id_fkey')
       IS DISTINCT FROM 'FOREIGN KEY (member_id) REFERENCES profiles(id) ON DELETE SET NULL'
     OR NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_notif_gerant_depart_adherent'
                     AND tgrelid = 'public.box_member_subscription_actions'::regclass AND tgenabled = 'O')
     OR has_function_privilege('authenticated', 'internal.filer_notification_gerant()', 'EXECUTE')
     OR has_function_privilege('anon', 'internal.filer_notification_gerant()', 'EXECUTE') THEN
    RAISE EXCEPTION 'DEPART_CONTROLE: dépôt de « member_left » absent ou ouvert au client';
  END IF;
END $apres$;

COMMIT;
