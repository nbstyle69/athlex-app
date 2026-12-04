-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270175000000_journal_depart_adherent.sql
-- (athlex-app #673, PR 1)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : les tests le rejouent dans leur transaction annulée).
--
-- Remet le journal et la file dans l'état de 20270174 : garde telle que lue en
-- prod le 04/12/2026 (md5 cd4cc821d883e8cc4760c72301f23005), index d'unicité
-- (abonnement, action, box_stop_id), member_id / actor_id obligatoires sans
-- clé étrangère, colonnes motif / applied_at / email_claimed_at retirées,
-- commentaire de 20270174, contrainte de type de la file à cinq valeurs,
-- member_id de la file obligatoire en ON DELETE CASCADE, dépôt des
-- notifications de 20270147 (md5 df14724f0a600ea18fb1056e7148b940), sans le
-- déclencheur du départ.
--
-- Garde : refuse d'agir si une ligne du journal porte un motif, une date
-- applied_at ou email_claimed_at, ou une référence vidée par la suppression
-- d'un compte, ou si la file contient un « member_left ». Ces lignes ne
-- tiendraient pas dans l'ancien schéma, et le journal est en ajout seul :
-- elles se décident une par une.
-- Vérifié sur le rejeu par supabase/tests/journal_depart_adherent.sql (R).
-- ═════════════════════════════════════════════════════════════════════════════

DO $retour$
BEGIN
  IF EXISTS (SELECT 1 FROM public.box_member_subscription_actions
              WHERE motif IS NOT NULL OR applied_at IS NOT NULL OR email_claimed_at IS NOT NULL
                 OR member_id IS NULL OR actor_id IS NULL)
     OR EXISTS (SELECT 1 FROM public.box_manager_notifications WHERE type = 'member_left' OR member_id IS NULL) THEN
    RAISE EXCEPTION 'DEPART_RETOUR_ETAT: des lignes portent un arrêt de l''adhérent, une référence vidée, un « member_left » ou une notification sans membre : rien n''est écrit';
  END IF;
END $retour$;

DROP TRIGGER trg_notif_gerant_depart_adherent ON public.box_member_subscription_actions;

-- Dépôt des notifications : définition de 20270147, telle que lue en prod le 04/12/2026.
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

ALTER TABLE public.box_manager_notifications
  DROP CONSTRAINT box_manager_notifications_member_id_fkey,
  ADD CONSTRAINT box_manager_notifications_member_id_fkey
    FOREIGN KEY (member_id) REFERENCES public.profiles (id) ON DELETE CASCADE,
  ALTER COLUMN member_id SET NOT NULL,
  DROP CONSTRAINT box_manager_notifications_type_check,
  ADD CONSTRAINT box_manager_notifications_type_check CHECK (type = ANY (ARRAY[
    'subscription_paid'::text, 'payment_failed'::text, 'booked_without_plan'::text,
    'invitation_accepted'::text, 'plan_change_request'::text]));

DROP INDEX public.box_member_subscription_actions_adherent_unique;
DROP INDEX public.box_member_subscription_actions_stripe_unique;
ALTER TABLE public.box_member_subscription_actions
  DROP CONSTRAINT box_member_subscription_actions_member_id_fkey,
  DROP CONSTRAINT box_member_subscription_actions_actor_id_fkey,
  DROP CONSTRAINT box_member_subscription_actions_suivi_check,
  DROP CONSTRAINT box_member_subscription_actions_adherent_check,
  DROP CONSTRAINT box_member_subscription_actions_motif_check,
  DROP COLUMN email_claimed_at,
  DROP COLUMN applied_at,
  DROP COLUMN motif,
  ALTER COLUMN member_id SET NOT NULL,
  ALTER COLUMN actor_id SET NOT NULL;
CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique
  ON public.box_member_subscription_actions (stripe_subscription_id, action, box_stop_id) NULLS NOT DISTINCT
  WHERE stripe_subscription_id IS NOT NULL;

COMMENT ON TABLE public.box_member_subscription_actions IS
  'Journal en ajout seul des arrêts d''abonnement d''adhérents décidés par un gérant, un super-admin ou l''arrêt de l''abonnement AthleX de la box (box_stop_id), et des reprises de ces derniers. Sans clé étrangère : l''historique survit à la suppression du membre ou de la box. Écrit par le Manager (clé serveur) ; notified_at se renseigne une seule fois.';

-- Garde : définition de 20270174, telle que lue en prod le 04/12/2026.
CREATE OR REPLACE FUNCTION internal.box_member_subscription_actions_gardes()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF TG_OP = 'TRUNCATE' OR TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'APPEND_ONLY: un arrêt d''abonnement journalisé ne se supprime pas.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF OLD.notified_at IS NULL AND NEW.notified_at IS NOT NULL
       AND (to_jsonb(NEW) - 'notified_at') = (to_jsonb(OLD) - 'notified_at') THEN
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'APPEND_ONLY: un arrêt d''abonnement journalisé ne se modifie pas (seul notified_at se renseigne, une fois).'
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
  -- #501 : un super-admin peut aussi être l'auteur (arrêt de l'abonnement AthleX de la box, archivage).
  IF NOT (EXISTS (SELECT 1 FROM public.boxes WHERE id = NEW.box_id AND owner_id = NEW.actor_id)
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

DO $controle$
BEGIN
  IF md5(replace(pg_get_functiondef('internal.box_member_subscription_actions_gardes()'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'cd4cc821d883e8cc4760c72301f23005' THEN
    RAISE EXCEPTION 'DEPART_RETOUR_CONTROLE: la garde n''est pas revenue à celle de la prod';
  END IF;
  IF md5(replace(pg_get_functiondef('internal.filer_notification_gerant()'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'df14724f0a600ea18fb1056e7148b940' THEN
    RAISE EXCEPTION 'DEPART_RETOUR_CONTROLE: le dépôt des notifications n''est pas revenu à celui de la prod';
  END IF;
END $controle$;
