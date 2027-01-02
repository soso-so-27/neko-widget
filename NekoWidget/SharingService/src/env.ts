import type {GroupReportMailEnv} from './group-report-mail';
import type {OwnerTrial} from './owner-two-device-trial';

export interface Env extends GroupReportMailEnv {
  GROUP_RECOVERY_CATALOG_ENABLED?: string;
  OWNER_TWO_DEVICE_TRIAL?: string;
  ownerTrial?: OwnerTrial;
  reservedTrial?: Pick<OwnerTrial,'family'|'window'>;
  PRIVATE_BILLING_GATEWAY?: Fetcher;
  CLIENT_UPGRADE_REQUIRED_ENABLED?: string;
  MINIMUM_SUPPORTED_IOS_BUILD?: string;
  BILLING_TRANSACTION_RETENTION_REQUIRED?: string;
  DB: D1Database;
  MEDIA?: R2Bucket;
  MODERATION_MEDIA?: R2Bucket;
  CREATE_RATE_LIMITER?: RateLimit;
  INVITE_RATE_LIMITER?: RateLimit;
  MEMBER_RATE_LIMITER?: RateLimit;
  BILLING_RATE_LIMITER?: RateLimit;
  BILLING_APPLE_NOTIFICATION_RATE_LIMITER?: RateLimit;
  ENVIRONMENT: string;
  INTAKE_ENABLED?: string;
  LEGACY_PAIRING_ADMISSION_ENABLED?: string;
  /// Exact, server-side operational switch for normal v2 moment traffic.
  /// Report ingestion is controlled separately; blocks and cleanup remain
  /// available when this is disabled.
  MOMENT_RUNTIME_ENABLED?: string;
  GROUP_RUNTIME_ENABLED?: string;
  GROUP_IDENTITY_ERASURE_ENABLED?: string;
  /// New group reports stay closed until the group-aware owner review path is
  /// ready. This never enables the legacy report gate or media traffic.
  GROUP_REPORT_RUNTIME_ENABLED?: string;
  /// Group evidence decisions and delivery restrictions; defaults OFF.
  GROUP_MODERATION_RUNTIME_ENABLED?: string;
  REPORT_DEADLINE_MONITOR_ENABLED?: string;
  /// Group APNs registration/dispatch is an independent opt-in. Secrets or
  /// the legacy APNs switch alone never start new group notifications.
  FAMILY_NOTEBOOK_APNS_RUNTIME_ENABLED?: string;
  GROUP_APNS_RUNTIME_ENABLED?: string;
  GROUP_NOTIFICATION_COALESCING_ENABLED?: string;
  GROUP_WINDOW_MANAGEMENT_RUNTIME_ENABLED?: string;
  /// A first window without Plus, and its first photo from anyone in it
  /// (migrations 0101, 0102). Anything but YES keeps creation and delivery
  /// as they were.
  GROUP_FIRST_PHOTO_RUNTIME_ENABLED?: string;
  /// Exact, independent server-side switch for accepting new moderation
  /// report reservations, ciphertext uploads and commits. Report cleanup,
  /// retention and deletion remain available when this is disabled.
  REPORT_INGESTION_RUNTIME_ENABLED?: string;
  /// Exact, independent server-side operational switch for paw reactions.
  REACTION_RUNTIME_ENABLED?: string;
  /// Exact, independent server-side switch for encrypted private-window names.
  WINDOW_NAME_RUNTIME_ENABLED?: string;
  /// Independent internal-pilot gate; never enabled by pairing/media alone.
  FAMILY_RECORD_RUNTIME_ENABLED?: string;
  /// Separate opt-in for the family HTTP router. Absent remains unrouted,
  /// even if family/payer fixture gates or photo groups are enabled.
  FAMILY_NOTEBOOK_API_RUNTIME_ENABLED?: string;
  FAMILY_REPRESENTATIVE_PHOTO_RUNTIME_ENABLED?: string;
  /// Independent family-notebook transaction boundary, together with D1 gate.
  FAMILY_NOTEBOOK_PAYER_RUNTIME_ENABLED?: string;
  /// Admission safety limit, independently configurable before public rollout.
  FAMILY_NOTEBOOK_MAX_MEMBERS?: string;
  /// Exact, independent switch for APNs registration and dispatch. Secrets
  /// alone never enable push traffic.
  APNS_RUNTIME_ENABLED?: string;
  /// Secret JSON containing keyId, teamId, bundleId, environment and the
  /// PKCS#8 .p8 private key. Never place this value in Wrangler vars.
  APNS_PROVIDER_CREDENTIAL_JSON?: string;
  /// Secret JSON AES-GCM keyring used to encrypt opaque APNs device tokens.
  APNS_TOKEN_KEYRING_JSON?: string;
  /// Exact, server-side operational switch for the retired v1 daily-sharing
  /// transport. Pairing and revocation remain available when this is disabled.
  LEGACY_SHARING_RUNTIME_ENABLED?: string;
  /// Exact, independent switch for BillingAccountID issuance and verified
  /// transaction ingestion. Product configuration and verifier secrets never
  /// enable billing by themselves.
  BILLING_ACCOUNT_BOOTSTRAP_RUNTIME_ENABLED?: string;
  BILLING_TRANSACTION_INGESTION_RUNTIME_ENABLED?: string;
  BILLING_APPLE_NOTIFICATION_RUNTIME_ENABLED?: string;
  BILLING_APPLE_NOTIFICATION_HISTORY_RECOVERY_RUNTIME_ENABLED?: string;
  BILLING_SUBSCRIPTION_RECONCILIATION_RUNTIME_ENABLED?: string;
  BILLING_EFFECTIVE_ENTITLEMENT_RUNTIME_ENABLED?: string;
  BILLING_ACCOUNT_RECOVERY_RUNTIME_ENABLED?: string;
  BILLING_WINDOW_SPONSORSHIP_RUNTIME_ENABLED?: string;
  /// Independent paid-acceptance enforcement. Unset keeps the existing beta behavior.
  WINDOW_DELIVERY_MEMBERSHIP_ENFORCED?: string;
  /// HTTPS origin of the isolated, real-Node Apple JWS verifier.
  BILLING_VERIFIER_ORIGIN?: string;
  /// Explicit private service binding transport; never falls back to public fetch.
  BILLING_VERIFIER_TRANSPORT?: string;
  BILLING_VERIFIER_SERVICE?: Fetcher;
  /// Cloudflare Access service-token credentials for the private verifier.
  /// Both values are secrets and must never be placed in Wrangler vars.
  BILLING_VERIFIER_ACCESS_CLIENT_ID?: string;
  BILLING_VERIFIER_ACCESS_CLIENT_SECRET?: string;
  /// Secret base64url-encoded 32-byte HMAC key shared only with the verifier.
  BILLING_VERIFIER_SHARED_SECRET?: string;
  BILLING_BUNDLE_ID?: string;
  BILLING_STORE_ENVIRONMENT?: string;
  BILLING_ACCEPT_SANDBOX_IN_PRODUCTION?: string;
  BILLING_PRODUCTION_SANDBOX_REVIEW_UNTIL?: string;
  BILLING_SANDBOX_OWNER_ADMISSION?: string;
  // Forced by the named private Sandbox gateway; ordinary routes do not infer it.
  BILLING_SANDBOX_OWNER_ONLY_REQUIRED?: string;
  BILLING_SUBSCRIPTION_GROUP_ID?: string;
  BILLING_MONTHLY_PRODUCT_ID?: string;
  BILLING_ANNUAL_PRODUCT_ID?: string;
  INVITATION_TTL_SECONDS: string;
  CHALLENGE_TTL_SECONDS: string;
  PENDING_TTL_SECONDS: string;
  IDEMPOTENCY_TTL_SECONDS: string;
  SPACE_INACTIVITY_TTL_SECONDS: string;
}

export function momentRuntimeEnabled(
  env: Pick<Env, "MOMENT_RUNTIME_ENABLED">,
): boolean {
  return env.MOMENT_RUNTIME_ENABLED === "YES";
}

export function reportIngestionRuntimeEnabled(
  env: Pick<Env, "REPORT_INGESTION_RUNTIME_ENABLED">,
): boolean {
  return env.REPORT_INGESTION_RUNTIME_ENABLED === "YES";
}

export function reactionRuntimeEnabled(
  env: Pick<Env, "REACTION_RUNTIME_ENABLED">,
): boolean {
  return env.REACTION_RUNTIME_ENABLED === "YES";
}

export function windowNameRuntimeEnabled(
  env: Pick<Env, "WINDOW_NAME_RUNTIME_ENABLED">,
): boolean {
  return env.WINDOW_NAME_RUNTIME_ENABLED === "YES";
}

export function apnsRuntimeEnabled(
  env: Pick<Env, "APNS_RUNTIME_ENABLED">,
): boolean {
  return env.APNS_RUNTIME_ENABLED === "YES";
}

export function legacySharingRuntimeEnabled(
  env: Pick<Env, "LEGACY_SHARING_RUNTIME_ENABLED">,
): boolean {
  return env.LEGACY_SHARING_RUNTIME_ENABLED === "YES";
}

export function billingAccountBootstrapRuntimeEnabled(
  env: Pick<Env, "BILLING_ACCOUNT_BOOTSTRAP_RUNTIME_ENABLED">,
): boolean {
  return env.BILLING_ACCOUNT_BOOTSTRAP_RUNTIME_ENABLED === "YES";
}

export function billingTransactionIngestionRuntimeEnabled(
  env: Pick<Env, "BILLING_TRANSACTION_INGESTION_RUNTIME_ENABLED">,
): boolean {
  return env.BILLING_TRANSACTION_INGESTION_RUNTIME_ENABLED === "YES";
}

export function billingAppleNotificationRuntimeEnabled(
  env: Pick<Env, "BILLING_APPLE_NOTIFICATION_RUNTIME_ENABLED">,
): boolean {
  return env.BILLING_APPLE_NOTIFICATION_RUNTIME_ENABLED === "YES";
}

export function billingAppleNotificationHistoryRecoveryRuntimeEnabled(
  env: Pick<Env, "BILLING_APPLE_NOTIFICATION_HISTORY_RECOVERY_RUNTIME_ENABLED">,
): boolean {
  return env.BILLING_APPLE_NOTIFICATION_HISTORY_RECOVERY_RUNTIME_ENABLED === "YES";
}

export function billingSubscriptionReconciliationRuntimeEnabled(
  env: Pick<Env, "BILLING_SUBSCRIPTION_RECONCILIATION_RUNTIME_ENABLED">,
): boolean {
  return env.BILLING_SUBSCRIPTION_RECONCILIATION_RUNTIME_ENABLED === "YES";
}

export function billingEffectiveEntitlementRuntimeEnabled(
  env: Pick<Env, "BILLING_EFFECTIVE_ENTITLEMENT_RUNTIME_ENABLED">,
): boolean {
  return env.BILLING_EFFECTIVE_ENTITLEMENT_RUNTIME_ENABLED === "YES";
}

export function billingAccountRecoveryRuntimeEnabled(
  env: Pick<Env, "BILLING_ACCOUNT_RECOVERY_RUNTIME_ENABLED">,
): boolean { return env.BILLING_ACCOUNT_RECOVERY_RUNTIME_ENABLED === "YES"; }

export function billingWindowSponsorshipRuntimeEnabled(
  env: Pick<Env, "BILLING_WINDOW_SPONSORSHIP_RUNTIME_ENABLED">,
): boolean { return env.BILLING_WINDOW_SPONSORSHIP_RUNTIME_ENABLED === "YES"; }

export function positiveIntegerSetting(value: string, fallback: number): number {
  const parsed = Number(value);
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : fallback;
}

/** In production, no valid UTC deadline means no Sandbox review access. */
export function billingSandboxReviewDeadline(value: string | undefined): number {
  if (!value || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/u.test(value)) return 0;
  const deadline = Date.parse(value);
  return Number.isFinite(deadline) && new Date(deadline).toISOString() === value ? deadline : 0;
}

/** Accepted only after Apple verification; never accepts a caller-supplied environment. */
export function billingStoreEnvironmentAccepted(
  env: Env, environment: unknown,
): environment is "Sandbox" | "Production" {
  if (environment === "Sandbox" && env.ENVIRONMENT === "production"
    && billingSandboxReviewDeadline(env.BILLING_PRODUCTION_SANDBOX_REVIEW_UNTIL) <= Date.now()) return false;
  const dual = env.BILLING_ACCEPT_SANDBOX_IN_PRODUCTION ?? "NO";
  if ((dual !== "NO" && dual !== "YES") || (dual === "YES" && (
    env.BILLING_STORE_ENVIRONMENT !== "Production" || env.BILLING_SANDBOX_OWNER_ONLY_REQUIRED === "YES"
  ))) return false;
  if (environment !== "Sandbox" && environment !== "Production") return false;
  return environment === env.BILLING_STORE_ENVIRONMENT
    || (env.BILLING_STORE_ENVIRONMENT === "Production"
      && env.BILLING_ACCEPT_SANDBOX_IN_PRODUCTION === "YES"
      && env.BILLING_SANDBOX_OWNER_ONLY_REQUIRED !== "YES" && environment === "Sandbox");
}
