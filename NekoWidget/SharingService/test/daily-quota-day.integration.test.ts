import { familyDayBoundary, familyQuotaClock } from '../src/family-notebook-quota';
import {describe,expect,it} from 'vitest';
import {plusOwner} from './group-billing-fixture';
import {create,db} from './group-fixture';
import {dailyQuotaDay} from '../src/daily-quota-day';

describe('daily quota migration boundaries',()=>{
  it('demonstrates why changing a populated UTC counter key in the middle of a JST day would reset quota',async()=>{
    const owner=await plusOwner(),w=await create(owner),participant=w.roster.members[0]!.participantId;
    const time=Date.parse('2026-11-04T01:00:00+09:00')/1000;
    const utc=Math.floor(time/86400),jst=Math.floor((time+32400)/86400);
    expect(jst).toBe(utc+1);
    await db.prepare('INSERT INTO group_heart_usage VALUES (?,?,?,30)').bind(w.windowId,participant,utc).run();
    expect((await db.prepare('SELECT used FROM group_heart_usage WHERE space_id=? AND participant_id=? AND day_key=?')
      .bind(w.windowId,participant,utc).first())?.used).toBe(30);
    expect(await db.prepare('SELECT used FROM group_heart_usage WHERE space_id=? AND participant_id=? AND day_key=?')
      .bind(w.windowId,participant,jst).first()).toBeNull();
  });
  it('keeps current counters until the next JST midnight, then never resets at JST 09:00',async()=>{
    const before=Date.parse('2026-11-04T01:00:00+09:00')/1000;
    const boundary=(Math.floor((before+32400)/86400)+1)*86400-32400;
    await db.prepare('UPDATE daily_quota_day_policy SET effective_at=?').bind(boundary).run();
    expect(await dailyQuotaDay({DB:db},before)).toBe(Math.floor(before/86400));
    expect(await dailyQuotaDay({DB:db},boundary-1)).toBe(Math.floor((boundary-1)/86400));
    expect(await dailyQuotaDay({DB:db},boundary)).toBe(Math.floor((boundary+32400)/86400));
    expect(await dailyQuotaDay({DB:db},boundary+9*3600)).toBe(await dailyQuotaDay({DB:db},boundary));
    expect(await dailyQuotaDay({DB:db},boundary+86400)).toBe(1+await dailyQuotaDay({DB:db},boundary));
    const row=await db.prepare('SELECT CAST((?+CASE WHEN ?>=effective_at THEN utc_offset_seconds ELSE 0 END)/86400 AS INTEGER) day FROM daily_quota_day_policy')
      .bind(boundary,boundary).first<{day:number}>();
    expect(row!.day).toBe(await dailyQuotaDay({DB:db},boundary));
  });
});

it('counts family writes by the device day, preserves Japanese days, and does not reset on a second phone',async()=>{
  const instant=(date:string)=>Date.parse(date)/1000;
  for(const [now,end] of [['2027-03-14T08:00:00Z','2027-03-15T07:00:00Z'],
                          ['2027-11-07T07:00:00Z','2027-11-08T08:00:00Z']]) {
    const at=instant(now!),boundary=instant(end!);
    expect(familyDayBoundary(at,'America/Los_Angeles').end).toBe(boundary);
    expect(familyDayBoundary(boundary-1,'America/Los_Angeles').day+1).toBe(familyDayBoundary(boundary,'America/Los_Angeles').day);
    expect(familyDayBoundary(at,null).day).toBe(Math.floor((at+32400)/86400));
  }
  const owner=await plusOwner(), now=instant('2027-03-14T18:00:00Z');
  const tick=async(at:number,zone:string|null)=>(await familyQuotaClock(db,'person',owner.id,at,zone)).run();
  const clock=()=>db.prepare('SELECT day,resets_at FROM family_person_quota_clock WHERE person_id=?').bind(owner.id).first<{day:number;resets_at:number}>();
  await tick(now,'America/Los_Angeles');
  const first=(await clock())!;
  await tick(now+1,null);
  expect(await clock()).toEqual(first);
  await tick(first.resets_at,'Asia/Tokyo');
    expect((await clock())!.resets_at).toBe(familyDayBoundary(first.resets_at,'America/Los_Angeles').end);
  expect((await clock())!.day).toBe(first.day+1);
  const active=(await clock())!;
  await (await familyQuotaClock(db,'person',owner.id,first.resets_at+1,'Asia/Tokyo','Asia/Tokyo')).run();
  expect(await clock()).toEqual(active);
  await tick(active.resets_at,'America/New_York');
  expect((await clock())!.resets_at).toBeGreaterThanOrEqual(active.resets_at+23*3600);
  expect(await db.prepare('SELECT zone FROM family_person_quota_clock WHERE person_id=?').bind(owner.id).first('zone')).toBe('Asia/Tokyo');
});
