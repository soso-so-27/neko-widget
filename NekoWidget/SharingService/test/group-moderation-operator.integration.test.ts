import {env} from 'cloudflare:workers';
import {applyD1Migrations,reset,type D1Migration} from 'cloudflare:test';
import {beforeEach,describe,expect,it} from 'vitest';
import {fixture as operatorFixture} from './fixtures/moderation-operator';
import {plusOwner} from './group-billing-fixture';
import {apply,call,create,db,invitation,ok,person,send,sign,signed,testEnv,transition,type Person} from './group-fixture';
import {base64urlDecode,randomBase64url,sha256Base64url} from '../src/encoding';
import {groupFields} from '../src/group-protocol';
import {routeGroupOperator,type GroupOperatorEnvironment,type GroupReviewHost} from '../src/group-moderation-operator';
import {runGroupReportCleanup} from '../src/group-report-cleanup';
import {runGroupReportOperations,purgeGroupReportRecords} from '../src/group-report-operations';
import {runGroupRelayCleanup} from '../src/group-cleanup';
import worker from '../src/index';
import {FAMILY_PHOTO_MAINTENANCE_CRON,MOMENT_CLEANUP_CRON} from '../src/scheduled';

const settings={...testEnv,GROUP_REPORT_RUNTIME_ENABLED:'YES',GROUP_MODERATION_RUNTIME_ENABLED:'YES',REPORT_INGESTION_RUNTIME_ENABLED:'YES'};
const image=new Uint8Array([255,216,255,217]);
type Window=Awaited<ReturnType<typeof create>>;
interface Challenge {challenge:string;challengeId:string;assertionPath:string;caseReference:string|null;sourceSHA256:string|null}
const review:GroupReviewHost=async input=>{
  // Trusted JPEG transport is the sole synthetic seam. The dedicated Node
  // suite verifies real NW3 decryption; these tests use real Access/WebAuthn,
  // signed group requests and D1 transaction/expiry/recipient guards.
  await input.audit('started');await input.readCurrentSource();
  await input.audit('disclosure_ready');await input.readCurrentSource();return image.slice();
};
async function groupPhoto(owner:Person,w:Window) {
  const bytes=crypto.getRandomValues(new Uint8Array(48)),hash=await sha256Base64url(bytes),clientMomentId=randomBase64url(16);
  const participant=w.roster.members.find(m=>m.personId===owner.id)!.participantId;
  const aad=groupFields(['NW3.PHOTO',w.windowId,clientMomentId,String(w.roster.keyEpoch),base64urlDecode(w.hash,32),participant,owner.deviceId,String(bytes.length)]);
  const body={operationId:crypto.randomUUID(),clientMomentId,keyEpoch:w.roster.keyEpoch,rosterRevision:w.roster.revision,
    ciphertextSize:bytes.length,ciphertextSHA256:hash,kind:'photo',
    senderSignature:await sign(owner.signing.privateKey,groupFields(['NW3.PHOTO.SIGN',aad,base64urlDecode(hash,32)]))};
  const id=ok(await call(owner,`/v3/group-windows/${w.windowId}/moments/reserve`,body),201).momentId as string;
  ok(await send(await signed(owner,`/v3/group-windows/${w.windowId}/moments/${id}/ciphertext`,bytes,randomBase64url(16),'PUT')));
  ok(await call(owner,`/v3/group-windows/${w.windowId}/moments/${id}/commit`,{operationId:crypto.randomUUID(),
    expectedRevision:w.roster.revision,keyEpoch:w.roster.keyEpoch,ciphertextSHA256:hash}));return id;
}
async function submittedReport(owner:Person,reporter:Person,w:Window,existingMomentId?:string) {
  const momentId=existingMomentId??await groupPhoto(owner,w),bytes=crypto.getRandomValues(new Uint8Array(93)),root=`/v3/group-windows/${w.windowId}/reports`;
  const request=await signed(reporter,root+'/reserve',{operationId:crypto.randomUUID(),momentId,
    reasonCode:'privacy',moderationKeyId:'moderation-v2',ciphertextSize:bytes.length,ciphertextSHA256:await sha256Base64url(bytes),
    reporterConsent:{version:1,acceptedAt:Math.floor(Date.now()/1000)}});
    // English is metadata. The already signed 452 body must stay unchanged.
    request.headers.set('X-Neko-Language','en');
    const reserved=ok(await send(request,settings),201);
  const id=reserved.report.id as string;
  const receiptNumber=reserved.report.receiptNumber as string;
  expect(receiptNumber).toMatch(/^R-[0123456789ABCDEFGHJKMNPQRSTVWXYZ]{4}-[0123456789ABCDEFGHJKMNPQRSTVWXYZ]{4}-[0123456789ABCDEFGHJKMNPQRSTVWXYZ]{2}$/u);
  expect(ok(await send(await signed(reporter,`${root}/${id}/ciphertext`,bytes,randomBase64url(16),'PUT'),settings)).report.receiptNumber).toBe(receiptNumber);
  expect(ok(await send(await signed(reporter,`${root}/${id}/commit`,{operationId:crypto.randomUUID()}),settings)).report.receiptNumber).toBe(receiptNumber);
  return {id,momentId,receiptNumber,path:`${root}/${id}/status`};
}
async function fixture(withSecondReporter=false) {
  const owner=await plusOwner(),reporter=await person();let w=await create(owner);
  const invitationProof=await invitation(owner,w),pending=await apply(reporter,w,invitationProof);ok(pending.response,201);
  const admitted=await transition(owner,w,'admit',pending.id,[...w.roster.members,pending.member]);ok(admitted.response);w=admitted.next;
  let secondReporter:Person|undefined;
  if(withSecondReporter) {
    secondReporter=await person();const proof=await invitation(owner,w),second=await apply(secondReporter,w,proof);ok(second.response,201);
    const joined=await transition(owner,w,'admit',second.id,[...w.roster.members,second.member]);ok(joined.response);w=joined.next;
  }
  const report=await submittedReport(owner,reporter,w),operator=await operatorFixture();
  await db.prepare(`INSERT INTO moderation_owner_policies(policy_revision,owner_operator_id,enrollment_admission_id,session_rowid_floor)
   SELECT COALESCE((SELECT MAX(policy_revision) FROM moderation_owner_policies),0)+1,?,enrollment_admission_id,
   COALESCE((SELECT MAX(rowid) FROM moderation_operator_access_sessions),0)
   FROM moderation_operator_enrollment_admissions a JOIN moderation_operator_enrollment_requests e USING(enrollment_request_id)
   WHERE e.target_operator_id=? ORDER BY a.rowid DESC LIMIT 1`).bind(operator.operatorId,operator.operatorId).run();
  const databaseFailures:string[]=[];
  const observedDB=new Proxy(db,{get(target,name){
    if(name==='batch')return async(statements:D1PreparedStatement[])=>{
      try{return await target.batch(statements);}catch(error){databaseFailures.push(String(error));throw error;}
    };
    const value=Reflect.get(target,name);return typeof value==='function'?value.bind(target):value;
  }});
  const local:GroupOperatorEnvironment={...operator.local,db:observedDB,group:{runtimeEnabled:'YES',
    caseHmacKey:crypto.getRandomValues(new Uint8Array(32)),reviewEvidence:review}};
  let counter=0;
  const request=(path:string,body?:string,headers?:Record<string,string>)=>operator.request(path,'POST',body,headers);
  const dispatch=(path:string,body?:string,headers?:Record<string,string>)=>routeGroupOperator(request(path,body,headers),local);
  async function issue(path:string):Promise<Challenge> {
    const response=await dispatch(path);expect(response.status,(await response.clone().text())+' '+databaseFailures.join('\n')).toBe(202);
    return response.json();
  }
  async function prove(challenge:Challenge,invalidSignature=false,headers?:Record<string,string>) {
    return dispatch(challenge.assertionPath,await operator.assertion(challenge.challenge,{counter:++counter,invalidSignature}),headers);
  }
  async function queue() {
    const response=await prove(await issue('/operator/group/v1/queue'));
    expect(response.status,(await response.clone().text())+' '+databaseFailures.join('\n')).toBe(200);
    return (await response.json() as {cases:{caseReference:string;receiptNumber:string|null;revision:number;outcome:string;evidenceAvailable:number}[]}).cases;
  }
  async function read(reference:string) {
    const challenge=await issue(`/operator/group/v1/cases/${reference}/read`),response=await prove(challenge);
    expect(response.status,(response.status===200?'':await response.clone().text())+' '+databaseFailures.join('\n')).toBe(200);
    expect(new Uint8Array(await response.arrayBuffer())).toEqual(image);
    expect(response.headers.get('Cache-Control')).toBe('no-store');
    expect(response.headers.get('X-Moderation-Source-SHA256')).toBe(challenge.sourceSHA256);
    return response.headers.get('X-Moderation-Read-Receipt')!;
  }
  async function status(actor=reporter,path=report.path) {return send(await signed(actor,path),settings);}
  return {owner,reporter,secondReporter,w,report,operator,local,databaseFailures,dispatch,issue,prove,queue,read,status,
    anotherReport:(actor=reporter,momentId?:string)=>submittedReport(owner,actor,w,momentId)};
}
const count=async(table:string)=>(await db.prepare(`SELECT COUNT(*) AS n FROM ${table}`).first<{n:number}>())!.n;
async function ageCommittedRecord(reportId:string,age=604801) {
  // Only synthetic test DB time travel. Restore the exact production trigger;
  // the operation under test still runs against the real SQL wall clock.
  const trigger=await db.prepare("SELECT sql FROM sqlite_master WHERE type='trigger' AND name='group_report_record_update'").first<{sql:string}>();
  expect(trigger?.sql).toBeTruthy();
  await db.prepare('DROP TRIGGER group_report_record_update').run();
  try {
    await db.prepare('UPDATE group_report_records SET committed_at=unixepoch()-?,evidence_expires_at=unixepoch()-?+604800 WHERE report_id=?')
      .bind(age,age,reportId).run();
  } finally {await db.prepare(trigger!.sql).run();}
}
async function ageTerminalRecord(reportId:string) {
  const trigger=await db.prepare("SELECT sql FROM sqlite_master WHERE type='trigger' AND name='group_report_record_update'").first<{sql:string}>();
  expect(trigger?.sql).toBeTruthy();await db.prepare('DROP TRIGGER group_report_record_update').run();
  try {
    await db.prepare(`UPDATE group_report_records SET decided_at=unixepoch('now','-1 year','-1 day'),
      retention_until=unixepoch(unixepoch('now','-1 year','-1 day'),'unixepoch','+1 year')
      WHERE report_id=? AND outcome IN('no_action','release')`).bind(reportId).run();
  } finally {await db.prepare(trigger!.sql).run();}
}
async function activeRestrictions(reportId:string) {
  return (await db.prepare(`SELECT target_kind,target_id,space_id,case_reference FROM group_moderation_restrictions WHERE active=1 AND
    (case_reference=? OR case_reference IN(SELECT case_reference FROM group_moderation_cases WHERE report_id=?))`)
    .bind('deadline:'+reportId,reportId).all()).results;
}
async function disposeRawEvidence(reportId:string) {
  const raw=await db.prepare('SELECT object_key,content_expires_at FROM group_reports WHERE id=?').bind(reportId)
    .first<{object_key:string;content_expires_at:number}>();expect(raw).not.toBeNull();
  await runGroupReportCleanup(settings,raw!.content_expires_at+1);
  expect(await settings.MODERATION_MEDIA!.get(raw!.object_key)).toBeNull();
  await runGroupReportCleanup(settings,raw!.content_expires_at+172802);
  expect(await db.prepare('SELECT id FROM group_reports WHERE id=?').bind(reportId).first()).toBeNull();
}

beforeEach(async()=>{
  await reset();
  await applyD1Migrations(db,(env as unknown as {TEST_MIGRATIONS:D1Migration[]}).TEST_MIGRATIONS);
  await db.prepare(`UPDATE personal_staging_runtime_gate SET generation=generation+1,media_enabled=1,
    apns_enabled=1,report_ingestion_enabled=1,updated_at=unixepoch() WHERE singleton=1 AND generation=0`).run();
});

describe('group operator selected-evidence workflow',()=>{
  it('a failed evidence read cannot poison the next case in the same owner session',async()=>{
    const f=await fixture();await f.anotherReport();const [bad,good]=await f.queue();
    f.local.group.reviewEvidence=async input=>{
      if(input.source.caseReferenceHmac===bad!.caseReference){await input.audit('started');throw Error('synthetic invalid envelope');}
      return review(input);
    };
    const failed=await f.issue(`/operator/group/v1/cases/${bad!.caseReference}/read`);
    expect((await f.prove(failed)).status).toBe(409);
    expect(await count('group_moderation_receipts')).toBe(0);
    const receipt=await f.read(good!.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${good!.caseReference}/no_action/${receipt}`))).status).toBe(200);
    expect((await f.prove(failed)).status).toBe(409);
    expect(await count('group_moderation_decisions')).toBe(1);
    expect(await db.prepare("SELECT phase,COUNT(*) n FROM group_moderation_read_events GROUP BY phase ORDER BY phase").all()).toMatchObject({results:[{phase:'delivered',n:1},{phase:'disclosure_ready',n:1},{phase:'started',n:2}]});
  });
  it('lists a received case, reads submitted evidence, restricts only its photo and exposes the reporter reply',async()=>{
    const f=await fixture(),cases=await f.queue();expect(cases).toHaveLength(1);
    const c=cases[0]!;expect(c).toMatchObject({englishReport:1,revision:0,outcome:'received',evidenceAvailable:1,receiptNumber:f.report.receiptNumber});
    expect(JSON.stringify(cases)).not.toContain(f.report.id);
    expect(JSON.stringify(cases)).not.toMatch(/objectKey|ciphertext|reporter/);
    expect((await f.status()).data.report).toMatchObject({id:f.report.id,outcome:'received',revision:0,replyTemplate:null,receiptNumber:c.receiptNumber});
    const receipt=await f.read(c.caseReference),challenge=await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`);
    const decided=await f.prove(challenge);expect(decided.status,(await decided.clone().text())+' '+f.databaseFailures.join('\n')).toBe(200);
    expect(await decided.json()).toMatchObject({revision:1,outcome:'photo',replyAvailable:true});
    expect(await db.prepare('SELECT target_kind,target_id,space_id,active FROM group_moderation_restrictions').first())
      .toEqual({target_kind:'photo',target_id:f.report.momentId,space_id:f.w.windowId,active:1});
    expect((await f.status()).data.report).toMatchObject({id:f.report.id,outcome:'photo',revision:1,replyTemplate:'review_restricted_v1'});
    expect(await count('group_moderation_receipts')).toBe(1);expect(await count('group_moderation_decisions')).toBe(1);
  });
  it('burns an invalid signature once without reading evidence or consuming a successful proof',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,challenge=await f.issue(`/operator/group/v1/cases/${c.caseReference}/read`);
    let calls=0;f.local.group.reviewEvidence=async input=>{calls++;return review(input);};
    expect((await f.prove(challenge,true)).status).toBeGreaterThanOrEqual(400);
    expect(await count('group_moderation_attempts')).toBe(2);expect(await count('group_moderation_consumptions')).toBe(1);
    expect((await f.prove(challenge)).status).toBe(409);expect(calls).toBe(0);expect(await count('group_moderation_receipts')).toBe(0);
  });
  for(const change of ['source','operator'] as const)it(`withdraws a read when ${change} is revoked after awaited audit`,async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,challenge=await f.issue(`/operator/group/v1/cases/${c.caseReference}/read`);
    f.local.group.reviewEvidence=async input=>{
      await input.audit('started');
      if(change==='source')await db.prepare("UPDATE group_reports SET state='expired',expired_at=unixepoch() WHERE id=?").bind(f.report.id).run();
      else await db.prepare("INSERT INTO moderation_operator_state_events(operator_id,event_type) VALUES (?,'revoked')").bind(f.operator.operatorId).run();
      await input.readCurrentSource();throw Error('must not reach image');
    };
    const response=await f.prove(challenge);expect(response.status).toBeGreaterThanOrEqual(400);
    expect(response.headers.get('X-Moderation-Read-Receipt')).toBeNull();expect(await count('group_moderation_receipts')).toBe(0);
    expect(await count('group_moderation_consumptions')).toBe(2);
  });
  it('cannot apply a read receipt to a different case',async()=>{
    const f=await fixture(),first=(await f.queue())[0]!,receipt=await f.read(first.caseReference);
    await f.anotherReport();const second=(await f.queue()).find(c=>c.caseReference!==first.caseReference)!;
    expect((await f.dispatch(`/operator/group/v1/cases/${second.caseReference}/photo/${receipt}`)).status).toBe(409);
    expect(await count('group_moderation_decisions')).toBe(0);
  });
  it('rejects the second decision signed against a stale case revision',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    const first=await f.issue(`/operator/group/v1/cases/${c.caseReference}/no_action/${receipt}`);
    const stale=await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`);
    expect((await f.prove(first)).status).toBe(200);expect((await f.prove(stale)).status).toBe(409);
    expect(await count('group_moderation_decisions')).toBe(1);expect(await count('group_moderation_restrictions')).toBe(0);
    expect((await f.status()).data.report).toMatchObject({outcome:'no_action',revision:1,replyTemplate:'review_no_action_v1'});
  });
  it('rolls back proof, decision, restriction and reply when restriction persistence fails',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    const challenge=await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`);
    await db.exec("CREATE TRIGGER synthetic_group_restriction_failure BEFORE INSERT ON group_moderation_restrictions BEGIN SELECT RAISE(ABORT,'synthetic write failure'); END;");
    expect((await f.prove(challenge)).status).toBe(409);
    expect(await count('group_moderation_consumptions')).toBe(2);expect(await count('group_moderation_decisions')).toBe(0);
    expect(await count('group_moderation_restrictions')).toBe(0);
    expect((await f.status()).data.report).toMatchObject({outcome:'received',revision:0,replyTemplate:null});
    expect((await f.prove(challenge)).status).toBe(409);
  });
  it('binds the challenge to the exact Access session, not only the same operator',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,challenge=await f.issue(`/operator/group/v1/cases/${c.caseReference}/read`);
    const other=await f.operator.sessionToken(600);
    expect((await f.prove(challenge,false,{'Cf-Access-Jwt-Assertion':other})).status).toBe(409);
    expect(await count('group_moderation_receipts')).toBe(0);
  });
  it('keeps status scoped to the original reporter device and window after leaving, with intake OFF',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/no_action/${receipt}`))).status).toBe(200);
    expect((await f.status(f.owner)).status).toBe(404);expect((await f.status(await person())).status).toBe(404);
    expect((await f.status(await person(f.reporter.identity))).status).toBe(404);
    expect((await f.status(f.reporter,`/v3/group-windows/${randomBase64url(16)}/reports/${f.report.id}/status`)).status).toBe(404);
    await db.prepare("UPDATE group_members SET state='left' WHERE space_id=? AND person_id=?").bind(f.w.windowId,f.reporter.id).run();
    await db.prepare(`UPDATE personal_staging_runtime_gate SET generation=generation+1,media_enabled=0,apns_enabled=0,
      report_ingestion_enabled=0,updated_at=unixepoch() WHERE singleton=1`).run();
    const result=await send(await signed(f.reporter,f.report.path),{...settings,GROUP_RUNTIME_ENABLED:'NO',MOMENT_RUNTIME_ENABLED:'NO',
      GROUP_REPORT_RUNTIME_ENABLED:'NO',REPORT_INGESTION_RUNTIME_ENABLED:'NO'});
    expect(result.status).toBe(200);expect(result.data.report.replyTemplate).toBe('review_no_action_v1');
    expect(JSON.stringify(result.data)).not.toMatch(/objectKey|ciphertext|sourceSHA|person_id|reporterParticipant/);
    expect((await send(await signed(f.reporter,f.report.path),{...settings,GROUP_MODERATION_RUNTIME_ENABLED:'NO'})).status).toBe(503);
    await db.prepare("UPDATE group_person_devices SET state='revoked',revoked_at=unixepoch() WHERE id=?").bind(f.reporter.deviceId).run();
    expect((await f.status()).status).toBe(401);
  });
  it('keeps the group operator runtime OFF without changing or consuming authority',async()=>{
    const f=await fixture();f.local.group.runtimeEnabled='NO';
    expect((await f.dispatch('/operator/group/v1/queue')).status).toBe(503);
    expect(await count('group_moderation_challenges')).toBe(0);expect(await count('group_moderation_cases')).toBe(0);
  });
  it('pages cases using a signed cursor without repeating or losing older cases',async()=>{
    const f=await fixture();await f.anotherReport();const all=await f.queue();expect(all).toHaveLength(2);
    const first=await db.prepare('SELECT rowid AS cursor FROM group_moderation_cases WHERE case_reference=?').bind(all[0]!.caseReference).first<{cursor:number}>();
    const response=await f.prove(await f.issue(`/operator/group/v1/queue/${first!.cursor}`));expect(response.status).toBe(200);
    const page=await response.json() as {cases:Array<{caseReference:string}>;nextAfter:number};
    expect(page.cases.map(c=>c.caseReference)).toEqual([all[1]!.caseReference]);expect(page.nextAfter).toBeGreaterThan(first!.cursor);
  });
  it('requires explicit release instead of silently clearing a restriction with no_action',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/window/${receipt}`))).status).toBe(200);
    const fresh=await f.read(c.caseReference);
    expect((await f.dispatch(`/operator/group/v1/cases/${c.caseReference}/no_action/${fresh}`)).status).toBe(409);
    expect(await db.prepare('SELECT active FROM group_moderation_restrictions WHERE case_reference=?').bind(c.caseReference).first()).toEqual({active:1});
  });
  for(const action of ['window','person'] as const)it(`purges expired evidence metadata while preserving ${action} restriction until fresh release`,async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/${action}/${receipt}`))).status).toBe(200);
    const evidence=await db.prepare('SELECT object_key,content_expires_at FROM group_reports WHERE id=?').bind(f.report.id)
      .first<{object_key:string;content_expires_at:number}>();expect(evidence).not.toBeNull();
    const disabled={...settings,GROUP_REPORT_RUNTIME_ENABLED:'NO',REPORT_INGESTION_RUNTIME_ENABLED:'NO'};
    // Cleanup first expires/deletes the evidence after seven days; metadata
    // then reaches its existing two-day grace period on a later invocation.
    await runGroupReportCleanup(disabled,evidence!.content_expires_at+1);
    expect(await settings.MODERATION_MEDIA!.get(evidence!.object_key)).toBeNull();
    await runGroupReportCleanup(disabled,evidence!.content_expires_at+172802);
    expect(await db.prepare('SELECT id FROM group_reports WHERE id=?').bind(f.report.id).first()).toBeNull();
    const retained=await f.status();expect(retained.status).toBe(200);
    expect(retained.data.report).toMatchObject({id:f.report.id,submissionState:'expired',outcome:action,revision:1,
      receiptNumber:f.report.receiptNumber,replyTemplate:'review_restricted_v1',evidenceExpiresAt:evidence!.content_expires_at});
    expect(retained.data.report.receivedAt).toBe(evidence!.content_expires_at-604800);
    expect(await db.prepare('SELECT active FROM group_moderation_restrictions WHERE case_reference=?').bind(c.caseReference).first()).toEqual({active:1});
    expect((await f.queue()).find(k=>k.caseReference===c.caseReference)).toMatchObject({outcome:action,revision:1,evidenceAvailable:0});
    const released=await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/release`));
    expect(released.status,(await released.clone().text())+' '+f.databaseFailures.join('\n')).toBe(200);
    expect(await released.json()).toMatchObject({outcome:'release',revision:2,replyAvailable:true});
    expect(await db.prepare('SELECT active FROM group_moderation_restrictions WHERE case_reference=?').bind(c.caseReference).first()).toEqual({active:0});
    const reply=await f.status();expect(reply.status).toBe(200);
    expect(reply.data.report).toMatchObject({outcome:'release',revision:2,replyTemplate:'review_released_v1',receiptNumber:f.report.receiptNumber});
  });
});

describe('group report stage-one durable operations',()=>{
  it('runs the production report jobs only on the five-minute trigger and only with intake open',async()=>{
    const f=await fixture();
    await ageCommittedRecord(f.report.id);
    const production={...settings,ENVIRONMENT:'production',INTAKE_ENABLED:'YES'} as const;
    const objectKey=`groups/reports/v3/${randomBase64url(16)}/${randomBase64url(24)}`;
    await production.MODERATION_MEDIA!.put(objectKey,'synthetic expired evidence');
    await db.prepare("INSERT INTO group_report_object_deletions VALUES ('test-expired-evidence',?,0,unixepoch()-1,'pending')").bind(objectKey).run();
    async function tick(cron:string,config:typeof settings) {
      const jobs:Promise<unknown>[]=[];
      const ctx={waitUntil(job:Promise<unknown>){jobs.push(job);}} as ExecutionContext;
      await worker.scheduled({cron} as ScheduledController,config,ctx);
      await Promise.all(jobs);
    }
    async function expectUntouched(){
      expect(await activeRestrictions(f.report.id)).toEqual([]);
      expect(await production.MODERATION_MEDIA!.head(objectKey)).not.toBeNull();
    }
    await tick(FAMILY_PHOTO_MAINTENANCE_CRON,{...production,REPORT_INGESTION_RUNTIME_ENABLED:'NO'});
    await expectUntouched();
    await db.prepare('UPDATE personal_staging_runtime_gate SET generation=generation+1,report_ingestion_enabled=0,updated_at=unixepoch()').run();
    await tick(FAMILY_PHOTO_MAINTENANCE_CRON,production);
    await expectUntouched();
    await db.prepare('UPDATE personal_staging_runtime_gate SET generation=generation+1,report_ingestion_enabled=1,updated_at=unixepoch()').run();
    await tick(MOMENT_CLEANUP_CRON,production);
    await expectUntouched();
    await tick(FAMILY_PHOTO_MAINTENANCE_CRON,production);
    await tick(FAMILY_PHOTO_MAINTENANCE_CRON,production);
    expect(await count('group_report_events')).toBe(1);
    expect(await activeRestrictions(f.report.id)).toMatchObject([{target_id:f.report.momentId}]);
    expect(await production.MODERATION_MEDIA!.head(objectKey)).toBeNull();
  });

  it('leaves excess decisions, reminders and evidence jobs for the next invocation',async()=>{
    // Populate a backlog without sending 102 signed uploads. The decision
    // guards, revision updates, queue constraints and cleanup queries remain live.
    const triggers=(await db.prepare(`SELECT name,sql FROM sqlite_master
      WHERE name IN ('group_report_number_insert','group_report_record_insert')`).all<{name:string;sql:string}>()).results;
    expect(triggers).toHaveLength(2);
    for(const {name} of triggers)await db.prepare(`DROP TRIGGER ${name}`).run();
    try {
      await db.prepare(`WITH RECURSIVE backlog(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM backlog WHERE i<102)
        INSERT INTO group_report_numbers(report_id) SELECT 'test-report-'||i FROM backlog`).run();
      await db.prepare(`INSERT INTO group_report_records(report_id,moment_id,committed_at,evidence_expires_at)
        SELECT report_id,'test-photo',unixepoch()-age,unixepoch()-age+604800 FROM
        (SELECT report_id,CASE WHEN CAST(substr(report_id,13) AS INTEGER)<=51 THEN 604802 ELSE 432002 END AS age
         FROM group_report_numbers)`).run();
    } finally {
      for(const {sql} of triggers)await db.prepare(sql).run();
    }
    const keys=Array.from({length:51},()=>`groups/reports/v3/${randomBase64url(16)}/${randomBase64url(24)}`);
    await db.batch(keys.map((key,index)=>db.prepare("INSERT INTO group_report_object_deletions VALUES (?,?,0,unixepoch()-1,'pending')")
      .bind('test-object-'+index,key)));
    const removed:string[]=[];
    const cleanupSettings={...settings,MODERATION_MEDIA:{delete:async(key:string)=>{removed.push(key);}} as unknown as R2Bucket};

    await runGroupReportOperations(settings);
    await runGroupReportCleanup(cleanupSettings);
    expect(await count('group_report_events')).toBe(50);
    expect(await count('group_report_first_day_mail')).toBe(50);
    expect(await count('group_report_mail_outbox')).toBe(50);
    expect(removed).toHaveLength(50);

    await runGroupReportOperations(settings);
    await runGroupReportCleanup(cleanupSettings);
    expect(await count('group_report_events')).toBe(51);
    expect(await count('group_report_mail_outbox')).toBe(51);
    expect(removed).toHaveLength(51);
    expect(new Set(removed)).toEqual(new Set(keys));
  });

  for(const viewed of [false,true])it(`automatically stops only the reported photo after an ${viewed?'opened but undecided':'unopened'} case expires`,async()=>{
    const f=await fixture();
    if(viewed) {const c=(await f.queue())[0]!;await f.read(c.caseReference);}
    const reads=await count('group_moderation_read_events'),proofs=await count('group_moderation_consumptions');
    await ageCommittedRecord(f.report.id);
    await runGroupReportOperations(settings);
    const restrictions=await activeRestrictions(f.report.id);
    expect(restrictions).toEqual([{target_kind:'photo',target_id:f.report.momentId,space_id:f.w.windowId,case_reference:'deadline:'+f.report.id}]);
    expect(await db.prepare('SELECT revision,origin,manual_decision_id,outcome,reply_template FROM group_report_events WHERE report_id=?')
      .bind(f.report.id).first()).toEqual({revision:1,origin:'deadline',manual_decision_id:null,outcome:'photo',reply_template:'review_restricted_v1'});
    expect(await count('group_moderation_decisions')).toBe(0);
    expect(await count('group_moderation_read_events')).toBe(reads);expect(await count('group_moderation_consumptions')).toBe(proofs);
    const c=(await f.queue()).find(row=>row.receiptNumber===f.report.receiptNumber)!;
    expect(c).toMatchObject({outcome:'photo',revision:1,receiptNumber:f.report.receiptNumber});
    expect((await f.status()).data.report).toMatchObject({receiptNumber:c.receiptNumber,outcome:'photo',revision:1,replyTemplate:'review_restricted_v1'});
    await runGroupReportOperations(settings);
    expect(await count('group_report_events')).toBe(1);expect(await activeRestrictions(f.report.id)).toEqual(restrictions);
  });

  for(const action of ['no_action','release'] as const)it(`does not overwrite a saved ${action} with a deadline stop`,async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    if(action==='release')expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`))).status).toBe(200);
    const path=`/operator/group/v1/cases/${c.caseReference}/${action}`+(action==='no_action'?'/'+receipt:'');
    expect((await f.prove(await f.issue(path))).status).toBe(200);
    const revision=action==='release'?2:1,proofs=await count('group_moderation_consumptions');
    await ageCommittedRecord(f.report.id);await runGroupReportOperations(settings);await runGroupReportOperations(settings);
    expect((await f.status()).data.report).toMatchObject({outcome:action,revision});
    expect(await activeRestrictions(f.report.id)).toHaveLength(0);
    expect(await db.prepare("SELECT COUNT(*) AS n FROM group_report_events WHERE origin='deadline'").first()).toEqual({n:0});
    expect(await count('group_moderation_consumptions')).toBe(proofs);
  });

  for(const firstAction of ['no_action','photo'] as const)it(`keeps another report on the same photo independent of ${firstAction}${firstAction==='photo'?' and release':''}`,async()=>{
    const f=await fixture(true),other=await f.anotherReport(f.secondReporter!,f.report.momentId);
    expect(other.receiptNumber).not.toBe(f.report.receiptNumber);
    const cases=await f.queue(),first=cases.find(c=>c.receiptNumber===f.report.receiptNumber)!;
    expect(cases).toHaveLength(2);
    const receipt=await f.read(first.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${first.caseReference}/${firstAction}/${receipt}`))).status).toBe(200);
    await ageCommittedRecord(f.report.id);await ageCommittedRecord(other.id);await runGroupReportOperations(settings);
    expect((await f.status()).data.report).toMatchObject({outcome:firstAction,revision:1});
    expect((await f.status(f.secondReporter!,other.path)).data.report).toMatchObject({outcome:'photo',revision:1,receiptNumber:other.receiptNumber});
    const otherRestrictions=await activeRestrictions(other.id);expect(otherRestrictions).toHaveLength(1);
    expect(otherRestrictions[0]).toMatchObject({target_id:f.report.momentId,case_reference:'deadline:'+other.id});
    if(firstAction==='photo') {
      const released=await f.prove(await f.issue(`/operator/group/v1/cases/${first.caseReference}/release`));
      expect(released.status).toBe(200);expect(await released.json()).toMatchObject({outcome:'release',replyAvailable:true});
    }
    await runGroupReportOperations(settings);
    expect(await activeRestrictions(f.report.id)).toHaveLength(0);
    expect(await activeRestrictions(other.id)).toEqual(otherRestrictions);
    expect((await f.status(f.secondReporter!,other.path)).data.report.replyTemplate).toBe('review_restricted_v1');
    expect((await f.status(f.reporter,other.path)).status).toBe(404);
  });

  it('keeps a stopped case, decision and unexpired seven-day evidence when closed roster cleanup runs',async()=>{
    const f=await fixture(),c=(await f.queue()).find(row=>row.receiptNumber===f.report.receiptNumber)!;
    const receipt=await f.read(c.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`))).status).toBe(200);
    const before=await db.prepare('SELECT * FROM group_report_records WHERE report_id=?').bind(f.report.id).first();
    const decisions=(await db.prepare('SELECT * FROM group_moderation_decisions WHERE case_reference=?').bind(c.caseReference).all()).results;
    const restrictions=await activeRestrictions(f.report.id);
    const evidence=(await db.prepare('SELECT object_key,content_expires_at FROM group_reports WHERE id=?').bind(f.report.id).first<{object_key:string;content_expires_at:number}>())!;
    const bytes=await (await testEnv.MODERATION_MEDIA!.get(evidence.object_key))!.arrayBuffer();
    // Synthetic historical relay deadline: the report was submitted later,
    // so its independent seven-day evidence window is still open today.
    const now=Math.floor(Date.now()/1000),old=now-172801;
    await db.prepare("UPDATE group_windows SET mode='closed' WHERE space_id=?").bind(f.w.windowId).run();
    await db.prepare("UPDATE group_moments SET state='expired',expired_at=?,cleanup_at=? WHERE id=?").bind(old,old,f.report.momentId).run();
    await db.prepare("INSERT INTO group_object_deletions SELECT id,object_key,0,?,'pending' FROM group_moments WHERE id=?").bind(old,f.report.momentId).run();
    await runGroupRelayCleanup({...settings,GROUP_RUNTIME_ENABLED:'NO',GROUP_MODERATION_RUNTIME_ENABLED:'NO'},now);
    expect(await db.prepare('SELECT id FROM group_moments WHERE id=?').bind(f.report.momentId).first()).toBeNull();
    for(const table of ['group_key_envelopes','group_roster_packets','group_rosters'])
      expect((await db.prepare(`SELECT COUNT(*) n FROM ${table} WHERE space_id=?`).bind(f.w.windowId).first<{n:number}>())!.n).toBe(0);
    expect(await db.prepare('SELECT * FROM group_report_records WHERE report_id=?').bind(f.report.id).first()).toEqual(before);
    expect((await db.prepare('SELECT * FROM group_moderation_decisions WHERE case_reference=?').bind(c.caseReference).all()).results).toEqual(decisions);
    expect(await activeRestrictions(f.report.id)).toEqual(restrictions);
    expect(await db.prepare('SELECT object_key,content_expires_at FROM group_reports WHERE id=?').bind(f.report.id).first()).toEqual(evidence);
    expect(new Uint8Array(await (await testEnv.MODERATION_MEDIA!.get(evidence.object_key))!.arrayBuffer())).toEqual(new Uint8Array(bytes));
  });
  it('records a deadline photo stop even after the original photo and relay metadata are gone',async()=>{
    const f=await fixture();
    const moment=await db.prepare('SELECT cleanup_at FROM group_moments WHERE id=?').bind(f.report.momentId).first<{cleanup_at:number}>();
    expect(moment).not.toBeNull();
    await runGroupRelayCleanup(settings,moment!.cleanup_at+1);
    await runGroupRelayCleanup(settings,moment!.cleanup_at+172802);
    expect(await db.prepare('SELECT id FROM group_moments WHERE id=?').bind(f.report.momentId).first()).toBeNull();
    await ageCommittedRecord(f.report.id);await runGroupReportOperations(settings);
    expect(await activeRestrictions(f.report.id)).toEqual([{target_kind:'photo',target_id:f.report.momentId,
      space_id:f.w.windowId,case_reference:'deadline:'+f.report.id}]);
    expect((await f.status()).data.report).toMatchObject({outcome:'photo',revision:1,replyTemplate:'review_restricted_v1'});
    expect(await count('group_moderation_decisions')).toBe(0);
  });

  it('keeps the original device reply and permits authenticated release after raw evidence cleanup',async()=>{
    const f=await fixture();await ageCommittedRecord(f.report.id);await runGroupReportOperations(settings);
    const record=await db.prepare('SELECT committed_at,evidence_expires_at FROM group_report_records WHERE report_id=?')
      .bind(f.report.id).first<{committed_at:number;evidence_expires_at:number}>();
    await disposeRawEvidence(f.report.id);
    const c=(await f.queue()).find(row=>row.receiptNumber===f.report.receiptNumber)!;
    expect(c).toMatchObject({outcome:'photo',revision:1,evidenceAvailable:0});
    expect((await f.dispatch(`/operator/group/v1/cases/${c.caseReference}/read`)).status).toBe(409);
    const retained=await f.status();expect(retained.status).toBe(200);
    expect(retained.data.report).toMatchObject({submissionState:'expired',receivedAt:record!.committed_at,evidenceExpiresAt:record!.evidence_expires_at,
      receiptNumber:f.report.receiptNumber,outcome:'photo',revision:1,replyTemplate:'review_restricted_v1'});
    const released=await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/release`));
    expect(released.status,(await released.clone().text())+' '+f.databaseFailures.join('\n')).toBe(200);
    expect(await released.json()).toMatchObject({outcome:'release',revision:2,replyAvailable:true});
    expect(await activeRestrictions(f.report.id)).toHaveLength(0);
    expect((await f.status()).data.report).toMatchObject({outcome:'release',revision:2,replyTemplate:'review_released_v1',receiptNumber:f.report.receiptNumber});
    expect((await f.status(f.owner)).status).toBe(404);
    expect((await f.status(await person(f.reporter.identity))).status).toBe(404);
    // The human matching number is neither a bearer credential nor a lookup URL.
    expect((await send(new Request('https://group.invalid'+f.report.path,{headers:{'X-Receipt-Number':f.report.receiptNumber}}),settings)).status).toBe(401);
    expect((await f.status(f.reporter,`/v3/group-windows/${f.w.windowId}/reports/${f.report.receiptNumber}/status`)).status).toBe(404);
  });

  it('purges received records at thirty days with runtime OFF, preserving unrelated reports and photos',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!;await f.read(c.caseReference);
    const other=await f.anotherReport();
    const otherBefore=await db.prepare('SELECT * FROM group_report_records WHERE report_id=?').bind(other.id).first();
    const photosBefore=(await db.prepare('SELECT * FROM group_moments ORDER BY id').all()).results;
    const off={...settings,GROUP_MODERATION_RUNTIME_ENABLED:'NO',REPORT_INGESTION_RUNTIME_ENABLED:'NO',GROUP_REPORT_RUNTIME_ENABLED:'NO'};
    await ageCommittedRecord(f.report.id,86400);await runGroupReportOperations(off);
    expect(await db.prepare('SELECT report_id FROM group_report_first_day_mail WHERE report_id=?').bind(f.report.id).first()).not.toBeNull();
    await disposeRawEvidence(f.report.id);
    await ageCommittedRecord(f.report.id,30*86400-60);await runGroupReportOperations(off);
    expect((await f.status()).data.report.outcome).toBe('received');
    await expect(db.prepare('INSERT INTO group_report_purge_tickets(report_id,revision) VALUES(?,0)').bind(f.report.id).run()).rejects.toThrow();
    await ageCommittedRecord(f.report.id,30*86400);await runGroupReportOperations(off);
    for(const table of ['group_report_records','group_report_numbers','group_report_events','group_report_mail_outbox','group_report_first_day_mail','group_moderation_cases','group_report_purge_tickets'])
      expect(await db.prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE report_id=?`).bind(f.report.id).first()).toEqual({n:0});
    expect((await f.status()).status).toBe(404);
    expect(await db.prepare('SELECT * FROM group_report_records WHERE report_id=?').bind(other.id).first()).toEqual(otherBefore);
    expect((await db.prepare('SELECT * FROM group_moments ORDER BY id').all()).results).toEqual(photosBefore);
    expect(await db.prepare('SELECT * FROM group_moderation_challenges WHERE case_reference=?').bind(c.caseReference).first()).toBeNull();
    await runGroupReportOperations(off);
    expect(await db.prepare('PRAGMA foreign_key_check').all()).toMatchObject({results:[]});
  });

  it('rechecks a received candidate stopped after selection and invalidates its earlier ticket',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    const stop=await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`);
    await ageCommittedRecord(f.report.id,30*86400);
    await db.prepare('INSERT INTO group_report_purge_tickets(report_id,revision) VALUES(?,0)').bind(f.report.id).run();
    expect(await db.prepare('SELECT report_id FROM group_report_purge_allowed WHERE report_id=?').bind(f.report.id).first()).not.toBeNull();
    let stopped=false;
    const racingDB=new Proxy(db,{get(target,name){
      if(name==='prepare')return (sql:string)=>{
        const statement=target.prepare(sql);
        if(!sql.startsWith('SELECT report_id FROM group_report_retention_due'))return statement;
        return new Proxy(statement,{get(prepared,method){
          if(method==='all')return async()=>{
            const candidates=await prepared.all();
            expect((await f.prove(stop)).status).toBe(200);stopped=true;
            return candidates;
          };
          const value=Reflect.get(prepared,method);return typeof value==='function'?value.bind(prepared):value;
        }});
      };
      const value=Reflect.get(target,name);return typeof value==='function'?value.bind(target):value;
    }});
    await expect(purgeGroupReportRecords(racingDB)).rejects.toThrow();
    expect(stopped).toBe(true);
    expect(await db.prepare('SELECT report_id FROM group_report_purge_allowed WHERE report_id=?').bind(f.report.id).first()).toBeNull();
    await expect(db.prepare('DELETE FROM group_report_records WHERE report_id=?').bind(f.report.id).run()).rejects.toThrow();
    await purgeGroupReportRecords(db);
    expect((await f.status()).data.report).toMatchObject({outcome:'photo',revision:1});
    expect(await activeRestrictions(f.report.id)).toHaveLength(1);
  });

  it('rolls back an interrupted received purge and resumes without partial proof deletion',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!;await f.read(c.caseReference);
    await ageCommittedRecord(f.report.id,30*86400);await disposeRawEvidence(f.report.id);
    const tables=['group_report_records','group_report_numbers','group_report_mail_outbox','group_moderation_cases',
      'group_moderation_challenges','group_moderation_consumptions','group_moderation_read_events','group_moderation_receipts','group_operator_counter_floors'];
    const counts=async()=>Promise.all(tables.map(count));
    const before=await counts();
    await db.prepare("CREATE TRIGGER test_interrupt_report_purge BEFORE DELETE ON group_report_records BEGIN SELECT RAISE(ABORT,'synthetic_interrupt'); END").run();
    try {
      await expect(purgeGroupReportRecords(db)).rejects.toThrow('synthetic_interrupt');
      expect(await counts()).toEqual(before);
    } finally {await db.prepare('DROP TRIGGER test_interrupt_report_purge').run();}
    await purgeGroupReportRecords(db);
    expect((await f.status()).status).toBe(404);
    expect(await db.prepare('SELECT * FROM group_moderation_challenges WHERE case_reference=?').bind(c.caseReference).first()).toBeNull();
    expect(await db.prepare('PRAGMA foreign_key_check').all()).toMatchObject({results:[]});
  });

  for(const terminal of ['no_action','release'] as const)it(`retains ${terminal} until one year, then purges its proofs without lowering the credential counter`,async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    if(terminal==='release')expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`))).status).toBe(200);
    const path=`/operator/group/v1/cases/${c.caseReference}/${terminal}`+(terminal==='no_action'?'/'+receipt:'');
    expect((await f.prove(await f.issue(path))).status).toBe(200);
    await expect(db.prepare('DELETE FROM group_report_events WHERE report_id=?').bind(f.report.id).run()).rejects.toThrow();
    await expect(db.prepare('DELETE FROM group_moderation_decisions WHERE case_reference=?').bind(c.caseReference).run()).rejects.toThrow();
    await purgeGroupReportRecords(db);
    expect((await f.status()).data.report.outcome).toBe(terminal);
    const challenges=(await db.prepare('SELECT id FROM group_moderation_challenges WHERE case_reference=?')
      .bind(c.caseReference).all<{id:string}>()).results.map(row=>row.id);
    const highWater=await db.prepare(`SELECT q.credential_id_sha256 AS credential,MAX(p.authenticator_sign_count) AS counter
      FROM group_moderation_challenges q JOIN group_moderation_consumptions p ON p.challenge_id=q.id WHERE q.case_reference=?`)
      .bind(c.caseReference).first<{credential:string;counter:number}>();expect(highWater!.counter).toBeGreaterThan(0);
    await disposeRawEvidence(f.report.id);await ageTerminalRecord(f.report.id);
    expect(await db.prepare(`SELECT retention_until=unixepoch(decided_at,'unixepoch','+1 year') AS exactYear,
      retention_until<=unixepoch() AS due FROM group_report_records WHERE report_id=?`).bind(f.report.id).first()).toEqual({exactYear:1,due:1});
    await purgeGroupReportRecords(db);
    for(const table of ['group_report_records','group_report_numbers','group_report_events','group_report_mail_outbox','group_moderation_cases'])
      expect(await db.prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE report_id=?`).bind(f.report.id).first()).toEqual({n:0});
    expect(await db.prepare('SELECT COUNT(*) AS n FROM group_moderation_decisions WHERE case_reference=?').bind(c.caseReference).first()).toEqual({n:0});
    for(const table of ['group_moderation_attempts','group_moderation_consumptions','group_moderation_read_events','group_moderation_receipts'])
      expect(await db.prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE challenge_id IN(SELECT value FROM json_each(?))`)
        .bind(JSON.stringify(challenges)).first()).toEqual({n:0});
    expect(await db.prepare('SELECT COUNT(*) AS n FROM group_moderation_challenges WHERE case_reference=?').bind(c.caseReference).first()).toEqual({n:0});
    expect(await db.prepare('SELECT sign_count FROM group_operator_counter_floors WHERE credential_id_sha256=?')
      .bind(highWater!.credential).first()).toEqual({sign_count:highWater!.counter});
    expect(await db.prepare('SELECT sign_count FROM moderation_operator_credential_counters WHERE credential_id_sha256=?')
      .bind(highWater!.credential).first()).toEqual({sign_count:highWater!.counter});
    expect((await f.status()).status).toBe(404);
    const challenge=await f.issue('/operator/group/v1/queue');
    expect((await f.dispatch(challenge.assertionPath,await f.operator.assertion(challenge.challenge,{counter:highWater!.counter}))).status).toBe(409);
    expect((await f.prove(await f.issue('/operator/group/v1/queue'))).status).toBe(200);
  });

  it('invalidates a prior release purge ticket when the same case is stopped again',async()=>{
    const f=await fixture(),c=(await f.queue())[0]!,receipt=await f.read(c.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${receipt}`))).status).toBe(200);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/release`))).status).toBe(200);
    await ageTerminalRecord(f.report.id);
    await db.prepare('INSERT INTO group_report_purge_tickets(report_id,revision) SELECT report_id,revision FROM group_report_records WHERE report_id=?')
      .bind(f.report.id).run();
    expect(await db.prepare('SELECT report_id FROM group_report_purge_allowed WHERE report_id=?').bind(f.report.id).first()).not.toBeNull();
    const fresh=await f.read(c.caseReference);
    expect((await f.prove(await f.issue(`/operator/group/v1/cases/${c.caseReference}/photo/${fresh}`))).status).toBe(200);
    expect(await db.prepare('SELECT report_id FROM group_report_purge_allowed WHERE report_id=?').bind(f.report.id).first()).toBeNull();
    await expect(db.prepare('DELETE FROM group_report_events WHERE report_id=?').bind(f.report.id).run()).rejects.toThrow();
    await expect(db.prepare('DELETE FROM group_report_records WHERE report_id=?').bind(f.report.id).run()).rejects.toThrow();
    await purgeGroupReportRecords(db);
    expect(await db.prepare('SELECT outcome,revision,retention_until FROM group_report_records WHERE report_id=?')
      .bind(f.report.id).first()).toEqual({outcome:'photo',revision:3,retention_until:null});
    expect(await activeRestrictions(f.report.id)).toHaveLength(1);
    expect((await f.status()).data.report).toMatchObject({outcome:'photo',revision:3,receiptNumber:f.report.receiptNumber});
  });
});
