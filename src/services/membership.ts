import { supabase } from '../lib/supabase';
import { captureError } from '../lib/sentry';
import i18n from '../i18n';
import { WEB_URL } from '../lib/urls';
import { dateLocale, formatNumber } from '../i18n/locale';

/** Une adhésion de l'utilisateur connecté, telle que la rend `get_my_membership_billing`. */
export interface MyMembership {
  box_id: string;
  subscription_status: string | null;
  subscription_current_period_end: string | null;
  subscription_cancel_at_period_end: boolean | null;
  past_due_since: string | null;
  dunning_grace_days: number | null;
  suspended: boolean | null;
  has_stripe_subscription: boolean | null;
  stopped_at: string | null;
  stop_mode: string | null;
  /** Statut de l'adhésion (`active` tant que le membre n'a pas quitté la box). */
  status?: string | null;
  /** Au comptoir : dernier jour d'accès payé (date de Paris, « AAAA-MM-JJ »). */
  cash_access_until?: string | null;
  box_sells_online?: boolean | null;
}

export type MembershipState =
  | { key: 'suspended' }
  | { key: 'pastDue' | 'endsOn' | 'stoppedOn' | 'endedOn'; date: string };

const DAY_MS = 24 * 60 * 60 * 1000;

/**
 * Ce que l'athlète doit savoir de son abonnement, ou null s'il n'y a rien à
 * signaler. `suspended` vient de la base : c'est la règle qui bloque les
 * réservations, l'app ne la recalcule pas.
 */
export function membershipState(m: MyMembership): MembershipState | null {
  if (m.suspended) return { key: 'suspended' };
  const status = m.subscription_status;
  if (status === 'past_due' && m.past_due_since) {
    const until = new Date(new Date(m.past_due_since).getTime() + (m.dunning_grace_days ?? 7) * DAY_MS);
    return { key: 'pastDue', date: until.toISOString() };
  }
  if ((status === 'active' || status === 'trialing') && m.subscription_cancel_at_period_end && m.subscription_current_period_end) {
    return { key: 'endsOn', date: m.subscription_current_period_end };
  }
  if (status === 'cancelled' || status === 'canceled') {
    if (m.stop_mode === 'now' && m.stopped_at) return { key: 'stoppedOn', date: m.stopped_at };
    const end = m.subscription_current_period_end ?? m.stopped_at;
    if (end) return { key: 'endedOn', date: end };
  }
  return null;
}

/** La phrase à montrer à l'athlète, dans la langue de l'app. */
export function membershipStateText(state: MembershipState): string {
  if (state.key === 'suspended') return i18n.t('profile.account.subscription.suspended');
  const date = new Date(state.date).toLocaleDateString(dateLocale(), {
    day: 'numeric', month: 'long', year: 'numeric',
  });
  return i18n.t(`profile.account.subscription.${state.key}`, { date });
}

export async function getMyMemberships(): Promise<MyMembership[]> {
  const { data, error } = await supabase.rpc('get_my_membership_billing');
  if (error) {
    captureError(error, { service: 'membership', action: 'getMyMemberships' });
    return [];
  }
  return (data ?? []) as MyMembership[];
}

/** L'état de la formule de l'appelant dans une box, tel que le rend `my_box_plan_status`. */
export interface MyPlanStatus {
  is_staff: boolean;
  has_plan: boolean;
  suspended: boolean;
  credits_left: number;
  pays_online: boolean;
}

/**
 * Null si l'appel échoue ou si l'appelant n'est pas membre actif de la box :
 * l'app n'affiche alors ni bandeau ni bienvenue.
 */
export async function getMyPlanStatus(boxId: string): Promise<MyPlanStatus | null> {
  const { data, error } = await supabase.rpc('my_box_plan_status', { p_box_id: boxId });
  if (error) {
    captureError(error, { service: 'membership', action: 'getMyPlanStatus' });
    return null;
  }
  return (data?.[0] as MyPlanStatus | undefined) ?? null;
}

/**
 * « Formule à activer » : la base refuserait une réservation (ni staff ni
 * formule, migration 20270141). Suspendu, seul le bandeau « abonnement
 * suspendu » s'affiche.
 */
export function needsPlan(s: MyPlanStatus | null | undefined): boolean {
  return !!s && !s.is_staff && !s.has_plan && !s.suspended;
}

/** Page de la box sur le site, où l'on paie la formule ; null si la box ne vend rien en ligne. */
export function planActivationUrl(s: MyPlanStatus | null | undefined, slug: string | null | undefined): string | null {
  return s?.pays_online && slug ? `${WEB_URL}/box/${encodeURIComponent(slug)}` : null;
}

// ── Mon abonnement (routes du site, Bearer de la session courante) ───────────

/** Ce que rend `GET /api/membership/overview` (AthleX-Manager, lib/membership/overview.ts). */
export interface MembershipOverview {
  box: { id: string; name: string | null };
  /** `description` : texte de la box, affiché tel quel (non traduit). */
  plan: { id: string; name: string; description?: string | null } | null;
  price_cents: number | null;
  status: string | null;
  mode: 'online' | 'counter';
  /** Null au comptoir. */
  next_billing_at: string | null;
  /** « Carte •••• 4242 », « Prélèvement SEPA •••• 1234 » (texte du site, en français) ou null. */
  payment_method: string | null;
  scheduled_change: { plan: { id: string; name: string }; at: string | null } | null;
  pending_request: { plan: { id: string; name: string }; at: string } | null;
  available_plans: { id: string; name: string; price_cents: number; description?: string | null }[];
  block_reason: 'past_due' | 'paused' | 'cancel_scheduled' | 'box_closed' | null;
  unpaid_invoice_url: string | null;
}

export interface PlanChangeResult {
  ok: true;
  mode: 'online' | 'counter';
  effective_at?: string | null;
  plan_name?: string;
}

/**
 * `auth` : pas de session, ou le site ne la reconnaît plus (reconnexion) ;
 * `none` : aucune adhésion active (404 de l'overview) ; `refused` : refus nommé
 * du site ; `network` : délai dépassé ou pas de réseau ; `server` : le reste.
 */
export type MembershipErrorKind = 'auth' | 'none' | 'refused' | 'network' | 'server';
export type MembershipResult<T> = { ok: true; data: T } | { ok: false; kind: MembershipErrorKind; message: string; code?: string };

export const MEMBERSHIP_TIMEOUT_MS = 15000;

/** Jour civil de Paris, « AAAA-MM-JJ ». */
export function parisToday(now: Date = new Date()): string {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat('en-US', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' })
      .formatToParts(now).map(x => [x.type, x.value]),
  );
  return `${p.year}-${p.month}-${p.day}`;
}

/** Fin proche : 7 jours ou moins avant le dernier jour d'accès. */
export const COUNTER_ENDING_DAYS = 7;

export type CounterAccess = { key: 'current' | 'endingSoon' | 'ended'; until: string; sellsOnline: boolean };

/**
 * Accès payé au comptoir : d'après `get_my_membership_billing` (date de fin et
 * vente en ligne). Null en ligne, à 0 € ou sans date de fin (comptes « Accès
 * démo » compris) : l'écran reste tel quel.
 */
export function counterAccess(o: MembershipOverview, rows: MyMembership[], today = parisToday()): CounterAccess | null {
  if (o.mode !== 'counter' || !o.price_cents || o.price_cents <= 0) return null;
  const m = rows.find(r => r.box_id === o.box.id && (r.status ?? 'active') === 'active');
  const until = m?.cash_access_until;
  if (!m || !until) return null;
  const sellsOnline = m.box_sells_online === true;
  if (m.subscription_status === 'expired') return until < today ? { key: 'ended', until, sellsOnline } : null;
  const days = Math.round((Date.parse(`${until}T00:00:00Z`) - Date.parse(`${today}T00:00:00Z`)) / DAY_MS);
  return { key: days <= COUNTER_ENDING_DAYS ? 'endingSoon' : 'current', until, sellsOnline };
}

/** Codes du site que l'app sait dire ; tout autre code devient le message générique. */
const KNOWN_CODES = [
  'PLAN_CHANGE_NOT_MEMBER', 'PLAN_CHANGE_BOX_CLOSED', 'PLAN_CHANGE_NOT_COUNTER', 'PLAN_CHANGE_PAST_DUE',
  'PLAN_CHANGE_PAUSED', 'PLAN_CHANGE_CANCEL_SCHEDULED', 'PLAN_CHANGE_INVALID_PLAN', 'PLAN_CHANGE_SAME_PLAN',
  'PLAN_CHANGE_PENDING_EXISTS', 'PLAN_CHANGE_FORBIDDEN', 'PLAN_CHANGE_NOT_FOUND', 'PLAN_CHANGE_FOREIGN_SCHEDULE',
  'PLAN_CHANGE_NOTHING_TO_CANCEL', 'PLAN_CHANGE_PAYMENTS_DISABLED', 'BOX_ARCHIVEE', 'BOX_ARCHIVAGE_PROGRAMME',
];

function fail(kind: MembershipErrorKind, code?: string): { ok: false; kind: MembershipErrorKind; message: string; code?: string } {
  const message = code && KNOWN_CODES.includes(code)
    ? i18n.t(`membership.errors.${code}`)
    : i18n.t(`membership.errors.${kind}`);
  return { ok: false, kind, message, ...(code ? { code } : {}) };
}

/**
 * Un appel au site avec le jeton de la session Supabase courante, lu à chaque
 * appel et jamais gardé ailleurs. Jamais d'exception : le résultat dit quoi afficher.
 */
async function callSite<T>(path: string, init: { method: 'GET' | 'POST'; body?: unknown }): Promise<MembershipResult<T>> {
  const { data } = await supabase.auth.getSession();
  const token = data.session?.access_token;
  if (!token) return fail('auth');

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), MEMBERSHIP_TIMEOUT_MS);
  let res: Response;
  try {
    res = await fetch(`${WEB_URL}${path}`, {
      method: init.method,
      headers: {
        Authorization: `Bearer ${token}`,
        Accept: 'application/json',
        ...(init.body !== undefined ? { 'Content-Type': 'application/json' } : {}),
      },
      body: init.body !== undefined ? JSON.stringify(init.body) : undefined,
      signal: controller.signal,
    });
  } catch {
    return fail('network');
  } finally {
    clearTimeout(timer);
  }

  const json = await res.json().catch(() => null) as (T & { code?: unknown }) | null;
  if (res.ok && json) return { ok: true, data: json };
  if (res.status === 401) return fail('auth');
  const code = typeof json?.code === 'string' ? json.code : undefined;
  // Chemin sans la query (`?box_id=`) : le 404 se reconnaît pareil, et Sentry ne reçoit pas l'id de la box.
  const route = path.split('?')[0];
  if (res.status === 404 && route === '/api/membership/overview') return fail('none');
  if (code) return fail('refused', code);
  captureError(new Error(`membership ${route} ${res.status}`), { service: 'membership', action: route });
  return fail('server');
}

/** `boxId` : l'adhésion de cette box (la box active) ; sans elle, le site choisit (AthleX-Manager#470). */
export function getMembershipOverview(boxId?: string): Promise<MembershipResult<MembershipOverview>> {
  const query = boxId ? `?box_id=${encodeURIComponent(boxId)}` : '';
  return callSite<MembershipOverview>(`/api/membership/overview${query}`, { method: 'GET' });
}

export function changeMembershipPlan(newPlanId: string): Promise<MembershipResult<PlanChangeResult>> {
  return callSite<PlanChangeResult>('/api/change-membership-plan', { method: 'POST', body: { new_plan_id: newPlanId } });
}

export function cancelMembershipPlanChange(boxId?: string): Promise<MembershipResult<{ ok: true; mode: 'online' | 'counter' }>> {
  return callSite('/api/change-membership-plan/cancel', { method: 'POST', ...(boxId ? { body: { box_id: boxId } } : {}) });
}

/** Une box dans la réponse de `POST /api/me/stop-my-subscriptions` (AthleX-Manager#505). */
export type StopBoxResult =
  | { box_id: string; statut: 'arrete' | 'deja_arrete' | 'rien_a_faire'; fin: string | null; email: string | null }
  | { box_id: string; code: string };
export type StopResult = MembershipResult<{ ok: true; boxes: StopBoxResult[] }>;

/**
 * L'adhérent arrête lui-même ses abonnements en ligne, à la fin de la période
 * payée, avant de quitter une box ou de supprimer son compte (athlex-app #673).
 * Seul un 200 vaut accord : tout le reste (409 STOP_FAILED, réseau…) est un échec.
 */
export function stopMySubscriptions(
  body: { reason: 'leave_box'; box_id: string } | { reason: 'delete_account' },
): Promise<StopResult> {
  return callSite('/api/me/stop-my-subscriptions', { method: 'POST', body });
}

/**
 * Ce que fait « Quitter ma box » après l'appel : effacer l'adhésion (comptoir
 * ou sans abonnement), ne rien effacer et annoncer la fin programmée
 * (abonnement en ligne arrêté), ou ne rien effacer et signaler l'échec.
 */
export type IssueDepart = { kind: 'delete' } | { kind: 'scheduled'; message: string } | { kind: 'error'; message: string };

export function issueDepart(r: StopResult, boxId: string, boxName: string): IssueDepart {
  const echec: IssueDepart = { kind: 'error', message: i18n.t('profile.alerts.stopSubscriptionFailed') };
  if (!r.ok) return echec;
  const b = r.data.boxes?.find((x) => x.box_id === boxId);
  if (!b || 'code' in b) return echec;
  if (b.statut === 'rien_a_faire') return { kind: 'delete' };
  if (b.statut !== 'arrete' && b.statut !== 'deja_arrete') return echec;
  if (!b.fin) return { kind: 'scheduled', message: i18n.t('profile.alerts.leaveScheduledMsgNoDate', { name: boxName }) };
  const date = new Date(b.fin).toLocaleDateString(dateLocale(), {
    day: 'numeric', month: 'long', year: 'numeric', timeZone: 'Europe/Paris',
  });
  return { kind: 'scheduled', message: i18n.t('profile.alerts.leaveScheduledMsg', { name: boxName, date }) };
}

/**
 * Le moyen de paiement dans la langue de l'app : le site l'envoie en français
 * (« Carte •••• 4242 », « Prélèvement SEPA •••• 1234 »). Un texte inconnu est
 * rendu tel quel.
 */
export function paymentMethodLabel(text: string | null): string | null {
  if (!text) return null;
  const card = /^Carte •••• (\d{4})$/.exec(text);
  if (card) return i18n.t('membership.payment.card', { last4: card[1] });
  const sepa = /^Prélèvement SEPA •••• (\d{4})$/.exec(text);
  if (sepa) return i18n.t('membership.payment.sepa', { last4: sepa[1] });
  return text;
}

/** « 49 € / mois » ; les formules d'abonnement sont mensuelles (prix Stripe `interval: 'month'`). */
export function monthlyPrice(cents: number): string {
  const amount = formatNumber(cents / 100, { maximumFractionDigits: cents % 100 ? 2 : 0, minimumFractionDigits: cents % 100 ? 2 : 0 });
  return i18n.t('membership.pricePerMonth', { amount });
}
