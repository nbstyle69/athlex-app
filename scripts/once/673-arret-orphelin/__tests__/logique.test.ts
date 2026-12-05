// #673 PR 6 : sélection de l'orphelin et gardes du script d'arrêt (logique pure).
// eslint-disable-next-line @typescript-eslint/no-require-imports
const L = require('../logique');

const BOX = { id: 'box-1', stripe_account_id: 'acct_box1' };
const COMPTE = { id: 'acct_box1' };
const FIN = 1798761600; // 2027-01-01T00:00:00Z

const sub = (id: string, extra: Record<string, unknown> = {}) => ({
  id,
  status: 'active',
  cancel_at_period_end: false,
  cancel_at: null,
  schedule: null,
  customer: 'cus_' + id,
  collection_method: 'charge_automatically',
  default_payment_method: null,
  metadata: { box_id: 'box-1', plan_id: 'plan' },
  items: { data: [{ price: { id: 'price_1' }, quantity: 1, current_period_end: FIN }] },
  ...extra,
});
const decider = (abonnements: unknown[], o: Record<string, unknown> = {}) =>
  L.decider({ box: BOX, compte: COMPTE, abonnements, rattaches: new Set(['sub_lie']), ...o });

describe('sélection de l’orphelin', () => {
  it('un seul vivant sans adhésion : arrêt proposé, clé de la route du Manager', () => {
    const d = decider([sub('sub_lie'), sub('sub_orph'), sub('sub_fini', { status: 'canceled' })]);
    expect(d.refus).toBeUndefined();
    expect(d.abonnement.id).toBe('sub_orph');
    expect(d.fin).toBe(FIN);
    expect(d.cle).toBe(`adherent-stop:sub_orph:${FIN}`);
  });
  it('les quatre statuts vivants comptent, et eux seuls', () => {
    for (const status of ['active', 'trialing', 'past_due', 'unpaid'])
      expect(decider([sub('o', { status })]).abonnement?.id).toBe('o');
    for (const status of ['canceled', 'incomplete', 'incomplete_expired', 'paused'])
      expect(decider([sub('o', { status })]).refus).toBe('aucun_orphelin');
  });
  it('fin de période lue sur l’abonnement si l’API la donne encore', () => {
    expect(decider([sub('o', { current_period_end: FIN + 1 })]).fin).toBe(FIN + 1);
  });
});

describe('gardes : rien n’est fait', () => {
  it('zéro orphelin', () => {
    expect(decider([sub('sub_lie')])).toEqual({ refus: 'aucun_orphelin' });
    expect(decider([])).toEqual({ refus: 'aucun_orphelin' });
  });
  it('plus d’un orphelin', () => {
    expect(decider([sub('a'), sub('b', { status: 'past_due' })])).toEqual({ refus: 'plusieurs_orphelins', nombre: 2 });
  });
  it('déjà en fin de période (cancel_at_period_end ou cancel_at)', () => {
    expect(decider([sub('o', { cancel_at_period_end: true })]).refus).toBe('deja_en_fin');
    expect(decider([sub('o', { cancel_at: FIN })]).refus).toBe('deja_en_fin');
  });
  it('échéancier attaché (identifiant ou objet)', () => {
    expect(decider([sub('o', { schedule: 'sub_sched_1' })]).refus).toBe('echeancier');
    expect(decider([sub('o', { schedule: { id: 'sub_sched_1' } })]).refus).toBe('echeancier');
  });
  it('compte connecté qui n’est pas celui de la Box 1', () => {
    expect(decider([sub('o')], { compte: { id: 'acct_autre' } }).refus).toBe('compte_pas_box1');
    expect(decider([sub('o')], { compte: null }).refus).toBe('compte_pas_box1');
    expect(decider([sub('o')], { box: null }).refus).toBe('compte_pas_box1');
    expect(decider([sub('o')], { box: { id: 'box-1', stripe_account_id: null }, compte: { id: null } }).refus).toBe('compte_pas_box1');
  });
  it('abonnement qui ne se déclare pas de la Box 1', () => {
    expect(decider([sub('o', { metadata: { box_id: 'box-2' } })]).refus).toBe('compte_pas_box1');
    expect(decider([sub('o', { metadata: {} })]).refus).toBe('compte_pas_box1');
  });
  it('fin de période inconnue', () => {
    expect(decider([sub('o', { items: { data: [] } })]).refus).toBe('fin_inconnue');
  });
});

describe('appel Stripe et relecture', () => {
  it('paramètres : fin de période et marque adherent, rien d’autre', () => {
    expect(L.PARAMS_ARRET).toEqual({ cancel_at_period_end: 'true', 'metadata[athlex_arret]': 'adherent' });
  });
  it('après un arrêt propre : aucun écart, champs sans identifiant', () => {
    const avant = sub('o');
    const apres = sub('o', { cancel_at_period_end: true, cancel_at: FIN, metadata: { ...avant.metadata, athlex_arret: 'adherent' } });
    expect(L.ecarts(avant, apres)).toEqual([]);
    const c = L.champs(apres);
    expect(c).toEqual({ statut: 'active', cancel_at_period_end: true, cancel_at: '2027-01-01', fin_de_periode: '2027-01-01',
      athlex_arret: 'adherent', echeancier: false, collection_method: 'charge_automatically', lignes: 1 });
    expect(JSON.stringify(c)).not.toMatch(/sub_|cus_|acct_|price_|box-1/);
  });
  it('chaque changement inattendu est signalé', () => {
    const avant = sub('o');
    const ok = { cancel_at_period_end: true, metadata: { ...avant.metadata, athlex_arret: 'adherent' } };
    const cas: [Record<string, unknown>, string][] = [
      [{ cancel_at_period_end: false }, 'cancel_at_period_end non posé'],
      [{ metadata: avant.metadata }, 'marque athlex_arret absente'],
      [{ status: 'canceled' }, 'statut changé'],
      [{ items: { data: [{ price: { id: 'price_1' }, quantity: 1, current_period_end: FIN + 1 }] } }, 'fin de période changée'],
      [{ cancel_at: FIN - 10 }, 'date d’arrêt différente de la fin de période'],
      [{ schedule: 'sub_sched' }, 'échéancier attaché'],
      [{ collection_method: 'send_invoice' }, 'mode de prélèvement changé'],
      [{ items: { data: [{ price: { id: 'price_2' }, quantity: 1, current_period_end: FIN }] } }, 'prix, client, moyen de paiement ou metadata changés'],
      [{ metadata: { ...avant.metadata, athlex_arret: 'adherent', plan_id: 'autre' } }, 'prix, client, moyen de paiement ou metadata changés'],
      [{ default_payment_method: 'pm_1' }, 'prix, client, moyen de paiement ou metadata changés'],
    ];
    for (const [modif, attendu] of cas) expect(L.ecarts(avant, sub('o', { ...ok, ...modif }))).toContain(attendu);
  });
});
