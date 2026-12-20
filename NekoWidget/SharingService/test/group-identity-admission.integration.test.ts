import { beforeAll, expect, it } from 'vitest';
import { randomBase64url } from '../src/encoding';
import { advanceIdentityDeletion } from '../src/group-identity-service';
import { plusOwner } from './group-billing-fixture';
import { create, db, person, send, signed, testEnv, type Person } from './group-fixture';

const endpoint = '/v3/group-identities/deletion-requests';
const prefix = 'group-identity-deletions/v1/';
const env = { ...testEnv, GROUP_IDENTITY_ERASURE_ENABLED: 'YES' };
const media = env.MEDIA!;
const payload = () => ({operationId: crypto.randomUUID(), receipt: randomBase64url(32)});
const submit = async (owner: Person, body: ReturnType<typeof payload>, bindings = env) =>
  send(await signed(owner, endpoint, body), bindings);
const pending = () => db.prepare('SELECT request_id FROM group_identity_deletion_acceptance').first('request_id');
const status = (p: ReturnType<typeof payload>) => send(new Request(
  'https://example.com'+endpoint+'/'+p.operationId+'/status', {headers:{Authorization:'Bearer '+p.receipt}}), env);

beforeAll(async()=>{
  await media.put(prefix+'control',JSON.stringify({sequence:0,requestId:''}));
});

function beforeAdmission(id: string, action: ()=>Promise<void>) {
  let armed = true;
  return new Proxy(media,{get(target,property){
    if(property==='head')return async (key:string)=>{
      if(armed && key===prefix+'requests/'+id){
        armed = false;
        await action();
      }
      return target.head(key);
    };
    const value = Reflect.get(target,property);
    return typeof value==='function'?value.bind(target):value;
  }});
}

async function fixture() {
  const owner = await plusOwner(), w = await create(owner);
  const id = randomBase64url(16), digest = randomBase64url(32);
  const key = 'groups/v3/'+w.windowId+'/'+id+'/'+digest;
  const sent = Math.floor(Date.now()/1000)-40*86400;
  await db.prepare(`INSERT INTO group_moments VALUES (?,?,?,?,?,?,?,?,?,?,?,'photo','committed',?,?,?,?,?,?,NULL)`)
    .bind(id,w.windowId,randomBase64url(16),w.roster.members[0]!.participantId,owner.deviceId,w.roster.keyEpoch,
      w.roster.revision,w.hash,48,digest,randomBase64url(64),key,sent-1,sent+1799,sent,sent+3*86400,sent+3*86400).run();
  await media.put(key,new Uint8Array(48),{customMetadata:{scope:'group-v3',digest}});
  await media.put(key+'.caption','fixture-caption');
  return {owner,key,id,change:(k:string)=>db.prepare('UPDATE group_moments SET object_key=? WHERE id=?').bind(k,id).run()};
}

it('rejects an unverifiable sender before any acceptance trigger, allows another deletion and retries the original receipt after repair',async()=>{
  const row = await fixture(), peer = await person();
  const mine = payload(), theirs = payload();
  const foreign = 'groups/unverified/'+row.id;
  await media.put(foreign,'do-not-touch');
  // This real trigger deletes delivery history as soon as the slot is taken.
  await db.prepare(`INSERT INTO family_photo_report_deliveries VALUES ('family','asset',?,?,'other',unixepoch()+86400)`)
    .bind(row.owner.id,row.owner.deviceId).run();
  const history = ()=>db.prepare('SELECT 1 FROM family_photo_report_deliveries WHERE person_id=?').bind(row.owner.id).first();
  for(const key of [foreign,row.key.replace(row.id,randomBase64url(16))]){
    await row.change(key);
    expect((await submit(row.owner,mine)).status).toBe(503);
    expect(await pending()).toBeNull();
    expect(await history()).not.toBeNull();
    expect(await media.head(prefix+'requests/'+mine.operationId)).toBeNull();
    expect((await status(mine)).status).toBe(404);
  }
  expect((await submit(peer,theirs)).status).toBe(202);
  await advanceIdentityDeletion(env);
  expect((await status(theirs)).data.state).toBe('completed');
  expect(await history()).not.toBeNull();
  expect(await media.head(row.key)).not.toBeNull();
  expect(await media.head(row.key+'.caption')).not.toBeNull();
  // Only this fixture knows the original key. The service must never guess it.
  await row.change(row.key);
  expect((await submit(row.owner,mine)).status).toBe(202);
  await advanceIdentityDeletion(env);
  expect((await status(mine)).data.state).toBe('completed');
  expect(await history()).toBeNull();
  expect(await media.head(row.key)).toBeNull();
  expect(await media.head(row.key+'.caption')).toBeNull();
  expect(await (await media.get(foreign))!.text()).toBe('do-not-touch');
});

it('holds both sides of a mismatched sender and device, even if the key looks valid',async()=>{
  const row = await fixture(), peer = await person();
  await db.prepare('UPDATE group_moments SET sender_device_id=? WHERE id=?').bind(peer.deviceId,row.id).run();
  for(const subject of [row.owner,peer]){
    expect((await submit(subject,payload())).status).toBe(503);
    expect(await pending()).toBeNull();
  }
  expect(await media.head(row.key)).not.toBeNull();
  expect(await media.head(row.key+'.caption')).not.toBeNull();
});

it('rejects a stale checkpoint when a different deletion completes just before admission',async()=>{
  const a = await person(), b = await person(), mine = payload(), theirs = payload();
  let intervened = false;
  const race = beforeAdmission(mine.operationId,async()=>{
    const other = await submit(b,theirs);
    await advanceIdentityDeletion(env);
    intervened = other.status===202 && (await status(theirs)).data.state==='completed';
  });
  const result = await submit(a,mine,{...env,MEDIA:race});
  expect(intervened).toBe(true);
  expect(result.status).toBe(503);
  expect(await pending()).toBeNull();
  expect(await media.head(prefix+'requests/'+mine.operationId)).toBeNull();
  expect((await submit(a,mine)).status).toBe(202);
  await advanceIdentityDeletion(env);
  expect((await status(mine)).data.state).toBe('completed');
});

it('resumes its own interrupted preparation without taking another slot or repeating insert triggers',async()=>{
  const owner = await person(), peer = await person(), mine = payload();
  const cut = new Proxy(media,{get(target,property){
    if(property==='put')return async (...args: Parameters<R2Bucket['put']>)=>{
      if(args[0].startsWith(prefix+'preparing/'))throw Error('synthetic interruption');
      return target.put(...args);
    };
    const value = Reflect.get(target,property);
    return typeof value==='function'?value.bind(target):value;
  }});
  const read = ()=>db.prepare('SELECT nonce,accepted_at FROM group_identity_deletion_acceptance WHERE request_id=?').bind(mine.operationId).first();
  expect((await submit(owner,mine,{...env,MEDIA:cut})).status).toBe(503);
  const first = await read();
  expect(first).not.toBeNull();
  expect((await submit(peer,payload())).status).toBe(503);
  expect((await submit(owner,{...mine,receipt:randomBase64url(32)})).status).toBe(409);
  expect(await read()).toEqual(first);
  await db.prepare(`CREATE TRIGGER fail_extra_insert AFTER INSERT ON group_identity_deletion_acceptance
    BEGIN SELECT RAISE(ABORT,'duplicate insert'); END`).run();
  try {
    expect((await submit(owner,mine)).status).toBe(202);
    expect(await read()).toEqual(first);
  } finally { await db.prepare('DROP TRIGGER fail_extra_insert').run(); }
  await advanceIdentityDeletion(env);
  expect((await status(mine)).data.state).toBe('completed');
  expect(await pending()).toBeNull();
});

it('does not orphan a deletion job that points to another photo or vice versa',async()=>{
  const a = await fixture(), b = await fixture();
  await db.prepare("INSERT INTO group_object_deletions VALUES (?,?,0,1,'pending')").bind(a.id,b.key).run();
  for(const row of [a,b]){
    expect((await submit(row.owner,payload())).status).toBe(503);
    expect(await pending()).toBeNull();
    expect(await media.head(row.key)).not.toBeNull();
    expect(await media.head(row.key+'.caption')).not.toBeNull();
  }
  expect(await db.prepare('SELECT object_key FROM group_object_deletions WHERE moment_id=?').bind(a.id).first('object_key')).toBe(b.key);
});

it('refuses a device revoked after authentication and before taking the slot',async()=>{
  const owner = await person(), mine = payload();
  const race = beforeAdmission(mine.operationId,async()=>{
    await db.prepare("UPDATE group_person_devices SET state='revoked',revoked_at=unixepoch() WHERE id=?")
      .bind(owner.deviceId).run();
  });
  expect((await submit(owner,mine,{...env,MEDIA:race})).status).toBe(503);
  expect(await pending()).toBeNull();
  expect(await media.head(prefix+'requests/'+mine.operationId)).toBeNull();
  expect(await db.prepare('SELECT state FROM group_people WHERE id=?').bind(owner.id).first('state')).toBe('active');
});
