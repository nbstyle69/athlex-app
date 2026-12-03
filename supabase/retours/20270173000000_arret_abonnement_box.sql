-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270173000000_arret_abonnement_box.sql
-- (nbstyle69/AthleX-Manager#501, PR A)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Retire les cinq fonctions, les deux fonctions internes et le journal. Aucune
-- fonction ni règle existante n'avait été redéfinie : rien d'autre à remettre.
--
-- Garde : refuse d'agir si le journal contient une ligne. Un arrêt journalisé
-- a eu lieu chez Stripe et le gérant a pu en être prévenu : effacer sa trace
-- ferait perdre qui a arrêté quoi. Ces cas se décident un par un.
-- Vérifié sur le rejeu par supabase/tests/arret_abonnement_box.sql (R1).
-- ═════════════════════════════════════════════════════════════════════════════

DO $retour$
BEGIN
  IF EXISTS (SELECT 1 FROM internal.box_subscription_stops) THEN
    RAISE EXCEPTION 'ARRET_RETOUR_ETAT: le journal des arrêts n''est pas vide : rien n''est écrit';
  END IF;
END $retour$;

DROP FUNCTION public.get_arret_abonnement_box(uuid);
DROP FUNCTION public.reserver_notification_arret_box(uuid, text);
DROP FUNCTION public.annuler_arret_abonnement_box(uuid, text, uuid);
DROP FUNCTION public.confirmer_arret_abonnement_box(uuid);
DROP FUNCTION public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid);
DROP FUNCTION internal.verrou_arret_box(uuid);
DROP FUNCTION internal.arret_en_jsonb(internal.box_subscription_stops);
DROP TABLE internal.box_subscription_stops;
