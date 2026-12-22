import { CostDiagnostic, type CostDiagnosticEvent, type CloudflareCycleDiagnostic } from './intake-cost-diagnostic';
import { AwsV4Signer } from 'aws4fetch';
import { readBoundedBody } from './bounded-body';
import { ServiceError } from './contracts';
import { renewalPolicy as p, type CostObservation } from './intake-renewal-policy';
export interface CostEnv {
  COST_AWS_ACCOUNT_ID?: string; COST_AWS_ACCESS_KEY_ID?: string; COST_AWS_SECRET_ACCESS_KEY?: string;
  COST_CLOUDFLARE_ACCOUNT_ID?: string; COST_CLOUDFLARE_TOKEN?: string;
}
export type CostFetch = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;
const day = 86400000;
const unavailable = () => new ServiceError('COST_EVIDENCE_UNAVAILABLE', 503);
const interrupted = () => new ServiceError('COST_FETCH_INTERRUPTED', 503);
async function readJson(fetcher: CostFetch, url: RequestInfo | URL, init: RequestInit, diagnostic: CostDiagnostic): Promise<any> {
  const signal = AbortSignal.timeout(5000);
  diagnostic.stage = 'fetch'; diagnostic.reason = 'transport'; diagnostic.httpStatus = null;
  let response: Response;
  try { response = await fetcher(url, { ...init, signal, redirect: 'manual' }); }
  catch {
    diagnostic.reason = signal.aborted ? 'timeout' : 'transport';
    throw interrupted();
  }
  diagnostic.httpStatus = response.status; diagnostic.reason = 'http';
  if (response.status === 401 || response.status === 403) throw new ServiceError('COST_CREDENTIAL_REJECTED', 503);
  if (response.status === 0 || response.status === 408 || (response.status >= 500 && response.status <= 599)) {
    void response.body?.cancel().catch(() => {});
    throw interrupted();
  }
  if (response.status !== 200 || !response.body) throw unavailable();
  diagnostic.stage = 'body'; diagnostic.reason = 'invalid_body';
  const bytes = await readBoundedBody(response.body, 2 * 1024 * 1024, unavailable, signal,
    unavailable, 4096, undefined, reason => {
      diagnostic.reason = reason;
      return interrupted();
    });
  diagnostic.stage = 'json'; diagnostic.reason = 'invalid_json';
  const result = JSON.parse(new TextDecoder().decode(bytes));
  diagnostic.stage = 'integrity'; diagnostic.reason = 'invalid_evidence';
  return result;
}
// Two retry delays per provider, shared across pages. Never replay a completed page or provider.
async function json(fetcher: CostFetch, url: RequestInfo | URL, init: RequestInit, diagnostic: CostDiagnostic,
  retries: { used: number }, wait: (ms: number) => Promise<void>): Promise<any> {
  for (;;) {
    try { return await readJson(fetcher, url, init, diagnostic); }
    catch (error) {
      const delay = p.retryDelaysMs[retries.used];
      if (!(error instanceof ServiceError) || error.code !== 'COST_FETCH_INTERRUPTED' || delay === undefined) throw error;
      const { provider, stage, reason, httpStatus } = diagnostic;
      diagnostic.lastRetry = { provider, stage, reason, httpStatus };
      retries.used++;
      await wait(delay);
    }
  }
}
function positive(value: unknown): number {
  if ((typeof value !== 'string' && typeof value !== 'number') || value === '') throw unavailable();
  const result = Number(value);
  if (!Number.isFinite(result) || result < 0) throw unavailable();
  return result;
}
function time(value: unknown): number {
  if (typeof value !== 'string') throw unavailable();
  const n = Date.parse(value); if (!Number.isSafeInteger(n)) throw unavailable(); return n;
}
type Interval = { from: number; to: number };
type ChargeSeries = { service: string; cost: number; intervals: Interval[] };
type BillingCycle = Map<string, ChargeSeries>;

function coveredThrough(start: number, intervals: Interval[]): number {
  let end = start;
  for (const interval of [...intervals].sort((a, b) => a.from - b.from)) {
    if (interval.from > end) break;
    end = Math.max(end, interval.to);
  }
  return end;
}

function cycleDiagnostic(start: number, until: number, intervals: Interval[]): CloudflareCycleDiagnostic {
  let end = start, missing = 0;
  for (const interval of [...intervals].sort((a, b) => a.from - b.from)) {
    missing += Math.max(0, interval.from - end);
    end = Math.max(end, interval.to);
  }
  missing += Math.max(0, until - end);
  return { billingStart: start, rows: intervals.length,
    oldestUsageStart: Math.min(...intervals.map(i => i.from)),
    oldestUsageEnd: Math.min(...intervals.map(i => i.to)),
    latestUsageEnd: Math.max(...intervals.map(i => i.to)), missingDays: missing / day };
}

function nextBillingStart(start: number, previousStart: number | undefined): number {
  const next = new Date(start);
  const thisMonthEnd = new Date(Date.UTC(next.getUTCFullYear(), next.getUTCMonth() + 1, 0)).getUTCDate();
  let anchorDay = next.getUTCDate();
  if (anchorDay === thisMonthEnd && previousStart !== undefined) {
    anchorDay = Math.max(anchorDay, new Date(previousStart).getUTCDate());
  }
  next.setUTCDate(1);
  next.setUTCMonth(next.getUTCMonth() + 1);
  const lastDay = new Date(Date.UTC(next.getUTCFullYear(), next.getUTCMonth() + 1, 0)).getUTCDate();
  return next.setUTCDate(Math.min(anchorDay, lastDay));
}

function cloudflareCosts(cf: any, account: string, started: number, diagnostic: CostDiagnostic) {
  if (cf.success !== true || (cf.errors?.length ?? 0) > 0 || (cf.messages?.length ?? 0) > 0
      || !Array.isArray(cf.result) || !cf.result.length || cf.result_info) throw unavailable();

  const subscriptions = new Map<string, Map<number, BillingCycle>>();
  for (const row of cf.result) {
    diagnostic.stage = 'integrity'; diagnostic.reason = 'invalid_evidence';
    if (row.BillingAccountId !== account || row.BillingCurrency !== 'USD' || row.ChargeCategory !== 'Usage'
        || typeof row.ServiceName !== 'string' || !row.ServiceName
        || typeof row.SubscriptionId !== 'string' || !row.SubscriptionId) throw unavailable();
    diagnostic.stage = 'period'; diagnostic.reason = 'invalid_period';
    const start = time(row.BillingPeriodStart), from = time(row.ChargePeriodStart), to = time(row.ChargePeriodEnd);
    const cycles = subscriptions.get(row.SubscriptionId) ?? new Map<number, BillingCycle>();
    subscriptions.set(row.SubscriptionId, cycles);
    const cycle = cycles.get(start) ?? new Map<string, ChargeSeries>();
    cycles.set(start, cycle);
    const key = JSON.stringify([row.ServiceName, row.ChargeDescription, row.ZoneId, row.PricingUnit]);
    const series: ChargeSeries = cycle.get(key) ?? { service: row.ServiceName, cost: 0, intervals: [] };
    cycle.set(key, series);
    diagnostic.stage = 'integrity'; diagnostic.reason = 'duplicate_or_invalid_amount';
    series.cost += positive(row.ContractedCost);
    series.intervals.push({ from, to });
  }

  const summaries: CloudflareCycleDiagnostic[] = [], staleServices: string[] = [];
  const currentServiceCosts = new Map<string, number>();
  let coveredAt = 0;
  for (const cycles of subscriptions.values()) {
    const starts = [...cycles.keys()].sort((a, b) => a - b);
    for (const [index, start] of starts.entries()) {
      const intervals = [...cycles.get(start)!.values()].flatMap(s => s.intervals);
      const latest = Math.max(...intervals.map(i => i.to));
      summaries.push(cycleDiagnostic(start, starts[index + 1] ?? latest, intervals));
      if (index !== starts.length - 1) continue;
      coveredAt = Math.max(coveredAt, latest);
      for (const series of cycles.get(start)!.values()) {
        currentServiceCosts.set(series.service, (currentServiceCosts.get(series.service) ?? 0) + series.cost);
        if (Math.max(...series.intervals.map(i => i.to)) < started - 2 * day) staleServices.push(series.service);
      }
    }
  }
  diagnostic.setCloudflareCoverage(summaries, staleServices);
  diagnostic.stage = 'period'; diagnostic.reason = 'invalid_period';
  for (const cycles of subscriptions.values()) for (const [start, cycle] of cycles) {
    for (const series of cycle.values()) for (const { from, to } of series.intervals) {
      if (start > from || from >= to || to > started) throw unavailable();
    }
  }
  // Sparse meters do not emit zero-usage rows. Freshness belongs to the account.
  diagnostic.stage = 'freshness'; diagnostic.reason = 'stale_account';
  if (coveredAt < started - 2 * day) throw unavailable();
  diagnostic.reason = 'stale_material_service';
  const materialServiceUsd = p.actionYen * 0.01 / (p.yenPerUsd * p.taxMultiplier);
  if (staleServices.some(service => currentServiceCosts.get(service)! > materialServiceUsd)) {
    throw unavailable();
  }

  let monthlyUsd = 0;
  let rolloverUntil: number | undefined;
  for (const cycles of subscriptions.values()) {
    const starts = [...cycles.keys()].sort((a, b) => a - b);
    const currentStart = starts.at(-1)!;
    const previousStart = starts.at(-2);
    // Daily usage cannot cover a full day at the instant a cycle turns.
    // Anchor the deadline to the subscription, never to the time of a retry.
    diagnostic.stage = 'coverage'; diagnostic.reason = 'missing_days_or_services';
    const boundary = nextBillingStart(currentStart, previousStart);
    const waiting = started >= boundary;
    const partial = started < currentStart + day;
    if (started >= boundary + day) throw unavailable();
    if (partial && (previousStart === undefined ||
        nextBillingStart(previousStart, starts.at(-3)) !== currentStart)) throw unavailable();

    for (const [index, start] of starts.entries()) {
      const next = starts[index + 1] ?? Math.min(started, boundary);
      for (const series of cycles.get(start)!.values()) {
        series.intervals.sort((a, b) => a.from - b.from);
        let previousEnd = start;
        for (const interval of series.intervals) {
          diagnostic.stage = 'period'; diagnostic.reason = 'invalid_period';
          if (interval.to > next) throw unavailable();
          diagnostic.stage = 'integrity'; diagnostic.reason = 'duplicate_or_invalid_amount';
          if (interval.from < previousEnd) throw unavailable();
          previousEnd = interval.to;
        }
      }
    }

    const current = cycles.get(currentStart)!;
    diagnostic.stage = 'freshness'; diagnostic.reason = 'short_or_stale_period';
    let currentForecast = 0, latest = currentStart;
    for (const series of current.values()) {
      const end = series.intervals.at(-1)!.to;
      if (end - currentStart < day && !partial) throw unavailable();
      latest = Math.max(latest, end);
      currentForecast += series.cost * 31 * day / (end - currentStart);
      if (!waiting) diagnostic.addCloudflare(series.service, series.cost);
    }

    diagnostic.stage = 'coverage'; diagnostic.reason = 'missing_days_or_services';
    const currentIntervals = [...current.values()].flatMap(series => series.intervals);
    if (coveredThrough(currentStart, currentIntervals) !== latest) throw unavailable();
    // Allow one unpublished final UTC day only when the entire account ends
    // at that cutoff. A gap, a lagging subscription or a crossing still fails.
    if (waiting && latest !== boundary && !(latest === boundary - day && latest === coveredAt)) throw unavailable();

    let previousForecast = 0;
    if (previousStart !== undefined) {
      const previous = cycles.get(previousStart)!;
      const previousIntervals = [...previous.values()].flatMap(series => series.intervals);
      if (coveredThrough(previousStart, previousIntervals) !== currentStart) throw unavailable();
      let previousCost = 0;
      for (const [key, series] of previous) {
        previousCost += series.cost;
        // A series present for the whole prior cycle must still be present without gaps.
        // Metered series with sparse usage need only contribute where reported.
        if (coveredThrough(previousStart, series.intervals) !== currentStart) continue;
        const intervals = current.get(key)?.intervals;
        if (!intervals || coveredThrough(currentStart, intervals) !== intervals.at(-1)!.to ||
            ((waiting || partial) && intervals.at(-1)!.to !== latest)) throw unavailable();
      }
      previousForecast = previousCost * 31 * day / (currentStart - previousStart);
    }
    if (waiting || partial) {
      const until = (waiting ? boundary : currentStart) + day;
      rolloverUntil = Math.min(rolloverUntil ?? until, until);
    }
    monthlyUsd += Math.max(currentForecast, previousForecast);
  }
  if (!Number.isFinite(monthlyUsd)) throw unavailable();
  return { monthlyUsd, coveredAt, rolloverUntil };
}

/** Full account totals are conservative: no unverified resource allocation,
 * credit, refund, free plan, or missing provider is treated as zero. */
export async function collectCosts(env: CostEnv, now: () => number, fetcher: CostFetch = fetch,
  log: (event: CostDiagnosticEvent) => void = () => {},
  wait: (ms: number) => Promise<void> = ms => new Promise(resolve => setTimeout(resolve, ms))): Promise<CostObservation> {
  const diagnostic = new CostDiagnostic();
  try {
    const result = await collect(env, now, fetcher, diagnostic, wait);
    diagnostic.succeeded = true;
    return result;
  } finally { diagnostic.emit(log); }
}
async function collect(env: CostEnv, now: () => number, fetcher: CostFetch, diagnostic: CostDiagnostic,
  wait: (ms: number) => Promise<void>): Promise<CostObservation> {
  if (!/^\d{12}$/.test(env.COST_AWS_ACCOUNT_ID ?? '')
      || !/^[0-9a-f]{32}$/.test(env.COST_CLOUDFLARE_ACCOUNT_ID ?? '')
      || !env.COST_AWS_ACCESS_KEY_ID || !env.COST_AWS_SECRET_ACCESS_KEY || !env.COST_CLOUDFLARE_TOKEN) throw unavailable();
  const started = now(); const end = Math.floor(started / day) * day, start = end - 30 * day;
  const iso = (t: number) => new Date(t).toISOString().slice(0, 10);
  let pageToken: string | undefined, pages = 0, aws = 0;
  const awsRetries = { used: 0 };
  const seen = new Set<string>(); const dates = new Set<string>(); const tokens = new Set<string>();
  do {
    const body = JSON.stringify({ TimePeriod: { Start: iso(start), End: iso(end) }, Granularity: 'DAILY',
      Metrics: ['UnblendedCost'], GroupBy: [{ Type: 'DIMENSION', Key: 'SERVICE' }],
      Filter: { And: [{ Dimensions: { Key: 'LINKED_ACCOUNT', Values: [env.COST_AWS_ACCOUNT_ID] } },
        { Not: { Dimensions: { Key: 'RECORD_TYPE', Values: ['Credit', 'Refund'] } } }] },
      ...(pageToken ? { NextPageToken: pageToken } : {}) });
    diagnostic.provider = 'aws'; diagnostic.stage = 'sign'; diagnostic.reason = 'signing';
    const signed = await new AwsV4Signer({ url: 'https://ce.us-east-1.amazonaws.com/', service: 'ce', region: 'us-east-1',
      method: 'POST', body, accessKeyId: env.COST_AWS_ACCESS_KEY_ID, secretAccessKey: env.COST_AWS_SECRET_ACCESS_KEY,
      headers: { 'content-type': 'application/x-amz-json-1.1', 'x-amz-target': 'AWSInsightsIndexService.GetCostAndUsage' } }).sign();
    pages++; diagnostic.pages = pages;
    const data = await json(fetcher, signed.url, { method: signed.method, headers: signed.headers, body: signed.body ?? null }, diagnostic, awsRetries, wait);
    if (!Array.isArray(data.ResultsByTime) || !data.ResultsByTime.length) throw unavailable();
    for (const period of data.ResultsByTime) {
      const from = time(period.TimePeriod?.Start), to = time(period.TimePeriod?.End);
      if (from < start || to > end || to - from !== day || typeof period.Estimated !== 'boolean'
          || !Array.isArray(period.Groups)) throw unavailable();
      dates.add(iso(from)); diagnostic.days = dates.size; diagnostic.previousDayPresent = dates.has(iso(end - day));
      for (const g of period.Groups) {
        if (!Array.isArray(g.Keys) || g.Keys.length !== 1 || typeof g.Keys[0] !== 'string'
            || !g.Keys[0].length || g.Metrics?.UnblendedCost?.Unit !== 'USD') throw unavailable();
        const key = iso(from) + ':' + g.Keys[0]; if (seen.has(key)) throw unavailable(); seen.add(key);
        const amount = positive(g.Metrics.UnblendedCost.Amount);
        aws += amount; diagnostic.addAWS(g.Keys[0], amount);
      }
    }
    diagnostic.stage = 'pagination'; diagnostic.reason = 'invalid_page';
    if (data.NextPageToken !== undefined && (typeof data.NextPageToken !== 'string' || !data.NextPageToken)) throw unavailable();
    pageToken = data.NextPageToken;
    if (pageToken && (pages >= p.maxCostPages || tokens.has(pageToken))) throw unavailable();
    if (pageToken) tokens.add(pageToken);
  } while (pageToken);
  diagnostic.stage = 'coverage'; diagnostic.reason = 'missing_days_or_services';
  if (dates.size !== 30 || !seen.size) throw unavailable();
  // Omitting dates lets the provider return each subscription's billing cycles.
  // A calendar range without the subscription anchor can return an empty set.
  diagnostic.provider = 'cloudflare';
  const cf = await json(fetcher, `https://api.cloudflare.com/client/v4/accounts/${env.COST_CLOUDFLARE_ACCOUNT_ID}/billable-usage`,
    { headers: { Authorization: `Bearer ${env.COST_CLOUDFLARE_TOKEN}` } }, diagnostic, { used: 0 }, wait);
  const cloudflare = cloudflareCosts(cf, env.COST_CLOUDFLARE_ACCOUNT_ID!, started, diagnostic);
  diagnostic.awsMonthlyUsd = aws * 31 / 30; diagnostic.cloudflareMonthlyUsd = cloudflare.monthlyUsd;
  return { collectedAt: now(), awsMonthlyUsd: aws * 31 / 30, cloudflareMonthlyUsd: cloudflare.monthlyUsd,
    awsPages: pages, oldestCoveredAt: Math.min(end, cloudflare.coveredAt), includesEntireAccounts: true,
    ...(cloudflare.rolloverUntil === undefined ? {} : { cloudflareRolloverUntil: cloudflare.rolloverUntil }) };
}
