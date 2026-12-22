-- ═════════════════════════════════════════════════════════════════════════════
-- « Après ma classe » : poids dédié et réglages de 17 mouvements (nbstyle69/athlex-app#734)
--
-- Appliquée en prod : OUI, le 23/12/2026 à 00:15:36 heure de Paris lue par la base (22/12 23:15:36 UTC), sur feu vert de Nab, en une transaction ; dump d'avant db-dumps/2026-12-22/athlex-prod-public-internal-20261222T231352Z.dump (sha256 bc0806bf0bef48f2cbf0887dd69a044b8d7cb9875d8f9aaf19ded6081ac33282, aller-retour vérifié, 147 TABLE DATA / 540 ACL / 349 POLICY).
-- Pas de BEGIN/COMMIT dans ce fichier (le test le rejoue par \i dans sa
-- transaction annulée) : il se joue en UNE transaction :
--   PGCLIENTENCODING=UTF8 psql "$PROD_DB_URL" -X -1 -v ON_ERROR_STOP=1 -f <ce fichier>
--
-- Généré par packages/wod-engine/scripts/catalogue-apres-ma-classe.cjs depuis
-- catalog/apres-ma-classe-v1.csv ; ne pas éditer hors de la ligne « Appliquée ».
--
--   * colonne weight_after_class, lue seulement par « Après ma classe » en
--     Functional ; weight_functional et weight_hybrid restent à 0 : ni le WOD
--     express ni la programmation ne tirent ces mouvements ;
--   * 17 lignes réglées (cadence, plages, charges, versions faciles) ;
--     kb_plank_pull_through et lu_raise passent en famille bodyweight,
--     burpee_pogo reçoit le matériel barbell ;
--   * 17 plafonds de volume ; badge_key reste NULL.
-- Aucune autre ligne n'est modifiée. Rejouable. Retour : supabase/retours/20270183000000_apres_ma_classe_poids.sql.
-- ═════════════════════════════════════════════════════════════════════════════

ALTER TABLE public.movement_catalog
  ADD COLUMN IF NOT EXISTS weight_after_class smallint NOT NULL DEFAULT 0
    CONSTRAINT movement_catalog_weight_after_class_check CHECK (weight_after_class BETWEEN 0 AND 10);

COMMENT ON COLUMN public.movement_catalog.weight_after_class IS
  'Poids de tirage lu seulement par « Après ma classe » (Functional). 0 : le mouvement garde weight_functional.';

DO $m$
DECLARE v_n int;
BEGIN
  UPDATE public.movement_catalog AS c SET
    weight_after_class = v.weight_after_class, family = v.family, equipment = v.equipment, cadence = v.cadence,
    loads = v.loads, rep_ranges = v.rep_ranges, substitutions = v.substitutions, updated_at = now()
  FROM (VALUES
    ('dead_bug', 4::smallint, 'bodyweight', ARRAY[]::text[], '{"scaled":{"reps":2.6},"inter":{"reps":2.3},"rx":{"reps":2},"rxplus":{"reps":1.84},"elite":{"reps":1.7},"pro":{"reps":1.6}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[10,20],"for_time":[15,30],"emom":[10,15],"interval":[10,20]}}'::jsonb, NULL::jsonb),
    ('side_star_plank', 3::smallint, 'bodyweight', ARRAY[]::text[], '{"scaled":{"s":1.3},"inter":{"s":1.15},"rx":{"s":1},"rxplus":{"s":0.92},"elite":{"s":0.85},"pro":{"s":0.8}}'::jsonb, NULL::jsonb, '{"s":{"amrap":[20,40],"for_time":[20,40],"emom":[20,30],"interval":[20,40]}}'::jsonb, '{"scaled":"side_plank","inter":"side_plank"}'::jsonb),
    ('single_arm_plank', 3::smallint, 'bodyweight', ARRAY[]::text[], '{"scaled":{"s":1.3},"inter":{"s":1.15},"rx":{"s":1},"rxplus":{"s":0.92},"elite":{"s":0.85},"pro":{"s":0.8}}'::jsonb, NULL::jsonb, '{"s":{"amrap":[20,40],"for_time":[20,40],"emom":[20,30],"interval":[20,40]}}'::jsonb, NULL::jsonb),
    ('ring_plank', 3::smallint, 'gym', ARRAY['rings']::text[], '{"scaled":{"s":1.3},"inter":{"s":1.15},"rx":{"s":1},"rxplus":{"s":0.92},"elite":{"s":0.85},"pro":{"s":0.8}}'::jsonb, NULL::jsonb, '{"s":{"amrap":[20,45],"for_time":[20,45],"emom":[20,35],"interval":[20,45]}}'::jsonb, NULL::jsonb),
    ('ring_body_saw', 3::smallint, 'gym', ARRAY['rings']::text[], '{"scaled":{"reps":3.25},"inter":{"reps":2.88},"rx":{"reps":2.5},"rxplus":{"reps":2.3},"elite":{"reps":2.13},"pro":{"reps":2}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[6,10],"for_time":[8,15],"emom":[5,10],"interval":[6,10]}}'::jsonb, '{"scaled":"dead_bug","inter":"dead_bug"}'::jsonb),
    ('kb_plank_pull_through', 2::smallint, 'bodyweight', ARRAY['kettlebell']::text[], '{"scaled":{"reps":3.25},"inter":{"reps":2.88},"rx":{"reps":2.5},"rxplus":{"reps":2.3},"elite":{"reps":2.13},"pro":{"reps":2}}'::jsonb, '{"scaled":{"light":[8,6],"medium":[8,6],"heavy":[8,6]},"inter":{"light":[12,8],"medium":[12,8],"heavy":[12,8]},"rx":{"light":[16,12],"medium":[16,12],"heavy":[16,12]},"rxplus":{"light":[16,12],"medium":[16,12],"heavy":[16,12]},"elite":{"light":[16,12],"medium":[16,12],"heavy":[16,12]},"pro":{"light":[16,12],"medium":[16,12],"heavy":[16,12]}}'::jsonb, '{"reps":{"amrap":[8,15],"for_time":[10,20],"emom":[6,10],"interval":[8,15]}}'::jsonb, '{"scaled":"dead_bug"}'::jsonb),
    ('l_sit_hold', 3::smallint, 'gym', ARRAY[]::text[], '{"scaled":{"s":2.6},"inter":{"s":2.3},"rx":{"s":2},"rxplus":{"s":1.84},"elite":{"s":1.7},"pro":{"s":1.6}}'::jsonb, NULL::jsonb, '{"s":{"amrap":[10,20],"for_time":[10,20],"emom":[10,20],"interval":[10,20]}}'::jsonb, '{"scaled":"hollow_hold","inter":"hollow_hold"}'::jsonb),
    ('kb_cyclist_squat', 4::smallint, 'kettlebell', ARRAY['kettlebell']::text[], '{"scaled":{"reps":3.64},"inter":{"reps":3.22},"rx":{"reps":2.8},"rxplus":{"reps":2.58},"elite":{"reps":2.38},"pro":{"reps":2.24}}'::jsonb, '{"scaled":{"light":[12,8],"medium":[12,8],"heavy":[12,8]},"inter":{"light":[12,8],"medium":[12,8],"heavy":[12,8]},"rx":{"light":[16,12],"medium":[16,12],"heavy":[16,12]},"rxplus":{"light":[20,16],"medium":[20,16],"heavy":[20,16]},"elite":{"light":[24,16],"medium":[24,16],"heavy":[24,16]},"pro":{"light":[24,20],"medium":[24,20],"heavy":[24,20]}}'::jsonb, '{"reps":{"amrap":[8,15],"for_time":[10,20],"emom":[5,10],"interval":[6,10]}}'::jsonb, '{"scaled":"air_squat"}'::jsonb),
    ('single_leg_wall_sit', 3::smallint, 'bodyweight', ARRAY['wall']::text[], '{"scaled":{"s":1.3},"inter":{"s":1.15},"rx":{"s":1},"rxplus":{"s":0.92},"elite":{"s":0.85},"pro":{"s":0.8}}'::jsonb, NULL::jsonb, '{"s":{"amrap":[20,40],"for_time":[20,40],"emom":[20,30],"interval":[20,40]}}'::jsonb, '{"scaled":"wall_sit","inter":"wall_sit"}'::jsonb),
    ('ghd_hip_extension', 6::smallint, 'gym', ARRAY['ghd']::text[], '{"scaled":{"reps":3.25},"inter":{"reps":2.88},"rx":{"reps":2.5},"rxplus":{"reps":2.3},"elite":{"reps":2.13},"pro":{"reps":2}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[8,15],"for_time":[10,20],"emom":[6,10],"interval":[8,15]}}'::jsonb, '{"scaled":"glute_bridge"}'::jsonb),
    ('ring_push_up', 4::smallint, 'gym', ARRAY['rings']::text[], '{"scaled":{"reps":2.86},"inter":{"reps":2.53},"rx":{"reps":2.2},"rxplus":{"reps":2.02},"elite":{"reps":1.87},"pro":{"reps":1.76}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[6,10],"for_time":[8,15],"emom":[5,10],"interval":[6,10]}}'::jsonb, '{"scaled":"knee_push_up","inter":"push_up"}'::jsonb),
    ('lu_raise', 2::smallint, 'bodyweight', ARRAY['dumbbell']::text[], '{"scaled":{"reps":3.25},"inter":{"reps":2.88},"rx":{"reps":2.5},"rxplus":{"reps":2.3},"elite":{"reps":2.13},"pro":{"reps":2}}'::jsonb, '{"scaled":{"light":[2.5,2.5],"medium":[2.5,2.5],"heavy":[2.5,2.5]},"inter":{"light":[2.5,2.5],"medium":[2.5,2.5],"heavy":[2.5,2.5]},"rx":{"light":[5,2.5],"medium":[5,2.5],"heavy":[5,2.5]},"rxplus":{"light":[5,2.5],"medium":[5,2.5],"heavy":[5,2.5]},"elite":{"light":[7.5,5],"medium":[7.5,5],"heavy":[7.5,5]},"pro":{"light":[7.5,5],"medium":[7.5,5],"heavy":[7.5,5]}}'::jsonb, '{"reps":{"amrap":[8,15],"for_time":[10,15],"emom":[6,10],"interval":[8,10]}}'::jsonb, NULL::jsonb),
    ('ring_biceps_curl', 2::smallint, 'gym', ARRAY['rings']::text[], '{"scaled":{"reps":3.25},"inter":{"reps":2.88},"rx":{"reps":2.5},"rxplus":{"reps":2.3},"elite":{"reps":2.13},"pro":{"reps":2}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[8,15],"for_time":[10,15],"emom":[6,10],"interval":[8,10]}}'::jsonb, '{"scaled":"ring_row","inter":"ring_row"}'::jsonb),
    ('ring_triceps_extension', 3::smallint, 'gym', ARRAY['rings']::text[], '{"scaled":{"reps":3.25},"inter":{"reps":2.88},"rx":{"reps":2.5},"rxplus":{"reps":2.3},"elite":{"reps":2.13},"pro":{"reps":2}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[8,15],"for_time":[10,15],"emom":[6,10],"interval":[8,10]}}'::jsonb, '{"scaled":"wall_triceps_extension","inter":"wall_triceps_extension"}'::jsonb),
    ('down_up', 5::smallint, 'bodyweight', ARRAY[]::text[], '{"scaled":{"reps":3.9},"inter":{"reps":3.45},"rx":{"reps":3},"rxplus":{"reps":2.76},"elite":{"reps":2.55},"pro":{"reps":2.4}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[10,20],"for_time":[10,30],"emom":[6,10],"interval":[8,15]}}'::jsonb, NULL::jsonb),
    ('broad_jump', 5::smallint, 'bodyweight', ARRAY[]::text[], '{"scaled":{"reps":3.25},"inter":{"reps":2.88},"rx":{"reps":2.5},"rxplus":{"reps":2.3},"elite":{"reps":2.13},"pro":{"reps":2}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[6,10],"for_time":[10,20],"emom":[5,10],"interval":[6,10]}}'::jsonb, '{"scaled":"air_squat"}'::jsonb),
    ('burpee_pogo', 3::smallint, 'bodyweight', ARRAY['barbell']::text[], '{"scaled":{"reps":7.8},"inter":{"reps":6.9},"rx":{"reps":6},"rxplus":{"reps":5.52},"elite":{"reps":5.1},"pro":{"reps":4.8}}'::jsonb, NULL::jsonb, '{"reps":{"amrap":[5,10],"for_time":[8,15],"emom":[3,6],"interval":[4,8]}}'::jsonb, '{"scaled":"burpee","inter":"burpee"}'::jsonb)
  ) AS v(id, weight_after_class, family, equipment, cadence, loads, rep_ranges, substitutions)
  WHERE c.id = v.id AND c.active AND c.weight_functional = 0 AND c.weight_hybrid = 0 AND c.badge_key IS NULL;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 17 THEN RAISE EXCEPTION 'apres_ma_classe_poids : % ligne(s) réglée(s), 17 attendues', v_n; END IF;
END $m$;

INSERT INTO public.wod_volume_caps (label, ids, family, band, unit, rx_total, active, version)
VALUES
  ('Dead Bug', ARRAY['dead_bug']::text[], NULL, NULL, 'reps', 100, true, 4),
  ('Side Star Plank', ARRAY['side_star_plank']::text[], NULL, NULL, 's', 90, true, 4),
  ('Single Arm Plank', ARRAY['single_arm_plank']::text[], NULL, NULL, 's', 90, true, 4),
  ('Ring Plank', ARRAY['ring_plank']::text[], NULL, NULL, 's', 120, true, 4),
  ('Ring Body Saw', ARRAY['ring_body_saw']::text[], NULL, NULL, 'reps', 50, true, 4),
  ('KB Plank Pull Through', ARRAY['kb_plank_pull_through']::text[], NULL, NULL, 'reps', 60, true, 4),
  ('L-Sit', ARRAY['l_sit_hold']::text[], NULL, NULL, 's', 60, true, 4),
  ('KB Cyclist Squat', ARRAY['kb_cyclist_squat']::text[], NULL, NULL, 'reps', 60, true, 4),
  ('Single Leg Wall Sit', ARRAY['single_leg_wall_sit']::text[], NULL, NULL, 's', 90, true, 4),
  ('GHD Hip Extensions', ARRAY['ghd_hip_extension']::text[], NULL, NULL, 'reps', 60, true, 4),
  ('Ring Push-ups', ARRAY['ring_push_up']::text[], NULL, NULL, 'reps', 60, true, 4),
  ('Lu Raises', ARRAY['lu_raise']::text[], NULL, NULL, 'reps', 50, true, 4),
  ('Ring Biceps Curls', ARRAY['ring_biceps_curl']::text[], NULL, NULL, 'reps', 50, true, 4),
  ('Ring Triceps Extensions', ARRAY['ring_triceps_extension']::text[], NULL, NULL, 'reps', 50, true, 4),
  ('Down-ups', ARRAY['down_up']::text[], NULL, NULL, 'reps', 80, true, 4),
  ('Broad Jumps', ARRAY['broad_jump']::text[], NULL, NULL, 'reps', 50, true, 4),
  ('Burpees Pogo', ARRAY['burpee_pogo']::text[], NULL, NULL, 'reps', 40, true, 4)
ON CONFLICT (label) DO UPDATE SET
  ids = EXCLUDED.ids, family = EXCLUDED.family, band = EXCLUDED.band, unit = EXCLUDED.unit,
  rx_total = EXCLUDED.rx_total, active = EXCLUDED.active, version = EXCLUDED.version, updated_at = now();
