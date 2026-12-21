-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270182000000_plan_promo_invitations_modification.sql
--
-- À jouer en UNE transaction :  psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test plan_promo_invitations_modification.sql
-- le rejoue dans sa propre transaction annulée).
--
-- Retire les deux déclencheurs de modification. Les déclencheurs de création
-- et les fonctions de garde, que la migration n'a pas touchés, restent tels que
-- relevés en prod le 21/12/2026 (contrôlés ci-dessous).
-- ═════════════════════════════════════════════════════════════════════════════

DROP TRIGGER trg_membership_promo_codes_plan_maj ON public.membership_promo_codes;
DROP TRIGGER trg_box_invitations_plan_maj ON public.box_invitations;

DO $retour$
DECLARE
  v text;
BEGIN
  SELECT string_agg(tgname || '=' || md5(pg_get_triggerdef(oid)), ' ' ORDER BY tgname) INTO v FROM pg_trigger
   WHERE tgname IN ('trg_box_invitations_plan', 'trg_box_invitations_plan_maj',
                    'trg_membership_promo_codes_plan', 'trg_membership_promo_codes_plan_maj')
     AND tgenabled = 'O';
  IF v IS DISTINCT FROM 'trg_box_invitations_plan=d95ae4be3c124cbbeaf4d9f7c434b3c0 trg_membership_promo_codes_plan=7008246ec6161c94d6ce47f81be0613f'
     OR md5(pg_get_functiondef('internal.garder_plan_invitation()'::regprocedure)) <> '0d871c7c39b208a0e88ac8e2fa99d52d'
     OR md5(pg_get_functiondef('internal.garder_plan_code_promo()'::regprocedure)) <> 'a9dfb762803fe40c3af612fafdaf96b4' THEN
    RAISE EXCEPTION 'PLAN_MODIFICATION_RETOUR: état inattendu après retour : %', v;
  END IF;
END $retour$;
