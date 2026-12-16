-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270176000000_message_read_markers.sql
-- (athlex-app #703, PR 1)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : les tests le rejouent dans leur transaction annulée).
--
-- Retire la fonction puis la table (règle et index partent avec elle). Les
-- dates de lecture gardées sont perdues : l'app retombe sur son cache local,
-- comme avant la migration. Aucun autre objet ne dépend de la table.
-- Vérifié sur le rejeu par supabase/tests/message_read_markers.sql (R).
-- ═════════════════════════════════════════════════════════════════════════════

DROP FUNCTION public.mark_messages_seen(uuid);
DROP TABLE public.message_read_markers;
