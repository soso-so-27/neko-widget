export const contexts = ['onboarding','widget-resume','monthly-summary','new-memo','create-window','continue-window','create-family','continue-family','preservation','settings'];
export const events = new Set(('onboarding_completed photo_access_granted cats_found widget_guide_opened album_work_opened seasonal_movie_opened nine_exported showcase_opened photo_favorited photo_memo_written related_photos_opened mado_opened mado_photo_sent mado_heart mado_cloudy_cleared official_window_started cat_care_edited tool_care_handoff tool_vet_visit tool_lost_cat tool_evacuation mado_created mado_invite_shared mado_joined family_created family_invite_shared family_joined app_recommended plus_restored autosave_started').split(' ').concat(contexts.flatMap(c=>['plus_offer_shown.'+c,'plus_purchased.'+c])));
// Preserve the deployed November allowlist on every other version.
// This is a rollout filter on an untrusted build string, not authentication.
const previousEvents = new Set(events);
const trialBuild = '1.0.4 (448)';
// Only the existing anonymous first-reach payload is added for this build.
// The wider camera, purchase-outcome and window counters stay on 448.
const reachOnlyBuilds = new Set(['1.0.4 (451)', '1.0.4 (452)']);
for (const event of ['mado_tab_empty', 'mado_tab_populated', 'mado_create_opened', 'mado_create_submitted', 'nowa_opened',
                     'mado_camera_tapped', 'mado_library_tapped', 'mado_camera_delivered', 'mado_library_delivered']) {
 events.add(event);
}
for (const entry of contexts) {
 for (const action of ['tapped', 'completed', 'cancelled', 'pending', 'failed']) {
  events.add('plus_purchase_' + action + '.' + entry);
 }
}
for (const name of ['first_open','trial_ready','trial_tapped','trial_verified']) events.add(name);
const reaches = new Set(['first_open','photo_access_granted','cats_found','widget_guide_opened',
  'widget_placed','onboarding_completed','returned','offer_seen','trial_ready','trial_tapped','trial_verified']);
const DAY=86400000;
const object=x=>x!==null && typeof x==='object' && !Array.isArray(x);
export function validate(x, now=Date.now()) {
 if(!object(x)||![1,2].includes(x.schema)||typeof x.day!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(x.day))throw Error('invalid');
 const day=Date.parse(x.day+'T00:00:00Z'), today=Math.floor(now/DAY)*DAY;
 if(!Number.isFinite(day)||new Date(day).toISOString().slice(0,10)!==x.day||day<today-7*DAY||day>today+DAY)throw Error('invalid');
 if(typeof x.batch!=='string'||!(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(x.batch)))throw Error('invalid');
 if(typeof x.app!=='string'||!/^\d{1,2}\.\d{1,2}(?:\.\d{1,2})? \([1-9]\d{0,5}\)$/.test(x.app)||typeof x.os!=='string'||!/^\d{1,2}$/.test(x.os))throw Error('invalid');
  const pilot = x.app === trialBuild;
  if (x.schema === 2) {
    if (!pilot && !reachOnlyBuilds.has(x.app)) throw Error('invalid');
    // No state, user key, initial date or free-form event attributes.
    const keys = ['schema','day','batch','app','os','counts'];
    if (Object.keys(x).some(key=>!keys.includes(key)) || !object(x.counts)) throw Error('invalid');
    const names = Object.keys(x.counts);
    if (!names.length || names.some(name=>!reaches.has(name) || x.counts[name] !== 1)) throw Error('invalid');
    if (names.includes('first_open') && names.includes('returned')) throw Error('invalid');
    if (!pilot && names.includes('first_open')) {
      const ordered = ['offer_seen', 'trial_ready', 'trial_tapped', 'trial_verified'];
      if (ordered.slice(1).some((name, i) => names.includes(name) && !names.includes(ordered[i]))) throw Error('invalid');
    }
    return {day:x.day,batch:x.batch.toLowerCase(),app:x.app,names,
      expires:Math.min(day+8*DAY,now+7*DAY+23*3600000)};
  }
 if(!object(x.counts)||Object.keys(x.counts).length>100||!object(x.state))throw Error('invalid');
 const counts={};
 const accepted = pilot ? events : previousEvents;
 for(const [k,v] of Object.entries(x.counts)){if(!accepted.has(k))continue;if(!Number.isSafeInteger(v)||v<0||v>10000)throw Error('invalid');if(v>0)counts[k]=v;}
 const state={};
 for(const k of ['plus','widget','family']){if(typeof x.state[k]!=='boolean')throw Error('invalid');state[k]=String(x.state[k]);}
 for(const [k,allowed] of Object.entries({cats:['0','1','2','3+'],windows:['0','1-2','3+'],photoAccess:['full','limited','none']})){if(!allowed.includes(x.state[k]))throw Error('invalid');state[k]=x.state[k];}
 return {day:x.day,batch:x.batch.toLowerCase(),app:x.app,counts,state,expires:Math.min(day+8*DAY,now+7*DAY+23*3600000)};
}
export async function digest(secret,day,batch){
 const enc=new TextEncoder();const key=await crypto.subtle.importKey('raw',enc.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 return [...new Uint8Array(await crypto.subtle.sign('HMAC',key,enc.encode('usage-v1\n'+day+'\n'+batch)))].map(b=>b.toString(16).padStart(2,'0')).join('');
}
const reply=status=>new Response(null,{status,headers:{'Cache-Control':'no-store'}});
async function boundedBody(request){
 if(Number(request.headers.get('content-length')||0)>16384)throw Error('invalid');
 const reader=request.body?.getReader();if(!reader)throw Error('invalid');let size=0;const chunks=[];
 while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>16384){await reader.cancel();throw Error('invalid');}chunks.push(value);}
 const bytes=new Uint8Array(size);let off=0;for(const c of chunks){bytes.set(c,off);off+=c.length;}return JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
}
export async function store(db,r,hash,now=Date.now()){
 const prior=await db.prepare('SELECT 1 FROM usage_dedup WHERE day=? AND digest=? AND expires>?').bind(r.day,hash,now).first();if(prior)return 204;
 const marker=crypto.randomUUID(),receivedDay=new Date(now).toISOString().slice(0,10);
 const statements=[db.prepare('DELETE FROM usage_dedup WHERE expires<=?').bind(now),
 db.prepare('INSERT OR IGNORE INTO usage_dedup(day,digest,marker,expires) SELECT ?,?,?,? WHERE COALESCE((SELECT accepted FROM usage_quota WHERE day=?),0)<5000').bind(r.day,hash,marker,r.expires,receivedDay)];
 const condition='EXISTS(SELECT 1 FROM usage_dedup WHERE day=? AND digest=? AND marker=?)';
 statements.push(db.prepare('INSERT INTO usage_quota(day,accepted) SELECT ?,1 WHERE '+condition+' ON CONFLICT(day) DO UPDATE SET accepted=accepted+1').bind(receivedDay,r.day,hash,marker));
 statements.push(db.prepare('INSERT INTO usage_days(day,app,devices) SELECT ?,?,1 WHERE '+condition+' ON CONFLICT(day,app) DO UPDATE SET devices=devices+1').bind(r.day,r.app,r.day,hash,marker));
 for(const [name,value] of Object.entries(r.counts))statements.push(db.prepare('INSERT INTO usage_events(day,app,name,total,devices) SELECT ?,?,?,?,1 WHERE '+condition+' ON CONFLICT(day,app,name) DO UPDATE SET total=total+excluded.total,devices=devices+1').bind(r.day,r.app,name,value,r.day,hash,marker));
 for(const [name,value] of Object.entries(r.state))statements.push(db.prepare('INSERT INTO usage_states(day,app,name,value,devices) SELECT ?,?,?,?,1 WHERE '+condition+' ON CONFLICT(day,app,name,value) DO UPDATE SET devices=devices+1').bind(r.day,r.app,name,value,r.day,hash,marker));
 statements.push(db.prepare('UPDATE usage_dedup SET marker=NULL WHERE day=? AND digest=? AND marker=?').bind(r.day,hash,marker));
 await db.batch(statements); // D1 batch is transactional; a failed statement rolls everything back.
 return await db.prepare('SELECT 1 FROM usage_dedup WHERE day=? AND digest=?').bind(r.day,hash).first()?204:429;
}
// Schema 2 can be enlarged during the day. A per-stage digest makes
// overlapping snapshots commute, including a retry from a later build.
// No regular device-day or state counter is touched.
async function storeReaches(db, r, key, now=Date.now()) {
  const hashes = await Promise.all(r.names.map(name => digest(key,r.day,r.batch+'\nreach.'+name)));
  const slots = hashes.map(()=>'?').join(',');
  const lookup = 'SELECT COUNT(*) AS n FROM usage_dedup WHERE day=? AND digest IN ('+slots+') AND expires>?';
  const complete = async () => (await db.prepare(lookup).bind(r.day,...hashes,now).first()).n === hashes.length;
  if (await complete()) return 204;
  const prefix = r.names.includes('first_open') ? 'opening.' : 'later.';
  const marker = crypto.randomUUID(), today = new Date(now).toISOString().slice(0,10);
  const statements = [db.prepare('DELETE FROM usage_dedup WHERE expires<=?').bind(now)];
  for (const [index,hash] of hashes.entries()) {
    statements.push(db.prepare('INSERT OR IGNORE INTO usage_dedup(day,digest,marker,expires) SELECT ?,?,?,? WHERE COALESCE((SELECT accepted FROM usage_quota WHERE day=?),0)<5000')
      .bind(r.day,hash,marker,r.expires,today));
    statements.push(db.prepare('INSERT INTO usage_events(day,app,name,total,devices) SELECT ?,?,?,1,1 WHERE EXISTS(SELECT 1 FROM usage_dedup WHERE day=? AND digest=? AND marker=?) ON CONFLICT(day,app,name) DO UPDATE SET total=total+1,devices=devices+1')
      .bind(r.day,r.app,prefix+r.names[index],r.day,hash,marker));
  }
  const added = 'day=? AND digest IN ('+slots+') AND marker=?';
  statements.push(db.prepare('INSERT INTO usage_quota(day,accepted) SELECT ?,1 WHERE EXISTS(SELECT 1 FROM usage_dedup WHERE '+added+') ON CONFLICT(day) DO UPDATE SET accepted=accepted+1')
    .bind(today,r.day,...hashes,marker));
  statements.push(db.prepare('UPDATE usage_dedup SET marker=NULL WHERE '+added).bind(r.day,...hashes,marker));
  await db.batch(statements);
  return await complete() ? 204 : 429;
}
// Explicit paper-book survey. No daily batch, usage state or book contents.
const paperScope = 'paper-a5-20p-5980-v1';
const paperChoices = new Set(['wouldBuy','lowerPrice','digital']);
async function submitPaper(request, env) {
  if (request.headers.get('content-type')?.split(';')[0].trim() !== 'application/json') return reply(415);
  let response;
  try { response = await boundedBody(request); } catch { return reply(400); }
  if (!object(response) || Object.keys(response).length !== 2 ||
      !paperChoices.has(response.choice) || typeof response.nonce !== 'string' ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(response.nonce)) return reply(400);

  const {DB:db, HMAC_KEY:key} = env;
  const hash = await digest(key, paperScope, response.nonce.toLowerCase());
  const now = Date.now(), today = new Date(now).toISOString().slice(0,10);
  const marker = crypto.randomUUID();
  const inserted = 'EXISTS(SELECT 1 FROM usage_dedup WHERE day=? AND digest=? AND marker=?)';
  // Scope the receipt to the offer across midnight. Only the request that
  // inserted it may increment the total. Never retain the choice on a receipt.
  const receipt = [paperScope,hash,marker];
  const results = await db.batch([
    db.prepare('DELETE FROM usage_dedup WHERE expires<=?').bind(now),
    db.prepare('INSERT OR IGNORE INTO usage_dedup(day,digest,marker,expires) SELECT ?,?,?,? WHERE COALESCE((SELECT accepted FROM usage_quota WHERE day=?),0)<5000')
      .bind(...receipt,now+7*DAY+23*3600000,today),
    db.prepare('INSERT INTO usage_quota(day,accepted) SELECT ?,1 WHERE '+inserted+' ON CONFLICT(day) DO UPDATE SET accepted=accepted+1')
      .bind(today,...receipt),
    db.prepare('INSERT INTO paper_a5_20p_5980_v1(choice,total) SELECT ?,1 WHERE '+inserted+' ON CONFLICT(choice) DO UPDATE SET total=total+1')
      .bind(response.choice,...receipt),
    db.prepare('UPDATE usage_dedup SET marker=NULL WHERE day=? AND digest=? AND marker=?').bind(...receipt),
    db.prepare('SELECT 1 FROM usage_dedup WHERE day=? AND digest=?').bind(paperScope,hash)
  ]);
  return reply(results.at(-1).results.length === 1 ? 204 : 429);
}
export default {
 async fetch(request,env){
  const url = new URL(request.url);
  const paper = url.pathname === '/v1/paper-a5-20p-5980' && !url.search;
  if(!paper && url.pathname!=='/v1/usage')return reply(404);
  if(request.method!=='POST')return reply(405);
  if(!env.HMAC_KEY||env.HMAC_KEY.length<43)return reply(503);
  // A constant key: neither IP nor User-Agent enters storage or limiter keys.
  if(!(await env.LIMIT.limit({key:'all-reports'})).success)return reply(429);
  if (paper) {
    try { return await submitPaper(request, env); } catch { return reply(503); }
  }
  let r;try{if(!request.headers.get('content-type')?.startsWith('application/json'))return reply(415);r=validate(await boundedBody(request));}catch{return reply(400);}
    try {
      if (r.names) return reply(await storeReaches(env.DB,r,env.HMAC_KEY));
      return reply(await store(env.DB,r,await digest(env.HMAC_KEY,r.day,r.batch)));
    } catch { return reply(503); }
 },
 async scheduled(event,env){
  await env.DB.batch([env.DB.prepare('DELETE FROM usage_dedup WHERE expires<=?').bind(Date.now()),env.DB.prepare('DELETE FROM usage_quota WHERE day<?').bind(new Date(Date.now()-2*DAY).toISOString().slice(0,10))]);
 }
};
