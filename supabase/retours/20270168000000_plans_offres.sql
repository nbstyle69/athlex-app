-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270168000000_plans_offres.sql
-- (nbstyle69/AthleX-Manager#482, lot 3)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Retire les déclencheurs, les fonctions, le journal des dépassements et
-- box_subscriptions.plan. Aucune fonction ni règle existante n'avait été
-- redéfinie : rien d'autre à remettre.
--
-- Garde : refuse d'agir si une box n'est pas en plan `box` (ses limites et son
-- retrait de l'annuaire disparaîtraient sans décision) ou si un dépassement a
-- été journalisé (la trace serait perdue). Ces cas se décident un par un.
-- Vérifié sur le rejeu par supabase/tests/plans_offres.sql (R1).
-- ═════════════════════════════════════════════════════════════════════════════

DO $retour$
BEGIN
  IF EXISTS (SELECT 1 FROM public.box_subscriptions WHERE plan <> 'box') THEN
    RAISE EXCEPTION 'PLANS_OFFRES_RETOUR_ETAT: des box ne sont pas en plan box : rien n''est écrit';
  END IF;
  IF EXISTS (SELECT 1 FROM internal.plan_depassements) THEN
    RAISE EXCEPTION 'PLANS_OFFRES_RETOUR_ETAT: des dépassements sont journalisés : rien n''est écrit';
  END IF;
END $retour$;

DROP TRIGGER trg_boxes_garde_annuaire ON public.boxes;
DROP TRIGGER trg_box_subscriptions_plan_annuaire ON public.box_subscriptions;
DROP TRIGGER trg_box_subscriptions_plan_annuaire_insert ON public.box_subscriptions;
DROP TRIGGER trg_membership_promo_codes_plan ON public.membership_promo_codes;
DROP TRIGGER trg_tournaments_plan ON public.tournaments;
DROP TRIGGER trg_membership_plans_plan ON public.membership_plans;
DROP TRIGGER trg_box_cash_payments_plan ON public.box_cash_payments;
DROP TRIGGER trg_box_invitations_plan ON public.box_invitations;
DROP TRIGGER trg_box_members_plan ON public.box_members;

DROP FUNCTION internal.garder_annuaire_box();
DROP FUNCTION internal.suivre_plan_annuaire();
DROP FUNCTION internal.garder_plan_code_promo();
DROP FUNCTION internal.garder_plan_tournoi();
DROP FUNCTION internal.garder_plan_formule();
DROP FUNCTION internal.garder_plan_comptoir();
DROP FUNCTION internal.garder_plan_invitation();
DROP FUNCTION public.ecrire_adhesion_toleree(uuid, uuid, jsonb, text);
DROP FUNCTION internal.garder_plan_membre();
DROP TABLE internal.plan_depassements;
DROP FUNCTION public.get_box_plan_droits(uuid);
DROP FUNCTION internal.lever_refus_plan(jsonb);
DROP FUNCTION internal.refus_plan(uuid, text, text);
DROP FUNCTION internal.coachs_actifs(uuid);
DROP FUNCTION internal.athletes_actifs(uuid);
DROP FUNCTION internal.plan_droits(text);
DROP FUNCTION internal.plan_de_box(uuid);

ALTER TABLE public.box_subscriptions DROP COLUMN plan;
