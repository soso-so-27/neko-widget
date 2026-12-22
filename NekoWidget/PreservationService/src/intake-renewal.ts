import { ServiceError } from './contracts';
import type { CostDiagnosticEvent } from './intake-cost-diagnostic';
import { renewalPolicy as p, forecastYen, type CostObservation } from './intake-renewal-policy';

type Row = Record<string, number | string | null>;
type Decision = 'renewed' | 'fetch-failed' | 'evidence-rejected' | 'cost-unavailable' | 'credentials' | 'budget' | 'limits' | 'closed';
export type RenewalResult = 'not-due' | 'renewed' | 'closed' | 'superseded';
const limits = Object.keys(p.limits).map(key => `${key}=?`).join(' AND ');
const approvedLimits = Object.values(p.limits);
const receipt = 'enabled IS ? AND reviewed_at IS ? AND valid_until IS ?';

export async function renewIntake(db: D1Database, now: () => number,
  collect: (record: (event: CostDiagnosticEvent) => void) => Promise<CostObservation>): Promise<RenewalResult> {
  const start = now(), claim = crypto.randomUUID();
  if (!Number.isSafeInteger(start) || start < 0) throw Error('Invalid clock');
  const slot = Math.floor(start / p.intervalMs);
  // Refresh the operational grant before any billing work. A missing report,
  // failing history write, or stalled provider cannot withhold its renewal.
  // Only an operator can enable a disabled receipt. Never reset counters.
  const claimed = await db.batch([
    db.prepare(`UPDATE pa_intake_renewal SET generation=generation+1,claim_id=?,lease_until=?,last_slot=?,last_result='checking'
      WHERE singleton=1 AND enabled=1 AND approved_until>? AND lease_until<=? AND last_slot<?
      RETURNING generation,forecast_yen`).bind(claim,start+p.leaseMs,slot,start,start,slot),
    db.prepare(`UPDATE pa_intake_control SET enabled=0,valid_until=reviewed_at
      WHERE singleton=1 AND EXISTS(SELECT 1 FROM pa_intake_renewal WHERE claim_id=?)
      AND (reviewed_at>? OR NOT (${limits}))`).bind(claim,start,...approvedLimits),
    db.prepare(`UPDATE pa_intake_control SET reviewed_at=?,
      valid_until=MIN(?,(SELECT approved_until FROM pa_intake_renewal WHERE claim_id=?)),forecast_yen=NULL
      WHERE singleton=1 AND enabled=1 AND EXISTS(SELECT 1 FROM pa_intake_renewal WHERE claim_id=?)`)
      .bind(start,start+p.lifetimeMs,claim,claim),
    db.prepare('SELECT * FROM pa_intake_control WHERE singleton=1'),
  ]);
  const grant = claimed[0]?.results[0] as {generation:number;forecast_yen:number|null} | undefined;
  if (!grant) {
    await db.prepare(`INSERT OR IGNORE INTO pa_intake_cost_history(slot,checked_at,result,provider,stage,reason)
      SELECT ?,?,'not-due','renewal','claim',CASE WHEN enabled=0 THEN 'disabled'
        WHEN approved_until<=? THEN 'authorization_expired' ELSE 'lease_active' END
      FROM pa_intake_renewal WHERE last_slot<? AND (enabled=0 OR approved_until<=? OR lease_until>?)`)
      .bind(slot,start,start,slot,start,start).run();
    return 'not-due';
  }
  const { generation } = grant;
  const before = claimed[3]?.results[0] as Row | undefined;
  const snapshot = [before?.enabled, before?.reviewed_at, before?.valid_until].map(v => v ?? null);
  let forecast: number | null = null, decision: Decision = 'limits';
  let rollover = false, event: CostDiagnosticEvent | undefined;
  if (before && Object.entries(p.limits).every(([key,value]) => before[key] === value)) {
    decision = 'closed';
    if (before.enabled === 1) {
      decision = 'cost-unavailable';
      try {
        const observation = await collect(e => { event = e; });
        decision = 'evidence-rejected';
        const observedAt = now();
        let amount = forecastYen(observation, observedAt);
        const until = observation.cloudflareRolloverUntil;
        if (until !== undefined) {
          if (!Number.isSafeInteger(until) || until <= observedAt || until > start+86400000) {
            throw Error('Invalid provisional cost window');
          }
          rollover = true;
          amount = Math.max(amount,grant.forecast_yen ?? 0);
        }
        if (!Number.isSafeInteger(amount) || amount < 0) throw Error('Invalid cost estimate');
        forecast = amount;
        decision = forecast >= p.actionYen ? 'budget' : 'renewed';
      } catch (error) {
        if (error instanceof ServiceError && error.code === 'COST_FETCH_INTERRUPTED') decision = 'fetch-failed';
        else if (error instanceof ServiceError && error.code === 'COST_CREDENTIAL_REJECTED') decision = 'credentials';
        else if (event && ['body','json','integrity','pagination','coverage','period','freshness'].includes(event.stage)) {
          decision = 'evidence-rejected';
        }
      }
    }
  }
  const finished = now();
  if (finished < start || finished >= start+p.leaseMs) {
    // A late observation is not reliable evidence. It cannot revoke the grant.
    if (before?.enabled === 1) decision = 'cost-unavailable';
    forecast = null;
    rollover = false;
  }
  const detail = event?.outcome === 'failure' ? event :
    rollover ? {provider:'cloudflare',stage:'coverage',httpStatus:event?.httpStatus ?? null,reason:'billing_rollover'} :
    decision === 'renewed' ? event?.lastRetry : undefined;
  const finalWrites = [
    db.prepare(`UPDATE pa_intake_renewal SET last_result=CASE
      WHEN enabled=0 OR NOT EXISTS(SELECT 1 FROM pa_intake_control WHERE singleton=1 AND ${receipt}) THEN 'superseded'
      WHEN NOT EXISTS(SELECT 1 FROM pa_intake_control WHERE singleton=1 AND ${limits}) THEN 'limits'
      WHEN approved_until<=? OR approved_until<(SELECT valid_until FROM pa_intake_control WHERE singleton=1) THEN 'expired'
      ELSE ? END,checked_at=?,lease_until=0,forecast_yen=?,warning=?
      WHERE singleton=1 AND generation=? AND claim_id=? RETURNING last_result`)
      .bind(...snapshot,...approvedLimits,finished,decision,finished,forecast,
        forecast !== null && forecast >= p.warningYen ? 1 : 0,generation,claim),
    db.prepare(`UPDATE pa_intake_control SET enabled=0,valid_until=reviewed_at WHERE singleton=1
      AND EXISTS(SELECT 1 FROM pa_intake_renewal WHERE generation=? AND claim_id=? AND last_result IN ('limits','expired'))`)
      .bind(generation,claim),
    db.prepare(`INSERT OR IGNORE INTO pa_intake_cost_history(slot,checked_at,result,provider,stage,reason)
      VALUES(?,?,'checking','renewal','claim','checking')`).bind(slot,start),
    db.prepare(`UPDATE pa_intake_cost_history SET checked_at=?, result=outcome,
      provider=CASE WHEN outcome IN ('limits','expired','superseded') THEN 'renewal' ELSE ? END,
      stage=CASE WHEN outcome IN ('limits','expired','superseded') THEN 'decision' ELSE ? END,
      reason=CASE WHEN outcome IN ('limits','expired','superseded') THEN outcome ELSE ? END,
      http_status=CASE WHEN outcome IN ('limits','expired','superseded') THEN NULL ELSE ? END,
      forecast_yen=? FROM (SELECT COALESCE((SELECT last_result FROM pa_intake_renewal
        WHERE generation=? AND claim_id=?),'superseded') AS outcome) WHERE slot=?`)
      .bind(finished, detail?.provider ?? (decision==='renewed' || decision==='budget' ? 'both' : 'renewal'),
        detail?.stage ?? 'decision', detail?.reason ?? decision, detail ? detail.httpStatus : event?.httpStatus ?? null,
        forecast,generation,claim,slot),
  ];
  let rows;
  try {
    rows = await db.batch(finalWrites);
  } catch (error) {
    // Notify the operator even if billing history could not be written.
    await db.prepare(`UPDATE pa_intake_renewal SET last_result='cost-unavailable',
      lease_until=0,forecast_yen=NULL,warning=0,checked_at=?
      WHERE singleton=1 AND generation=? AND claim_id=? AND last_result='checking'`)
      .bind(finished,generation,claim).run();
    throw error;
  }
  const result = (rows[0]?.results[0] as {last_result:string} | undefined)?.last_result;
  if (!result || result === 'superseded') return 'superseded';
  return ['limits','expired','closed'].includes(result) ? 'closed' : 'renewed';
}
