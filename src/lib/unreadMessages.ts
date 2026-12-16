import AsyncStorage from '@react-native-async-storage/async-storage';
import { supabase } from './supabase';
import { captureError } from './sentry';

/** Clé écrite par MessagesScreen à chaque ouverture de l'écran. */
export function lastSeenMessagesKey(userId: string, boxId: string): string {
  return `lastSeenMessages_${userId}_${boxId}`;
}

/** Date ISO la plus récente des deux (null si aucune). */
function latest(a: string | null, b: string | null): string | null {
  if (!a) return b;
  if (!b) return a;
  return Date.parse(a) >= Date.parse(b) ? a : b;
}

/**
 * Point de départ du comptage (#703) : dernière lecture gardée en base
 * (`message_read_markers`, qui survit à la purge du cache à la déconnexion)
 * ou, si plus récent, le cache local (écrit quand l'appel serveur a échoué).
 * À défaut, l'arrivée dans la box (`box_members.joined_at`). Sans rien de tout
 * cela (gérant principal sans ligne box_members), null : 0 non lu, jamais
 * tout l'historique.
 */
async function readSince(userId: string, boxId: string): Promise<string | null> {
  const { data: marker, error: markerError } = await supabase
    .from('message_read_markers')
    .select('last_seen_at')
    .eq('user_id', userId)
    .eq('box_id', boxId)
    .maybeSingle();
  if (markerError) throw markerError;
  const cached = await AsyncStorage.getItem(lastSeenMessagesKey(userId, boxId));
  const seen = latest(marker?.last_seen_at ?? null, cached);
  if (seen) return seen;

  const { data: membership, error: memberError } = await supabase
    .from('box_members')
    .select('joined_at')
    .eq('box_id', boxId)
    .eq('member_id', userId)
    .maybeSingle();
  if (memberError) throw memberError;
  return membership?.joined_at ?? null;
}

/**
 * Messages non lus d'un membre : discussions de groupe (`group_messages`) dont
 * il fait partie + annonces de la box (`box_messages`) qui lui sont destinées,
 * postées après sa dernière lecture (voir readSince).
 *
 * La table `messages` n'est plus alimentée : compter dessus rendait le badge
 * définitivement à 0.
 */
export async function countUnreadMessages(userId: string, boxId: string): Promise<number> {
  try {
    const since = await readSince(userId, boxId);
    if (!since) return 0;

    const { data: groupRows, error: groupsError } = await supabase
      .from('message_groups')
      .select('id')
      .eq('box_id', boxId)
      .contains('members', [userId]);
    if (groupsError) throw groupsError;
    const groupIds = (groupRows ?? []).map(g => g.id);

    let groupCount = 0;
    if (groupIds.length > 0) {
      let q = supabase
        .from('group_messages')
        .select('id', { count: 'exact', head: true })
        .in('group_id', groupIds)
        .neq('sender_id', userId);
      q = q.gt('created_at', since);
      const { count, error } = await q;
      if (error) throw error;
      groupCount = count ?? 0;
    }

    // Annonces : celles adressées à tous (target_group_id NULL) + celles de ses groupes.
    let announceQuery = supabase
      .from('box_messages')
      .select('id', { count: 'exact', head: true })
      .eq('box_id', boxId);
    announceQuery = groupIds.length > 0
      ? announceQuery.or(`target_group_id.is.null,target_group_id.in.(${groupIds.join(',')})`)
      : announceQuery.is('target_group_id', null);
    announceQuery = announceQuery.gt('sent_at', since);
    const { count: announceCount, error: announceError } = await announceQuery;
    if (announceError) throw announceError;

    return groupCount + (announceCount ?? 0);
  } catch (e) {
    captureError(e, { action: 'countUnreadMessages', boxId });
    return 0;
  }
}

type SeenListener = () => void;
const seenListeners = new Set<SeenListener>();

/**
 * Ouverture de l'écran Messages : enregistre la lecture en base (#703), garde
 * la valeur renvoyée en cache, puis fait retomber le badge. Si l'appel échoue,
 * le cache prend l'heure courante (badge à 0 quand même) et l'ouverture
 * suivante refait l'appel.
 */
export async function recordMessagesRead(userId: string, boxId: string): Promise<void> {
  let seenAt = new Date().toISOString();
  try {
    const { data, error } = await supabase.rpc('mark_messages_seen', { p_box_id: boxId });
    if (error) throw error;
    if (data) seenAt = data;
  } catch (e) {
    captureError(e, { action: 'recordMessagesRead' });
  }
  try {
    await AsyncStorage.setItem(lastSeenMessagesKey(userId, boxId), seenAt);
  } catch (e) {
    captureError(e, { action: 'recordMessagesReadCache' });
  }
  markMessagesSeen();
}

/** Signalé par MessagesScreen : le badge doit retomber à 0 immédiatement. */
export function markMessagesSeen(): void {
  seenListeners.forEach(l => l());
}

export function subscribeMessagesSeen(listener: SeenListener): () => void {
  seenListeners.add(listener);
  return () => { seenListeners.delete(listener); };
}
