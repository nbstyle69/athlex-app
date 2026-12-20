-- ═════════════════════════════════════════════════════════════════════════════
-- Catalogue : « Clean » et « Snatch » seuls (nbstyle69/AthleX-Manager#521, lot 17, PR 1)
--
-- Appliquée en prod : OUI, le 20/12/2026 à 06:22:35 heure de Paris (05:22:35 UTC), sur feu vert de Nab, en une transaction (psql -X -1, PGCLIENTENCODING=UTF8) ; dump d'avant db-dumps/2026-12-20/athlex-prod-public-internal-20261220T052152Z.dump (sha256 013a32198c30bf1a17262a3ada8a9efc6a79611ec6a7654a1c6a24f9fe708958, 147 TABLE DATA / 546 ACL / 350 POLICY) ; 412 → 414 lignes, md5 des 412 inchangé (b14fc3ca…), movement_stats_keys inchangée (74, 29e0615a…), audit des droits 51/51.
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Généré par packages/wod-engine/scripts/catalogue-clean-snatch.cjs (source
-- unique des lignes ; ne pas éditer à la main hors de l'en-tête « Appliquée »).
--
-- Pourquoi : l'import PDF du Manager résolvait « Clean » et « Snatch » seuls sur
-- Squat Clean / Squat Snatch, faute de ligne. Ce lot ne sert qu'à la résolution :
--   * weight_functional = weight_hybrid = 0 : jamais tirés en metcon ;
--   * discipline_muscu = false (défaut), aucune colonne musculation : jamais
--     tirés en musculation ;
--   * badge_key NULL, aucune ligne dans movement_stats_keys : aucun badge ni
--     compteur (crédit différé au lot des badges) ;
--   * cadence, loads, rep_ranges, substitutions, variant_up NULL.
-- Additif et rejouable (ON CONFLICT (id) DO NOTHING) : aucune ligne existante
-- n'est modifiée, aucune supprimée. Retour arrière : supabase/retours/20270180000000_catalogue_clean_snatch.sql.
-- ═════════════════════════════════════════════════════════════════════════════

INSERT INTO public.movement_catalog
  (id, name, family, pattern, modality, grip, shoulder_load, unit_default, units_allowed,
   load_unit, weight_functional, weight_hybrid, equipment, badge_key, active, version, notes)
VALUES
  ('clean', 'Clean', 'barbell', ARRAY['hinge', 'squat']::text[], 'W', 'high', 'low', 'reps', ARRAY['reps']::text[], 'kg', 0, 0, ARRAY['barbell']::text[], NULL, true, 1, 'Import PDF (lot 17) : « Clean » / « Snatch » seuls, résolus par l''import du Manager, jamais tirés'),
  ('snatch', 'Snatch', 'barbell', ARRAY['hinge', 'squat']::text[], 'W', 'high', 'high', 'reps', ARRAY['reps']::text[], 'kg', 0, 0, ARRAY['barbell']::text[], NULL, true, 1, 'Import PDF (lot 17) : « Clean » / « Snatch » seuls, résolus par l''import du Manager, jamais tirés')
ON CONFLICT (id) DO NOTHING;
