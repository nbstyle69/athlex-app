-- ═════════════════════════════════════════════════════════════════════════════
-- Retour arrière de 20270183000000_apres_ma_classe_poids.sql (nbstyle69/athlex-app#734)
--
-- À jouer en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
-- (pas de BEGIN/COMMIT ici : le test le rejoue dans sa transaction annulée).
--
-- Rend aux 17 lignes leur contenu d'avant (aucun réglage de tirage), retire les
-- 17 plafonds et la colonne. L'app à jour sans la colonne tire comme avant.
-- Généré par packages/wod-engine/scripts/catalogue-apres-ma-classe.cjs.
-- ═════════════════════════════════════════════════════════════════════════════

UPDATE public.movement_catalog SET
  family = CASE id WHEN 'kb_plank_pull_through' THEN 'kettlebell' WHEN 'lu_raise' THEN 'dumbbell' ELSE family END,
  equipment = CASE id WHEN 'burpee_pogo' THEN ARRAY[]::text[] ELSE equipment END,
  cadence = NULL, loads = NULL, rep_ranges = NULL, substitutions = NULL, updated_at = now()
 WHERE id IN ('dead_bug', 'side_star_plank', 'single_arm_plank', 'ring_plank', 'ring_body_saw', 'kb_plank_pull_through', 'l_sit_hold', 'kb_cyclist_squat', 'single_leg_wall_sit', 'ghd_hip_extension', 'ring_push_up', 'lu_raise', 'ring_biceps_curl', 'ring_triceps_extension', 'down_up', 'broad_jump', 'burpee_pogo');

DELETE FROM public.wod_volume_caps
 WHERE label IN ('Dead Bug', 'Side Star Plank', 'Single Arm Plank', 'Ring Plank', 'Ring Body Saw', 'KB Plank Pull Through', 'L-Sit', 'KB Cyclist Squat', 'Single Leg Wall Sit', 'GHD Hip Extensions', 'Ring Push-ups', 'Lu Raises', 'Ring Biceps Curls', 'Ring Triceps Extensions', 'Down-ups', 'Broad Jumps', 'Burpees Pogo');

ALTER TABLE public.movement_catalog DROP COLUMN IF EXISTS weight_after_class;
