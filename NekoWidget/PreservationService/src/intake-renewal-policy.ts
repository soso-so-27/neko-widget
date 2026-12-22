/** Approved 1102c monetary boundaries. Attempt/byte values are the initial
 * proposal; provisioning does not apply them to the live admission row. */
export const renewalPolicy = Object.freeze({
  warningYen: 5000, stopYen: 10000, preservationReserveYen: 3000,
  modelFloorYen: 5610, yenPerUsd: 160, taxMultiplier: 1.1,
  intervalMs: 6 * 60 * 60 * 1000, lifetimeMs: 8 * 60 * 60 * 1000,
  leaseMs: 60000, maxCostPages: 2, retryDelaysMs: Object.freeze([500, 1500]),
  limits: Object.freeze({
    maximum_owners: 100, daily_registration_limit: 10,
    daily_attempt_limit: 200, monthly_attempt_limit: 6200, monthly_bytes_limit: 3100000000,
    daily_mutation_limit: 600, monthly_mutation_limit: 18600, monthly_mutation_bytes_limit: 6200000000,
    pause_forecast_yen: 10000,
  }),
});
export interface CostObservation {
  collectedAt: number;
  awsMonthlyUsd: number;
  cloudflareMonthlyUsd: number;
  awsPages: number;
  oldestCoveredAt: number;
  includesEntireAccounts: true;
  /** Provisional. May continue a live receipt, never start or reopen intake. */
  cloudflareRolloverUntil?: number;
}
export function measuredCostYen(o: CostObservation, now: number): number {
  if (!Number.isSafeInteger(o.collectedAt) || o.collectedAt > now || o.collectedAt <= now - 60000
      || !Number.isSafeInteger(o.oldestCoveredAt) || o.oldestCoveredAt > now
      || o.oldestCoveredAt < now - 48 * 60 * 60 * 1000 || o.includesEntireAccounts !== true
      || !Number.isInteger(o.awsPages) || o.awsPages < 1 || o.awsPages > renewalPolicy.maxCostPages
      || ![o.awsMonthlyUsd, o.cloudflareMonthlyUsd].every(n => Number.isFinite(n) && n >= 0)) {
    throw Error('Cost evidence unavailable');
  }
  // Credits never erase costs. Include full shared account usage conservatively,
  // Cloudflare's fixed plan and Apple/domain allocation. Future CE polling
  // is a reserve for stopping, not measured spending for warning.
  const measured = (o.awsMonthlyUsd + o.cloudflareMonthlyUsd + 5 + 9.5)
    * renewalPolicy.yenPerUsd * renewalPolicy.taxMultiplier;
  return measured;
}
export function forecastYen(o: CostObservation, now: number): number {
  const monthlyPollingUsd = 31 * (86400000 / renewalPolicy.intervalMs)
    * (renewalPolicy.maxCostPages + renewalPolicy.retryDelaysMs.length) * 0.01;
  return Math.ceil(Math.max(renewalPolicy.modelFloorYen, measuredCostYen(o, now) + monthlyPollingUsd * renewalPolicy.yenPerUsd * renewalPolicy.taxMultiplier) + renewalPolicy.preservationReserveYen);
}
