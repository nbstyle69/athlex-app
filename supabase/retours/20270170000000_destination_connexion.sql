-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270170000000_destination_connexion.sql
-- (nbstyle69/AthleX-Manager#483, lot 3)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Retire la seule fonction créée. Aucune fonction ni règle existante n'avait
-- été redéfinie, aucune donnée n'est écrite : rien d'autre à remettre.
-- À jouer APRÈS le retrait du site de tout appel à get_my_destination (lot 4),
-- sinon la connexion tombe en erreur.
-- Vérifié sur le rejeu par supabase/tests/destination_connexion.sql (R1).
-- ═════════════════════════════════════════════════════════════════════════════

DROP FUNCTION public.get_my_destination(uuid);
NOTIFY pgrst, 'reload schema';
