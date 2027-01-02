import {beforeAll,describe,expect,it} from 'vitest';
import type {Env} from '../src/env';
import {base64urlDecode,randomBase64url,sha256Base64url} from '../src/encoding';
import {groupFields} from '../src/group-protocol';
import {groupDeliveryPolicies} from '../src/group-owner-plus';
import {eraseGroupIdentityData,identityErasureDataIsClear} from '../src/group-identity-erasure';
import {acceptIdentityFence} from '../src/group-identity-fence';
import {route} from '../src/index';
import {apply,create,db,invitation,ok,person,send,sign,signed,transition,type Person} from './group-fixture';
import {pauseOwner,plusOwner,settings} from './group-billing-fixture';

const on:Env={...settings,GROUP_FIRST_PHOTO_RUNTIME_ENABLED:'YES'};
// The erasure test writes a real person fence; its journal comes first.
beforeAll(async()=>{await on.MEDIA!.put('group-identity-deletions/v1/control',JSON.stringify({sequence:0,requestId:''}),{onlyIf:{etagDoesNotMatch:'*'}});});
type Window=Awaited<ReturnType<typeof create>>;
async function policy(windowId:string,env:Env=on){return (await groupDeliveryPolicies(env,[windowId])).get(windowId);}
async function join(owner:Person,w:Window,env:Env=on) {
  const guest=await person(),invite=await invitation(owner,w),request=await apply(guest,w,invite);ok(request.response,201);
  const approved=await transition(owner,w,'admit',request.id,[...w.roster.members,request.member]);ok(approved.response);
  void env;return {guest,next:approved.next};
}
/// Reserve, upload and commit one encrypted photo; returns the commit reply.
async function deliver(sender:Person,w:Window,env:Env=on) {
  const bytes=crypto.getRandomValues(new Uint8Array(48)),hash=await sha256Base64url(bytes),clientMomentId=randomBase64url(16);
  const participant=w.roster.members.find(m=>m.personId===sender.id)!.participantId;
  const aad=groupFields(['NW3.PHOTO',w.windowId,clientMomentId,String(w.roster.keyEpoch),base64urlDecode(w.hash,32),participant,sender.deviceId,String(bytes.length)]);
  const reserve=ok(await send(await signed(sender,`/v3/group-windows/${w.windowId}/moments/reserve`,{
    operationId:crypto.randomUUID(),clientMomentId,keyEpoch:w.roster.keyEpoch,rosterRevision:w.roster.revision,
    ciphertextSize:bytes.length,ciphertextSHA256:hash,kind:'photo',
    senderSignature:await sign(sender.signing.privateKey,groupFields(['NW3.PHOTO.SIGN',aad,base64urlDecode(hash,32)])),
  }),env),201);
  const path=`/v3/group-windows/${w.windowId}/moments/${reserve.momentId}`;
  ok(await send(await signed(sender,`${path}/ciphertext`,bytes,randomBase64url(16),'PUT'),env));
  const operationId=crypto.randomUUID();
  const commit=()=>signed(sender,`${path}/commit`,{operationId,expectedRevision:w.roster.revision,keyEpoch:w.roster.keyEpoch,ciphertextSHA256:hash});
  return {reply:await send(await commit(),env),retry:async()=>send(await commit(),env),path,bytes,momentId:reserve.momentId as string};
}
async function uses(personId:string){return (await db.prepare('SELECT COUNT(*) n FROM group_first_photo_uses WHERE person_id=?').bind(personId).first<{n:number}>())!.n;}

describe('a first window and its first photo without Plus',()=>{
  it('stays as it was while the gate is OFF',async()=>{
    const owner=await person();
    await create(owner,403,'owner_plus_required',settings);
    await create(owner,403,'owner_plus_required',{...settings,GROUP_FIRST_PHOTO_RUNTIME_ENABLED:'yes'} as Env);
    const paid=await plusOwner(),w=await create(paid);
    expect(await policy(w.windowId,settings)).toEqual({deliveryStatus:'active',deliveryReason:'owner_plus',ownerParticipantId:w.roster.members[0]!.participantId});
    expect(await uses(paid.id)).toBe(0);
  });

  it('lets a person without Plus make one window, invite, and deliver one photo after someone joins',async()=>{
    const owner=await person();
    let w=await create(owner,201,'owned_window_limit',on);
    expect(await policy(w.windowId)).toMatchObject({deliveryStatus:'paused',deliveryReason:'owner_plus_required',firstPhoto:'available'});
    // A second window is Plus, as before.
    await create(owner,403,'owner_plus_required',on);
    // Alone, the photo would reach nobody who joins later: it is not spent.
    const alone=await deliver(owner,w);
    expect({status:alone.reply.status,code:alone.reply.data.error?.code}).toEqual({status:403,code:'first_photo_needs_member'});
    expect(await uses(owner.id)).toBe(0);
    const {guest,next}=await join(owner,w);w=next;
    const first=await deliver(owner,w);ok(first.reply);
    expect(await uses(owner.id)).toBe(1);
    const received=await route(await signed(guest,`${first.path}/ciphertext`),on);
    expect(received.status).toBe(200);expect(new Uint8Array(await received.arrayBuffer())).toEqual(first.bytes);
    // The same commit again is the same answer, not a second use.
    ok(await first.retry());expect(await uses(owner.id)).toBe(1);
    // After it, the window is paused for everyone until the owner has Plus.
    const after=await policy(w.windowId);
    expect(after).toMatchObject({deliveryStatus:'paused',deliveryReason:'owner_plus_required'});expect(after).not.toHaveProperty('firstPhoto');
    for(const sender of [owner,guest]) {
      const second=await deliver(sender,w);
      expect({status:second.reply.status,code:second.reply.data.error?.code}).toEqual({status:403,code:'window_paused'});
    }
    const list=ok(await send(await signed(guest,'/v3/group-windows/list',{after:null,limit:50}),on));
    expect(list.items[0]).toMatchObject({deliveryStatus:'paused',deliveryReason:'owner_plus_required'});
    expect(list.items[0]).not.toHaveProperty('firstPhoto');
    for(const table of ['group_creation_first_window_checks','group_delivery_first_photo_checks'])
      expect((await db.prepare(`SELECT COUNT(*) n FROM ${table}`).first<{n:number}>())!.n).toBe(0);
  });

  // 12/28 (migration 0102): the person who made the window may live apart
  // from the cat. The family they invited sends the one photo.
  it('lets the invited person deliver the window’s one photo, counted on its owner',async()=>{
    const owner=await person();
    let w=await create(owner,201,'owned_window_limit',on);
    const {guest,next}=await join(owner,w);w=next;
    expect(await policy(w.windowId)).toMatchObject({deliveryStatus:'paused',deliveryReason:'owner_plus_required',firstPhoto:'available'});
    const first=await deliver(guest,w);ok(first.reply);
    expect(await uses(owner.id)).toBe(1);expect(await uses(guest.id)).toBe(0);
    const received=await route(await signed(owner,`${first.path}/ciphertext`),on);
    expect(received.status).toBe(200);expect(new Uint8Array(await received.arrayBuffer())).toEqual(first.bytes);
    ok(await first.retry());expect(await uses(owner.id)).toBe(1);
    const after=await policy(w.windowId);
    expect(after).toMatchObject({deliveryStatus:'paused',deliveryReason:'owner_plus_required'});expect(after).not.toHaveProperty('firstPhoto');
    for(const sender of [guest,owner]) {
      const second=await deliver(sender,w);
      expect({status:second.reply.status,code:second.reply.data.error?.code}).toEqual({status:403,code:'window_paused'});
    }
    // The guest's own first window and its one photo are still theirs.
    let own=await create(guest,201,'owned_window_limit',on);
    expect(await policy(own.windowId)).toMatchObject({firstPhoto:'available'});
    const joined=await join(guest,own);own=joined.next;
    ok((await deliver(joined.guest,own)).reply);
    expect(await uses(guest.id)).toBe(1);
  });

  it('counts a photo from anyone in a Plus window as its owner’s, so it does not come back when Plus ends',async()=>{
    const owner=await plusOwner();
    let w=await create(owner,201,'owned_window_limit',on);
    const {guest,next}=await join(owner,w);w=next;
    ok((await deliver(guest,w)).reply);
    expect(await uses(owner.id)).toBe(1);expect(await uses(guest.id)).toBe(0);
    await pauseOwner(owner);
    const paused=await policy(w.windowId);
    expect(paused).toMatchObject({deliveryStatus:'paused',deliveryReason:'owner_plus_required'});expect(paused).not.toHaveProperty('firstPhoto');
  });

  it('keeps Plus as it was, and a first photo sent with Plus does not come back when Plus ends',async()=>{
    const owner=await plusOwner();
    let w=await create(owner,201,'owned_window_limit',on);
    await create(owner,201,'owned_window_limit',on);
    expect(await policy(w.windowId)).toEqual({deliveryStatus:'active',deliveryReason:'owner_plus',ownerParticipantId:w.roster.members[0]!.participantId});
    const {guest,next}=await join(owner,w);w=next;
    ok((await deliver(owner,w)).reply);ok((await deliver(guest,w)).reply);ok((await deliver(owner,w)).reply);
    expect(await uses(owner.id)).toBe(1);expect(await uses(guest.id)).toBe(0);
    await pauseOwner(owner);
    const paused=await policy(w.windowId);
    expect(paused).toMatchObject({deliveryStatus:'paused',deliveryReason:'owner_plus_required'});expect(paused).not.toHaveProperty('firstPhoto');
    for(const sender of [owner,guest]) {
      const blocked=await deliver(sender,w);
      expect({status:blocked.reply.status,code:blocked.reply.data.error?.code}).toEqual({status:403,code:'window_paused'});
    }
    await create(owner,403,'owner_plus_required',on);
  });

  it('removes the record with the person’s identity',async()=>{
    const owner=await person();
    let w=await create(owner,201,'owned_window_limit',on);
    const {next}=await join(owner,w);w=next;
    ok((await deliver(owner,w)).reply);
    expect(await uses(owner.id)).toBe(1);
    const claim={personId:owner.id,requestId:crypto.randomUUID(),acceptedAt:Math.floor(Date.now()/1000)};
    await acceptIdentityFence(on.MEDIA!,owner.id,claim.requestId,randomBase64url(32),randomBase64url(32),claim.acceptedAt);
    for(let i=0;i<5 && (await eraseGroupIdentityData(on,claim)).morePhotos;i++);
    expect(await uses(owner.id)).toBe(0);
    expect(await identityErasureDataIsClear(db,owner.id,true)).toBe(true);
    expect((await db.prepare('PRAGMA foreign_key_check').all()).results).toEqual([]);
  });
});
