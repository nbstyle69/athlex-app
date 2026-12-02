-- ═════════════════════════════════════════════════════════════════════════════
-- Connexion unique au site : destination après connexion
-- (nbstyle69/AthleX-Manager#483, lot 3)
--
-- Appliquée en prod : OUI, le 02/12/2026 à 09:47 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert de
-- Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-02/athlex-prod-public-internal-20261202T094702Z.dump,
-- sha256 0becf835f551650530d06f36b4d765c4c4213ac27b465ab3af2350ff43615604
-- vérifié après aller-retour, 143 TABLE DATA, 518 ACL, 349 POLICY ; recontrôle
-- juste avant identique au précontrôle (md5 de get_my_admin_boxes au dépôt,
-- fonction absente, 20270170 libre, destinations 2 admin / 5 manager_owner /
-- 74 compte + 1 démo) ; résultat : fonction posée, corps au md5 du dépôt sans
-- retour chariot, EXECUTE pour authenticated, refusé à anon et PUBLIC,
-- get_my_admin_boxes inchangée, audit grants-prod 49/49 ; test réel en
-- transaction annulée (admin, manager_owner, manager_coach, compte, hints
-- étrangers ignorés, anon refusé), sans trace.
--
-- Objet NOUVEAU seulement : aucune fonction ni règle existante redéfinie,
-- get_my_admin_boxes() comprise.
--
-- public.get_my_destination(p_box_hint uuid DEFAULT NULL)
--   → une seule ligne (destination, box_id, box_role), bornée à auth.uid().
--   Le site ne garde qu'une table destination → chemin.
--
--   a. profiles.role 'super_admin' ou 'admin'  → 'admin', box NULL, même si le
--      compte gère une box ;
--   b. au moins une box où le compte a le titre owner (gérant ou co-gérant
--      actif)                                   → 'manager_owner' ;
--   c. sinon au moins une box où il est coach actif → 'manager_coach' ;
--   d. sinon                                    → 'compte', box NULL.
--
--   Les titres viennent de get_my_admin_boxes(), APPELÉE telle quelle : même
--   source que le Manager (box archivées exclues, owner l'emporte sur coach
--   pour une même box). Aucune règle de titre n'est recopiée ici.
--
--   Box retenue (b et c) : p_box_hint s'il désigne une box du titre retenu,
--   sinon la plus ancienne de ce titre (created_at, puis id). Un hint étranger,
--   archivé ou d'un titre inférieur n'est pas dans la liste : il est ignoré,
--   sans erreur. La box rendue sort toujours de get_my_admin_boxes().
--
--   Pas de colonne de plan : un gérant va au Manager, les menus selon le plan
--   viennent de #482.
--
-- Droits : EXECUTE pour authenticated seulement (ni PUBLIC, ni anon).
--
-- Retour arrière : supabase/retours/20270170000000_destination_connexion.sql.
-- Contrôlée par supabase/tests/destination_connexion.sql.
-- ═════════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 0. Précontrôle ───────────────────────────────────────────────────────────
DO $avant$
BEGIN
  IF to_regprocedure('public.get_my_admin_boxes()') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'get_my_admin_boxes'
          AND p.proargnames @> ARRAY['id', 'created_at', 'my_role']) THEN
    RAISE EXCEPTION 'DESTINATION_PRECONTROLE: get_my_admin_boxes() absente ou sans my_role';
  END IF;
  IF to_regprocedure('public.get_my_destination(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'DESTINATION_PRECONTROLE: get_my_destination existe déjà';
  END IF;
END $avant$;

-- ── 1. La fonction ───────────────────────────────────────────────────────────
CREATE FUNCTION public.get_my_destination(p_box_hint uuid DEFAULT NULL)
 RETURNS TABLE (destination text, box_id uuid, box_role text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_titre text;
BEGIN
  IF EXISTS (SELECT 1 FROM public.profiles p
              WHERE p.id = auth.uid() AND p.role IN ('super_admin', 'admin')) THEN
    RETURN QUERY SELECT 'admin'::text, NULL::uuid, NULL::text;
    RETURN;
  END IF;

  SELECT CASE WHEN bool_or(t.my_role = 'owner') THEN 'owner'
              WHEN bool_or(t.my_role = 'coach') THEN 'coach' END
    INTO v_titre
    FROM public.get_my_admin_boxes() t;

  IF v_titre IS NULL THEN
    RETURN QUERY SELECT 'compte'::text, NULL::uuid, NULL::text;
    RETURN;
  END IF;

  RETURN QUERY
    SELECT CASE v_titre WHEN 'owner' THEN 'manager_owner' ELSE 'manager_coach' END,
           t.id, t.my_role
      FROM public.get_my_admin_boxes() t
     WHERE t.my_role = v_titre
     ORDER BY (t.id = p_box_hint) IS TRUE DESC, t.created_at ASC, t.id ASC
     LIMIT 1;
END;
$function$;

COMMENT ON FUNCTION public.get_my_destination(uuid) IS
  'Destination après connexion du compte courant (#483) : admin, manager_owner, '
  'manager_coach ou compte, et la box retenue. Titres lus dans get_my_admin_boxes().';

-- ── 2. Droits ────────────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION public.get_my_destination(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_destination(uuid) TO authenticated;

-- ── 3. Contrôle après écriture ───────────────────────────────────────────────
DO $apres$
BEGIN
  IF has_function_privilege('anon', 'public.get_my_destination(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.get_my_destination(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'DESTINATION_CONTROLE: droits inattendus';
  END IF;
END $apres$;

NOTIFY pgrst, 'reload schema';

COMMIT;
