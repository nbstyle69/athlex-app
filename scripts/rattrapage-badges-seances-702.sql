-- ═════════════════════════════════════════════════════════════════════════════
-- Rattrapage des badges de séance déjà mérités (#702), APRÈS la migration
-- 20270177000000_badges_seances_serveur.sql.
--
-- Les déclencheurs de 20270177 n'attribuent qu'à la prochaine séance de chaque
-- athlète. Ce script pose, pour chaque profil, les badges first_score et
-- streak_* dont la condition (public.badge_condition_met, celle de la
-- migration) est remplie et qui ne sont pas encore posés. Il ne retire rien.
--
-- Deux modes, en UNE transaction, sous postgres :
--
--   1. Simulation (par défaut) : rien n'est écrit, la transaction est annulée.
--      Se joue en lecture seule :
--        PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 \
--          -c "SET default_transaction_read_only = on" -f scripts/rattrapage-badges-seances-702.sql
--      (psql exécute -c puis -f dans la même session.)
--
--   2. Exécution, sur feu vert écrit de Nab seulement :
--        PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 \
--          -v executer=1 -v confirmer=702 -f scripts/rattrapage-badges-seances-702.sql
--
-- Sortie : comptages agrégés par clé de badge, jamais d'athlète.
-- (psql 10 ou plus : \if, \gset.)
-- Gardes : badge_condition_met dans sa définition de 20270177 (md5), les quatre
-- déclencheurs présents, rôle postgres ; en exécution, confirmer=702, et le
-- nombre de lignes insérées doit égaler le nombre simulé dans la même
-- transaction (sinon tout est annulé).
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
     OR (SELECT count(*) FROM pg_trigger WHERE tgname = 'trg_badges_seance') <> 4 THEN
    RAISE EXCEPTION 'RATTRAPAGE_702: la migration 20270177 n''est pas appliquée telle quelle : rien n''est fait';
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

-- Ce qui manque : condition remplie, badge absent. Une seule définition, lue
-- par la simulation et par l'exécution (pas de table temporaire : interdite en
-- lecture seule).
\set candidats 'SELECT p.id AS athlete_id, k.cle AS badge_key FROM public.profiles p CROSS JOIN unnest(ARRAY[''first_score'', ''streak_1w'', ''streak_3w'', ''streak_8w'', ''streak_16w'', ''streak_26w'']) AS k(cle) WHERE NOT EXISTS (SELECT 1 FROM public.athlete_badges b WHERE b.athlete_id = p.id AND b.badge_key = k.cle) AND public.badge_condition_met(p.id, k.cle)'

\echo '== Badges à poser, par clé (agrégé) =='
WITH r AS (:candidats)
SELECT k.cle AS badge_key,
       (SELECT count(*) FROM r WHERE r.badge_key = k.cle) AS a_poser,
       (SELECT count(*) FROM public.athlete_badges b WHERE b.badge_key = k.cle) AS deja_poses
  FROM unnest(ARRAY['first_score', 'streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w']) AS k(cle);
WITH r AS (:candidats)
SELECT count(DISTINCT athlete_id) AS athletes_concernes, count(*) AS total_a_poser FROM r \gset attendu_
SELECT :attendu_athletes_concernes AS athletes_concernes, :attendu_total_a_poser AS total_a_poser;

\if :executer
  WITH r AS (:candidats), poses AS (
    INSERT INTO public.athlete_badges (athlete_id, badge_key)
    SELECT athlete_id, badge_key FROM r
    ON CONFLICT (athlete_id, badge_key) DO NOTHING
    RETURNING 1)
  SELECT count(*) AS poses FROM poses \gset
  SELECT (:poses = :attendu_total_a_poser) AS compte_ok \gset
  \if :compte_ok
    \echo 'RATTRAPAGE_702 : badges posés :' :poses
  \else
    -- ON_ERROR_STOP : psql s'arrête, la transaction est annulée.
    DO $$ BEGIN RAISE EXCEPTION 'RATTRAPAGE_702: nombre de badges posés différent de la simulation : tout est annulé'; END $$;
  \endif
  COMMIT;
\else
  \echo '== Simulation : transaction annulée, rien n''est écrit =='
  ROLLBACK;
\endif
