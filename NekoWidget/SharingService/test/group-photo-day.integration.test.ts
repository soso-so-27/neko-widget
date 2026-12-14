import {withPhotoQuota} from '../src/daily-quota-day';
import {describe,expect,it} from 'vitest';
import {plusOwner} from './group-billing-fixture';
import {create,db} from './group-fixture';
import {randomBase64url} from '../src/encoding';
import {env} from 'cloudflare:workers';
import {applyD1Migrations,reset,type D1Migration} from 'cloudflare:test';

async function fixture() {
  const owner=await plusOwner(),window=await create(owner);
  const policy=await db.prepare('SELECT * FROM group_photo_day_policy').first<{effective_at:number;utc_offset_seconds:number}>();
  // Future synthetic transition lets real D1 expiry checks remain enabled.
  const boundary=policy!.effective_at+86400;
  await db.prepare('UPDATE group_photo_day_policy SET effective_at=?').bind(boundary).run();
  async function reserve(time:number,expires=time+1800) {
    const id=randomBase64url(16),client=randomBase64url(16);
    await db.prepare(`INSERT INTO group_moments VALUES (?,?,?,?,?,?,?,?,?,?,?,'photo','reserved',?,?,?,NULL,?,?,NULL)`)
      .bind(id,window.windowId,client,window.roster.members[0]!.participantId,owner.deviceId,
        window.roster.keyEpoch,window.roster.revision,window.hash,48,randomBase64url(32),randomBase64url(64),
        `groups/v3/${window.windowId}/${id}/${randomBase64url(32)}`,time,expires,time+30*86400,expires+600).run();
    return id;
  }
  async function commit(id:string,time:number) {
    await db.batch([
      db.prepare("UPDATE group_moments SET state='uploaded' WHERE id=?").bind(id),
      db.prepare("UPDATE group_moments SET state='committed',committed_at=? WHERE id=?").bind(time,id),
    ]);
  }
  return {boundary,reserve,commit,window,owner};
}

describe('group photo product day: next JST midnight cutover',()=>{
  it('schedules the next Japan midnight, never the middle of the current day',async()=>{
    const row=await db.prepare('SELECT * FROM group_photo_day_policy').first<{effective_at:number;utc_offset_seconds:number}>();
    const now=Math.floor(Date.now()/1000);
    expect(row!.utc_offset_seconds).toBe(9*3600);
    expect(row!.effective_at).toBe((Math.floor((now+9*3600)/86400)+1)*86400-9*3600);
    expect(row!.effective_at).toBeGreaterThan(now);
  });
  it('keeps the previous UTC rule until cutover, then allows five and does not reset at 09:00 JST',async()=>{
    const f=await fixture();
    for(let i=0;i<5;i++)await f.commit(await f.reserve(f.boundary-60),f.boundary-60);
    await expect(f.reserve(f.boundary-1)).rejects.toThrow('group_photo_daily_limit');
    for(let i=0;i<5;i++)await f.commit(await f.reserve(f.boundary),f.boundary);
    await expect(f.reserve(f.boundary)).rejects.toThrow('group_photo_daily_limit');
    await expect(f.reserve(f.boundary+9*3600)).rejects.toThrow('group_photo_daily_limit');
    await f.reserve(f.boundary+86400);
  });
  it('commits pre-midnight reservations against their saved day without consuming the new day',async()=>{
    const f=await fixture(),pending=[];
    for(let i=0;i<5;i++)pending.push(await f.reserve(f.boundary-10));
    const next=[];
    for(let i=0;i<5;i++)next.push(await f.reserve(f.boundary));
    await expect(f.reserve(f.boundary)).rejects.toThrow('group_photo_daily_limit');
    for(const id of pending)await f.commit(id,f.boundary+1);
    for(const id of next)await f.commit(id,f.boundary+2);
    await expect(f.reserve(f.boundary+2)).rejects.toThrow('group_photo_daily_limit');
    const rows=await db.prepare('SELECT day_key,COUNT(*) n FROM group_moment_quota_days q JOIN group_moments m ON m.id=q.moment_id WHERE m.space_id=? GROUP BY day_key ORDER BY day_key').bind(f.window.windowId).all<{day_key:number;n:number}>();
    expect(rows.results.map(r=>r.n)).toEqual([5,5]);
    // Idempotent same-state updates cannot consume a second slot.
    await db.prepare("UPDATE group_moments SET state='committed' WHERE id=?").bind(pending[0]).run();
    for(let i=0;i<5;i++)await f.reserve(f.boundary+86400);
  });
  it('releases an expired carried reservation instead of blocking all five slots',async()=>{
    const f=await fixture();await f.reserve(f.boundary-10,f.boundary+20);
    for(let i=0;i<5;i++)await f.reserve(f.boundary+21);
    await expect(f.reserve(f.boundary+21)).rejects.toThrow('group_photo_daily_limit');
  });
  it('serializes six simultaneous reservations into exactly five accepted slots',async()=>{
    const f=await fixture();
    const results=await Promise.allSettled(Array.from({length:6},()=>f.reserve(f.boundary)));
    expect(results.filter(r=>r.status==='fulfilled')).toHaveLength(5);
    expect(results.filter(r=>r.status==='rejected')).toHaveLength(1);
  });
  it('migrates old committed and carried reservations without creating five extra slots',async()=>{
    const migrations=(env as unknown as {TEST_MIGRATIONS:D1Migration[]}).TEST_MIGRATIONS;
    const quotaUpgrade=migrations.filter(m=>m.name.startsWith('0071')||m.name.startsWith('0092'));
    await reset();await applyD1Migrations(db,migrations.filter(m=>!quotaUpgrade.includes(m)));
    await db.prepare('UPDATE personal_staging_runtime_gate SET generation=generation+1,media_enabled=1,apns_enabled=1,report_ingestion_enabled=1,updated_at=unixepoch() WHERE singleton=1 AND generation=0').run();
    const f=await fixture(),now=Math.floor(Date.now()/1000),today=Math.floor((now+32400)/86400),start=today*86400-32400;
    await db.prepare('UPDATE group_photo_day_policy SET effective_at=0').run();
    for(let i=0;i<3;i++)await f.commit(await f.reserve(start-10,now+1800),now);
    const pending=[await f.reserve(start-10,now+1800),await f.reserve(start-10,now+1800)];
    await expect(f.reserve(now)).rejects.toThrow('group_photo_daily_limit');
    const before=(await db.prepare('SELECT * FROM group_moments ORDER BY id').all()).results;
    await applyD1Migrations(db,quotaUpgrade);
    expect((await db.prepare('SELECT * FROM group_moments ORDER BY id').all()).results).toEqual(before);
    expect((await db.prepare('SELECT day_key,COUNT(*) n FROM group_moment_quota_days GROUP BY day_key').all()).results).toEqual([{day_key:today,n:5}]);
    await expect(f.reserve(now)).rejects.toThrow('group_photo_daily_limit');
    for(const id of pending)await f.commit(id,now);
    await expect(f.reserve(now)).rejects.toThrow('group_photo_daily_limit');
    for(let i=0;i<5;i++)await f.reserve(start+86400);
    expect((await db.prepare('PRAGMA foreign_key_check').all()).results).toEqual([]);
  },20000); // Rebuild the real pre-0071 schema before testing its upgrade.
});

it('shows remaining photos from the reservation ledger and never counts an expired reservation',async()=>{
  const f=await fixture(), now=f.boundary+60;
  const read=(t:number)=>withPhotoQuota(new Response('{}'),db,f.owner.id,t);
  expect((await read(now)).headers.get('X-Window-Photos-Left')).toBe('5');
  await f.reserve(now);
  const response=await read(now+1);
  expect(response.headers.get('X-Window-Photos-Left')).toBe('4');
  expect(response.headers.get('X-Window-Reset-At')).toBe(String((Math.floor((now+32400)/86400)+1)*86400-32400));
  expect((await read(now+1800)).headers.get('X-Window-Photos-Left')).toBe('5');
});
