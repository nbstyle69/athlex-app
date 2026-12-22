/**
 * Grille de saisie des séries de musculation — une ligne par série (lot 4).
 *
 * Avant : une charge unique par mouvement, et le 1RM calculé avec les reps
 * PRESCRITES. Un 5 × 3 réellement fait 5, 5, 3 produisait un 1RM estimé sur
 * 3 reps alors que l'athlète en avait poussé 5 : un chiffre faux, plausible, et
 * invérifiable.
 *
 * La grille est pré-remplie par la prescription (reps, et charge résolue depuis
 * le %1RM) : l'athlète qui a fait exactement ce qui était prescrit valide sans
 * rien toucher, et ne corrige que les lignes qui diffèrent. Aucun repli
 * « toutes identiques » : un repli qui cache des lignes fabrique précisément la
 * donnée supposée qu'on élimine ici.
 */

import React from 'react';
import { Alert, View, Text, StyleSheet, TouchableOpacity } from 'react-native';
import { Plus, Trash2 } from 'lucide-react-native';

import { useTheme, AppTheme } from '../../context/ThemeContext';
import {
  StrengthCardSummary, StrengthFieldError, StrengthSetDraft, blockRepsTotal, computedTotalReps, isRepsOnly,
  normalizeDecimalInput, normalizeRepsInput, savedAgo, setRanks, strengthFieldErrors, strengthSetDeviation,
  strengthTonnage, validStrengthSets,
} from '../../services/strengthSets';
import { AxCard, AxStatusDot, AxTextField } from '../ax';
import { axSpacing, axTypography } from '../../theme/axTokens';
import i18n from '../../i18n';
import { dateLocale } from '../../i18n/locale';
import { decimalText, missingOneRepMaxText, movementsList, pctOfBaseText } from '../../utils/strengthBlock';
import { weightliftingPrLabel } from '../../screens/profile/prStorage';

interface Props {
  drafts: StrengthSetDraft[];
  onChange: (index: number, patch: Partial<Pick<StrengthSetDraft, 'reps' | 'loadKg'>>) => void;
  /** Record de gymnastique (reps) d'un mouvement, pour la ligne « P % de ton max ». */
  gymRecordFor?: (name: string) => number | null;
  /** Lien « Renseigner mon record » quand le mouvement n'en a pas. */
  onSetGymRecord?: () => void;
  /** « Ajouter une série » sous chaque mouvement (bloc `entryIndex`). */
  onAddSet?: (entryIndex: number) => void;
  /** Corbeille d'une série ajoutée en reps seules (index dans `drafts`). */
  onRemoveSet?: (index: number) => void;
}

/**
 * Confirmation avant la validation quand des séries prévues avec charge partent
 * sans charge (`unloadedPlannedSets`) : « Annuler » ne fait rien partir,
 * « Valider » valide. Sans telle série : aucune fenêtre, validation directe.
 */
export function confirmUnloadedSets(count: number): Promise<boolean> {
  if (count < 1) return Promise.resolve(true);
  return new Promise(resolve => Alert.alert(
    i18n.t('strengthSession.confirmUnloadedTitle'),
    i18n.t('strengthSession.confirmUnloadedMessage', { count }),
    [
      { text: i18n.t('strengthSession.confirmUnloadedCancel'), style: 'cancel', onPress: () => resolve(false) },
      { text: i18n.t('strengthSession.confirmUnloadedValidate'), onPress: () => resolve(true) },
    ],
    { cancelable: true, onDismiss: () => resolve(false) },
  ));
}

/** « 9 reps », « 1 rep ». */
export const repsText = (n: number) => i18n.t('strengthSession.repsCount', { count: n });

const FIELD_ERROR_KEYS: Record<StrengthFieldError, string> = {
  repsRange: 'strengthSession.fieldErrorRepsRange',
  repsMissing: 'strengthSession.fieldErrorRepsMissing',
  loadRange: 'strengthSession.fieldErrorLoadRange',
};

/** Titre d'un bloc : le mouvement, ou « Complexe · 1 Deadlift + 1 Power Clean » (Figma 740:658). */
export function strengthBlockTitle(d: Pick<StrengthSetDraft, 'name' | 'complex'>): string {
  return d.complex ? i18n.t('strengthSession.complexTitle', { movements: d.name }) : d.name;
}

/** Grille faite de complexes seulement : textes sans 1RM (Figma 740:658). */
export function isComplexGrid(drafts: Pick<StrengthSetDraft, 'complex'>[]): boolean {
  return drafts.every(d => d.complex);
}

/** Le bloc est calculé sur le 1RM d'un autre mouvement : ses séries ne le changent pas. */
const onOtherBase = (d: StrengthSetDraft) =>
  !d.complex && d.base?.kg != null && d.base.movement !== weightliftingPrLabel(d.name);

/** « 70 % de ton 1RM Power Clean (≈ 87,5 kg) », sous le titre du bloc (Figma 769:501) ; `pct` null : un % par série. */
function baseLine(d: StrengthSetDraft, pct: number | null): string {
  const text = pctOfBaseText(pct, d.base!.movement);
  return pct != null && d.prescribedLoadKg != null ? `${text} (≈\u00a0${decimalText(d.prescribedLoadKg)}\u00a0kg)` : text;
}

/** Complexe en %1RM sans 1RM connu (Figma 740:741, 769:2129). */
function complexNo1RmText(d: StrengthSetDraft): string {
  if (d.complex?.ref != null || !d.base) return i18n.t('strengthSession.complexNo1Rm', { movement: d.base?.movement ?? d.complex?.ref });
  const { missing } = d.base;
  return [
    i18n.t('strengthSession.complexNoKnown1Rm'),
    missing.length > 0 && i18n.t('strengthSession.complexFill1Rm', { count: missing.length, movements: movementsList(missing) }),
  ].filter(Boolean).join(' ');
}

/**
 * Texte à droite d'une ligne chargée (Figma 737:777) : prévu, ou « ajoutée ».
 * `samePct` : le % est déjà écrit une fois au-dessus des séries.
 */
export function loadedRowNote(d: StrengthSetDraft, samePct = false): string {
  if (d.isAdded) {
    return i18n.t(d.loadKg.trim() === '' ? 'strengthSession.addedSetNoLoad' : 'strengthSession.addedSet');
  }
  const pct1Rm = d.prescribedPct1Rm ?? null;
  if (d.prescribedLoadKg != null) {
    const kg = decimalText(d.prescribedLoadKg);
    return pct1Rm != null && !samePct
      ? i18n.t('strengthSession.plannedRepsLoadPct', { reps: d.prescribedReps, kg, pct: decimalText(pct1Rm) })
      : i18n.t('strengthSession.plannedRepsLoad', { reps: d.prescribedReps, kg });
  }
  if (pct1Rm != null) {
    // Complexe sans 1RM de référence (Figma 740:741) : « prévu 1 · 75 % ».
    return i18n.t(d.complex ? 'strengthSession.plannedRepsPctComplex' : 'strengthSession.plannedRepsPct1Rm', { reps: d.prescribedReps, pct: decimalText(pct1Rm) });
  }
  const pct = d.prescribedPctOfMax ?? null;
  return pct != null && d.prescribedReps < 1
    ? i18n.t('strengthSession.plannedPctOfMax', { pct })
    : i18n.t('strengthSession.plannedReps', { count: d.prescribedReps });
}

export default function StrengthSetGrid({ drafts, onChange, gymRecordFor, onSetGymRecord, onAddSet, onRemoveSet }: Props) {
  const { theme } = useTheme();
  const S = createStyles(theme);
  if (drafts.length === 0) return null;
  // « Série n » = rang dans le bloc ; le numéro de stockage continue d'un bloc à l'autre.
  const ranks = setRanks(drafts);
  // Aide « sans charge » une seule fois, sous le dernier mouvement chargé.
  const lastLoaded = [...drafts].reverse().find(d => !isRepsOnly(d));
  const lastLoadedEntry = lastLoaded?.entryIndex;

  return (
    <View>
      <Text style={S.label}>{i18n.t('strengthSession.gridTitle')}</Text>
      <Text style={S.hint}>
        {i18n.t(drafts.every(d => d.complex || (d.base && !weightliftingPrLabel(d.name))) ? 'strengthSession.gridHintComplex' : 'strengthSession.gridHint')}
      </Text>
      {drafts.map((d, i) => {
        const first = i === 0 || drafts[i - 1].entryIndex !== d.entryIndex;
        // Reps prévues inconnues (% du max sans record) : pas d'écart à signaler.
        const deviates =
          (d.prescribedReps >= 1 && d.reps.trim() !== String(d.prescribedReps)) ||
          (d.prescribedLoadKg != null && d.loadKg.trim() !== String(d.prescribedLoadKg));
        const pct = d.prescribedPctOfMax ?? null;
        const record = pct != null ? gymRecordFor?.(d.name) ?? null : null;
        const repsOnly = isRepsOnly(d);
        const lastOfBlock = i === drafts.length - 1 || drafts[i + 1].entryIndex !== d.entryIndex;
        const dev = strengthSetDeviation(d);
        const errors = strengthFieldErrors(d);
        const kgPlaceholder = d.prescribedLoadKg == null && d.prescribedPct1Rm != null && !d.complex
          ? i18n.t('strengthSession.pct1RmPlaceholder') : i18n.t('strengthSession.kgPlaceholder');
        const block = drafts.filter(x => x.entryIndex === d.entryIndex);
        const pct1Rms = new Set(block.filter(x => !x.isAdded).map(x => x.prescribedPct1Rm));
        const samePct = d.base != null && pct1Rms.size === 1;
        const missing1Rm = d.base && missingOneRepMaxText(d.base);
        const otherBase = block.find(onOtherBase)?.base?.movement;
        const complexNo1Rm = d.complex != null && d.prescribedPct1Rm != null && d.prescribedLoadKg == null;
        return (
          <View key={`${d.entryIndex}-${d.setIndex}`}>
            {first && complexNo1Rm && (
              <Text style={S.complexWarning} testID={`strength-complex-no-1rm-${d.entryIndex}`}>
                {complexNo1RmText(d)}
              </Text>
            )}
            {first && <Text style={[S.movement, (pct != null || d.base) && S.movementWithPct]}>{strengthBlockTitle(d)}</Text>}
            {first && d.base && (
              <View style={S.pctBlock}>
                <Text style={S.pctLine} testID={`strength-base-${d.entryIndex}`}>
                  {baseLine(d, samePct ? d.prescribedPct1Rm! : null)}
                </Text>
                {missing1Rm && !complexNo1Rm && (
                  <Text style={S.pctLine} testID={`strength-missing-1rm-${d.entryIndex}`}>{missing1Rm}</Text>
                )}
              </View>
            )}
            {first && pct != null && (
              <View style={S.pctBlock}>
                <Text style={S.pctLine} testID={`strength-gym-pct-${d.entryIndex}`}>
                  {record != null && d.prescribedReps >= 1
                    ? i18n.t('strengthSession.gymPctLine', { pct, record, reps: d.prescribedReps })
                    : i18n.t('strengthSession.gymPctNoRecord', { pct })}
                </Text>
                {(record == null || d.prescribedReps < 1) && onSetGymRecord && (
                  <TouchableOpacity
                    onPress={onSetGymRecord}
                    accessibilityRole="link"
                    hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
                    testID={`strength-gym-set-record-${d.entryIndex}`}
                  >
                    <Text style={S.pctLink}>{i18n.t('strengthSession.gymSetRecord')}</Text>
                  </TouchableOpacity>
                )}
              </View>
            )}
            <View style={repsOnly ? S.row : S.loadRow}>
              <Text style={repsOnly ? S.setLabel : S.loadSetLabel}>{i18n.t('strengthSession.repsSetLine', { index: ranks[i] })}</Text>
              <View style={repsOnly ? S.repsInput : S.loadRepsInput}>
                <AxTextField
                  compact
                  placeholder={i18n.t('strengthSession.repsPlaceholder')}
                  inputStyle={repsOnly ? undefined : S.loadField}
                  value={d.reps}
                  onChangeText={txt => onChange(i, { reps: normalizeRepsInput(txt) })}
                  testID={`strength-reps-${i}`}
                  keyboardType="number-pad"
                />
              </View>
              {repsOnly ? (
                <>
                  {/* Figma 501:514 : pas de champ kg, « reps » à côté du champ. */}
                  <Text style={S.repsUnit}>{i18n.t('strengthSession.repsUnit')}</Text>
                  <View style={S.spacer} />
                  {d.isAdded ? (
                    <>
                      <Text style={S.added} testID={`strength-added-${i}`}>{i18n.t('strengthSession.addedSet')}</Text>
                      {onRemoveSet && (
                        <TouchableOpacity
                          onPress={() => onRemoveSet(i)}
                          accessibilityRole="button"
                          accessibilityLabel={i18n.t('strengthSession.removeSetA11y', { index: ranks[i] })}
                          hitSlop={{ top: 12, bottom: 12, left: 12, right: 12 }}
                          testID={`strength-remove-${i}`}
                        >
                          <Trash2 size={16} color={theme.ax.textMuted} />
                        </TouchableOpacity>
                      )}
                    </>
                  ) : (
                    <Text style={[S.repsPrescribed, dev.reps && S.prescribedDeviates]} numberOfLines={1}>
                      {dev.reps
                        ? i18n.t('strengthSession.deviationReps', dev.reps)
                        : d.prescribedReps >= 1
                          ? i18n.t('strengthSession.plannedReps', { count: d.prescribedReps })
                          : pct != null ? i18n.t('strengthSession.plannedPctOfMax', { pct }) : ''}
                    </Text>
                  )}
                </>
              ) : (
                <>
                  <Text style={S.times}>×</Text>
                  <View style={S.loadInput}>
                    <AxTextField
                      compact
                      placeholder={kgPlaceholder}
                      inputStyle={S.loadField}
                      value={decimalText(d.loadKg)}
                      onChangeText={txt => onChange(i, { loadKg: normalizeDecimalInput(txt) })}
                      testID={`strength-kg-${i}`}
                      keyboardType="decimal-pad"
                    />
                  </View>
                  <Text
                    style={[S.prescribed, (deviates || d.isAdded) && S.prescribedDeviates]}
                    testID={`strength-note-${i}`}
                  >
                    {loadedRowNote(d, samePct)}
                  </Text>
                </>
              )}
            </View>
            {(errors.reps || errors.load) && (
              // Sous le champ concerné : mêmes colonnes que la ligne.
              <View style={[S.errorRow, repsOnly ? S.errorRowReps : S.errorRowLoad]} testID={`strength-errors-${i}`}>
                <Text style={[S.error, repsOnly ? S.errorUnderReps : S.errorUnderLoadReps]} testID={`strength-reps-error-${i}`}>
                  {errors.reps ? i18n.t(FIELD_ERROR_KEYS[errors.reps]) : ''}
                </Text>
                {!repsOnly && errors.load && (
                  <Text style={[S.error, S.errorUnderLoad]} testID={`strength-kg-error-${i}`}>
                    {i18n.t(FIELD_ERROR_KEYS[errors.load])}
                  </Text>
                )}
              </View>
            )}
            {lastOfBlock && onAddSet && (
              <TouchableOpacity
                style={S.addSet}
                onPress={() => onAddSet(d.entryIndex)}
                accessibilityRole="button"
                hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
                testID={`strength-add-set-${d.entryIndex}`}
              >
                <Plus size={14} color={theme.ax.accentText} />
                <Text style={S.addSetText}>{i18n.t('strengthSession.addSet')}</Text>
              </TouchableOpacity>
            )}
            {lastOfBlock && otherBase && (
              <Text style={S.noLoadHint} testID={`strength-keep-1rm-${d.entryIndex}`}>
                {i18n.t('strengthSession.setsKeep1Rm', { movement: otherBase })}
              </Text>
            )}
            {lastOfBlock && !repsOnly && d.entryIndex === lastLoadedEntry && (
              <Text style={S.noLoadHint} testID="strength-no-load-hint">
                {i18n.t(lastLoaded?.complex ? 'strengthSession.complexNoLoadHint'
                  : otherBase ? 'strengthSession.noLoadHintMaxOnly' : 'strengthSession.noLoadHint')}
              </Text>
            )}
            {lastOfBlock && repsOnly && (
              <>
                <View style={S.totalRow} testID={`strength-block-total-${d.entryIndex}`}>
                  <Text style={S.totalLabel}>{i18n.t('strengthSession.blockTotal', { movement: d.name })}</Text>
                  <Text style={S.totalValue}>{repsText(blockRepsTotal(drafts, d.entryIndex))}</Text>
                </View>
              </>
            )}
          </View>
        );
      })}
      {drafts.some(isRepsOnly) && (
        <>
          <View style={S.separator} />
          <View style={S.scoreRow} testID="strength-total-reps">
            <Text style={S.scoreLabel}>{i18n.t('strengthSession.totalRepsScore')}</Text>
            <Text style={S.scoreValue} testID="strength-total-reps-value">
              {i18n.t('strengthSession.totalRepsComputed', { reps: repsText(computedTotalReps(drafts) ?? 0) })}
            </Text>
          </View>
        </>
      )}
    </View>
  );
}

const fmtKg = (n: number) => decimalText(Math.round(n * 100) / 100);

const SAVED_AGO_KEYS = {
  justNow: 'strengthSession.savedJustNow',
  minutes: 'strengthSession.savedMinutes',
  hours: 'strengthSession.savedHours',
  days: 'strengthSession.savedDays',
} as const;

export type StrengthSaveState = 'idle' | 'saving' | 'offline' | 'refused' | 'serverNewer';

interface StatusProps {
  done: number;
  total: number;
  savedAt: string | null;
  saveState: StrengthSaveState;
  now: number;
}

/** « En cours · n / N séries » et état de l'enregistrement du brouillon. */
export function StrengthSessionStatus({ done, total, savedAt, saveState, now }: StatusProps) {
  const { theme } = useTheme();
  let saved: string;
  if (saveState === 'saving') saved = i18n.t('strengthSession.saving');
  else if (saveState === 'offline') saved = i18n.t('strengthSession.offline');
  else if (saveState === 'refused') saved = i18n.t('strengthSession.refused');
  else if (saveState === 'serverNewer') saved = i18n.t('strengthSession.serverNewer');
  else if (!savedAt) saved = i18n.t('strengthSession.notSavedYet');
  else {
    const ago = savedAgo(savedAt, now);
    saved = i18n.t(SAVED_AGO_KEYS[ago.key], { count: ago.count });
  }
  return (
    <View
      style={axStyles.status}
      accessible
      accessibilityLabel={`${i18n.t('strengthSession.statusA11y', { done, total })}. ${saved}`}
      testID="strength-status"
    >
      <AxStatusDot tone="warning" label={i18n.t('strengthSession.inProgress', { done, total })} testID="strength-progress" />
      <Text style={[axTypography.caption, { color: theme.ax.textMuted }]} testID="strength-saved">{saved}</Text>
    </View>
  );
}

/**
 * Charge max (score) calculée depuis les séries valides, à la place du champ
 * POIDS ; « Charge max (complexe) » pour une séance de complexes (Figma 740:658).
 */
export function StrengthMaxLoadRow({ maxLoadKg, complex = false }: { maxLoadKg: number | null; complex?: boolean }) {
  const { theme } = useTheme();
  const label = i18n.t(complex ? 'strengthSession.maxLoadLabelComplex' : 'strengthSession.maxLoadLabel');
  const value = maxLoadKg == null ? i18n.t('strengthSession.maxLoadEmpty') : `${fmtKg(maxLoadKg)} kg`;
  return (
    <View
      style={axStyles.maxLoad}
      accessible
      accessibilityLabel={`${label} : ${value}`}
      testID="strength-max-load"
    >
      <Text style={[axTypography.overline, { color: theme.ax.textMuted }]}>{label}</Text>
      <Text
        style={[maxLoadKg == null ? axTypography.bodySmall : axTypography.numberM, { color: theme.ax.text }]}
        testID="strength-max-load-value"
      >
        {value}
      </Text>
    </View>
  );
}

/**
 * « Mes charges » / « Mes séries » d'une séance validée : les séries
 * enregistrées (pas la prescription), l'écart à la prescription, tonnage et
 * charge max des séries chargées ; pour les lignes en reps seules (Figma
 * 501:604 / 501:738), les reps, « ajoutée », un total par mouvement, puis
 * « Reps totales » après un séparateur.
 */
export function StrengthMyLoadsCard({ drafts, maxLoadKg }: {
  drafts: StrengthSetDraft[];
  maxLoadKg: number | null;
}) {
  const { theme } = useTheme();
  const c = theme.ax;
  const ranks = setRanks(drafts);
  const sets = validStrengthSets(drafts);
  if (sets.length === 0) return null;
  // Tonnage et charge max : séries réellement chargées (une série faite sans charge n'y entre pas).
  const loaded = sets.filter(d => d.loadKg.trim() !== '');
  const totalReps = computedTotalReps(sets);
  return (
    <AxCard testID="strength-my-loads">
      <Text style={[axTypography.overline, { color: c.textMuted }]}>
        {i18n.t(totalReps != null ? 'strengthSession.mySetsTitle' : 'strengthSession.myLoadsTitle')}
      </Text>
      {sets.map((d, i) => {
        const first = i === 0 || sets[i - 1].entryIndex !== d.entryIndex;
        const last = i === sets.length - 1 || sets[i + 1].entryIndex !== d.entryIndex;
        const dev = strengthSetDeviation(d);
        const rank = ranks[drafts.indexOf(d)];
        if (isRepsOnly(d)) {
          const pct = d.prescribedPctOfMax ?? null;
          return (
            <View key={`${d.entryIndex}-${d.setIndex}`} style={axStyles.repsBlock} testID={`strength-my-loads-set-${i}`}>
              {first && <Text style={[axTypography.label, { color: c.text }]}>{strengthBlockTitle(d)}</Text>}
              <View style={axStyles.repsLine}>
                <Text style={[axStyles.repsLabel, { color: c.textMuted }]}>{i18n.t('strengthSession.repsSetLine', { index: rank })}</Text>
                <Text style={[axStyles.repsValue, { color: c.text }]}>{repsText(Number(d.reps))}</Text>
                <View style={axStyles.spacer} />
                <Text
                  style={[axTypography.caption, { color: dev.reps ? c.accentText : c.textMuted }]}
                  numberOfLines={1}
                  testID={`strength-my-loads-note-${i}`}
                >
                  {d.isAdded
                    ? i18n.t('strengthSession.addedSet')
                    : dev.reps
                      ? i18n.t('strengthSession.deviationReps', dev.reps)
                      : d.prescribedReps >= 1
                        ? i18n.t('strengthSession.plannedShort', { count: d.prescribedReps })
                        : pct != null ? i18n.t('strengthSession.plannedPctOfMax', { pct }) : ''}
                </Text>
              </View>
              {last && (
                <View style={axStyles.totalLine} testID={`strength-my-loads-total-${d.entryIndex}`}>
                  <Text style={[axTypography.bodySmall, { color: c.textMuted, flexShrink: 1 }]}>
                    {i18n.t('strengthSession.blockTotal', { movement: d.name })}
                  </Text>
                  <Text style={[axTypography.label, { color: c.text }]}>{repsText(blockRepsTotal(sets, d.entryIndex))}</Text>
                </View>
              )}
            </View>
          );
        }
        const gaps = [
          dev.reps && i18n.t('strengthSession.deviationReps', { done: dev.reps.done, planned: dev.reps.planned }),
          dev.loadKg && i18n.t('strengthSession.deviationLoad', { done: fmtKg(dev.loadKg.done), planned: fmtKg(dev.loadKg.planned) }),
        ].filter(Boolean).join(' · ');
        return (
          <View key={`${d.entryIndex}-${d.setIndex}`} testID={`strength-my-loads-set-${i}`}>
            {first && <Text style={[axTypography.label, { color: c.text }]}>{strengthBlockTitle(d)}</Text>}
            <View style={axStyles.setLine}>
              <Text style={[axTypography.bodySmall, { color: c.text }]}>
                {d.loadKg.trim() === ''
                  ? i18n.t('strengthSession.setLineNoLoad', { index: rank, count: Number(d.reps) })
                  : i18n.t('strengthSession.setLine', { index: rank, reps: d.reps, kg: decimalText(d.loadKg) })}
              </Text>
              {gaps ? (
                <Text style={[axTypography.labelSmall, { color: c.accentText }]} testID={`strength-my-loads-gap-${i}`}>{gaps}</Text>
              ) : null}
            </View>
          </View>
        );
      })}
      {loaded.length > 0 && (
        <View style={axStyles.totals}>
          <View>
            <Text style={[axTypography.overlineSmall, { color: c.textMuted }]}>{i18n.t('strengthSession.tonnageLabel')}</Text>
            <Text style={[axTypography.numberM, { color: c.text }]} testID="strength-my-loads-tonnage">{`${fmtKg(strengthTonnage(sets))} kg`}</Text>
          </View>
          <View>
            <Text style={[axTypography.overlineSmall, { color: c.textMuted }]}>{i18n.t('strengthSession.maxLoadShort')}</Text>
            <Text style={[axTypography.numberM, { color: c.text }]} testID="strength-my-loads-max">
              {maxLoadKg == null ? '—' : `${fmtKg(maxLoadKg)} kg`}
            </Text>
          </View>
        </View>
      )}
      {totalReps != null && (
        <>
          <View style={[axStyles.separator, { backgroundColor: c.border }]} />
          <View style={axStyles.totalLine} testID="strength-my-loads-total-reps">
            <Text style={[axTypography.bodySmall, { color: c.text }]}>{i18n.t('strengthSession.totalRepsLabel')}</Text>
            <Text style={[axTypography.label, { color: c.text }]} testID="strength-my-loads-total-reps-value">{repsText(totalReps)}</Text>
          </View>
        </>
      )}
    </AxCard>
  );
}

/**
 * Séance validée sans charge (Figma 501:609) : pastille « Validée le … » et
 * « Score N reps » (reps totales, informatif ; aucun score de classement).
 */
export function StrengthRepsScoreStatus({ validatedAt, totalReps }: { validatedAt: string | null; totalReps: number }) {
  const { theme } = useTheme();
  const date = validatedAt
    ? new Date(validatedAt).toLocaleDateString(dateLocale(), { day: 'numeric', month: 'short' })
    : null;
  return (
    <View style={axStyles.scoreStatus} testID="strength-reps-score">
      <AxStatusDot
        tone="active"
        label={date ? i18n.t('strengthSession.validatedOn', { date }) : i18n.t('strengthSession.cardValidated')}
      />
      <Text style={[axTypography.caption, { color: theme.ax.textMuted }]} testID="strength-reps-score-value">
        {i18n.t('strengthSession.scoreReps', { reps: repsText(totalReps) })}
      </Text>
    </View>
  );
}

/** Mention d'une carte de WOD de musculation : « En cours · n / N séries » ou « Validée ». */
export function StrengthWodCardStatus({ summary }: { summary: StrengthCardSummary | null | undefined }) {
  if (!summary) return null;
  return summary.status === 'validated'
    ? <AxStatusDot tone="active" label={i18n.t('strengthSession.cardValidated')} testID="strength-card-status" />
    : (
      <AxStatusDot
        tone="warning"
        label={i18n.t('strengthSession.inProgress', { done: summary.done, total: summary.total })}
        testID="strength-card-status"
      />
    );
}

/** Libellé du lien d'une carte : « Reprendre ma saisie » quand un brouillon attend. */
export function strengthCardLinkKey(summary: StrengthCardSummary | null | undefined): string {
  return summary?.status === 'draft' ? 'strengthSession.resumeEntry' : 'whiteboard.seeDetails';
}

const axStyles = StyleSheet.create({
  status: { gap: axSpacing.xs, marginTop: axSpacing.lg },
  maxLoad: { gap: axSpacing.xs, marginTop: axSpacing.lg },
  setLine: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'baseline', columnGap: axSpacing.sm },
  totals: { flexDirection: 'row', gap: axSpacing['2xl'] },
  // Figma 501:613 : 10 px entre chaque ligne (nom, séries, total).
  repsBlock: { gap: 10 },
  repsLine: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  repsLabel: { fontFamily: axTypography.caption.fontFamily, fontSize: 13, width: 58 },
  repsValue: { fontFamily: axTypography.label.fontFamily, fontSize: 15 },
  spacer: { flex: 1, minWidth: 4 },
  totalLine: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', gap: axSpacing.sm },
  separator: { height: 1, alignSelf: 'stretch' },
  scoreStatus: { flexDirection: 'row', alignItems: 'center', flexWrap: 'wrap', gap: axSpacing.sm },
});

const LOAD_GAP = 8;
const LOAD_LABEL_W = 52;
const LOAD_REPS_W = 60;
const LOAD_TIMES_W = 8;
const LOAD_KG_W = 64;

function createStyles(theme: AppTheme) {
  const c = theme.ax;
  return StyleSheet.create({
    label: { ...axTypography.overline, color: c.textMuted, marginTop: axSpacing.lg, marginBottom: axSpacing.xs },
    hint: { ...axTypography.caption, color: c.textMuted, marginBottom: axSpacing.sm },
    movement: { ...axTypography.label, color: c.text, marginTop: 10, marginBottom: axSpacing.xs },
    movementWithPct: { marginBottom: 0 },
    // Figma 501:808 / 501:809 : 4 px sous le nom, style des « prévu … », lien couleur des écarts.
    pctBlock: { gap: 4, marginTop: 4, marginBottom: axSpacing.sm },
    pctLine: { ...axTypography.caption, color: c.textMuted },
    pctLink: { ...axTypography.caption, color: c.accentText },
    // Figma 501:514 / 501:648 : reps seules, ajout, totaux.
    repsInput: { width: 74 },
    repsUnit: { fontFamily: axTypography.caption.fontFamily, fontSize: 14, color: c.textMuted },
    spacer: { flex: 1, minWidth: 4 },
    repsPrescribed: { ...axTypography.caption, color: c.textMuted, flexShrink: 1, textAlign: 'right' },
    added: { ...axTypography.caption, color: c.textMuted },
    addSet: { flexDirection: 'row', alignItems: 'center', gap: 6, paddingVertical: 2, alignSelf: 'flex-start', marginBottom: axSpacing.sm },
    addSetText: { ...axTypography.caption, color: c.accentText },
    totalRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', gap: axSpacing.sm, marginBottom: axSpacing.xs },
    totalLabel: { ...axTypography.bodySmall, color: c.textMuted, flexShrink: 1 },
    totalValue: { ...axTypography.label, color: c.text },
    separator: { height: 1, backgroundColor: c.border, marginVertical: axSpacing.md },
    scoreRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', gap: axSpacing.sm },
    scoreLabel: { ...axTypography.bodySmall, color: c.text, flexShrink: 1 },
    scoreValue: { ...axTypography.label, color: c.text },
    row: { flexDirection: 'row', alignItems: 'center', gap: 6, marginBottom: 6 },
    setLabel: { ...axTypography.caption, color: c.textMuted, width: 62 },
    // Figma 737:777 (lignes chargées) : libellé 52, reps 60, × 8, kg 64, 8 entre chaque, note étirée à droite.
    loadRow: { flexDirection: 'row', alignItems: 'center', gap: LOAD_GAP, marginBottom: 12 },
    loadSetLabel: { ...axTypography.caption, color: c.textMuted, width: LOAD_LABEL_W },
    loadRepsInput: { width: LOAD_REPS_W },
    times: { ...axTypography.caption, color: c.textMuted, width: LOAD_TIMES_W, textAlign: 'center' },
    loadInput: { width: LOAD_KG_W },
    // Champ de 40 (8 + 22 + 8 + bordures), texte 12 semi-gras à gauche. Marge intérieure 8 (maquette : 12) :
    // à 12, « % 1RM » passait parfois à la ligne dans un champ de 64.
    loadField: { ...axTypography.labelSmall, textAlign: 'left', minHeight: 22 },
    prescribed: { ...axTypography.caption, color: c.textMuted, flex: 1, minWidth: 0, textAlign: 'right' },
    prescribedDeviates: { color: c.accentText },
    // Erreur de saisie sous le champ concerné (colonnes de la ligne).
    errorRow: { flexDirection: 'row', marginTop: -4, marginBottom: 8 },
    errorRowReps: { paddingLeft: 62 + 6 },
    errorRowLoad: { paddingLeft: LOAD_LABEL_W + LOAD_GAP },
    error: { ...axTypography.caption, color: c.danger },
    errorUnderReps: { width: 74 },
    errorUnderLoadReps: { width: LOAD_REPS_W + LOAD_GAP * 2 + LOAD_TIMES_W },
    errorUnderLoad: { flex: 1 },
    noLoadHint: { ...axTypography.caption, color: c.textMuted, marginBottom: axSpacing.sm },
    // Figma 740:824 : Libellé/Petit, couleur d'avertissement, au-dessus du titre du bloc.
    // 4 + 8 (indication) au-dessus, 2 + 10 (titre) au-dessous : 12 de part et d’autre, comme la maquette.
    complexWarning: { ...axTypography.labelSmall, color: c.warning, marginTop: 4, marginBottom: 2 },
  });
}
