/** Fixed categories only. Unrecognized provider labels, identifiers, bodies and exceptions
 * are never copied to the diagnostic. Logging cannot affect admission. */
export interface CloudflareCycleDiagnostic {
  billingStart: number; rows: number; oldestUsageStart: number;
  oldestUsageEnd: number; latestUsageEnd: number; missingDays: number;
}
// Exact public product names only; never log a free-form provider label.
const serviceNames = new Set(['Artifacts Operations', 'Artifacts Operations — 10,000 included', 'Workers Standard', 'Workers Requests',
  'Workers CPU Time', 'R2 Storage', 'R2 Class A Operations', 'R2 Class B Operations',
  'D1 Storage', 'D1 Rows Read', 'D1 Rows Written', 'Workers Logs',
  'R2 Storage Class A Operations (First 1M included)',
  'R2 Data Storage (First 10GB-Month included)',
  'R2 Storage Class B Operations (First 10M included)',
  'Container Egress, Everywhere Else, per GB  (First 500 GB included)',
  'D1 - Rows Written (first 50 million included)',
  'Durable Objects Compute Duration (GB*S, First 400,000 GB*S is included)',
  'Container Memory, per GiB-Second (First 25 GiB-hours included)',
  'Durable Objects Compute Requests (First 1M is included)',
  'Durable Objects Storage Rows Written (First 50M included)',
  'Durable Objects Storage Rows Read (First 25B included)',
  'D1 - Rows Read (first 25 billion included)',
  'Workers Standard Requests (first 10M are included)',
  'Container Disk, per GB second (First 200 GB hours included)',
  'Container vCPU (First 375 vCPU-minutes included)',
  'D1 - Storage GB-mo (first 5GB included)',
  'Durable Objects SQL Storage (First 5 GB-month included)',
  'Workers CPU ms (first 30M are included)',
  'Queues - Standard operations (First 1M included)']);
export interface CostDiagnosticEvent {
  event: 'preservation_cost_check_v1';
  outcome: 'success' | 'failure';
  provider: 'configuration' | 'aws' | 'cloudflare';
  stage: 'configuration' | 'sign' | 'fetch' | 'body' | 'json' | 'integrity' | 'pagination' | 'coverage' | 'period' | 'freshness';
  reason: 'missing_configuration' | 'signing' | 'transport' | 'timeout' | 'http' | 'invalid_body' | 'invalid_json'
    | 'invalid_evidence' | 'invalid_page' | 'missing_days_or_services' | 'invalid_period'
    | 'duplicate_or_invalid_amount' | 'short_or_stale_period' | 'stale_account'
    | 'stale_material_service' | 'ok';
  httpStatus: number | null; awsPages: number; awsDays: number; awsPreviousDayPresent: boolean;
  lastRetry?: CostCheckDetail;
  cloudflareCoverage?: { oldestUsageStart: number; oldestUsageEnd: number; latestUsageEnd: number;
    cycles: CloudflareCycleDiagnostic[]; cyclesTruncated: boolean; staleServices: string[] };
  costs?: { aws30DayUsd: Record<'kms' | 's3' | 'costExplorer' | 'other', number>;
    cloudflareCycleUsd: Record<'workers' | 'r2' | 'd1' | 'logs' | 'other', number>;
    awsMonthlyUsd: number; cloudflareMonthlyUsd: number };
}
export type CostCheckDetail = Pick<CostDiagnosticEvent, 'provider' | 'stage' | 'reason' | 'httpStatus'>;
export class CostDiagnostic {
  provider: CostDiagnosticEvent['provider'] = 'configuration';
  stage: CostDiagnosticEvent['stage'] = 'configuration';
  reason: CostDiagnosticEvent['reason'] = 'missing_configuration';
  httpStatus: number | null = null;
  lastRetry: CostCheckDetail | undefined;
  pages = 0; days = 0; previousDayPresent = false; succeeded = false;
  awsMonthlyUsd = 0; cloudflareMonthlyUsd = 0;
  private aws = { kms: 0, s3: 0, costExplorer: 0, other: 0 };
  private cloudflare = { workers: 0, r2: 0, d1: 0, logs: 0, other: 0 };
  private coverage: CostDiagnosticEvent['cloudflareCoverage'];
  setCloudflareCoverage(cycles: CloudflareCycleDiagnostic[], staleServices: string[]) {
    if (!cycles.length) return;
    this.coverage = {
      oldestUsageStart: Math.min(...cycles.map(c => c.oldestUsageStart)),
      oldestUsageEnd: Math.min(...cycles.map(c => c.oldestUsageEnd)),
      latestUsageEnd: Math.max(...cycles.map(c => c.latestUsageEnd)),
      cycles: cycles.slice(0, 32), cyclesTruncated: cycles.length > 32,
      staleServices: [...new Set(staleServices.map(s => serviceNames.has(s) ? s : 'Other Cloudflare service'))],
    };
  }
  addAWS(service: string, amount: number) {
    const key = service === 'AWS Key Management Service' ? 'kms'
      : service === 'Amazon Simple Storage Service' ? 's3'
      : service === 'AWS Cost Explorer' ? 'costExplorer' : 'other';
    this.aws[key] += amount;
  }
  addCloudflare(service: string, amount: number) {
    const key = /\blogs?\b|observability/i.test(service) ? 'logs'
      : /\br2\b/i.test(service) ? 'r2' : /\bd1\b/i.test(service) ? 'd1'
      : /\bworkers?\b/i.test(service) ? 'workers' : 'other';
    this.cloudflare[key] += amount;
  }
  emit(log: (event: CostDiagnosticEvent) => void) {
    try {
      log({ event: 'preservation_cost_check_v1', outcome: this.succeeded ? 'success' : 'failure',
        provider: this.provider, stage: this.stage, reason: this.succeeded ? 'ok' : this.reason,
        httpStatus: this.httpStatus, awsPages: this.pages, awsDays: this.days, awsPreviousDayPresent: this.previousDayPresent,
        ...(this.lastRetry ? { lastRetry: this.lastRetry } : {}),
        ...(!this.succeeded && this.coverage ? { cloudflareCoverage: this.coverage } : {}),
        ...(this.succeeded ? { costs: { aws30DayUsd: this.aws, cloudflareCycleUsd: this.cloudflare,
          awsMonthlyUsd: this.awsMonthlyUsd, cloudflareMonthlyUsd: this.cloudflareMonthlyUsd } } : {}) });
    } catch { /* Preserve the original result, including the original exception. */ }
  }
}
