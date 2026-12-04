-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270174000000_journal_actions_arret_box.sql
-- (nbstyle69/AthleX-Manager#501)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Remet le journal dans l'état de 20270120 : garde telle que lue en prod le
-- 04/12/2026 (md5 d05cf020e67052cc9a408a88bc0d464a), action « stop » seule,
-- index d'unicité (abonnement, action), commentaire d'origine, colonne
-- box_stop_id retirée.
--
-- Garde : refuse d'agir si une ligne porte un box_stop_id ou une reprise. Ces
-- lignes ne tiendraient pas dans l'ancien schéma, et le journal est en ajout
-- seul : elles se décident une par une. Les lignes dont l'auteur est un
-- super-admin (sans box_stop_id) restent : l'ancienne garde ne contrôlait
-- que l'insertion.
-- Vérifié sur le rejeu par supabase/tests/journal_actions_arret_box.sql (R1).
-- ═════════════════════════════════════════════════════════════════════════════

DO $retour$
BEGIN
  IF EXISTS (SELECT 1 FROM public.box_member_subscription_actions WHERE box_stop_id IS NOT NULL OR action = 'reprise') THEN
    RAISE EXCEPTION 'ACTIONS_RETOUR_ETAT: des lignes portent un arrêt de box ou une reprise : rien n''est écrit';
  END IF;
END $retour$;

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
  IF NOT (EXISTS (SELECT 1 FROM public.boxes WHERE id = NEW.box_id AND owner_id = NEW.actor_id)
          OR EXISTS (SELECT 1 FROM public.box_members
                      WHERE box_id = NEW.box_id AND member_id = NEW.actor_id
                        AND role = 'owner' AND COALESCE(status, 'active') = 'active')) THEN
    RAISE EXCEPTION 'JOURNAL_ARRET: l''auteur % n''est pas gérant de la box.', NEW.actor_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END;
$function$;

DROP INDEX public.box_member_subscription_actions_stripe_unique;
CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique
  ON public.box_member_subscription_actions (stripe_subscription_id, action)
  WHERE stripe_subscription_id IS NOT NULL;

ALTER TABLE public.box_member_subscription_actions
  DROP CONSTRAINT box_member_subscription_actions_reprise_check,
  DROP CONSTRAINT box_member_subscription_actions_action_check,
  ADD CONSTRAINT box_member_subscription_actions_action_check CHECK (action IN ('stop'));

ALTER TABLE public.box_member_subscription_actions DROP COLUMN box_stop_id;

COMMENT ON TABLE public.box_member_subscription_actions IS
  'Journal en ajout seul des arrêts d''abonnement décidés par un gérant. Sans clé étrangère : l''historique survit à la suppression du membre ou de la box. Écrit par le Manager (clé serveur) ; notified_at se renseigne une seule fois.';
