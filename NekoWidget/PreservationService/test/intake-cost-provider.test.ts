import { env } from 'cloudflare:workers';
import { IntakeControl } from '../src/intake-control';
import { notifyIntakeState } from '../src/intake-notifications';
import { renewIntake } from '../src/intake-renewal';
import { expect, it } from 'vitest';
import { collectCosts, type CostFetch } from '../src/intake-cost-provider';
import type { CostDiagnosticEvent } from '../src/intake-cost-diagnostic';
import { forecastYen, renewalPolicy as policy } from '../src/intake-renewal-policy';
const now=Date.parse('2026-11-04T06:00:00Z'),day=86400000;
const config={COST_AWS_ACCOUNT_ID:'123456789012',COST_AWS_ACCESS_KEY_ID:'synthetic',COST_AWS_SECRET_ACCESS_KEY:'synthetic',
  COST_CLOUDFLARE_ACCOUNT_ID:'a'.repeat(32),COST_CLOUDFLARE_TOKEN:'synthetic'};
const periods=(at=now)=>{
 const end=Math.floor(at/day)*day;
 return Array.from({length:30},(_,i)=>({TimePeriod:{Start:new Date(end-(30-i)*day).toISOString().slice(0,10),End:new Date(end-(29-i)*day).toISOString().slice(0,10)},
  Estimated:true,Groups:[{Keys:['Amazon Simple Storage Service'],Metrics:{UnblendedCost:{Amount:'0.01',Unit:'USD'}}}]}));
};
const cf=()=>({success:true,errors:[],messages:[],result:[{BillingAccountId:config.COST_CLOUDFLARE_ACCOUNT_ID,BillingCurrency:'USD',
  ChargeCategory:'Usage',ServiceName:'Workers Standard',SubscriptionId:'test-subscription',BillingPeriodStart:'2026-11-01T00:00:00Z',
  ChargePeriodStart:'2026-11-01T00:00:00Z',ChargePeriodEnd:'2026-11-04T00:00:00Z',ContractedCost:0.01}]});
it('uses account-scoped 30-day AWS data and the Cloudflare billing cycle, exactly one call each',async()=>{
 let aws=0,cloudflare=0;
 const fetcher:CostFetch=async(input,init)=>{
  if(String(input).includes('ce.us-east-1.amazonaws.com')){
   aws++;const body=JSON.parse(String(init?.body));expect(body.Filter.And[0].Dimensions.Values).toEqual([config.COST_AWS_ACCOUNT_ID]);
   expect(body.Filter.And[1].Not.Dimensions.Values).toEqual(['Credit','Refund']);expect(body.NextPageToken).toBeUndefined();
   expect(init?.redirect).toBe('manual');return Response.json({ResultsByTime:periods()});
  }
  cloudflare++;expect(String(input)).toBe(`https://api.cloudflare.com/client/v4/accounts/${config.COST_CLOUDFLARE_ACCOUNT_ID}/billable-usage`);
  return Response.json(cf());
 };
 const result=await collectCosts(config,()=>now,fetcher);
 expect(aws).toBe(1);expect(cloudflare).toBe(1);expect(result.awsPages).toBe(1);expect(result.awsMonthlyUsd).toBeCloseTo(0.31);
 expect(result.cloudflareMonthlyUsd).toBeCloseTo(0.01*31/3);
});
it('two pages finish normally; a third page is rejected without fetching it',async()=>{
 for(const overflow of [false,true]){
  let aws=0;
  const fetcher:CostFetch=async(input)=>{
   if(!String(input).includes('amazonaws.com'))return Response.json(cf());
   aws++;return Response.json({ResultsByTime:periods().slice(aws===1?0:15,aws===1?15:30),
    ...(aws===1?{NextPageToken:'second'}:overflow?{NextPageToken:'third'}:{})});
  };
  if(overflow)await expect(collectCosts(config,()=>now,fetcher)).rejects.toThrow();
  else expect((await collectCosts(config,()=>now,fetcher)).awsPages).toBe(2);
  expect(aws).toBe(2);
 }
});
it('rejects unavailable, incomplete, duplicate, negative, and wrong-currency AWS evidence without retries',async()=>{
 for(const kind of ['client-error','incomplete','duplicate','negative','currency']){
  let calls=0;
  await expect(collectCosts(config,()=>now,async()=>{
   calls++;if(kind==='client-error')return new Response(null,{status:400});
   const rows=periods();if(kind==='incomplete')rows.pop();if(kind==='duplicate')rows.push(rows[0]!);
   if(kind==='negative')rows[0]!.Groups[0]!.Metrics.UnblendedCost.Amount='-1';
   if(kind==='currency')rows[0]!.Groups[0]!.Metrics.UnblendedCost.Unit='JPY';
   return Response.json({ResultsByTime:rows});
  })).rejects.toThrow();expect(calls).toBe(1);
 }
});
it('never interprets forbidden, empty, foreign-account, stale or future Cloudflare usage as zero',async()=>{
 for(const kind of ['http','empty','foreign','stale','future','currency','notice','duplicate']){
  const fetcher:CostFetch=async(input)=>{
   if(String(input).includes('amazonaws.com'))return Response.json({ResultsByTime:periods()});
   if(kind==='http')return new Response(null,{status:403});
   const data=cf();if(kind==='empty')data.result=[];
   if(kind==='duplicate')data.result.push({...data.result[0]!});
   if(kind==='foreign')data.result[0]!.BillingAccountId='b'.repeat(32);
   if(kind==='stale')data.result[0]!.ChargePeriodEnd='2026-11-02T00:00:00Z';
   if(kind==='future')data.result[0]!.ChargePeriodEnd='2026-11-05T00:00:00Z';
   if(kind==='currency')data.result[0]!.BillingCurrency='JPY';
   if(kind==='notice')(data.messages as any[]).push({message:'partial'});
   return Response.json(data);
  };
  await expect(collectCosts(config,()=>now,fetcher)).rejects.toThrow();
 }
});

function acrossCloudflareBoundary() {
 const data = cf();
 const row = data.result[0]!;
 data.result.push({...row, BillingPeriodStart:'2026-10-01T00:00:00Z',
  ChargePeriodStart:'2026-10-01T00:00:00Z', ChargePeriodEnd:row.BillingPeriodStart, ContractedCost:31});
 return data;
}

function withCloudflare(data: ReturnType<typeof cf>): CostFetch {
 return async input => Response.json(String(input).includes('amazonaws.com') ? {ResultsByTime:periods()} : data);
}

it('uses the larger monthly estimate per subscription and counts only current charges in the cycle total', async () => {
 const data = acrossCloudflareBoundary();
 data.result.push({...data.result[0]!, SubscriptionId:'different-subscription',
  BillingPeriodStart:'2026-11-02T00:00:00Z', ChargePeriodStart:'2026-11-02T00:00:00Z', ContractedCost:2});
 const events: CostDiagnosticEvent[] = [];
 const result = await collectCosts(config,()=>now,withCloudflare(data),event=>events.push(event));
 expect(result.cloudflareMonthlyUsd).toBe(62);
 expect(events[0]?.costs?.cloudflareCycleUsd.workers).toBeCloseTo(2.01);

 data.result[0]!.ContractedCost = 6;
 const higherCurrent = await collectCosts(config,()=>now,withCloudflare(data));
 expect(higherCurrent.cloudflareMonthlyUsd).toBe(93);
});

it('rejects missing recurring aggregates, coverage gaps, and charges crossing the next billing start', async () => {
 for (const failure of ['missing-series','gap','prior-gap','crossing']) {
  const data = acrossCloudflareBoundary();
  const [current, previous] = data.result;
  if (failure === 'missing-series') data.result.push({...previous!, ServiceName:'R2'});
  if (failure === 'gap') current!.ChargePeriodStart = '2026-11-02T00:00:00Z';
  if (failure === 'prior-gap') previous!.ChargePeriodEnd = '2026-10-31T00:00:00Z';
  if (failure === 'crossing') previous!.ChargePeriodEnd = '2026-11-02T00:00:00Z';
  await expect(collectCosts(config,()=>now,withCloudflare(data))).rejects.toMatchObject({code:'COST_EVIDENCE_UNAVAILABLE'});
 }
});

it('rejects a missing new cycle even if the completed cycle is less than 48 hours old', async () => {
 const data = acrossCloudflareBoundary();
 data.result.shift();
 const at = Date.parse('2026-11-02T06:00:00Z');
 const fetcher: CostFetch = async input => Response.json(String(input).includes('amazonaws.com') ? {ResultsByTime:periods(at)} : data);
 const events: CostDiagnosticEvent[] = [];
 await expect(collectCosts(config,()=>at,fetcher,event=>events.push(event))).rejects.toMatchObject({code:'COST_EVIDENCE_UNAVAILABLE'});
 expect(events[0]).toMatchObject({provider:'cloudflare',stage:'coverage',reason:'missing_days_or_services'});
});

it('keeps a month-end billing anchor after a shorter month', async () => {
 const data = acrossCloudflareBoundary();
 const [current, previous] = data.result;
 previous!.BillingPeriodStart = previous!.ChargePeriodStart = '2026-01-31T00:00:00Z';
 previous!.ChargePeriodEnd = current!.BillingPeriodStart = current!.ChargePeriodStart = '2026-02-28T00:00:00Z';
 current!.ChargePeriodEnd = '2026-03-28T00:00:00Z';
 const collectAt = (dayOfMonth: number) => {
  const at = Date.UTC(2026, 2, dayOfMonth, 6);
  return collectCosts(config,()=>at,async input => Response.json(
   String(input).includes('amazonaws.com') ? {ResultsByTime:periods(at)} : data));
 };
 expect((await collectAt(28)).cloudflareRolloverUntil).toBeUndefined();
 current!.ChargePeriodEnd = '2026-03-31T00:00:00Z';
 expect((await collectAt(31)).cloudflareRolloverUntil).toBe(Date.UTC(2026,3,1));
 await expect(collectAt(32)).rejects.toMatchObject({code:'COST_EVIDENCE_UNAVAILABLE'});
});

const boundary = Date.parse('2026-12-22T00:00:00Z');
function rollover(oldEnd = boundary, hours = 0) {
 const data = cf(), row = data.result[0]!;
 row.BillingPeriodStart = row.ChargePeriodStart = '2026-11-22T00:00:00Z';
 row.ChargePeriodEnd = new Date(oldEnd).toISOString();
 row.ContractedCost = 0.3;
 if (hours) data.result.push({...row, BillingPeriodStart:new Date(boundary).toISOString(),
  ChargePeriodStart:new Date(boundary).toISOString(), ChargePeriodEnd:new Date(boundary+hours*3600000).toISOString(),
  ContractedCost:0.001});
 return data;
}

it('continues intake across rollover and missing statements, reporting provisional and unavailable costs', async () => {
 const db=(env as unknown as {DB:D1Database}).DB;
 await db.prepare('UPDATE pa_intake_renewal SET enabled=1,last_slot=-1,lease_until=0,approved_until=?').bind(boundary+3*day).run();
 await db.prepare('UPDATE pa_intake_control SET '+Object.keys(policy.limits).map(k=>k+'=?').join(',')+
  ',enabled=1,reviewed_at=0,monthly_attempts=3,monthly_bytes=123').bind(...Object.values(policy.limits)).run();
 const state=()=>db.prepare('SELECT c.enabled,c.valid_until,r.forecast_yen,c.monthly_attempts,c.monthly_bytes FROM pa_intake_control c JOIN pa_intake_renewal r USING(singleton)').first();
 const at=(slot:number)=>boundary+slot*policy.intervalMs+60000;
 const run=(slot:number,data:ReturnType<typeof cf>)=>renewIntake(db,()=>at(slot),record=>
  collectCosts(config,()=>at(slot),async input=>Response.json(String(input).includes('amazonaws.com')
   ? {ResultsByTime:periods(at(slot))} : data),record));

 const before=rollover(boundary-day);
 const notices:string[]=[];
 const notify=(t:number)=>notifyIntakeState({DB:db,GROUP_REPORT_EMAIL_ENABLED:'YES'},t,
   async (_,kind)=>{notices.push(kind);},()=>{});
 const admit=(t:number)=>new IntakeControl(db,()=>t,{requireRenewalAuthority:true}).admit(1);
 before.result[0]!.ContractedCost=13;
 expect(await run(-1,before)).toBe('renewed');
 const prior=await state();
 expect(prior?.forecast_yen).toBeGreaterThan(8610);
 for (const slot of [0,1,2,3]) {
  const data=slot===0 ? before : slot===1 ? rollover() : rollover(boundary,slot*6);
  expect(await run(slot,data)).toBe('renewed');
  expect(await state()).toEqual({enabled:1,valid_until:at(slot)+policy.lifetimeMs,
   forecast_yen:prior?.forecast_yen,monthly_attempts:3,monthly_bytes:123});
  expect(await db.prepare('SELECT result,reason FROM pa_intake_cost_history WHERE slot=?')
   .bind(Math.floor(at(slot)/policy.intervalMs)).first()).toEqual({result:'renewed',reason:'billing_rollover'});
  await notify(at(slot));
 }
 expect(notices).not.toContain('closed');
 await admit(boundary+day-1);
 await admit(boundary+day);
 expect(await run(4,rollover())).toBe('renewed');
 expect(await state()).toMatchObject({enabled:1,forecast_yen:null});
 await notify(at(4));
 expect(notices).toEqual(['provisional','unavailable']);
 expect(await run(5,rollover(boundary,24))).toBe('renewed');
 expect(await state()).toMatchObject({enabled:1,valid_until:at(5)+policy.lifetimeMs,forecast_yen:8610});
 await admit(at(5));
});

it('projects reported first-day costs immediately and never treats old charges as new spend', async () => {
 const events: CostDiagnosticEvent[]=[];
 const at=boundary+policy.intervalMs;
 const old=await collectSparse(rollover(),at,events);
 expect(old.cloudflareMonthlyUsd).toBeCloseTo(0.3*31/30);
 expect(events[0]?.costs?.cloudflareCycleUsd.workers).toBe(0);
 const data=rollover(boundary,6);
 data.result[1]!.ContractedCost=1;
 const high=await collectSparse(data,at,events);
 expect(high.cloudflareMonthlyUsd).toBe(124);
 expect(forecastYen(high,at)).toBeGreaterThan(policy.actionYen);
 expect(events[1]?.costs?.cloudflareCycleUsd.workers).toBe(1);
 expect(high.cloudflareRolloverUntil).toBe(boundary+day);
});

it('only allows the last daily account cutoff, never backfills gaps or borrows another subscription’s data', async () => {
 for (const failure of ['gap','end','lag','cross','missing','duplicate','no-prior','wrong-month','late','incomplete']) {
  const data=rollover(boundary,6);
  const [previous,current]=data.result;
  if (failure==='gap') current!.ChargePeriodStart=new Date(boundary+1).toISOString();
  if (failure==='end') { data.result.pop(); previous!.ChargePeriodEnd=new Date(boundary-1).toISOString(); }
  if (failure==='lag') current!.SubscriptionId='other';
  if (failure==='cross') { data.result.pop(); previous!.ChargePeriodEnd=new Date(boundary+1).toISOString(); }
  if (failure==='missing') data.result.push({...previous!,ServiceName:'R2 Storage'});
  if (failure==='duplicate') data.result.push({...current!});
  if (failure==='no-prior') data.result.shift();
  if (failure==='wrong-month') previous!.BillingPeriodStart=previous!.ChargePeriodStart='2026-11-21T00:00:00Z';
  if (failure==='late') data.result.pop();
  if (failure==='incomplete') previous!.ChargePeriodEnd=new Date(boundary-day).toISOString();
  const at=boundary+(failure==='late'?day:policy.intervalMs);
  await expect(collectSparse(data,at),failure).rejects.toMatchObject({code:'COST_EVIDENCE_UNAVAILABLE'});
 }
 const lagged=rollover(boundary-day);
 lagged.result.push({...rollover().result[0]!,SubscriptionId:'up-to-date'});
 await expect(collectSparse(lagged,boundary)).rejects.toThrow();
 const mixed=rollover();
 mixed.result.push({...lagged.result[0]!,SubscriptionId:'ordinary',BillingPeriodStart:'2026-12-01T00:00:00Z',
  ChargePeriodStart:'2026-12-01T00:00:00Z',ChargePeriodEnd:new Date(boundary).toISOString(),ContractedCost:1});
 const result=await collectSparse(mixed,boundary);
 expect(result.cloudflareMonthlyUsd).toBeCloseTo(31/21+0.3*31/30);
 expect(result.cloudflareRolloverUntil).toBe(boundary+day);
});

it('missing credentials make no provider requests',async()=>{
 let calls=0;await expect(collectCosts({},()=>now,async()=>{calls++;throw Error();})).rejects.toThrow();expect(calls).toBe(0);
});

it.each([401,403])('renews independently on a billing HTTP %i without retrying either provider', async status => {
 const db=(env as unknown as {DB:D1Database}).DB;
 for (const provider of ['aws','cloudflare']) {
  await db.prepare('UPDATE pa_intake_renewal SET enabled=1,last_slot=-1,lease_until=0,approved_until=?').bind(now+day).run();
  await db.prepare('UPDATE pa_intake_control SET '+Object.keys(policy.limits).map(k=>k+'=?').join(',')+
   ',enabled=1,reviewed_at=?,valid_until=?,forecast_yen=8610').bind(...Object.values(policy.limits),now-1000,now+day/12).run();
  const calls:string[]=[], waits:number[]=[];
  const fetcher:CostFetch=async input=>{
   const name=String(input).includes('amazonaws.com')?'aws':'cloudflare';
   calls.push(name);
   return name===provider?new Response(null,{status}):Response.json({ResultsByTime:periods()});
  };
  expect(await renewIntake(db,()=>now,record=>collectCosts(config,()=>now,fetcher,record,async ms=>{waits.push(ms);}))).toBe('renewed');
  expect(calls).toEqual(provider==='aws'?['aws']:['aws','cloudflare']);
  expect(waits).toEqual([]);
  expect(await db.prepare('SELECT enabled,valid_until FROM pa_intake_control').first()).toEqual({enabled:1,valid_until:now+policy.lifetimeMs});
  expect(await db.prepare('SELECT result,provider,http_status FROM pa_intake_cost_history WHERE slot=?')
   .bind(Math.floor(now/policy.intervalMs)).first()).toEqual({result:'credentials',provider,http_status:status});
 }
});

it('emits one fixed diagnostic without changing failures or exposing provider data', async () => {
 for (const scenario of ['aws-fetch','aws-json','aws-integrity','aws-coverage','cf-fetch','cf-integrity','cf-freshness']) {
  const events: any[] = [];
  const fetcher: CostFetch = async input => {
   const aws = String(input).includes('amazonaws.com');
   if (scenario === (aws ? 'aws-fetch' : 'cf-fetch')) return new Response('private body token', {status:503});
   if (aws) {
    if (scenario === 'aws-json') return new Response('private invalid json');
    const rows=periods();
    if (scenario === 'aws-coverage') rows.pop();
    if (scenario === 'aws-integrity') rows[0]!.Groups[0]!.Metrics.UnblendedCost.Unit='PRIVATE';
    return Response.json({ResultsByTime:rows});
   }
   const data=cf();
   if (scenario==='cf-integrity') data.result[0]!.BillingAccountId='private-account';
   if (scenario==='cf-freshness') data.result[0]!.ChargePeriodEnd='2026-11-02T00:00:00Z';
   return Response.json(data);
  };
  await expect(collectCosts(config,()=>now,fetcher,e=>events.push(e),async()=>{})).rejects.toThrow();
  expect(events).toHaveLength(1);
  expect(events[0].outcome).toBe('failure');
  expect(events[0].provider).toBe(scenario.startsWith('aws')?'aws':'cloudflare');
  expect(events[0].stage).toBe(scenario.split('-')[1]==='fetch'?'fetch':scenario.split('-')[1]);
  expect(events[0].costs).toBeUndefined();
  if (scenario === 'aws-coverage') { expect(events[0].awsDays).toBe(29); expect(events[0].awsPreviousDayPresent).toBe(false); }
  expect(JSON.stringify(events)).not.toMatch(/private|synthetic|123456789012|test-subscription/);
 }
});
it('successful aggregates use fixed categories and logging cannot change the result or exception', async () => {
 const events:any[]=[];
 const fetcher:CostFetch=async input=>{
  if(String(input).includes('amazonaws.com')) {
   const rows=periods(); rows[0]!.Groups.push({Keys:['private-service-name'],Metrics:{UnblendedCost:{Amount:'0.02',Unit:'USD'}}});
   return Response.json({ResultsByTime:rows});
  }
  return Response.json(cf());
 };
 const result=await collectCosts(config,()=>now,fetcher,e=>events.push(e));
 expect(events).toHaveLength(1); expect(events[0].outcome).toBe('success');
 expect(events[0].costs.aws30DayUsd.s3).toBeCloseTo(0.30);
 expect(events[0].costs.aws30DayUsd.other).toBeCloseTo(0.02);
 expect(events[0].costs.cloudflareCycleUsd.workers).toBeCloseTo(0.01);
 expect(JSON.stringify(events)).not.toContain('private-service-name');
 expect(await collectCosts(config,()=>now,fetcher,()=>{throw Error('logger');})).toEqual(result);
 const original=new Error('private transport failure');
 await expect(collectCosts(config,()=>now,async()=>{throw original;},()=>{throw Error('logger');},async()=>{})).rejects.toMatchObject({code:'COST_FETCH_INTERRUPTED'});
});

// Same sparse-meter shape as the 1129b billing response, with synthetic IDs/costs.
function sparseUsage() {
 const row = cf().result[0]!;
 return {success:true,errors:[],messages:[],result:[
  {...row,BillingPeriodStart:'2026-10-22T00:00:00Z',ChargePeriodStart:'2026-10-22T00:00:00Z',
   ChargePeriodEnd:'2026-11-22T00:00:00Z',ContractedCost:0.1},
  {...row,BillingPeriodStart:'2026-11-22T00:00:00Z',ChargePeriodStart:'2026-11-22T00:00:00Z',
   ChargePeriodEnd:'2026-11-28T00:00:00Z',ContractedCost:0.1},
  {...row,ServiceName:'Artifacts Operations — 10,000 included',BillingPeriodStart:'2026-11-22T00:00:00Z',
   ChargePeriodStart:'2026-11-26T00:00:00Z',ChargePeriodEnd:'2026-11-27T00:00:00Z',ContractedCost:0},
 ]};
}
const sparseAt = Date.parse('2026-11-29T06:01:00Z');
function collectSparse(data: ReturnType<typeof sparseUsage>, at = sparseAt, events: CostDiagnosticEvent[] = []) {
 return collectCosts(config,()=>at,async input => Response.json(
  String(input).includes('amazonaws.com') ? {ResultsByTime:periods(at)} : data),e=>events.push(e));
}
it('accepts an old zero-cost sparse meter and uses account freshness for renewal eligibility', async () => {
 const result = await collectSparse(sparseUsage());
 expect(result.oldestCoveredAt).toBe(Date.parse('2026-11-28T00:00:00Z'));
 expect(result.cloudflareMonthlyUsd).toBeCloseTo(0.1 * 31 / 6);
 expect(forecastYen(result,sparseAt)).toBeLessThan(policy.actionYen);
});
it('accepts at most 1% of the stop level, but rejects a stale service above it using current cycle charges', async () => {
 const threshold = policy.actionYen * 0.01 / (policy.yenPerUsd * policy.taxMultiplier);
 for (const cost of [0,threshold,threshold + 0.001]) {
  const data = sparseUsage();data.result[2]!.ContractedCost = cost;
  const events: CostDiagnosticEvent[] = [];
  if (cost <= threshold) await expect(collectSparse(data,sparseAt,events)).resolves.toHaveProperty('oldestCoveredAt');
  else {
   await expect(collectSparse(data,sparseAt,events)).rejects.toMatchObject({code:'COST_EVIDENCE_UNAVAILABLE'});
   expect(events[0]).toMatchObject({stage:'freshness',reason:'stale_material_service',
    cloudflareCoverage:{staleServices:['Artifacts Operations — 10,000 included']}});
  }
 }
});
it('aggregates a stale service across charge series before comparing with 1%', async () => {
 const data = sparseUsage();data.result[2]!.ContractedCost = 0.3;
 data.result.push({...data.result[2]!,SubscriptionId:'another-subscription'});
 const events: CostDiagnosticEvent[]=[];
 await expect(collectSparse(data,sparseAt,events)).rejects.toThrow();
 expect(events[0]).toMatchObject({stage:'freshness',reason:'stale_material_service'});
});
it('accepts exactly 48 hours of account age and rejects one millisecond more, even when all charges are tiny', async () => {
 const at = Date.parse('2026-11-30T00:00:00Z');
 await expect(collectSparse(sparseUsage(),at)).resolves.toHaveProperty('oldestCoveredAt');
 const events: CostDiagnosticEvent[] = [];
 await expect(collectSparse(sparseUsage(),at+1,events)).rejects.toThrow();
 expect(events[0]).toMatchObject({stage:'freshness',reason:'stale_account',cloudflareCoverage:{
  oldestUsageStart:Date.parse('2026-10-22T00:00:00Z'),oldestUsageEnd:Date.parse('2026-11-22T00:00:00Z'),
  latestUsageEnd:Date.parse('2026-11-28T00:00:00Z'),cycles:[
   {billingStart:Date.parse('2026-10-22T00:00:00Z'),rows:1,missingDays:0},
   {billingStart:Date.parse('2026-11-22T00:00:00Z'),rows:2,missingDays:0},
  ],staleServices:['Workers Standard','Artifacts Operations — 10,000 included'],cyclesTruncated:false}});
});
it('uses freshness across subscriptions without relaxing cycle coverage or losing stale costs from the estimate', async () => {
 const data = sparseUsage();data.result[2]!.ContractedCost=0.5;
 data.result[2]!.SubscriptionId='another-subscription';
 data.result.push({...data.result[1]!,SubscriptionId:'another-subscription',ChargePeriodEnd:'2026-11-27T00:00:00Z',ContractedCost:0});
 const result=await collectSparse(data);
 expect(result.cloudflareMonthlyUsd).toBeCloseTo(0.1*31/6+0.5*31/5);
 data.result[1]!.ChargePeriodStart='2026-11-23T00:00:00Z';
 const events: CostDiagnosticEvent[]=[];
 await expect(collectSparse(data,sparseAt,events)).rejects.toThrow();
 expect(events[0]).toMatchObject({stage:'coverage',cloudflareCoverage:{cycles:[
  {missingDays:0},{missingDays:1},{missingDays:0}]}});
});
it('includes period diagnostics on future-date rejection but never copies private labels or identifiers', async () => {
 const data=sparseUsage();data.result[2]!.ServiceName='private label with account@example.invalid';
 data.result[1]!.ChargePeriodEnd='2026-12-01T00:00:00Z';
 const events: CostDiagnosticEvent[]=[];
 await expect(collectSparse(data,sparseAt,events)).rejects.toThrow();
 expect(events[0]).toMatchObject({stage:'period',reason:'invalid_period',
  cloudflareCoverage:{staleServices:['Other Cloudflare service']}});
 expect(JSON.stringify(events)).not.toMatch(/private|synthetic|123456789012|test-subscription|aaaaaa|ChargeDescription/);
});


it('recovers a missing response on the same page and bounds paid calls across both pages', async () => {
  const pages:(string|undefined)[]=[], waits:number[]=[];
  let cfCalls=0;
  const events:CostDiagnosticEvent[]=[];
  const result=await collectCosts(config,()=>now,async(input,init)=>{
    if(String(input).includes('amazonaws.com')) {
      const token=JSON.parse(String(init?.body)).NextPageToken;
      pages.push(token);
      if(pages.length===1) throw TypeError('synthetic no response');
      if(pages.length===3) return new Response(null,{status:503});
      return Response.json(token?{ResultsByTime:periods().slice(15)}:{ResultsByTime:periods().slice(0,15),NextPageToken:'second'});
    }
    cfCalls++;
    if(cfCalls===1) return new Response(new ReadableStream({start(controller){controller.error(Error('lost body'));}}));
    if(cfCalls===2) return new Response(null,{status:408});
    return Response.json(cf());
  },e=>events.push(e),async ms=>{waits.push(ms);});
  expect(pages).toEqual([undefined,undefined,'second','second']);
  expect(waits).toEqual([500,1500,500,1500]);
  expect(cfCalls).toBe(3);
  expect(result.awsPages).toBe(2);
  expect(events[0]?.lastRetry).toEqual({provider:'cloudflare',stage:'fetch',reason:'http',httpStatus:408});
});
it('exhausts transient failures without exceeding the paid call ceiling',async()=>{
  let calls=0;
  const events:CostDiagnosticEvent[]=[];
  await expect(collectCosts(config,()=>now,async()=>{
    calls++;
    if(calls===2) return Response.json({ResultsByTime:periods().slice(0,15),NextPageToken:'second'});
    return new Response(null,{status:502});
  },e=>events.push(e),async()=>{})).rejects.toMatchObject({code:'COST_FETCH_INTERRUPTED'});
  expect(calls).toBe(4);
  expect(events[0]).toMatchObject({provider:'aws',stage:'fetch',reason:'http',httpStatus:502});
});

it('records the recovered transport, subsequent exhausted fetch, and explicit coverage refusal in D1',async()=>{
  const db=(env as unknown as {DB:D1Database}).DB;
  await db.prepare('UPDATE pa_intake_renewal SET enabled=1,last_slot=-1,lease_until=0,approved_until=?').bind(now+3*day).run();
  await db.prepare('UPDATE pa_intake_control SET '+Object.keys(policy.limits).map(k=>k+'=?').join(',')+',enabled=1,reviewed_at=0')
    .bind(...Object.values(policy.limits)).run();
  let at=now,calls=0;
  const fetcher:CostFetch=async(input)=>{
    if(String(input).includes('amazonaws.com')){
      calls++;
      if(calls===1) throw Error('private-no-response');
      return Response.json({ResultsByTime:periods(at)});
    }
    if(at===now+policy.intervalMs) return new Response('private outage',{status:503});
    const data=cf();
    if(at>now) data.result[0]!.ChargePeriodStart='2026-11-02T00:00:00Z';
    return Response.json(data);
  };
  const run=()=>renewIntake(db,()=>at,record=>collectCosts(config,()=>at,fetcher,record,async()=>{}));
  const history=()=>db.prepare('SELECT result,provider,stage,reason,http_status,forecast_yen FROM pa_intake_cost_history WHERE slot=?')
    .bind(Math.floor(at/policy.intervalMs)).first();
  expect(await run()).toBe('renewed');
  expect(await history()).toMatchObject({result:'renewed',provider:'aws',stage:'fetch',reason:'transport',http_status:null,forecast_yen:8610});
  at+=policy.intervalMs;
  expect(await run()).toBe('renewed');
  expect(await history()).toMatchObject({result:'fetch-failed',provider:'cloudflare',stage:'fetch',reason:'http',http_status:503,forecast_yen:null});
  // Get a fresh approval so the rejection below happens while admission is still valid.
  at+=policy.intervalMs;
  const observations=await collectCosts(config,()=>now,withCloudflare(cf()));
  await renewIntake(db,()=>at,async()=>({...observations,collectedAt:at,oldestCoveredAt:at-day}));
  at+=policy.intervalMs;
  expect(await run()).toBe('renewed');
  expect(await history()).toMatchObject({result:'evidence-rejected',provider:'cloudflare',stage:'coverage',reason:'missing_days_or_services',http_status:200});
  expect(await db.prepare('SELECT enabled FROM pa_intake_control').first()).toEqual({enabled:1});
});
