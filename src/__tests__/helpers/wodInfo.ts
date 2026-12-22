/** Mots et nombres d'un texte de WOD ; ponctuation, signes et casse n'en sont pas. « du max » s'affiche « de ton max ». */
const infos = (text: string): string[] =>
  text.toLowerCase().replace(/\bdu\s+max\b/g, 'max').replace(/(\d)\s*x\s*(?=\d)/g, '$1 × ').match(/\p{L}+|\d+/gu) ?? [];

/** Informations de `saved` absentes de `shown`, chacune comptée autant de fois qu'elle est écrite. */
export function lostInfo(saved: string, shown: string): string[] {
  const left = infos(shown);
  return infos(saved).filter(w => {
    const i = left.indexOf(w);
    if (i < 0) return true;
    left.splice(i, 1);
    return false;
  });
}
