/**
 * #715 PR J — détection du module natif des bips (par sa présence, jamais par numéro de
 * version) et textes de la notification Android (fr / en, via t()).
 */
import fr from '../i18n/locales/fr.json';
import en from '../i18n/locales/en.json';

const mockRequire = jest.fn();
jest.mock('expo-modules-core', () => ({ requireOptionalNativeModule: (name: string) => mockRequire(name) }));

import { timerBeepsModule } from '../lib/timerBeepsNative';

describe('#715 : module TimerBeeps', () => {
  it('cherché par son nom avec requireOptionalNativeModule ; absent → null', () => {
    mockRequire.mockReturnValueOnce(null);
    expect(timerBeepsModule()).toBeNull();
    expect(mockRequire).toHaveBeenLastCalledWith('TimerBeeps');
    const mod = { schedule: jest.fn(), cancel: jest.fn() };
    mockRequire.mockReturnValueOnce(mod);
    expect(timerBeepsModule()).toBe(mod);
  });

  it('aucune détection par version dans l’accès au module ni dans l’écran', () => {
    const fs = jest.requireActual('fs') as typeof import('fs');
    const path = jest.requireActual('path') as typeof import('path');
    const lib = fs.readFileSync(path.join(__dirname, '..', 'lib', 'timerBeepsNative.ts'), 'utf8');
    const screen = fs.readFileSync(path.join(__dirname, '..', 'screens', 'timer', 'TimerRunScreen.tsx'), 'utf8');
    for (const src of [lib, screen]) expect(src).not.toMatch(/runtimeVersion|nativeApplicationVersion|nativeBuildVersion|expo-application/);
    expect(lib).toContain("requireOptionalNativeModule<TimerBeepsModule>('TimerBeeps')");
  });

  it('textes de la notification Android', () => {
    expect(fr.timer.bgBeeps).toEqual({ channelName: 'Chrono', title: 'Chrono en cours', text: 'Les bips continuent en arrière-plan.' });
    expect(en.timer.bgBeeps).toEqual({ channelName: 'Timer', title: 'Timer running', text: 'Beeps keep playing in the background.' });
  });
});
