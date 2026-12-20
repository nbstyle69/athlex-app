-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270180000000_catalogue_clean_snatch.sql (nbstyle69/AthleX-Manager#521, lot 17)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Supprime les seules lignes ajoutées, par id. Généré par
-- packages/wod-engine/scripts/catalogue-clean-snatch.cjs.
-- ═════════════════════════════════════════════════════════════════════════════

DELETE FROM public.movement_catalog
 WHERE id IN (
    'clean',
    'snatch'
 );
