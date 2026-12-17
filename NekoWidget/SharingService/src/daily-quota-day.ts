import type { Env } from './env';

// The migration schedules the next JST midnight, keeping populated UTC
// counters intact for the remainder of the current product day.
export async function dailyQuotaDay(env:Pick<Env,'DB'>,now:number):Promise<number> {
  // Gate-OFF cleanup must also work before the additive migration is applied.
  const installed=await env.DB.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='daily_quota_day_policy'").first();
  if(!installed)return Math.floor(now/86400);
  const policy=await env.DB.prepare('SELECT effective_at,utc_offset_seconds FROM daily_quota_day_policy WHERE singleton=1')
    .first<{effective_at:number;utc_offset_seconds:number}>();
  if(!policy)throw new Error('Daily quota day policy is unavailable.');
  return Math.floor((now+(now>=policy.effective_at?policy.utc_offset_seconds:0))/86400);
}

export async function quotaResetAt(env: Pick<Env,'DB'>, now:number, photo = false): Promise<number> {
  const policy = await env.DB.prepare(photo ? 'SELECT effective_at,utc_offset_seconds FROM group_photo_day_policy WHERE singleton=1' : 'SELECT effective_at,utc_offset_seconds FROM daily_quota_day_policy WHERE singleton=1')
    .first<{effective_at:number;utc_offset_seconds:number}>();
  if (!policy) throw new Error('Missing daily quota clock');
  const offset = now >= policy.effective_at ? policy.utc_offset_seconds : 0;
  const boundary = (Math.floor((now + offset) / 86400) + 1) * 86400 - offset;
  return offset === 0 && policy.effective_at > now ? Math.min(policy.effective_at, boundary) : boundary;
}

// Same membership and live-reservation conditions as migration 0092. This
// snapshot never authorizes a write. The trigger still makes the decision.
export async function withPhotoQuota(reply: Response, db: D1Database, person: string, now: number): Promise<Response> {
  if (!reply.ok) return reply;
  try {
    const policy = await db.prepare('SELECT effective_at,utc_offset_seconds FROM group_photo_day_policy WHERE singleton=1')
      .first<{effective_at:number;utc_offset_seconds:number}>();
    if (!policy) return reply;
    const offset = now >= policy.effective_at ? policy.utc_offset_seconds : 0;
    const day = Math.floor((now+offset)/86400);
    const end = (day+1)*86400-offset;
    const count = await db.prepare(`SELECT count(*) AS used FROM (
      SELECT 1 FROM group_members participant
      CROSS JOIN group_moments m ON m.space_id=participant.space_id AND m.sender_participant_id=participant.participant_id
      CROSS JOIN group_moment_quota_days q ON q.moment_id=m.id
      WHERE participant.person_id=? AND q.day_key=? AND (m.committed_at IS NOT NULL OR
        (m.state IN ('reserved','uploaded') AND m.upload_expires_at>?)) LIMIT 5)`)
      .bind(person,day,now).first<number>('used');
    if (count !== null) {
      reply.headers.set('X-Window-Photos-Left', String(Math.max(0,5-count)));
      reply.headers.set('X-Window-Reset-At',String(policy.effective_at>now ? Math.min(end,policy.effective_at) : end));
    }
  } catch { /* A missing snapshot must never turn a successful send into a retry. */ }
  return reply;
}
