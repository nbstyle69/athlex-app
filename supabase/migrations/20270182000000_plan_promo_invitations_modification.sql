-- ═════════════════════════════════════════════════════════════════════════════
-- Codes promo et invitations : limites du plan contrôlées aussi à la
-- modification (nbstyle69/athlex-app#684, suite de nbstyle69/AthleX-Manager#482)
--
-- Appliquée en prod : OUI, le 21/12/2026 vers 18:14:58 heure de Paris (17:14:58 UTC,
-- lancement de psql ; la base ne garde pas l'horodatage de validation), sur feu
-- vert de Nab, en une transaction (psql -X, ON_ERROR_STOP, BEGIN/COMMIT du
-- fichier, PGCLIENTENCODING=UTF8), ce fichier seul ; dump d'avant
-- db-dumps/2026-12-21/athlex-prod-public-internal-20261221T171409Z.dump
-- (sha256 045484b252b15f24a0ca605b3776912f899c96a307d9f20d638473b7836bac16,
-- aller-retour vérifié, 147 TABLE DATA / 546 ACL / 350 POLICY) ; précontrôle en
-- lecture seule conforme, garde d'après passée (4 déclencheurs aux md5 attendus,
-- gardes inchangées), audit des droits 51/51 ; test réel en transaction annulée
-- (box passée en coach : réactivation d'un code et formule payante à régler à
-- la box refusées, désactivation et consommation acceptées), sans trace.
--
-- Constat (lot 6 de #482, remarque C ; confirmé en prod en lecture seule le
-- 21/12/2026) : trg_membership_promo_codes_plan et trg_box_invitations_plan
-- ne gardent que l'INSERT. authenticated a UPDATE sur les deux tables (règles
-- RLS du gérant) : une écriture directe par l'API pouvait réactiver un code
-- promo créé avant une descente de plan, ou rouvrir / modifier une invitation
-- (formule, mode de paiement, encaissement) que la création aurait refusée.
--
-- Correction : deux déclencheurs NOUVEAUX, posés à côté des existants, qui
-- appellent les MÊMES fonctions de garde que la création (aucune fonction
-- créée ni redéfinie) : même refus PLAN_LIMITE, même « réservé au plan », même
-- règle pour le staff et la clé serveur (aucune dispense, comme toutes les
-- limites du plan). Ils ne jouent que quand la modification donne un droit :
--   membership_promo_codes  trg_membership_promo_codes_plan_maj
--     BEFORE UPDATE OF is_active, expires_at, box_id, quand le code est actif
--     après la modification ET qu'il vient d'être réactivé, changé de box, ou
--     que sa date d'expiration est prolongée ou levée ;
--   box_invitations         trg_box_invitations_plan_maj
--     BEFORE UPDATE OF status, plan_id, payment_mode, cash_collected, box_id,
--     quand l'invitation est ouverte (pending) après la modification ET que
--     l'une de ces colonnes change (réouverture, autre formule, autre mode,
--     encaissement, autre box).
-- Restent permises, sans contrôle : désactivation d'un code, raccourcissement
-- de son expiration, toute autre colonne ; consommation d'une invitation
-- (accepted), révocation (revoked), relance (jeton et expires_at), suivi
-- d'envoi, toute écriture sur une invitation qui n'est plus ouverte.
--
-- Définitions de prod relevées le 21/12/2026 (md5 calculés par la base) :
--   internal.garder_plan_invitation()   0d871c7c39b208a0e88ac8e2fa99d52d
--   internal.garder_plan_code_promo()   a9dfb762803fe40c3af612fafdaf96b4
--   trg_box_invitations_plan (pg_get_triggerdef)          d95ae4be3c124cbbeaf4d9f7c434b3c0
--   trg_membership_promo_codes_plan (pg_get_triggerdef)   7008246ec6161c94d6ce47f81be0613f
--
-- Contrôlée par supabase/tests/plan_promo_invitations_modification.sql.
-- Retour arrière : supabase/retours/20270182000000_plan_promo_invitations_modification.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

DO $garde$
DECLARE
  v_inv   text := md5(pg_get_functiondef('internal.garder_plan_invitation()'::regprocedure));
  v_promo text := md5(pg_get_functiondef('internal.garder_plan_code_promo()'::regprocedure));
  v_t_inv   text := (SELECT md5(pg_get_triggerdef(oid)) FROM pg_trigger
                      WHERE tgrelid = 'public.box_invitations'::regclass AND tgname = 'trg_box_invitations_plan');
  v_t_promo text := (SELECT md5(pg_get_triggerdef(oid)) FROM pg_trigger
                      WHERE tgrelid = 'public.membership_promo_codes'::regclass AND tgname = 'trg_membership_promo_codes_plan');
BEGIN
  IF v_inv <> '0d871c7c39b208a0e88ac8e2fa99d52d' OR v_promo <> 'a9dfb762803fe40c3af612fafdaf96b4' THEN
    RAISE EXCEPTION 'PLAN_MODIFICATION_PRECONTROLE: gardes inattendues (invitation %, code promo %) : rien n''est écrit', v_inv, v_promo;
  END IF;
  IF v_t_inv IS DISTINCT FROM 'd95ae4be3c124cbbeaf4d9f7c434b3c0' OR v_t_promo IS DISTINCT FROM '7008246ec6161c94d6ce47f81be0613f' THEN
    RAISE EXCEPTION 'PLAN_MODIFICATION_PRECONTROLE: déclencheurs de création inattendus (invitation %, code promo %) : rien n''est écrit', v_t_inv, v_t_promo;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgname IN ('trg_box_invitations_plan_maj', 'trg_membership_promo_codes_plan_maj')) THEN
    RAISE EXCEPTION 'PLAN_MODIFICATION_PRECONTROLE: déclencheurs de modification déjà présents';
  END IF;
END $garde$;

CREATE TRIGGER trg_membership_promo_codes_plan_maj
  BEFORE UPDATE OF is_active, expires_at, box_id ON public.membership_promo_codes
  FOR EACH ROW
  WHEN (NEW.is_active AND (NOT OLD.is_active
                           OR OLD.box_id IS DISTINCT FROM NEW.box_id
                           OR (OLD.expires_at IS NOT NULL AND (NEW.expires_at IS NULL OR NEW.expires_at > OLD.expires_at))))
  EXECUTE FUNCTION internal.garder_plan_code_promo();

CREATE TRIGGER trg_box_invitations_plan_maj
  BEFORE UPDATE OF status, plan_id, payment_mode, cash_collected, box_id ON public.box_invitations
  FOR EACH ROW
  WHEN (NEW.status = 'pending' AND (OLD.status IS DISTINCT FROM NEW.status
                                    OR OLD.plan_id IS DISTINCT FROM NEW.plan_id
                                    OR OLD.payment_mode IS DISTINCT FROM NEW.payment_mode
                                    OR OLD.cash_collected IS DISTINCT FROM NEW.cash_collected
                                    OR OLD.box_id IS DISTINCT FROM NEW.box_id))
  EXECUTE FUNCTION internal.garder_plan_invitation();

DO $apres$
DECLARE
  v text;
BEGIN
  SELECT string_agg(tgname || '=' || md5(pg_get_triggerdef(oid)), ' ' ORDER BY tgname) INTO v FROM pg_trigger
   WHERE tgname IN ('trg_box_invitations_plan', 'trg_box_invitations_plan_maj',
                    'trg_membership_promo_codes_plan', 'trg_membership_promo_codes_plan_maj')
     AND tgenabled = 'O';
  IF v IS DISTINCT FROM 'trg_box_invitations_plan=d95ae4be3c124cbbeaf4d9f7c434b3c0 trg_box_invitations_plan_maj=5ae3145c74e60c173ee95dce48db9f3c trg_membership_promo_codes_plan=7008246ec6161c94d6ce47f81be0613f trg_membership_promo_codes_plan_maj=704a9345aa9839fcbe70e7d5bd64c8b8' THEN
    RAISE EXCEPTION 'PLAN_MODIFICATION_APRES: déclencheurs inattendus : %', v;
  END IF;
  IF md5(pg_get_functiondef('internal.garder_plan_invitation()'::regprocedure)) <> '0d871c7c39b208a0e88ac8e2fa99d52d'
     OR md5(pg_get_functiondef('internal.garder_plan_code_promo()'::regprocedure)) <> 'a9dfb762803fe40c3af612fafdaf96b4' THEN
    RAISE EXCEPTION 'PLAN_MODIFICATION_APRES: une garde a changé';
  END IF;
END $apres$;

COMMIT;
