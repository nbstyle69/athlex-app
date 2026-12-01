-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270169000000_plans_offres_descente.sql
-- (nbstyle69/AthleX-Manager#482, lot 3b)
--
-- À jouer en UNE transaction, et AVANT le retour de 20270168 si les deux sont
-- défaits (trg_box_subscriptions_plan_descente dépend de box_subscriptions.plan) :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Retire le déclencheur de descente et les trois fonctions. Aucune fonction ni
-- règle existante n'avait été redéfinie, aucune donnée n'est écrite par ce lot :
-- rien d'autre à remettre, aucune garde d'état nécessaire.
-- Vérifié sur le rejeu par supabase/tests/plans_offres_descente.sql (R1).
-- ═════════════════════════════════════════════════════════════════════════════

DROP TRIGGER trg_box_subscriptions_plan_descente ON public.box_subscriptions;
DROP FUNCTION internal.garder_descente_plan();
DROP FUNCTION public.get_refus_changement_plan(uuid, text);
DROP FUNCTION internal.refus_changement_plan(uuid, text);
DROP FUNCTION public.get_box_plan_serveur(uuid);
