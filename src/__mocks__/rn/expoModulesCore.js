// expo-modules-core ne se charge pas dans la suite RN (pas de modules natifs Expo).
// Par défaut, aucun module natif optionnel n'est présent : l'écran du minuteur garde
// les notifications (#715, binaires sans module). Les tests du module présent
// remplacent src/lib/timerBeepsNative par jest.mock.
module.exports = {
  requireOptionalNativeModule: () => null,
};
