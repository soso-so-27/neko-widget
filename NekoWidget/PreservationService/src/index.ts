import { clientUpgradeResponse } from '../../SharingService/src/client-upgrade-required';
import { ServiceError, sha256, type IdentityVerifier } from './contracts';
import { logPutRefusal } from './put-refusal';
import { DurableAuth } from './auth';
import { deviceSessionCleanupStatements } from './device-sessions';
import { ArchiveStore, cleanupArchive } from './storage';
import { AppleIdentityVerifier, AppleSignInFailure, createAppleClientSecret } from './apple';
import { boundKeyWrapper, boundBillingAuthority, boundPhotoValidator } from './providers';
import { MembershipLinks } from './membership-links';
import { envelopeKeyCustody } from './key-custody';
import { readRequestJSON as body, readPhotoUploadJSON } from './request-json';
import { RetentionLedger, type VerifiedMembershipObservation } from './retention-ledger';
import { NoticeSubmissions, validNoticeEventSource } from './notice-submissions';
import { NoticeDispatch, type NoticeMailProvider } from './notice-dispatch';
import { type NoticeEventSource } from './notice-events';
import { processDeliveredNoticeEvent } from './notice-delivery';
import { S3RecoveryCopy } from './s3-recovery-copy';
import { RecordRecoveryCopy } from './record-recovery-copy';
import { OwnerRecoveryCopy } from './owner-recovery-copy';
import { IntakeControl } from './intake-control';
import { PilotControl } from './pilot-control';
import { ToolOwnerTrial, trialPilotAccess, trialOwnerAdmission } from './tool-owner-trial';
import { RecoveryWriteLease } from './recovery-write-lease';
import { OwnerDeletionJournal } from './owner-deletion-journal';
import { OwnerDeletionRequests } from './owner-deletion';
import { OwnerRequestLimiter, OwnerRequestRateLimited } from './owner-request-limiter';
import { payloadResponse, payloadWork } from './payload-work';
import { recordResponse } from './record-frame';
import { recordId } from './documents';
import type { ProductQuotaSettings } from './product-quota-policy';
import { readBoundedBody } from './bounded-body';
export { OwnerDeletionInventory } from './owner-deletion-inventory';

export interface Env extends ProductQuotaSettings {
  CLIENT_UPGRADE_REQUIRED_ENABLED?: string;
  MINIMUM_SUPPORTED_IOS_BUILD?: string;
  DB: D1Database; ARCHIVE: R2Bucket;
  ENVIRONMENT?: string; PILOT_MODE?: string; PILOT_IDENTITY_KEYS_JSON?: string;
  PILOT_STORAGE_ACCESS_ENABLED?: string; PILOT_REGISTRATION_ENABLED?: string;
  GENERAL_STORAGE_MODE?: string;
  OWNER_DELETION_ENABLED?: string;
  APPLE_AUTH_DIAGNOSTICS_UNTIL?: string;
  PRESERVATION_ENABLED?: string; CLEANUP_ENABLED?: string; RETENTION_TRACKING_ENABLED?: string;
  AUTH_EPHEMERAL_CLEANUP_ENABLED?: string;
  RECOVERY_BACKFILL_ENABLED?: string;
  OWNER_RECOVERY_COMPRESSION_ENABLED?: string;
  OWNER_RECOVERY_PAGED_ENABLED?: string;
  NOTICE_SEND_ENABLED?: string; NOTICE_EVENTS_ENABLED?: string; NOTICE_RUN_MONITOR_ENABLED?: string;
  NOTICE_RECIPIENT_TAG_SECRET?: string; NOTICE_EVENT_QUEUE_NAME?: string;
  NOTICE_ACCOUNT_ID?: string; NOTICE_ZONE_ID?: string; NOTICE_SUBSCRIPTION_ID?: string;
  NOTICE_DOMAIN?: string; NOTICE_SENDER?: string; NOTICE_EMAIL?: NoticeMailProvider;
  IDENTITY_INDEX_SECRET?: string; APPLE_CREDENTIALS_JSON?: string;
  PRESERVATION_LINK_AUDIENCE?: string;
  OWNER_QUOTA_BYTES?: string; MAXIMUM_RECORDS?: string;
  GLOBAL_ACTIVE_STORAGE_LIMIT_BYTES?: string;
  RECOVERY_COPY_ENABLED?: string; RECOVERY_S3_REGION?: string; RECOVERY_S3_BUCKET?: string;
  RECOVERY_S3_ACCOUNT_ID?: string; RECOVERY_S3_ACCESS_KEY_ID?: string;
  RECOVERY_S3_SECRET_ACCESS_KEY?: string; RECOVERY_S3_SESSION_TOKEN?: string;
  KEY_WRAPPER?: Fetcher; KEY_WRAPPER_CALLER_SECRET?: string;
  MEMBERSHIP_AUTHORITY?: Fetcher; PHOTO_VALIDATOR?: Fetcher;
  REQUEST_LIMITER?: RateLimit;
}
export interface Services { auth: DurableAuth; archive: ArchiveStore; verifier: IdentityVerifier;
  toolTrial?: ToolOwnerTrial;
  ownerRequestLimiter?: OwnerRequestLimiter;
  ownerDeletion?: OwnerDeletionRequests;
  membership?: MembershipLinks; retention?: RetentionLedger; ownerRecovery?: OwnerRecoveryCopy; }
interface NoticeServices { auth: DurableAuth; retention: RetentionLedger;
  ownerRecovery: OwnerRecoveryCopy;
  statusForOwner: (ownerId: string) => Promise<VerifiedMembershipObservation>; }
const headers = { 'content-type': 'application/json', 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' };
const response = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });
const string = (value: unknown) => {
  if (typeof value !== 'string' || !value || value.length > 20_000) throw new ServiceError('INVALID_REQUEST');
  return value;
};
const bearer = (request: Request) => {
  const match = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(request.headers.get('authorization') ?? '');
  if (!match?.[1]) throw new ServiceError('SESSION_INVALID', 401);
  return match[1];
};

export function configuredS3(env: Env): S3RecoveryCopy {
  if (!env.DB) throw new ServiceError('PRESERVATION_NOT_CONFIGURED', 503);
  return new S3RecoveryCopy({ enabled: env.RECOVERY_COPY_ENABLED ?? '',
    region: env.RECOVERY_S3_REGION ?? '', bucket: env.RECOVERY_S3_BUCKET ?? '',
    expectedAccountId: env.RECOVERY_S3_ACCOUNT_ID ?? '',
    accessKeyId: env.RECOVERY_S3_ACCESS_KEY_ID ?? '',
    secretAccessKey: env.RECOVERY_S3_SECRET_ACCESS_KEY ?? '',
    ...(env.RECOVERY_S3_SESSION_TOKEN ? { sessionToken: env.RECOVERY_S3_SESSION_TOKEN } : {}),
  }, fetch, new RecoveryWriteLease(env.DB, () => Date.now(), new OwnerDeletionJournal(env.ARCHIVE)));
}

// Local tests inject dependencies. The public Worker always checks the gate.
export async function route(request: Request, services: Services, context?: Pick<ExecutionContext, 'waitUntil'>): Promise<Response> {
  const url = new URL(request.url);
  if (url.protocol !== 'https:') throw new ServiceError('HTTPS_REQUIRED');
  const path = url.pathname;
  if (!['/v1/records', '/v1/export-page', '/v1/tool-cleanup', '/v1/usage', '/v1/auth/devices'].includes(path) && url.search) throw new ServiceError('INVALID_REQUEST');
  if (request.method === 'POST' && path === '/v1/auth/challenges') {
    const input = await body(request, 1024);
    if (Object.keys(input).some(key => key !== 'devicePublicKey')) throw new ServiceError('INVALID_REQUEST');
    return response(await services.auth.issueChallenge(input.devicePublicKey, url.origin));
  }
  if (request.method === 'POST' && path === '/v1/auth/sessions') {
    const input = await body(request, 64 * 1024);
    if (Object.keys(input).some((key) => !['challengeId', 'challengeProof', 'identityToken', 'authorizationCode', 'deviceProof'].includes(key))) {
      throw new ServiceError('INVALID_REQUEST');
    }
    const verified = await services.verifier.verifyNativeAuthorization({ challengeId: string(input.challengeId),
      challengeProof: string(input.challengeProof), identityToken: string(input.identityToken), authorizationCode: string(input.authorizationCode),
      origin: url.origin, ...(input.deviceProof === undefined ? {} : { deviceProof: string(input.deviceProof) }) });
    const language = request.headers.get('X-Neko-Notice-Language');
    return response(await services.auth.establish(verified, language === 'en' || language === 'ja' ? language : undefined));
  }
  if (request.method === 'POST' && path === '/v1/auth/session-challenges') {
    const input = await body(request, 1024);
    if (Object.keys(input).sort().join(',') !== 'grantId,purpose'
      || (input.purpose !== 'renew' && input.purpose !== 'revoke')) throw new ServiceError('INVALID_REQUEST');
    return response(await services.auth.devices.issueChallenge(string(input.grantId), input.purpose, url.origin));
  }
  if (request.method === 'POST' && ['/v1/auth/session-renewals', '/v1/auth/session-revocations'].includes(path)) {
    const input = await body(request, 12 * 1024);
    if (Object.keys(input).sort().join(',') !== 'challengeId,deviceProof,grantId') throw new ServiceError('INVALID_REQUEST');
    const proof = { grantId: string(input.grantId), challengeId: string(input.challengeId),
      deviceProof: string(input.deviceProof), origin: url.origin };
    if (path === '/v1/auth/session-renewals') return response(await services.auth.devices.renew(proof, services.verifier));
    await services.auth.devices.revoke(proof);
    return new Response(null, { status: 204, headers });
  }
  const token = bearer(request);
  const deletionOwner = /^\/v1\/account-deletion\/([0-9a-f-]+)$/.exec(path)?.[1];
  if (request.method === 'GET' && deletionOwner) {
    if (!services.ownerDeletion) throw new ServiceError('OWNER_DELETION_DISABLED', 503);
    // This bearer is the device's deletion receipt, not an expired login.
    // Receipt polling and auth bootstrap retain the IP guard only.
    return response(await services.ownerDeletion.status(deletionOwner, token));
  }
  if(request.method==='POST' && path==='/v1/tool-metadata-batches/recovery')return payloadWork.run(async()=>{
    const {session,batchId}=await services.auth.currentToolMetadataBatchSession(token);
    await services.ownerRequestLimiter?.admitToolMetadataBatch(session,batchId);
    return response(await services.archive.recoverMetadataBatch(token,batchId));
  },request.signal,context);
  if(request.method==='POST' && path==='/v1/tool-metadata-batches')return payloadWork.run(async()=>{
    const input=await body(request,4096);
    let session;
    let continuation=false;
    try{session=await services.auth.requireSession(token);}
    catch(error){
      if(typeof input.batchId!=='string')throw error;
      session=await services.auth.requireToolMetadataBatchSession(token,input.batchId);continuation=true;
    }
    if(continuation)await services.ownerRequestLimiter?.admitToolMetadataBatch(session,String(input.batchId));
    else await services.ownerRequestLimiter?.admit(session);
    return response(await services.archive.beginMetadataBatch(token,input));
  },request.signal,context);
  const batchRoute=/^\/v1\/tool-metadata-batches\/([0-9a-f-]+)\/(?:parts\/([0-9a-f-]+)|(finish))$/u.exec(path);
  if(batchRoute && ((request.method==='PUT' && batchRoute[2]) || (request.method==='POST' && batchRoute[3])))return payloadWork.run(async()=>{
    const batchId=batchRoute[1]!;
    const session=await services.auth.requireToolMetadataBatchSession(token,batchId);
    await services.ownerRequestLimiter?.admitToolMetadataBatch(session,batchId);
    if(batchRoute[3])return response(await services.archive.finishMetadataBatch(token,batchId));
    if(request.headers.get('content-type')?.split(';')[0]?.trim().toLowerCase()!=='application/json')throw new ServiceError('INVALID_REQUEST');
    const raw=await readBoundedBody(request.body,512*1024,()=>new ServiceError('INVALID_REQUEST'),request.signal,
      ()=>new ServiceError('REQUEST_TOO_LARGE',413),4096,
      {totalMilliseconds:20_000,idleMilliseconds:5000,progressChunkBytes:512});
    return response(await services.archive.stageMetadataBatch(token,batchId,batchRoute[2]!,raw));
  },request.signal,context);
  if (services.ownerRequestLimiter) {
    await services.ownerRequestLimiter.admit(await services.auth.requireSession(token));
  }
  if (request.method === 'GET' && path === '/v1/auth/devices') {
    for (const [key] of url.searchParams) if (key !== 'after' || url.searchParams.getAll(key).length !== 1) {
      throw new ServiceError('INVALID_REQUEST');
    }
    return response(await services.auth.devices.list(await services.auth.requireSession(token), url.searchParams.get('after') ?? ''));
  }
  if (request.method === 'POST' && path === '/v1/auth/device-revocations') {
    const session = await services.auth.requireSession(token);
    const input = await body(request, 12 * 1024);
    if (Object.keys(input).sort().join(',') !== 'challengeId,deviceProof,targetGrantId') throw new ServiceError('INVALID_REQUEST');
    await services.auth.devices.revokeOther(session, { targetGrantId: string(input.targetGrantId),
      challengeId: string(input.challengeId), deviceProof: string(input.deviceProof), origin: url.origin });
    return new Response(null, { status: 204, headers });
  }
  if (request.method === 'GET' && path === '/v1/export-page') {
    return services.archive.exportPage(token, request, context);
  }
  if (request.method === 'POST' && path === '/v1/account-deletion') {
    if (!services.ownerDeletion) throw new ServiceError('OWNER_DELETION_DISABLED', 503);
    const input = await body(request, 12 * 1024);
    if (Object.keys(input).sort().join(',') !== 'challengeId,confirmation,deviceProof,receipt'
      || input.confirmation !== 'delete-service-account') throw new ServiceError('INVALID_REQUEST');
    const receipt = string(input.receipt);
    await services.auth.devices.authorizeOwnerDeletion(await services.auth.requireSession(token), {
      receipt, challengeId: string(input.challengeId), deviceProof: string(input.deviceProof), origin: url.origin,
    });
    return response(await services.ownerDeletion.request(token, receipt), 202);
  }
  if (request.method === 'POST' && path === '/v1/notice-language') {
    const input = await body(request, 128);
    if (Object.keys(input).join() !== 'language' || (input.language !== 'ja' && input.language !== 'en')) {
      throw new ServiceError('INVALID_REQUEST');
    }
    return response({ version: 1, ...await services.auth.setNoticeLanguage(token, input.language) });
  }
  if (request.method === 'GET' && path === '/v1/notice-contact') {
    return response({ version: 1, ...await services.auth.noticeContact(token, request.headers.get('X-Neko-Include-Language') === '1') });
  }
  if (request.method === 'GET' && path === '/v1/retention') {
    if (!services.membership || !services.retention) throw new ServiceError('RETENTION_UNAVAILABLE', 503);
    const session = await services.auth.requireSession(token);
    const membership = await services.membership.statusForRetention(session.ownerId);
    if (!membership.linked) {
      await services.auth.requireSession(token);
      return response({ version: 1, status: 'unlinked', dueAt: null, paused: false });
    }
    const state = await services.retention.observe(session.ownerId, membership.status, membership.endedAt ?? null);
    const current = await services.auth.requireSession(token);
    if (current.ownerId !== session.ownerId || current.sessionHash !== session.sessionHash) {
      throw new ServiceError('SESSION_INVALID', 401);
    }
    return response({ version: 1, status: state.status,
      dueAt: state.status === 'expired' && state.pausedAt === null ? state.dueAt : null,
      paused: state.pausedAt !== null,
      finalNoticeDeliveredAt: state.finalNoticeDeliveredAt });
  }
  if (request.method === 'GET' && path === '/v1/usage') {
    const version = url.searchParams.get('productQuotaVersion');
    if ([...url.searchParams.keys()].some(key=>key!=='productQuotaVersion') || version !== null && !['1','2'].includes(version) || url.searchParams.getAll('productQuotaVersion').length > 1) throw new ServiceError('INVALID_REQUEST');
    return response(await services.archive.usage(token, version === '2' ? 2 : 0));
  }
  if (request.method === 'POST' && path === '/v1/product-quota/recount') {
    const input = await body(request,1024);
    if (Object.keys(input).some(key => key !== 'after') || (input.after !== undefined && typeof input.after !== 'string')) throw new ServiceError('INVALID_REQUEST');
    return payloadWork.run(async () => response(await services.archive.recountProductUsage(token,input.after as string | undefined)),request.signal,context);
  }
  if (request.method === 'GET' && path === '/v1/tool-cleanup') {
    if ([...url.searchParams.keys()].some(key => key !== 'after') || url.searchParams.getAll('after').length > 1) throw new ServiceError('INVALID_REQUEST');
    return response(await services.archive.toolCleanupCandidates(token, url.searchParams.get('after') ?? ''));
  }
  const abandonedSnapshot = /^\/v1\/tool-snapshots\/([0-9a-f-]+)\/abandon$/u.exec(path)?.[1];
  if (request.method === 'POST' && abandonedSnapshot) {
    return payloadWork.run(async () => response(await services.archive.abandonToolSnapshot(token, abandonedSnapshot)), request.signal, context);
  }
  if (path === '/v1/membership' || path.startsWith('/v1/membership/')) {
    if (!services.membership) throw new ServiceError('MEMBERSHIP_NOT_CONFIGURED', 503);
    if (request.method === 'GET' && path === '/v1/membership') {
      return response(await services.membership.forSession(token));
    }
    if (request.method === 'POST' && path === '/v1/membership/challenges') {
      const input = await body(request, 1024);
      if (Object.keys(input).join(',') !== 'billingAccountId') throw new ServiceError('INVALID_REQUEST');
      return response(await services.membership.issue(token, input.billingAccountId));
    }
    if (request.method === 'POST' && path === '/v1/membership/link') {
      const input = await body(request, 4096);
      if (Object.keys(input).sort().join(',') !== 'challengeId,proof') throw new ServiceError('INVALID_REQUEST');
      return response(await services.membership.complete(token, input.challengeId, input.proof));
    }
    throw new ServiceError('NOT_FOUND', 404);
  }
  if (request.method === 'DELETE' && path === '/v1/auth/session') {
    await services.auth.revokeSession(token);
    return new Response(null, { status: 204, headers: { 'cache-control': 'no-store' } });
  }
  if (request.method === 'GET' && path === '/v1/records') {
    for (const [key] of url.searchParams) if (!['after', 'limit', 'view'].includes(key) || url.searchParams.getAll(key).length !== 1) {
      throw new ServiceError('INVALID_REQUEST');
    }
    const limit = url.searchParams.get('limit') ?? '20';
    const view = url.searchParams.get('view');
    if (view !== null && view !== 'visible') throw new ServiceError('INVALID_REQUEST');
    if (!/^\d{1,2}$/.test(limit)) throw new ServiceError('INVALID_PAGE_SIZE');
    return payloadResponse(request, async () =>
      response(await services.archive.list(token, url.searchParams.get('after') ?? '', Number(limit), view === 'visible')));
  }
  const id = /^\/v1\/records\/([0-9a-f-]+)$/.exec(path)?.[1];
  if (id && request.method === 'GET') return payloadResponse(request, async signal => {
    const session = await services.auth.requireSession(token);
    const record = await services.archive.readBinary(token, id);
    const revision = record.revision;
    return recordResponse(record, () => services.archive.validateRead(token, id, revision, session.ownerId), signal);
  });
  if (id && request.method === 'PUT') {
    let archiveEntered = false;
    try {
      return await payloadWork.run(async () => {
        // Revalidate after waiting for the payload permit, before receiving a large body.
        await services.auth.requireSession(token);
        const input = await readPhotoUploadJSON(request, 29 * 1024 * 1024);
        recordId(id);
        archiveEntered = true;
        return response(await services.archive.put(token, id, input));
      }, request.signal, context);
    } catch (error) {
      if (!archiveEntered && services.toolTrial) {
        // Queue/body/UUID rejection never reaches ArchiveStore's normal debit.
        // Unknown or expired sessions cannot select an owner's grant.
        try {
          const session = await services.auth.requireSession(token);
          await services.toolTrial.deniedAttempt(session.ownerId);
        } catch { /* Preserve the original rejection; no provider operation. */ }
      }
      throw error;
    }
  }
  if (id && request.method === 'DELETE') {
    const revision = request.headers.get('if-match');
    if (!revision || !/^\d+$/.test(revision)) throw new ServiceError('INVALID_REVISION');
    const strict = request.headers.get('x-tool-delete-unreferenced');
    if (strict !== null && strict !== '1') throw new ServiceError('INVALID_REQUEST');
    return payloadWork.run(async () => response(await services.archive.remove(token, id, Number(revision), strict === '1')), request.signal, context);
  }
  throw new ServiceError('NOT_FOUND', 404);
}

export function configuredServices(env: Env): Services {
  if (!env.KEY_WRAPPER || !env.KEY_WRAPPER_CALLER_SECRET || !env.MEMBERSHIP_AUTHORITY
    || !env.PHOTO_VALIDATOR || !env.IDENTITY_INDEX_SECRET
    || !env.APPLE_CREDENTIALS_JSON || !env.PRESERVATION_LINK_AUDIENCE || !env.REQUEST_LIMITER || !env.DB || !env.ARCHIVE) {
    throw new ServiceError('PRESERVATION_NOT_CONFIGURED', 503);
  }
  let credentials: { teamId: string; keyId: string; clientId: string; privateKey: string };
  try { credentials = JSON.parse(env.APPLE_CREDENTIALS_JSON) as typeof credentials; }
  catch { throw new ServiceError('PRESERVATION_NOT_CONFIGURED', 503); }
  const now = () => Date.now();
  // No deployment may drop the pilot gate by losing its mode/environment/secret.
  // The gate is checked only on creation/writes, never on reads or exports.
  const internalPilot = env.PILOT_STORAGE_ACCESS_ENABLED === 'YES';
  const registration = env.PILOT_REGISTRATION_ENABLED === 'YES';
  if ((internalPilot || registration) && (env.ENVIRONMENT !== 'staging' || env.PILOT_MODE !== 'YES')) {
    throw new ServiceError('PRESERVATION_NOT_CONFIGURED', 503);
  }
  const pilot = new PilotControl(env.DB, now, env.PILOT_MODE, env.PILOT_IDENTITY_KEYS_JSON, registration);
  // General registration must be intentional. An absent/misspelled flag keeps
  // the original closed pilot gates; losing pilot settings never opens writes.
  const general = env.GENERAL_STORAGE_MODE === 'YES';
  if (general && (env.PILOT_MODE !== 'NO' || internalPilot || registration
      || !['staging', 'production'].includes(env.ENVIRONMENT ?? ''))) {
    throw new ServiceError('PRESERVATION_NOT_CONFIGURED', 503);
  }
  const intakeControl = new IntakeControl(env.DB, now, { requireRenewalAuthority: general });
  const admission = general ? intakeControl : pilot;
  const toolTrial = internalPilot && !general ? new ToolOwnerTrial(env.DB, now) : undefined;
  const pilotAccess = toolTrial ? trialPilotAccess(toolTrial, pilot) : pilot;
  // Existing owners bypass this branch in DurableAuth; a trial never creates one.
  const ownerAdmission = toolTrial ? trialOwnerAdmission(toolTrial, admission) : admission;
  const keys = envelopeKeyCustody({ enabled: true,
    wrapper: boundKeyWrapper(env.KEY_WRAPPER, env.KEY_WRAPPER_CALLER_SECRET) });
  let recovery: RecordRecoveryCopy | undefined;
  let ownerRecovery: OwnerRecoveryCopy | undefined;
  try {
    const s3 = configuredS3(env);
    recovery = new RecordRecoveryCopy(keys, s3);
    ownerRecovery = new OwnerRecoveryCopy(keys, s3, env.IDENTITY_INDEX_SECRET,
      { compressWrites: env.OWNER_RECOVERY_COMPRESSION_ENABLED === 'YES',
        pagedWrites: env.OWNER_RECOVERY_PAGED_ENABLED === 'YES' });
  } catch {
    // Bad or missing S3 setup must stop mutations, not strand an owner's read/export.
  }
  const deletionJournal = new OwnerDeletionJournal(env.ARCHIVE);
  const auth = new DurableAuth({ db: env.DB, keys, identityIndexSecret: env.IDENTITY_INDEX_SECRET, now,
    ownerDeletion: deletionJournal,
    ownerAdmission,
    ...(ownerRecovery ? { ownerRecovery } : {}), requireOwnerRecovery: true });
  const verifier = new AppleIdentityVerifier({ enabled: true, clientId: credentials.clientId,
    getClientSecret: () => createAppleClientSecret({ ...credentials, now }), takeChallenge: (input) => auth.takeChallenge(input), now });
  const membership = new MembershipLinks({ db: env.DB, auth, authority: boundBillingAuthority(env.MEMBERSHIP_AUTHORITY),
    audience: env.PRESERVATION_LINK_AUDIENCE, now,
    ...(internalPilot ? { pilotStorageAccess: pilotAccess } : {}),
    ...(ownerRecovery ? { ownerRecovery } : {}), requireOwnerRecovery: true });
  const archive = new ArchiveStore({ db: env.DB, bucket: env.ARCHIVE, keys, auth, now,
    ownerWriteLease: new RecoveryWriteLease(env.DB, now, deletionJournal),
    membership, photos: boundPhotoValidator(env.PHOTO_VALIDATOR),
    quotaBytes: Number(env.OWNER_QUOTA_BYTES), maximumRecords: Number(env.MAXIMUM_RECORDS),
    productQuotaSettings: {
      ...(env.PRODUCT_PLUS_BYTES !== undefined ? { PRODUCT_PLUS_BYTES: env.PRODUCT_PLUS_BYTES } : {}),
      ...(env.PRODUCT_TRIAL_BYTES !== undefined ? { PRODUCT_TRIAL_BYTES: env.PRODUCT_TRIAL_BYTES } : {}),
      ...(env.PRODUCT_VISIBLE_RECORDS !== undefined ? { PRODUCT_VISIBLE_RECORDS: env.PRODUCT_VISIBLE_RECORDS } : {}),
      ...(env.PRODUCT_QUOTA_ENFORCEMENT !== undefined ? { PRODUCT_QUOTA_ENFORCEMENT: env.PRODUCT_QUOTA_ENFORCEMENT } : {}),
    },
    ...(env.GLOBAL_ACTIVE_STORAGE_LIMIT_BYTES === undefined ? {}
      : { globalActiveBytesLimit: Number(env.GLOBAL_ACTIVE_STORAGE_LIMIT_BYTES) }),
    requireGlobalAdmissionLimit: true,
    intakeControl, requireIntakeControl: true,
    mutationAdmission: admission,
    ...(toolTrial ? { toolTrial } : {}),
    ...(internalPilot ? { pilotStorageAccess: pilotAccess } : {}),
    ...(recovery ? { recovery } : {}), ...(ownerRecovery ? { ownerRecovery } : {}),
    requireRecovery: true, requireOwnerRecovery: true });
  const retention = env.RETENTION_TRACKING_ENABLED === 'YES' && ownerRecovery
    ? new RetentionLedger(env.DB, now, ownerRecovery) : undefined;
  return { auth, archive, verifier, membership,
    ...(toolTrial ? { toolTrial } : {}),
    ...(general ? { ownerRequestLimiter: new OwnerRequestLimiter(env.DB) } : {}),
    ...(env.OWNER_DELETION_ENABLED === 'YES' ? { ownerDeletion: new OwnerDeletionRequests({
      db: env.DB, journal: deletionJournal, auth, now }) } : {}),
    ...(retention ? { retention } : {}),
    ...(ownerRecovery ? { ownerRecovery } : {}) };
}

/** Delivery evidence must remain processable while unrelated photo upload,
 * HTTP rate limiting, or Apple-login configuration is unavailable.
 */
function configuredNoticeServices(env: Env): NoticeServices {
  if (!env.DB || !env.KEY_WRAPPER || !env.KEY_WRAPPER_CALLER_SECRET
      || !env.IDENTITY_INDEX_SECRET || !env.MEMBERSHIP_AUTHORITY) {
    throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
  }
  const now = () => Date.now();
  const keys = envelopeKeyCustody({ enabled: true,
    wrapper: boundKeyWrapper(env.KEY_WRAPPER, env.KEY_WRAPPER_CALLER_SECRET) });
  const ownerRecovery = new OwnerRecoveryCopy(keys, configuredS3(env), env.IDENTITY_INDEX_SECRET,
    { compressWrites: env.OWNER_RECOVERY_COMPRESSION_ENABLED === 'YES',
      pagedWrites: env.OWNER_RECOVERY_PAGED_ENABLED === 'YES' });
  const auth = new DurableAuth({ db: env.DB, keys, identityIndexSecret: env.IDENTITY_INDEX_SECRET, now });
  const authority = boundBillingAuthority(env.MEMBERSHIP_AUTHORITY);
  return { auth, retention: new RetentionLedger(env.DB, now, ownerRecovery), ownerRecovery,
    statusForOwner: async ownerId => {
      const link = await env.DB.prepare(`SELECT l.billing_account_id FROM pa_membership_links l
        JOIN pa_owners o ON o.owner_id=l.owner_id WHERE l.owner_id=? AND o.disabled=0`)
        .bind(ownerId).first<{ billing_account_id: string }>();
      if (!link) return 'unknown';
      try { return await authority.retentionStatus(link.billing_account_id); }
      catch { return 'unknown'; }
    } };
}

function configuredNoticeSource(env: Env): NoticeEventSource {
  const source = { accountId: env.NOTICE_ACCOUNT_ID ?? '', zoneId: env.NOTICE_ZONE_ID ?? '',
    subscriptionId: env.NOTICE_SUBSCRIPTION_ID ?? '', domain: env.NOTICE_DOMAIN ?? '',
    sender: env.NOTICE_SENDER ?? '' };
  if (!validNoticeEventSource(source)) throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
  return source;
}

function configuredNoticeSubmissions(env: Env, ownerRecovery: OwnerRecoveryCopy): NoticeSubmissions {
  if (!env.DB || !env.NOTICE_RECIPIENT_TAG_SECRET) throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
  return new NoticeSubmissions(env.DB, env.NOTICE_RECIPIENT_TAG_SECRET,
    () => Date.now(), ownerRecovery);
}

async function reconcileDeliveredNotices(env: Env, services: NoticeServices): Promise<number> {
  if (!env.MEMBERSHIP_AUTHORITY) throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
  const submissions = configuredNoticeSubmissions(env, services.ownerRecovery);
  const authority = boundBillingAuthority(env.MEMBERSHIP_AUTHORITY);
  let failed = 0;
  const pending = await submissions.nextPendingPromotions();
  for (const item of pending) {
    try {
      await submissions.promoteDelivered(item.messageId,
        candidate => services.auth.verifiedNoticeContactForCandidate(candidate),
        accountId => authority.retentionStatus(accountId));
    } catch {
      // One corrupt or temporarily unreadable contact must not starve later
      // notices. Leave this row unpromoted and surface failure after the scan.
      failed++;
    }
  }
  return failed;
}

/** Fixed service-wide allowance. Provider timeouts consume reservations too.
 * No caller or owner can raise the 50/day and 1,500/calendar-month ceilings.
 */
export async function reserveNoticeSend(db: D1Database, now = Date.now()): Promise<boolean> {
  if (!Number.isSafeInteger(now) || now <= 0) throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
  const day = Math.floor(now / 86_400_000), date = new Date(now);
  const month = date.getUTCFullYear() * 12 + date.getUTCMonth();
  const result = await db.prepare(`UPDATE pa_notice_send_budget SET day_utc=?,
    reserved_sends=CASE WHEN day_utc=? THEN reserved_sends+1 ELSE 1 END,
    month_utc=?,month_reserved_sends=CASE WHEN month_utc=? THEN month_reserved_sends+1 ELSE 1 END,
    last_attempt_at=? WHERE singleton=1 AND day_utc<=? AND month_utc<=? AND last_attempt_at<=?
      AND (day_utc<? OR reserved_sends<50) AND (month_utc<? OR month_reserved_sends<1500)
    RETURNING reserved_sends`).bind(day, day, month, month, now, day, month, now, day, month).run();
  if (result.results.length === 1) return true;
  const state = await db.prepare('SELECT day_utc,month_utc,last_attempt_at FROM pa_notice_send_budget WHERE singleton=1')
    .first<{ day_utc: number; month_utc: number; last_attempt_at: number }>();
  if (!state || state.day_utc > day || state.month_utc > month || state.last_attempt_at > now) {
    throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
  }
  return false;
}
export default {
  async fetch(request: Request, env: Env, context?: ExecutionContext): Promise<Response> {
    try {
      const upgrade = clientUpgradeResponse(request, env);
      if (upgrade) { logPutRefusal(request,new ServiceError('CLIENT_UPGRADE_REQUIRED',upgrade.status)); return upgrade; }
      if (env.PRESERVATION_ENABLED !== 'YES') throw new ServiceError('PRESERVATION_DISABLED', 503);
      const ip = request.headers.get('CF-Connecting-IP');
      if (!ip) throw new ServiceError('REQUEST_IDENTITY_UNCONFIRMED', 403);
      if (!env.REQUEST_LIMITER) throw new ServiceError('PRESERVATION_NOT_CONFIGURED', 503);
      const permitted = await env.REQUEST_LIMITER.limit({ key: await sha256(`preservation:${ip}`) });
      if (!permitted.success) {
        if (request.method === 'PUT' && env.PILOT_STORAGE_ACCESS_ENABLED === 'YES' && env.GENERAL_STORAGE_MODE !== 'YES') {
          // Authenticated trial retries rejected by the IP limiter still consume
          // lifetime attempt/document allowance. Never parse a rejected upload.
          try {
            const services = configuredServices(env);
            const session = await services.auth.requireSession(bearer(request));
            await new ToolOwnerTrial(env.DB, () => Date.now()).deniedAttempt(session.ownerId);
          } catch { /* Preserve the rate-denied response; no provider operation. */ }
        }
        throw new ServiceError('RATE_LIMITED', 429);
      }
      const policy = await env.DB?.prepare(`SELECT delete_intent_required,owner_snapshot_required
        FROM pa_recovery_write_policy WHERE singleton=1`)
        .first<{ delete_intent_required: number; owner_snapshot_required: number }>();
      if (policy?.delete_intent_required !== 1 || policy.owner_snapshot_required !== 1) {
        throw new ServiceError('RECOVERY_POLICY_INACTIVE', 503);
      }
      const services = configuredServices(env);
      return await route(request, services, context);
    } catch (error) {
      // Finite private-pilot probe: first fixed failure only. Never retain tokens,
      logPutRefusal(request,error);
      // subjects, email, request bodies, IP, nonce or raw exception text.
      const until = Number(env.APPLE_AUTH_DIAGNOSTICS_UNTIL);
      const now = Date.now();
      if (error instanceof AppleSignInFailure && env.ENVIRONMENT === 'staging' && env.PILOT_MODE === 'YES'
          && env.PILOT_REGISTRATION_ENABLED === 'YES' && request.method === 'POST'
          && new URL(request.url).pathname === '/v1/auth/sessions'
          && Number.isSafeInteger(until) && until > now && until <= now + 86_400_000) {
        try {
          await env.ARCHIVE.put('__service_diagnostics/apple-auth-first.json', JSON.stringify({
            at: new Date(now).toISOString(), code: error.code, stage: error.stage, claim: error.claim,
          }), { onlyIf: { etagDoesNotMatch: '*' }, httpMetadata: { contentType: 'application/json' } });
        } catch { /* Diagnostics must not alter the authentication response. */ }
      }
      if (error instanceof ServiceError) {
        const result = response({ error: { code: error.code,
          ...(error.code === 'PILOT_REGISTRATION_PENDING' && error.registrationReference
            ? { registrationReference: error.registrationReference } : {}) } }, error.status);
        if (error instanceof OwnerRequestRateLimited) result.headers.set('retry-after', String(error.retryAfterSeconds));
        return result;
      }
      return response({ error: { code: 'PRESERVATION_UNAVAILABLE' } }, 503);
    }
  },
  async scheduled(_event: ScheduledEvent, env: Env): Promise<void> {
    // Monitoring never grants send permission. NOTICE_SEND_ENABLED=NO is the
    // immediate send stop; tracking/events can continue preserving evidence.
    const monitored = env.NOTICE_RUN_MONITOR_ENABLED === 'YES';
    if (monitored && (!env.DB || env.RETENTION_TRACKING_ENABLED !== 'YES' || env.NOTICE_EVENTS_ENABLED !== 'YES')) {
      throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
    }
    const startedAt = Date.now();
    if (monitored) {
      const started = await env.DB.prepare(`UPDATE pa_notice_send_budget SET last_run_started_at=?,
        last_run_error_code=NULL WHERE singleton=1 AND last_run_started_at<=? RETURNING singleton`)
        .bind(startedAt, startedAt).run();
      if (started.results.length !== 1) throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
    }
    try {
    if (env.NOTICE_SEND_ENABLED === 'YES' && (env.RETENTION_TRACKING_ENABLED !== 'YES' || env.NOTICE_EVENTS_ENABLED !== 'YES'
        || env.PRESERVATION_ENABLED !== 'YES')) throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
    if (!env.DB) {
      if (env.CLEANUP_ENABLED === 'YES' || env.AUTH_EPHEMERAL_CLEANUP_ENABLED === 'YES' || env.RECOVERY_BACKFILL_ENABLED === 'YES'
        || env.PRESERVATION_ENABLED === 'YES' || env.RETENTION_TRACKING_ENABLED === 'YES') {
        throw new ServiceError('PRESERVATION_NOT_CONFIGURED', 503);
      }
      return;
    }
    let maintenanceFailures = 0;
    // Once owner snapshots are required, a D1 commit that outlived an S3
    // outage must be retried even if the one-time record backfill is off.
    let ownerRecoveryRequired = false;
    try {
      const policy = await env.DB.prepare(`SELECT owner_snapshot_required FROM pa_recovery_write_policy
        WHERE singleton=1`).first<{ owner_snapshot_required: number }>();
      if (!policy || ![0, 1].includes(policy.owner_snapshot_required)) throw new Error('invalid policy');
      ownerRecoveryRequired = policy.owner_snapshot_required === 1;
    } catch { maintenanceFailures++; }
    if (ownerRecoveryRequired || env.RECOVERY_BACKFILL_ENABLED === 'YES') {
      try {
        const services = configuredServices(env);
        if (!services.ownerRecovery) throw new ServiceError('OWNER_RECOVERY_UNAVAILABLE', 503);
        // Post-CAS record markers are a prerequisite of the owner snapshot.
        // Keep their bounded retries active after legacy backfill is disabled.
        const records = await payloadWork.run(() => services.archive.repairRecoveryBatch(20,
          { includeLegacy: env.RECOVERY_BACKFILL_ENABLED === 'YES' }));
        maintenanceFailures += records.failed;
        const owners = await services.ownerRecovery.repairBatch(env.DB, Date.now());
        maintenanceFailures += owners.failed;
      } catch { maintenanceFailures++; }
    }
    // Observe the retention clock independently of cleanup. Launching with
    // automatic deletion disabled must still record verified membership expiry.
    // This does not submit notices, claim deletion or erase any copy.
    if (env.RETENTION_TRACKING_ENABLED === 'YES') {
      if (!env.MEMBERSHIP_AUTHORITY) throw new ServiceError('RETENTION_UNAVAILABLE', 503);
      try {
        await configuredNoticeServices(env).retention
          .refreshBatch(boundBillingAuthority(env.MEMBERSHIP_AUTHORITY).retentionStatus);
      } catch { maintenanceFailures++; }
    }
    // Notification delivery must not require enabling unrelated photo/session
    // cleanup. Backup repair above remains independent and fail-closed.
    if (env.CLEANUP_ENABLED === 'YES') {
      // Never thaw a fenced owner from D1 alone. Time Travel can roll back a
      // deletion claim while the independent S3 erasing event still exists.
      // A future release path must replay S3 before re-enabling access.
      if (env.ARCHIVE) {
        try { await cleanupArchive({ db: env.DB, bucket: env.ARCHIVE, now: () => Date.now() }); }
        catch { maintenanceFailures++; }
      } else maintenanceFailures++;
    }
    if (env.CLEANUP_ENABLED === 'YES' || env.AUTH_EPHEMERAL_CLEANUP_ENABLED === 'YES') {
      try {
        const now = Date.now();
        await env.DB.batch([
          env.DB.prepare(`DELETE FROM pa_membership_challenges WHERE challenge_id IN
            (SELECT challenge_id FROM pa_membership_challenges WHERE expires_at<=? ORDER BY expires_at,challenge_id LIMIT 100)`).bind(now),
          env.DB.prepare(`DELETE FROM pa_auth_challenges WHERE challenge_id IN
            (SELECT challenge_id FROM pa_auth_challenges WHERE expires_at<=? ORDER BY expires_at,challenge_id LIMIT 100)`).bind(now),
          env.DB.prepare(`DELETE FROM pa_sessions WHERE session_hash IN
            (SELECT session_hash FROM pa_sessions WHERE expires_at<=? ORDER BY expires_at,session_hash LIMIT 100)`).bind(now),
          ...deviceSessionCleanupStatements(env.DB, now, 100),
        ]);
      } catch { maintenanceFailures++; }
    }
    if (env.NOTICE_EVENTS_ENABLED === 'YES') {
      if (env.RETENTION_TRACKING_ENABLED !== 'YES') throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
      const services = configuredNoticeServices(env);
      const reconciliationFailures = await reconcileDeliveredNotices(env, services);
      let dispatchFailures = 0;
      if (env.NOTICE_SEND_ENABLED === 'YES') {
        if (!env.NOTICE_EMAIL) {
          throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
        }
        const result = await new NoticeDispatch({ ledger: services.retention,
          submissions: configuredNoticeSubmissions(env, services.ownerRecovery),
          source: configuredNoticeSource(env),
          mail: env.NOTICE_EMAIL,
          statusForOwner: services.statusForOwner,
          currentContact: candidate => services.auth.verifiedNoticeContactForCandidate(candidate),
          reserveSend: () => reserveNoticeSend(env.DB),
        }).run();
        dispatchFailures = result.failed;
      }
      if (reconciliationFailures + dispatchFailures + maintenanceFailures > 0) {
        throw new ServiceError('NOTICE_SEND_UNAVAILABLE', 503);
      }
    }
    if (maintenanceFailures > 0) throw new ServiceError('PRESERVATION_UNAVAILABLE', 503);
    } catch (error) {
      if (monitored) {
        const code = error instanceof ServiceError && /^[A-Z0-9_]{1,64}$/u.test(error.code) ? error.code : 'NOTICE_RUN_FAILED';
        try { await env.DB.prepare(`UPDATE pa_notice_send_budget SET last_run_error_code=?
          WHERE singleton=1 AND last_run_started_at=?`).bind(code, startedAt).run(); } catch {}
      }
      throw error;
    }
    if (monitored) {
      const finished = await env.DB.prepare(`UPDATE pa_notice_send_budget SET last_run_finished_at=?,last_run_error_code=NULL
        WHERE singleton=1 AND last_run_started_at=? RETURNING singleton`).bind(Date.now(), startedAt).run();
      if (finished.results.length !== 1) throw new ServiceError('NOTICE_RUN_UNCONFIRMED', 503);
    }
  },
  async queue(batch: MessageBatch<unknown>, env: Env): Promise<void> {
    if (env.NOTICE_EVENTS_ENABLED !== 'YES' || env.RETENTION_TRACKING_ENABLED !== 'YES'
        || !env.NOTICE_EVENT_QUEUE_NAME || batch.queue !== env.NOTICE_EVENT_QUEUE_NAME) {
      batch.retryAll({ delaySeconds: 3600 });
      return;
    }
    let services: NoticeServices;
    let submissions: NoticeSubmissions;
    let source: NoticeEventSource;
    try {
      services = configuredNoticeServices(env);
      submissions = configuredNoticeSubmissions(env, services.ownerRecovery);
      source = configuredNoticeSource(env);
      if (!env.MEMBERSHIP_AUTHORITY) throw new ServiceError('NOTICE_NOT_CONFIGURED', 503);
    } catch {
      batch.retryAll({ delaySeconds: 3600 });
      return;
    }
    const authority = boundBillingAuthority(env.MEMBERSHIP_AUTHORITY!);
    for (const message of batch.messages) {
      try {
        await processDeliveredNoticeEvent(message.body, { source, submissions,
          ledger: services.retention, now: () => Date.now(),
          statusForOwner: services.statusForOwner,
          statusForBillingAccount: accountId => authority.retentionStatus(accountId),
          currentContact: candidate => services.auth.verifiedNoticeContactForCandidate(candidate),
        });
        message.ack();
      } catch {
        message.retry({ delaySeconds: 300 });
      }
    }
  },
};
