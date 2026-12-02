-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270172000000_remise_abonnement.sql
-- (nbstyle69/AthleX-Manager#482, lot 5, PR 1)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Retire les quatre fonctions et le journal. Aucune fonction ni règle existante
-- n'avait été redéfinie : rien d'autre à remettre.
--
-- Garde : refuse d'agir si le journal contient une ligne. Une remise posée a un
-- bon chez Stripe : effacer sa trace sans retirer le bon laisserait une remise
-- que plus rien ne décrit. Ces cas se décident un par un.
-- Vérifié sur le rejeu par supabase/tests/remise_abonnement.sql (R1).
-- ═════════════════════════════════════════════════════════════════════════════

DO $retour$
BEGIN
  IF EXISTS (SELECT 1 FROM internal.box_subscription_discounts) THEN
    RAISE EXCEPTION 'REMISE_RETOUR_ETAT: le journal des remises n''est pas vide : rien n''est écrit';
  END IF;
END $retour$;

DROP FUNCTION public.get_remise_box(uuid);
DROP FUNCTION public.retirer_remise_box(uuid, uuid);
DROP FUNCTION public.attacher_bon_remise_box(uuid, text);
DROP FUNCTION public.poser_remise_box(uuid, integer, text, integer, uuid);
DROP FUNCTION internal.remise_en_jsonb(internal.box_subscription_discounts);
DROP TABLE internal.box_subscription_discounts;
