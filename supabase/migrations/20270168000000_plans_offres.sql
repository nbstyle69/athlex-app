-- ═════════════════════════════════════════════════════════════════════════════
-- Offres Coach / Coach+ / Box : le plan en base et ses limites
-- (nbstyle69/AthleX-Manager#482, lot 3)
--
-- Appliquée en prod : OUI, le 01/12/2026 à 17:19 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert de
-- Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-01/athlex-prod-public-internal-20261201T171843Z.dump,
-- sha256 88352bf46fdc54cd0749b372699dacc2901c43d49c494c7058afff9933214acd
-- vérifié après aller-retour, 142 TABLE DATA, 498 ACL, 349 POLICY ; recontrôle
-- juste avant : 19 fonctions voisines identiques au dépôt (4 aux CRLF près :
-- update_box_subscription_updated_at, update_box_member_count,
-- prevent_client_box_insert, prevent_client_subscription_write), 21 déclencheurs
-- et leur ordre inchangés, colonne plan absente, 5 box listées ; résultat : 5
-- lignes en box, 9 déclencheurs posés et actifs, box_subscriptions (hors plan),
-- boxes (id, is_listed), box_members, membership_plans, tournaments et
-- box_invitations identiques avant/après (empreintes), audit grants-prod 49/49 ;
-- test réel en transaction annulée (adhésion, formule drop_in, tournoi bracket
-- acceptés en box ; passée en coach : retirée de l'annuaire, tournoi refusé
-- PLAN_LIMITE), sans trace.
--
-- Décisions (issue #482 et commentaire « Décisions après le relevé du lot 1 ») :
--   - le plan vit dans `box_subscriptions.plan` (coach / coach_plus / box) ;
--     `plan_tier` garde son sens (essai ou payé). Une box sans ligne est en
--     `box`. Toutes les box existantes passent en `box`, qui n'a aucune limite :
--     cette migration ne change aucun comportement aujourd'hui ;
--   - les blocages sont faits par la base, par des déclencheurs NOUVEAUX posés
--     à côté des existants (aucune fonction ni règle existante n'est
--     redéfinie) et qui ne dispensent PAS la clé serveur : les routes du
--     Manager et le webhook Connect écrivent en service_role ;
--   - athlète actif = `box_members.role = 'member' AND status = 'active'`,
--     comptes de `internal.demo_accounts` exclus ; les membres sans formule ou
--     coupés au comptoir comptent ;
--   - box pleine : le contrôle se fait avant le paiement ; le webhook qui
--     enregistre un athlète ayant DÉJÀ payé passe par
--     `public.ecrire_adhesion_toleree` (service_role seul), qui accepte le
--     dépassement et le journalise dans `internal.plan_depassements`.
--
-- Droits par plan (`internal.plan_droits`) :
--   coach      : 30 athlètes, 1 coach (le gérant : aucun coach ajouté), pas de
--                co-gérant, aucune formule, pas de comptoir, aucun tournoi,
--                pas d'annuaire, pas de code promo ;
--   coach_plus : 70 athlètes, 3 coachs (le gérant et 2 coachs ajoutés), pas de
--                co-gérant, formules
--                `subscription` seulement, pas de comptoir, tournoi `simple`
--                seulement, annuaire, pas de code promo ;
--   box        : aucune limite, tout permis.
--
-- Refus : `PLAN_LIMITE: <message>`, ERRCODE check_violation (23514), comme
-- `internal.refus_entree_box` ; DETAIL = le refus en jsonb (code, contexte,
-- plan, plan_requis, limite, usage), HINT = le plan requis.
--
-- Déclencheurs posés (tous BEFORE, ligne par ligne, SECURITY DEFINER) :
--   box_members      trg_box_members_plan          INSERT / UPDATE OF status, role, box_id
--                    (nommé pour passer APRÈS trg_box_members_entree_box,
--                    trg_box_members_garde_cogerant et
--                    trg_box_members_garde_facturation : ordre alphabétique)
--   box_invitations  trg_box_invitations_plan      INSERT
--   box_cash_payments trg_box_cash_payments_plan   INSERT (comptoir, point 7d)
--   membership_plans trg_membership_plans_plan     INSERT / UPDATE OF plan_type, is_active, box_id
--   tournaments      trg_tournaments_plan          INSERT / UPDATE OF format, box_id
--   membership_promo_codes trg_membership_promo_codes_plan INSERT
--   boxes            trg_boxes_garde_annuaire      INSERT / UPDATE OF is_listed (clients refusés)
--   box_subscriptions (AFTER) trg_box_subscriptions_plan_annuaire INSERT / UPDATE OF plan
--
-- Comptoir (point 7d) : un déclencheur sur le journal `box_cash_payments`
-- plutôt qu'une redéfinition des RPC. Toute vente au comptoir y passe
-- (`_log_box_cash_payment`, donc record_member_cash_payment,
-- mark_box_invitation_paid, create_box_invitation encaissée,
-- assign_program_cash) et ce journal n'a qu'une écriture possible (INSERT,
-- append-only). L'invitation « à régler à la box » d'une formule payante est
-- refusée en amont par trg_box_invitations_plan.
--
-- Contrôlée par supabase/tests/plans_offres.sql et
-- supabase/tests/plans_offres_concurrence.sql.
-- Retour arrière : supabase/retours/20270168000000_plans_offres.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle : rien n'existe encore, les appuis sont là ────────────────
DO $avant$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'box_subscriptions' AND column_name = 'plan') THEN
    RAISE EXCEPTION 'PLANS_OFFRES_PRECONTROLE: box_subscriptions.plan existe déjà';
  END IF;
  IF to_regclass('internal.plan_depassements') IS NOT NULL
     OR to_regprocedure('internal.plan_droits(text)') IS NOT NULL
     OR to_regprocedure('public.get_box_plan_droits(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'PLANS_OFFRES_PRECONTROLE: objets du plan déjà présents';
  END IF;
  IF to_regclass('internal.demo_accounts') IS NULL
     OR to_regprocedure('public.is_box_staff(uuid)') IS NULL
     OR to_regprocedure('auth.role()') IS NULL THEN
    RAISE EXCEPTION 'PLANS_OFFRES_PRECONTROLE: appuis absents (demo_accounts, is_box_staff, auth.role)';
  END IF;
END $avant$;

-- ── 1. Le plan ───────────────────────────────────────────────────────────────
-- DEFAULT 'box' : toutes les lignes existantes passent en box. Écriture
-- serveur seulement : trg_prevent_client_subscription_write (BEFORE INSERT OR
-- UPDATE OR DELETE, sans liste de colonnes) couvre la nouvelle colonne, et
-- authenticated n'a plus INSERT ni UPDATE sur la table (20261107).
ALTER TABLE public.box_subscriptions
  ADD COLUMN plan text NOT NULL DEFAULT 'box'
  CONSTRAINT box_subscriptions_plan_check CHECK (plan IN ('coach', 'coach_plus', 'box'));
COMMENT ON COLUMN public.box_subscriptions.plan IS
  'Plan de la box : coach, coach_plus ou box (#482). Écrit par le serveur seulement. Une box sans ligne est en box. Droits : internal.plan_droits.';

-- ── 2. Le plan d'une box ─────────────────────────────────────────────────────
CREATE FUNCTION internal.plan_de_box(p_box_id uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT coalesce((SELECT s.plan FROM public.box_subscriptions s WHERE s.box_id = p_box_id), 'box');
$function$;

-- ── 3. Les droits d'un plan ──────────────────────────────────────────────────
-- max_athletes / max_coachs NULL = illimité. max_coachs compte le gérant
-- principal (boxes.owner_id) : 1 en coach = aucun coach ajouté, 3 en
-- coach_plus = 2 coachs ajoutés.
CREATE FUNCTION internal.plan_droits(p_plan text)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  RETURN CASE p_plan
    WHEN 'coach' THEN jsonb_build_object(
      'max_athletes', 30, 'max_coachs', 1, 'cogerants', false,
      'formules', '[]'::jsonb, 'comptoir', false,
      'formats_tournoi', '[]'::jsonb, 'annuaire', false, 'codes_promo', false)
    WHEN 'coach_plus' THEN jsonb_build_object(
      'max_athletes', 70, 'max_coachs', 3, 'cogerants', false,
      'formules', '["subscription"]'::jsonb, 'comptoir', false,
      'formats_tournoi', '["simple"]'::jsonb, 'annuaire', true, 'codes_promo', false)
    WHEN 'box' THEN jsonb_build_object(
      'max_athletes', NULL, 'max_coachs', NULL, 'cogerants', true,
      'formules', '["subscription","drop_in","pack","trial"]'::jsonb, 'comptoir', true,
      'formats_tournoi', '["simple","bracket","swiss","league_div"]'::jsonb, 'annuaire', true, 'codes_promo', true)
  END;
END;
$function$;

-- ── 4. Comptages ─────────────────────────────────────────────────────────────
CREATE FUNCTION internal.athletes_actifs(p_box_id uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT count(*)::integer FROM public.box_members bm
   WHERE bm.box_id = p_box_id AND bm.role = 'member' AND bm.status = 'active'
     AND NOT EXISTS (SELECT 1 FROM internal.demo_accounts d WHERE d.user_id = bm.member_id);
$function$;

CREATE FUNCTION internal.coachs_actifs(p_box_id uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  -- Le gérant principal compte pour un coach ; sa propre ligne n'est pas
  -- comptée deux fois.
  SELECT (count(bm.id) + CASE WHEN b.owner_id IS NULL THEN 0 ELSE 1 END)::integer
    FROM public.boxes b
    LEFT JOIN public.box_members bm
      ON bm.box_id = b.id AND bm.role = 'coach' AND bm.status = 'active'
     AND bm.member_id IS DISTINCT FROM b.owner_id
   WHERE b.id = p_box_id
   GROUP BY b.owner_id;
$function$;

-- ── 5. Le refus ──────────────────────────────────────────────────────────────
-- NULL si le plan de la box permet le geste, sinon le refus en jsonb.
-- Contextes : athlete, coach, cogerant, formule (p_valeur = plan_type),
-- comptoir, tournoi (p_valeur = format), code_promo, annuaire.
-- Pour athlete et coach, l'usage est compté SANS la ligne en cours d'écriture
-- (déclencheur BEFORE) : le refus vient quand l'usage atteint déjà la limite.
CREATE FUNCTION internal.refus_plan(p_box_id uuid, p_contexte text, p_valeur text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_plan    text := internal.plan_de_box(p_box_id);
  v_droits  jsonb := internal.plan_droits(v_plan);
  v_limite  integer;
  v_usage   integer;
  v_requis  text;
  v_message text;
BEGIN
  IF v_plan = 'box' THEN
    RETURN NULL;
  END IF;
  CASE p_contexte
    WHEN 'athlete' THEN
      v_limite := (v_droits->>'max_athletes')::integer;
      v_usage := internal.athletes_actifs(p_box_id);
      IF v_limite IS NULL OR v_usage < v_limite THEN RETURN NULL; END IF;
      v_requis := CASE WHEN v_usage < (internal.plan_droits('coach_plus')->>'max_athletes')::integer THEN 'coach_plus' ELSE 'box' END;
      v_message := format('ta box compte déjà %s athlètes actifs, la limite de ton plan.', v_usage);
    WHEN 'coach' THEN
      v_limite := (v_droits->>'max_coachs')::integer;
      v_usage := internal.coachs_actifs(p_box_id);
      IF v_limite IS NULL OR v_usage < v_limite THEN RETURN NULL; END IF;
      v_requis := CASE WHEN v_usage < (internal.plan_droits('coach_plus')->>'max_coachs')::integer THEN 'coach_plus' ELSE 'box' END;
      v_message := format('ta box compte déjà %s coach(s), gérant compris, la limite de ton plan.', v_usage);
    WHEN 'cogerant' THEN
      IF (v_droits->>'cogerants')::boolean THEN RETURN NULL; END IF;
      v_requis := 'box';
      v_message := 'les co-gérants sont réservés au plan Box.';
    WHEN 'formule' THEN
      IF v_droits->'formules' ? p_valeur THEN RETURN NULL; END IF;
      v_requis := CASE WHEN internal.plan_droits('coach_plus')->'formules' ? p_valeur THEN 'coach_plus' ELSE 'box' END;
      v_message := CASE WHEN p_valeur = 'subscription'
                        THEN 'les formules d''abonnement demandent le plan Coach+ ou Box.'
                        ELSE 'les formules Drop-in, Carnet et Essai sont réservées au plan Box.' END;
    WHEN 'comptoir' THEN
      IF (v_droits->>'comptoir')::boolean THEN RETURN NULL; END IF;
      v_requis := 'box';
      v_message := 'les ventes au comptoir sont réservées au plan Box.';
    WHEN 'tournoi' THEN
      IF v_droits->'formats_tournoi' ? p_valeur THEN RETURN NULL; END IF;
      v_requis := CASE WHEN internal.plan_droits('coach_plus')->'formats_tournoi' ? p_valeur THEN 'coach_plus' ELSE 'box' END;
      v_message := CASE WHEN v_requis = 'coach_plus'
                        THEN 'les tournois demandent le plan Coach+ ou Box.'
                        ELSE 'ce format de tournoi est réservé au plan Box.' END;
    WHEN 'code_promo' THEN
      IF (v_droits->>'codes_promo')::boolean THEN RETURN NULL; END IF;
      v_requis := 'box';
      v_message := 'les codes promo sont réservés au plan Box.';
    WHEN 'annuaire' THEN
      IF (v_droits->>'annuaire')::boolean THEN RETURN NULL; END IF;
      v_requis := 'coach_plus';
      v_message := 'l''annuaire AthleX demande le plan Coach+ ou Box.';
    ELSE
      RAISE EXCEPTION 'PLAN_CONTEXTE_INCONNU: %', p_contexte;
  END CASE;
  RETURN jsonb_build_object(
    'code', 'PLAN_LIMITE', 'contexte', p_contexte, 'valeur', p_valeur,
    'plan', v_plan, 'plan_requis', v_requis, 'limite', v_limite, 'usage', v_usage,
    'message', 'Plan ' || CASE v_plan WHEN 'coach' THEN 'Coach' ELSE 'Coach+' END || ' : ' || v_message);
END;
$function$;

CREATE FUNCTION internal.lever_refus_plan(p_refus jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  RAISE EXCEPTION '%', 'PLAN_LIMITE: ' || (p_refus->>'message')
    USING ERRCODE = 'check_violation', DETAIL = p_refus::text, HINT = p_refus->>'plan_requis';
END;
$function$;

-- ── 6. Lecture pour le Manager ───────────────────────────────────────────────
-- Gérant, co-gérant et coach de la box (is_box_staff), personne d'autre.
CREATE FUNCTION public.get_box_plan_droits(p_box_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_plan text;
BEGIN
  IF p_box_id IS NULL OR NOT public.is_box_staff(p_box_id) THEN
    RAISE EXCEPTION 'FORBIDDEN: vous ne faites pas partie de l''équipe de cette box'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_plan := internal.plan_de_box(p_box_id);
  RETURN jsonb_build_object(
    'plan', v_plan,
    'droits', internal.plan_droits(v_plan),
    'usage', jsonb_build_object(
      'athletes', internal.athletes_actifs(p_box_id),
      'coachs', internal.coachs_actifs(p_box_id)));
END;
$function$;

-- ── 7a/7b. box_members : athlètes, coachs, co-gérants ────────────────────────
-- Journal des dépassements tolérés : fermé (RLS sans règle, aucun droit
-- client ; schéma internal sans USAGE pour anon ni authenticated).
CREATE TABLE internal.plan_depassements (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  box_id     uuid NOT NULL,
  member_id  uuid NOT NULL,
  plan       text NOT NULL,
  limite     integer NOT NULL,
  usage      integer NOT NULL,
  contexte   text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE internal.plan_depassements ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE internal.plan_depassements FROM PUBLIC, anon, authenticated;
COMMENT ON TABLE internal.plan_depassements IS
  'Athlètes acceptés au-delà de la limite du plan parce qu''ils avaient déjà payé (public.ecrire_adhesion_toleree, #482).';

-- Une ligne qui DEVIENT athlète actif, coach actif ou co-gérant prend une
-- place ; une ligne déjà dans cet état (rejeu du webhook, de
-- claim_pending_entitlements, réécriture) n'est jamais refusée. Le gérant
-- principal (boxes.owner_id) garde sa ligne `owner` en tout plan.
CREATE FUNCTION internal.garder_plan_membre()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_meme_box boolean := TG_OP = 'UPDATE' AND OLD.box_id = NEW.box_id;
  v_refus    jsonb;
  v_contexte text;
  v_tolere   text;
BEGIN
  IF NEW.status IS DISTINCT FROM 'active' OR internal.plan_de_box(NEW.box_id) = 'box' THEN
    RETURN NEW;
  END IF;

  IF NEW.role = 'member' THEN
    IF v_meme_box AND OLD.role = 'member' AND OLD.status = 'active' THEN RETURN NEW; END IF;
    IF EXISTS (SELECT 1 FROM internal.demo_accounts d WHERE d.user_id = NEW.member_id) THEN RETURN NEW; END IF;
    v_contexte := 'athlete';
  ELSIF NEW.role = 'coach' THEN
    IF v_meme_box AND OLD.role = 'coach' AND OLD.status = 'active' THEN RETURN NEW; END IF;
    v_contexte := 'coach';
  ELSIF NEW.role = 'owner' THEN
    IF v_meme_box AND OLD.role = 'owner' AND OLD.status = 'active' THEN RETURN NEW; END IF;
    IF EXISTS (SELECT 1 FROM public.boxes b WHERE b.id = NEW.box_id AND b.owner_id = NEW.member_id) THEN RETURN NEW; END IF;
    v_contexte := 'cogerant';
  ELSE
    RETURN NEW;
  END IF;

  -- Deux adhésions simultanées à la dernière place : la seconde attend la
  -- première, puis compte avec elle.
  IF v_contexte IN ('athlete', 'coach') THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('plan_box:' || NEW.box_id::text, 0));
  END IF;

  v_refus := internal.refus_plan(NEW.box_id, v_contexte);
  IF v_refus IS NULL THEN
    RETURN NEW;
  END IF;

  -- Tolérance « déjà payé » : posée par public.ecrire_adhesion_toleree pour
  -- cette box, jamais pour un rôle client.
  v_tolere := current_setting('athlex.plan_tolerance', true);
  IF v_contexte = 'athlete' AND v_tolere = NEW.box_id::text
     AND coalesce(auth.role(), '') NOT IN ('authenticated', 'anon') THEN
    INSERT INTO internal.plan_depassements (box_id, member_id, plan, limite, usage, contexte)
    VALUES (NEW.box_id, NEW.member_id, v_refus->>'plan', (v_refus->>'limite')::integer,
            (v_refus->>'usage')::integer, coalesce(nullif(current_setting('athlex.plan_tolerance_contexte', true), ''), 'paiement'));
    RETURN NEW;
  END IF;

  PERFORM internal.lever_refus_plan(v_refus);
  RETURN NULL;
END;
$function$;

CREATE TRIGGER trg_box_members_plan
  BEFORE INSERT OR UPDATE OF status, role, box_id ON public.box_members
  FOR EACH ROW EXECUTE FUNCTION internal.garder_plan_membre();

-- Écriture d'un athlète qui a DÉJÀ payé (webhook Connect, lot 5) : la limite
-- du plan est tolérée et le dépassement journalisé. service_role seul.
-- p_ligne : colonnes de box_members à écrire (hors id, box_id, member_id) ;
-- crée la ligne (box_id, member_id) ou met à jour celle qui existe.
CREATE FUNCTION public.ecrire_adhesion_toleree(p_box_id uuid, p_member_id uuid, p_ligne jsonb,
                                               p_contexte text DEFAULT 'paiement')
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_cles  text[];
  v_hors  text[];
  v_cols  text;
  v_id    uuid;
BEGIN
  IF p_box_id IS NULL OR p_member_id IS NULL OR jsonb_typeof(coalesce(p_ligne, '{}'::jsonb)) <> 'object' THEN
    RAISE EXCEPTION 'ADHESION_TOLEREE_INVALIDE: box, membre et colonnes (objet) attendus' USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce(p_ligne->>'role', 'member') <> 'member' THEN
    RAISE EXCEPTION 'ADHESION_TOLEREE_INVALIDE: la tolérance ne vaut que pour un athlète' USING ERRCODE = 'check_violation';
  END IF;
  SELECT coalesce(array_agg(k ORDER BY k), '{}') INTO v_cles FROM jsonb_object_keys(coalesce(p_ligne, '{}'::jsonb)) k;
  SELECT array_agg(k) INTO v_hors FROM unnest(v_cles) k
   WHERE k IN ('id', 'box_id', 'member_id')
      OR NOT EXISTS (SELECT 1 FROM information_schema.columns c
                      WHERE c.table_schema = 'public' AND c.table_name = 'box_members' AND c.column_name = k);
  IF v_hors IS NOT NULL THEN
    RAISE EXCEPTION 'ADHESION_TOLEREE_INVALIDE: colonnes refusées : %', array_to_string(v_hors, ', ') USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('athlex.plan_tolerance', p_box_id::text, true);
  PERFORM set_config('athlex.plan_tolerance_contexte', coalesce(nullif(btrim(p_contexte), ''), 'paiement'), true);

  IF EXISTS (SELECT 1 FROM public.box_members WHERE box_id = p_box_id AND member_id = p_member_id) THEN
    IF cardinality(v_cles) > 0 THEN
      SELECT string_agg(format('%1$I = r.%1$I', k), ', ') INTO v_cols FROM unnest(v_cles) k;
      EXECUTE format('UPDATE public.box_members bm SET %s FROM jsonb_populate_record(NULL::public.box_members, $1) r
                       WHERE bm.box_id = $2 AND bm.member_id = $3', v_cols)
        USING p_ligne, p_box_id, p_member_id;
    END IF;
    SELECT id INTO v_id FROM public.box_members WHERE box_id = p_box_id AND member_id = p_member_id;
  ELSE
    SELECT string_agg(format('%I', k), ', ') INTO v_cols FROM unnest(v_cles) k;
    EXECUTE format('INSERT INTO public.box_members (box_id, member_id%1$s) SELECT $2, $3%2$s
                      FROM jsonb_populate_record(NULL::public.box_members, $1) r RETURNING id',
                   CASE WHEN v_cols IS NULL THEN '' ELSE ', ' || v_cols END,
                   CASE WHEN v_cols IS NULL THEN '' ELSE ', ' || (SELECT string_agg(format('r.%I', k), ', ') FROM unnest(v_cles) k) END)
      INTO v_id USING p_ligne, p_box_id, p_member_id;
  END IF;

  PERFORM set_config('athlex.plan_tolerance', '', true);
  PERFORM set_config('athlex.plan_tolerance_contexte', '', true);
  RETURN v_id;
END;
$function$;

-- ── 7c. Invitations ──────────────────────────────────────────────────────────
-- Box pleine : aucune invitation. Mode « à régler à la box » d'une formule
-- payante, ou déjà encaissée : comptoir, plan Box seulement.
CREATE FUNCTION internal.garder_plan_invitation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_refus jsonb;
BEGIN
  IF internal.plan_de_box(NEW.box_id) = 'box' THEN
    RETURN NEW;
  END IF;
  v_refus := internal.refus_plan(NEW.box_id, 'athlete');
  IF v_refus IS NULL AND NEW.payment_mode = 'box'
     AND (NEW.cash_collected OR EXISTS (SELECT 1 FROM public.membership_plans mp
                                         WHERE mp.id = NEW.plan_id AND mp.price_cents > 0)) THEN
    v_refus := internal.refus_plan(NEW.box_id, 'comptoir');
  END IF;
  IF v_refus IS NOT NULL THEN
    PERFORM internal.lever_refus_plan(v_refus);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_box_invitations_plan
  BEFORE INSERT ON public.box_invitations
  FOR EACH ROW EXECUTE FUNCTION internal.garder_plan_invitation();

-- ── 7d. Comptoir ─────────────────────────────────────────────────────────────
CREATE FUNCTION internal.garder_plan_comptoir()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_refus jsonb := internal.refus_plan(NEW.box_id, 'comptoir');
BEGIN
  IF v_refus IS NOT NULL THEN
    PERFORM internal.lever_refus_plan(v_refus);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_box_cash_payments_plan
  BEFORE INSERT ON public.box_cash_payments
  FOR EACH ROW EXECUTE FUNCTION internal.garder_plan_comptoir();

-- ── 7e. Formules ─────────────────────────────────────────────────────────────
-- Une formule active doit être d'un type permis. Désactiver reste toujours
-- possible ; une formule déjà active du même type réécrite passe.
CREATE FUNCTION internal.garder_plan_formule()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_refus jsonb;
BEGIN
  IF NOT NEW.is_active THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.is_active AND OLD.plan_type = NEW.plan_type AND OLD.box_id = NEW.box_id THEN
    RETURN NEW;
  END IF;
  v_refus := internal.refus_plan(NEW.box_id, 'formule', NEW.plan_type);
  IF v_refus IS NOT NULL THEN
    PERFORM internal.lever_refus_plan(v_refus);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_membership_plans_plan
  BEFORE INSERT OR UPDATE OF plan_type, is_active, box_id ON public.membership_plans
  FOR EACH ROW EXECUTE FUNCTION internal.garder_plan_formule();

-- ── 7f. Tournois ─────────────────────────────────────────────────────────────
-- Format permis par le plan. Les tournois sans box (plateforme) ne sont pas
-- concernés ; allowed_tournament_formats n'est pas touché (Backlog).
CREATE FUNCTION internal.garder_plan_tournoi()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_refus jsonb;
BEGIN
  IF NEW.box_id IS NULL THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.format = NEW.format AND OLD.box_id IS NOT DISTINCT FROM NEW.box_id THEN
    RETURN NEW;
  END IF;
  v_refus := internal.refus_plan(NEW.box_id, 'tournoi', NEW.format);
  IF v_refus IS NOT NULL THEN
    PERFORM internal.lever_refus_plan(v_refus);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_tournaments_plan
  BEFORE INSERT OR UPDATE OF format, box_id ON public.tournaments
  FOR EACH ROW EXECUTE FUNCTION internal.garder_plan_tournoi();

-- ── 7g. Codes promo ──────────────────────────────────────────────────────────
CREATE FUNCTION internal.garder_plan_code_promo()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_refus jsonb := internal.refus_plan(NEW.box_id, 'code_promo');
BEGIN
  IF v_refus IS NOT NULL THEN
    PERFORM internal.lever_refus_plan(v_refus);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_membership_promo_codes_plan
  BEFORE INSERT ON public.membership_promo_codes
  FOR EACH ROW EXECUTE FUNCTION internal.garder_plan_code_promo();

-- ── 7h. Annuaire ─────────────────────────────────────────────────────────────
-- is_listed suit le plan quand il change (false en coach, true sinon). À la
-- création d'une ligne, seul un plan coach agit : une ligne `box` (défaut,
-- création de box, checkout) ne touche rien.
CREATE FUNCTION internal.suivre_plan_annuaire()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  UPDATE public.boxes SET is_listed = (NEW.plan <> 'coach')
   WHERE id = NEW.box_id AND is_listed IS DISTINCT FROM (NEW.plan <> 'coach');
  RETURN NULL;
END;
$function$;

CREATE TRIGGER trg_box_subscriptions_plan_annuaire_insert
  AFTER INSERT ON public.box_subscriptions
  FOR EACH ROW WHEN (NEW.plan = 'coach')
  EXECUTE FUNCTION internal.suivre_plan_annuaire();
CREATE TRIGGER trg_box_subscriptions_plan_annuaire
  AFTER UPDATE OF plan ON public.box_subscriptions
  FOR EACH ROW WHEN (OLD.plan IS DISTINCT FROM NEW.plan)
  EXECUTE FUNCTION internal.suivre_plan_annuaire();

-- is_listed n'est plus modifiable par anon / authenticated (la règle de
-- colonne ne suffit pas : authenticated a UPDATE sur boxes). Même modèle que
-- internal.garder_reglage_comptoir_box.
CREATE FUNCTION internal.garder_annuaire_box()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    RETURN NEW;
  END IF;
  IF (TG_OP = 'INSERT' AND NEW.is_listed IS DISTINCT FROM true)
     OR (TG_OP = 'UPDATE' AND NEW.is_listed IS DISTINCT FROM OLD.is_listed) THEN
    RAISE EXCEPTION 'BOX_ANNUAIRE_RESERVE: la présence dans l''annuaire suit le plan de la box ; elle n''est jamais écrite depuis le navigateur ou l''app.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_boxes_garde_annuaire
  BEFORE INSERT OR UPDATE OF is_listed ON public.boxes
  FOR EACH ROW EXECUTE FUNCTION internal.garder_annuaire_box();

-- ── Droits ───────────────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION internal.plan_de_box(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.plan_droits(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.athletes_actifs(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.coachs_actifs(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.refus_plan(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.lever_refus_plan(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_plan_membre() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_plan_invitation() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_plan_comptoir() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_plan_formule() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_plan_tournoi() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_plan_code_promo() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.suivre_plan_annuaire() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION internal.garder_annuaire_box() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.get_box_plan_droits(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_box_plan_droits(uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.ecrire_adhesion_toleree(uuid, uuid, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.ecrire_adhesion_toleree(uuid, uuid, jsonb, text) TO service_role;

-- ── Contrôle après écriture ──────────────────────────────────────────────────
DO $apres$
BEGIN
  IF EXISTS (SELECT 1 FROM public.box_subscriptions WHERE plan <> 'box') THEN
    RAISE EXCEPTION 'PLANS_OFFRES_CONTROLE: une ligne n''est pas en box';
  END IF;
  IF has_function_privilege('authenticated', 'public.ecrire_adhesion_toleree(uuid, uuid, jsonb, text)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.get_box_plan_droits(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.get_box_plan_droits(uuid)', 'EXECUTE')
     OR has_table_privilege('authenticated', 'internal.plan_depassements', 'SELECT') THEN
    RAISE EXCEPTION 'PLANS_OFFRES_CONTROLE: droits inattendus';
  END IF;
END $apres$;

COMMIT;
