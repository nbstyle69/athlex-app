/**
 * Module natif des bips d'arrière-plan (#715, modules/timer-beeps). Même API sur
 * iOS et Android. Absent des binaires déjà en vente : null, et l'écran garde
 * alors les notifications locales à l'identique. Détection par présence du
 * module, jamais par numéro de version.
 */
import { requireOptionalNativeModule } from 'expo-modules-core';
import type { Beep } from './timerEngine';
import type { NativeBeep } from './bgBeepSchedule';

export type TimerBeepsOptions = {
  /** Fichiers WAV que l'écran joue (écrits dans son cache). */
  sounds: Record<Beep, string>;
  /** Volume des bips, 0–1. */
  volume: number;
  /** Notification permanente du service Android (textes via t()) ; ignorée par iOS. */
  notification: { channelName: string; title: string; text: string };
};

export type TimerBeepsModule = {
  /** Planifie (remplace toute planification) ; false = rien ne jouera. */
  schedule(beeps: NativeBeep[], options: TimerBeepsOptions): boolean;
  /** Annule tout ; aucun son après le retour. */
  cancel(): void;
};

export function timerBeepsModule(): TimerBeepsModule | null {
  return requireOptionalNativeModule<TimerBeepsModule>('TimerBeeps');
}
