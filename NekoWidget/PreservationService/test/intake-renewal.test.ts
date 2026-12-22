import { ServiceError } from '../src/contracts';
import { env } from 'cloudflare:workers';
import { beforeEach, expect, it, onTestFinished } from 'vitest';
import { renewIntake } from '../src/intake-renewal';
import { renewalPolicy as p, forecastYen, measuredCostYen, type CostObservation } from '../src/intake-renewal-policy';
import worker from '../src/intake-renewal-worker';
import { notifyIntakeState } from '../src/intake-notifications';
import { IntakeControl } from '../src/intake-control';
const db = (env as unknown as { DB: D1Database }).DB;
const base = Date.parse('2026-11-04T06:00:00Z');
const evidence = (at = base): CostObservation => ({ collectedAt: at, awsMonthlyUsd: 1,
  cloudflareMonthlyUsd: 1, awsPages: 1, oldestCoveredAt: at - 86400000, includesEntireAccounts: true });
beforeEach(async () => {
  await db.batch([db.prepare('DELETE FROM pa_intake_cost_history'), db.prepare('DELETE FROM pa_intake_renewal'),
    db.prepare('INSERT INTO pa_intake_renewal(singleton,enabled,approved_until) VALUES(1,1,?)').bind(base + 30*86400000),
    db.prepare('DELETE FROM pa_intake_control'), db.prepare('INSERT INTO pa_intake_control(singleton) VALUES(1)')]);
  const keys = Object.keys(p.limits);
  await db.prepare('UPDATE pa_intake_control SET '+keys.map(k=>k+'=?').join(',')+',enabled=1,reviewed_at=?,valid_until=?,forecast_yen=8610,monthly_attempts=3,monthly_bytes=123')
    .bind(...Object.values(p.limits),base-1000,base+100000).run();
});
const state = () => db.prepare('SELECT enabled,reviewed_at,valid_until,monthly_attempts,monthly_bytes FROM pa_intake_control').first<any>();
it('renews only approved limits, preserves counters, warns on the full forecast and bounds lifetime', async () => {
  expect(await renewIntake(db,()=>base,async()=>evidence())).toBe('renewed');
  expect(await state()).toMatchObject({enabled:1,reviewed_at:base,valid_until:base+p.lifetimeMs,monthly_attempts:3,monthly_bytes:123});
  expect(await db.prepare('SELECT warning FROM pa_intake_renewal').first()).toEqual({warning:1});
});
it.each(['paused','expired','expired-during','deadline','too-long','invalid','budget','operator'])(
 'provisional costs do not control renewal or undo a stop (%s)', async scenario => {
  if (scenario==='paused') await db.prepare('UPDATE pa_intake_control SET enabled=0').run();
  if (scenario==='expired') await db.prepare('UPDATE pa_intake_control SET valid_until=?').bind(base).run();
  if (scenario==='expired-during') await db.prepare('UPDATE pa_intake_control SET valid_until=?').bind(base+1).run();
  let clock=base;
  const result=await renewIntake(db,()=>clock,async()=>{
    if (scenario==='operator') await db.batch([
      db.prepare('UPDATE pa_intake_renewal SET enabled=0,generation=generation+1'),
      db.prepare('UPDATE pa_intake_control SET enabled=0,valid_until=reviewed_at')]);
    clock++;
    return {...evidence(),cloudflareMonthlyUsd:scenario==='budget'?100:1,
      cloudflareRolloverUntil:scenario==='deadline'?clock:scenario==='too-long'?base+86400001:
        scenario==='invalid'?NaN:base+86400000};
  });
  const blocked = scenario==='operator'||scenario==='paused';
  expect(result).toBe(scenario==='operator'?'superseded':blocked?'closed':'renewed');
  expect(await state()).toMatchObject({enabled:blocked?0:1,monthly_attempts:3,monthly_bytes:123});
  if (!blocked) expect(await db.prepare('SELECT result FROM pa_intake_cost_history').first())
    .toEqual({result:scenario==='budget'?'budget':['invalid','deadline','too-long'].includes(scenario)?'evidence-rejected':'renewed'});
});
it('refreshes admission before billing IO even if collection fails; leaves owners untouched', async () => {
  const ownersBefore = (await db.prepare('SELECT * FROM pa_owners').all()).results;
  expect(await renewIntake(db,()=>base,async()=>{expect((await state()).valid_until).toBe(base+p.lifetimeMs);throw Error('unknown');})).toBe('renewed');
  expect(await state()).toMatchObject({enabled:1,monthly_attempts:3,monthly_bytes:123});
  expect(await db.prepare('SELECT last_result FROM pa_intake_renewal').first()).toEqual({last_result:'cost-unavailable'});
  await new IntakeControl(db,()=>base,{requireRenewalAuthority:true}).admit(1);
  expect((await db.prepare('SELECT * FROM pa_owners').all()).results).toEqual(ownersBefore);
});
it('one concurrent claim makes at most one bounded provider call per six-hour slot', async () => {
  let calls=0;
  const rs=await Promise.all(Array.from({length:5},()=>renewIntake(db,()=>base,async()=>{calls++;return evidence();})));
  expect(calls).toBe(1);expect(rs.filter(r=>r==='renewed')).toHaveLength(1);
  expect(await renewIntake(db,()=>base+1000,async()=>{throw Error('must not call');})).toBe('not-due');
});
it('stale, future, unrepresentable and over-budget observations cannot veto renewal', async () => {
  for(const change of [{collectedAt:base-60000},{collectedAt:base+1},{oldestCoveredAt:base-3*86400000},{awsMonthlyUsd:Number.MAX_VALUE},{awsMonthlyUsd:1000}]){
    await db.prepare('UPDATE pa_intake_renewal SET last_slot=-1').run();
    expect(await renewIntake(db,()=>base,async()=>({...evidence(),...change}))).toBe('renewed');
    expect((await state()).enabled).toBe(1);
  }
  expect(()=>forecastYen({...evidence(),awsPages:3},base)).toThrow();
});
it('slow fee request loses its observation, not the operating grant', async () => {
  let clock=base;
  expect(await renewIntake(db,()=>clock,async()=>{clock+=p.leaseMs;return evidence(clock);})).toBe('renewed');
  expect((await state()).enabled).toBe(1);
  expect(await db.prepare('SELECT last_result FROM pa_intake_renewal').first()).toEqual({last_result:'cost-unavailable'});
});
it('operator stop or changed limits wins against a late collection', async () => {
  expect(await renewIntake(db,()=>base,async()=>{
    await db.batch([db.prepare('UPDATE pa_intake_renewal SET enabled=0,generation=generation+1'),
      db.prepare('UPDATE pa_intake_control SET enabled=0,valid_until=reviewed_at')]);return evidence();
  })).toBe('superseded');
  expect((await state()).enabled).toBe(0);
  await db.prepare('UPDATE pa_intake_renewal SET enabled=1,last_slot=-1,lease_until=0').run();
  await db.prepare('UPDATE pa_intake_control SET enabled=1').run();
  expect(await renewIntake(db,()=>base,async()=>{
    await db.prepare('UPDATE pa_intake_control SET daily_attempt_limit=1').run();return evidence();
  })).toBe('closed');expect((await state()).enabled).toBe(0);
});
it('expired authorization and malformed limits consume no paid calls', async () => {
  let calls=0;
  await db.prepare('UPDATE pa_intake_renewal SET approved_until=?').bind(base).run();
  expect(await renewIntake(db,()=>base,async()=>{calls++;return evidence();})).toBe('not-due');
  await db.prepare('UPDATE pa_intake_renewal SET approved_until=?').bind(base+86400000).run();
  await db.prepare('UPDATE pa_intake_control SET maximum_owners=101').run();
  expect(await renewIntake(db,()=>base,async()=>{calls++;return evidence();})).toBe('closed');expect(calls).toBe(0);
  expect(await db.prepare('SELECT last_result FROM pa_intake_renewal').first()).toEqual({last_result:'limits'});
});
it('cannot grant time past authorization or reset an exhausted counter', async () => {
  await db.prepare('UPDATE pa_intake_renewal SET approved_until=?').bind(base+1000).run();
  expect(await renewIntake(db,()=>base,async()=>evidence())).toBe('renewed');
  expect((await state()).valid_until).toBe(base+1000);
  await db.prepare('UPDATE pa_intake_renewal SET approved_until=?,last_slot=-1').bind(base+86400000).run();
  await db.prepare("UPDATE pa_intake_control SET month='2026-11',monthly_attempts=?").bind(p.limits.monthly_attempt_limit).run();
  await renewIntake(db,()=>base,async()=>evidence());
  await expect(new IntakeControl(db,()=>base).admit(1)).rejects.toMatchObject({code:'PRESERVATION_INTAKE_PAUSED'});
  expect((await state()).monthly_attempts).toBe(p.limits.monthly_attempt_limit);
});
it('public entry is 404 and OFF scheduled invocation touches no dependency', async () => {
  expect(worker.fetch().status).toBe(404);
  const noDB=new Proxy({} as D1Database,{get(){throw Error('must not read');}});
  await worker.scheduled({} as ScheduledController,{ENVIRONMENT:'production',INTAKE_RENEWAL_ENABLED:'NO',DB:noDB});
  await worker.scheduled({} as ScheduledController,{ENVIRONMENT:'staging',INTAKE_RENEWAL_ENABLED:'YES',DB:noDB});
});

it('preserves the original measured cost calculation alongside the forecast', async () => {
  const o={...evidence(),awsMonthlyUsd:14,cloudflareMonthlyUsd:0};
  expect(measuredCostYen(o,base)).toBeGreaterThanOrEqual(5000);
  expect(forecastYen(o,base)).toBe(Math.ceil((14+5+9.5+4.96)*160*1.1+3000));
  expect(await renewIntake(db,()=>base,async()=>o)).toBe('renewed');
  expect(await db.prepare('SELECT warning FROM pa_intake_renewal').first()).toEqual({warning:1});
});
it('forecast at or above 10000 alerts without closing even while measured cost is less', async () => {
  const o={...evidence(),awsMonthlyUsd:23,cloudflareMonthlyUsd:0};
  expect(measuredCostYen(o,base)).toBeLessThan(10000);
  expect(forecastYen(o,base)).toBeGreaterThanOrEqual(10000);
  expect(await renewIntake(db,()=>base,async()=>o)).toBe('renewed');
  expect((await state()).enabled).toBe(1);
  expect(await db.prepare('SELECT last_result FROM pa_intake_renewal').first()).toEqual({last_result:'budget'});
});

it('includes the full polling ceiling only in the forecast',async()=>{
 const o={...evidence(),awsMonthlyUsd:12,cloudflareMonthlyUsd:0};
 expect(measuredCostYen(o,base)).toBeCloseTo(4664);
 expect(forecastYen(o,base)).toBe(8610);
 expect(await renewIntake(db,()=>base,async()=>o)).toBe('renewed');
 expect(await db.prepare('SELECT warning FROM pa_intake_renewal').first()).toEqual({warning:1});
 const high={...o,awsMonthlyUsd:23};expect(forecastYen(high,base)).toBe(Math.ceil((23+5+9.5+4.96)*160*1.1+3000));
});

const offline = async () => { throw new ServiceError('COST_FETCH_INTERRUPTED',503); };
it('reports unavailable cost separately, deduplicates outages, and resumes forecast notices', async () => {
  const sent:string[]=[];
  for (const [index,missing] of [false,true,true,false].entries()) {
    const at=base+index*p.intervalMs;
    expect(await renewIntake(db,()=>at,missing?offline:async()=>evidence(at))).toBe('renewed');
    expect(await db.prepare('SELECT warning,forecast_yen FROM pa_intake_renewal').first())
      .toEqual(missing?{warning:0,forecast_yen:null}:{warning:1,forecast_yen:8610});
    await notifyIntakeState({DB:db,GROUP_REPORT_EMAIL_ENABLED:'YES'},at,async(_,kind)=>{sent.push(kind);},()=>{});
  }
  expect(sent).toEqual(['warning','unavailable','warning']);
});

async function breakFinalBatch() {
  await db.prepare(`CREATE TRIGGER fail_final BEFORE UPDATE ON pa_intake_cost_history
    BEGIN SELECT RAISE(ABORT,'final history unavailable'); END`).run();
  onTestFinished(async () => { await db.prepare('DROP TRIGGER fail_final').run(); });
}
it.each(['budget','evidence-rejected','credentials'])('reports a rolled-back %s history write without closing', async reason => {
  await breakFinalBatch();
  await expect(renewIntake(db,()=>base,async()=>{
    if (reason==='credentials') throw new ServiceError('COST_CREDENTIAL_REJECTED',503);
    return reason==='budget'?{...evidence(),awsMonthlyUsd:100}:evidence(base-60000);
  })).rejects.toThrow(/final history unavailable/);
  expect(await state()).toMatchObject({enabled:1,valid_until:base+p.lifetimeMs,monthly_attempts:3,monthly_bytes:123});
  expect(await db.prepare('SELECT last_result FROM pa_intake_renewal').first()).toEqual({last_result:'cost-unavailable'});
});
it('a failed batch cannot change an operator receipt issued during collection', async () => {
  await breakFinalBatch();
  await expect(renewIntake(db,()=>base,async()=>{
    await db.prepare('UPDATE pa_intake_control SET valid_until=?').bind(base+1234).run();
    return {...evidence(),awsMonthlyUsd:100};
  })).rejects.toThrow();
  expect(await state()).toMatchObject({enabled:1,reviewed_at:base,valid_until:base+1234});
});
it('new owners and current users can save through repeated failures and high estimates', async () => {
  const owner=crypto.randomUUID();
  for(let index=0;index<10;index++) {
    const at=base+index*p.intervalMs;
    const result=await renewIntake(db,()=>at,index%3===0?async()=>({...evidence(at),awsMonthlyUsd:500}):offline);
    expect(result).toBe('renewed');
    const gate = new IntakeControl(db,()=>at+p.intervalMs-1,{requireRenewalAuthority:true});
    await gate.createOwner(index===0?owner:crypto.randomUUID(),crypto.randomUUID().replaceAll('-','').repeat(2),at);
    await gate.admitMutation(owner,5);
    await gate.admit(1);
    expect((await state()).valid_until).toBe(at+p.lifetimeMs);
  }
  const expiry=base+9*p.intervalMs+p.lifetimeMs;
  await expect(new IntakeControl(db,()=>expiry,{requireRenewalAuthority:true}).admit(1))
    .rejects.toMatchObject({code:'PRESERVATION_INTAKE_PAUSED'});
});
it('recovers on the next scheduled success without losing concurrent admissions', async () => {
  const previous = base - p.intervalMs, next = base+p.intervalMs;
  await db.prepare('UPDATE pa_intake_control SET reviewed_at=?').bind(previous-1000).run();
  await renewIntake(db,()=>previous,async()=>evidence(previous));
  const result = await renewIntake(db,()=>base,async()=>{
    await new IntakeControl(db,()=>base).admit(7);
    return offline();
  });
  expect(result).toBe('renewed');
  expect(await renewIntake(db,()=>next,async()=>evidence(next))).toBe('renewed');
  expect(await state()).toMatchObject({enabled:1,reviewed_at:next,valid_until:next+p.lifetimeMs,monthly_bytes:7});
  const later = next+p.intervalMs;
  expect(await renewIntake(db,()=>later,async()=>{
    await new IntakeControl(db,()=>later).admit(5);
    return evidence(later);
  })).toBe('renewed');
  expect((await state()).monthly_bytes).toBe(12);
});
it('never revives an already closed intake or overwrites a newer review on fetch failure', async () => {
  await db.prepare('UPDATE pa_intake_control SET enabled=0').run();
  expect(await renewIntake(db,()=>base,offline)).toBe('closed');
  const next = base+p.intervalMs;
  await db.prepare('UPDATE pa_intake_control SET enabled=1').run();
  expect(await renewIntake(db,()=>next,async()=>{
    await db.prepare('UPDATE pa_intake_control SET reviewed_at=?,valid_until=?,enabled=1').bind(next,next+1000).run();
    return offline();
  })).toBe('superseded');
  expect(await state()).toMatchObject({enabled:1,reviewed_at:next,valid_until:next+1000});
});
it('keeps the latest 60 slots, independent of notifications and control state',async()=>{
  const slot = Math.floor(base/p.intervalMs);
  await db.batch(Array.from({length:60},(_,i)=>db.prepare(`INSERT INTO pa_intake_cost_history
    (slot,checked_at,result,provider,stage,reason) VALUES(?,?,'renewed','both','decision','renewed')`).bind(slot-60+i,base)));
  await renewIntake(db,()=>base,offline);
  expect(await db.prepare('SELECT count(*) AS n,min(slot) AS first,max(slot) AS last FROM pa_intake_cost_history').first())
    .toEqual({n:60,first:slot-59,last:slot});
});
