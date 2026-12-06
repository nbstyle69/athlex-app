// #673 PR 6 : logique pure du script d'arrêt de l'abonnement orphelin de la Box 1.
// Aucune entrée-sortie ici (testée par jest, `__tests__/logique.test.ts`) ; le script `arret.mjs` fait les appels.
// Règle : au moindre doute, refuser et ne rien faire.

/** Statuts « vivants » : l'abonnement peut encore prélever. */
const VIVANTS = ['active', 'trialing', 'past_due', 'unpaid'];

/** Même clé que la route du Manager (`lib/members/adherentStop.ts`, `cleArret`). */
const cleArret = (subscriptionId, periodEnd) => `adherent-stop:${subscriptionId}:${periodEnd ?? 'aucune'}`;

/** Fin de période : depuis l'API 2025-03-31, elle est portée par les lignes de l'abonnement. */
const finDePeriode = (s) => s.current_period_end ?? s.items?.data?.[0]?.current_period_end ?? null;

const idDe = (x) => (x == null ? null : typeof x === 'string' ? x : x.id ?? null);

/**
 * Décide, sans rien écrire.
 * @param box         Box 1 lue en base : { id, stripe_account_id } (ou null).
 * @param compte      Compte connecté lu chez Stripe (GET /v1/accounts/:id) : { id }.
 * @param abonnements Tous les abonnements de ce compte connecté (status=all).
 * @param rattaches   Set des stripe_subscription_id portés par une adhésion box_members (toutes box, tous statuts).
 * @returns { refus, ... } ou { abonnement, fin, cle }.
 */
function decider({ box, compte, abonnements, rattaches }) {
  if (!box || !box.stripe_account_id || !compte || compte.id !== box.stripe_account_id) return { refus: 'compte_pas_box1' };
  const orphelins = abonnements.filter((s) => VIVANTS.includes(s.status) && !rattaches.has(s.id));
  if (orphelins.length === 0) return { refus: 'aucun_orphelin' };
  if (orphelins.length > 1) return { refus: 'plusieurs_orphelins', nombre: orphelins.length };
  const s = orphelins[0];
  // L'abonnement doit se déclarer de la Box 1 (metadata posée au checkout).
  if (s.metadata?.box_id !== box.id) return { refus: 'compte_pas_box1' };
  if (s.cancel_at_period_end || s.cancel_at != null) return { refus: 'deja_en_fin' };
  if (idDe(s.schedule)) return { refus: 'echeancier' };
  const fin = finDePeriode(s);
  if (fin == null) return { refus: 'fin_inconnue' };
  return { abonnement: s, fin, cle: cleArret(s.id, fin) };
}

/** Paramètres de l'appel Stripe : les mêmes que `stopSubscription(... mode 'period_end', source 'adherent')`. */
const PARAMS_ARRET = { cancel_at_period_end: 'true', 'metadata[athlex_arret]': 'adherent' };

const date = (e) => (e ? new Date(e * 1000).toISOString().slice(0, 10) : null);
const empreinte = (s) => JSON.stringify({
  prix: (s.items?.data ?? []).map((i) => [idDe(i.price), i.quantity ?? null]),
  metadata: Object.entries(s.metadata ?? {}).filter(([k]) => k !== 'athlex_arret').sort(),
  pm: idDe(s.default_payment_method),
  client: idDe(s.customer),
});

/** Champs contrôlés, sans aucun identifiant (pour la sortie et le rapport). */
function champs(s) {
  return {
    statut: s.status,
    cancel_at_period_end: !!s.cancel_at_period_end,
    cancel_at: date(s.cancel_at),
    fin_de_periode: date(finDePeriode(s)),
    athlex_arret: s.metadata?.athlex_arret ?? null,
    echeancier: !!idDe(s.schedule),
    collection_method: s.collection_method ?? null,
    lignes: (s.items?.data ?? []).length,
  };
}

/** Écarts entre l'avant et l'après : vide si seul l'arrêt en fin de période a été posé. */
function ecarts(avant, apres) {
  const e = [];
  if (apres.cancel_at_period_end !== true) e.push('cancel_at_period_end non posé');
  if (apres.metadata?.athlex_arret !== 'adherent') e.push('marque athlex_arret absente');
  if (apres.status !== avant.status) e.push('statut changé');
  if (finDePeriode(apres) !== finDePeriode(avant)) e.push('fin de période changée');
  if (apres.cancel_at != null && apres.cancel_at !== finDePeriode(avant)) e.push('date d’arrêt différente de la fin de période');
  if (idDe(apres.schedule)) e.push('échéancier attaché');
  if ((apres.collection_method ?? null) !== (avant.collection_method ?? null)) e.push('mode de prélèvement changé');
  if (empreinte(apres) !== empreinte(avant)) e.push('prix, client, moyen de paiement ou metadata changés');
  return e;
}

module.exports = { VIVANTS, cleArret, finDePeriode, decider, PARAMS_ARRET, champs, ecarts };
