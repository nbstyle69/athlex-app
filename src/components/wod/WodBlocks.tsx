import React from 'react';
import { StyleSheet, Text, TextStyle, useWindowDimensions, View } from 'react-native';
import { useTranslation } from 'react-i18next';
import { useTheme } from '../../context/ThemeContext';
import { axFonts, axSpacing, axTypography } from '../../theme/axTokens';
import { OneRepMaxFor } from '../../utils/oneRepMaxBase';
import { glueNumbers, readWodBlocks, spokenText, WodBlock, WodLine, WorkBlock } from '../../utils/wodBlocks';

interface Props {
  /** Ligne enregistrée : son texte décide des blocs et de leur ordre. */
  wod: { description?: string | null; text_mode?: string | null };
  /** Description dans la langue de l'app (`displayRow`). */
  shownDescription: string;
  oneRepMaxFor: OneRepMaxFor;
  gymRecordFor: (movementName: string) => number | null;
}

/** Description d'un WOD en blocs (Figma 769:501) : détail du WOD et détail d'une séance de programme. */
export default function WodBlocks({ wod, shownDescription, oneRepMaxFor, gymRecordFor }: Props) {
  useTranslation();
  const { theme } = useTheme();
  const c = theme.ax;
  const blocks = readWodBlocks(wod, shownDescription, oneRepMaxFor, gymRecordFor);
  return (
    <View style={styles.list} testID="wod-blocks">
      {blocks.map((b, i) => (
        <React.Fragment key={i}>
          {i > 0 && <View style={[styles.divider, { backgroundColor: c.border }]} />}
          <Block block={b} />
        </React.Fragment>
      ))}
    </View>
  );
}

function Block({ block }: { block: WodBlock }) {
  const { theme } = useTheme();
  if (block.kind === 'work') return <Work block={block} />;
  if (block.kind === 'lines') return <Lines lines={block.lines} />;
  return <Text style={[axTypography.body, { color: theme.ax.text }]} testID="wod-free-text">{glueNumbers(block.text)}</Text>;
}

function Work({ block: b }: { block: WorkBlock }) {
  const { theme } = useTheme();
  const { fontScale } = useWindowDimensions();
  const c = theme.ax;
  const muted = [axTypography.bodySmall, { color: c.textMuted }];
  const load = (text: string, style?: TextStyle) => (
    // Une charge ne passe jamais à la ligne : trop large (police très agrandie), elle se réduit.
    <Text style={[axTypography.numberM, styles.load, { color: c.accentText }, style]} numberOfLines={1} adjustsFontSizeToFit>{glueNumbers(text)}</Text>
  );
  const small = (texts: string[]) => texts.map((t, i) => <Text key={i} style={muted}>{glueNumbers(t)}</Text>);
  const spoken = [
    b.overline, ...b.titles, b.sets, b.base, ...(b.series ?? []).flatMap(s => [s.label, s.pct, s.load]), b.load, ...b.under, ...b.details,
  ].filter((t): t is string => !!t);
  return (
    <View style={styles.block} testID="wod-block" accessible accessibilityLabel={spokenText(spoken)}>
      <View style={styles.group}>
        {b.overline && <Text style={[axTypography.caption, styles.overline, { color: c.textMuted }]}>{b.overline}</Text>}
        {b.titles.map((t, i) => <Text key={i} style={[axTypography.label, { color: c.text }]}>{glueNumbers(t)}</Text>)}
      </View>
      <View style={styles.group}>
        <Text style={[axTypography.body, { color: c.text }]}>{glueNumbers(b.sets)}</Text>
        {b.base && small([b.base])}
      </View>
      {b.series && (
        <View style={styles.group}>
          {b.series.map((s, i) => (
            <View key={i} style={styles.series}>
              <Text style={[muted, { minWidth: 72 * fontScale }]}>{glueNumbers(s.label)}</Text>
              {s.pct && <Text style={[muted, { minWidth: 64 * fontScale }]}>{glueNumbers(s.pct)}</Text>}
              {load(s.load, styles.shrink)}
            </View>
          ))}
        </View>
      )}
      {b.load && <View style={styles.group}>{load(b.load)}{small(b.under)}</View>}
      {b.details.length > 0 && <View style={styles.group}>{small(b.details)}</View>}
    </View>
  );
}

function Lines({ lines }: { lines: WodLine[] }) {
  const { theme } = useTheme();
  const c = theme.ax;
  return (
    <View style={styles.block} testID="wod-block" accessible accessibilityLabel={spokenText(lines.flatMap(l => [l.text, ...(l.loads ?? [])]))}>
      {lines.map((l, i) => (
        <View key={i} style={{ marginTop: l.blanks * axSpacing.lg }}>
          <Text style={[l.format ? axTypography.label : axTypography.body, { color: c.text }]}>{glueNumbers(l.text)}</Text>
          {l.loads && (
            <View style={styles.loads}>
              {l.loads.map(t => <Text key={t} style={[axTypography.bodySmall, { color: c.textMuted }]}>{glueNumbers(t)}</Text>)}
            </View>
          )}
        </View>
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  list: { gap: axSpacing.lg },
  divider: { height: 1 },
  block: { gap: axSpacing.sm },
  group: { gap: 2 },
  overline: { fontFamily: axFonts.interMedium },
  series: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center' },
  // Oswald descend sous un interligne de 28 (« kg » coupé) : 36, sans changer l'écart entre les lignes.
  load: { lineHeight: axTypography.numberM.fontSize! * 1.5, marginVertical: -4 },
  shrink: { flexShrink: 1 },
  loads: { flexDirection: 'row', flexWrap: 'wrap', columnGap: axSpacing.md },
});
