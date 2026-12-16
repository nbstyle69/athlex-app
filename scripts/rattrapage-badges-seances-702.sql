-- ═════════════════════════════════════════════════════════════════════════════
-- Rattrapage des séances et badges déjà mérités (#702), APRÈS la migration
-- 20270177000000_badges_seances_serveur.sql.
--
-- Le registre internal.seances_registre ne contient que les séances vues par
-- les déclencheurs depuis la migration. Ce script, joué UNE SEULE FOIS :
--   1. verse l'historique dans le registre, avec les dates déjà en base (la
--      plus ancienne ligne par clé), selon la règle de la migration :
--      clés calculées par internal.cle_seance_whiteboard (WOD de box :
--      membre tout statut ou gérant ; WOD perso : créé par l'athlète ; copie
--      d'un WOD généré : clé du WOD généré), famille genere pour
--      generated_wod_scores (completed_at non nul) et la musculation
--      générée (seulement si le WOD généré est celui de l'athlète),
--      famille muscu pour la musculation sans WOD. Ne sont pas
--      versés : wod_scores sans wod_id, WOD d'une box quittée ou étrangère,
--      WOD supprimé, WOD perso d'un autre, WOD généré d'un autre
--      ou absent, ligne sans date ou sans profil.
--      Une clé déjà au registre garde la plus ancienne des deux dates. C'est
--      le seul endroit où des dates écrites par le client sont reprises ;
--   2. pose first_score et les streak_* dont la condition est remplie
--      (public.badge_condition_met) et qui manquent. Rien n'est retiré.
--   Il marque ensuite le registre (commentaire de la table) : une seconde
--   exécution est refusée.
--
-- Deux modes, en UNE transaction, sous postgres :
--
--   1. Simulation (par défaut) : rien n'est écrit, la transaction est annulée.
--      Se joue en lecture seule :
--        PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 \
--          -c "SET default_transaction_read_only = on" -f scripts/rattrapage-badges-seances-702.sql
--      (psql exécute -c puis -f dans la même session.) Les séries y sont
--      calculées par internal.serie_max sur « registre + historique », sans
--      rien écrire ; l'exécution, elle, passe par badge_condition_met après
--      le versement, et doit retrouver exactement les mêmes nombres.
--
--   2. Exécution, sur feu vert écrit de Nab seulement :
--        PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 \
--          -v executer=1 -v confirmer=702 -f scripts/rattrapage-badges-seances-702.sql
--
-- Sortie : comptages agrégés (par famille, par source, par clé de badge),
-- jamais d'athlète. (psql 10 ou plus : \if, \gset.)
-- Gardes : badge_condition_met dans sa définition de 20270177 (md5), les quatre
-- déclencheurs et le registre présents, rattrapage pas encore fait, rôle
-- postgres ; en exécution, confirmer=702, et les nombres versés et posés
-- doivent égaler ceux simulés dans la même transaction (sinon tout est annulé).
-- ═════════════════════════════════════════════════════════════════════════════

\set ON_ERROR_STOP on
\if :{?executer}
\else
  \set executer 0
\endif
\if :{?confirmer}
\else
  \set confirmer 0
\endif

BEGIN;

SELECT (:'executer' = '1') AS executer, (:'confirmer' = '702') AS confirme \gset

DO $garde$
BEGIN
  IF md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), ''))
       IS DISTINCT FROM '9142534657ec77de64b6ab22e3b182b1'
     OR (SELECT count(*) FROM pg_trigger WHERE tgname = 'trg_badges_seance') <> 4
     OR to_regclass('internal.seances_registre') IS NULL THEN
    RAISE EXCEPTION 'RATTRAPAGE_702: la migration 20270177 n''est pas appliquée telle quelle : rien n''est fait';
  END IF;
  IF obj_description('internal.seances_registre'::regclass, 'pg_class') LIKE '%Rattrapage #702 fait%' THEN
    RAISE EXCEPTION 'RATTRAPAGE_702: le rattrapage a déjà été fait : rien n''est fait';
  END IF;
  IF current_user <> 'postgres' AND NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) THEN
    RAISE EXCEPTION 'RATTRAPAGE_702: à jouer sous postgres (rôle courant : %)', current_user;
  END IF;
END $garde$;

\if :executer
  \if :confirme
  \else
    DO $$ BEGIN RAISE EXCEPTION 'RATTRAPAGE_702: exécution demandée sans -v confirmer=702 : rien n''est fait'; END $$;
  \endif
\endif

-- Une seule définition de l'historique, lue par la simulation et par
-- l'exécution (pas de table temporaire : interdite en lecture seule).
-- lignes : une ligne par ligne source (athlète, famille, clé, date, source) ;
-- clé vide = hors règle.
\set lignes 'SELECT s.member_id AS athlete_id, c.famille, c.cle, s.submitted_at AS t, ''wod_scores'' AS source FROM public.wod_scores s LEFT JOIN LATERAL internal.cle_seance_whiteboard(s.member_id, s.wod_id) c ON true WHERE s.member_id IS NOT NULL UNION ALL SELECT w.member_id, c.famille, c.cle, w.completed_at, ''wod_completions'' FROM public.wod_completions w LEFT JOIN LATERAL internal.cle_seance_whiteboard(w.member_id, w.wod_id) c ON true UNION ALL SELECT g.user_id, ''genere'', CASE WHEN EXISTS (SELECT 1 FROM public.generated_wods gw WHERE gw.id = g.wod_id AND gw.user_id = g.user_id) THEN g.wod_id END, g.completed_at, ''generated_wod_scores'' FROM public.generated_wod_scores g WHERE g.completed_at IS NOT NULL UNION ALL SELECT m.user_id, CASE m.source_type WHEN ''whiteboard'' THEN c.famille WHEN ''generated'' THEN ''genere'' ELSE ''muscu'' END, CASE m.source_type WHEN ''whiteboard'' THEN c.cle WHEN ''generated'' THEN (SELECT gw.id FROM public.generated_wods gw WHERE gw.id = m.source_id AND gw.user_id = m.user_id) ELSE m.id END, coalesce(m.first_validated_at, m.validated_at), ''strength_sessions'' FROM public.strength_sessions m LEFT JOIN LATERAL internal.cle_seance_whiteboard(m.user_id, m.source_id) c ON m.source_type = ''whiteboard'' WHERE coalesce(m.first_validated_at, m.validated_at) IS NOT NULL'
-- historique : une ligne par séance versable, datée de sa plus ancienne ligne.
\set historique 'SELECT l.athlete_id, l.famille, l.cle, min(l.t) AS comptee_le FROM (' :lignes ') l WHERE l.cle IS NOT NULL AND l.t IS NOT NULL AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = l.athlete_id) GROUP BY 1, 2, 3'

\echo '== Lignes sources non versées (agrégé) =='
WITH l AS (:lignes)
SELECT source,
       count(*) FILTER (WHERE cle IS NULL) AS hors_regle,
       count(*) FILTER (WHERE cle IS NOT NULL AND t IS NULL) AS sans_date,
       count(*) FILTER (WHERE cle IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = l.athlete_id)) AS sans_profil,
       count(*) AS lignes
  FROM l GROUP BY 1 ORDER BY 1;

\echo '== Lignes genere écartées : WOD généré d''un autre athlète ou absent (agrégé) =='
SELECT 'generated_wod_scores' AS source,
       count(*) FILTER (WHERE gw.id IS NOT NULL) AS wod_genere_d_un_autre,
       count(*) FILTER (WHERE gw.id IS NULL) AS wod_genere_absent
  FROM public.generated_wod_scores g LEFT JOIN public.generated_wods gw ON gw.id = g.wod_id
 WHERE g.completed_at IS NOT NULL AND gw.user_id IS DISTINCT FROM g.user_id
UNION ALL
SELECT 'strength_sessions',
       count(*) FILTER (WHERE gw.id IS NOT NULL),
       count(*) FILTER (WHERE gw.id IS NULL)
  FROM public.strength_sessions m LEFT JOIN public.generated_wods gw ON gw.id = m.source_id
 WHERE m.source_type = 'generated' AND coalesce(m.first_validated_at, m.validated_at) IS NOT NULL
   AND gw.user_id IS DISTINCT FROM m.user_id;

\echo '== Séances à verser au registre, par famille (agrégé) =='
WITH h AS (:historique)
SELECT h.famille,
       count(*) FILTER (WHERE r.cle IS NULL) AS nouvelles,
       count(*) FILTER (WHERE r.cle IS NOT NULL AND h.comptee_le < r.comptee_le) AS avancees,
       count(*) FILTER (WHERE r.cle IS NOT NULL AND h.comptee_le >= r.comptee_le) AS inchangees
  FROM h LEFT JOIN internal.seances_registre r
         ON r.athlete_id = h.athlete_id AND r.famille = h.famille AND r.cle = h.cle
 GROUP BY 1 ORDER BY 1;
WITH h AS (:historique)
SELECT count(*) AS a_verser FROM h
 WHERE NOT EXISTS (SELECT 1 FROM internal.seances_registre r
                    WHERE r.athlete_id = h.athlete_id AND r.famille = h.famille AND r.cle = h.cle
                      AND r.comptee_le <= h.comptee_le) \gset attendu_

-- Badges qui manqueraient une fois l'historique versé : séries par
-- internal.serie_max sur la fusion registre + historique (plus ancienne date).
\set candidats 'WITH h AS (' :historique '), fusion AS (SELECT coalesce(r.athlete_id, h.athlete_id) AS a, least(r.comptee_le, h.comptee_le) AS d FROM internal.seances_registre r FULL JOIN h ON h.athlete_id = r.athlete_id AND h.famille = r.famille AND h.cle = r.cle), serie AS (SELECT p.id AS a, internal.serie_max(internal.seuil_semaine_active(p.id), coalesce((SELECT array_agg(f.d) FROM fusion f WHERE f.a = p.id), ''{}'')) AS n FROM public.profiles p), merites AS (SELECT s.a, k.cle FROM serie s CROSS JOIN (VALUES (''streak_1w'', 1), (''streak_3w'', 3), (''streak_8w'', 8), (''streak_16w'', 16), (''streak_26w'', 26)) AS k(cle, n) WHERE s.n >= k.n UNION ALL SELECT p.id, ''first_score'' FROM public.profiles p WHERE public.badge_condition_met(p.id, ''first_score'')) SELECT m.a AS athlete_id, m.cle AS badge_key FROM merites m WHERE NOT EXISTS (SELECT 1 FROM public.athlete_badges b WHERE b.athlete_id = m.a AND b.badge_key = m.cle)'

\echo '== Badges à poser, par clé (agrégé) =='
WITH r AS (:candidats)
SELECT k.cle AS badge_key,
       (SELECT count(*) FROM r WHERE r.badge_key = k.cle) AS a_poser,
       (SELECT count(*) FROM public.athlete_badges b WHERE b.badge_key = k.cle) AS deja_poses
  FROM unnest(ARRAY['first_score', 'streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w']) AS k(cle);
WITH r AS (:candidats)
SELECT count(DISTINCT athlete_id) AS athletes_concernes, count(*) AS total_a_poser FROM r \gset attendu_
SELECT :attendu_a_verser AS seances_a_verser, :attendu_athletes_concernes AS athletes_concernes, :attendu_total_a_poser AS badges_a_poser;

\if :executer
  -- 1. Versement de l'historique.
  WITH h AS (:historique), verse AS (
    INSERT INTO internal.seances_registre AS r (athlete_id, famille, cle, comptee_le)
    SELECT athlete_id, famille, cle, comptee_le FROM h
    ON CONFLICT (athlete_id, famille, cle) DO UPDATE SET comptee_le = least(r.comptee_le, EXCLUDED.comptee_le)
      WHERE EXCLUDED.comptee_le < r.comptee_le
    RETURNING 1)
  SELECT count(*) AS verses FROM verse \gset
  -- 2. Badges, par la vraie condition.
  WITH poses AS (
    INSERT INTO public.athlete_badges (athlete_id, badge_key)
    SELECT p.id, k.cle
      FROM public.profiles p
     CROSS JOIN unnest(ARRAY['first_score', 'streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w']) AS k(cle)
     WHERE NOT EXISTS (SELECT 1 FROM public.athlete_badges b WHERE b.athlete_id = p.id AND b.badge_key = k.cle)
       AND public.badge_condition_met(p.id, k.cle)
    ON CONFLICT (athlete_id, badge_key) DO NOTHING
    RETURNING 1)
  SELECT count(*) AS poses FROM poses \gset
  SELECT (:verses = :attendu_a_verser AND :poses = :attendu_total_a_poser) AS compte_ok \gset
  \if :compte_ok
    COMMENT ON TABLE internal.seances_registre IS
      'Séances comptées pour les badges de régularité (#702) : une ligne par séance, datée par la base à sa première écriture (comptee_le). Écrit par trg_badges_seance et, une seule fois, par le rattrapage. Fermé aux clients. Rattrapage #702 fait.';
    \echo 'RATTRAPAGE_702 : séances versées :' :verses ', badges posés :' :poses
    COMMIT;
  \else
    -- ON_ERROR_STOP : psql s'arrête, la transaction est annulée.
    DO $$ BEGIN RAISE EXCEPTION 'RATTRAPAGE_702: nombres versés ou posés différents de la simulation : tout est annulé'; END $$;
  \endif
\else
  \echo '== Simulation : transaction annulée, rien n''est écrit =='
  ROLLBACK;
\endif
