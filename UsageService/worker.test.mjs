import {queries} from './export-queries.mjs';
import {test} from 'node:test';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {Miniflare,convertV4MiniflareOptions} from '../NekoWidget/SharingService/node_modules/miniflare/dist/src/index.js';
import worker,{validate,digest,store} from './worker.mjs';
const now=Date.now(),day=new Date(now-86400000).toISOString().slice(0,10);
const sample=()=>({schema:1,day,batch:crypto.randomUUID(),app:'1.0.4 (448)',os:'18',state:{plus:true,widget:false,cats:'2',windows:'1-2',family:true,photoAccess:'limited'},counts:{mado_opened:3,mado_cloudy_cleared:2,'plus_offer_shown.create-family':1,'plus_purchased.settings':1,unknown_private_text:900}});
test('only 448 adds daily counters, 451 and 452 also admit anonymous first reaches',()=>{
 const base = sample();
 const original={mado_opened:1,photo_access_granted:2,'plus_offer_shown.settings':3};
 const extra={mado_camera_tapped:1,nowa_opened:1,'plus_purchase_tapped.settings':1,first_open:1,trial_ready:1,trial_tapped:1,trial_verified:1};
 const counts={...original,...extra};
 assert.deepEqual(validate({...base,counts}).counts,counts);
 for(const app of ['1.0.4 (451)','1.0.4 (452)']){
   assert.deepEqual(validate({...base,app,counts}).counts,original);
   const {state,...prior}=base;
   for(const counts of [{first_open:1,trial_ready:1},{first_open:1,offer_seen:1,trial_tapped:1},
                       {first_open:1,trial_verified:1},{first_open:1,photo_id:1}]){
     assert.throws(()=>validate({...prior,app,schema:2,counts}));
   }
 }
 for(const app of ['1.0.3 (447)','1.0.3 (448)','1.0.4 (447)','1.0.4 (449)','1.0.4 (450)','1.0.4 (453)','1.0.5 (452)','1.0.4 (1448)']){
   assert.deepEqual(validate({...base,app,counts}).counts,original);
   assert.deepEqual(validate({...base,app,counts:{...original,trial_verified:'ignored'}}).counts,original);
   const {state,...old}=base;
   assert.throws(()=>validate({...old,app,schema:2,counts:{first_open:1}}));
 }
});
test('window creation counters accept only fixed entries and outcomes',()=>{
 const counts={mado_camera_tapped:3,mado_library_tapped:2,mado_camera_delivered:1,mado_library_delivered:2,mado_opened:3,mado_tab_empty:1,mado_tab_populated:2,mado_create_opened:1,mado_create_submitted:1,nowa_opened:2};
 for (const action of ['tapped','completed','cancelled','pending','failed']) counts['plus_purchase_'+action+'.create-window']=1;
 assert.deepEqual(validate({...sample(),counts:{...counts,'plus_purchase_failed.private':2}}).counts,counts);
});
test('input bounds, daily keyed HMAC, no payload identifiers retained',async()=>{
 const r=validate(sample());assert(!('os' in r));assert(!('unknown_private_text' in r.counts));
 assert.equal(r.counts.mado_cloudy_cleared,2);
 for(const change of [{schema:2},{day:'2026-02-30'},{batch:'device-id'},{counts:{mado_opened:-1}},{counts:{mado_opened:1.5}},{counts:{mado_opened:10001}},{counts:{mado_cloudy_cleared:'private text'}},{app:'person@example.com'}])assert.throws(()=>validate({...sample(),...change}));
 assert.notEqual(await digest('a'.repeat(43),day,r.batch),await digest('a'.repeat(43),'2020-01-01',r.batch));
 assert.notEqual(await digest('a'.repeat(43),day,r.batch),await digest('b'.repeat(43),day,r.batch));
 assert(r.expires-now<8*86400000);
});
test('opening stages stay anonymous and never inflate device-days, even on overlapping retries',async()=>{
 const mf=new Miniflare(convertV4MiniflareOptions({cf:false,modules:true,script:'export default {fetch(){return new Response("ok")}}',compatibilityDate:'2026-08-17',d1Databases:{DB:'usage-reaches'}}));
 try {
  const db=await mf.getD1Database('DB');
  await db.exec(readFileSync(new URL('./schema.sql',import.meta.url),'utf8').replace(/^\uFEFF/,''));
  const env={DB:db,HMAC_KEY:'z'.repeat(43),LIMIT:{limit:async()=>({success:true})}};
  const raw = sample();
  const send=async data=>(await worker.fetch(new Request('https://usage.test/v1/usage',{
   method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(data)
  }),env)).status;
  const {state,...base}=raw;
  const first={...base,schema:2,counts:{first_open:1,photo_access_granted:1}};
  const offer={...first,counts:{...first.counts,offer_seen:1,trial_ready:1}};
  for(const extra of [{state},{id:'not allowed'},{counts:{}},{counts:{unknown:1}},
                     {counts:{first_open:1,returned:1}},{counts:{trial_tapped:2}}]){
   assert.equal(await send({...first,...extra}),400);
  }
  assert.deepEqual(await Promise.all([send(first),send(offer),send(offer)]),[204,204,204]);
  assert.equal(await send({...offer,app:'1.0.3 (447)'}),400);
  assert.equal(await send(offer),204);
  const q=queries(day,day);
  const report=()=>db.prepare(q.first_day.sql).first();
  const step=await report();
  assert.deepEqual([step.first_open,step.offer_seen,step.untapped,step.unconfirmed],[1,1,1,0]);
  assert.equal(await db.prepare(q.days.sql).first(),null);
  const tap={...offer,counts:{...offer.counts,trial_tapped:1}};
  await db.exec("CREATE TRIGGER fail_reach BEFORE INSERT ON usage_events BEGIN SELECT RAISE(ABORT,'synthetic'); END;");
  assert.equal(await send(tap),503);
  assert.equal((await report()).trial_tapped,0);
  await db.exec('DROP TRIGGER fail_reach;');
  assert.equal(await send(tap),204);
  assert.equal((await report()).unconfirmed,1);
  const later={...first,batch:crypto.randomUUID(),counts:{returned:1,trial_verified:1}};
  assert.equal(await send(later),204);
  assert.equal((await report()).trial_verified,0);
  const rows=(await db.prepare(q.milestones.sql).all()).results;
  assert.equal(rows.find(row=>row.period==='subsequent').trial_verified,1);
  assert.equal(await send({...raw,counts:{first_open:1,trial_ready:1,trial_tapped:1,trial_verified:1}}),204);
  assert.equal((await db.prepare(q.days.sql).first()).devices,1);
  assert.equal((await db.prepare(q.events.sql).all()).results.length,4);
  const dedup=(await db.prepare('SELECT * FROM usage_dedup').all()).results;
  assert(dedup.every(row=>row.marker===null));
  assert(!JSON.stringify(dedup).includes(raw.batch));
  const reached={...first,app:'1.0.4 (451)',batch:crypto.randomUUID(),counts:{first_open:1}};
  const ordered={...reached,counts:{...tap.counts,trial_verified:1}};
  assert.deepEqual(await Promise.all([send(reached),send(ordered),send(ordered)]),[204,204,204]);
  const release={...ordered,app:'1.0.4 (452)',batch:crypto.randomUUID()};
  assert.deepEqual(await Promise.all([send(release),send(release)]),[204,204]);
  const byBuild=(await db.prepare(q.first_day_by_build.sql).all()).results;
  assert.deepEqual(byBuild.map(r=>[r.app,r.first_open,r.trial_verified,r.unconfirmed]),[
    ['1.0.4 (448)',1,0,1],['1.0.4 (451)',1,1,0],['1.0.4 (452)',1,1,0]]);
  assert.equal((await report()).first_open,3);
  assert.equal((await db.prepare(q.days.sql).first()).devices,1);
  assert.equal(await send({...reached,batch:crypto.randomUUID(),counts:{returned:1,offer_seen:1}}),204);
  assert.equal((await db.prepare(q.first_day_by_build.sql).all()).results[1].offer_seen,1);
  await db.exec('UPDATE usage_quota SET accepted=5000;');
  assert.equal(await send(tap),204);
  assert.equal(await send({...tap,counts:{...tap.counts,trial_verified:1}}),429);
  assert.equal((await report()).trial_verified,2);
  assert.equal((await db.prepare(q.first_day_by_build.sql).first()).trial_verified,0);
 } finally {await mf.dispose();}
});

test('paper poll: explicit anonymous answers, independent totals, atomic retries and expiry',async()=>{
 const mf=new Miniflare(convertV4MiniflareOptions({cf:false,modules:true,script:'export default {fetch(){return new Response("ok")}}',compatibilityDate:'2026-08-17',d1Databases:{DB:'paper-test'}}));
 try {
  const db=await mf.getD1Database('DB');
  await db.exec(readFileSync(new URL('./schema.sql',import.meta.url),'utf8').replace(/^\uFEFF/,''));
  const schema=readFileSync(new URL('./paper-interest.sql',import.meta.url),'utf8');
  const env={DB:db,HMAC_KEY:'z'.repeat(43),LIMIT:{limit:async()=>({success:true})}};
  const path='https://usage.test/v1/paper-a5-20p-5980';
  const send=async (body, url=path, type='application/json')=>{
    const response=await worker.fetch(new Request(url,{method:'POST',headers:{'content-type':type},body:JSON.stringify(body)}),env);
    assert.equal(await response.text(),'');
    return response.status;
  };
  const vote={choice:'lowerPrice',nonce:crypto.randomUUID()};
  assert.equal((await worker.fetch(new Request(path),env)).status,405);
  assert.equal(await send(vote,path+'?name=private'),404);
  assert.equal(await send(vote,path,'text/plain'),415);
  assert.equal(await send(vote,'https://usage.test/v1/usage'),400);
  for (const invalid of [sample(),null,{},[vote],{...vote,app:'1.0.5 (456)'},{...vote,photo:'private'},
    {...vote,name:'private'},{...vote,choice:'other'},{...vote,nonce:'device'},{choice:'digital'}]) {
    assert.equal(await send(invalid),400);
  }
  assert.equal(await send(vote),503); // Missing migration must not acknowledge or consume a vote.
  await db.exec(schema);
  const totals=async()=> (await db.prepare('SELECT * FROM paper_a5_20p_5980_v1 ORDER BY choice').all()).results;
  assert.deepEqual(await Promise.all([send(vote),send(vote),send(vote)]),[204,204,204]);
  assert.equal(await send({...vote,nonce:vote.nonce.toUpperCase()}),204);
  assert.deepEqual(await totals(),[{choice:'digital',total:0},{choice:'lowerPrice',total:1},{choice:'wouldBuy',total:0}]);
  const dedup=(await db.prepare('SELECT * FROM usage_dedup').all()).results;
  assert.equal(dedup.length,1);
  assert.equal(dedup[0].marker,null);
  assert(!JSON.stringify(dedup).includes(vote.nonce));
  assert(!JSON.stringify(dedup).includes(vote.choice));
  assert(dedup[0].expires <= Date.now()+8*86400000);
  const next={choice:'wouldBuy',nonce:crypto.randomUUID()};
  await db.exec("CREATE TRIGGER unavailable BEFORE INSERT ON paper_a5_20p_5980_v1 BEGIN SELECT RAISE(ABORT,'temporary'); END;");
  assert.equal(await send(next),503);
  assert.equal((await db.prepare('SELECT SUM(accepted) n FROM usage_quota').first()).n,1);
  await db.exec('DROP TRIGGER unavailable;');
  assert.equal(await send(next),204);
  assert.equal(await send({choice:'digital',nonce:crypto.randomUUID()}),204);
  await db.exec(schema);
  assert.deepEqual((await totals()).map(row=>row.total),[1,1,1]);
  for(const table of ['usage_days','usage_events','usage_states']) assert.equal(await db.prepare('SELECT * FROM '+table).first(),null);
  await db.exec('UPDATE usage_quota SET accepted=5000;');
  assert.equal(await send(vote),204);
  assert.equal(await send({...vote,nonce:crypto.randomUUID()}),429);
  await db.exec('UPDATE usage_dedup SET expires=0;');
  await worker.scheduled({},env);
  assert.equal(await db.prepare('SELECT * FROM usage_dedup').first(),null);
  assert.deepEqual((await totals()).map(row=>row.total),[1,1,1]);
 }finally{await mf.dispose();}
});

test('real D1 transaction: parallel retry once, rollback, aggregation, expiry and cap',async()=>{
 const mf=new Miniflare(convertV4MiniflareOptions({cf:false,modules:true,script:'export default {fetch(){return new Response("ok")}}',compatibilityDate:'2026-08-17',d1Databases:{DB:'usage-test'}}));
 try{
 const db=await mf.getD1Database('DB');await db.exec(readFileSync(new URL('./schema.sql',import.meta.url),'utf8').replace(/^\uFEFF/,''));
 const raw=sample(),r=validate(raw),h=await digest('s'.repeat(43),r.day,r.batch);
 assert.deepEqual(await Promise.all([store(db,r,h),store(db,r,h)]),[204,204]);
 assert.equal((await db.prepare('SELECT devices FROM usage_days').first()).devices,1);
 assert.equal((await db.prepare("SELECT total FROM usage_events WHERE name='mado_opened'").first()).total,3);
 assert.deepEqual(await db.prepare("SELECT total, devices FROM usage_events WHERE name='mado_cloudy_cleared'").first(),{total:2,devices:1});
 assert.equal((await db.prepare('SELECT COUNT(*) AS n FROM usage_states').first()).n,6);
 assert.equal((await db.prepare('SELECT marker FROM usage_dedup').first()).marker,null);
 assert(!JSON.stringify((await db.prepare('SELECT * FROM usage_dedup').all()).results).includes(raw.batch));
 await db.exec("CREATE TRIGGER fail_test BEFORE INSERT ON usage_states BEGIN SELECT RAISE(ABORT,'synthetic'); END;");
 const r2=validate(sample()),h2=await digest('s'.repeat(43),r2.day,r2.batch);
 await assert.rejects(store(db,r2,h2));assert.equal((await db.prepare('SELECT devices FROM usage_days').first()).devices,1);
 await db.exec('DROP TRIGGER fail_test;');assert.equal(await store(db,r2,h2),204);
 assert.equal((await db.prepare('SELECT devices FROM usage_days').first()).devices,2);
 for(const {sql} of Object.values(queries(day,day)))assert((await db.prepare(sql).all()).success);
 const funnel=(await db.prepare(queries(day,day).plus.sql).all()).results;
 assert.deepEqual(funnel.map(x=>[x.context,x.shown,x.purchased,x.count_ratio]),[['create-family',2,0,0],['settings',0,2,null]]);
 await db.exec('UPDATE usage_dedup SET expires=0;');await worker.scheduled({}, {DB:db});assert.equal((await db.prepare('SELECT COUNT(*) AS n FROM usage_dedup').first()).n,0);
 await db.exec('UPDATE usage_quota SET accepted=5000;');assert.equal(await store(db,validate(sample()),'a'.repeat(64)),429);
 const req=new Request('https://usage.test/v1/usage',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(sample())});
 assert.equal((await worker.fetch(req,{HMAC_KEY:'x'.repeat(43),LIMIT:{limit:async()=>({success:false})},DB:db})).status,429);
 }finally{await mf.dispose();}
});
