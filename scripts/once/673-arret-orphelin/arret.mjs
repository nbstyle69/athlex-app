#!/usr/bin/env node
/**
 * #673 PR 6 : arrête, à la fin de sa période, L'abonnement orphelin de la Box 1
 * (abonnement Stripe vivant dont l'adhésion a disparu de box_members).
 * Script à usage unique, pas une migration.
 *
 *   PROD_DB_URL=… STRIPE_SECRET_KEY=… node scripts/once/673-arret-orphelin/arret.mjs              → simulation
 *   PROD_DB_URL=… STRIPE_SECRET_KEY=… node scripts/once/673-arret-orphelin/arret.mjs --appliquer  → arrêt
 *
 * - Box 1 : la première box créée qui a un compte connecté (numérotation du rapport de lecture #673).
 * - Base : lecture seule (SET default_transaction_read_only = on, vérifié). Aucune écriture en base,
 *   aucun e-mail, aucune notification.
 * - Stripe : GET seulement, sauf avec --appliquer : un seul POST, mêmes paramètres et même clé
 *   d'idempotence que la route du Manager (fin de période, athlex_arret = adherent), puis relecture.
 * - Ne fait RIEN (code 2) si : zéro ou plusieurs orphelins, déjà en fin de période, échéancier attaché,
 *   compte ou abonnement qui n'est pas celui de la Box 1, fin de période inconnue.
 * - La sortie ne contient aucun identifiant (ni box, ni compte, ni abonnement, ni client, ni e-mail).
 * --appliquer : seulement sur le feu vert de Nab, une seule fois.
 */
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';

const { VIVANTS, decider, PARAMS_ARRET, champs, ecarts } = createRequire(import.meta.url)('./logique.js');

const APPLIQUER = process.argv.slice(2).includes('--appliquer');
const DB_URL = process.env.PROD_DB_URL ?? '';
const CLE = process.env.STRIPE_SECRET_KEY ?? '';
// Même version que le Manager (`lib/stripeSubscription.ts`, STRIPE_API_VERSION).
const STRIPE_VERSION = '2026-03-25.dahlia';
const dire = (m) => console.log(m);

function lire(sql) {
  let out;
  // Le message d'execFileSync contient la ligne de commande, donc l'URL et son mot de passe : on ne le montre pas.
  try { out = execFileSync('psql', [DB_URL, '-X', '-q', '-tA', '-F', '|', '-v', 'ON_ERROR_STOP=1',
    '-c', 'SET default_transaction_read_only = on',
    '-c', sql], { encoding: 'utf8', env: { ...process.env, PGCLIENTENCODING: 'UTF8' }, stdio: ['ignore', 'pipe', 'pipe'] }); } catch (e) { throw new Error(`lecture de la base impossible (psql, code ${e.status ?? '?'})`); }
  return out.split('\n').map((l) => l.replace(/\r$/, '')).filter(Boolean).map((l) => l.split('|'));
}

async function stripe(methode, chemin, { compte, cle, params } = {}) {
  const headers = { Authorization: `Bearer ${CLE}`, 'Stripe-Version': STRIPE_VERSION };
  if (compte) headers['Stripe-Account'] = compte;
  if (cle) headers['Idempotency-Key'] = cle;
  let body;
  if (params) { headers['Content-Type'] = 'application/x-www-form-urlencoded'; body = new URLSearchParams(params).toString(); }
  const r = await fetch(`https://api.stripe.com${chemin}`, { method: methode, headers, body });
  const j = await r.json().catch(() => ({}));
  // Ni chemin ni message Stripe : ils contiennent des identifiants.
  if (!r.ok) throw new Error(`Stripe ${methode} : HTTP ${r.status} ${j?.error?.code ?? j?.error?.type ?? ''}`.trim());
  return j;
}

async function tousLesAbonnements(compte) {
  const tous = [];
  for (let apres = null; ;) {
    const q = new URLSearchParams({ status: 'all', limit: '100', ...(apres ? { starting_after: apres } : {}) });
    const page = await stripe('GET', `/v1/subscriptions?${q}`, { compte });
    tous.push(...page.data);
    if (!page.has_more) return tous;
    apres = page.data[page.data.length - 1].id;
  }
}

const tableau = (avant, apres) => {
  const a = champs(avant); const b = apres ? champs(apres) : null;
  return Object.keys(a).map((k) => `  ${k.padEnd(22)} ${String(a[k]).padEnd(12)}${b ? ` → ${b[k]}` : ''}`).join('\n');
};

async function main() {
  if (!DB_URL || !CLE) throw new Error('PROD_DB_URL et STRIPE_SECRET_KEY sont requises.');
  dire(`Mode : ${APPLIQUER ? 'APPLICATION (--appliquer)' : 'SIMULATION (aucune écriture)'}`);

  const [box] = lire(`SELECT id, stripe_account_id, current_setting('transaction_read_only')
    FROM public.boxes WHERE stripe_account_id IS NOT NULL ORDER BY created_at, id LIMIT 1`);
  if (box && box[2] !== 'on') throw new Error('La lecture de la base n’est pas en lecture seule : arrêt.');
  const rattaches = new Set(lire(`SELECT DISTINCT stripe_subscription_id FROM public.box_members
    WHERE stripe_subscription_id IS NOT NULL`).map((l) => l[0]));
  dire(`Base : lecture seule vérifiée ; Box 1 ${box ? 'trouvée' : 'INTROUVABLE'} ; abonnements portés par une adhésion : ${rattaches.size}`);
  const boxLue = box ? { id: box[0], stripe_account_id: box[1] } : null;

  const compte = boxLue ? await stripe('GET', `/v1/accounts/${encodeURIComponent(boxLue.stripe_account_id)}`) : null;
  const abonnements = compte ? await tousLesAbonnements(compte.id) : [];
  const vivants = abonnements.filter((s) => VIVANTS.includes(s.status));
  dire(`Stripe : compte connecté ${compte ? 'lu' : 'non lu'} ; abonnements ${abonnements.length}, vivants ${vivants.length}, `
    + `orphelins ${vivants.filter((s) => !rattaches.has(s.id)).length} ; livemode ${vivants[0]?.livemode ?? abonnements[0]?.livemode ?? 'inconnu'}`);

  const d = decider({ box: boxLue, compte, abonnements, rattaches });
  if (d.refus) {
    dire(`RIEN N'EST FAIT : ${d.refus}${d.nombre ? ` (${d.nombre})` : ''}.`);
    return 2;
  }
  const fin = new Date(d.fin * 1000).toISOString();
  dire(`Orphelin unique de la Box 1 : gardes passées. Fin de période : ${fin} (${new Date(d.fin * 1000).toLocaleDateString('fr-FR', { timeZone: 'Europe/Paris', day: 'numeric', month: 'long', year: 'numeric' })}, heure de Paris).`);
  if (!APPLIQUER) {
    dire(`Avant :\n${tableau(d.abonnement)}`);
    dire('SIMULATION : rien n’a été écrit. Avec --appliquer, l’abonnement serait arrêté à la fin de cette période.');
    return 0;
  }

  const chemin = `/v1/subscriptions/${encodeURIComponent(d.abonnement.id)}`;
  await stripe('POST', chemin, { compte: compte.id, cle: d.cle, params: PARAMS_ARRET });
  const apres = await stripe('GET', chemin, { compte: compte.id });
  dire(`Avant → après (relu chez Stripe) :\n${tableau(d.abonnement, apres)}`);
  const e = ecarts(d.abonnement, apres);
  if (e.length) { dire(`ANOMALIE : ${e.join(' ; ')}.`); return 1; }
  dire('APPLIQUÉ : arrêt en fin de période posé, rien d’autre de changé.');
  return 0;
}

main().then((code) => { process.exitCode = code; }).catch((err) => {
  console.error(`ERREUR : ${err.message.split('\n')[0]}`);
  process.exitCode = 1;
});
