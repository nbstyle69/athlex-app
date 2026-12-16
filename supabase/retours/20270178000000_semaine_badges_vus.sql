-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270178000000_semaine_badges_vus.sql (#702)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : les tests le rejouent dans leur propre
-- transaction annulée).
--
-- Supprime my_session_week(), mark_badges_seen() et la colonne seen_at (son
-- contenu est perdu : l'app d'avant ne la lit pas), et remet à authenticated
-- INSERT et UPDATE sur la table entière, comme relevé en prod le 16/12/2026.
-- Les badges eux-mêmes ne bougent pas.
-- ═════════════════════════════════════════════════════════════════════════════

DROP FUNCTION public.mark_badges_seen(text[]);
DROP FUNCTION public.my_session_week();
ALTER TABLE public.athlete_badges DROP COLUMN seen_at;

-- Le REVOKE de table retire aussi les droits de colonne.
REVOKE INSERT, UPDATE ON TABLE public.athlete_badges FROM authenticated;
GRANT INSERT, UPDATE ON TABLE public.athlete_badges TO authenticated;

DO $apres$
DECLARE
  v_table text;
  v_colonnes text;
BEGIN
  SELECT string_agg(r || ':' || p, '|' ORDER BY r) INTO v_table
    FROM (SELECT a.grantee::regrole::text AS r, string_agg(a.privilege_type, ',' ORDER BY a.privilege_type) AS p
            FROM pg_class c, aclexplode(c.relacl) a
           WHERE c.oid = 'public.athlete_badges'::regclass
             AND a.grantee IN ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)
           GROUP BY 1) x;
  SELECT string_agg(att.attname || '=' || att.attacl::text, ' ') INTO v_colonnes
    FROM pg_attribute att
   WHERE att.attrelid = 'public.athlete_badges'::regclass AND att.attnum > 0 AND att.attacl IS NOT NULL;
  IF v_table IS DISTINCT FROM 'anon:MAINTAIN,SELECT|authenticated:DELETE,INSERT,MAINTAIN,SELECT,UPDATE|service_role:DELETE,INSERT,MAINTAIN,REFERENCES,SELECT,TRIGGER,TRUNCATE,UPDATE'
     OR v_colonnes IS NOT NULL THEN
    RAISE EXCEPTION 'SEMAINE_BADGES_RETOUR: droits d''athlete_badges différents du relevé (table %, colonnes %)', v_table, v_colonnes;
  END IF;
END $apres$;
