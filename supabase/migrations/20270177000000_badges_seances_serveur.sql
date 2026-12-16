-- ═════════════════════════════════════════════════════════════════════════════
-- Badges de régularité et premier score attribués par le serveur à chaque
-- séance validée (athlex-app #702, PR 1 : migration)
--
-- Appliquée en prod : NON (en attente du feu vert de Nab).
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Constat (prod, 16/12/2026) : badge_condition_met ne traitait aucune clé
-- streak_* (ELSE false : claim_badge répondait toujours
-- « condition_non_remplie »), et aucun déclencheur n'écrivait dans
-- athlete_badges : seul claim_badge, appelé par l'app, posait un badge.
--
-- Règle produit (Nab, 16/12/2026) :
--   * Séance = un WOD fait, identifié par sa famille et son id, quelle que soit
--     la table qui l'enregistre :
--       famille box     : wod_scores.wod_id (y compris score_type 'done'),
--                         wod_completions.wod_id (« réalisé » du Whiteboard),
--                         strength_sessions.source_id (source 'whiteboard') ;
--       famille généré  : generated_wod_scores.wod_id (completed_at non nul),
--                         strength_sessions.source_id (source 'generated') ;
--       séance de musculation sans WOD lié (source 'program') : l'id de
--       strength_sessions ; score de box sans WOD : l'id de wod_scores.
--     Une séance de musculation compte si elle est validée (first_validated_at
--     ou validated_at). Rien d'autre ne compte (messages, amitiés, minuteur,
--     tournois, tournoi quotidien).
--   * Date d'une séance : la plus ancienne de ses lignes, lue à l'heure de
--     Paris, rangée en semaine ISO (lundi). Deux séances distinctes le même
--     jour comptent pour deux.
--   * Semaine active : au moins « seuil » séances, lu au moment du calcul et
--     appliqué à toutes les semaines de l'athlète. Chaque adhésion active vaut
--     le max_sessions_per_week de sa formule, ou 3 si elle n'a pas de formule
--     ou une limite nulle ou à 0 (illimitée) ; le seuil est la PLUS GRANDE de
--     ces valeurs (en cas de doute, on crédite le moins). Sans adhésion
--     active : 3.
--     Aucun historique fiable des formules par période n'existe (voir le
--     rapport de la PR) : il n'est pas utilisé.
--   * streak_Nw : au moins une série historique de N semaines actives
--     consécutives. Un badge posé n'est jamais retiré (formule qui baisse,
--     « réalisé » décoché, score supprimé).
--
-- Ce que la migration change, et rien d'autre :
--   1. internal.seuil_semaine_active(uuid), internal.seances_athlete(uuid),
--      internal.plus_longue_serie_semaines(uuid) : le calcul, sans garde
--      d'appelant, fermé aux clients (schema_internal_ferme.sql) ;
--   2. public.badge_condition_met redéfinie EN PARTANT DE SA DÉFINITION EN
--      PROD (md5 3f1be61b…, lue le 16/12/2026, identique à 20270162) : une
--      seule branche ajoutée (streak_*), le reste inchangé à l'octet près.
--      Propriétaire et droits conservés par CREATE OR REPLACE ;
--   3. internal.award_session_badges(uuid) : pose first_score et streak_* dont
--      la condition (badge_condition_met) est remplie, ON CONFLICT DO NOTHING,
--      et rend les clés posées ;
--   4. internal.attribuer_badges_seance() et quatre déclencheurs
--      trg_badges_seance, AFTER, ajoutés à côté des existants :
--        wod_scores            INSERT, UPDATE OF member_id, wod_id, submitted_at, score_type
--        generated_wod_scores  INSERT, UPDATE OF user_id, wod_id, completed_at (si completed_at non nul)
--        strength_sessions     INSERT, UPDATE OF validated_at, first_validated_at
--                              (seulement quand la séance devient validée)
--        wod_completions       INSERT
--      Une erreur d'attribution ne fait jamais échouer l'écriture de la
--      séance : elle est rattrapée et journalisée (WARNING
--      BADGES_SEANCE_ECHEC, avec la table et le SQLSTATE seulement, aucune
--      donnée personnelle).
--
-- claim_badge est inchangé : il répond awarded = false pour un badge que le
-- déclencheur a déjà posé. Aucun droit client ne change.
-- Hors de ce lot (PR app séparées) : athlete_streaks, l'encart « Semaine N »,
-- isBadgeUnobtainable, l'alerte « badge obtenu » (awarded = true), le texte des
-- badges (« 3+ sessions »). first_step, timer_50, wod_gen_100 : sans source
-- serveur, non touchés. Rattrapage des badges déjà mérités : hors migration,
-- scripts/rattrapage-badges-seances-702.sql.
--
-- Retour arrière : supabase/retours/20270177000000_badges_seances_serveur.sql
-- (les badges déjà posés restent).
-- Contrôlée par supabase/tests/badges_seances.sql.
-- ═════════════════════════════════════════════════════════════════════════════

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
BEGIN
  IF md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), ''))
       IS DISTINCT FROM '3f1be61bc58cf5a0e831ed7cc3812d23' THEN
    RAISE EXCEPTION 'BADGES_SEANCES_PRECONTROLE: badge_condition_met n''est pas celle de 20270162 (lue en prod le 16/12/2026) : rien n''est écrit';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_badges_seance')
     OR to_regprocedure('internal.award_session_badges(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'BADGES_SEANCES_PRECONTROLE: le lot est déjà (en partie) présent';
  END IF;
END $avant$;

-- ── 1. Le calcul ─────────────────────────────────────────────────────────────
-- Seuil de semaine active de l'athlète (voir la règle en tête).
CREATE FUNCTION internal.seuil_semaine_active(p_athlete uuid)
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT coalesce(max(CASE WHEN mp.max_sessions_per_week > 0 THEN mp.max_sessions_per_week ELSE 3 END), 3)
    FROM public.box_members bm
    LEFT JOIN public.membership_plans mp ON mp.id = bm.plan_id
   WHERE bm.member_id = p_athlete
     AND bm.status = 'active'
$$;

-- Séances de l'athlète, dédoublonnées : une ligne par (famille, clé), datée de
-- sa plus ancienne ligne.
CREATE FUNCTION internal.seances_athlete(p_athlete uuid)
RETURNS TABLE (famille text, cle uuid, faite_le timestamptz)
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT l.famille, l.cle, min(l.t)
    FROM (
      SELECT CASE WHEN s.wod_id IS NULL THEN 'score' ELSE 'box' END, coalesce(s.wod_id, s.id), s.submitted_at
        FROM public.wod_scores s
       WHERE s.member_id = p_athlete
      UNION ALL
      SELECT 'box', c.wod_id, c.completed_at
        FROM public.wod_completions c
       WHERE c.member_id = p_athlete
      UNION ALL
      SELECT 'genere', g.wod_id, g.completed_at
        FROM public.generated_wod_scores g
       WHERE g.user_id = p_athlete AND g.completed_at IS NOT NULL
      UNION ALL
      SELECT CASE m.source_type WHEN 'whiteboard' THEN 'box' WHEN 'generated' THEN 'genere' ELSE 'muscu' END,
             CASE WHEN m.source_type IN ('whiteboard', 'generated') THEN m.source_id ELSE m.id END,
             coalesce(m.first_validated_at, m.validated_at)
        FROM public.strength_sessions m
       WHERE m.user_id = p_athlete
         AND coalesce(m.first_validated_at, m.validated_at) IS NOT NULL
    ) AS l(famille, cle, t)
   WHERE l.t IS NOT NULL
   GROUP BY l.famille, l.cle
$$;

-- Plus longue série de semaines ISO actives consécutives (heure de Paris).
CREATE FUNCTION internal.plus_longue_serie_semaines(p_athlete uuid)
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  WITH seuil AS (
    SELECT internal.seuil_semaine_active(p_athlete) AS n
  ), semaines AS (
    SELECT date_trunc('week', s.faite_le AT TIME ZONE 'Europe/Paris')::date AS lundi
      FROM internal.seances_athlete(p_athlete) s
     GROUP BY 1
    HAVING count(*) >= (SELECT n FROM seuil)
  ), ilots AS (
    -- Semaines consécutives : lundi − 7 × rang est constant sur un îlot.
    SELECT lundi - 7 * (row_number() OVER (ORDER BY lundi))::integer AS ilot
      FROM semaines
  )
  SELECT coalesce(max(n), 0)::integer
    FROM (SELECT count(*) AS n FROM ilots GROUP BY ilot) x
$$;

-- ── 2. badge_condition_met : définition prod + branche streak_* ──────────────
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

    -- Régularité (#702) : au moins une série historique de N semaines actives
    -- consécutives, calculée sur les séances enregistrées en base
    -- (internal.plus_longue_serie_semaines).
    WHEN 'streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w' THEN
      RETURN internal.plus_longue_serie_semaines(p_athlete_id) >= CASE p_badge_key
        WHEN 'streak_1w'  THEN 1
        WHEN 'streak_3w'  THEN 3
        WHEN 'streak_8w'  THEN 8
        WHEN 'streak_16w' THEN 16
        WHEN 'streak_26w' THEN 26
      END;

    ELSE
      -- Badge sans source serveur fiable : jamais réclamable.
      RETURN false;
  END CASE;
END;
$function$;

-- ── 3. Attribution ───────────────────────────────────────────────────────────
CREATE FUNCTION internal.award_session_badges(p_athlete uuid)
RETURNS text[]
LANGUAGE plpgsql
VOLATILE
SET search_path = ''
AS $$
DECLARE
  v_poses text[];
BEGIN
  IF p_athlete IS NULL THEN
    RETURN '{}';
  END IF;
  WITH poses AS (
    INSERT INTO public.athlete_badges (athlete_id, badge_key)
    SELECT p_athlete, k.cle
      FROM unnest(ARRAY['first_score', 'streak_1w', 'streak_3w', 'streak_8w', 'streak_16w', 'streak_26w']) AS k(cle)
     WHERE NOT EXISTS (SELECT 1 FROM public.athlete_badges b
                        WHERE b.athlete_id = p_athlete AND b.badge_key = k.cle)
       AND public.badge_condition_met(p_athlete, k.cle)
    ON CONFLICT (athlete_id, badge_key) DO NOTHING
    RETURNING badge_key
  )
  SELECT coalesce(array_agg(badge_key ORDER BY badge_key), '{}') INTO v_poses FROM poses;
  RETURN v_poses;
END $$;

-- ── 4. Déclencheurs ──────────────────────────────────────────────────────────
-- TG_ARGV[0] : colonne de l'athlète. SECURITY DEFINER : l'athlète n'a pas le
-- droit d'écrire athlete_badges ; la fonction n'est appelable que par un
-- déclencheur (EXECUTE fermé).
CREATE FUNCTION internal.attribuer_badges_seance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  BEGIN
    IF TG_TABLE_NAME = 'strength_sessions' THEN
      -- Seulement quand la séance devient validée.
      IF coalesce(NEW.first_validated_at, NEW.validated_at) IS NULL
         OR (TG_OP = 'UPDATE' AND coalesce(OLD.first_validated_at, OLD.validated_at) IS NOT NULL) THEN
        RETURN NULL;
      END IF;
    ELSIF TG_TABLE_NAME = 'generated_wod_scores' THEN
      -- IF séparé : NEW.completed_at n'existe que sur cette table.
      IF NEW.completed_at IS NULL THEN
        RETURN NULL;
      END IF;
    END IF;
    PERFORM internal.award_session_badges((to_jsonb(NEW) ->> TG_ARGV[0])::uuid);
  EXCEPTION WHEN OTHERS THEN
    -- L'écriture de la séance passe toujours. Aucune donnée personnelle dans
    -- le journal : ni athlète, ni valeur, seulement la table et le code.
    RAISE WARNING 'BADGES_SEANCE_ECHEC: attribution abandonnée (table %, SQLSTATE %)', TG_TABLE_NAME, SQLSTATE;
  END;
  RETURN NULL;
END $$;

CREATE TRIGGER trg_badges_seance
  AFTER INSERT OR UPDATE OF member_id, wod_id, submitted_at, score_type ON public.wod_scores
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance('member_id');
CREATE TRIGGER trg_badges_seance
  AFTER INSERT OR UPDATE OF user_id, wod_id, completed_at ON public.generated_wod_scores
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance('user_id');
CREATE TRIGGER trg_badges_seance
  AFTER INSERT OR UPDATE OF validated_at, first_validated_at ON public.strength_sessions
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance('user_id');
CREATE TRIGGER trg_badges_seance
  AFTER INSERT ON public.wod_completions
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance('member_id');

-- ── 5. Droits : rien d'internal n'est exécutable par un client ───────────────
REVOKE ALL ON FUNCTION internal.seuil_semaine_active(uuid),
                       internal.seances_athlete(uuid),
                       internal.plus_longue_serie_semaines(uuid),
                       internal.award_session_badges(uuid),
                       internal.attribuer_badges_seance()
  FROM PUBLIC, anon, authenticated, service_role;

-- ── 6. Contrôle final ────────────────────────────────────────────────────────
DO $apres$
BEGIN
  IF md5(replace(pg_get_functiondef('public.badge_condition_met(uuid, text)'::regprocedure), chr(13), ''))
       IS DISTINCT FROM '9142534657ec77de64b6ab22e3b182b1' THEN
    RAISE EXCEPTION 'BADGES_SEANCES_CONTROLE: badge_condition_met n''a pas la définition attendue';
  END IF;
  IF (SELECT count(*) FROM pg_trigger WHERE tgname = 'trg_badges_seance') <> 4 THEN
    RAISE EXCEPTION 'BADGES_SEANCES_CONTROLE: quatre déclencheurs trg_badges_seance attendus';
  END IF;
END $apres$;

