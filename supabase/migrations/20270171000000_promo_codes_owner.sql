-- ═════════════════════════════════════════════════════════════════════════════
-- Codes promo réservés au gérant et au co-gérant (règle « argent = owner »)
-- (nbstyle69/AthleX-Manager#482, PR à part)
--
-- Appliquée en prod : OUI, le 02/12/2026 à 11:10 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert de
-- Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-02/athlex-prod-public-internal-20261202T111030Z.dump,
-- sha256 09bd6a7cf3249fe195d8023e04e36cc5023be98e481d76111867620a39fc9ab2
-- vérifié après aller-retour, 143 TABLE DATA, 519 ACL, 349 POLICY ; recontrôle
-- juste avant identique au précontrôle (règle, empreinte, droits de table,
-- déclencheur, 0 code, 0 coach actif) ; résultat : une seule règle, empreinte
-- 1c09aa47e099f36f4cc569a4ea63cb04, droits de table et déclencheur inchangés,
-- les 347 autres règles de public identiques avant/après (empreinte), audit
-- grants-prod 49/49 ; test réel en transaction annulée (coach fictif : lecture
-- vide, INSERT refusé 42501, UPDATE et DELETE sans effet ; co-gérant fictif et
-- clé serveur acceptés), sans trace.
--
-- Constat : la seule règle RLS de membership_promo_codes, promo_codes_staff_all
-- (toutes commandes, TO authenticated, USING / WITH CHECK is_box_staff(box_id)),
-- laissait un coach lire, créer, modifier et supprimer un code promo en direct,
-- alors que les routes du Manager exigent is_box_owner_admin.
--
-- Définition de prod relevée le 02/12/2026 (lecture seule), identique au dépôt
-- (baseline:10261) : empreinte 9d35004d719e767e37872cd1cdf8a4bb, calculée avec le
-- search_path de la prod ("$user", public, extensions) sur
-- nom | commande | permissive | rôles | USING | WITH CHECK.
--
-- Lecture : aucun écran ne lit cette table avec le rôle du client. Le Manager
-- passe par ses routes /api/promo-codes (service_role, garde isBoxOwnerAdmin)
-- et par l'audit de suppression d'une box (service_role) ; l'app ne la lit pas.
-- Un coach n'a besoin d'aucune lecture : elle est fermée avec l'écriture.
--
-- Remplacement, règle par règle :
--   - promo_codes_staff_all   (ALL, authenticated, is_box_staff)       : retirée ;
--   + promo_codes_owner_admin_all (ALL, authenticated, is_box_owner_admin) : posée.
-- Gérant principal et co-gérant actif (et admin plateforme, comme dans toutes
-- les règles d'argent) gardent tout ; coach, athlète, étranger : rien.
-- Droits de table, service_role (routes du Manager) et le déclencheur
-- trg_membership_promo_codes_plan (20270168) : inchangés.
--
-- Retour arrière : supabase/retours/20270171000000_promo_codes_owner.sql (remet
-- la règle de prod à l'identique). Contrôlée par supabase/tests/promo_codes_owner.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle : la règle de prod, à l'identique, et rien d'autre ────────
DO $avant$
DECLARE
  v_empreinte text;
  v_n         int;
BEGIN
  PERFORM set_config('search_path', '"$user", public, extensions', true);
  SELECT count(*), md5(string_agg(concat_ws('|', polname, polcmd, polpermissive,
           (SELECT string_agg(CASE WHEN r = 0 THEN 'public' ELSE pg_get_userbyid(r) END, ',' ORDER BY 1) FROM unnest(polroles) r),
           pg_get_expr(polqual, polrelid), pg_get_expr(polwithcheck, polrelid)), E'\n' ORDER BY polname))
    INTO v_n, v_empreinte
    FROM pg_policy WHERE polrelid = 'public.membership_promo_codes'::regclass;
  IF v_n <> 1 OR v_empreinte IS DISTINCT FROM '9d35004d719e767e37872cd1cdf8a4bb' THEN
    RAISE EXCEPTION 'PROMO_OWNER_PRECONTROLE: règles de membership_promo_codes inattendues (% règle(s), empreinte %)', v_n, v_empreinte;
  END IF;
  IF to_regprocedure('public.is_box_owner_admin(uuid)') IS NULL THEN
    RAISE EXCEPTION 'PROMO_OWNER_PRECONTROLE: is_box_owner_admin absente';
  END IF;
END $avant$;

-- ── 1. La règle ──────────────────────────────────────────────────────────────
DROP POLICY promo_codes_staff_all ON public.membership_promo_codes;

CREATE POLICY promo_codes_owner_admin_all ON public.membership_promo_codes
  TO authenticated
  USING (public.is_box_owner_admin(box_id))
  WITH CHECK (public.is_box_owner_admin(box_id));

-- ── 2. Contrôle après écriture ───────────────────────────────────────────────
DO $apres$
DECLARE
  v_n int;
BEGIN
  PERFORM set_config('search_path', '"$user", public, extensions', true);
  SELECT count(*) INTO v_n FROM pg_policy
   WHERE polrelid = 'public.membership_promo_codes'::regclass;
  IF v_n <> 1 OR NOT EXISTS (
       SELECT 1 FROM pg_policy
        WHERE polrelid = 'public.membership_promo_codes'::regclass
          AND polname = 'promo_codes_owner_admin_all' AND polcmd = '*' AND polpermissive
          AND polroles = ARRAY['authenticated'::regrole::oid]
          AND pg_get_expr(polqual, polrelid) = 'is_box_owner_admin(box_id)'
          AND pg_get_expr(polwithcheck, polrelid) = 'is_box_owner_admin(box_id)') THEN
    RAISE EXCEPTION 'PROMO_OWNER_CONTROLE: règle posée inattendue';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_membership_promo_codes_plan' AND tgenabled = 'O') THEN
    RAISE EXCEPTION 'PROMO_OWNER_CONTROLE: trg_membership_promo_codes_plan absent ou inactif';
  END IF;
END $apres$;

COMMIT;
