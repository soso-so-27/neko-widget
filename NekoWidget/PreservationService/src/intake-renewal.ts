import { ServiceError } from './contracts';
import type { CostDiagnosticEvent } from './intake-cost-diagnostic';
import { renewalPolicy as p, forecastYen, measuredCostYen, type CostObservation } from './intake-renewal-policy';

type Row = Record<string, number | string | null>;
type Decision = 'renewed' | 'fetch-failed' | 'evidence-rejected' | 'cost-unavailable' | 'credentials' | 'budget' | 'limits';
export type RenewalResult = 'disabled' | 'not-due' | 'renewed' | 'held' | 'closed' | 'superseded';
const limits = Object.keys(p.limits).map(key => `${key}=?`).join(' AND ');
const approvedLimits = Object.values(p.limits);
const receipt = 'enabled IS ? AND reviewed_at IS ? AND valid_until IS ? AND forecast_yen IS ?';
const validReceipt = `enabled=1 AND reviewed_at<=? AND valid_until>? AND valid_until<=reviewed_at+?
  AND valid_until<=(SELECT approved_until FROM pa_intake_renewal WHERE singleton=1)
  AND forecast_yen IS NOT NULL AND forecast_yen<pause_forecast_yen`;

export async function renewIntake(db: D1Database, now: () => number,
  collect: (record: (event: CostDiagnosticEvent) => void) => Promise<CostObservation>): Promise<RenewalResult> {
  const start = now(), claim = crypto.randomUUID();
  if (!Number.isSafeInteger(start) || start < 0) throw Error('Invalid clock');
  const slot = Math.floor(start / p.intervalMs);
  const claimed = await db.batch([
    db.prepare(`UPDATE pa_intake_renewal SET generation=generation+1,claim_id=?,lease_until=?,last_slot=?,last_result='checking'
      WHERE singleton=1 AND enabled=1 AND approved_until>? AND lease_until<=? AND last_slot<? RETURNING generation`)
      .bind(claim, start+p.leaseMs, slot, start, start, slot),
    db.prepare(`INSERT INTO pa_intake_cost_history(slot,checked_at,result,provider,stage,reason)
      SELECT last_slot,?,'checking','renewal','claim','checking' FROM pa_intake_renewal WHERE claim_id=?
      ON CONFLICT(slot) DO UPDATE SET checked_at=excluded.checked_at,result='checking',provider='renewal',
        stage='claim',reason='checking',http_status=NULL,forecast_yen=NULL`).bind(start, claim),
    db.prepare(`UPDATE pa_intake_control SET enabled=0,valid_until=reviewed_at
      WHERE singleton=1 AND EXISTS(SELECT 1 FROM pa_intake_renewal WHERE claim_id=?)
        AND NOT (${validReceipt} AND ${limits})`).bind(claim,start,start,p.lifetimeMs,...approvedLimits),
    db.prepare('SELECT * FROM pa_intake_control WHERE singleton=1'),
    db.prepare(`INSERT OR IGNORE INTO pa_intake_cost_history(slot,checked_at,result,provider,stage,reason)
      SELECT ?,?,'not-due','renewal','claim',CASE WHEN enabled=0 THEN 'disabled'
        WHEN approved_until<=? THEN 'authorization_expired' ELSE 'lease_active' END
      FROM pa_intake_renewal WHERE last_slot<? AND (enabled=0 OR approved_until<=? OR lease_until>?)`)
      .bind(slot,start,start,slot,start,start),
  ]);
  const generation = (claimed[0]?.results[0] as {generation:number} | undefined)?.generation;
  if (generation === undefined) return 'not-due';
  const before = claimed[3]?.results[0] as Row | undefined;
  const snapshot = [before?.enabled, before?.reviewed_at, before?.valid_until, before?.forecast_yen].map(v => v ?? null);
  let forecast: number | null = null, warning = false, decision: Decision = 'limits';
  let rolloverUntil: number | undefined;
  let event: CostDiagnosticEvent | undefined;
  if (before && Object.entries(p.limits).every(([key,value]) => before[key] === value)) {
    decision = 'cost-unavailable';
    try {
      const observation = await collect(e => { event = e; });
      decision = 'evidence-rejected';
      const observedAt = now();
      forecast = forecastYen(observation, observedAt);
      warning = measuredCostYen(observation, observedAt) >= p.warningYen;
      rolloverUntil = observation.cloudflareRolloverUntil;
      if (rolloverUntil !== undefined && typeof before.forecast_yen === 'number') {
        forecast = Math.max(forecast, before.forecast_yen);
      }
      decision = forecast >= p.stopYen ? 'budget' : 'renewed';
    } catch (error) {
      if (error instanceof ServiceError && error.code === 'COST_FETCH_INTERRUPTED') decision = 'fetch-failed';
      else if (error instanceof ServiceError && error.code === 'COST_CREDENTIAL_REJECTED') decision = 'credentials';
      else if (event && ['body','json','integrity','pagination','coverage','period','freshness'].includes(event.stage)) {
        decision = 'evidence-rejected';
      }
    }
  }
  const finished = now();
  let validUntil = finished + p.lifetimeMs;
  if (decision === 'renewed' && rolloverUntil !== undefined) {
    // The claim already invalidated expired/unapproved receipts. The original
    // must still be live when collection finishes, and unchanged at commit.
    if (!Number.isSafeInteger(rolloverUntil) || rolloverUntil <= finished || rolloverUntil > start + 86400000 ||
        before?.enabled !== 1 || typeof before.valid_until !== 'number' || before.valid_until <= finished ||
        typeof before.forecast_yen !== 'number' || !Number.isSafeInteger(before.forecast_yen) || before.forecast_yen < 0) {
      decision = 'evidence-rejected';
    } else {
      validUntil = Math.min(validUntil, rolloverUntil);
    }
  }
  // Decide against live authority and the original receipt in one transaction. Active
  // admissions can update counters during IO. Neither the comparison nor the write touches them.
  const owns = 'SELECT 1 FROM pa_intake_renewal WHERE singleton=1 AND generation=? AND claim_id=?';
  const detail = event?.outcome === 'failure' ? event :
    rolloverUntil !== undefined && decision !== 'budget'
      ? { provider: 'cloudflare', stage: 'coverage', httpStatus: event?.httpStatus ?? null,
          reason: decision === 'renewed' ? 'billing_rollover' : 'rollover_continuation_denied' }
      : decision === 'renewed' ? event?.lastRetry : undefined;
  const finalWrites = [
    db.prepare(`UPDATE pa_intake_renewal SET last_result=CASE
      WHEN enabled=0 OR NOT EXISTS(SELECT 1 FROM pa_intake_control WHERE singleton=1 AND ${receipt}) THEN 'superseded'
      WHEN NOT EXISTS(SELECT 1 FROM pa_intake_control WHERE singleton=1 AND ${limits}) THEN 'limits'
      WHEN approved_until<=? OR ?<? THEN 'expired'
      WHEN ?='renewed' AND lease_until<=? THEN 'expired'
      WHEN ?='renewed' AND approved_until<? THEN 'expired'
      WHEN ?='fetch-failed' AND EXISTS(SELECT 1 FROM pa_intake_control WHERE singleton=1 AND ${validReceipt}) THEN 'cost-held'
      ELSE ? END, checked_at=?,lease_until=0
      WHERE singleton=1 AND generation=? AND claim_id=? RETURNING last_result`)
      .bind(...snapshot,...approvedLimits,finished,finished,start,decision,finished,decision,validUntil,decision,
        finished,finished,p.lifetimeMs,decision,finished,generation,claim),
    db.prepare(`UPDATE pa_intake_renewal SET forecast_yen=?,warning=?
      WHERE singleton=1 AND generation=? AND claim_id=? AND last_result<>'cost-held'`)
      .bind(forecast,warning?1:0,generation,claim),
    db.prepare(`UPDATE pa_intake_control SET enabled=1,reviewed_at=?,valid_until=?,forecast_yen=?
      WHERE singleton=1 AND EXISTS(${owns} AND last_result='renewed')`).bind(finished,validUntil,forecast,generation,claim),
    db.prepare(`UPDATE pa_intake_control SET enabled=0,valid_until=reviewed_at WHERE singleton=1
      AND EXISTS(${owns} AND last_result NOT IN ('renewed','cost-held','superseded'))`).bind(generation,claim),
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
  } catch (batchError) {
    if (decision === 'renewed' || decision === 'fetch-failed') throw batchError;
    // A rolled-back batch leaves the claim at 'checking'. Close only its original
    // receipt, even if another review ran while the failed batch was in flight.
    try {
      const closed = await db.prepare(`UPDATE pa_intake_control SET enabled=0,valid_until=reviewed_at
        WHERE singleton=1 AND ${receipt} AND EXISTS(${owns} AND enabled=1 AND last_result='checking')
        RETURNING singleton`).bind(...snapshot,generation,claim).first();
      if (!closed) throw batchError;
    } catch (error) {
      console.error(JSON.stringify({event:'preservation_intake_close',decision,slot,result:'unconfirmed'}));
      throw error;
    }
    console.warn(JSON.stringify({event:'preservation_intake_close',decision,slot,result:'closed'}));
    return 'closed';
  }
  const result = (rows[0]?.results[0] as {last_result:string} | undefined)?.last_result;
  if (!result || result === 'superseded') return 'superseded';
  if (result === 'cost-held') return 'held';
  return result === 'renewed' ? 'renewed' : 'closed';
}
