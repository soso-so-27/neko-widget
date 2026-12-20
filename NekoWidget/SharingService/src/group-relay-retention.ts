// A separate scheduled Worker. Do not dispatch the application's other maintenance
// (legacy shares, notebooks, rosters, reports or billing) from this entry point.
import { GROUP_RELAY_KEY, GROUP_ACK_SECONDS, GROUP_UNRECEIVED_SECONDS } from './group-relay-policy';

const RELAY_CRON = '4,9,14,19,24,29,34,39,44,49,54,59 * * * *';
type Bindings = {
  RELAY_MODE?: string;
  RELAY_CATCH_UP_AT?: string;
  RELAY_DB?: D1Database;
  RELAY_MEDIA?: Pick<R2Bucket, 'head' | 'delete' | 'put'>;
};
type Mode = 'audit' | 'catch-up' | 'enforce';
type Photo = {
  id: string; object_key: string; ciphertext_sha256: string; ciphertext_size: number;
  caption_hash: string | null; caption_size: number | null;
  attempts: number | null;
};

// Use database time, never an event timestamp or a caller-supplied deadline.
// Only committed v3 photos. Never infer a shorter lifetime from missing receipts.
const fullAge = 'm.unreceived_expires_at <= unixepoch()';
const due = `m.kind='photo' AND m.committed_at IS NOT NULL AND m.cleanup_at<=unixepoch()`;
const eligible = `${due}
  AND m.created_at>0 AND m.committed_at>=m.created_at
  AND m.unreceived_expires_at=m.committed_at+${GROUP_UNRECEIVED_SECONDS}
  AND m.cleanup_at BETWEEN m.committed_at AND m.unreceived_expires_at
  AND m.object_key='groups/v3/'||m.space_id||'/'||m.id||'/'||m.ciphertext_sha256
  AND length(m.space_id)=22 AND length(m.id)=22 AND length(m.ciphertext_sha256)=43
  AND (m.space_id||m.id||m.ciphertext_sha256) NOT GLOB '*[^A-Za-z0-9_-]*'
  AND EXISTS (SELECT 1 FROM group_members s JOIN group_person_devices d ON d.person_id=s.person_id
    WHERE s.participant_id=m.sender_participant_id AND s.space_id=m.space_id AND d.id=m.sender_device_id)
  AND NOT EXISTS (SELECT 1 FROM group_identity_deletion_acceptance)
  AND NOT EXISTS (SELECT 1 FROM group_moment_deliveries r WHERE r.moment_id=m.id
    AND r.access_expires_at>unixepoch())
  AND (${fullAge} OR (
    m.cleanup_at=(SELECT MAX(r.access_expires_at) FROM group_moment_deliveries r WHERE r.moment_id=m.id)
    AND EXISTS (SELECT 1 FROM group_moment_deliveries r WHERE r.moment_id=m.id AND r.device_id=m.sender_device_id)
    AND NOT EXISTS (SELECT 1 FROM group_moment_deliveries r WHERE r.moment_id=m.id AND (
      r.state<>'acknowledged' OR r.acknowledged_at IS NULL OR r.acknowledged_at<m.committed_at
      OR r.access_expires_at<>MIN(m.unreceived_expires_at,r.acknowledged_at+${GROUP_ACK_SECONDS})
    ))
  ))`;
const fresh = `m.state='committed' AND m.expired_at IS NULL AND NOT EXISTS (
  SELECT 1 FROM group_object_deletions WHERE moment_id=m.id OR object_key=m.object_key)`;
const retry = `m.state='expired' AND m.expired_at BETWEEN m.cleanup_at AND unixepoch()
  AND q.state='pending' AND q.object_key=m.object_key AND q.attempts>=0 AND q.available_at<=unixepoch()`;

// Keep the same selection for inspection and execution. No object identifiers
// leave the Worker. Unknown/foreign queue entries are never deletion authority.
const sources = `FROM group_moments m
  LEFT JOIN group_object_deletions q ON q.moment_id=m.id
  LEFT JOIN group_photo_captions c ON c.moment_id=m.id`;
const selectable = `(${fresh} OR (${retry}))`;

function matches(object: R2Object | null, digest: string | null, size: number | null, retrying: boolean) {
  // A retry can observe one or both objects already gone.
  if (!object) return retrying || (digest === null && size === null);
  return digest !== null && object.size === size
    && object.customMetadata?.scope === 'group-v3' && object.customMetadata.digest === digest;
}

// A scheduled event can be delivered twice, even after its first candidate
// has disappeared from the query. Keep one timestamp, never a photo identifier.
// The conditional write is the claim. A failed run needs a newly armed time.
const slotKey = 'maintenance/relay-retention/v1/last-catch-up';
type Media = NonNullable<Bindings['RELAY_MEDIA']>;
async function claimSlot(media: Media, slot: number) {
  const previous = await media.head(slotKey);
  if (previous) {
    const seen = Number(previous.customMetadata?.slot);
    if (!Number.isSafeInteger(seen) || seen <= 0 || previous.customMetadata?.scope !== 'relay-retention-v1')
      throw new Error('Unknown relay slot marker');
    if (seen >= slot) return false;
  }
  const result = await media.put(slotKey, String(slot), {
    onlyIf: previous ? {etagMatches:previous.etag} : {etagDoesNotMatch:'*'},
    customMetadata: {scope:'relay-retention-v1', slot:String(slot)},
  });
  return result !== null;
}

async function expire(db: D1Database, media: Media, row: Photo, predicate: string, slot: number | undefined) {
  const key = row.object_key;
  if (!GROUP_RELAY_KEY.test(key)) return false;
  const caption = key + '.caption';
  const [photoObject, captionObject] = await Promise.all([media.head(key), media.head(caption)]);
  const retrying = (row.attempts ?? 0) > 0;
  if (!matches(photoObject, row.ciphertext_sha256, row.ciphertext_size, retrying)
    || !matches(captionObject, row.caption_hash, row.caption_size, retrying)) return false;

  if (slot !== undefined && !await claimSlot(media, slot)) return 'duplicate';

  if (row.attempts === null) {
    // Recheck eligibility in the transaction. A conflicting queue insert must
    // roll back the state change, leaving the original row intact.
    const [changed, queued] = await db.batch([
      db.prepare(`UPDATE group_moments AS m SET state='expired', expired_at=unixepoch()
        WHERE m.id=? AND m.object_key=? AND ${fresh} AND ${predicate}`).bind(row.id, key),
      db.prepare(`INSERT INTO group_object_deletions(moment_id,object_key,attempts,available_at,state)
        SELECT m.id,m.object_key,0,unixepoch(),'pending' FROM group_moments m
        WHERE m.id=? AND m.object_key=? AND m.state='expired' AND changes()=1`).bind(row.id, key),
    ]);
    if (changed?.meta.changes !== 1 || queued?.meta.changes !== 1) return false;
  }

  // Increment the attempt before touching R2. An overlapping run, a failed
  // delete, or a late upload cannot acknowledge a different attempt.
  const attempt = row.attempts ?? 0;
  const claim = await db.prepare(`UPDATE group_object_deletions AS q
    SET attempts=attempts+1, available_at=unixepoch()+300
    WHERE moment_id=? AND object_key=? AND attempts=? AND EXISTS (
      SELECT 1 FROM group_moments m WHERE m.id=q.moment_id AND ${retry} AND ${predicate})`)
    .bind(row.id, key, attempt).run();
  if (claim.meta.changes !== 1) return false;
  const keys = [];
  if (photoObject) keys.push(key);
  if (captionObject) keys.push(caption);
  if (keys.length) await media.delete(keys);
  if (await media.head(key) || await media.head(caption)) return false;
  // Keep the parent and delivery records used to establish reporting rights.
  const done = await db.prepare(`UPDATE group_object_deletions SET state='completed'
    WHERE moment_id=? AND object_key=? AND state='pending' AND attempts=?`)
    .bind(row.id, key, attempt + 1).run();
  return done.meta.changes === 1;
}

async function tick(env: Bindings, mode: Mode) {
  const db = env.RELAY_DB;
  if (!db) throw new Error('Relay database unavailable');
  if (mode === 'audit') {
    // SQL aggregates only. Does not bind, list, read or change any R2 object.
    const stats = await db.prepare(`SELECT COUNT(*) AS due,
        COUNT(*) FILTER (WHERE ready) AS eligible,
        COUNT(*) FILTER (WHERE ready AND full_age) AS full_age
      FROM (SELECT (${selectable} AND ${eligible}) AS ready, (${fullAge}) AS full_age ${sources}
        WHERE ${due} AND (m.state='committed' OR (m.state='expired' AND q.state='pending')))`).first();
    console.info(JSON.stringify({event:'relay_retention', mode, stats}));
    return;
  }
  const media = env.RELAY_MEDIA;
  if (!media) throw new Error('Relay bucket unavailable');
  const predicate = mode === 'catch-up' ? `(${eligible}) AND ${fullAge}` : eligible;
  const rows = await db.prepare(`SELECT m.id,m.object_key,m.ciphertext_sha256,m.ciphertext_size,
      c.ciphertext_sha256 AS caption_hash,c.ciphertext_size AS caption_size,q.attempts
    ${sources} WHERE ${selectable} AND ${predicate}
    ORDER BY m.cleanup_at,m.id LIMIT ?`)
    .bind(mode === 'catch-up' ? 1 : 3).all<Photo>();
  const slot = mode === 'catch-up' ? Number(env.RELAY_CATCH_UP_AT) : undefined;
  let completed = 0;
  for (const row of rows.results) {
    const result = await expire(db, media, row, predicate, slot);
    if (result === 'duplicate') {
      console.info(JSON.stringify({event:'relay_retention', mode, duplicate:true}));
      return;
    }
    if (result) completed++;
  }
  console.info(JSON.stringify({event:'relay_retention', mode, selected:rows.results.length, completed}));
  if (completed !== rows.results.length) throw new Error('Relay retention requires inspection');
}

export default {
  async scheduled(controller, env) {
    const mode = env.RELAY_MODE;
    if (controller.cron !== RELAY_CRON || (mode !== 'audit' && mode !== 'catch-up' && mode !== 'enforce')) return;
    // Cron timestamps can include seconds (e.g. 04:39:01 UTC for 04:39).
    // Compare the scheduled minute, never arrival time. The marker consumes
    // that same canonical minute even if redeliveries have different seconds.
    if (mode === 'catch-up') {
      const minute = Math.floor(controller.scheduledTime / 60000) * 60000;
      if (!Number.isSafeInteger(controller.scheduledTime) || minute <= 0 ||
          env.RELAY_CATCH_UP_AT !== String(minute)) return;
    }
    controller.noRetry();
    try {
      await tick(env, mode);
    } catch {
      // Never include provider messages, object keys, or contact information.
      throw new Error('Relay retention incomplete');
    }
  },
} satisfies ExportedHandler<Bindings>;
