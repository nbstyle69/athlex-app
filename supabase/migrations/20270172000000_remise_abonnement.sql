-- ═════════════════════════════════════════════════════════════════════════════
-- Remise du super-admin sur l'abonnement AthleX d'une box : journal et état
-- (nbstyle69/AthleX-Manager#482, lot 5, PR 1)
--
-- Appliquée en prod : OUI, le 02/12/2026 à 15:55 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert
-- écrit de Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-02/athlex-prod-public-internal-20261202T155522Z.dump,
-- sha256 ddf96e07c313051175cb4362709b54f90c85ab94bee68099ab5b153f317078f4
-- vérifié après aller-retour, 143 TABLE DATA, 519 ACL, 349 POLICY ; recontrôle
-- juste avant identique au précontrôle (aucun objet du lot, numéro libre) ;
-- résultat : table fermée aux trois rôles, RLS active sans règle, index unique
-- partiel présent, quatre fonctions à service_role seul, journal vide ; les 224
-- autres fonctions de public, les 60 d'internal, les 382 règles et
-- box_subscriptions identiques avant/après (empreintes) ; audit grants-prod
-- 49/49 ; test réel en transaction annulée (poser, seconde pose refusée,
-- attacher, relire, retirer, relire, client refusé), journal vide ensuite.
--
-- Décision : le super-admin pose sur une box une remise de 1 % à 100 % sur
-- l'abonnement AthleX, pour le premier paiement (`once`), pour un nombre de
-- mois (`repeating`) ou sans limite (`forever`). 100 % = box offerte. Tout est
-- journalisé ; visible dans /admin seulement (Manager, lot 5 PR 6).
--
-- Objets NOUVEAUX seulement : aucune fonction ni règle existante redéfinie.
--
-- 1. internal.box_subscription_discounts — table fermée (RLS sans règle, aucun
--    droit pour anon, authenticated ni service_role ; schéma internal sans
--    USAGE pour les clients). Une ligne par remise posée : box, rang (1, 2, …
--    par box), pourcentage, durée, nombre de mois, identifiant du bon Stripe,
--    auteur et date de pose, auteur et date de retrait. L'historique est
--    conservé : retirer date la ligne, modifier = retirer puis poser (deux
--    lignes). Contraintes : 1 ≤ pourcentage ≤ 100 ; mois ≥ 1 si et seulement si
--    `repeating` ; une seule remise active (non retirée) par box.
--
-- 2. Quatre fonctions public, SECURITY DEFINER, service_role SEUL :
--      poser_remise_box(box, pourcentage, durée, mois, auteur) → la ligne ;
--        réserve la remise AVANT l'appel Stripe (bon encore NULL). Refus
--        REMISE_INVALIDE, REMISE_DEJA_ACTIVE, REMISE_AUTEUR_REFUSE (l'auteur
--        doit être un profil super_admin), BOX_INTROUVABLE ;
--      attacher_bon_remise_box(remise, bon Stripe) → la ligne ; pose
--        l'identifiant du bon sur une remise active sans bon (même bon rejoué :
--        sans effet) ; refus REMISE_INTROUVABLE, REMISE_BON_DEJA_POSE ;
--      retirer_remise_box(box, auteur) → la ligne retirée, ou NULL si la box
--        n'a pas de remise active (rejouable) ;
--      get_remise_box(box) → { active, historique } (du plus récent au plus
--        ancien).
--    Verrou pg_advisory_xact_lock par box dans poser et retirer : deux poses
--    simultanées se suivent, la seconde est refusée.
--
-- Retour arrière : supabase/retours/20270172000000_remise_abonnement.sql.
-- Contrôlée par supabase/tests/remise_abonnement.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
BEGIN
  IF to_regclass('internal.box_subscription_discounts') IS NOT NULL
     OR to_regprocedure('public.poser_remise_box(uuid, integer, text, integer, uuid)') IS NOT NULL
     OR to_regprocedure('public.attacher_bon_remise_box(uuid, text)') IS NOT NULL
     OR to_regprocedure('public.retirer_remise_box(uuid, uuid)') IS NOT NULL
     OR to_regprocedure('public.get_remise_box(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'REMISE_PRECONTROLE: objets de la remise déjà présents';
  END IF;
END $avant$;

-- ── 1. Le journal ────────────────────────────────────────────────────────────
CREATE TABLE internal.box_subscription_discounts (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  box_id           uuid NOT NULL REFERENCES public.boxes(id) ON DELETE CASCADE,
  rang             integer NOT NULL,
  percent_off      integer NOT NULL,
  duration         text NOT NULL,
  duration_months  integer,
  stripe_coupon_id text,
  created_by       uuid NOT NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  removed_by       uuid,
  removed_at       timestamptz,
  CONSTRAINT box_subscription_discounts_rang_unique UNIQUE (box_id, rang),
  CONSTRAINT box_subscription_discounts_rang_check CHECK (rang >= 1),
  CONSTRAINT box_subscription_discounts_percent_check CHECK (percent_off BETWEEN 1 AND 100),
  CONSTRAINT box_subscription_discounts_duration_check CHECK (duration IN ('once', 'repeating', 'forever')),
  CONSTRAINT box_subscription_discounts_months_check CHECK (
    (duration = 'repeating' AND duration_months IS NOT NULL AND duration_months >= 1)
    OR (duration <> 'repeating' AND duration_months IS NULL)),
  CONSTRAINT box_subscription_discounts_retrait_check CHECK ((removed_at IS NULL) = (removed_by IS NULL))
);
CREATE UNIQUE INDEX box_subscription_discounts_une_active
  ON internal.box_subscription_discounts (box_id) WHERE removed_at IS NULL;
ALTER TABLE internal.box_subscription_discounts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE internal.box_subscription_discounts FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE internal.box_subscription_discounts IS
  'Journal des remises posées par le super-admin sur l''abonnement AthleX d''une box (#482). Une ligne par remise, jamais effacée ; active tant que removed_at est NULL. Écrite par poser_remise_box, attacher_bon_remise_box et retirer_remise_box seulement.';

-- La ligne, telle que les fonctions la rendent.
CREATE FUNCTION internal.remise_en_jsonb(r internal.box_subscription_discounts)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object(
    'id', r.id, 'box_id', r.box_id, 'rang', r.rang,
    'percent_off', r.percent_off, 'duration', r.duration, 'duration_months', r.duration_months,
    'stripe_coupon_id', r.stripe_coupon_id,
    'created_by', r.created_by, 'created_at', r.created_at,
    'removed_by', r.removed_by, 'removed_at', r.removed_at,
    'active', r.removed_at IS NULL);
$function$;

-- ── 2. Poser ─────────────────────────────────────────────────────────────────
CREATE FUNCTION public.poser_remise_box(p_box_id uuid, p_percent_off integer, p_duration text,
                                        p_duration_months integer, p_auteur uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_ligne internal.box_subscription_discounts;
BEGIN
  IF p_box_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.boxes WHERE id = p_box_id) THEN
    RAISE EXCEPTION 'BOX_INTROUVABLE: box inconnue' USING ERRCODE = 'no_data_found';
  END IF;
  IF p_auteur IS NULL OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_auteur AND role = 'super_admin') THEN
    RAISE EXCEPTION 'REMISE_AUTEUR_REFUSE: seul un super-admin pose une remise' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_percent_off IS NULL OR p_percent_off < 1 OR p_percent_off > 100 THEN
    RAISE EXCEPTION 'REMISE_INVALIDE: le pourcentage va de 1 à 100' USING ERRCODE = 'check_violation';
  END IF;
  IF p_duration IS NULL OR p_duration NOT IN ('once', 'repeating', 'forever') THEN
    RAISE EXCEPTION 'REMISE_INVALIDE: durée attendue : once, repeating ou forever' USING ERRCODE = 'check_violation';
  END IF;
  IF p_duration = 'repeating' AND (p_duration_months IS NULL OR p_duration_months < 1) THEN
    RAISE EXCEPTION 'REMISE_INVALIDE: le nombre de mois doit être au moins 1' USING ERRCODE = 'check_violation';
  END IF;
  IF p_duration <> 'repeating' AND p_duration_months IS NOT NULL THEN
    RAISE EXCEPTION 'REMISE_INVALIDE: le nombre de mois ne vaut que pour une durée en mois' USING ERRCODE = 'check_violation';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('remise_box:' || p_box_id::text, 0));
  IF EXISTS (SELECT 1 FROM internal.box_subscription_discounts WHERE box_id = p_box_id AND removed_at IS NULL) THEN
    RAISE EXCEPTION 'REMISE_DEJA_ACTIVE: cette box a déjà une remise : retire-la avant d''en poser une autre'
      USING ERRCODE = 'unique_violation';
  END IF;

  INSERT INTO internal.box_subscription_discounts (box_id, rang, percent_off, duration, duration_months, created_by)
  VALUES (p_box_id,
          (SELECT coalesce(max(rang), 0) + 1 FROM internal.box_subscription_discounts WHERE box_id = p_box_id),
          p_percent_off, p_duration, p_duration_months, p_auteur)
  RETURNING * INTO v_ligne;
  RETURN internal.remise_en_jsonb(v_ligne);
END;
$function$;

-- ── 3. Attacher le bon Stripe ────────────────────────────────────────────────
CREATE FUNCTION public.attacher_bon_remise_box(p_remise_id uuid, p_stripe_coupon_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_bon   text := nullif(btrim(p_stripe_coupon_id), '');
  v_ligne internal.box_subscription_discounts;
BEGIN
  IF v_bon IS NULL THEN
    RAISE EXCEPTION 'REMISE_INVALIDE: identifiant du bon attendu' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO v_ligne FROM internal.box_subscription_discounts WHERE id = p_remise_id FOR UPDATE;
  IF NOT FOUND OR v_ligne.removed_at IS NOT NULL THEN
    RAISE EXCEPTION 'REMISE_INTROUVABLE: remise inconnue ou déjà retirée' USING ERRCODE = 'no_data_found';
  END IF;
  IF v_ligne.stripe_coupon_id IS NOT NULL AND v_ligne.stripe_coupon_id <> v_bon THEN
    RAISE EXCEPTION 'REMISE_BON_DEJA_POSE: cette remise porte déjà un autre bon' USING ERRCODE = 'unique_violation';
  END IF;
  UPDATE internal.box_subscription_discounts SET stripe_coupon_id = v_bon WHERE id = p_remise_id
  RETURNING * INTO v_ligne;
  RETURN internal.remise_en_jsonb(v_ligne);
END;
$function$;

-- ── 4. Retirer ───────────────────────────────────────────────────────────────
CREATE FUNCTION public.retirer_remise_box(p_box_id uuid, p_auteur uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_ligne internal.box_subscription_discounts;
BEGIN
  IF p_auteur IS NULL OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_auteur AND role = 'super_admin') THEN
    RAISE EXCEPTION 'REMISE_AUTEUR_REFUSE: seul un super-admin retire une remise' USING ERRCODE = 'insufficient_privilege';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('remise_box:' || p_box_id::text, 0));
  UPDATE internal.box_subscription_discounts
     SET removed_at = now(), removed_by = p_auteur
   WHERE box_id = p_box_id AND removed_at IS NULL
  RETURNING * INTO v_ligne;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  RETURN internal.remise_en_jsonb(v_ligne);
END;
$function$;

-- ── 5. Lire ──────────────────────────────────────────────────────────────────
CREATE FUNCTION public.get_remise_box(p_box_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object(
    'active', (SELECT internal.remise_en_jsonb(r) FROM internal.box_subscription_discounts r
                WHERE r.box_id = p_box_id AND r.removed_at IS NULL),
    'historique', coalesce((SELECT jsonb_agg(internal.remise_en_jsonb(r) ORDER BY r.rang DESC)
                              FROM internal.box_subscription_discounts r WHERE r.box_id = p_box_id), '[]'::jsonb));
$function$;

-- ── Droits ───────────────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION internal.remise_en_jsonb(internal.box_subscription_discounts) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.poser_remise_box(uuid, integer, text, integer, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.attacher_bon_remise_box(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.retirer_remise_box(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_remise_box(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.poser_remise_box(uuid, integer, text, integer, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.attacher_bon_remise_box(uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.retirer_remise_box(uuid, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.get_remise_box(uuid) TO service_role;

-- ── Contrôle après écriture ──────────────────────────────────────────────────
DO $apres$
DECLARE
  f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['public.poser_remise_box(uuid, integer, text, integer, uuid)', 'public.attacher_bon_remise_box(uuid, text)',
                           'public.retirer_remise_box(uuid, uuid)', 'public.get_remise_box(uuid)'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')
       OR NOT has_function_privilege('service_role', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'REMISE_CONTROLE: droits inattendus sur %', f;
    END IF;
  END LOOP;
  IF has_table_privilege('anon', 'internal.box_subscription_discounts', 'SELECT')
     OR has_table_privilege('authenticated', 'internal.box_subscription_discounts', 'SELECT')
     OR has_table_privilege('service_role', 'internal.box_subscription_discounts', 'SELECT')
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'internal.box_subscription_discounts'::regclass) THEN
    RAISE EXCEPTION 'REMISE_CONTROLE: la table du journal n''est pas fermée';
  END IF;
END $apres$;

COMMIT;
