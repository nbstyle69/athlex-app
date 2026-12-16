-- ═════════════════════════════════════════════════════════════════════════════
-- Badges de régularité et premier score attribués par le serveur à chaque
-- séance validée (athlex-app #702, PR 1 : migration)
--
-- Appliquée en prod : OUI, le 16/12/2026 à 20:27:28 heure de Paris (19:27:28 UTC),
-- sur feu vert de Nab, en une transaction (psql -X -1). Dump d'avant :
-- db-dumps/2026-12-16/athlex-prod-public-internal-20261216T161134Z.dump.
-- Rattrapage (scripts/rattrapage-badges-seances-702.sql) exécuté : OUI, le
-- 16/12/2026 à 20:29:46 heure de Paris : 203 séances versées, 9 badges posés.
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Constat (prod, 16/12/2026) : badge_condition_met ne traitait aucune clé
-- streak_* (ELSE false : claim_badge répondait toujours
-- « condition_non_remplie »), et aucun déclencheur n'écrivait dans
-- athlete_badges : seul claim_badge, appelé par l'app, posait un badge.
-- Les dates des tables de séances (wod_scores.submitted_at,
-- wod_completions.completed_at, generated_wod_scores.completed_at) sont
-- écrites par le client (now() par défaut seulement) : elles ne peuvent pas
-- servir à ranger les séances sans permettre de les antidater.
--
-- Règle produit (Nab, 16/12/2026) :
--   * Séance = un WOD fait, identifié par une clé (famille, id), quelle que
--     soit la table qui l'enregistre :
--       famille box    : WOD du Whiteboard (wod_scores avec wod_id, y compris
--                        score_type 'done' ; wod_completions ; strength_sessions
--                        de source 'whiteboard'). WOD d'une box : compté si
--                        l'athlète en est membre (box_members, tout statut) ou
--                        gérant (boxes.owner_id). WOD sans box (WOD perso,
--                        box_id NULL) : compté seulement si l'athlète l'a créé
--                        (box_wods.created_by, imposé par les règles RLS
--                        user_create_personal_wods / user_update_own_personal_wods).
--                        Tout autre cas : rien.
--       famille genere : generated_wod_scores (completed_at non nul),
--                        strength_sessions de source 'generated' (dans les
--                        deux cas, seulement si le WOD généré appartient à
--                        l'athlète, generated_wods.user_id ; sinon rien), et le WOD
--                        perso qui est la copie d'un WOD généré du même athlète
--                        (lien lu par la base dans generated_wods.wod_json,
--                        box_wod_id ou box_wod_ids) : la copie et l'original
--                        font une seule séance. Lien absent ou illisible :
--                        WOD perso, sous sa propre clé.
--       famille muscu  : strength_sessions de source 'program' (sans WOD
--                        lié), par l'id de la séance.
--     Un wod_scores sans wod_id ne compte pas. Une séance de musculation
--     compte quand elle devient validée. Rien d'autre ne compte (messages,
--     amitiés, minuteur, tournois, tournoi quotidien).
--   * Date d'une séance : l'instant où la base l'a vue pour la première fois
--     (registre internal.seances_registre, comptee_le = now()), jamais une
--     colonne écrite par le client. Un UPDATE de date ne déplace rien ; un
--     changement de WOD crée au plus une nouvelle clé, datée de now(). Seul
--     le rattrapage (scripts/rattrapage-badges-seances-702.sql) reprend, une
--     fois, les dates historiques.
--   * Semaine : semaine ISO à l'heure de Paris. Semaine active : au moins
--     « seuil » séances. Chaque adhésion active vaut le max_sessions_per_week
--     de sa formule (formule désactivée comprise, tout rôle), ou 3 sans
--     formule ou avec une limite nulle ou à 0 (illimitée) ; le seuil est la
--     PLUS GRANDE de ces valeurs (en cas de doute, on crédite le moins) ; 3
--     sans adhésion active. Lu au moment du calcul, appliqué à toutes les
--     semaines.
--   * streak_Nw : au moins une série historique de N semaines actives
--     consécutives. Un badge posé n'est jamais retiré.
--
-- Ce que la migration change, et rien d'autre :
--   1. internal.seances_registre : registre des séances, fermé (aucun droit
--      client ni service_role, RLS sans règle) ;
--   2. internal.cle_seance_whiteboard(uuid, uuid), internal.seuil_semaine_active(uuid),
--      internal.serie_max(integer, timestamptz[]), internal.seances_athlete(uuid),
--      internal.plus_longue_serie_semaines(uuid) : la règle, sans garde
--      d'appelant, fermée aux clients (schema_internal_ferme.sql) ;
--   3. public.badge_condition_met redéfinie EN PARTANT DE SA DÉFINITION EN
--      PROD (md5 3f1be61b…, lue le 16/12/2026, identique à 20270162) : une
--      seule branche ajoutée (streak_*), le reste inchangé à l'octet près ;
--   4. internal.award_session_badges(uuid) : pose first_score et streak_* dont
--      la condition est remplie, ON CONFLICT DO NOTHING ;
--   5. internal.attribuer_badges_seance() et quatre déclencheurs
--      trg_badges_seance, AFTER, ajoutés à côté des existants : écrit la
--      séance au registre puis attribue. Deux blocs protégés : un échec du
--      registre ou de l'attribution ne fait jamais échouer l'écriture de la
--      séance (WARNING avec la table et le SQLSTATE seulement). Un oubli vaut
--      mieux qu'un faux crédit.
--
-- claim_badge est inchangé. Aucun droit client ne change.
-- Hors de ce lot (PR app séparées) : athlete_streaks, l'encart « Semaine N »,
-- isBadgeUnobtainable, l'alerte « badge obtenu » (awarded = true), le texte des
-- badges (« 3+ sessions »). first_step, timer_50, wod_gen_100 : sans source
-- serveur, non touchés.
--
-- Retour arrière : supabase/retours/20270177000000_badges_seances_serveur.sql
-- (supprime le registre ; les badges déjà posés restent).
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
     OR to_regclass('internal.seances_registre') IS NOT NULL
     OR to_regprocedure('internal.award_session_badges(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'BADGES_SEANCES_PRECONTROLE: le lot est déjà (en partie) présent';
  END IF;
END $avant$;

-- ── 1. Registre des séances ──────────────────────────────────────────────────
CREATE TABLE internal.seances_registre (
  athlete_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  famille    text NOT NULL CHECK (famille IN ('box', 'genere', 'muscu')),
  cle        uuid NOT NULL,
  comptee_le timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (athlete_id, famille, cle)
);
COMMENT ON TABLE internal.seances_registre IS
  'Séances comptées pour les badges de régularité (#702) : une ligne par séance, datée par la base à sa première écriture (comptee_le). Écrit par trg_badges_seance et, une seule fois, par le rattrapage. Fermé aux clients.';
ALTER TABLE internal.seances_registre ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE internal.seances_registre FROM PUBLIC, anon, authenticated, service_role;

-- ── 2. La règle ──────────────────────────────────────────────────────────────
-- Clé d'une séance faite sur un WOD du Whiteboard (voir la règle en tête).
-- Aucune ligne : le WOD ne compte pas pour cet athlète.
CREATE FUNCTION internal.cle_seance_whiteboard(p_athlete uuid, p_wod uuid)
RETURNS TABLE (famille text, cle uuid)
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  -- WOD d'une box dont l'athlète est membre (tout statut) ou gérant.
  SELECT 'box'::text, w.id
    FROM public.box_wods w
   WHERE w.id = p_wod
     AND w.box_id IS NOT NULL
     AND (EXISTS (SELECT 1 FROM public.box_members bm WHERE bm.box_id = w.box_id AND bm.member_id = p_athlete)
          OR EXISTS (SELECT 1 FROM public.boxes b WHERE b.id = w.box_id AND b.owner_id = p_athlete))
  UNION ALL
  -- WOD perso créé par l'athlète : sous la clé du WOD généré dont il est la
  -- copie (même athlète, lien lisible), sinon sous sa propre clé.
  SELECT coalesce(g.famille, 'box'), coalesce(g.cle, w.id)
    FROM public.box_wods w
    LEFT JOIN LATERAL (
      SELECT 'genere'::text AS famille, gw.id AS cle
        FROM public.generated_wods gw
       WHERE gw.user_id = p_athlete
         AND jsonb_typeof(gw.wod_json) = 'object'
         AND (gw.wod_json ->> 'box_wod_id' = w.id::text
              OR (jsonb_typeof(gw.wod_json -> 'box_wod_ids') = 'array'
                  AND gw.wod_json -> 'box_wod_ids' ? w.id::text))
       ORDER BY gw.id
       LIMIT 1
    ) g ON true
   WHERE w.id = p_wod
     AND w.box_id IS NULL
     AND w.created_by = p_athlete
$$;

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

-- Plus longue série de semaines ISO (heure de Paris) comptant au moins
-- p_seuil séances datées par p_dates. Fonction pure : le calcul et la
-- simulation du rattrapage passent par elle.
CREATE FUNCTION internal.serie_max(p_seuil integer, p_dates timestamptz[])
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  WITH semaines AS (
    SELECT date_trunc('week', d AT TIME ZONE 'Europe/Paris')::date AS lundi
      FROM unnest(p_dates) AS d
     WHERE d IS NOT NULL
     GROUP BY 1
    HAVING count(*) >= p_seuil
  ), ilots AS (
    -- Semaines consécutives : lundi − 7 × rang est constant sur un îlot.
    SELECT lundi - 7 * (row_number() OVER (ORDER BY lundi))::integer AS ilot
      FROM semaines
  )
  SELECT coalesce(max(n), 0)::integer
    FROM (SELECT count(*) AS n FROM ilots GROUP BY ilot) x
$$;

-- Séances de l'athlète, telles que le registre les a datées.
CREATE FUNCTION internal.seances_athlete(p_athlete uuid)
RETURNS TABLE (famille text, cle uuid, faite_le timestamptz)
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT r.famille, r.cle, r.comptee_le
    FROM internal.seances_registre r
   WHERE r.athlete_id = p_athlete
$$;

CREATE FUNCTION internal.plus_longue_serie_semaines(p_athlete uuid)
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT internal.serie_max(
    internal.seuil_semaine_active(p_athlete),
    ARRAY(SELECT s.faite_le FROM internal.seances_athlete(p_athlete) s))
$$;

-- ── 3. badge_condition_met : définition prod + branche streak_* ──────────────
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

-- ── 4. Attribution ───────────────────────────────────────────────────────────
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

-- ── 5. Déclencheurs ──────────────────────────────────────────────────────────
-- SECURITY DEFINER : l'athlète n'a aucun droit sur le registre ni sur
-- athlete_badges ; la fonction n'est appelable que par un déclencheur
-- (EXECUTE fermé). Chaque branche ne lit que les colonnes de sa table.
CREATE FUNCTION internal.attribuer_badges_seance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_athlete uuid;
  v_famille text;
  v_cle     uuid;
BEGIN
  -- 1. La séance au registre, datée par la base.
  BEGIN
    IF TG_TABLE_NAME = 'wod_scores' THEN
      v_athlete := NEW.member_id;
      IF NEW.wod_id IS NOT NULL THEN
        SELECT c.famille, c.cle INTO v_famille, v_cle FROM internal.cle_seance_whiteboard(NEW.member_id, NEW.wod_id) c;
      END IF;
    ELSIF TG_TABLE_NAME = 'wod_completions' THEN
      v_athlete := NEW.member_id;
      SELECT c.famille, c.cle INTO v_famille, v_cle FROM internal.cle_seance_whiteboard(NEW.member_id, NEW.wod_id) c;
    ELSIF TG_TABLE_NAME = 'generated_wod_scores' THEN
      v_athlete := NEW.user_id;
      -- Seulement le WOD généré de l'athlète lui-même.
      IF NEW.completed_at IS NOT NULL
         AND EXISTS (SELECT 1 FROM public.generated_wods gw WHERE gw.id = NEW.wod_id AND gw.user_id = NEW.user_id) THEN
        v_famille := 'genere';
        v_cle := NEW.wod_id;
      END IF;
    ELSIF TG_TABLE_NAME = 'strength_sessions' THEN
      -- Seulement quand la séance devient validée.
      IF coalesce(NEW.first_validated_at, NEW.validated_at) IS NULL
         OR (TG_OP = 'UPDATE' AND coalesce(OLD.first_validated_at, OLD.validated_at) IS NOT NULL) THEN
        RETURN NULL;
      END IF;
      v_athlete := NEW.user_id;
      IF NEW.source_type = 'whiteboard' THEN
        SELECT c.famille, c.cle INTO v_famille, v_cle FROM internal.cle_seance_whiteboard(NEW.user_id, NEW.source_id) c;
      ELSIF NEW.source_type = 'generated' THEN
        -- Seulement le WOD généré de l'athlète lui-même ; sinon rien.
        IF EXISTS (SELECT 1 FROM public.generated_wods gw WHERE gw.id = NEW.source_id AND gw.user_id = NEW.user_id) THEN
          v_famille := 'genere';
          v_cle := NEW.source_id;
        END IF;
      ELSE
        v_famille := 'muscu';
        v_cle := NEW.id;
      END IF;
    END IF;

    IF v_cle IS NOT NULL THEN
      INSERT INTO internal.seances_registre (athlete_id, famille, cle)
      VALUES (v_athlete, v_famille, v_cle)
      ON CONFLICT (athlete_id, famille, cle) DO NOTHING;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    -- La séance s'enregistre quand même. Aucune donnée personnelle dans le
    -- journal : ni athlète, ni valeur, seulement la table et le code.
    RAISE WARNING 'BADGES_SEANCE_REGISTRE_ECHEC: séance non comptée (table %, SQLSTATE %)', TG_TABLE_NAME, SQLSTATE;
  END;

  -- 2. Les badges.
  BEGIN
    PERFORM internal.award_session_badges(v_athlete);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'BADGES_SEANCE_ECHEC: attribution abandonnée (table %, SQLSTATE %)', TG_TABLE_NAME, SQLSTATE;
  END;
  RETURN NULL;
END $$;

CREATE TRIGGER trg_badges_seance
  AFTER INSERT OR UPDATE OF member_id, wod_id, score_type ON public.wod_scores
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance();
CREATE TRIGGER trg_badges_seance
  AFTER INSERT OR UPDATE OF user_id, wod_id, completed_at ON public.generated_wod_scores
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance();
CREATE TRIGGER trg_badges_seance
  AFTER INSERT OR UPDATE OF validated_at, first_validated_at ON public.strength_sessions
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance();
CREATE TRIGGER trg_badges_seance
  AFTER INSERT OR UPDATE OF member_id, wod_id ON public.wod_completions
  FOR EACH ROW EXECUTE FUNCTION internal.attribuer_badges_seance();

-- ── 6. Droits : rien d'internal n'est exécutable par un client ───────────────
REVOKE ALL ON FUNCTION internal.cle_seance_whiteboard(uuid, uuid),
                       internal.seuil_semaine_active(uuid),
                       internal.serie_max(integer, timestamptz[]),
                       internal.seances_athlete(uuid),
                       internal.plus_longue_serie_semaines(uuid),
                       internal.award_session_badges(uuid),
                       internal.attribuer_badges_seance()
  FROM PUBLIC, anon, authenticated, service_role;

-- ── 7. Contrôle final ────────────────────────────────────────────────────────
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
