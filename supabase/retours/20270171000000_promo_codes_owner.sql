-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270171000000_promo_codes_owner.sql
-- (nbstyle69/AthleX-Manager#482)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Remet la règle de prod d'avant 20270171 à l'identique (baseline:10261,
-- empreinte 9d35004d719e767e37872cd1cdf8a4bb avec le search_path de la prod).
-- Aucune donnée n'est écrite par ce lot : aucune garde d'état nécessaire.
-- Vérifié sur le rejeu par supabase/tests/promo_codes_owner.sql (R1).
-- ═════════════════════════════════════════════════════════════════════════════

DROP POLICY promo_codes_owner_admin_all ON public.membership_promo_codes;

CREATE POLICY promo_codes_staff_all ON public.membership_promo_codes
  TO authenticated
  USING (public.is_box_staff(box_id))
  WITH CHECK (public.is_box_staff(box_id));
