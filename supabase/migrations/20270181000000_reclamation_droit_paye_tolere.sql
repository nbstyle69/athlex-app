-- ═════════════════════════════════════════════════════════════════════════════
-- Réclamation d'un droit déjà payé tolérante à la limite du plan
-- (nbstyle69/athlex-app#664, suite de nbstyle69/AthleX-Manager#482)
--
-- Appliquée en prod : OUI, le 21/12/2026 à 16:58:58 heure de Paris (15:58:58 UTC),
-- sur feu vert de Nab, en une transaction (psql -X, ON_ERROR_STOP, BEGIN/COMMIT
-- du fichier, PGCLIENTENCODING=UTF8), ce fichier seul ; dump d'avant
-- db-dumps/2026-12-21/athlex-prod-public-internal-20261221T155803Z.dump
-- (sha256 257c943b460be8a4d1e3ba0d970202c9fd52f66e04eb11012cdacb8da021c499,
-- aller-retour vérifié, 147 TABLE DATA / 546 ACL / 350 POLICY) ; précontrôle en
-- lecture seule conforme (a2ab681e…, 3f32a9b1…), garde d'après c7674c56…, droits
-- EXECUTE inchangés, audit des droits 51/51 ; test réel en transaction annulée
-- (box coach à 30, compte créé, adhésion active, dépassement « reclamation »
-- journalisé), sans trace.
--
-- Constat : un acheteur qui paie sans compte, puis crée son compte quand la
-- box est pleine (plan coach ou coach_plus), passe par
-- `public.claim_pending_entitlements`, qui écrivait l'adhésion par un INSERT
-- ou un UPDATE ordinaire de box_members : `trg_box_members_plan` le refusait
-- (PLAN_LIMITE), et comme la réclamation part du déclencheur AFTER INSERT de
-- public.profiles, c'est la création du profil entière qui échouait.
--
-- Règle validée : un athlète qui a payé n'est jamais laissé sans accès. La
-- branche « membership » de la réclamation passe désormais par le même chemin
-- toléré que le webhook Connect, `public.ecrire_adhesion_toleree` : sous la
-- limite, écriture ordinaire ; au-delà, adhésion acceptée et dépassement
-- journalisé dans `internal.plan_depassements` (contexte « reclamation »).
-- Mêmes colonnes écrites qu'avant ; rôle « member » par défaut à l'insertion,
-- rôle d'une ligne existante inchangé (comme l'UPDATE d'avant).
--
-- Rien d'autre : branches credit et program, archivage, droits EXECUTE
-- (CREATE OR REPLACE les garde), ecrire_adhesion_toleree et les gardes du plan
-- inchangés. La tolérance reste refusée sous un rôle client (authenticated,
-- anon), par la garde existante.
--
-- Définitions de prod relevées le 21/12/2026 en lecture seule (md5 de
-- pg_get_functiondef calculé par la base) :
--   public.claim_pending_entitlements(uuid, text)               a2ab681ef8d8f0af5c19bd77b327afd4
--   public.ecrire_adhesion_toleree(uuid, uuid, jsonb, text)     3f32a9b11bacf0b89eb2f0bce7e534e1
--
-- Contrôlée par supabase/tests/reclamation_droit_paye_tolere.sql.
-- Retour arrière : supabase/retours/20270181000000_reclamation_droit_paye_tolere.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

DO $garde$
DECLARE
  v_claim   text := md5(pg_get_functiondef('public.claim_pending_entitlements(uuid, text)'::regprocedure));
  v_toleree text := md5(pg_get_functiondef('public.ecrire_adhesion_toleree(uuid, uuid, jsonb, text)'::regprocedure));
BEGIN
  IF v_claim <> 'a2ab681ef8d8f0af5c19bd77b327afd4' THEN
    RAISE EXCEPTION 'RECLAMATION_TOLEREE_PRECONTROLE: définition de claim_pending_entitlements inattendue (md5 %) : rien n''est écrit', v_claim;
  END IF;
  IF v_toleree <> '3f32a9b11bacf0b89eb2f0bce7e534e1' THEN
    RAISE EXCEPTION 'RECLAMATION_TOLEREE_PRECONTROLE: définition de ecrire_adhesion_toleree inattendue (md5 %) : rien n''est écrit', v_toleree;
  END IF;
END $garde$;

CREATE OR REPLACE FUNCTION public.claim_pending_entitlements(p_user_id uuid, p_email text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  r public.pending_entitlements;
  v_claimed integer := 0;
  v_box uuid;
BEGIN
  IF p_user_id IS NULL OR p_email IS NULL OR btrim(p_email) = '' THEN
    RETURN 0;
  END IF;

  FOR r IN
    SELECT * FROM public.pending_entitlements
    WHERE email = lower(btrim(p_email))
      AND claimed_at IS NULL
    ORDER BY created_at
    FOR UPDATE
  LOOP
    -- Box archivée ou en archivage programmé (migration 20270127) : le droit,
    -- déjà payé, reste en attente ; les droits des autres boxs sont réclamés.
    v_box := CASE WHEN r.kind = 'program'
                  THEN (SELECT box_id FROM public.programs WHERE id = (r.payload->>'program_id')::uuid)
                  ELSE (r.payload->>'box_id')::uuid END;
    IF internal.refus_entree_box(v_box, 'achat') IS NOT NULL THEN
      CONTINUE;
    END IF;

    IF r.kind = 'membership' THEN
      -- Droit déjà payé (#664) : même chemin que le webhook Connect
      -- (public.ecrire_adhesion_toleree). Sous la limite du plan, écriture
      -- ordinaire ; box pleine, l'adhésion est acceptée et le dépassement
      -- journalisé dans internal.plan_depassements (contexte « reclamation »).
      -- Mêmes colonnes qu'avant ; à l'insertion, le rôle vaut « member » par
      -- défaut, et une ligne existante garde le sien.
      PERFORM public.ecrire_adhesion_toleree(
        (r.payload->>'box_id')::uuid, p_user_id,
        jsonb_build_object(
          'plan_id', (r.payload->>'plan_id')::uuid,
          'status', 'active',
          'subscription_status', 'active',
          'stripe_subscription_id', r.payload->>'stripe_subscription_id',
          'stripe_checkout_session_id', r.stripe_checkout_session_id,
          'subscription_current_period_end', (r.payload->>'subscription_current_period_end')::timestamptz,
          'amount_cents', (r.payload->>'amount_cents')::integer,
          'platform_fee_cents', (r.payload->>'platform_fee_cents')::integer,
          'commitment_end_date', (r.payload->>'commitment_end_date')::timestamptz,
          'payment_method_type', r.payload->>'payment_method_type',
          'billing_day', r.billing_day),
        'reclamation');

    ELSIF r.kind = 'credit' THEN
      -- La validité court à partir de la réclamation : des séances prépayées
      -- ne doivent pas expirer pendant que l'acheteur n'a pas encore de compte.
      INSERT INTO public.member_class_credits (
        box_id, member_id, plan_id, credits_total, credits_used,
        expires_at, status, stripe_checkout_session_id, stripe_payment_intent
      ) VALUES (
        (r.payload->>'box_id')::uuid, p_user_id,
        NULLIF(r.payload->>'plan_id', '')::uuid,
        (r.payload->>'credits')::integer, 0,
        now() + make_interval(days => (r.payload->>'validity_days')::integer),
        'active', r.stripe_checkout_session_id, r.payload->>'stripe_payment_intent'
      )
      -- Index unique PARTIEL en prod (uq_member_class_credits_session) :
      -- l'inférence exige de répéter son prédicat.
      ON CONFLICT (stripe_checkout_session_id)
        WHERE stripe_checkout_session_id IS NOT NULL DO NOTHING;

    ELSIF r.kind = 'program' THEN
      INSERT INTO public.program_members (
        program_id, user_id, start_date, amount_cents, platform_fee_cents,
        status, stripe_checkout_session_id, stripe_subscription_id, stripe_payment_intent
      ) VALUES (
        (r.payload->>'program_id')::uuid, p_user_id, NULL,
        (r.payload->>'amount_cents')::integer,
        (r.payload->>'platform_fee_cents')::integer,
        'active', r.stripe_checkout_session_id,
        r.payload->>'stripe_subscription_id', r.payload->>'stripe_payment_intent'
      )
      ON CONFLICT (program_id, user_id) DO UPDATE SET
        status = 'active',
        stripe_checkout_session_id = EXCLUDED.stripe_checkout_session_id,
        stripe_subscription_id = EXCLUDED.stripe_subscription_id,
        stripe_payment_intent = EXCLUDED.stripe_payment_intent;
    END IF;

    UPDATE public.pending_entitlements
    SET claimed_at = now(), claimed_by = p_user_id
    WHERE id = r.id;
    v_claimed := v_claimed + 1;
  END LOOP;

  RETURN v_claimed;
END;
$function$

;

DO $apres$
DECLARE
  v_claim text := md5(pg_get_functiondef('public.claim_pending_entitlements(uuid, text)'::regprocedure));
BEGIN
  IF v_claim <> 'c7674c56320d34ac36b6e816dfbd3431' THEN
    RAISE EXCEPTION 'RECLAMATION_TOLEREE_APRES: définition de claim_pending_entitlements inattendue (md5 %)', v_claim;
  END IF;
END $apres$;

COMMIT;
