import { photoAlert,recipientLanguage } from './photo-notification';
import {groupPushRevocationStatements} from './group-push-revocation';
import { base64urlDecode,randomBase64url,sha256Base64url } from './encoding';
import { ApiError,jsonResponse } from './errors';
import type { Env } from './env';
import { groupMutationStatement,groupAuthorizationStatements,requireGroupMember,storedGroupMutation,type GroupActor } from './group-auth';
import { APNS_SUBSCRIPTION_TTL_SECONDS,decryptDeviceToken,encryptDeviceToken,parseProviderCredential,parseTokenKeyring,providerJWT,type APNsDrainSummary } from './push';
import { apnsGateOpen,loadRuntimeGate } from './runtime-gate';
import { exactKeys,stringField,uuidField,type JsonRecord } from './validation';
import { groupModerationPredicate } from './group-moderation';

function enabled(env:Env):boolean {
  return env.GROUP_APNS_RUNTIME_ENABLED==='YES' && env.GROUP_RUNTIME_ENABLED==='YES'
    && env.APNS_RUNTIME_ENABLED==='YES' && env.MOMENT_RUNTIME_ENABLED==='YES';
}
function gateCheck(env:Env,generation:number):D1PreparedStatement[] {
  const id=crypto.randomUUID();return [env.DB.prepare('INSERT INTO group_push_checks VALUES (?,?)').bind(id,generation),
    env.DB.prepare('DELETE FROM group_push_checks WHERE id=?').bind(id)];
}
export async function registerGroupPush(env:Env,actor:GroupActor,windowId:string,body:JsonRecord,remove=false,locale?:string):Promise<Response> {
  try { return await changeGroupPush(env,actor,windowId,body,remove,locale); }
  catch(error) {
    throw error;
  }
}
async function changeGroupPush(env:Env,actor:GroupActor,windowId:string,body:JsonRecord,remove:boolean,locale?:string):Promise<Response> {
  exactKeys(body,remove?['operationId']:['operationId','token','environment',...(Object.hasOwn(body,'language')?['language']:[])]);
  const language=recipientLanguage(body.language === undefined ? locale : body.language);
  const operationId=uuidField(body,'operationId');
  await requireGroupMember(env,actor,windowId);
  // Unregister remains available while push is OFF. It cannot send a push or
  // restore a revoked subscription; keep the generation tombstone on removal.
  const gate=await loadRuntimeGate(env);
  if(!remove && (!enabled(env) || !apnsGateOpen(gate)))throw new ApiError(503,'group_push_disabled','Group notifications are unavailable.');
  const previous=await storedGroupMutation(env,actor,operationId,{windowId});if(previous)return jsonResponse(previous);
  const receipt={operationId,windowId,notifications:!remove,serverNow:actor.now};
  const statements=[...groupAuthorizationStatements(env,actor,{windowId})];
  if(remove)statements.push(...groupPushRevocationStatements(env,windowId,{deviceId:actor.deviceId}));
  else {
    let credential,keyring,token:Uint8Array;
    try {
      credential=parseProviderCredential(env);keyring=parseTokenKeyring(env);
      token=base64urlDecode(stringField(body,'token'));
    } catch { throw new ApiError(400,'invalid_push_registration','The notification registration is invalid.'); }
    if(token.length<16 || token.length>256 || body.environment!==credential.environment)
      throw new ApiError(400,'invalid_push_registration','The notification registration is invalid.');
    const sealed=await encryptDeviceToken(token,actor.deviceId,credential,keyring);
    statements.push(...gateCheck(env,gate!.generation),
      env.DB.prepare(`UPDATE group_join_push_subscriptions SET expires_at=0,generation=generation+1,token_ciphertext='',token_nonce=''
        WHERE token_digest=? AND device_id<>? AND expires_at>0`).bind(sealed.digest,actor.deviceId),
      // A physical token cannot keep sending another identity's group alerts.
      // Only this group registry is touched; the legacy registry is unchanged.
      env.DB.prepare(`UPDATE group_push_subscriptions SET expires_at=0,generation=generation+1,token_ciphertext='',token_nonce=''
        WHERE token_digest=? AND device_id<>? AND expires_at>0`).bind(sealed.digest,actor.deviceId),
      env.DB.prepare(`INSERT INTO group_push_subscriptions VALUES (?,?,?,?,?,?,?,1,?)
        ON CONFLICT(space_id,device_id) DO UPDATE SET token_ciphertext=excluded.token_ciphertext,token_nonce=excluded.token_nonce,
          token_digest=excluded.token_digest,encryption_key_id=excluded.encryption_key_id,environment=excluded.environment,
          generation=CASE WHEN group_push_subscriptions.expires_at>0 AND group_push_subscriptions.token_ciphertext<>''
            AND group_push_subscriptions.token_digest=excluded.token_digest
            AND group_push_subscriptions.environment=excluded.environment THEN group_push_subscriptions.generation ELSE group_push_subscriptions.generation+1 END,
          expires_at=excluded.expires_at`)
        .bind(windowId,actor.deviceId,sealed.ciphertext,sealed.nonce,sealed.digest,sealed.keyID,credential.environment,actor.now+APNS_SUBSCRIPTION_TTL_SECONDS),
      env.DB.prepare(`INSERT INTO group_push_language (space_id,device_id,language) VALUES (?,?,?)
        ON CONFLICT(space_id,device_id) DO UPDATE SET language=excluded.language`).bind(windowId,actor.deviceId,language));
  }
  statements.push(groupMutationStatement(env,actor,operationId,receipt));
  await env.DB.batch(statements);return jsonResponse(receipt);
}
interface Queued {
  event_id:string;device_id:string;token_digest:string;subscription_generation:number;attempts:number;
}
interface Current extends Queued {
  language?:string|null;space_id:string;moment_id:string;kind:'new_moment'|'heart';expires_at:number;
  token_ciphertext:string;token_nonce:string;encryption_key_id:string;environment:'production'|'development';
}
// Two-minute cohorts, released 2–4 minutes after creation. Keep token generation
// in the identity so re-registration cannot inherit another subscription's ACK.
const sameCohort = `other.device_id=group_notification_deliveries.device_id
  AND other.token_digest=group_notification_deliveries.token_digest
  AND other.subscription_generation=group_notification_deliveries.subscription_generation
  AND oe.space_id=e.space_id AND oe.kind=e.kind AND oe.created_at/120=e.created_at/120`;
export function groupNotificationPayload(row:Pick<Current,'kind'|'space_id'|'language'>):string {
  return JSON.stringify({aps:{alert:photoAlert(row.kind,row.language),
    'content-available':1,'mutable-content':1},neko:{v:3,kind:row.kind==='new_moment'?'moment':'heart',windowId:row.space_id}});
}
async function finish(env:Env,row:Queued,leaseId:string,state:'accepted'|'skipped'|'invalid'|'pending',now:number):Promise<void> {
  await env.DB.prepare(`UPDATE group_notification_deliveries SET state=?,attempts=attempts+1,available_at=?,lease_id=NULL,lease_expires_at=NULL
    WHERE event_id=? AND device_id=? AND token_digest=? AND subscription_generation=? AND state='leased' AND lease_id=?`)
    .bind(state,now+Math.min(3600,30*2**Math.min(row.attempts,7)),row.event_id,row.device_id,row.token_digest,row.subscription_generation,leaseId).run();
}
async function current(env:Env,row:Queued,leaseId:string,generation:number):Promise<Current|null> {
  return env.DB.prepare(`SELECT v.*,q.attempts,lang.language FROM group_current_push_deliveries v
    LEFT JOIN group_push_language lang ON lang.space_id=v.space_id AND lang.device_id=v.device_id
    JOIN group_notification_deliveries q ON q.event_id=v.event_id AND q.device_id=v.device_id
    JOIN group_notification_events moderation_event ON moderation_event.id=v.event_id
    JOIN group_members moderation_actor ON moderation_actor.space_id=v.space_id AND moderation_actor.participant_id=moderation_event.actor_participant_id
    JOIN personal_staging_runtime_gate g ON g.singleton=1
    WHERE q.event_id=? AND q.device_id=? AND q.token_digest=? AND q.subscription_generation=?
      AND q.state='leased' AND q.lease_id=? AND q.lease_expires_at>unixepoch()
      AND g.generation=? AND g.media_enabled=1 AND g.apns_enabled=1
      AND ${groupModerationPredicate(env,{space:'v.space_id',photo:'v.moment_id',actor:'moderation_actor.person_id'})}`)
    .bind(row.event_id,row.device_id,row.token_digest,row.subscription_generation,leaseId,generation).first<Current>();
}
export async function drainGroupNotifications(env:Env,now=Math.floor(Date.now()/1000),fetchImpl:typeof fetch=fetch,
  hooks:{afterLease?:(row:Queued)=>Promise<void>;beforeSend?:(row:Queued)=>Promise<void>}={}):Promise<APNsDrainSummary> {
  const summary:APNsDrainSummary={leased:0,accepted:0,retried:0,invalidated:0,skipped:0,configurationUnavailable:false};
  if(!enabled(env))return summary;
  const gate=await loadRuntimeGate(env);if(!apnsGateOpen(gate))return summary;
  let credential,keyring,authorization:string;
  try { credential=parseProviderCredential(env);keyring=parseTokenKeyring(env);authorization=await providerJWT(credential,now); }
  catch { summary.configurationUnavailable=true;return summary; }
  const coalesce=env.GROUP_NOTIFICATION_COALESCING_ENABLED==='YES';
  if(coalesce) await env.DB.prepare(`UPDATE group_notification_deliveries SET state='skipped'
    WHERE state='pending' AND EXISTS (SELECT 1 FROM group_notification_events e
      JOIN group_notification_events oe ON oe.space_id=e.space_id
      JOIN group_notification_deliveries other ON other.event_id=oe.id
      WHERE e.id=group_notification_deliveries.event_id AND other.state='accepted' AND ${sameCohort})`).run();
  const candidates=await env.DB.prepare(`SELECT event_id,device_id,token_digest,subscription_generation,attempts FROM group_notification_deliveries
    WHERE ((state='pending' AND available_at<=?) OR (state='leased' AND lease_expires_at<=?))
      AND (?=0 OR (SELECT (created_at/120+2)*120 FROM group_notification_events WHERE id=event_id)<=?)
    ORDER BY available_at,event_id,device_id LIMIT 50`)
    .bind(now,now,Number(coalesce),now).all<Queued>();
  for(const row of candidates.results) {
    const leaseId=randomBase64url(16),leased=await env.DB.prepare(`UPDATE group_notification_deliveries SET state='leased',lease_id=?,lease_expires_at=?
      WHERE event_id=? AND device_id=? AND token_digest=? AND subscription_generation=?
        AND ((state='pending' AND available_at<=?) OR (state='leased' AND lease_expires_at<=?))
        AND (?=0 OR NOT EXISTS (SELECT 1 FROM group_notification_events e
          JOIN group_notification_events oe ON oe.space_id=e.space_id
          JOIN group_notification_deliveries other ON other.event_id=oe.id
          WHERE e.id=group_notification_deliveries.event_id AND ${sameCohort}
            AND (other.state='accepted' OR (other.state='leased' AND other.lease_expires_at>?)
              OR (other.state='pending' AND other.attempts>0 AND other.available_at>?))))`)
      .bind(leaseId,now+90,row.event_id,row.device_id,row.token_digest,row.subscription_generation,now,now,Number(coalesce),now,now).run();
    if(leased.meta.changes!==1)continue;summary.leased++;
    await hooks.afterLease?.(row);
    const snapshot=await current(env,row,leaseId,gate!.generation);
    if(!snapshot || snapshot.environment!==credential.environment || (snapshot.kind==='heart' && env.REACTION_RUNTIME_ENABLED!=='YES')) {
      await finish(env,row,leaseId,'skipped',now);summary.skipped++;continue;
    }
    let token:Uint8Array;
    try { token=await decryptDeviceToken(snapshot,credential,keyring); }
    catch { await finish(env,row,leaseId,row.attempts>=7?'invalid':'pending',now);summary.retried++;continue; }
    const event=coalesce?await env.DB.prepare('SELECT created_at FROM group_notification_events WHERE id=?').bind(row.event_id).first<{created_at:number}>():null;
    const collapse=event ? 'group-'+await sha256Base64url(new TextEncoder().encode(
      `${snapshot.space_id}:${row.device_id}:${snapshot.kind}:${Math.floor(event.created_at/120)}`)) : `group-${snapshot.kind}-${row.event_id}`;
    await hooks.beforeSend?.(row);
    // Fresh eligibility, lease, token generation and gate generation after ALL
    // awaits. No window/member/caption text ever leaves in the APNs payload.
    const live=await current(env,row,leaseId,gate!.generation);
    if(!live || live.environment!==snapshot.environment || live.token_ciphertext!==snapshot.token_ciphertext
      || live.token_nonce!==snapshot.token_nonce || live.encryption_key_id!==snapshot.encryption_key_id) {
      await finish(env,row,leaseId,'skipped',now);summary.skipped++;continue;
    }
    const hex=[...token].map(b=>b.toString(16).padStart(2,'0')).join('');
    let response:Response;
    try {
      response=await fetchImpl(`https://${credential.environment==='production'?'api':'api.sandbox'}.push.apple.com/3/device/${hex}`,{
        method:'POST',headers:{authorization:`bearer ${authorization}`,'apns-push-type':'alert','apns-priority':'10',
          'apns-topic':credential.bundleId,'apns-expiration':String(live.expires_at),'apns-collapse-id':collapse,
          'content-type':'application/json'},body:groupNotificationPayload(live),signal:AbortSignal.timeout(10000)});
    } catch { await finish(env,row,leaseId,'pending',now);summary.retried++;continue; }
    if(response.status===200) {
      await finish(env,row,leaseId,'accepted',now);summary.accepted++;continue;
    }
    // Read only a bounded response. Provider errors are never copied into logs.
    let reason='';
    try { const reader=response.body?.getReader();if(reader) {
      const part=await reader.read();await reader.cancel();
      if(part.value && part.value.length<=1024)reason=(JSON.parse(new TextDecoder().decode(part.value)) as {reason?:string}).reason??'';
    }} catch { /* Unknown response stays retryable. */ }
    if(response.status===410 || (response.status===400 && ['BadDeviceToken','DeviceTokenNotForTopic'].includes(reason))) {
      await env.DB.prepare(`UPDATE group_push_subscriptions SET expires_at=0,generation=generation+1,token_ciphertext='',token_nonce='',token_digest=''
        WHERE space_id=? AND device_id=? AND token_digest=? AND generation=?`)
        .bind(live.space_id,row.device_id,row.token_digest,row.subscription_generation).run();
      await finish(env,row,leaseId,'invalid',now);summary.invalidated++;
    } else {
      const retry=response.status===429 || response.status>=500 || reason==='ExpiredProviderToken';
      await finish(env,row,leaseId,retry?'pending':'skipped',now);if(retry)summary.retried++;else summary.skipped++;
    }
  }
  return summary;
}
