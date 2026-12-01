import { ApiError } from './errors';

// Keep one live allowance per person (entries) or family (photos), even if two
// devices use different zones. A new zone takes effect at the next reset.
export function familyDayBoundary(now: number, zone: string | null) {
  if (!zone || zone === 'Asia/Tokyo') {
    const day = Math.floor((now + 32400) / 86400);
    return { day, end: (day + 1) * 86400 - 32400 };
  }
  let formatter: Intl.DateTimeFormat;
  try {
    formatter = new Intl.DateTimeFormat('en-US', {timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit'});
  } catch { throw new ApiError(400, 'invalid_time_zone', 'Unknown time zone.'); }
  function dateAt(at: number) {
    const p = Object.fromEntries(formatter.formatToParts(at * 1000).map(part => [part.type, part.value]));
    return Date.UTC(Number(p.year), Number(p.month) - 1, Number(p.day)) / 86400000;
  }
  const day = dateAt(now);
  let lo = now, hi = now + 48 * 3600;
  while (lo + 1 < hi) {
    const mid = Math.floor((lo + hi) / 2);
    if (dateAt(mid) === day) lo = mid;
    else hi = mid;
  }
  return { day, end: hi };
}

export function familyQuotaClock(db: D1Database, kind: 'person' | 'photo', id: string, now: number, zone: string | null) {
  const { day, end } = familyDayBoundary(now, zone);
  const jst = familyDayBoundary(now, null).day;
  const [clock, counter, owner] = kind === 'person'
    ? ['family_person_quota_clock', 'family_notebook_daily_usage', 'person_id'] as const
    : ['family_photo_quota_clock', 'family_representative_daily_usage', 'family_id'] as const;
  // Carry any already charged legacy day through its first local midnight.
  // D1 runs this and the charge in the same transaction.
  return db.prepare(`INSERT INTO ${clock} (${owner},day,resets_at)
    VALUES (?,COALESCE((SELECT day FROM ${counter} WHERE ${owner}=? AND day=?),?),?)
    ON CONFLICT(${owner}) DO UPDATE SET day=MAX(${clock}.day+1,?), resets_at=excluded.resets_at
    WHERE ${clock}.resets_at<=?`).bind(id,id,jst,day,end,day,now);
}

/** Only called after the authenticated, signed append batch rejected a limit. */
export async function familyQuotaFailure(db: D1Database, family: string, person: string, error: unknown): Promise<void> {
  const message = error instanceof Error ? error.message : '';
  const reasons = ['total_operations', 'total_bytes', 'daily_operations', 'daily_bytes'] as const;
  const reason = reasons.find(value => message.includes('family_quota_' + value));
  if (!reason) return;
  const values = await db.prepare(`SELECT p.maximum_operations AS maximumOperations,p.maximum_bytes AS maximumBytes,
    p.daily_operations AS dailyMaximumOperations,p.daily_bytes AS dailyMaximumBytes,
    u.operations AS usedOperations,u.bytes AS usedBytes,
    COALESCE(d.operations,0) AS dailyUsedOperations,COALESCE(d.bytes,0) AS dailyUsedBytes
    FROM family_notebook_quota_policy p JOIN family_notebook_usage u ON u.family_id=?
    LEFT JOIN family_notebook_daily_usage d ON d.person_id=? AND d.day=COALESCE((SELECT day FROM family_person_quota_clock WHERE person_id=?),(unixepoch()+32400)/86400)
    WHERE p.singleton=1`).bind(family,person,person).first<Record<string,number>>();
  if (!values) throw new ApiError(503,'family_notebook_quota_unavailable','Quota accounting is unavailable.');
  throw new ApiError(409,'family_notebook_limit_exceeded','This notebook has reached its storage allowance.',
    { reason, ...values });
}
