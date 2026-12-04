-- ═════════════════════════════════════════════════════════════════════════════
-- Journal des actions sur les abonnements d'adhérents : arrêts et reprises
-- décidés par l'arrêt de l'abonnement AthleX d'une box
-- (nbstyle69/AthleX-Manager#501)
--
-- Appliquée en prod : OUI, le 03/12/2026 à 23:47:21 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert
-- écrit de Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-03/athlex-prod-public-internal-20261203T234630Z.dump,
-- sha256 dabe7a516563ede6219f241b1d6bc2b6e7e7ef3ad29411b79ce227ac720b8f38
-- relu depuis le bucket, 145 TABLE DATA, 531 ACL, 349 POLICY ; recontrôle juste
-- avant : garde md5 d05cf020…, 20270174 absente du registre, aucun doublon
-- (abonnement, action) ; résultat : garde md5 cd4cc821…, colonne et index
-- présents, droits, règles et déclencheurs du journal inchangés, 3 lignes au
-- journal inchangées, reste de la base inchangé (empreintes) ; audit grants-prod
-- 49/49 ; test réel en transaction annulée (6 cas conformes, aucune trace).
--
-- Règle produit (Nab, 04/12/2026) : arrêter l'abonnement AthleX d'une box
-- arrête aussi les abonnements en ligne de ses adhérents ; annuler un arrêt
-- programmé de la box rétablit ceux-là, et seulement ceux-là. Le journal
-- `public.box_member_subscription_actions` (20270120) ne le permettait pas :
--   * sa garde refusait un auteur qui n'est pas gérant de la box (l'arrêt est
--     décidé par un super-admin) — c'est aussi pourquoi l'archivage lancé par un
--     super-admin ne journalisait pas les arrêts de ses adhérents ;
--   * rien ne reliait l'arrêt d'un adhérent à l'arrêt de la box ;
--   * seule l'action « stop » existait, une fois par abonnement.
--
-- Ce que la migration change, et rien d'autre :
--   1. colonne `box_stop_id` uuid, facultative, SANS clé étrangère (comme les
--      autres identifiants du journal : l'historique survit à tout) : l'arrêt
--      de la box (`internal.box_subscription_stops.id`) qui a décidé cette
--      ligne ; vide pour un arrêt du gérant, de l'adhérent ou de l'archivage ;
--   2. action « reprise » en plus de « stop » ; une reprise porte toujours un
--      `box_stop_id` (contrainte de table) ;
--   3. index d'unicité sur (abonnement, action, box_stop_id), les vides
--      traités comme égaux (NULLS NOT DISTINCT) : un arrêt du gérant reste
--      unique par abonnement, comme avant ; un même abonnement peut être
--      arrêté par la box, repris, puis arrêté par un autre arrêt de la box ;
--   4. garde redéfinie EN PARTANT DE SA DÉFINITION EN PROD (md5 vérifié au
--      précontrôle, identique à 20270120), avec trois ajouts à l'insertion :
--        - l'auteur est gérant de la box OU super-admin (`profiles.role`) ;
--        - un `box_stop_id` renseigné désigne un arrêt de CETTE box ;
--        - une reprise suit un arrêt en fin de période du même abonnement, de
--          la même adhésion, portant le même `box_stop_id` : un arrêt du
--          gérant ou de l'adhérent (box_stop_id vide) ne se reprend jamais.
--      Le reste de la garde (ajout seul, notified_at une fois, box et
--      adhésion réelles) est inchangé.
-- Droits, RLS, règle de lecture et déclencheurs : inchangés.
-- Lecteurs du journal (`get_my_membership_billing` et ses deux devancières) :
-- inchangés ; ils lisent le dernier « stop », que l'app n'affiche que pour un
-- abonnement terminé.
--
-- Retour arrière : supabase/retours/20270174000000_journal_actions_arret_box.sql
-- (refusé si une ligne porte un box_stop_id ou une reprise).
-- Contrôlée par supabase/tests/journal_actions_arret_box.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
BEGIN
  IF md5(replace(pg_get_functiondef('internal.box_member_subscription_actions_gardes()'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'd05cf020e67052cc9a408a88bc0d464a' THEN
    RAISE EXCEPTION 'ACTIONS_PRECONTROLE: la garde du journal n''est pas celle de 20270120 (lue en prod le 04/12/2026)';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions' AND column_name = 'box_stop_id')
     OR to_regclass('internal.box_subscription_stops') IS NULL
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_member_subscription_actions_action_check')
          IS DISTINCT FROM 'CHECK ((action = ''stop''::text))'
     OR (SELECT indexdef FROM pg_indexes WHERE schemaname = 'public' AND indexname = 'box_member_subscription_actions_stripe_unique')
          IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id, action) WHERE (stripe_subscription_id IS NOT NULL)'
     OR EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'box_member_subscription_actions_reprise_check') THEN
    RAISE EXCEPTION 'ACTIONS_PRECONTROLE: le journal n''est pas dans l''état attendu (20270120, 20270173 appliquées, rien de ce lot)';
  END IF;
END $avant$;

-- ── 1. Colonne et contraintes ────────────────────────────────────────────────
ALTER TABLE public.box_member_subscription_actions ADD COLUMN box_stop_id uuid;
COMMENT ON COLUMN public.box_member_subscription_actions.box_stop_id IS
  'Arrêt de l''abonnement AthleX de la box (internal.box_subscription_stops.id) qui a décidé cette ligne (#501). Vide pour un arrêt du gérant, de l''adhérent ou de l''archivage. Sans clé étrangère, comme les autres identifiants du journal.';

ALTER TABLE public.box_member_subscription_actions
  DROP CONSTRAINT box_member_subscription_actions_action_check,
  ADD CONSTRAINT box_member_subscription_actions_action_check CHECK (action IN ('stop', 'reprise')),
  ADD CONSTRAINT box_member_subscription_actions_reprise_check CHECK (action <> 'reprise' OR box_stop_id IS NOT NULL);

DROP INDEX public.box_member_subscription_actions_stripe_unique;
CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique
  ON public.box_member_subscription_actions (stripe_subscription_id, action, box_stop_id) NULLS NOT DISTINCT
  WHERE stripe_subscription_id IS NOT NULL;

COMMENT ON TABLE public.box_member_subscription_actions IS
  'Journal en ajout seul des arrêts d''abonnement d''adhérents décidés par un gérant, un super-admin ou l''arrêt de l''abonnement AthleX de la box (box_stop_id), et des reprises de ces derniers. Sans clé étrangère : l''historique survit à la suppression du membre ou de la box. Écrit par le Manager (clé serveur) ; notified_at se renseigne une seule fois.';

-- ── 2. Garde (définition prod, trois ajouts à l'insertion) ───────────────────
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

-- ── Contrôle après écriture ──────────────────────────────────────────────────
DO $apres$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'box_member_subscription_actions'
                    AND column_name = 'box_stop_id' AND data_type = 'uuid' AND is_nullable = 'YES')
     OR EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.box_member_subscription_actions'::regclass AND contype = 'f')
     OR (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'box_member_subscription_actions_action_check')
          IS DISTINCT FROM 'CHECK ((action = ANY (ARRAY[''stop''::text, ''reprise''::text])))'
     OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'box_member_subscription_actions_reprise_check')
     OR (SELECT indexdef FROM pg_indexes WHERE schemaname = 'public' AND indexname = 'box_member_subscription_actions_stripe_unique')
          IS DISTINCT FROM 'CREATE UNIQUE INDEX box_member_subscription_actions_stripe_unique ON public.box_member_subscription_actions USING btree (stripe_subscription_id, action, box_stop_id) NULLS NOT DISTINCT WHERE (stripe_subscription_id IS NOT NULL)'
     OR (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.box_member_subscription_actions'::regclass
           AND NOT tgisinternal AND tgfoid = 'internal.box_member_subscription_actions_gardes()'::regprocedure) <> 2
     OR has_function_privilege('authenticated', 'internal.box_member_subscription_actions_gardes()', 'EXECUTE')
     OR has_function_privilege('anon', 'internal.box_member_subscription_actions_gardes()', 'EXECUTE')
     OR has_table_privilege('authenticated', 'public.box_member_subscription_actions', 'INSERT')
     OR has_table_privilege('service_role', 'public.box_member_subscription_actions', 'DELETE') THEN
    RAISE EXCEPTION 'ACTIONS_CONTROLE: le journal n''est pas dans l''état attendu après écriture';
  END IF;
END $apres$;

COMMIT;
