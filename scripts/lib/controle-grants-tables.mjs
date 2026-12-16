/**
 * Contrôle des grants de *tables* du schéma public — lot 5-E.
 *
 * Partagé par les deux lecteurs, comme la liste blanche des EXECUTE : à gauche
 * `test-grants.mjs` sur la pile jetable (il prouve ce que nos migrations
 * produisent), à droite `audit-grants-prod.mjs` sur la production (il prouve ce
 * que la base *est*, y compris un grant posé à la main depuis le SQL editor).
 * Deux copies du même contrôle divergeraient, et la plus permissive deviendrait
 * la vraie.
 *
 * L'angle mort qu'il ferme : l'audit nocturne énumérait les EXECUTE des
 * fonctions et les privilèges par défaut des fonctions. Les grants de *tables*
 * n'y figuraient pas — d'où 101 tables où `anon` détenait INSERT/UPDATE/DELETE
 * /TRUNCATE sans qu'aucun contrôle ne le dise.
 *
 * Deux temps, comme pour les fonctions :
 *   T1..T3  l'état d'aujourd'hui, table par table, depuis le catalogue ;
 *   T4..T5  ce qui naîtra demain, depuis `pg_default_acl` — parce que les 101
 *           tables n'étaient pas un résidu mais le *défaut* du schéma, et
 *           qu'une révocation sans changement de défaut est un instantané.
 *
 * T6/T7 sont des contre-exemples, et ils pèsent autant que les refus : une
 * révocation massive sans contrôle positif est indistinguable d'une panne
 * massive. Si `authenticated` perdait ses écritures ou `anon` ses lectures,
 * T1 resterait vert.
 */

import {
  ANON_TABLE_WRITE_WHITELIST,
  PRIVILEGES_INTERDITS_ANON,
  PRIVILEGES_INTERDITS_AUTHENTICATED,
} from './anon-whitelist.mjs';

/** Seuil des contre-exemples : le décor réel en compte plus de 110. */
const PLANCHER_TABLES = 100;

/**
 * Tables que seules des fonctions serveur écrivent : ni `anon` ni
 * `authenticated` n'y détiennent d'écriture, et la RLS y est active. T6
 * accepte que `authenticated` écrive presque partout ; ces tables-là sont
 * l'exception, et une exception se nomme.
 */
const TABLES_ECRITURE_SERVEUR = new Map([
  ['box_member_alerts', 'alertes au gérant — écrites par le déclencheur de 20270133, '
    + 'résolues par resoudre_alerte_membre()'],
  ['box_programming_invitations', 'invitations box → box (#461) — écrites par les seules fonctions '
    + '*_programming_invitation de 20270167'],
  ['message_read_markers', 'dernière lecture des messages (#703) — écrite par la seule fonction '
    + 'mark_messages_seen() de 20270176'],
]);

/**
 * T14, T15… : tables entièrement fermées aux clients — ni lecture ni écriture
 * pour `anon` et `authenticated`, RLS active sans aucune règle, et les
 * fonctions de déclencheur qui les remplissent (`declencheurs`, par préfixe de
 * nom) existent et ne sont exécutables par aucun client. Lu par oid, sans
 * résoudre de nom dans `internal`.
 */
const TABLES_FERMEES = [
  {
    id: 'T14',
    table: 'box_manager_notifications',
    declencheurs: 'trg_notif_gerant_',
    nbDeclencheurs: 7, // 20270143 : cinq ; 20270147 : demande de changement de formule ; 20270175 : départ de l'adhérent (sur le journal des actions)
    libelle: 'la file des notifications du gérant est fermée aux clients',
    risque: 'un membre lit qui paie, qui est en impayé et qui rejoint la box, ou '
      + 'met en file une notification signée AthleX au gérant. Rejoue 20270143.',
  },
];

/**
 * T20 : fonctions de public réservées à la clé serveur — EXECUTE à
 * `service_role`, à personne d'autre (ni `anon`, ni `authenticated`, ni
 * PUBLIC). Un GRANT à un client fait échouer l'audit.
 */
const FONCTIONS_SERVEUR = new Map([
  ['langues_destinataires(uuid[])', 'langue de chaque compte pour les push et e-mails (20270161) : '
    + 'un client lirait la langue de n\'importe quel compte'],
]);

/**
 * Exceptions à T3 : droits d'écriture de *colonne* accordés exprès à
 * `authenticated`, pour qu'une colonne voisine reste fermée. Exactement ces
 * colonnes et ces privilèges ; tout autre grant de colonne fait échouer T3.
 * T21 vérifie que les colonnes `fermees` ne sont écrites par aucun client.
 */
const COLONNES_ECRITURE_CLIENT = new Map([
  ['athlete_badges', {
    colonnes: ['achieved_at', 'athlete_id', 'badge_key', 'id'],
    privileges: ['INSERT', 'UPDATE'],
    fermees: ['seen_at'],
    raison: 'badges vus (#702, 20270178) : la règle badges_admin_write laisse un admin de box '
      + 'écrire les badges de ses athlètes ; seen_at n\'est écrit que par mark_badges_seen()',
  }],
]);

/** Bits de `pg_trigger.tgtype`. */
const TG = { ROW: 1, BEFORE: 2, INSERT: 4, DELETE: 8, UPDATE: 16 };

/**
 * T11, T12… : les gardes par déclencheur qui ferment une écriture que la RLS
 * laisse passer (`authenticated` a l'écriture de la table et la règle y
 * autorise le gérant ou le co-gérant). Chacune doit exister, être active,
 * s'exécuter BEFORE, ligne par ligne, sur ses événements et ses colonnes
 * (`colonnes` vide : toutes les colonnes, aucun `UPDATE OF`), avoir une
 * fonction qu'aucun client n'exécute et un corps qui contrôle encore ce qu'il
 * doit. Lu par oid, sans résoudre de nom dans `internal` (le rôle d'audit n'y a
 * pas l'USAGE).
 */
const GARDES_DECLENCHEUR = [
  {
    id: 'T11',
    table: 'boxes',
    declencheur: 'trg_boxes_garde_archivage',
    evenements: ['UPDATE'],
    colonnes: ['archive_scheduled_at', 'archive_scheduled_by', 'archived_at', 'archived_by'],
    corps: ['BOX_ARCHIVAGE_RESERVE', 'NEW.archive_scheduled_at', 'NEW.archive_scheduled_by',
      'NEW.archived_at', 'NEW.archived_by'],
    libelle: 'l\'état d\'archivage de `boxes` n\'est écrit que par le serveur',
    risque: 'un gérant programme, lève ou efface l\'archivage de sa box depuis le '
      + 'navigateur. Rejoue 20270130.',
  },
  {
    id: 'T12',
    table: 'box_members',
    declencheur: 'trg_box_members_garde_cogerant',
    evenements: ['INSERT', 'UPDATE', 'DELETE'],
    colonnes: [],
    // Le tuple gardé en entier : `NEW.status` apparaît aussi dans la renonciation.
    corps: ['MEMBRE_ROLE_COGERANT_RESERVE', 'is_box_owner(',
      'ROW(NEW.role, NEW.member_id, NEW.box_id, NEW.status)'],
    libelle: 'seul le gérant principal donne ou retire le rôle co-gérant',
    risque: 'un co-gérant nomme un autre co-gérant, qui aura accès à l\'argent, ou '
      + 'retire ce rôle à un autre. Rejoue 20270139.',
  },
  {
    id: 'T13',
    table: 'box_notifications',
    declencheur: 'trg_box_notifications_garde_resultat',
    evenements: ['INSERT', 'UPDATE'],
    colonnes: [],
    corps: ['NOTIF_RESULTAT_RESERVE', 'NEW.delivered_count IS NOT NULL',
      'NEW.delivered_count IS DISTINCT FROM OLD.delivered_count'],
    libelle: 'le résultat d\'un envoi de notification n\'est écrit que par le serveur',
    risque: 'un gérant ou un co-gérant invente ou réécrit le nombre d\'appareils '
      + 'atteints par sa notification. Rejoue 20270142.',
  },
  {
    id: 'T16',
    table: 'boxes',
    declencheur: 'trg_boxes_garde_renouvellement_comptoir',
    evenements: ['INSERT', 'UPDATE'],
    colonnes: ['allow_counter_renewal'],
    corps: ['BOX_REGLAGE_RESERVE', 'NEW.allow_counter_renewal IS DISTINCT FROM OLD.allow_counter_renewal'],
    libelle: 'le réglage de renouvellement au comptoir de `boxes` n\'est écrit que par le serveur',
    risque: 'un gérant autorise lui-même le renouvellement au comptoir depuis le '
      + 'navigateur et garde ses membres hors du paiement en ligne. Rejoue 20270151.',
  },
];

/**
 * Nombre d'assertions exécutées par ce contrôle.
 *
 * T4 en compte une par rôle **propriétaire** de tables, et T5 exige qu'il n'y
 * en ait qu'un : deux propriétaires feraient dépasser l'attendu, et le
 * décompte le dirait au lieu de le taire.
 */
export const ASSERTIONS_GRANTS_TABLES = 9 + TABLES_ECRITURE_SERVEUR.size + GARDES_DECLENCHEUR.length
  + TABLES_FERMEES.length + 3 + 2 + FONCTIONS_SERVEUR.size
  + [...COLONNES_ECRITURE_CLIENT.values()].reduce((n, t) => n + t.fermees.length, 0); // T1..T9, T10 par table, T11..T13 et T16 par garde, T14 par table fermée, T15, T17, T18, T19a, T19b, T20 par fonction, T21 par colonne fermée

const PRIV_LISTE = privs => privs.map(p => `'${p}'`).join(', ');

/**
 * @param {(sql: string) => string[][]} query  lecteur de catalogue (psql)
 * @param {(label: string, ok: boolean, detail?: string) => void} assert
 */
export function controlerGrantsTables(query, assert) {
  // ── T1 : `anon` n'écrit dans aucune table ──────────────────────────────────
  const ecrituresAnon = query(`
    select c.relname, string_agg(distinct a.privilege_type, ',' order by a.privilege_type)
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace,
         lateral aclexplode(c.relacl) a
    where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and a.grantee = 'anon'::regrole::oid
      and a.privilege_type in (${PRIV_LISTE(PRIVILEGES_INTERDITS_ANON)})
    group by 1 order by 1
  `);

  const horsListeAnon = ecrituresAnon.filter(([t]) => !ANON_TABLE_WRITE_WHITELIST.has(t));

  assert(
    'T1 — `anon` ne détient aucun privilège d\'écriture sur les tables de public',
    horsListeAnon.length === 0,
    horsListeAnon.length
      ? `${horsListeAnon.length} table(s) : `
        + horsListeAnon.slice(0, 12).map(([t, p]) => `${t} (${p})`).join(', ')
        + (horsListeAnon.length > 12 ? ', …' : '') + '\n'
        + '       → la clé anon est publique par nature (elle est dans le bundle '
        + 'de l\'app) : ces écritures ne dépendent plus que de la RLS. Révoque, ou '
        + 'inscris la table dans ANON_TABLE_WRITE_WHITELIST avec sa raison.'
      : '',
  );

  // ── T2 : `authenticated` ne détient ni TRUNCATE ni DDL ─────────────────────
  // TRUNCATE ne passe pas par la RLS : un seul appel vide la table. PostgREST
  // ne l'émet pas, donc le risque était latent — un grant sans usage est un
  // grant qu'on ne relit plus.
  const interditsAuth = query(`
    select c.relname, string_agg(distinct a.privilege_type, ',' order by a.privilege_type)
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace,
         lateral aclexplode(c.relacl) a
    where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and a.grantee = 'authenticated'::regrole::oid
      and a.privilege_type in (${PRIV_LISTE(PRIVILEGES_INTERDITS_AUTHENTICATED)})
    group by 1 order by 1
  `);

  assert(
    `T2 — \`authenticated\` ne détient ${PRIVILEGES_INTERDITS_AUTHENTICATED.join('/')} sur aucune table`,
    interditsAuth.length === 0,
    interditsAuth.length
      ? `${interditsAuth.length} table(s) : `
        + interditsAuth.slice(0, 12).map(([t, p]) => `${t} (${p})`).join(', ')
        + (interditsAuth.length > 12 ? ', …' : '')
      : '',
  );

  // ── T3 : aucun grant de *colonne* n'a survécu au revoke de table ───────────
  // Le piège du lot 0-bis : `REVOKE ... ON TABLE` ne retire pas un grant posé
  // sur une colonne. Le contrôle regarde donc `pg_attribute.attacl`, pas
  // seulement `pg_class.relacl` — sinon il validerait une fermeture qui n'a
  // pas eu lieu.
  const colonnes = query(`
    select c.relname || '.' || att.attname || ' → ' || a.grantee::regrole::text
           || ' (' || a.privilege_type || ')', c.relname, att.attname, a.grantee::regrole::text, a.privilege_type
    from pg_attribute att
    join pg_class c on c.oid = att.attrelid
    join pg_namespace n on n.oid = c.relnamespace,
         lateral aclexplode(att.attacl) a
    where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and a.grantee in ('anon'::regrole::oid, 'authenticated'::regrole::oid)
      and a.privilege_type <> 'SELECT'
    order by 1
  `).filter(([, table, colonne, role, privilege]) => {
    const exception = COLONNES_ECRITURE_CLIENT.get(table);
    return !(exception && role === 'authenticated' && exception.colonnes.includes(colonne)
      && exception.privileges.includes(privilege));
  }).map(r => r[0]);

  assert(
    'T3 — aucun grant d\'écriture de colonne pour `anon` ou `authenticated` '
      + `(hors ${[...COLONNES_ECRITURE_CLIENT.keys()].join(', ')})`,
    colonnes.length === 0,
    colonnes.length ? `${colonnes.length} : ${colonnes.join(', ')}` : '',
  );

  // ── T4 : ce qui naîtra demain ─────────────────────────────────────────────
  // T1 constate aujourd'hui. Sans T4, la prochaine table naîtrait ouverte : le
  // défaut du schéma accordait l'ensemble des écritures à `anon`, donc les 101
  // tables n'étaient pas un accident, elles étaient la règle.
  //
  // Le contrôle porte sur les rôles qui **possèdent** des tables, pas sur tous
  // ceux qui pourraient en créer : c'est le propriétaire des tables existantes
  // qui créera la suivante. Un rôle au défaut ouvert qui ne crée jamais rien
  // est inoffensif — et T5 vérifie qu'il n'y en a qu'un, sinon l'inventaire
  // aurait un angle mort de plus.
  const proprietaires = query(`
    select distinct c.relowner::regrole::text,
           coalesce((select string_agg(distinct a.grantee::regrole::text || ':' || a.privilege_type, ',')
                     from pg_default_acl d, aclexplode(d.defaclacl) a
                     where d.defaclrole = c.relowner and d.defaclobjtype = 'r'
                       and d.defaclnamespace = 'public'::regnamespace::oid
                       and ((a.grantee = 'anon'::regrole::oid
                             and a.privilege_type in (${PRIV_LISTE(PRIVILEGES_INTERDITS_ANON)}))
                         or (a.grantee = 'authenticated'::regrole::oid
                             and a.privilege_type in (${PRIV_LISTE(PRIVILEGES_INTERDITS_AUTHENTICATED)})))), '')
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
    order by 1
  `);

  for (const [role, ouverts] of proprietaires) {
    assert(
      `T4 — une table créée par \`${role}\` dans public naîtra sans écriture pour \`anon\``,
      ouverts === '',
      `privilèges par défaut encore ouverts : ${ouverts}\n`
        + `       → ALTER DEFAULT PRIVILEGES FOR ROLE ${role} IN SCHEMA public `
        + 'REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLES FROM anon.',
    );
  }

  // ── T5 : un seul propriétaire, donc un seul défaut à surveiller ────────────
  assert(
    `T5 — les tables de public ont un unique propriétaire (${proprietaires.map(p => p[0]).join(', ') || '—'})`,
    proprietaires.length === 1,
    proprietaires.length === 0
      ? 'aucune table dans public : requête suspecte, pas base rassurante.'
      : 'plusieurs propriétaires : chacun porte son propre défaut, et celui '
        + 'd\'un rôle de plateforme n\'est pas modifiable depuis `postgres`. '
        + 'Recrée ces tables sous le propriétaire habituel, ou ce contrôle doit '
        + 'compter une assertion par rôle.',
  );

  // ── T6 / T7 : les contre-exemples ─────────────────────────────────────────
  const [[ecrituresConservees]] = query(`
    select count(*)::text from (
      select c.oid
      from pg_class c join pg_namespace n on n.oid = c.relnamespace,
           lateral aclexplode(c.relacl) a
      where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
        and a.grantee = 'authenticated'::regrole::oid
        and a.privilege_type in ('INSERT', 'UPDATE', 'DELETE')
      group by c.oid
    ) t
  `);

  assert(
    `T6 — \`authenticated\` conserve ses écritures (${ecrituresConservees} tables, ≥ ${PLANCHER_TABLES})`,
    Number(ecrituresConservees) >= PLANCHER_TABLES,
    'la révocation a mordu sur le rôle connecté : l\'app ne peut plus rien '
      + 'écrire. T1 resterait vert — c\'est précisément le cas qu\'un contrôle '
      + 'négatif seul ne distingue pas d\'un succès.',
  );

  const [[lecturesAnon]] = query(`
    select count(*)::text from (
      select c.oid
      from pg_class c join pg_namespace n on n.oid = c.relnamespace,
           lateral aclexplode(c.relacl) a
      where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
        and a.grantee = 'anon'::regrole::oid and a.privilege_type = 'SELECT'
      group by c.oid
    ) t
  `);

  assert(
    `T7 — \`anon\` conserve ses lectures publiques (${lecturesAnon} relations, ≥ ${PLANCHER_TABLES})`,
    Number(lecturesAnon) >= PLANCHER_TABLES,
    'les lectures anonymes ont sauté avec les écritures : l\'annuaire /box, '
      + '/classement et les pages publiques sont muets.',
  );

  // ── T8 : une vue lue par `anon` évalue la RLS de ses tables ────────────────
  // Une vue sans `security_invoker` s'exécute avec les droits de son
  // propriétaire : la RLS des tables sous-jacentes n'est jamais évaluée, et le
  // grant SELECT accordé à `anon` sert donc des lignes que la table refuse.
  // C'est ainsi que la composition des groupes de messagerie et les volumes de
  // répétitions par athlète étaient lisibles à la clé publique du bundle. La
  // règle n'interdit pas les vues publiques — /classement en est une — elle
  // exige qu'elles emprunte l'identité de l'appelant.
  const vuesAnonEmprunt = query(`
    select c.relname
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace,
         lateral aclexplode(c.relacl) a
    where n.nspname = 'public' and c.relkind in ('v', 'm')
      and a.grantee = 'anon'::regrole::oid and a.privilege_type = 'SELECT'
      and not coalesce(array_to_string(c.reloptions, ',') like '%security_invoker=true%', false)
    group by 1 order by 1
  `).map(r => r[0]);

  assert(
    'T8 — toute vue de public lisible par `anon` porte `security_invoker=true`',
    vuesAnonEmprunt.length === 0,
    vuesAnonEmprunt.length
      ? `${vuesAnonEmprunt.length} vue(s) : ${vuesAnonEmprunt.join(', ')}\n`
        + '       → elles servent les lignes avec les droits de leur '
        + 'propriétaire, RLS non évaluée. Ferme le SELECT à `anon`, ou pose '
        + 'ALTER VIEW … SET (security_invoker = true).'
      : '',
  );

  // ── T9 : les triggers de vue portent leur propre autorisation ─────────────
  // Le privilège d'exécution d'une fonction de trigger n'est vérifié qu'à sa
  // création, jamais à son déclenchement : un trigger `INSTEAD OF` en
  // `SECURITY DEFINER` sur une vue est un chemin d'écriture qui traverse la
  // RLS sans la lire. La garde doit être *dans* la fonction.
  //
  // Et elle doit y être avec le bon helper : dans une fonction `SECURITY
  // DEFINER`, `current_user` est le propriétaire, donc `is_privileged_backend()`
  // — qui lit `current_user` — est vrai pour tout appelant et n'autorise rien
  // du tout. `request_is_backend()` lit le rôle du JWT. Le contrôle refuse le
  // premier ici, sinon une garde présente mais inerte passerait pour une garde.
  const triggersVues = query(`
    select c.relname || '.' || p.proname,
           case
             when pg_get_functiondef(p.oid) like '%is_privileged_backend%'
               then 'garde inerte (is_privileged_backend dans une fonction DEFINER)'
             when pg_get_functiondef(p.oid) like '%is_box_owner_admin%'
               or pg_get_functiondef(p.oid) like '%is_box_owner_member%'
               or pg_get_functiondef(p.oid) like '%is_box_admin%'
               then 'ok'
             else 'aucune autorisation dans le corps'
           end
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    join pg_proc p on p.oid = t.tgfoid
    where n.nspname = 'public' and c.relkind in ('v', 'm')
      and not t.tgisinternal and p.prosecdef
    order by 1
  `);

  const triggersNus = triggersVues.filter(([, etat]) => etat !== 'ok');

  assert(
    `T9 — les triggers \`SECURITY DEFINER\` des vues de public portent une garde (${triggersVues.length} contrôlé(s))`,
    triggersNus.length === 0,
    triggersNus.length
      ? triggersNus.map(([nom, etat]) => `${nom} : ${etat}`).join(', ') + '\n'
        + '       → ce chemin écrit dans la table sous-jacente sans que sa RLS '
        + 'soit évaluée. Ajoute la garde de la table dans le corps de la '
        + 'fonction (`request_is_backend() or is_box_owner_admin(box_id)`).'
      : '',
  );

  controlerTablesEcritureServeur(query, assert);
  for (const garde of GARDES_DECLENCHEUR) controlerGardeDeclencheur(query, assert, garde);
  for (const t of TABLES_FERMEES) controlerTableFermee(query, assert, t);
  controlerChangementFormule(query, assert);
  controlerComptoirDuree(query, assert);
  controlerFileAvisMembre(query, assert);
  controlerHelpersFermes(query, assert);
  controlerSecdefSansGarde(query, assert);
  controlerFonctionsServeur(query, assert);
  controlerColonnesFermees(query, assert);
}

/** T21 : les colonnes `fermees` de COLONNES_ECRITURE_CLIENT, écrites par aucun client. */
function controlerColonnesFermees(query, assert) {
  for (const [table, { fermees, raison }] of COLONNES_ECRITURE_CLIENT) {
    for (const colonne of fermees) {
      const [[etat]] = query(`
        select coalesce((select coalesce(nullif(concat_ws(',',
                           case when has_column_privilege('anon', att.attrelid, att.attnum, 'INSERT') then 'anon:INSERT' end,
                           case when has_column_privilege('anon', att.attrelid, att.attnum, 'UPDATE') then 'anon:UPDATE' end,
                           case when has_column_privilege('authenticated', att.attrelid, att.attnum, 'INSERT') then 'authenticated:INSERT' end,
                           case when has_column_privilege('authenticated', att.attrelid, att.attnum, 'UPDATE') then 'authenticated:UPDATE' end), ''), 'fermee')
                         from pg_attribute att
                         where att.attrelid = to_regclass('public.${table}') and att.attname = '${colonne}'
                           and not att.attisdropped), 'absente')
      `);
      assert(
        `T21 — \`${table}.${colonne}\` n'est écrite par aucun client`,
        etat === 'fermee',
        etat === 'absente'
          ? 'colonne absente : la migration qui la crée n\'est pas appliquée.'
          : `écrite par : ${etat}\n       → ${raison}. Retire le droit de table, redonne les seules colonnes listées.`,
      );
    }
  }
}

function controlerFonctionsServeur(query, assert) {
  for (const [signature, raison] of FONCTIONS_SERVEUR) {
    const [[etat]] = query(`
      select coalesce((select concat_ws(',',
                         case when has_function_privilege('service_role', p.oid, 'EXECUTE') then 'service_role' end,
                         case when has_function_privilege('anon', p.oid, 'EXECUTE') then 'anon' end,
                         case when has_function_privilege('authenticated', p.oid, 'EXECUTE') then 'authenticated' end,
                         case when exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0) then 'PUBLIC' end)
                       from pg_proc p where p.oid = to_regprocedure('public.${signature}')), 'absente')
    `);

    assert(
      `T20 — \`${signature}\` n'est exécutable que par service_role`,
      etat === 'service_role',
      etat === 'absente'
        ? 'fonction absente : la migration qui la crée n\'est pas appliquée, ou sa signature a changé.'
        : `exécutable par : ${etat || 'personne'}\n`
          + `       → ${raison}. REVOKE ALL ON FUNCTION public.${signature} FROM PUBLIC, anon, authenticated ; `
          + `GRANT EXECUTE … TO service_role.`,
    );
  }
}

/**
 * T10 : une assertion par table de TABLES_ECRITURE_SERVEUR — table présente,
 * RLS active, aucune écriture de table ni de colonne pour les rôles clients.
 */
function controlerTablesEcritureServeur(query, assert) {
  for (const [table, raison] of TABLES_ECRITURE_SERVEUR) {
    const [[present, rls, ecritures]] = query(`
      select count(c.oid)::text,
             coalesce(bool_or(c.relrowsecurity), false)::text,
             coalesce((select string_agg(distinct r || ':' || p, ',')
                       from unnest(array['anon', 'authenticated']) r,
                            unnest(array['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) p
                       where to_regclass('public.${table}') is not null
                         and (has_table_privilege(r, 'public.${table}', p)
                              or (p in ('INSERT', 'UPDATE')
                                  and has_any_column_privilege(r, 'public.${table}', p)))), '')
      from pg_class c
      where c.oid = to_regclass('public.${table}')
    `);

    assert(
      `T10 — \`${table}\` n'est écrite que par le serveur (${raison})`,
      present === '1' && rls === 'true' && ecritures === '',
      present !== '1'
        ? 'table absente : la migration qui la crée n\'est pas appliquée, ou elle a été renommée.'
        : rls !== 'true'
          ? 'RLS désactivée.'
          : `écritures client : ${ecritures} → REVOKE INSERT, UPDATE, DELETE, TRUNCATE `
            + `ON public.${table} FROM anon, authenticated.`,
    );
  }
}

function controlerGardeDeclencheur(query, assert, g) {
  const bits = TG.ROW | TG.BEFORE | g.evenements.reduce((m, e) => m | TG[e], 0);
  const lignes = query(`
    select t.tgenabled::text,
           ((t.tgtype & ${bits}) = ${bits})::text,
           coalesce((select string_agg(a.attname, ',' order by a.attname)
                     from pg_attribute a
                     where a.attrelid = t.tgrelid and a.attnum = any(t.tgattr::int2[])), ''),
           n.nspname || '.' || p.proname,
           (has_function_privilege('anon', p.oid, 'EXECUTE')
            or has_function_privilege('authenticated', p.oid, 'EXECUTE'))::text,
           (${g.corps.map(c => `strpos(p.prosrc, '${c}') > 0`).join(' and ')})::text
    from pg_trigger t
    join pg_proc p on p.oid = t.tgfoid
    join pg_namespace n on n.oid = p.pronamespace
    where t.tgrelid = to_regclass('public.${g.table}') and t.tgname = '${g.declencheur}'
  `);

  const [actif, forme, colonnes, fonction, execClient, corps] = lignes[0] ?? [];
  const couvertes = colonnes ? colonnes.split(',') : [];
  const manquantes = g.colonnes.filter(c => !couvertes.includes(c));
  const ecarts = lignes.length !== 1 ? ['déclencheur absent']
    : [
      ...(['O', 'A'].includes(actif) ? [] : [`désactivé (tgenabled=${actif})`]),
      ...(forme === 'true' ? [] : [`pas BEFORE ${g.evenements.join(' OR ')} FOR EACH ROW`]),
      ...(manquantes.length ? [`colonnes non couvertes : ${manquantes.join(', ')}`] : []),
      ...(g.colonnes.length === 0 && couvertes.length
        ? [`limité à UPDATE OF ${colonnes} (attendu : toutes les colonnes)`] : []),
      ...(execClient === 'false' ? [] : [`${fonction} exécutable par un rôle client`]),
      ...(corps === 'true' ? [] : [`${fonction} ne contrôle plus ${g.corps.join(', ')}`]),
    ];

  assert(
    `${g.id} — ${g.libelle} (${g.declencheur})`,
    ecarts.length === 0,
    ecarts.join(' ; ') + '\n'
      + `       → sans cette garde, ${g.risque}`,
  );
}

function controlerTableFermee(query, assert, t) {
  const [[present, rls, regles, droits, declencheurs, execClient]] = query(`
    select count(c.oid)::text,
           coalesce(bool_or(c.relrowsecurity), false)::text,
           (select count(*) from pg_policies where schemaname = 'public' and tablename = '${t.table}')::text,
           coalesce((select string_agg(distinct r || ':' || p, ',')
                     from unnest(array['anon', 'authenticated']) r,
                          unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
                     where to_regclass('public.${t.table}') is not null
                       and (has_table_privilege(r, 'public.${t.table}', p)
                            or (p in ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES')
                                and has_any_column_privilege(r, 'public.${t.table}', p)))), ''),
           (select count(*) from pg_trigger tg where tg.tgname like '${t.declencheurs}%' and not tg.tgisinternal)::text,
           coalesce((select string_agg(distinct pr.proname, ',')
                     from pg_trigger tg join pg_proc pr on pr.oid = tg.tgfoid
                     where tg.tgname like '${t.declencheurs}%'
                       and (has_function_privilege('anon', pr.oid, 'EXECUTE')
                            or has_function_privilege('authenticated', pr.oid, 'EXECUTE'))), '')
    from pg_class c
    where c.oid = to_regclass('public.${t.table}')
  `);

  const ecarts = present !== '1' ? ['table absente : la migration qui la crée n\'est pas appliquée']
    : [
      ...(rls === 'true' ? [] : ['RLS désactivée']),
      ...(regles === '0' ? [] : [`${regles} règle(s) RLS (aucune attendue)`]),
      ...(droits === '' ? [] : [`droits client : ${droits} → REVOKE ALL ON public.${t.table} FROM anon, authenticated`]),
      ...(declencheurs === String(t.nbDeclencheurs) ? []
        : [`${declencheurs} déclencheur(s) ${t.declencheurs}* au lieu de ${t.nbDeclencheurs}`]),
      ...(execClient === '' ? [] : [`${execClient} exécutable par un rôle client`]),
    ];

  assert(
    `${t.id} — ${t.libelle} (public.${t.table})`,
    ecarts.length === 0,
    ecarts.join(' ; ') + '\n'
      + `       → sans cette fermeture, ${t.risque}`,
  );
}

/** T15 : colonnes et objets du changement de formule (20270147). */
const CHANGEMENT_FORMULE = {
  fonctions: [
    'public.request_plan_change(uuid,uuid,uuid)',
    'public.cancel_plan_change_request(uuid,uuid)',
    'public.decide_plan_change_request(uuid,uuid,boolean)',
  ],
  colonnes: ['scheduled_plan_id', 'scheduled_change_at', 'stripe_schedule_id'],
};

/**
 * T15 : le changement de formule ne s'écrit que par le serveur.
 *   - `box_plan_change_requests` : RLS active, ses deux règles de lecture et
 *     aucune autre, rien pour `anon`, `authenticated` en lecture seule ;
 *   - les trois fonctions : exécutables par `service_role`, par aucun client ;
 *   - `box_members` : les trois colonnes ne sont lues par aucun client, et la
 *     garde de facturation les couvre (liste UPDATE OF et corps) ;
 *   - `box_stripe_portal` : RLS active sans règle, aucun droit client.
 * Lu par oid ou nom qualifié de public, sans résoudre de nom dans `internal`.
 */
function controlerChangementFormule(query, assert) {
  const cf = CHANGEMENT_FORMULE;
  const droitsClient = (table, sauf) => `
    coalesce((select string_agg(distinct r || ':' || p, ',')
              from unnest(array['anon', 'authenticated']) r,
                   unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
              where to_regclass('public.${table}') is not null
                and not (r || ':' || p = '${sauf}')
                and (has_table_privilege(r, 'public.${table}', p)
                     or (p in ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES')
                         and has_any_column_privilege(r, 'public.${table}', p)))), '')`;
  const [[demandes, regles, droitsDemandes, portail, droitsPortail]] = query(`
    select coalesce((select relrowsecurity::text from pg_class where oid = to_regclass('public.box_plan_change_requests')), 'absente'),
           coalesce((select string_agg(policyname || ':' || cmd, ',' order by policyname) from pg_policies
                      where schemaname = 'public' and tablename = 'box_plan_change_requests'), ''),
           ${droitsClient('box_plan_change_requests', 'authenticated:SELECT')},
           coalesce((select relrowsecurity::text || ':'
                            || (select count(*) from pg_policies where schemaname = 'public' and tablename = 'box_stripe_portal')
                       from pg_class where oid = to_regclass('public.box_stripe_portal')), 'absente'),
           ${droitsClient('box_stripe_portal', '')}
  `);

  const fonctions = query(`
    select f, coalesce((select (has_function_privilege('anon', p.oid, 'EXECUTE')
                                or has_function_privilege('authenticated', p.oid, 'EXECUTE'))::text
                                || ':' || has_function_privilege('service_role', p.oid, 'EXECUTE')::text
                          from pg_proc p where p.oid = to_regprocedure(f)), 'absente')
    from unnest(array[${cf.fonctions.map(f => `'${f}'`).join(', ')}]) f
  `).filter(([, etat]) => etat !== 'false:true').map(([f, etat]) => `${f} (${etat})`);

  const colonnes = query(`
    select c, coalesce((select (has_column_privilege('anon', a.attrelid, a.attnum, 'SELECT')
                                or has_column_privilege('authenticated', a.attrelid, a.attnum, 'SELECT'))::text
                                || ':' || coalesce((select (a.attnum = any (t.tgattr::int2[])
                                                            and strpos(p.prosrc, 'NEW.' || c) > 0
                                                            and strpos(p.prosrc, 'OLD.' || c) > 0)::text
                                                      from pg_trigger t join pg_proc p on p.oid = t.tgfoid
                                                     where t.tgrelid = a.attrelid
                                                       and t.tgname = 'trg_box_members_garde_facturation'), 'sans garde')
                          from pg_attribute a
                          where a.attrelid = 'public.box_members'::regclass and a.attname = c and not a.attisdropped), 'absente')
    from unnest(array[${cf.colonnes.map(c => `'${c}'`).join(', ')}]) c
  `).filter(([, etat]) => etat !== 'false:true').map(([c, etat]) => `box_members.${c} (${etat})`);

  const ecarts = [
    ...(demandes === 'true' ? [] : [`box_plan_change_requests : ${demandes === 'absente' ? 'absente' : 'RLS désactivée'}`]),
    ...(regles === 'box_plan_change_requests_lecture_gerant:SELECT,box_plan_change_requests_lecture_membre:SELECT' ? []
      : [`règles de box_plan_change_requests : ${regles || 'aucune'}`]),
    ...(droitsDemandes === '' ? [] : [`droits client sur box_plan_change_requests : ${droitsDemandes}`]),
    ...(portail === 'true:0' ? [] : [`box_stripe_portal : ${portail} (attendu : RLS active, aucune règle)`]),
    ...(droitsPortail === '' ? [] : [`droits client sur box_stripe_portal : ${droitsPortail}`]),
    ...(fonctions.length ? [`fonctions (client:service_role) : ${fonctions.join(', ')}`] : []),
    ...(colonnes.length ? [`colonnes (lue par un client:couverte par la garde) : ${colonnes.join(', ')}`] : []),
  ];

  assert(
    'T15 — le changement de formule ne s\'écrit que par le serveur (box_plan_change_requests, '
      + 'box_stripe_portal, trois fonctions, colonnes programmées de box_members)',
    ecarts.length === 0,
    ecarts.join(' ; ') + '\n'
      + '       → sans cette fermeture, un membre se donne une autre formule, lit ou réécrit la '
      + 'demande d\'un autre, ou lit la configuration Stripe d\'une box. Rejoue 20270147.',
  );
}

/**
 * T17 : la durée des encaissements au comptoir (20270151) ne s'écrit que par le
 * serveur.
 *   - `internal.periode_comptoir` et `internal.box_vend_en_ligne` existent et
 *     ne sont exécutables ni par un client ni par `service_role` ;
 *   - `public._log_box_cash_payment` (chaque version) non plus : le journal ne
 *     s'écrit qu'à travers les RPC qui contrôlent le gérant ;
 *   - `box_members.cash_access_until` n'est lue par aucun client et la garde de
 *     facturation la couvre (liste UPDATE OF et corps) ;
 *   - le verrou du journal couvre la période (period_months, access_from,
 *     access_until).
 * Lu par oid et par nom de schéma, sans résoudre de nom dans `internal`.
 */
function controlerComptoirDuree(query, assert) {
  const fermees = query(`
    select f, coalesce((select string_agg(distinct r, ',')
                          from pg_proc p join pg_namespace n on n.oid = p.pronamespace,
                               unnest(array['anon', 'authenticated', 'service_role']) r
                         where n.nspname || '.' || p.proname = f and has_function_privilege(r, p.oid, 'EXECUTE')), '')
                      || ':' || (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                  where n.nspname || '.' || p.proname = f)::text
    from unnest(array['internal.periode_comptoir', 'internal.box_vend_en_ligne', 'public._log_box_cash_payment']) f
  `).filter(([, etat]) => !/^:[1-9]/.test(etat)).map(([f, etat]) => `${f} (${etat})`);

  const [[colonne, verrou]] = query(`
    select coalesce((select (has_column_privilege('anon', a.attrelid, a.attnum, 'SELECT')
                             or has_column_privilege('authenticated', a.attrelid, a.attnum, 'SELECT'))::text
                             || ':' || coalesce((select (a.attnum = any (t.tgattr::int2[])
                                                         and strpos(p.prosrc, 'NEW.cash_access_until') > 0
                                                         and strpos(p.prosrc, 'OLD.cash_access_until') > 0)::text
                                                   from pg_trigger t join pg_proc p on p.oid = t.tgfoid
                                                  where t.tgrelid = a.attrelid
                                                    and t.tgname = 'trg_box_members_garde_facturation'), 'sans garde')
                       from pg_attribute a
                      where a.attrelid = 'public.box_members'::regclass and a.attname = 'cash_access_until'
                        and not a.attisdropped), 'absente'),
           coalesce((select (strpos(p.prosrc, 'NEW.period_months') > 0 and strpos(p.prosrc, 'NEW.access_from') > 0
                             and strpos(p.prosrc, 'NEW.access_until') > 0)::text
                       from pg_trigger t join pg_proc p on p.oid = t.tgfoid
                      where t.tgrelid = 'public.box_cash_payments'::regclass
                        and t.tgname = 'box_cash_payments_append_only'), 'sans verrou')
  `);

  const ecarts = [
    ...(fermees.length ? [`fonctions (rôles qui l'exécutent:versions) : ${fermees.join(', ')}`] : []),
    ...(colonne === 'false:true' ? [] : [`box_members.cash_access_until (lue par un client:couverte par la garde) : ${colonne}`]),
    ...(verrou === 'true' ? [] : [`box_cash_payments_append_only ne verrouille plus la période (${verrou})`]),
  ];

  assert(
    'T17 — la durée des encaissements au comptoir ne s\'écrit que par le serveur (calcul de période, '
      + 'vente en ligne, journal, fin d\'accès des membres, période verrouillée)',
    ecarts.length === 0,
    ecarts.join(' ; ') + '\n'
      + '       → sans cette fermeture, un compte connecté journalise un encaissement, se donne '
      + 'une fin d\'accès ou réécrit la période payée. Rejoue 20270151.',
  );
}

/**
 * T18 : la file des messages de fin d'accès au comptoir (20270152), sur le
 * modèle de T14 (box_manager_notifications) :
 *   - `box_member_access_notices` : RLS active sans aucune règle, aucun droit
 *     pour `anon` ni `authenticated` ; `service_role` lit et n'écrit que les
 *     colonnes d'envoi (ni INSERT, ni DELETE, ni UPDATE d'une autre colonne) ;
 *   - les quatre fonctions internes qui la remplissent ou coupent l'accès
 *     existent et ne sont exécutables ni par un client ni par `service_role`.
 * Lu par oid et par nom de schéma, sans résoudre de nom dans `internal`.
 */
const FILE_AVIS_MEMBRE = {
  table: 'box_member_access_notices',
  envoi: ['email_sent', 'error', 'push_count', 'reserved_at', 'sent_at'],
  fonctions: ['internal.adhesions_comptoir_datees', 'internal.expirer_acces_comptoir',
    'internal.filer_avis_fin_acces', 'internal.purger_avis_fin_acces'],
};

function controlerFileAvisMembre(query, assert) {
  const fa = FILE_AVIS_MEMBRE;
  const [[rls, regles, client, serveurTable, serveurColonnes]] = query(`
    select coalesce((select relrowsecurity::text from pg_class where oid = to_regclass('public.${fa.table}')), 'absente'),
           (select count(*) from pg_policies where schemaname = 'public' and tablename = '${fa.table}')::text,
           coalesce((select string_agg(distinct r || ':' || p, ',')
                     from unnest(array['anon', 'authenticated']) r,
                          unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
                     where to_regclass('public.${fa.table}') is not null
                       and (has_table_privilege(r, 'public.${fa.table}', p)
                            or (p in ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES')
                                and has_any_column_privilege(r, 'public.${fa.table}', p)))), ''),
           coalesce((select string_agg(p, ',' order by p)
                     from unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
                     where to_regclass('public.${fa.table}') is not null
                       and has_table_privilege('service_role', 'public.${fa.table}', p)), ''),
           coalesce((select string_agg(a.attname, ',' order by a.attname)
                     from pg_attribute a
                     where a.attrelid = to_regclass('public.${fa.table}') and a.attnum > 0 and not a.attisdropped
                       and (has_column_privilege('service_role', a.attrelid, a.attnum, 'UPDATE')
                            or has_column_privilege('service_role', a.attrelid, a.attnum, 'INSERT'))), '')
  `);

  const fonctions = query(`
    select f, coalesce((select string_agg(distinct r, ',')
                          from pg_proc p join pg_namespace n on n.oid = p.pronamespace,
                               unnest(array['anon', 'authenticated', 'service_role']) r
                         where n.nspname || '.' || p.proname = f and has_function_privilege(r, p.oid, 'EXECUTE')), '')
                      || ':' || (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                  where n.nspname || '.' || p.proname = f)::text
    from unnest(array[${fa.fonctions.map(f => `'${f}'`).join(', ')}]) f
  `).filter(([, etat]) => etat !== ':1').map(([f, etat]) => `${f} (${etat})`);

  const ecarts = [
    ...(rls === 'true' ? [] : [`${fa.table} : ${rls === 'absente' ? 'absente' : 'RLS désactivée'}`]),
    ...(regles === '0' ? [] : [`${regles} règle(s) RLS (aucune attendue)`]),
    ...(client === '' ? [] : [`droits client : ${client} → REVOKE ALL ON public.${fa.table} FROM anon, authenticated`]),
    ...(serveurTable === 'SELECT' ? [] : [`droits de table de service_role : ${serveurTable || 'aucun'} (attendu : SELECT)`]),
    ...(serveurColonnes === fa.envoi.join(',') ? []
      : [`écritures de service_role : ${serveurColonnes || 'aucune'} (attendu : ${fa.envoi.join(',')})`]),
    ...(fonctions.length ? [`fonctions (rôles qui l'exécutent:versions) : ${fonctions.join(', ')}`] : []),
  ];

  assert(
    'T18 — la file des messages de fin d\'accès est fermée aux clients, la clé serveur n\'y note '
      + 'que l\'envoi (box_member_access_notices, quatre fonctions internes)',
    ecarts.length === 0,
    ecarts.join(' ; ') + '\n'
      + '       → sans cette fermeture, un membre lit qui va perdre son accès, ou un client met en file '
      + 'un message signé AthleX, ou coupe l\'accès d\'un membre. Rejoue 20270152.',
  );
}

/**
 * T19a : les fonctions internes de public — nom préfixé `_` — ne sont
 * exécutables ni par `anon` ni par `authenticated` (#552, 20270154). Leur
 * appelante légitime est une fonction SECURITY DEFINER qui contrôle le compte ;
 * ouvertes, elles posent un droit payant sans paiement (_upsert_program_member
 * l'était). Toutes les fonctions `_*`, pas une liste : la règle vaut pour
 * celles qui ne sont pas encore écrites. Aucune exception.
 */
function controlerHelpersFermes(query, assert) {
  const lignes = query(`
    select p.oid::regprocedure::text,
           concat_ws(',', case when has_function_privilege('anon', p.oid, 'EXECUTE') then 'anon' end,
                          case when has_function_privilege('authenticated', p.oid, 'EXECUTE') then 'authenticated' end)
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like '\\_%'
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
    order by 1
  `);
  const ouvertes = lignes.filter(([, roles]) => roles !== '');

  assert(
    `T19a — aucune fonction interne \`_*\` de public n'est exécutable par un client (${lignes.length} contrôlée(s))`,
    lignes.length > 0 && ouvertes.length === 0,
    lignes.length === 0
      ? 'aucune fonction `_*` dans public : le contrôle ne mesure plus rien.'
      : ouvertes.map(([f, roles]) => `${f} → ${roles}`).join(', ') + '\n'
        + '       → un compte connecté appelle directement ce helper, sans la garde de la RPC '
        + 'qui l\'enveloppe. REVOKE EXECUTE … FROM anon, authenticated (voir 20270154).',
  );
}

/**
 * T19b : instantané des fonctions SECURITY DEFINER ouvertes à un client et
 * sans garde visible — DETTE CONNUE, relevée en prod le 14/10/2026 (#552),
 * à traiter après l'App Store (carte Backlog). Ce n'est pas une liste blanche :
 * aucune n'est jugée saine. L'audit exige l'égalité exacte, pour qu'une
 * nouvelle fonction de ce type rougisse, et qu'une fonction ne sorte de la
 * liste qu'une fois corrigée (fermée, ou garde ajoutée).
 *
 * « Garde visible » : le corps cite auth.uid() ou l'un des prédicats de
 * GARDES_VISIBLES. Les fonctions de déclencheur sont exclues : elles ne
 * s'appellent pas en RPC.
 */
const GARDES_VISIBLES = 'auth\\.uid\\s*\\(\\s*\\)|(is_box_(owner|admin|coach|staff|member|owner_admin|owner_member|admin_of_athlete)'
  + '|manages_box|is_super_admin|is_support_admin|is_tournament_manager|is_inter_competition_manager|assert_offer_editor)\\s*\\(';

const SECDEF_SANS_GARDE_CONNUES = [
  'book_trial_slot(uuid,uuid,text,text,text,text)',
  'box_accepts_entries(uuid)',
  'can_join_inter_competition(uuid)',
  'check_weekly_limit(uuid,uuid)',
  'check_weekly_limit(uuid,uuid,date)',
  'compute_tournament_elo(uuid)',
  'count_program_week_conflicts(text,uuid,integer,date)',
  'get_total_box_count()',
  'get_tournament_participants(uuid)',
  'get_tournament_validated_scores(uuid)',
  // #565 (20270159) : classement global sans les comptes de démo. Sans garde
  // par construction : elles ne rendent que des colonnes lisibles par tous.
  'global_elo_rank(integer)',
  'global_leaderboard(integer,integer)',
  'increment_movement_stats(uuid,text,integer,numeric)',
  'is_blocked_pair(uuid,uuid)',
  'list_program_week_conflicts(text,uuid,integer,date)',
  'list_public_trial_slots(uuid,integer)',
  'owner_box_count(uuid)',
  'peek_box_invitation(text)',
  'tournament_bracket_standings(uuid)',
  'tournament_classique_standings(uuid)',
  'tournament_classique_wod_ranks(uuid)',
  'tournament_ligue_standings(uuid,integer)',
  'tournament_wod_accepts_scores(uuid,uuid)',
];

function controlerSecdefSansGarde(query, assert) {
  const trouvees = query(`
    select p.oid::regprocedure::text
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prosecdef and p.prokind = 'f'
      and p.prorettype <> 'trigger'::regtype
      and p.prosrc !~* '${GARDES_VISIBLES}'
      and (has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE'))
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
  `).map(([f]) => f);

  const connues = new Set(SECDEF_SANS_GARDE_CONNUES);
  const nouvelles = trouvees.filter(f => !connues.has(f)).sort();
  const sorties = SECDEF_SANS_GARDE_CONNUES.filter(f => !trouvees.includes(f));

  assert(
    `T19b — les fonctions SECURITY DEFINER ouvertes aux clients sans garde visible sont exactement `
      + `la dette connue (${SECDEF_SANS_GARDE_CONNUES.length})`,
    nouvelles.length === 0 && sorties.length === 0,
    [
      ...(nouvelles.length ? [`nouvelle(s) : ${nouvelles.join(', ')}\n`
        + '       → ajoute une garde (auth.uid() ou un prédicat de box) ou ferme l\'EXECUTE aux clients ; '
        + 'n\'allonge pas la liste.'] : []),
      ...(sorties.length ? [`sortie(s) de la dette : ${sorties.join(', ')}\n`
        + '       → corrigée ? retire-la de SECDEF_SANS_GARDE_CONNUES dans la même PR. Disparue sans '
        + 'correction (renommée, signature changée) ? elle réapparaît sous « nouvelle(s) ».'] : []),
    ].join(' ; '),
  );
}

/**
 * Les RPC mutantes de la liste des sondes, jugées sur le catalogue.
 *
 * Une sonde qui *appelle* la fonction n'apporte une information nouvelle que
 * dans l'état où le grant a régressé — donc exactement dans l'état où l'appel
 * aboutit. En production, cet appel générerait les créneaux de toutes les box :
 * l'audit deviendrait l'auteur du dégât qu'il constate.
 *
 * `has_function_privilege` répond la même chose sans atteindre le corps.
 */
export function controlerRpcMutantes(query, assert, fonctions) {
  for (const fn of fonctions) {
    const lignes = query(`
      select p.oid::regprocedure::text,
             case when has_function_privilege('anon', p.oid, 'EXECUTE')
                  then 'ouvert' else 'ferme' end
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = '${fn}'
      order by 1
    `);

    // Un libellé explicite, pas le rendu d'un booléen : `boolean::text` rend
    // `true`, et une comparaison à `'t'` était donc verte quel que soit l'état
    // du grant — un contrôle inconditionnellement vert ne contrôle rien.
    const ouvertes = lignes.filter(([, droit]) => droit === 'ouvert').map(([sig]) => sig);

    assert(
      `\`anon\` n'a pas l'EXECUTE sur \`${fn}\` (RPC mutante — jugée sans être appelée)`,
      lignes.length > 0 && ouvertes.length === 0,
      lignes.length === 0
        ? 'fonction absente du schéma : la sonde ne mesure plus rien — '
          + 'retire-la de la liste ou nomme la fonction qui l\'a remplacée.'
        : `${ouvertes.length} signature(s) ouverte(s) : ${ouvertes.join(', ')}\n`
          + '       → cette fonction écrit. La sonde ne l\'appelle pas exprès : '
          + 'révoque l\'EXECUTE avant de vérifier autre chose.',
    );
  }
}
