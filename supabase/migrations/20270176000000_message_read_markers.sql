-- ═════════════════════════════════════════════════════════════════════════════
-- Dernière lecture des messages de la box, gardée en base (athlex-app #703, PR 1)
--
-- Appliquée en prod : OUI, le 16/12/2026 à 15:54:32 UTC, avec PGCLIENTENCODING=UTF8,
-- en une transaction (psql -X -1, ON_ERROR_STOP), ce fichier seul, sur feu vert
-- écrit de Nab. Dump des schémas public et internal avec droits
-- db-dumps/2026-12-16/athlex-prod-public-internal-20261216T155340Z.dump,
-- sha256 30b6400fb93bc941d1902cdcf46ffbd59b2f298b102e7b4a1cf8cd12b5e6e764
-- relu depuis le bucket, 145 TABLE DATA, 525 ACL, 348 POLICY ; précontrôle en
-- lecture seule : table et fonction absentes, 20270175 présente, 20270177
-- absente, box_members.member_id et boxes.owner_id présentes ; après : RLS
-- active, une règle, authenticated SELECT seul, EXECUTE à authenticated seul
-- (anon non), md5 de la fonction 2d7b75de… ; audit grants-prod 50/50 (T10 avec
-- la nouvelle table) ; test réel en transaction annulée (sans session refusé,
-- membre fictif qui marque et lit sa ligne, pas de recul, gérant principal sans
-- ligne box_members accepté), aucune trace.
--
-- Constat : l'écran Messages note la dernière ouverture dans AsyncStorage
-- (`lastSeenMessages_<user>_<box>`, src/lib/unreadMessages.ts). Ces clés sont
-- purgées à la déconnexion (src/lib/storageKeys.ts, voulu : appareil partagé).
-- Sans date, le compteur des non lus reprend tout l'historique : badge à 17
-- après reconnexion, réinstallation ou sur un second appareil.
--
-- Ce que la migration ajoute, et rien d'autre :
--   1. `public.message_read_markers` (user_id, box_id, last_seen_at), une ligne
--      par (utilisateur, box), effacée avec le compte ou la box ;
--   2. RLS active, une seule règle : chacun LIT sa propre ligne. Aucune règle
--      d'écriture ; `authenticated` n'a que SELECT, `anon` rien ;
--   3. `public.mark_messages_seen(p_box_id)` : seule voie d'écriture. SECURITY
--      DEFINER, bornée à auth.uid(), refusée sans session
--      (MESSAGES_LUS_SANS_SESSION), ou si l'appelant n'a ni ligne box_members
--      pour la box (quel que soit son status) ni n'en est le gérant principal
--      (boxes.owner_id, qui n'a pas toujours de ligne box_members)
--      (MESSAGES_LUS_NON_MEMBRE) ; écrit l'heure du serveur, jamais celle du
--      téléphone, et ne recule jamais (GREATEST) ; rend la valeur gardée.
--      EXECUTE à authenticated seulement.
--
-- L'app (PR 2) lit cette ligne ; AsyncStorage ne sert plus que de cache.
--
-- Retour arrière : supabase/retours/20270176000000_message_read_markers.sql
-- Vérifié par supabase/tests/message_read_markers.sql (rejoué par db-replay).
-- ═════════════════════════════════════════════════════════════════════════════

CREATE TABLE public.message_read_markers (
  user_id      uuid        NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  box_id       uuid        NOT NULL REFERENCES public.boxes (id) ON DELETE CASCADE,
  last_seen_at timestamptz NOT NULL,
  PRIMARY KEY (user_id, box_id)
);

-- Effacement d'une box : la clé étrangère cherche par box_id.
CREATE INDEX message_read_markers_box_id_idx ON public.message_read_markers (box_id);

COMMENT ON TABLE public.message_read_markers IS
  'Dernière lecture des messages de la box par utilisateur (#703). Lue par son '
  'propriétaire, écrite par mark_messages_seen() seule.';

ALTER TABLE public.message_read_markers ENABLE ROW LEVEL SECURITY;

-- Les privilèges par défaut de la plateforme donnent tout à anon et authenticated.
REVOKE ALL ON public.message_read_markers FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.message_read_markers TO authenticated;

CREATE POLICY message_read_markers_select_own ON public.message_read_markers
  FOR SELECT TO authenticated
  USING (user_id = auth.uid());

CREATE FUNCTION public.mark_messages_seen(p_box_id uuid)
 RETURNS timestamptz
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_seen timestamptz;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'MESSAGES_LUS_SANS_SESSION' USING ERRCODE = '42501';
  END IF;
  -- Membre (toute ligne, quel que soit son status) ou gérant principal, qui
  -- est reconnu par boxes.owner_id et n'a pas toujours de ligne box_members.
  IF NOT EXISTS (SELECT 1 FROM public.box_members
                  WHERE box_id = p_box_id AND member_id = v_user)
     AND NOT EXISTS (SELECT 1 FROM public.boxes
                      WHERE id = p_box_id AND owner_id = v_user) THEN
    RAISE EXCEPTION 'MESSAGES_LUS_NON_MEMBRE' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.message_read_markers AS m (user_id, box_id, last_seen_at)
  VALUES (v_user, p_box_id, now())
  ON CONFLICT (user_id, box_id)
  DO UPDATE SET last_seen_at = GREATEST(m.last_seen_at, EXCLUDED.last_seen_at)
  RETURNING m.last_seen_at INTO v_seen;

  RETURN v_seen;
END
$function$;

COMMENT ON FUNCTION public.mark_messages_seen(uuid) IS
  'Note la lecture des messages de la box par l''appelant à l''heure du serveur, '
  'sans jamais reculer ; rend la valeur gardée (#703).';

REVOKE ALL ON FUNCTION public.mark_messages_seen(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_messages_seen(uuid) TO authenticated;
