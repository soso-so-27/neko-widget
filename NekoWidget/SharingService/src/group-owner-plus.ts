import { authenticateBillingSignedRequest } from './billing-auth';
import { billingEffectiveEntitlementRuntimeEnabled,billingStoreEnvironmentAccepted,type Env } from './env';
import { ApiError,jsonResponse } from './errors';
import { groupMutationStatement,groupAuthorizationStatements,type GroupActor } from './group-auth';
import { exactKeys,uuidField,type JsonRecord } from './validation';

export interface GroupDeliveryPolicy {
  deliveryStatus:'active'|'paused';
  deliveryReason:'owner_plus'|'owner_plus_required';
  ownerParticipantId:string;
  /// Only while the first-photo gate is ON, the owner has no Plus and their
  /// first photo is unused. Any member may deliver it (migration 0102).
  /// Older clients ignore it and see a paused window.
  firstPhoto?:'available';
}
// Apple introductory-offer transactions qualify through the same verified
// subscription authority. No local day counter, room-age trial or extra grace.
// An absent/misconfigured upper gate is NOT paid access.
// 12/26: with GROUP_FIRST_PHOTO_RUNTIME_ENABLED, a person's one window can be
// made without Plus and its first photo is delivered once someone else has
// joined (migration 0101), whoever in the window sends it (0102, 12/28).
// That is a count of one per owner, not a period.
export function groupFirstPhotoEnabled(env:Env):boolean { return env.GROUP_FIRST_PHOTO_RUNTIME_ENABLED==='YES'; }
function storeEnvironment(env:Env):'Production'|'Sandbox'|null {
  if(!billingEffectiveEntitlementRuntimeEnabled(env))return null;
  if(billingStoreEnvironmentAccepted(env,'Production'))return 'Production';
  if(env.BILLING_STORE_ENVIRONMENT==='Sandbox' && ['local','staging'].includes(env.ENVIRONMENT)
    && billingStoreEnvironmentAccepted(env,'Sandbox'))return 'Sandbox';
  return null;
}
function storePolicy(env:Env) {
  const environment=storeEnvironment(env);
  return {environment,acceptSandbox:environment==='Production' && billingStoreEnvironmentAccepted(env,'Sandbox') ? 1 : 0};
}
export function groupCreationPolicyStatements(env:Env,windowId:string,personId:string,operationId:string):D1PreparedStatement[] {
  const policy=storePolicy(env);
  const table=groupFirstPhotoEnabled(env)?'group_creation_first_window_checks':'group_creation_environment_checks';
  return [env.DB.prepare(`INSERT INTO ${table}
      (id,space_id,owner_person_id,store_environment,accept_sandbox_in_production) VALUES (?,?,?,?,?)`)
      .bind(operationId,windowId,personId,policy.environment,policy.acceptSandbox),
    env.DB.prepare(`DELETE FROM ${table} WHERE id=?`).bind(operationId)];
}
/// `commit` names the photo being delivered and who delivers it. With the
/// first-photo gate ON, that check also records the first photo on the
/// window's owner.
export function groupDeliveryPolicyStatements(env:Env,windowId:string,
  commit?:{personId:string;momentId:string;now:number}):D1PreparedStatement[] {
  const id=crypto.randomUUID(),policy=storePolicy(env);
  if(commit && groupFirstPhotoEnabled(env)) return [env.DB.prepare(`INSERT INTO group_delivery_first_photo_checks
      (id,space_id,actor_person_id,moment_id,checked_at,store_environment,accept_sandbox_in_production) VALUES (?,?,?,?,?,?,?)`)
      .bind(id,windowId,commit.personId,commit.momentId,commit.now,policy.environment,policy.acceptSandbox),
    env.DB.prepare('DELETE FROM group_delivery_first_photo_checks WHERE id=?').bind(id)];
  return [env.DB.prepare(`INSERT INTO group_delivery_environment_checks
      (id,space_id,store_environment,accept_sandbox_in_production) VALUES (?,?,?,?)`)
      .bind(id,windowId,policy.environment,policy.acceptSandbox),
    env.DB.prepare('DELETE FROM group_delivery_environment_checks WHERE id=?').bind(id)];
}
export async function groupDeliveryPolicies(env:Env,windowIds:readonly string[]):Promise<Map<string,GroupDeliveryPolicy>> {
  if(windowIds.length===0)return new Map();
  const policy=storePolicy(env),first=groupFirstPhotoEnabled(env);
  const rows=await env.DB.prepare(`SELECT w.space_id,w.owner_participant_id,
      ${first?'(CASE WHEN EXISTS (SELECT 1 FROM group_first_photo_uses u WHERE u.person_id=w.owner_person_id) THEN 0 ELSE 1 END)':'0'} AS first_unused,
      (CASE WHEN EXISTS (
        SELECT 1 FROM group_verified_plus_people p WHERE p.person_id=w.owner_person_id
          AND (p.environment=? OR (?=1 AND p.environment='Sandbox')))
        THEN 'owner_plus' ELSE 'owner_plus_required' END) AS reason
      FROM group_window_owner_policy w WHERE w.space_id IN (${windowIds.map(()=>'?').join(',')})`)
    .bind(policy.environment,policy.acceptSandbox,...windowIds).all<{space_id:string;owner_participant_id:string;first_unused:number;reason:GroupDeliveryPolicy['deliveryReason']}>();
  return new Map(rows.results.map(r=>[r.space_id,{deliveryStatus:r.reason==='owner_plus_required'?'paused':'active',
    deliveryReason:r.reason,ownerParticipantId:r.owner_participant_id,
    ...(r.reason==='owner_plus_required' && r.first_unused===1?{firstPhoto:'available' as const}:{})}]));
}

export async function connectGroupBilling(request:Request,env:Env,actor:GroupActor,bytes:Uint8Array,body:JsonRecord):Promise<Response> {
  exactKeys(body,['operationId','billingAccountId','personId','deviceId']);
  const operationId=uuidField(body,'operationId'),accountId=uuidField(body,'billingAccountId');
  if(body.personId!==actor.personId || body.deviceId!==actor.deviceId)
    throw new ApiError(401,'invalid_billing_authentication','Membership identity does not match.');
  // Billing control is separate from group control; connecting a key changes
  // no purchase, entitlement, Apple identity or transaction.
  if(!storeEnvironment(env))throw new ApiError(503,'billing_runtime_disabled','Membership verification is unavailable.');
  const gate=await env.DB.prepare('SELECT effective_entitlement_enabled FROM billing_runtime_gate WHERE singleton=1').first<{effective_entitlement_enabled:number}>();
  if(gate?.effective_entitlement_enabled!==1)throw new ApiError(503,'billing_runtime_disabled','Membership verification is unavailable.');
  const account=await authenticateBillingSignedRequest(request,env,bytes);
  if(account.billingAccountId!==accountId)throw new ApiError(401,'invalid_billing_authentication','Membership authentication failed.');
  const prior=await env.DB.prepare('SELECT request_hash,response_json FROM group_mutations WHERE actor_device_id=? AND operation_id=? AND expires_at>?')
    .bind(actor.deviceId,operationId,actor.now).first<{request_hash:string;response_json:string}>();
  if(prior && prior.request_hash!==actor.requestHash)throw new ApiError(409,'idempotency_conflict','The operation has different content.');
  const existing=await env.DB.prepare('SELECT person_id,billing_account_id FROM group_billing_connections WHERE person_id=? OR billing_account_id=?')
    .bind(actor.personId,accountId).all<{person_id:string;billing_account_id:string}>();
  if(existing.results.some(r=>r.person_id===actor.personId && r.billing_account_id!==accountId))
    throw new ApiError(409,'billing_connection_conflict','This membership is already connected to another identity.');
  const current=existing.results.find(r=>r.billing_account_id===accountId);
  const recovery=await env.DB.prepare(`SELECT s.generation,
      EXISTS(SELECT 1 FROM group_billing_recovery_uses u WHERE u.billing_key_id=r.new_billing_key_id) AS consumed
    FROM billing_account_recovery_requests r
    JOIN billing_account_key_state s ON s.billing_account_id=r.billing_account_id
    JOIN billing_account_keys k ON k.id=r.new_billing_key_id AND k.billing_account_id=r.billing_account_id
    WHERE r.billing_account_id=? AND r.new_billing_key_id=? AND k.state='active'
      AND r.expected_generation+1=s.generation`)
    .bind(accountId,account.billingKeyId).first<{generation:number;consumed:number}>();
  const move=current?.person_id!==actor.personId && recovery?.consumed===0;
  if((current && current.person_id!==actor.personId && !move) || (!current && recovery?.consumed===1))
    throw new ApiError(409,'billing_connection_conflict','This membership is already connected to another identity.');
  const response=prior?JSON.parse(prior.response_json) as unknown:{operationId,personId:actor.personId,state:'connected',serverNow:actor.now};
  // Preserve the already-claimed group nonce; consume the billing nonce and
  // recheck BOTH active keys in the same transaction.
  // A move additionally consumes exactly this recovered active key/generation.
  // SQL repeats the proof check and rolls the complete move back on any race.
  const check=crypto.randomUUID();
  await env.DB.batch([...groupAuthorizationStatements(env,actor),
    env.DB.prepare('DELETE FROM billing_request_nonces WHERE billing_key_id=? AND expires_at<=?').bind(account.billingKeyId,account.now),
    env.DB.prepare('INSERT INTO billing_request_nonces VALUES (?,?,?,?)').bind(account.billingKeyId,account.nonce,account.now,account.now+601),
    ...(move ? [env.DB.prepare('INSERT INTO group_billing_recovery_commands VALUES (?,?,?,?,?,?,?)')
      .bind(check,actor.personId,actor.deviceId,accountId,account.billingKeyId,recovery!.generation,actor.now),
      env.DB.prepare('DELETE FROM group_billing_recovery_commands WHERE id=?').bind(check)] : [env.DB.prepare(`INSERT INTO group_billing_connections
      SELECT ?,?,?,?,? WHERE EXISTS (SELECT 1 FROM billing_account_keys WHERE id=? AND billing_account_id=? AND state='active')
      ON CONFLICT(person_id) DO NOTHING`).bind(actor.personId,accountId,actor.deviceId,account.billingKeyId,actor.now,account.billingKeyId,accountId)]),
    env.DB.prepare(`INSERT INTO group_billing_connection_checks VALUES (?,?,?,?)`).bind(check,actor.personId,accountId,account.billingKeyId),
    env.DB.prepare('DELETE FROM group_billing_connection_checks WHERE id=?').bind(check),
    ...(prior?[]:[groupMutationStatement(env,actor,operationId,response)])]);
  return jsonResponse(response);
}
