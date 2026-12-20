import { afterEach, expect, it, vi } from 'vitest';
import worker from '../src/group-relay-retention';
import { plusOwner } from './group-billing-fixture';
import { create, db, testEnv } from './group-fixture';
import { randomBase64url } from '../src/encoding';
import { cleanLateGroupUpload } from '../src/group-cleanup';

const RELAY_CRON = '4,9,14,19,24,29,34,39,44,49,54,59 * * * *';
const media = testEnv.MEDIA!;
const day = 86400;
// This pool shares its local database across tests in a file. Each sweep
// selects across all windows, so discard only this file's synthetic rows.
const fixtures: string[] = [];
afterEach(async () => {
  for (const id of fixtures.splice(0)) {
    await db.batch([
      db.prepare('DELETE FROM group_object_deletions WHERE moment_id=?').bind(id),
      db.prepare('DELETE FROM group_moments WHERE id=?').bind(id),
    ]);
  }
});
let scheduledTime = Math.floor(Date.now()/60000)*60000+100*day*1000;
const tick = (mode: string, bucket: Pick<R2Bucket,'head'|'delete'> = media, cron = RELAY_CRON, slot = (scheduledTime += 300000), offset = 0) =>
  worker.scheduled({cron, noRetry() {}, scheduledTime:slot+offset} as ScheduledController,
    {RELAY_MODE:mode, RELAY_CATCH_UP_AT:String(slot), RELAY_DB:db, RELAY_MEDIA:{
      head:bucket.head.bind(bucket), delete:bucket.delete.bind(bucket), put:media.put.bind(media),
    }});

async function photo(age = 38*day, ack = false) {
  const owner = await plusOwner(), w = await create(owner);
  const id = randomBase64url(16), hash = randomBase64url(32), cap = randomBase64url(32);
  fixtures.push(id);
  const key = 'groups/v3/'+w.windowId+'/'+id+'/'+hash;
  const now = (await db.prepare('SELECT unixepoch() AS t').first<{t:number}>())!.t;
  const sent = now-age, end = sent+(ack ? 7 : 30)*day;
  const member = w.roster.members[0]!.participantId;
  await db.prepare(`INSERT INTO group_moments VALUES (?,?,?,?,?,?,?,?,?,?,?,'photo','committed',?,?,?,?,?,?,NULL)`)
    .bind(id,w.windowId,randomBase64url(16),member,owner.deviceId,w.roster.keyEpoch,w.roster.revision,w.hash,
      48,hash,randomBase64url(64),key,sent-1,sent+1799,sent,sent+30*day,end).run();
  await db.prepare('INSERT INTO group_moment_deliveries VALUES(?,?,?,?,?,?,?)')
    .bind(id,owner.deviceId,member,w.roster.revision,ack?'acknowledged':'pending',end,ack?sent:null).run();
  await db.prepare('INSERT INTO group_photo_captions VALUES(?,?,?,?)').bind(id,32,cap,randomBase64url(64)).run();
  await media.put(key,new Uint8Array(48),{customMetadata:{scope:'group-v3',digest:hash}});
  await media.put(key+'.caption',new Uint8Array(32),{customMetadata:{scope:'group-v3',digest:cap}});
  const state = async () => (await db.prepare('SELECT state FROM group_moments WHERE id=?').bind(id).first())?.state;
  const job = () => db.prepare('SELECT state,attempts FROM group_object_deletions WHERE moment_id=?').bind(id).first();
  return {id,key,hash,owner,state,job};
}

it('uses a separate schedule and an aggregate-only audit, with no writes or storage reads', async () => {
  const p = await photo();
  const log = vi.spyOn(console,'info').mockImplementation(()=>{});
  const bucket = {head:vi.fn(),delete:vi.fn(),put:vi.fn()};
  try {
    await tick('off',bucket);
    await tick('unknown',bucket);
    await tick('enforce',bucket,'* * * * *');
    for (const slot of [undefined,String(scheduledTime-300000)]) {
      await worker.scheduled({cron:RELAY_CRON,scheduledTime,noRetry(){}},
        {RELAY_MODE:'catch-up', ...(slot ? {RELAY_CATCH_UP_AT:slot} : {}), RELAY_DB:db, RELAY_MEDIA:bucket});
    }
    expect(log).not.toHaveBeenCalled();
    await tick('audit',bucket);
    expect(JSON.parse(log.mock.calls[0]![0])).toEqual({event:'relay_retention',mode:'audit',stats:{due:1,eligible:1,full_age:1}});
    expect(bucket.head).not.toHaveBeenCalled();
    expect(bucket.delete).not.toHaveBeenCalled();
    expect(await p.state()).toBe('committed');
    expect(await p.job()).toBeNull();
  } finally { log.mockRestore(); }
});

it('removes only the matching expired photo and caption and keeps reporting history', async () => {
  const p = await photo(), live = await photo(2*day);
  await media.put('family-records/v1/'+p.id,'untouched');
  await tick('catch-up');
  expect(await p.state()).toBe('expired');
  expect(await p.job()).toMatchObject({state:'completed',attempts:1});
  expect(await media.head(p.key)).toBeNull();
  expect(await media.head(p.key+'.caption')).toBeNull();
  expect(await media.head('family-records/v1/'+p.id)).not.toBeNull();
  expect(await media.head(live.key)).not.toBeNull();
  expect(await live.state()).toBe('committed');
  expect(await db.prepare('SELECT 1 FROM group_moment_deliveries WHERE moment_id=?').bind(p.id).first()).not.toBeNull();
  await tick('enforce');
  expect(await p.job()).toMatchObject({state:'completed',attempts:1});
});

it('keeps the first sweep to one full-age photo and never trusts a future schedule time',async()=>{
  const oldest=await photo(40*day), next=await photo(35*day), early=await photo(9*day,true), live=await photo(7*day-120,true);
  const firstSlot = scheduledTime += 300000;
  await tick('catch-up',media,RELAY_CRON,firstSlot,-1);
  await tick('catch-up',media,RELAY_CRON,firstSlot,60000);
  expect(await oldest.state()).toBe('committed');
  await tick('catch-up',media,RELAY_CRON,firstSlot,1000);
  expect(await oldest.state()).toBe('expired');
  expect(await next.state()).toBe('committed');
  await tick('catch-up',media,RELAY_CRON,firstSlot,59999);
  await tick('catch-up',media,RELAY_CRON,firstSlot-300000);
  expect(await next.state()).toBe('committed');
  expect(await media.head(next.key)).not.toBeNull();
  await tick('catch-up');
  expect(await next.state()).toBe('expired');
  expect(await early.state()).toBe('committed');
  await tick('enforce');
  expect(await early.state()).toBe('expired');
  expect(await live.state()).toBe('committed');
});

it('waits for every device and holds a shortened deadline without complete receipts',async()=>{
  const p=await photo(9*day,true), noReceipt=await photo(9*day,true), fake=await photo(9*day,true);
  const other=await plusOwner();
  await db.prepare(`INSERT INTO group_moment_deliveries
    SELECT id,?,sender_participant_id,roster_revision,'pending',unreceived_expires_at,NULL
    FROM group_moments WHERE id=?`).bind(other.deviceId,p.id).run();
  await db.prepare('DELETE FROM group_moment_deliveries WHERE moment_id=?').bind(noReceipt.id).run();
  await db.prepare('UPDATE group_moment_deliveries SET acknowledged_at=unixepoch() WHERE moment_id=?').bind(fake.id).run();
  await tick('enforce');
  for(const item of [p,noReceipt,fake]) {
    expect(await item.state()).toBe('committed');
    expect(await media.head(item.key)).not.toBeNull();
  }
});

it('rejects a syntactically valid foreign path and a stale queue entry',async()=>{
  const p=await photo(), other=await photo(), live=await photo(2*day);
  const swapped=p.key.replace(p.hash,live.hash);
  await db.prepare('UPDATE group_moments SET object_key=? WHERE id=?').bind(swapped,p.id).run();
  await media.put(swapped,'foreign');
  await db.prepare("INSERT INTO group_object_deletions VALUES (?,?,0,1,'pending')").bind(other.id,live.key).run();
  await tick('enforce');
  expect(await p.state()).toBe('committed');
  expect(await other.state()).toBe('committed');
  for(const key of [swapped,other.key,live.key])expect(await media.head(key)).not.toBeNull();
});

it('stops on object metadata mismatch and handles an absent optional caption',async()=>{
  const p=await photo();
  await media.put(p.key+'.caption','wrong');
  await expect(tick('catch-up')).rejects.toThrow('Relay retention incomplete');
  expect(await p.state()).toBe('committed');
  expect(await media.head(p.key)).not.toBeNull();
  await media.delete(p.key+'.caption');
  await db.prepare('DELETE FROM group_photo_captions WHERE moment_id=?').bind(p.id).run();
  const remove=vi.fn(async (keys:string[])=>media.delete(keys));
  await tick('catch-up',{head:media.head.bind(media),delete:remove});
  expect(remove).toHaveBeenCalledExactlyOnceWith([p.key]);
  expect(await p.state()).toBe('expired');
});

it('rechecks access in the transaction if a deadline changed during storage inspection',async()=>{
  const p=await photo();
  const remove=vi.fn();
  const changing={
    head:async(key:string)=>{
      if(key===p.key)await db.prepare('UPDATE group_moment_deliveries SET access_expires_at=unixepoch()+90 WHERE moment_id=?').bind(p.id).run();
      return media.head(key);
    },delete:remove,
  };
  await expect(tick('catch-up',changing)).rejects.toThrow('Relay retention incomplete');
  expect(remove).not.toHaveBeenCalled();
  expect(await p.state()).toBe('committed');
  expect(await p.job()).toBeNull();
});

it('never marks a partial delete complete and resumes after the retry delay',async()=>{
  const p=await photo();
  const partial={head:media.head.bind(media),delete:async()=>media.delete(p.key)};
  await expect(tick('catch-up',partial)).rejects.toThrow('Relay retention incomplete');
  expect(await p.job()).toMatchObject({attempts:1,state:'pending'});
  expect(await media.head(p.key+'.caption')).not.toBeNull();
  await tick('catch-up');
  expect(await p.job()).toMatchObject({attempts:1,state:'pending'});
  await db.prepare('UPDATE group_object_deletions SET available_at=1 WHERE moment_id=?').bind(p.id).run();
  await tick('catch-up');
  expect(await p.job()).toMatchObject({attempts:2,state:'completed'});
  expect(await media.head(p.key+'.caption')).toBeNull();
});

it('does not complete a stale attempt when a late upload reopens its job',async()=>{
  const p=await photo();
  const late={head:media.head.bind(media),delete:async(keys:string|string[])=>{
    await media.delete(keys);
    await cleanLateGroupUpload(testEnv,p.id,p.key);
  }};
  await expect(tick('catch-up',late)).rejects.toThrow('Relay retention incomplete');
  expect(await p.job()).toMatchObject({attempts:2,state:'pending'});
  await tick('catch-up');
  expect(await p.job()).toMatchObject({attempts:3,state:'completed'});
});

it('rolls back expiry when the queue write fails',async()=>{
  const p=await photo();
  await db.prepare(`CREATE TRIGGER failing_relay_queue BEFORE INSERT ON group_object_deletions
    BEGIN SELECT RAISE(ABORT,'queue unavailable'); END;`).run();
  try {
    await expect(tick('catch-up')).rejects.toThrow('Relay retention incomplete');
    expect(await p.state()).toBe('committed');
    expect(await p.job()).toBeNull();
    expect(await media.head(p.key)).not.toBeNull();
  } finally { await db.prepare('DROP TRIGGER failing_relay_queue').run(); }
});

it('an empty or incorrectly bound bucket cannot mark a new job complete',async()=>{
  const p=await photo();
  const empty={head:vi.fn(async()=>null),delete:vi.fn()};
  await expect(tick('catch-up',empty)).rejects.toThrow('Relay retention incomplete');
  expect(empty.delete).not.toHaveBeenCalled();
  expect(await p.state()).toBe('committed');
  expect(await p.job()).toBeNull();
  await media.delete(p.key+'.caption');
  await expect(tick('catch-up')).rejects.toThrow('Relay retention incomplete');
  expect(await media.head(p.key)).not.toBeNull();
  expect(await p.state()).toBe('committed');
});

it('rechecks full age after all deliveries were acknowledged',async()=>{
  const p=await photo(35*day,true);
  const correcting={
    head:async(key:string)=>{
      if(key===p.key)await db.batch([
        db.prepare(`UPDATE group_moments SET committed_at=unixepoch()-29*86400,
          unreceived_expires_at=unixepoch()+86400, cleanup_at=unixepoch()-86400 WHERE id=?`).bind(p.id),
        db.prepare(`UPDATE group_moment_deliveries SET acknowledged_at=unixepoch()-8*86400,
          access_expires_at=unixepoch()-86400 WHERE moment_id=?`).bind(p.id),
      ]);
      return media.head(key);
    },delete:vi.fn(),
  };
  await expect(tick('catch-up',correcting)).rejects.toThrow('Relay retention incomplete');
  expect(await p.state()).toBe('committed');
  expect(await p.job()).toBeNull();
  expect(correcting.delete).not.toHaveBeenCalled();
  await tick('enforce');
  expect(await p.state()).toBe('expired');
});

it('does not overlap an identity erasure',async()=>{
  const p=await photo();
  const request=crypto.randomUUID();
  await db.prepare(`INSERT INTO group_identity_deletion_acceptance
    (request_id,subject_id,nonce,request_hash,accepted_at) VALUES(?,?,?,?,unixepoch())`)
    .bind(request,p.owner.id,'nonce','hash').run();
  try {
    await tick('enforce');
    expect(await p.state()).toBe('committed');
    expect(await p.job()).toBeNull();
    expect(await media.head(p.key)).not.toBeNull();
  } finally {
    await db.prepare('DELETE FROM group_identity_deletion_acceptance WHERE request_id=?').bind(request).run();
  }
});

it('only one overlapping sweep can acquire the same deletion attempt',async()=>{
  const p=await photo();
  const remove=vi.fn(async (keys:string[])=>media.delete(keys));
  const bucket={head:media.head.bind(media),delete:remove};
  const slot = scheduledTime += 300000;
  const results=await Promise.allSettled([tick('catch-up',bucket,RELAY_CRON,slot),tick('catch-up',bucket,RELAY_CRON,slot)]);
  expect(results.some(r=>r.status==='fulfilled')).toBe(true);
  expect(remove).toHaveBeenCalledTimes(1);
  expect(await p.job()).toMatchObject({attempts:1,state:'completed'});
});
