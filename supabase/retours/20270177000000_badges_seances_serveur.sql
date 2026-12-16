-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270177000000_badges_seances_serveur.sql (#702)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : les tests le rejouent dans leur propre
-- transaction annulée).
--
-- Retire les quatre déclencheurs trg_badges_seance, les fonctions internal du
-- lot et le registre internal.seances_registre (son contenu est perdu : il
-- se reconstruit par le rattrapage si la migration est rejouée), et remet
-- badge_condition_met dans sa définition d'avant (md5 3f1be61b…, relevée en
-- prod le 16/12/2026, octet pour octet).
-- Les badges déjà posés par le serveur RESTENT dans athlete_badges : un badge
-- obtenu n'est jamais retiré. Après ce retour, claim_badge refuse de nouveau
-- les streak_* (ELSE false).
-- ═════════════════════════════════════════════════════════════════════════════

DO $garde$
BEGIN
  IF md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), ''))
       IS DISTINCT FROM '9142534657ec77de64b6ab22e3b182b1' THEN
    RAISE EXCEPTION 'BADGES_SEANCES_RETOUR_DERIVE: badge_condition_met n''est pas celle de 20270177 : rien n''est écrit';
  END IF;
END $garde$;

DROP TRIGGER trg_badges_seance ON public.wod_scores;
DROP TRIGGER trg_badges_seance ON public.generated_wod_scores;
DROP TRIGGER trg_badges_seance ON public.strength_sessions;
DROP TRIGGER trg_badges_seance ON public.wod_completions;
DROP FUNCTION internal.attribuer_badges_seance();
DROP FUNCTION internal.award_session_badges(uuid);

-- Définition d'avant (prod, 16/12/2026), octet pour octet.
CREATE OR REPLACE FUNCTION public.badge_condition_met(p_athlete_id uuid, p_badge_key text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_elo   integer;
  v_count integer;
  v_rule  public.badge_rules%ROWTYPE;
  v_total bigint;
BEGIN
  IF p_athlete_id IS NULL THEN
    RETURN false;
  END IF;

  -- ── Badges de mouvement : la règle est en base, le cumul aussi ────────────
  IF p_badge_key LIKE 'mv\_%' THEN
    SELECT * INTO v_rule FROM public.badge_rules WHERE badge_key = p_badge_key;
    IF NOT FOUND THEN
      -- Badge `mv_*` publié au catalogue sans règle : jamais réclamable, comme
      -- avant ce lot. Silencieux volontairement — `claim_badge` répond déjà
      -- « condition_non_remplie », et un badge sans règle est un oubli de
      -- migration, pas une tentative de l'athlète.
      RETURN false;
    END IF;

    IF v_rule.rule_kind = 'polyvalent' THEN
      -- Nombre de mouvements dépassant le seuil par mouvement. La clé primaire
      -- de `user_movement_stats` est (user, movement, unit) : une ligne par
      -- mouvement, donc compter les lignes revient à compter les mouvements.
      SELECT count(*) INTO v_count
        FROM public.user_movement_stats
       WHERE user_id = p_athlete_id
         AND unit = v_rule.unit
         AND movement = ANY (v_rule.movement_keys)
         AND total_reps >= v_rule.per_movement_threshold;
      RETURN v_count >= v_rule.threshold;
    END IF;

    -- `movement` et `total` se calculent pareil : une somme sur les mouvements
    -- comptés, dans l'unité de la règle. Seule l'étendue de `movement_keys`
    -- les distingue — une famille d'un côté, l'espace de clés entier de l'autre.
    SELECT COALESCE(sum(total_reps), 0) INTO v_total
      FROM public.user_movement_stats
     WHERE user_id = p_athlete_id
       AND unit = v_rule.unit
       AND movement = ANY (v_rule.movement_keys);
    RETURN v_total >= v_rule.threshold;
  END IF;

  CASE p_badge_key

    -- Bienvenue : porté par tout profil existant.
    WHEN 'level_scaled' THEN
      RETURN EXISTS (SELECT 1 FROM public.profiles WHERE id = p_athlete_id);

    -- Paliers de classement : ELO réel du profil.
    WHEN 'level_inter', 'level_rx', 'level_rx_plus', 'level_elite', 'level_pro' THEN
      SELECT elo INTO v_elo FROM public.profiles WHERE id = p_athlete_id;
      IF v_elo IS NULL THEN RETURN false; END IF;
      RETURN v_elo >= CASE p_badge_key
        WHEN 'level_inter'    THEN 1001
        WHEN 'level_rx'       THEN 1200
        WHEN 'level_rx_plus'  THEN 1400
        WHEN 'level_elite'    THEN 1600
        WHEN 'level_pro'      THEN 1800
      END;

    -- Premier score : une ligne de score existe réellement. Une séance
    -- seulement marquée faite (score_type 'done', #453) n'est pas un score.
    WHEN 'first_score' THEN
      RETURN EXISTS (SELECT 1 FROM public.tournament_scores      WHERE athlete_id = p_athlete_id)
          OR EXISTS (SELECT 1 FROM public.daily_tournament_scores WHERE user_id    = p_athlete_id)
          OR EXISTS (SELECT 1 FROM public.wod_scores              WHERE member_id  = p_athlete_id
                                                                     AND score_type IS DISTINCT FROM 'done')
          OR EXISTS (SELECT 1 FROM public.generated_wod_scores    WHERE user_id    = p_athlete_id)
          OR EXISTS (SELECT 1 FROM public.inter_scores            WHERE athlete_id = p_athlete_id)
          OR EXISTS (SELECT 1 FROM public.scores                  WHERE athlete_id = p_athlete_id);

    -- Palmarès : rang final distribué par l'organisateur à la clôture.
    WHEN 'first_win' THEN
      RETURN EXISTS (
        SELECT 1 FROM public.tournament_elo_history
         WHERE athlete_id = p_athlete_id AND final_rank = 1
      );

    WHEN 'champion_5' THEN
      SELECT count(*) INTO v_count
        FROM public.tournament_elo_history
       WHERE athlete_id = p_athlete_id AND final_rank = 1;
      RETURN v_count >= 5;

    WHEN 'podium' THEN
      RETURN EXISTS (
        SELECT 1 FROM public.tournament_elo_history
         WHERE athlete_id = p_athlete_id AND final_rank BETWEEN 1 AND 3
      );

    WHEN 'veteran_10' THEN
      SELECT count(DISTINCT tournament_id) INTO v_count
        FROM public.tournament_participants
       WHERE athlete_id = p_athlete_id;
      RETURN v_count >= 10;

    -- Social : amitiés réellement acceptées, dans les deux sens.
    WHEN 'social_5' THEN
      SELECT count(*) INTO v_count
        FROM public.friendships
       WHERE status = 'accepted'
         AND (requester_id = p_athlete_id OR addressee_id = p_athlete_id);
      RETURN v_count >= 5;

    -- Messages réellement envoyés (chat de groupe + messagerie directe).
    WHEN 'chatty_50' THEN
      SELECT (SELECT count(*) FROM public.group_messages WHERE sender_id = p_athlete_id)
           + (SELECT count(*) FROM public.messages       WHERE sender_id = p_athlete_id)
        INTO v_count;
      RETURN v_count >= 50;

    ELSE
      -- Badge sans source serveur fiable : jamais réclamable.
      RETURN false;
  END CASE;
END;
$function$;

DROP FUNCTION internal.plus_longue_serie_semaines(uuid);
DROP FUNCTION internal.seances_athlete(uuid);
DROP FUNCTION internal.serie_max(integer, timestamptz[]);
DROP FUNCTION internal.seuil_semaine_active(uuid);
DROP FUNCTION internal.cle_seance_whiteboard(uuid, uuid);
DROP TABLE internal.seances_registre;

DO $apres$
BEGIN
  IF md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), ''))
       IS DISTINCT FROM '3f1be61bc58cf5a0e831ed7cc3812d23' THEN
    RAISE EXCEPTION 'BADGES_SEANCES_RETOUR: badge_condition_met n''a pas retrouvé sa définition d''avant';
  END IF;
END $apres$;
