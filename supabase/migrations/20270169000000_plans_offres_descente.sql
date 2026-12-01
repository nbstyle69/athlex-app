-- ═════════════════════════════════════════════════════════════════════════════
-- Offres Coach / Coach+ / Box : lecture serveur du plan et descente de plan
-- (nbstyle69/AthleX-Manager#482, lot 3b, complément de 20270168)
--
-- Appliquée en prod : OUI, le 01/12/2026 à 19:16 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert de
-- Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-01/athlex-prod-public-internal-20261201T191557Z.dump,
-- sha256 502d9d7bdf4df93898423727781596d4219096bbf4a366c6e8701bddb5c358bd
-- vérifié après aller-retour, 143 TABLE DATA, 514 ACL, 349 POLICY ; recontrôle
-- juste avant identique au précontrôle (16 fonctions et 9 déclencheurs de
-- 20270168 aux md5 du dépôt, déclencheurs de box_subscriptions et leur ordre,
-- aucun objet du lot 3b, 5 box en box et listées) ; résultat : déclencheur posé,
-- actif et premier des BEFORE, 4 fonctions, droits service_role seul,
-- box_subscriptions, boxes (id, is_listed), box_members, membership_plans et
-- tournaments identiques avant/après (empreintes), audit grants-prod 49/49 ;
-- test réel en transaction annulée (refus vers coach lu par la clé serveur,
-- UPDATE vers coach refusé PLAN_DESCENTE, vers box inchangé), sans trace.
--
-- Objets NOUVEAUX seulement : aucune fonction ni règle existante redéfinie,
-- 20270168 comprise. La clé serveur n'est pas dispensée.
--
-- 1. public.get_box_plan_serveur(box) — service_role seul. Plan, droits,
--    usage (athlètes et coachs actifs, gérant compris) et refus éventuel d'un
--    nouvel athlète (internal.refus_plan(box, 'athlete')). Pour la route de
--    paiement : vérifier la place AVANT d'encaisser. get_box_plan_droits ne
--    change pas.
--
-- 2. Descente de plan :
--    a. internal.refus_changement_plan(box, plan_cible) : NULL si l'existant
--       tient dans le plan cible, sinon un jsonb PLAN_DESCENTE qui liste chaque
--       blocage avec son compte :
--         athletes  : athlètes actifs (démo exclue) au-dessus de la limite ;
--         coachs    : coachs actifs, gérant compris, au-dessus de la limite ;
--         cogerants : co-gérants actifs (role 'owner' hors gérant principal)
--                     si le plan cible n'en permet pas ;
--         formules  : formules actives d'un type non permis ;
--         tournois  : tournois de la box ouverts ou en cours (status 'open' ou
--                     'active', non archivés : archived_at IS NULL) d'un
--                     format non permis. 'completed' ne bloque pas.
--       Les codes promo existants et les accès comptoir en cours ne bloquent
--       pas.
--    b. trg_box_subscriptions_plan_descente, BEFORE INSERT OR UPDATE OF plan :
--       plan écrit plus bas que l'ancien (coach < coach_plus < box ; à
--       l'INSERT l'ancien vaut box) et refus non nul → PLAN_DESCENTE (23514,
--       DETAIL = refus jsonb, HINT = plan actuel). Montée ou plan inchangé :
--       toujours accepté. Verrou pg_advisory_xact_lock par box, le même que
--       internal.garder_plan_membre : une adhésion et une descente simultanées
--       se suivent.
--       Ordre des BEFORE sur box_subscriptions (alphabétique) :
--       trg_box_subscriptions_plan_descente, trg_box_subscriptions_updated_at,
--       trg_prevent_client_subscription_write. Les clients n'ont ni INSERT ni
--       UPDATE sur la table (20261107) : le refus de droit vient avant tout
--       déclencheur. Les déclencheurs d'annuaire de 20270168 sont AFTER : ils
--       n'agissent que si la descente est acceptée.
--    c. public.get_refus_changement_plan(box, plan_cible) — service_role seul,
--       rend le même refus sans rien écrire (Manager, lot 5).
--
-- Retour arrière : supabase/retours/20270169000000_plans_offres_descente.sql,
-- à jouer AVANT celui de 20270168 (le déclencheur dépend de la colonne plan).
-- Contrôlée par supabase/tests/plans_offres_descente.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'box_subscriptions' AND column_name = 'plan')
     OR to_regprocedure('internal.refus_plan(uuid, text, text)') IS NULL
     OR to_regprocedure('internal.plan_droits(text)') IS NULL
     OR to_regprocedure('internal.athletes_actifs(uuid)') IS NULL
     OR to_regprocedure('internal.coachs_actifs(uuid)') IS NULL THEN
    RAISE EXCEPTION 'PLANS_DESCENTE_PRECONTROLE: 20270168 absente';
  END IF;
  IF to_regprocedure('internal.refus_changement_plan(uuid, text)') IS NOT NULL
     OR to_regprocedure('public.get_box_plan_serveur(uuid)') IS NOT NULL
     OR to_regprocedure('public.get_refus_changement_plan(uuid, text)') IS NOT NULL
     OR EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_box_subscriptions_plan_descente') THEN
    RAISE EXCEPTION 'PLANS_DESCENTE_PRECONTROLE: objets du lot 3b déjà présents';
  END IF;
END $avant$;

-- ── 1. Lecture serveur ───────────────────────────────────────────────────────
CREATE FUNCTION public.get_box_plan_serveur(p_box_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_plan text;
BEGIN
  IF p_box_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.boxes WHERE id = p_box_id) THEN
    RAISE EXCEPTION 'BOX_INTROUVABLE: box inconnue' USING ERRCODE = 'no_data_found';
  END IF;
  v_plan := internal.plan_de_box(p_box_id);
  RETURN jsonb_build_object(
    'plan', v_plan,
    'droits', internal.plan_droits(v_plan),
    'usage', jsonb_build_object(
      'athletes', internal.athletes_actifs(p_box_id),
      'coachs', internal.coachs_actifs(p_box_id)),
    'refus_athlete', internal.refus_plan(p_box_id, 'athlete'));
END;
$function$;

-- ── 2a. L'existant tient-il dans le plan cible ? ─────────────────────────────
CREATE FUNCTION internal.refus_changement_plan(p_box_id uuid, p_plan_cible text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_droits   jsonb;
  v_blocages jsonb := '[]'::jsonb;
  v_limite   integer;
  v_n        integer;
  v_types    jsonb;
BEGIN
  IF p_plan_cible IS NULL OR p_plan_cible NOT IN ('coach', 'coach_plus', 'box') THEN
    RAISE EXCEPTION 'PLAN_INCONNU: %', p_plan_cible USING ERRCODE = 'check_violation';
  END IF;
  v_droits := internal.plan_droits(p_plan_cible);

  v_limite := (v_droits->>'max_athletes')::integer;
  IF v_limite IS NOT NULL THEN
    v_n := internal.athletes_actifs(p_box_id);
    IF v_n > v_limite THEN
      v_blocages := v_blocages || jsonb_build_object('code', 'athletes', 'compte', v_n, 'limite', v_limite);
    END IF;
  END IF;

  v_limite := (v_droits->>'max_coachs')::integer;
  IF v_limite IS NOT NULL THEN
    v_n := internal.coachs_actifs(p_box_id);
    IF v_n > v_limite THEN
      v_blocages := v_blocages || jsonb_build_object('code', 'coachs', 'compte', v_n, 'limite', v_limite);
    END IF;
  END IF;

  IF NOT (v_droits->>'cogerants')::boolean THEN
    SELECT count(*) INTO v_n FROM public.box_members bm JOIN public.boxes b ON b.id = bm.box_id
     WHERE bm.box_id = p_box_id AND bm.role = 'owner' AND bm.status = 'active'
       AND bm.member_id IS DISTINCT FROM b.owner_id;
    IF v_n > 0 THEN
      v_blocages := v_blocages || jsonb_build_object('code', 'cogerants', 'compte', v_n, 'limite', 0);
    END IF;
  END IF;

  SELECT count(*), coalesce(jsonb_agg(DISTINCT mp.plan_type), '[]'::jsonb) INTO v_n, v_types
    FROM public.membership_plans mp
   WHERE mp.box_id = p_box_id AND mp.is_active AND NOT (v_droits->'formules' ? mp.plan_type);
  IF v_n > 0 THEN
    v_blocages := v_blocages || jsonb_build_object('code', 'formules', 'compte', v_n, 'types', v_types);
  END IF;

  SELECT count(*), coalesce(jsonb_agg(DISTINCT t.format), '[]'::jsonb) INTO v_n, v_types
    FROM public.tournaments t
   WHERE t.box_id = p_box_id AND t.status IN ('open', 'active') AND t.archived_at IS NULL
     AND NOT (v_droits->'formats_tournoi' ? t.format);
  IF v_n > 0 THEN
    v_blocages := v_blocages || jsonb_build_object('code', 'tournois', 'compte', v_n, 'formats', v_types);
  END IF;

  IF jsonb_array_length(v_blocages) = 0 THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object(
    'code', 'PLAN_DESCENTE', 'plan_actuel', internal.plan_de_box(p_box_id), 'plan_cible', p_plan_cible,
    'blocages', v_blocages,
    'message', 'L''existant de ta box dépasse le plan ' || CASE p_plan_cible WHEN 'coach' THEN 'Coach' ELSE 'Coach+' END
               || ' : ' || (SELECT string_agg(b->>'code', ', ' ORDER BY o) FROM jsonb_array_elements(v_blocages) WITH ORDINALITY AS e(b, o)) || '.');
END;
$function$;

-- ── 2b. Le déclencheur ───────────────────────────────────────────────────────
CREATE FUNCTION internal.garder_descente_plan()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_ancien text := CASE WHEN TG_OP = 'INSERT' THEN 'box' ELSE OLD.plan END;
  v_refus  jsonb;
BEGIN
  IF array_position(ARRAY['coach', 'coach_plus', 'box'], NEW.plan)
     >= array_position(ARRAY['coach', 'coach_plus', 'box'], v_ancien) THEN
    RETURN NEW;
  END IF;
  -- Même verrou que garder_plan_membre : pas d'adhésion entre le compte et l'écriture.
  PERFORM pg_advisory_xact_lock(hashtextextended('plan_box:' || NEW.box_id::text, 0));
  v_refus := internal.refus_changement_plan(NEW.box_id, NEW.plan);
  IF v_refus IS NOT NULL THEN
    RAISE EXCEPTION '%', 'PLAN_DESCENTE: ' || (v_refus->>'message')
      USING ERRCODE = 'check_violation', DETAIL = v_refus::text, HINT = v_ancien;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_box_subscriptions_plan_descente
  BEFORE INSERT OR UPDATE OF plan ON public.box_subscriptions
  FOR EACH ROW EXECUTE FUNCTION internal.garder_descente_plan();

-- ── 2c. Le refus, sans rien écrire ───────────────────────────────────────────
CREATE FUNCTION public.get_refus_changement_plan(p_box_id uuid, p_plan_cible text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF p_box_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.boxes WHERE id = p_box_id) THEN
    RAISE EXCEPTION 'BOX_INTROUVABLE: box inconnue' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN internal.refus_changement_plan(p_box_id, p_plan_cible);
END;
$function$;

-- ── Droits ───────────────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION internal.refus_changement_plan(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_descente_plan() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_box_plan_serveur(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_box_plan_serveur(uuid) TO service_role;
REVOKE ALL ON FUNCTION public.get_refus_changement_plan(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_refus_changement_plan(uuid, text) TO service_role;

-- ── Contrôle après écriture ──────────────────────────────────────────────────
DO $apres$
BEGIN
  IF has_function_privilege('authenticated', 'public.get_box_plan_serveur(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.get_box_plan_serveur(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.get_refus_changement_plan(uuid, text)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.get_refus_changement_plan(uuid, text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.get_box_plan_serveur(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.get_refus_changement_plan(uuid, text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'PLANS_DESCENTE_CONTROLE: droits inattendus';
  END IF;
END $apres$;

COMMIT;
