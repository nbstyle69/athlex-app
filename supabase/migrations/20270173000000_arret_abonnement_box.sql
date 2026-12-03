-- ═════════════════════════════════════════════════════════════════════════════
-- Arrêt de l'abonnement AthleX d'une box par le super-admin : journal et
-- réservation de l'e-mail au gérant (nbstyle69/AthleX-Manager#501, PR A)
--
-- Appliquée en prod : OUI, le 03/12/2026 à 21:08:46 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert
-- écrit de Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-03/athlex-prod-public-internal-20261203T210741Z.dump,
-- sha256 b224c8a954e1e949f0751ec738a9fad26e4f3a1089cd033c3f0bcf6284ee8af5
-- vérifié après aller-retour, 144 TABLE DATA, 524 ACL, 349 POLICY ; recontrôle
-- juste avant identique au précontrôle (aucun objet du lot, numéro libre) ;
-- résultat : table fermée aux trois rôles, RLS active sans règle, index unique
-- partiel présent, cinq fonctions à la clé serveur seule, journal vide ; reste
-- de la base inchangé (empreintes des fonctions, règles, tables, déclencheurs,
-- box_subscriptions, journal des remises) ; audit grants-prod 49/49.
--
-- Décision : depuis la fiche d'une box de /admin, le super-admin arrête
-- l'abonnement AthleX de la box, à la fin de la période (`period_end`) ou
-- immédiatement (`now`). Un arrêt à la fin de la période peut être annulé. Le
-- gérant est prévenu par e-mail si le super-admin le demande, une seule fois.
-- L'arrêt lui-même se fait chez Stripe et l'état de l'abonnement est écrit par
-- le webhook : cette migration ne garde que le journal (qui, quand, quel mode,
-- quelle date d'effet, gérant prévenu ou non). Écran : Manager, PR B.
--
-- Objets NOUVEAUX seulement : aucune fonction ni règle existante redéfinie.
--
-- 1. internal.box_subscription_stops — table fermée (RLS sans règle, aucun
--    droit pour anon, authenticated ni service_role ; schéma internal sans
--    USAGE pour les clients). Une ligne par arrêt : box, rang (1, 2, … par
--    box), abonnement Stripe, mode, date d'effet, auteur et date de la
--    réservation, date de confirmation (l'arrêt est fait chez Stripe), date de
--    réservation de l'e-mail, auteur et date de l'annulation, date de
--    réservation de l'e-mail d'annulation. Jamais effacée. Contraintes : mode
--    connu ; seul un arrêt `period_end` confirmé s'annule ; un e-mail d'arrêt
--    ne se réserve que sur un arrêt confirmé, un e-mail d'annulation que sur
--    un arrêt annulé ; un seul arrêt non annulé par abonnement et par mode.
--
-- 2. Cinq fonctions public, SECURITY DEFINER, service_role SEUL :
--      poser_arret_abonnement_box(box, abonnement, mode, date d'effet, auteur)
--        → la ligne ; réserve l'arrêt AVANT l'appel Stripe (non confirmé).
--        Rejouable : un arrêt non confirmé du même abonnement et du même mode
--        est repris (date d'effet, auteur et date rafraîchis), un arrêt déjà
--        confirmé est rendu tel quel. Refus ARRET_INVALIDE,
--        ARRET_AUTEUR_REFUSE (l'auteur doit être un profil super_admin),
--        BOX_INTROUVABLE ;
--      confirmer_arret_abonnement_box(arrêt) → la ligne ; date la confirmation
--        après l'appel Stripe (rejouée : sans effet) ; refus ARRET_INTROUVABLE ;
--      annuler_arret_abonnement_box(box, abonnement, auteur) → la ligne
--        annulée, ou NULL si l'abonnement n'a pas d'arrêt `period_end`
--        confirmé et non annulé (rejouable) ; refus ARRET_AUTEUR_REFUSE ;
--      reserver_notification_arret_box(arrêt, 'arret' | 'annulation') →
--        true si CET appel a réservé l'envoi, false s'il l'était déjà ou si
--        l'arrêt n'est pas dans l'état voulu. Écriture conditionnelle : deux
--        appels ne rendent jamais true tous les deux. La date reste posée même
--        si l'envoi échoue ensuite : un oubli vaut mieux qu'un double envoi.
--        Refus ARRET_INVALIDE, ARRET_INTROUVABLE ;
--      get_arret_abonnement_box(box) → { programme, historique } : l'arrêt
--        `period_end` confirmé et non annulé le plus récent, et toutes les
--        lignes du plus récent au plus ancien.
--    Verrou pg_advisory_xact_lock par box dans poser, confirmer, annuler et
--    réserver : deux gestes simultanés sur une box se suivent.
--
-- Retour arrière : supabase/retours/20270173000000_arret_abonnement_box.sql.
-- Contrôlée par supabase/tests/arret_abonnement_box.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
BEGIN
  IF to_regclass('internal.box_subscription_stops') IS NOT NULL
     OR to_regprocedure('public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid)') IS NOT NULL
     OR to_regprocedure('public.confirmer_arret_abonnement_box(uuid)') IS NOT NULL
     OR to_regprocedure('public.annuler_arret_abonnement_box(uuid, text, uuid)') IS NOT NULL
     OR to_regprocedure('public.reserver_notification_arret_box(uuid, text)') IS NOT NULL
     OR to_regprocedure('public.get_arret_abonnement_box(uuid)') IS NOT NULL
     OR EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                 WHERE n.nspname = 'internal' AND p.proname IN ('arret_en_jsonb', 'verrou_arret_box')) THEN
    RAISE EXCEPTION 'ARRET_PRECONTROLE: objets de l''arrêt d''abonnement déjà présents';
  END IF;
END $avant$;

-- ── 1. Le journal ────────────────────────────────────────────────────────────
CREATE TABLE internal.box_subscription_stops (
  id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  box_id                 uuid NOT NULL REFERENCES public.boxes(id) ON DELETE CASCADE,
  rang                   integer NOT NULL,
  stripe_subscription_id text NOT NULL,
  mode                   text NOT NULL,
  effective_at           timestamptz NOT NULL,
  created_by             uuid NOT NULL,
  created_at             timestamptz NOT NULL DEFAULT now(),
  applied_at             timestamptz,
  notified_at            timestamptz,
  canceled_by            uuid,
  canceled_at            timestamptz,
  canceled_notified_at   timestamptz,
  CONSTRAINT box_subscription_stops_rang_unique UNIQUE (box_id, rang),
  CONSTRAINT box_subscription_stops_rang_check CHECK (rang >= 1),
  CONSTRAINT box_subscription_stops_abonnement_check CHECK (btrim(stripe_subscription_id) <> ''),
  CONSTRAINT box_subscription_stops_mode_check CHECK (mode IN ('period_end', 'now')),
  CONSTRAINT box_subscription_stops_annulation_check CHECK (
    (canceled_at IS NULL) = (canceled_by IS NULL)
    AND (canceled_at IS NULL OR (mode = 'period_end' AND applied_at IS NOT NULL))),
  CONSTRAINT box_subscription_stops_notification_check CHECK (
    (notified_at IS NULL OR applied_at IS NOT NULL)
    AND (canceled_notified_at IS NULL OR canceled_at IS NOT NULL))
);
CREATE UNIQUE INDEX box_subscription_stops_un_par_abonnement
  ON internal.box_subscription_stops (stripe_subscription_id, mode) WHERE canceled_at IS NULL;
ALTER TABLE internal.box_subscription_stops ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE internal.box_subscription_stops FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE internal.box_subscription_stops IS
  'Journal des arrêts de l''abonnement AthleX d''une box par le super-admin (AthleX-Manager#501). Une ligne par arrêt, jamais effacée. applied_at : arrêt fait chez Stripe ; notified_at et canceled_notified_at : envoi de l''e-mail au gérant réservé (la date reste même si l''envoi échoue). Écrite par les fonctions *_arret_abonnement_box et reserver_notification_arret_box seulement.';

-- La ligne, telle que les fonctions la rendent.
CREATE FUNCTION internal.arret_en_jsonb(r internal.box_subscription_stops)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object(
    'id', r.id, 'box_id', r.box_id, 'rang', r.rang,
    'stripe_subscription_id', r.stripe_subscription_id, 'mode', r.mode, 'effective_at', r.effective_at,
    'created_by', r.created_by, 'created_at', r.created_at,
    'applied_at', r.applied_at, 'notified_at', r.notified_at,
    'canceled_by', r.canceled_by, 'canceled_at', r.canceled_at, 'canceled_notified_at', r.canceled_notified_at);
$function$;

-- Le verrou par box, pris par chaque geste.
CREATE FUNCTION internal.verrou_arret_box(p_box_id uuid)
 RETURNS void
 LANGUAGE sql
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT pg_advisory_xact_lock(hashtextextended('arret_abonnement_box:' || p_box_id::text, 0));
$function$;

-- ── 2. Poser (réserver l'arrêt, avant Stripe) ────────────────────────────────
CREATE FUNCTION public.poser_arret_abonnement_box(p_box_id uuid, p_stripe_subscription_id text, p_mode text,
                                                  p_effective_at timestamptz, p_auteur uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_abo   text := nullif(btrim(p_stripe_subscription_id), '');
  v_ligne internal.box_subscription_stops;
BEGIN
  IF p_box_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.boxes WHERE id = p_box_id) THEN
    RAISE EXCEPTION 'BOX_INTROUVABLE: box inconnue' USING ERRCODE = 'no_data_found';
  END IF;
  IF p_auteur IS NULL OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_auteur AND role = 'super_admin') THEN
    RAISE EXCEPTION 'ARRET_AUTEUR_REFUSE: seul un super-admin arrête l''abonnement d''une box' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_abo IS NULL THEN
    RAISE EXCEPTION 'ARRET_INVALIDE: identifiant de l''abonnement attendu' USING ERRCODE = 'check_violation';
  END IF;
  IF p_mode IS NULL OR p_mode NOT IN ('period_end', 'now') THEN
    RAISE EXCEPTION 'ARRET_INVALIDE: mode attendu : period_end ou now' USING ERRCODE = 'check_violation';
  END IF;
  IF p_effective_at IS NULL THEN
    RAISE EXCEPTION 'ARRET_INVALIDE: date d''effet attendue' USING ERRCODE = 'check_violation';
  END IF;

  PERFORM internal.verrou_arret_box(p_box_id);
  SELECT * INTO v_ligne FROM internal.box_subscription_stops
   WHERE stripe_subscription_id = v_abo AND mode = p_mode AND canceled_at IS NULL
   FOR UPDATE;
  IF FOUND THEN
    IF v_ligne.box_id <> p_box_id THEN
      RAISE EXCEPTION 'ARRET_INVALIDE: cet abonnement est journalisé pour une autre box' USING ERRCODE = 'check_violation';
    END IF;
    -- Déjà fait chez Stripe : rejouer ne change rien.
    IF v_ligne.applied_at IS NOT NULL THEN
      RETURN internal.arret_en_jsonb(v_ligne);
    END IF;
    -- Réservé sans suite (Stripe a échoué) : la réservation est reprise.
    UPDATE internal.box_subscription_stops
       SET effective_at = p_effective_at, created_by = p_auteur, created_at = now()
     WHERE id = v_ligne.id
    RETURNING * INTO v_ligne;
    RETURN internal.arret_en_jsonb(v_ligne);
  END IF;

  INSERT INTO internal.box_subscription_stops (box_id, rang, stripe_subscription_id, mode, effective_at, created_by)
  VALUES (p_box_id,
          (SELECT coalesce(max(rang), 0) + 1 FROM internal.box_subscription_stops WHERE box_id = p_box_id),
          v_abo, p_mode, p_effective_at, p_auteur)
  RETURNING * INTO v_ligne;
  RETURN internal.arret_en_jsonb(v_ligne);
END;
$function$;

-- ── 3. Confirmer (l'arrêt est fait chez Stripe) ──────────────────────────────
CREATE FUNCTION public.confirmer_arret_abonnement_box(p_arret_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_ligne internal.box_subscription_stops;
BEGIN
  SELECT * INTO v_ligne FROM internal.box_subscription_stops WHERE id = p_arret_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ARRET_INTROUVABLE: arrêt inconnu' USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM internal.verrou_arret_box(v_ligne.box_id);
  UPDATE internal.box_subscription_stops SET applied_at = now()
   WHERE id = p_arret_id AND applied_at IS NULL
  RETURNING * INTO v_ligne;
  IF NOT FOUND THEN
    SELECT * INTO v_ligne FROM internal.box_subscription_stops WHERE id = p_arret_id;
  END IF;
  RETURN internal.arret_en_jsonb(v_ligne);
END;
$function$;

-- ── 4. Annuler un arrêt programmé ────────────────────────────────────────────
CREATE FUNCTION public.annuler_arret_abonnement_box(p_box_id uuid, p_stripe_subscription_id text, p_auteur uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_ligne internal.box_subscription_stops;
BEGIN
  IF p_auteur IS NULL OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_auteur AND role = 'super_admin') THEN
    RAISE EXCEPTION 'ARRET_AUTEUR_REFUSE: seul un super-admin annule l''arrêt d''un abonnement' USING ERRCODE = 'insufficient_privilege';
  END IF;
  PERFORM internal.verrou_arret_box(p_box_id);
  UPDATE internal.box_subscription_stops
     SET canceled_at = now(), canceled_by = p_auteur
   WHERE box_id = p_box_id AND stripe_subscription_id = btrim(p_stripe_subscription_id)
     AND mode = 'period_end' AND applied_at IS NOT NULL AND canceled_at IS NULL
  RETURNING * INTO v_ligne;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  RETURN internal.arret_en_jsonb(v_ligne);
END;
$function$;

-- ── 5. Réserver l'envoi de l'e-mail au gérant ────────────────────────────────
CREATE FUNCTION public.reserver_notification_arret_box(p_arret_id uuid, p_objet text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_box uuid;
BEGIN
  IF p_objet IS NULL OR p_objet NOT IN ('arret', 'annulation') THEN
    RAISE EXCEPTION 'ARRET_INVALIDE: objet attendu : arret ou annulation' USING ERRCODE = 'check_violation';
  END IF;
  SELECT box_id INTO v_box FROM internal.box_subscription_stops WHERE id = p_arret_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ARRET_INTROUVABLE: arrêt inconnu' USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM internal.verrou_arret_box(v_box);
  -- Écriture conditionnelle : seul l'appel qui pose la date rend true.
  IF p_objet = 'arret' THEN
    UPDATE internal.box_subscription_stops SET notified_at = now()
     WHERE id = p_arret_id AND applied_at IS NOT NULL AND notified_at IS NULL;
  ELSE
    UPDATE internal.box_subscription_stops SET canceled_notified_at = now()
     WHERE id = p_arret_id AND canceled_at IS NOT NULL AND canceled_notified_at IS NULL;
  END IF;
  RETURN FOUND;
END;
$function$;

-- ── 6. Lire ──────────────────────────────────────────────────────────────────
CREATE FUNCTION public.get_arret_abonnement_box(p_box_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object(
    'programme', (SELECT internal.arret_en_jsonb(r) FROM internal.box_subscription_stops r
                   WHERE r.box_id = p_box_id AND r.mode = 'period_end'
                     AND r.applied_at IS NOT NULL AND r.canceled_at IS NULL
                   ORDER BY r.rang DESC LIMIT 1),
    'historique', coalesce((SELECT jsonb_agg(internal.arret_en_jsonb(r) ORDER BY r.rang DESC)
                              FROM internal.box_subscription_stops r WHERE r.box_id = p_box_id), '[]'::jsonb));
$function$;

-- ── Droits ───────────────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION internal.arret_en_jsonb(internal.box_subscription_stops) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.verrou_arret_box(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.confirmer_arret_abonnement_box(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.annuler_arret_abonnement_box(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.reserver_notification_arret_box(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_arret_abonnement_box(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.confirmer_arret_abonnement_box(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.annuler_arret_abonnement_box(uuid, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.reserver_notification_arret_box(uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.get_arret_abonnement_box(uuid) TO service_role;

-- ── Contrôle après écriture ──────────────────────────────────────────────────
DO $apres$
DECLARE
  f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['public.poser_arret_abonnement_box(uuid, text, text, timestamptz, uuid)',
                           'public.confirmer_arret_abonnement_box(uuid)',
                           'public.annuler_arret_abonnement_box(uuid, text, uuid)',
                           'public.reserver_notification_arret_box(uuid, text)',
                           'public.get_arret_abonnement_box(uuid)'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')
       OR NOT has_function_privilege('service_role', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'ARRET_CONTROLE: droits inattendus sur %', f;
    END IF;
  END LOOP;
  IF has_table_privilege('anon', 'internal.box_subscription_stops', 'SELECT')
     OR has_table_privilege('authenticated', 'internal.box_subscription_stops', 'SELECT')
     OR has_table_privilege('service_role', 'internal.box_subscription_stops', 'SELECT')
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'internal.box_subscription_stops'::regclass) THEN
    RAISE EXCEPTION 'ARRET_CONTROLE: la table du journal n''est pas fermée';
  END IF;
END $apres$;

COMMIT;
