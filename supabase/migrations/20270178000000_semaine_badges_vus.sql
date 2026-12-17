-- ═════════════════════════════════════════════════════════════════════════════
-- Encart « Semaine N · x/y » lu au serveur, et badges vus (athlex-app #702,
-- PR 2 : migration)
--
-- Appliquée en prod : OUI, le 17/12/2026 à 19:51:16 heure de Paris (18:51:16 UTC),
-- sur feu vert de Nab, en une transaction (psql -X -1). Dump d'avant :
-- db-dumps/2026-12-16/athlex-prod-public-internal-20261216T204005Z.dump (schéma
-- prod identique à ce dump au moment de l'application).
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Constat (app, 16/12/2026) : l'encart du Profil lit athlete_streaks, que
-- l'app incrémente pour tout (messages, amitiés, minuteur, tournois), sans
-- dédoublonnage et en semaine UTC ; l'alerte « badge obtenu » ne part que si
-- claim_badge répond awarded = true, donc jamais pour un badge posé par le
-- serveur (20270177).
--
-- Ce que la migration change, et rien d'autre :
--   1. public.my_session_week() : la semaine de l'appelant, depuis le registre
--      des séances (internal.seances_registre) et le seuil de 20270177 :
--      { seuil, seances_semaine, serie_en_cours, meilleure_serie }. Toute
--      semaine passe par internal.serie_max (semaine ISO, heure de Paris) :
--      aucun rangement recopié. SECURITY DEFINER, bornée à auth.uid() (sans
--      session : 42501), sans paramètre : aucune lecture d'un autre athlète.
--   2. athlete_badges.seen_at (timestamptz NULL) : badge vu par l'athlète.
--      Valeur initiale : seen_at = achieved_at pour les badges obtenus avant
--      l'application de 20270177 (16/12/2026 20:27:28 heure de Paris) ; NULL
--      pour les autres, dont les 9 du rattrapage, qui s'afficheront une fois.
--   3. public.mark_badges_seen(p_keys text[]) : seule voie d'écriture de
--      seen_at. SECURITY DEFINER, bornée à auth.uid() ; pose seen_at = now()
--      sur les badges de l'appelant encore non vus, rend les clés marquées.
--   4. Droits d'authenticated sur athlete_badges (décision Nab, 16/12/2026) :
--      INSERT et UPDATE retirés sur la table, redonnés sur les seules colonnes
--      id, athlete_id, badge_key, achieved_at. Rien sur seen_at : la règle
--      badges_admin_write (inchangée, #714) laisse un admin de box écrire les
--      badges de ses athlètes, mais plus seen_at. SELECT, DELETE, anon et
--      service_role ne changent pas (relevés en prod le 16/12/2026).
--   EXECUTE des deux fonctions : authenticated seulement.
--
-- Retour arrière : supabase/retours/20270178000000_semaine_badges_vus.sql.
-- Contrôlée par supabase/tests/semaine_badges_vus.sql et par l'audit des
-- droits (T3, T21 de scripts/lib/controle-grants-tables.mjs).
-- ═════════════════════════════════════════════════════════════════════════════

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
DECLARE
  v_table text;
  v_colonnes text;
BEGIN
  -- Les fonctions de 20270177 dont ce lot dépend, telles qu'en prod.
  IF md5(replace(pg_get_functiondef('internal.serie_max(integer, timestamptz[])'::regprocedure), chr(13), ''))
       IS DISTINCT FROM 'b74c38a03b692270302683184276a319'
     OR md5(replace(pg_get_functiondef('internal.seuil_semaine_active(uuid)'::regprocedure), chr(13), ''))
       IS DISTINCT FROM '279cf6937a68c19b204a71bb4d750536'
     OR md5(replace(pg_get_functiondef('internal.seances_athlete(uuid)'::regprocedure), chr(13), ''))
       IS DISTINCT FROM '6a9df8683791f2e9be7553f8cf56b6dc' THEN
    RAISE EXCEPTION 'SEMAINE_BADGES_PRECONTROLE: les fonctions de 20270177 ne sont pas celles attendues : rien n''est écrit';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'public.athlete_badges'::regclass AND attname = 'seen_at')
     OR to_regprocedure('public.my_session_week()') IS NOT NULL
     OR to_regprocedure('public.mark_badges_seen(text[])') IS NOT NULL THEN
    RAISE EXCEPTION 'SEMAINE_BADGES_PRECONTROLE: le lot est déjà (en partie) présent';
  END IF;
  -- Droits d'athlete_badges relevés en prod le 16/12/2026 (lecture seule).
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
    RAISE EXCEPTION 'SEMAINE_BADGES_PRECONTROLE: droits d''athlete_badges différents du relevé (table %, colonnes %) : rien n''est écrit', v_table, v_colonnes;
  END IF;
END $avant$;

-- ── 1. La semaine de l'appelant ──────────────────────────────────────────────
CREATE FUNCTION public.my_session_week()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_athlete   uuid := auth.uid();
  v_seuil     integer;
  v_dates     timestamptz[];
  v_semaine   integer;
  v_meilleure integer;
  v_k         integer;
  v_avant     integer;
BEGIN
  IF v_athlete IS NULL THEN
    RAISE EXCEPTION 'SEMAINE_SANS_SESSION' USING ERRCODE = '42501';
  END IF;

  v_seuil := internal.seuil_semaine_active(v_athlete);
  v_dates := ARRAY(SELECT s.faite_le FROM internal.seances_athlete(v_athlete) s);
  v_meilleure := internal.serie_max(v_seuil, v_dates);

  -- Séances de la semaine en cours : celles qui tombent dans la même semaine
  -- que now() pour serie_max (avec now(), elles font 2 séances dans une
  -- semaine ; dans deux semaines différentes, aucune n'en a 2).
  SELECT count(*)::integer INTO v_semaine
    FROM unnest(v_dates) AS d
   WHERE internal.serie_max(2, ARRAY[d, now()]) = 1;

  -- Série qui se termine à la semaine précédente : la semaine en cours et les
  -- v_k − 1 suivantes reçoivent chacune v_seuil séances fictives (même jour,
  -- même heure de Paris, de 7 en 7 jours). Elles forment un îlot de v_k
  -- semaines, collé à la série qui finit la semaine précédente ; v_k dépasse
  -- toute autre série, donc serie_max = cette série + v_k.
  v_k := v_meilleure + 1;
  v_avant := internal.serie_max(v_seuil, v_dates || ARRAY(
      SELECT ((now() AT TIME ZONE 'Europe/Paris') + make_interval(days => 7 * k)) AT TIME ZONE 'Europe/Paris'
        FROM generate_series(0, v_k - 1) AS k, generate_series(1, v_seuil) AS n)) - v_k;

  RETURN jsonb_build_object(
    'seuil',           v_seuil,
    'seances_semaine', v_semaine,
    -- Semaine en cours comprise si elle est déjà active ; sinon la série
    -- s'arrête à la semaine précédente (0 si celle-ci n'est pas active).
    'serie_en_cours',  v_avant + CASE WHEN v_semaine >= v_seuil THEN 1 ELSE 0 END,
    'meilleure_serie', v_meilleure);
END $$;

-- ── 2. Badges vus ────────────────────────────────────────────────────────────
ALTER TABLE public.athlete_badges ADD COLUMN seen_at timestamptz NULL;
COMMENT ON COLUMN public.athlete_badges.seen_at IS
  'Badge vu par l''athlète (alerte « badge obtenu » affichée) ; NULL : à montrer. Écrit par la seule fonction mark_badges_seen() (#702).';

-- Badges obtenus avant 20270177 (appliquée le 16/12/2026 à 20:27:28 heure de
-- Paris) : déjà vus. Les suivants, dont les 9 du rattrapage, restent à montrer.
UPDATE public.athlete_badges
   SET seen_at = achieved_at
 WHERE achieved_at < timestamp '2026-12-16 20:27:28' AT TIME ZONE 'Europe/Paris';

CREATE FUNCTION public.mark_badges_seen(p_keys text[])
RETURNS text[]
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_athlete uuid := auth.uid();
  v_marques text[];
BEGIN
  IF v_athlete IS NULL THEN
    RAISE EXCEPTION 'BADGES_VUS_SANS_SESSION' USING ERRCODE = '42501';
  END IF;
  WITH marques AS (
    UPDATE public.athlete_badges
       SET seen_at = now()
     WHERE athlete_id = v_athlete
       AND seen_at IS NULL
       AND badge_key = ANY (p_keys)
    RETURNING badge_key
  )
  SELECT coalesce(array_agg(badge_key ORDER BY badge_key), '{}') INTO v_marques FROM marques;
  RETURN v_marques;
END $$;

-- ── 3. Droits ────────────────────────────────────────────────────────────────
-- Le REVOKE de table retire aussi les droits de colonne : l'ordre compte.
REVOKE INSERT, UPDATE ON TABLE public.athlete_badges FROM authenticated;
GRANT INSERT (id, athlete_id, badge_key, achieved_at),
      UPDATE (id, athlete_id, badge_key, achieved_at)
   ON TABLE public.athlete_badges TO authenticated;

REVOKE ALL ON FUNCTION public.my_session_week(), public.mark_badges_seen(text[])
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.my_session_week(), public.mark_badges_seen(text[]) TO authenticated;

-- ── 4. Contrôle final ────────────────────────────────────────────────────────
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
  SELECT string_agg(att.attname || ':' || a.grantee::regrole::text || ':' || a.privilege_type, ',' ORDER BY att.attname, a.privilege_type) INTO v_colonnes
    FROM pg_attribute att, aclexplode(att.attacl) a
   WHERE att.attrelid = 'public.athlete_badges'::regclass AND att.attnum > 0;
  IF v_table IS DISTINCT FROM 'anon:MAINTAIN,SELECT|authenticated:DELETE,MAINTAIN,SELECT|service_role:DELETE,INSERT,MAINTAIN,REFERENCES,SELECT,TRIGGER,TRUNCATE,UPDATE'
     OR v_colonnes IS DISTINCT FROM 'achieved_at:authenticated:INSERT,achieved_at:authenticated:UPDATE,athlete_id:authenticated:INSERT,athlete_id:authenticated:UPDATE,badge_key:authenticated:INSERT,badge_key:authenticated:UPDATE,id:authenticated:INSERT,id:authenticated:UPDATE' THEN
    RAISE EXCEPTION 'SEMAINE_BADGES_CONTROLE: droits d''athlete_badges inattendus (table %, colonnes %)', v_table, v_colonnes;
  END IF;
  IF has_column_privilege('authenticated', 'public.athlete_badges', 'seen_at', 'INSERT')
     OR has_column_privilege('authenticated', 'public.athlete_badges', 'seen_at', 'UPDATE')
     OR has_column_privilege('anon', 'public.athlete_badges', 'seen_at', 'INSERT')
     OR has_column_privilege('anon', 'public.athlete_badges', 'seen_at', 'UPDATE') THEN
    RAISE EXCEPTION 'SEMAINE_BADGES_CONTROLE: seen_at est écrivable par un client';
  END IF;
END $apres$;
