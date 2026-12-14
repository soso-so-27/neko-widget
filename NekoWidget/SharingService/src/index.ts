import { quotaResetAt } from './daily-quota-day';
import { drainFamilyNotifications,cleanupExpiredFamilyPush } from './family-notebook-push';
import {cleanupFamilyRepresentativePhotos} from './family-representative-photo';
import { clientUpgradeResponse } from './client-upgrade-required';
import { beginReadDiagnostic, finishReadDiagnostic, readStage } from './read-failure-diagnostic';
import {advanceIdentityDeletion,deletionRequired,scopeIdentityCheck,identityDeletionAPI,isIdentityDeletionPath,protectedGroupRead} from './group-identity-service';
import { cleanupDissolvedFamilyRosters } from './family-notebook-roster-cleanup';
import { requestBillingTransactionDeletion, billingTransactionDeletionStatus, scheduleBillingTransactionRetention } from './billing-retention-api';
import { requireBillingRetentionSnapshot } from './billing-retention-journal';
import { runBillingTransactionDeletion } from './billing-retention-executor';
import { ApiError, errorResponse, jsonResponse } from "./errors";
import {runGroupReportOperations,drainGroupReportMail} from './group-report-operations';
import {advanceFamilyPhotoReportDeadlines,drainFamilyPhotoReportMail,cleanupFamilyPhotoReportEvidence} from './family-photo-report-operations';
import {
  apnsRuntimeEnabled,
  billingAccountBootstrapRuntimeEnabled,
  billingAppleNotificationHistoryRecoveryRuntimeEnabled,
  billingAppleNotificationRuntimeEnabled,
  billingEffectiveEntitlementRuntimeEnabled,
  billingAccountRecoveryRuntimeEnabled,
  billingWindowSponsorshipRuntimeEnabled,
  billingSubscriptionReconciliationRuntimeEnabled,
  billingTransactionIngestionRuntimeEnabled,
  legacySharingRuntimeEnabled,
  momentRuntimeEnabled,
  reactionRuntimeEnabled,
  reportIngestionRuntimeEnabled,
  windowNameRuntimeEnabled,
  type Env,
} from "./env";
import {
  createBillingAccount,
  getBillingEntitlement,
  recordBillingTransaction,
} from "./billing";
import { recoverBillingAccount } from "./billing-recovery";
import { windowSupportRequests } from "./window-support-requests";
import {
  changeWindowSponsorship,
  detachWindowSponsorshipAsOwner,
  getWindowSponsorshipGrant,
} from "./billing-window-sponsorship";
import {
  ingestAppleBillingNotification,
  runBillingSubscriptionReconciliation,
} from "./billing-authority";
import {
  runAppleNotificationHistoryRecovery,
} from "./billing-notification-history-recovery";
import {
  apnsGateOpen,
  effectiveBillingRuntimeGateHeaders,
  effectiveRuntimeGateHeaders,
  loadBillingRuntimeGate,
  loadRuntimeGate,
  mediaGateOpen,
  reportIngestionGateOpen,
} from "./runtime-gate";
import {
  approveEnrollment,
  cancelEnrollment,
  completeEnrollment,
  createChallenge,
  createSpace,
  getPending,
  getStatus,
  redeemInvitation,
  revokeSpace,
} from "./handlers";
import {
  approveDeviceRecovery,
  claimDeviceRecovery,
  completeDeviceRecovery,
  createDeviceRecovery,
  getDeviceRecoveryDescriptor,
  getDeviceRecoveryStatus,
  getSponsorDeviceRecoveryStatus,
  getPendingDeviceRecoveries,
} from "./device-recovery";
import { rejectQuery } from "./http";
import {
  acknowledgeMoment,
  blockParticipant,
  commitMoment,
  commitMomentReport,
  downloadMomentCiphertext,
  getMomentChanges,
  getMomentReportResponses,
  runMomentCleanup,
  reserveMoment,
  reserveMomentReport,
  uploadMomentCiphertext,
  uploadMomentReportCiphertext,
  withdrawParticipantBlock,
} from "./moments";
import { getReactionChanges, recordPawReaction } from "./reactions";
import {
  APNS_DRAIN_CRON,
  deleteAdditivePushSubscription,
  deleteCurrentPushSubscription,
  drainNotificationOutbox,
  putAdditivePushSubscription,
  putCurrentPushSubscription,
  scheduleNotificationDrain,
} from "./push";
import {
  FAMILY_PHOTO_MAINTENANCE_CRON,
  LEGACY_CLEANUP_CRON,
  MOMENT_CLEANUP_CRON,
  runLegacyScheduledCleanup,
} from "./scheduled";
import {
  commitGeneration,
  downloadManifest,
  downloadMedia,
  getCurrent,
  getGeneration,
  getSources,
  prepareGeneration,
  registerDescriptors,
  reserveGeneration,
  uploadManifest,
  uploadMedia,
} from "./sharing";
import { getWindowName, putWindowName } from "./window-name";
import { familyRecords, runFamilyRecordCleanup } from "./family-records";
import { groupAPI } from './group-api';
import { familyNotebookAPI } from './family-notebook-api';
import { familyPhotoReportReplies, familyPhotoReportRepliesPath } from './family-photo-report-replies';
import { runGroupRelayCleanup } from './group-cleanup';
import { runGroupReportCleanup } from './group-report-cleanup';
import { isGroupReportPath } from './group-reports';
import { groupReportRepliesPath,groupReplyPath } from './group-moderation-replies';
import { groupReportingAvailabilityPath } from './group-reporting-availability';
import { drainGroupAdmissionNotifications } from './group-admission-push';
import { drainGroupNotifications } from './group-push';
import { ownerTrialFamilyPushEnvironment, ownerTrialRequest } from './owner-two-device-trial';
import { cleanupExpiredGroupRecovery } from './group-recovery-expiry';
import { monitorReportDeadlines, withReportDeadlineHeartbeat } from './report-deadline-monitor';

export async function route(request: Request, env: Env, ctx?: ExecutionContext): Promise<Response> {
  beginReadDiagnostic(request);
  try {
    const response = await routeInternal(request, env, ctx);
    finishReadDiagnostic(request);
    return response;
  } catch (error) {
    finishReadDiagnostic(request, error);
    throw error;
  }
}

async function routeInternal(
  request: Request,
  env: Env,
  ctx?: ExecutionContext,
): Promise<Response> {
  const url = new URL(request.url);
  rejectQuery(url);
  const { pathname } = url;
  const scoped = await ownerTrialRequest(request, env);
  if (scoped instanceof Response) return scoped;
  if (scoped) env = scoped;
  if(pathname.startsWith('/v3/group-')||pathname.startsWith('/v3/family-notebooks'))env=scopeIdentityCheck(env);
  if(isIdentityDeletionPath(pathname)){
    try {return await identityDeletionAPI(request,env,ctx);}
    catch(error){if(error instanceof ApiError)throw error;throw new ApiError(503,'deletion_recovery_required','Group data is temporarily unavailable.');}
  }
  if(pathname.startsWith('/v3/group-'))
    return protectedGroupRead(env,()=>dispatch(request,env,ctx));
  return dispatch(request,env,ctx);
}
async function dispatch(request:Request,env:Env,ctx?:ExecutionContext):Promise<Response>{
  const url=new URL(request.url),pathname=url.pathname;
  let runtimeGatePromise: ReturnType<typeof loadRuntimeGate> | undefined;
  let billingRuntimeGatePromise:
    | ReturnType<typeof loadBillingRuntimeGate>
    | undefined;
  const runtimeGate = (): ReturnType<typeof loadRuntimeGate> => {
    runtimeGatePromise ??= loadRuntimeGate(env);
    return runtimeGatePromise;
  };
  const billingRuntimeGate = (): ReturnType<typeof loadBillingRuntimeGate> => {
    billingRuntimeGatePromise ??= loadBillingRuntimeGate(env);
    return billingRuntimeGatePromise;
  };

  if (pathname === familyPhotoReportRepliesPath) {
    return familyPhotoReportReplies(request, env);
  }

  // A separate opt-in is required even when lower family/payer pilot gates
  // are open. Absent/NO retains the previous unreachable public surface.
  if ((pathname === '/v3/family-notebooks' || pathname.startsWith('/v3/family-notebooks/'))
      && env.FAMILY_NOTEBOOK_API_RUNTIME_ENABLED === 'YES') {
    readStage(request, 'retention_guard');
    await requireBillingRetentionSnapshot(env);
    // Neither closed switch may consult family data. Preserve the separate
    // billing guard above, then guard every reachable family data handler.
    if(env.FAMILY_NOTEBOOK_PAYER_RUNTIME_ENABLED!=='YES')
      throw new ApiError(503,'family_notebook_disabled','Family notebooks are unavailable.');
    return protectedGroupRead(env,()=>familyNotebookAPI(request, env));
  }

  if (pathname === '/v3/group-identities' || pathname.startsWith('/v3/group-identities/')
      || pathname.startsWith('/v3/group-recovery/')
      || pathname === '/v3/group-windows' || pathname.startsWith('/v3/group-windows/')) {
    // Reporting is independent of media reception and creator Plus. Only this
    // narrow router can authenticate a revoked device's scoped report grant.
    if (isGroupReportPath(pathname) || groupReplyPath.test(pathname) || pathname===groupReportRepliesPath
        || pathname===groupReportingAvailabilityPath) return groupAPI(request, env);
    if (env.GROUP_RUNTIME_ENABLED !== 'YES' || !momentRuntimeEnabled(env) || !mediaGateOpen(await runtimeGate())) {
      throw new ApiError(503, 'group_runtime_disabled', 'Group windows are unavailable.');
    }
    await requireBillingRetentionSnapshot(env);
    return groupAPI(request, env);
  }

  if (pathname === "/v2/family-records" || pathname.startsWith("/v2/family-records/")) {
    if (env.FAMILY_RECORD_RUNTIME_ENABLED !== "YES" || !momentRuntimeEnabled(env)
        || !mediaGateOpen(await runtimeGate())) {
      throw new ApiError(503, "family_record_runtime_disabled", "Family records are unavailable.");
    }
    const match = pathname.match(/^\/v2\/family-records(?:\/([^/]+)(\/photo)?)?$/u);
    if (!match) throw new ApiError(404, "not_found", "Record not found.");
    await requireBillingRetentionSnapshot(env);
    return familyRecords(request, env, match[1], match[2] !== undefined);
  }

  if (request.method === "GET" && pathname === "/health") {
    const snapshot = await runtimeGate();
    const billingSnapshot = await billingRuntimeGate();
    if (snapshot === null || billingSnapshot === null) {
      throw new ApiError(
        503,
        "runtime_gate_unavailable",
        "Runtime control is unavailable.",
      );
    }
    const headers = effectiveRuntimeGateHeaders(env, snapshot);
    effectiveBillingRuntimeGateHeaders(env, billingSnapshot).forEach(
      (value, name) => headers.set(name, value),
    );
    return jsonResponse({ status: "ok", protocolVersion: 1 }, 200, headers);
  }
  if (
    pathname.startsWith("/v1/billing/window-sponsorships/") &&
    (!billingWindowSponsorshipRuntimeEnabled(env) ||
      (request.method === "PUT" &&
        !billingEffectiveEntitlementRuntimeEnabled(env)))
  )
    throw new ApiError(
      503,
      "billing_runtime_disabled",
      "Billing is temporarily unavailable.",
    );
  if (
    pathname === "/v1/window-sponsorship" &&
    (!billingWindowSponsorshipRuntimeEnabled(env) ||
      (request.method === "GET" &&
        !billingEffectiveEntitlementRuntimeEnabled(env)))
  ) {
    throw new ApiError(
      503,
      "billing_runtime_disabled",
      "Billing is temporarily unavailable.",
    );
  }
  if (
    pathname === "/v1/billing/accounts/recover" &&
    !billingAccountRecoveryRuntimeEnabled(env)
  )
    throw new ApiError(
      503,
      "billing_runtime_disabled",
      "Billing is temporarily unavailable.",
    );
  if (
    pathname === "/v1/billing/accounts" &&
    !billingAccountBootstrapRuntimeEnabled(env)
  )
    throw new ApiError(
      503,
      "billing_runtime_disabled",
      "Billing is temporarily unavailable.",
    );
  if (
    pathname === "/v1/billing/transactions" &&
    !billingTransactionIngestionRuntimeEnabled(env)
  )
    throw new ApiError(
      503,
      "billing_runtime_disabled",
      "Billing is temporarily unavailable.",
    );
  if (
    pathname === "/v1/billing/entitlement" &&
    !billingEffectiveEntitlementRuntimeEnabled(env)
  )
    throw new ApiError(
      503,
      "billing_runtime_disabled",
      "Billing is temporarily unavailable.",
    );
  if (
    pathname === "/v1/billing/apple-notifications" &&
    !billingAppleNotificationRuntimeEnabled(env)
  )
    throw new ApiError(
      503,
      "billing_runtime_disabled",
      "Billing is temporarily unavailable.",
    );
  readStage(request, 'retention_guard');
  if(!pathname.startsWith('/v1/billing/transaction-deletion-requests/')) await requireBillingRetentionSnapshot(env);
  if(request.method==='POST' && pathname==='/v1/billing/transaction-deletion-requests') return requestBillingTransactionDeletion(request,env);
  const deletionStatus=pathname.match(/^\/v1\/billing\/transaction-deletion-requests\/([^/]+)\/status$/u);
  if(request.method==='GET' && deletionStatus) return billingTransactionDeletionStatus(request,env,deletionStatus[1]!);
  if (request.method === "POST" && pathname === "/v1/billing/accounts") {
    return createBillingAccount(request, env);
  }
  if (
    request.method === "POST" &&
    pathname === "/v1/billing/accounts/recover"
  ) {
    return recoverBillingAccount(request, env);
  }
  const sponsorshipMatch = pathname.match(
    /^\/v1\/billing\/window-sponsorships\/([^/]+)$/u,
  );
  const supportRequestMatch = pathname.match(/^\/v1\/window-support-requests(?:\/([0-9a-f-]{36})(?:\/(approve|commit))?)?$/u);
  if (supportRequestMatch) return windowSupportRequests(request, env, supportRequestMatch[1], supportRequestMatch[2]);
  if (
    (request.method === "PUT" || request.method === "DELETE") &&
    sponsorshipMatch?.[1] !== undefined
  ) {
    return changeWindowSponsorship(request, env, sponsorshipMatch[1]);
  }
  if (request.method === "GET" && pathname === "/v1/window-sponsorship") {
    return getWindowSponsorshipGrant(request, env);
  }
  if (request.method === "DELETE" && pathname === "/v1/window-sponsorship") {
    return detachWindowSponsorshipAsOwner(request, env);
  }
  if (request.method === "POST" && pathname === "/v1/billing/transactions") {
    return recordBillingTransaction(request, env);
  }
  if (request.method === "GET" && pathname === "/v1/billing/entitlement") {
    return getBillingEntitlement(request, env);
  }
  if (
    request.method === "POST" &&
    pathname === "/v1/billing/apple-notifications"
  ) {
    return ingestAppleBillingNotification(request, env);
  }
  if (pathname === "/v1/sharing" || pathname.startsWith("/v1/sharing/")) {
    if (!legacySharingRuntimeEnabled(env)) {
      throw new ApiError(
        503,
        "legacy_sharing_runtime_disabled",
        "Legacy daily sharing is unavailable.",
      );
    }
  }
  // Close old admission independently of current billing, v3 and the
  // completion or revocation of old pairings already in progress.
  if (env.LEGACY_PAIRING_ADMISSION_ENABLED === "NO" && request.method === "POST" &&
      (pathname === "/v1/spaces" || /^\/v1\/invitations\/[^/]+\/(?:challenges|enrollments)$/u.test(pathname))) {
    throw new ApiError(503, "legacy_pairing_admission_disabled", "Legacy pairing admission is unavailable.");
  }
  if (request.method === "POST" && pathname === "/v1/spaces") {
    return createSpace(request, env);
  }

  const challengeMatch = pathname.match(
    /^\/v1\/invitations\/([^/]+)\/challenges$/u,
  );
  if (request.method === "POST" && challengeMatch?.[1] !== undefined) {
    return createChallenge(request, env, challengeMatch[1]);
  }
  const enrollmentMatch = pathname.match(
    /^\/v1\/invitations\/([^/]+)\/enrollments$/u,
  );
  if (request.method === "POST" && enrollmentMatch?.[1] !== undefined) {
    return redeemInvitation(request, env, enrollmentMatch[1]);
  }
  if (request.method === "GET" && pathname === "/v1/pairing/pending") {
    return getPending(request, env);
  }
  if (request.method === "GET" && pathname === "/v1/pairing/status") {
    return getStatus(request, env);
  }
  const approveMatch = pathname.match(
    /^\/v1\/pairing\/enrollments\/([^/]+)\/approve$/u,
  );
  if (request.method === "POST" && approveMatch?.[1] !== undefined) {
    return approveEnrollment(request, env, approveMatch[1]);
  }
  const completeMatch = pathname.match(
    /^\/v1\/pairing\/enrollments\/([^/]+)\/complete$/u,
  );
  if (request.method === "POST" && completeMatch?.[1] !== undefined) {
    return completeEnrollment(request, env, completeMatch[1]);
  }
  const cancelMatch = pathname.match(
    /^\/v1\/pairing\/enrollments\/([^/]+)\/cancel$/u,
  );
  if (request.method === "POST" && cancelMatch?.[1] !== undefined) {
    return cancelEnrollment(request, env, cancelMatch[1]);
  }
  if (request.method === "POST" && pathname === "/v1/pairing/revoke") {
    return revokeSpace(request, env);
  }
  if (request.method === "POST" && pathname === "/v2/device-recoveries") {
    return createDeviceRecovery(request, env);
  }
  if (
    request.method === "GET" &&
    pathname === "/v2/device-recoveries/pending"
  ) {
    return getPendingDeviceRecoveries(request, env);
  }
  const recoveryDescriptorMatch = pathname.match(
    /^\/v2\/device-recoveries\/([^/]+)\/descriptor$/u,
  );
  if (request.method === "GET" && recoveryDescriptorMatch?.[1] !== undefined) {
    return getDeviceRecoveryDescriptor(
      request,
      env,
      recoveryDescriptorMatch[1],
    );
  }
  const recoveryClaimMatch = pathname.match(
    /^\/v2\/device-recoveries\/([^/]+)\/claim$/u,
  );
  if (request.method === "POST" && recoveryClaimMatch?.[1] !== undefined) {
    return claimDeviceRecovery(request, env, recoveryClaimMatch[1]);
  }
  const recoveryApproveMatch = pathname.match(
    /^\/v2\/device-recoveries\/([^/]+)\/approve$/u,
  );
  if (request.method === "POST" && recoveryApproveMatch?.[1] !== undefined) {
    return approveDeviceRecovery(request, env, recoveryApproveMatch[1]);
  }
  const recoveryStatusMatch = pathname.match(
    /^\/v2\/device-recoveries\/([^/]+)\/status$/u,
  );
  if (request.method === "GET" && recoveryStatusMatch?.[1] !== undefined) {
    return getDeviceRecoveryStatus(request, env, recoveryStatusMatch[1]);
  }
  const recoverySponsorStatusMatch = pathname.match(
    /^\/v2\/device-recoveries\/([^/]+)\/sponsor-status$/u,
  );
  if (
    request.method === "GET" &&
    recoverySponsorStatusMatch?.[1] !== undefined
  ) {
    return getSponsorDeviceRecoveryStatus(
      request,
      env,
      recoverySponsorStatusMatch[1],
    );
  }
  const recoveryCompleteMatch = pathname.match(
    /^\/v2\/device-recoveries\/([^/]+)\/complete$/u,
  );
  if (request.method === "POST" && recoveryCompleteMatch?.[1] !== undefined) {
    return completeDeviceRecovery(request, env, recoveryCompleteMatch[1]);
  }
  const pawReactionMatch = pathname.match(
    /^\/v2\/moments\/([^/]+)\/reactions$/u,
  );
  if (
    (pawReactionMatch?.[1] !== undefined ||
      pathname === "/v2/reactions/changes" ||
      pathname.startsWith("/v2/reactions/changes/")) &&
    (!reactionRuntimeEnabled(env) || !mediaGateOpen(await runtimeGate()))
  ) {
    throw new ApiError(
      503,
      "reaction_runtime_disabled",
      "Photo reactions are temporarily unavailable.",
    );
  }
  if (
    (pathname === "/v2/moments" || pathname.startsWith("/v2/moments/")) &&
    pawReactionMatch?.[1] === undefined
  ) {
    if (!momentRuntimeEnabled(env) || !mediaGateOpen(await runtimeGate())) {
      throw new ApiError(
        503,
        "moment_runtime_disabled",
        "Moment sharing is temporarily unavailable.",
      );
    }
  }
  if (request.method === "POST" && pathname === "/v2/moments/reservations") {
    return reserveMoment(request, env);
  }
  if (pathname === "/v2/push-subscriptions/current") {
    if (request.method === "PUT") {
      const response = await putCurrentPushSubscription(request, env);
      if (response.ok && ctx !== undefined) scheduleNotificationDrain(env, ctx);
      return response;
    }
    if (request.method === "DELETE") {
      return deleteCurrentPushSubscription(request, env);
    }
  }
  if (pathname === "/v3/push-subscriptions/current") {
    if (request.method === "PUT") {
      const response = await putAdditivePushSubscription(request, env);
      if (response.ok && ctx !== undefined) scheduleNotificationDrain(env, ctx);
      return response;
    }
    if (request.method === "DELETE") {
      return deleteAdditivePushSubscription(request, env);
    }
  }
  if (
    pathname === "/v2/window-name" &&
    (!windowNameRuntimeEnabled(env) || !mediaGateOpen(await runtimeGate()))
  ) {
    throw new ApiError(
      503,
      "window_name_runtime_disabled",
      "Private window name sync is temporarily unavailable.",
    );
  }
  if (request.method === "GET" && pathname === "/v2/window-name") {
    return getWindowName(request, env);
  }
  if (request.method === "PUT" && pathname === "/v2/window-name") {
    return putWindowName(request, env);
  }
  if (request.method === "GET" && pathname === "/v2/moments/changes") {
    return getMomentChanges(request, env);
  }
  if (request.method === "GET" && pathname === "/v2/reactions/changes") {
    return getReactionChanges(request, env);
  }
  const reactionChangesMatch = pathname.match(
    /^\/v2\/reactions\/changes\/([^/]+)$/u,
  );
  if (request.method === "GET" && reactionChangesMatch?.[1] !== undefined) {
    return getReactionChanges(request, env, reactionChangesMatch[1]);
  }
  const momentChangesMatch = pathname.match(
    /^\/v2\/moments\/changes\/([^/]+)$/u,
  );
  if (request.method === "GET" && momentChangesMatch?.[1] !== undefined) {
    return getMomentChanges(request, env, momentChangesMatch[1]);
  }
  const momentCiphertextMatch = pathname.match(
    /^\/v2\/moments\/([^/]+)\/ciphertext$/u,
  );
  if (request.method === "PUT" && momentCiphertextMatch?.[1] !== undefined) {
    return uploadMomentCiphertext(request, env, momentCiphertextMatch[1]);
  }
  if (request.method === "GET" && momentCiphertextMatch?.[1] !== undefined) {
    return downloadMomentCiphertext(request, env, momentCiphertextMatch[1]);
  }
  const momentCommitMatch = pathname.match(/^\/v2\/moments\/([^/]+)\/commit$/u);
  if (request.method === "POST" && momentCommitMatch?.[1] !== undefined) {
    const response = await commitMoment(
      request,
      env,
      momentCommitMatch[1],
      apnsRuntimeEnabled(env) && apnsGateOpen(await runtimeGate()),
    );
    if (response.ok && ctx !== undefined) scheduleNotificationDrain(env, ctx);
    return response;
  }
  const momentAckMatch = pathname.match(/^\/v2\/moments\/([^/]+)\/ack$/u);
  if (request.method === "POST" && momentAckMatch?.[1] !== undefined) {
    return acknowledgeMoment(request, env, momentAckMatch[1]);
  }
  if (request.method === "POST" && pawReactionMatch?.[1] !== undefined) {
    const response = await recordPawReaction(
      request,
      env,
      pawReactionMatch[1],
      apnsRuntimeEnabled(env) && apnsGateOpen(await runtimeGate()),
    );
    if (response.ok && ctx !== undefined) scheduleNotificationDrain(env, ctx);
    return response;
  }
  const participantBlockMatch = pathname.match(
    /^\/v2\/participants\/([^/]+)\/block$/u,
  );
  if (request.method === "POST" && participantBlockMatch?.[1] !== undefined) {
    return blockParticipant(request, env, participantBlockMatch[1]);
  }
  const blockWithdrawalMatch = pathname.match(/^\/v2\/blocks\/([^/]+)\/withdraw$/u);
  if (request.method === "POST" && blockWithdrawalMatch?.[1] !== undefined) {
    return withdrawParticipantBlock(request, env, blockWithdrawalMatch[1]);
  }
  if (request.method === "POST" && pathname === "/v2/reports/reservations") {
    return reserveMomentReport(request, env);
  }
  if (request.method === 'GET' && pathname === '/v2/reports/responses') {
    return getMomentReportResponses(request, env);
  }
  const reportResponsesMatch=pathname.match(/^\/v2\/reports\/responses\/([^/]+)$/u);
  if (request.method === 'GET' && reportResponsesMatch?.[1] !== undefined) {
    return getMomentReportResponses(request, env, reportResponsesMatch[1]);
  }
  const reportCiphertextMatch = pathname.match(
    /^\/v2\/reports\/([^/]+)\/ciphertext$/u,
  );
  if (request.method === "PUT" && reportCiphertextMatch?.[1] !== undefined) {
    return uploadMomentReportCiphertext(request, env, reportCiphertextMatch[1]);
  }
  const reportCommitMatch = pathname.match(/^\/v2\/reports\/([^/]+)\/commit$/u);
  if (request.method === "POST" && reportCommitMatch?.[1] !== undefined) {
    return commitMomentReport(request, env, reportCommitMatch[1]);
  }
  if (
    request.method === "POST" &&
    pathname === "/v1/sharing/generations/reserve"
  ) {
    return reserveGeneration(request, env);
  }
  const descriptorMatch = pathname.match(
    /^\/v1\/sharing\/generations\/([^/]+)\/descriptors$/u,
  );
  if (request.method === "POST" && descriptorMatch?.[1] !== undefined) {
    return registerDescriptors(request, env, descriptorMatch[1]);
  }
  const mediaMatch = pathname.match(
    /^\/v1\/sharing\/generations\/([^/]+)\/media\/([^/]+)$/u,
  );
  if (
    request.method === "PUT" &&
    mediaMatch?.[1] !== undefined &&
    mediaMatch[2] !== undefined
  ) {
    return uploadMedia(request, env, mediaMatch[1], mediaMatch[2]);
  }
  const prepareMatch = pathname.match(
    /^\/v1\/sharing\/generations\/([^/]+)\/prepare$/u,
  );
  if (request.method === "POST" && prepareMatch?.[1] !== undefined) {
    return prepareGeneration(request, env, prepareMatch[1]);
  }
  const manifestUploadMatch = pathname.match(
    /^\/v1\/sharing\/generations\/([^/]+)\/prepares\/([^/]+)\/manifest$/u,
  );
  if (
    request.method === "PUT" &&
    manifestUploadMatch?.[1] !== undefined &&
    manifestUploadMatch[2] !== undefined
  ) {
    return uploadManifest(
      request,
      env,
      manifestUploadMatch[1],
      manifestUploadMatch[2],
    );
  }
  const commitMatch = pathname.match(
    /^\/v1\/sharing\/generations\/([^/]+)\/commit$/u,
  );
  if (request.method === "POST" && commitMatch?.[1] !== undefined) {
    return commitGeneration(request, env, commitMatch[1]);
  }
  if (request.method === "GET" && pathname === "/v1/sharing/sources") {
    return getSources(request, env);
  }
  const currentMatch = pathname.match(
    /^\/v1\/sharing\/sources\/([^/]+)\/current$/u,
  );
  if (request.method === "GET" && currentMatch?.[1] !== undefined) {
    return getCurrent(request, env, currentMatch[1]);
  }
  const manifestDownloadMatch = pathname.match(
    /^\/v1\/sharing\/generations\/([^/]+)\/manifest$/u,
  );
  if (request.method === "GET" && manifestDownloadMatch?.[1] !== undefined) {
    return downloadManifest(request, env, manifestDownloadMatch[1]);
  }
  if (
    request.method === "GET" &&
    mediaMatch?.[1] !== undefined &&
    mediaMatch[2] !== undefined
  ) {
    return downloadMedia(request, env, mediaMatch[1], mediaMatch[2]);
  }
  const generationMatch = pathname.match(
    /^\/v1\/sharing\/generations\/([^/]+)$/u,
  );
  if (request.method === "GET" && generationMatch?.[1] !== undefined) {
    return getGeneration(request, env, generationMatch[1]);
  }
  throw new ApiError(404, "not_found", "The endpoint was not found.");
}

function productionIntakeClosed(env: Env): boolean {
  return env.ENVIRONMENT === "production" && env.INTAKE_ENABLED !== "YES";
}

function scheduleFamilyPhotoMaintenance(env: Env, ctx: ExecutionContext): void {
  // Keep each cleanup eligible even if another job fails or report intake is closed.
  ctx.waitUntil(protectedGroupRead(env, () => withReportDeadlineHeartbeat(env, 'family',
    () => advanceFamilyPhotoReportDeadlines(env.DB, env.GROUP_MODERATION_RUNTIME_ENABLED === 'YES'))));
  ctx.waitUntil(cleanupFamilyPhotoReportEvidence(env));
  ctx.waitUntil(cleanupFamilyRepresentativePhotos(env));
}

export default {
  async fetch(request, env, ctx): Promise<Response> {
    if (productionIntakeClosed(env)) {
      return new Response(null, { status: 503, headers: { "Cache-Control": "no-store" } });
    }
    const upgrade = clientUpgradeResponse(request, env);
    if (upgrade) return upgrade;
    try {
      return await route(request, env, ctx);
    } catch (error) {
      const failure = errorResponse(error);
      if (error instanceof ApiError && ['daily_limit', 'report_daily_quota_exceeded'].includes(error.code)
          && new URL(request.url).pathname.startsWith('/v3/')) {
        try {
          const path = new URL(request.url).pathname;
          const photo = path.endsWith('/moments/reserve') || path.endsWith('/commit');
          const end = await quotaResetAt(env, Math.floor(Date.now() / 1000), photo);
          if (photo) failure.headers.set('X-Window-Photos-Left', '0');
          failure.headers.set('X-Window-Reset-At', String(end));
        } catch { /* Legacy policy unavailable: keep the original quota refusal. */ }
      }
      return failure;
    }
  },
  async scheduled(controller, env, ctx): Promise<void> {
    if (productionIntakeClosed(env)) return;
    if (controller.cron === FAMILY_PHOTO_MAINTENANCE_CRON) {
      if (env.ENVIRONMENT !== 'production') return;
      scheduleFamilyPhotoMaintenance(env, ctx);
      // 11/25: production has no five-minute legacy trigger (it would also run
      // the legacy share cleanup and R2 deletes). Billing reconciliation rides
      // this production-only five-minute trigger instead; without it Apple's
      // renewals stayed queued and every monthly Plus read as expired.
      scheduleBillingRecovery(env, ctx);
      if (env.GROUP_REPORT_RUNTIME_ENABLED === 'YES' && env.GROUP_MODERATION_RUNTIME_ENABLED === 'YES'
          && reportIngestionRuntimeEnabled(env)) {
        const open = loadRuntimeGate(env).then(reportIngestionGateOpen);
        ctx.waitUntil(open.then(enabled => enabled ? protectedGroupRead(env,
          () => withReportDeadlineHeartbeat(env, 'group', () => runGroupReportOperations(env))) : undefined));
        ctx.waitUntil(open.then(enabled => enabled ? runGroupReportCleanup(env) : undefined));
      }
      return;
    }
    // Independent cleanup keeps its existing deadline even when billing recovery is unavailable.
    if(env.BILLING_TRANSACTION_RETENTION_REQUIRED==='YES') ctx.waitUntil(runBillingTransactionDeletion(env).then(async()=>{
      if(controller.cron===LEGACY_CLEANUP_CRON) await scheduleBillingTransactionRetention(env);
    }));
    if (controller.cron === MOMENT_CLEANUP_CRON) {
      // Independent promises: an operations/mail failure must never postpone
      // the ordinary seven-day evidence cleanup.
      ctx.waitUntil(advanceIdentityDeletion(env));
      // Staging retains its existing schedule. Production uses the dedicated trigger.
      if (env.ENVIRONMENT !== 'production') {
        ctx.waitUntil(protectedGroupRead(env, () => withReportDeadlineHeartbeat(env, 'group', () => runGroupReportOperations(env))));
        scheduleFamilyPhotoMaintenance(env, ctx);
      }
      ctx.waitUntil(runMomentCleanup(env));
      // Withdrawals remain cleanup-eligible even when the pilot gate is off.
      ctx.waitUntil(runFamilyRecordCleanup(env));
      ctx.waitUntil(cleanupDissolvedFamilyRosters(env));
      ctx.waitUntil(env.DB.prepare('DELETE FROM family_notebook_daily_usage WHERE day<unixepoch()/86400-3').run());
      ctx.waitUntil(runGroupRelayCleanup(env));
    } else if (controller.cron === APNS_DRAIN_CRON) {
      if (env.REPORT_DEADLINE_MONITOR_ENABLED === 'YES') ctx.waitUntil((async () => {
        const groupExpected = env.GROUP_REPORT_RUNTIME_ENABLED === 'YES' && reportIngestionRuntimeEnabled(env)
          && reportIngestionGateOpen(await loadRuntimeGate(env));
        await monitorReportDeadlines(env, groupExpected);
      })());
      if(env.GROUP_RECOVERY_CATALOG_ENABLED==='YES')ctx.waitUntil(cleanupExpiredGroupRecovery(env.DB,Math.floor(Date.now()/1000)));
      if(deletionRequired(env))ctx.waitUntil(env.DB.prepare('SELECT 1 FROM group_identity_deletion_acceptance LIMIT 1').first()
        .then(pending=>pending?advanceIdentityDeletion(env):undefined));
      ctx.waitUntil(env.GROUP_REPORT_EMAIL_ENABLED==='YES'
        ? protectedGroupRead(env,()=>drainGroupReportMail(env)) : drainGroupReportMail(env));
      ctx.waitUntil(env.GROUP_REPORT_EMAIL_ENABLED==='YES'
        ? protectedGroupRead(env,()=>drainFamilyPhotoReportMail(env)) : drainFamilyPhotoReportMail(env));
      ctx.waitUntil(drainNotificationOutbox(env));
      if(env.FAMILY_NOTEBOOK_APNS_RUNTIME_ENABLED === 'YES') ctx.waitUntil(protectedGroupRead(env,async()=>{ await cleanupExpiredFamilyPush(env,Math.floor(Date.now()/1000));return drainFamilyNotifications(env); }));
      else if (env.ENVIRONMENT === 'staging' && env.OWNER_TWO_DEVICE_TRIAL) {
        ctx.waitUntil(protectedGroupRead(env, async () => {
          const scoped = await ownerTrialFamilyPushEnvironment(env);
          if (scoped) await drainFamilyNotifications(scoped);
        }));
      }
      if(env.GROUP_APNS_RUNTIME_ENABLED === 'YES') ctx.waitUntil(protectedGroupRead(env,()=>Promise.all([drainGroupNotifications(env),drainGroupAdmissionNotifications(env)])));
    } else if (controller.cron === LEGACY_CLEANUP_CRON) {
      ctx.waitUntil(runLegacyScheduledCleanup(env));
      scheduleBillingRecovery(env, ctx);
    }
  },
} satisfies ExportedHandler<Env>;

/// Apple notification history recovery and subscription reconciliation. Run
/// from exactly one five-minute trigger per environment: the legacy trigger
/// outside production, the family maintenance trigger in production.
function scheduleBillingRecovery(env: Env, ctx: ExecutionContext): void {
  if (billingAppleNotificationHistoryRecoveryRuntimeEnabled(env)) {
    ctx.waitUntil(requireBillingRetentionSnapshot(env).then(()=>runAppleNotificationHistoryRecovery(env)));
  }
  if (billingSubscriptionReconciliationRuntimeEnabled(env)) {
    ctx.waitUntil(requireBillingRetentionSnapshot(env).then(()=>runBillingSubscriptionReconciliation(env)));
  }
}
