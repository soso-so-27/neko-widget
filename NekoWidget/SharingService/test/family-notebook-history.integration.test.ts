import { familyQuotaClock } from '../src/family-notebook-quota';
import {advanceIdentityDeletion} from '../src/group-identity-service';
import {cleanupFamilyRepresentativePhotos} from '../src/family-representative-photo';
import { cleanupDissolvedFamilyRosters } from '../src/family-notebook-roster-cleanup';
import { describe, expect, it } from 'vitest';
import { route } from '../src/index';
import { familyInvitationProof } from '../src/family-notebook-admission';
import { familyRosterBytes, familyParticipationBytes, validateFamilyParticipationTransition, verifyFamilyRoster, type FamilyCryptoMember, type VerifiedFamilyCryptoRoster } from '../src/family-notebook-crypto';
import { groupDeviceAuthorization, groupFields } from '../src/group-protocol';
import { type RecoveryChallenge } from '../src/group-recovery-catalog';
import { recoveryDeviceRemovalTranscript } from '../src/group-recovery-devices';
import { base64urlDecode, base64urlEncode, randomBase64url, sha256Base64url } from '../src/encoding';
import { errorResponse } from '../src/errors';
import type { Env } from '../src/env';
import { plusOwner, pauseOwner, settings } from './group-billing-fixture';
import { cipher, db, key, ok, person, send, sign, signed, type Person, type Reply } from './group-fixture';

const enabled: Env = { ...settings, FAMILY_NOTEBOOK_PAYER_RUNTIME_ENABLED: 'YES', FAMILY_NOTEBOOK_API_RUNTIME_ENABLED: 'YES' };
const root = '/v3/family-notebooks';
async function invoke(p: Person, path: string, body?: unknown, env = enabled): Promise<Reply> {
  const request = await signed(p, path, body);
  let response: Response;
  try {
    response = await route(request, env);
  } catch (error) { response = errorResponse(error); }
  return { status: response.status, data: await response.json() as Reply['data'] };
}
async function create(p: Person) {
  await db.prepare('UPDATE family_notebook_runtime_gate SET enabled=1,generation=generation+1 WHERE singleton=1').run();
  const id = crypto.randomUUID(); ok(await invoke(p, root, { operationId: crypto.randomUUID(), familyId: id })); return id;
}
async function member(p: Person, family: string): Promise<FamilyCryptoMember> {
  const device = { id: p.deviceId, signingPublicKey: p.signing.publicKey, hpkePublicKey: p.hpke, personAuthorization: '' };
  device.personAuthorization = await sign(p.identity.privateKey, groupDeviceAuthorization(family, p.id, device));
  return { personId: p.id, identityPublicKey: p.identity.publicKey, devices: [device] };
}
function body(payload: unknown, generation: number, epoch: number, operationId = crypto.randomUUID()) {
  return { operationId, expectedGeneration: generation, expectedEpoch: epoch, payload };
}
async function register(p: Person, family: string, generation = 1, epoch = 0) {
  const m = await member(p, family);
  ok(await invoke(p, `${root}/${family}/crypto/devices`, body({ personAuthorization: m.devices[0]!.personAuthorization }, generation, epoch)));
  return m;
}
async function packet(p: Person, family: string, members: FamilyCryptoMember[], previous?: VerifiedFamilyCryptoRoster) {
  const roster = { familyId: family.toUpperCase(), epoch: (previous?.packet.roster.epoch ?? 0) + 1,
    previousHash: previous?.hash ?? 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', keyCommitment: randomBase64url(32), members };
  const packet = { roster, signerDeviceId: p.deviceId,
    signature: await sign(p.signing.privateKey, groupFields(['FNB1.ROSTER.SIGN', familyRosterBytes(roster), p.deviceId])) };
  return verifyFamilyRoster(packet, previous);
}
async function initialize(p: Person, family: string) {
  const m = await register(p, family), r = await packet(p, family, [m]);
  ok(await invoke(p, `${root}/${family}/crypto/rosters`, body(r.packet, 1, 0))); return { m, r };
}
async function admit(p: Person, newcomer: Person, family: string, generation = 1) {
  const proof = await key(), invitationId = crypto.randomUUID();
  ok(await invoke(p, `${root}/${family}/invitations`, { operationId: invitationId, expectedGeneration: generation, proofPublicKey: proof.publicKey, encryptedPreview: cipher() }));
  const joinId = crypto.randomUUID();
  ok(await invoke(newcomer, `${root}/${family}/invitations/${invitationId}/join`, {
    operationId: joinId, expectedGeneration: generation, encryptedDisplayName: cipher(),
    proofSignature: await sign(proof.privateKey, familyInvitationProof(family, invitationId, newcomer.id, newcomer.deviceId, 'join', joinId)),
  }));
  ok(await invoke(p, `${root}/${family}/requests/${joinId}/approve`, { operationId: crypto.randomUUID(), expectedGeneration: generation }));
}
async function operation(p: Person, r: VerifiedFamilyCryptoRoster, size = 48) {
  const packet = { familyId: r.packet.roster.familyId, keyEpoch: r.packet.roster.epoch, rosterHash: r.hash,
    operationId: crypto.randomUUID(), personId: p.id, deviceId: p.deviceId,
    ciphertext: size <= 65536 ? randomBase64url(size) : base64urlEncode(new Uint8Array(size).fill(7)), signature: '' };
  const aad = groupFields(['FNB1.OPERATION', packet.familyId.toLowerCase(), String(packet.keyEpoch), base64urlDecode(r.hash, 32),
    packet.operationId, p.id, p.deviceId, String(size)]);
  packet.signature = await sign(p.signing.privateKey, groupFields(['FNB1.OPERATION.SIGN', aad, base64urlDecode(await sha256Base64url(base64urlDecode(packet.ciphertext)), 32)]));
  return packet;
}
async function envelope(p: Person, recipient: Person, current: VerifiedFamilyCryptoRoster, source = current) {
  const e = { familyId: current.packet.roster.familyId, keyEpoch: source.packet.roster.epoch, keyRosterHash: source.hash,
    recipientRosterHash: current.hash, recipientDeviceId: recipient.deviceId, signerDeviceId: p.deviceId,
    encapsulatedKey: randomBase64url(32), ciphertext: cipher(), signature: '' };
  const info = groupFields(['FNB1.KEY', e.familyId.toLowerCase(), String(e.keyEpoch), base64urlDecode(source.hash, 32), base64urlDecode(current.hash, 32), recipient.deviceId]);
  e.signature = await sign(p.signing.privateKey, groupFields(['FNB1.KEY.SIGN', info, base64urlDecode(e.encapsulatedKey, 32), base64urlDecode(e.ciphertext, 48), p.deviceId]));
  return e;
}
function beforeCommit(action: () => Promise<void>): Env {
  let pending = true;
  return { ...enabled, DB: new Proxy(db, { get(target, property) {
    if (property === 'batch') return async (statements: D1PreparedStatement[]) => {
      if (pending) { pending = false; await action(); } return target.batch(statements);
    };
    const value = Reflect.get(target, property); return typeof value === 'function' ? value.bind(target) : value;
  } }) };
}

describe('family encrypted history transaction boundary', () => {
  it('returns device_limit for a fourth device and rekeys the notebook after root-signed removal', async () => {
    const a = await plusOwner(), f = await create(a), {m,r} = await initialize(a,f);
    const old = await person(a.identity), spare = await person(a.identity);
    const mOld = await register(old,f,1,1), mSpare = await register(spare,f,1,1);
    const r2 = await packet(a,f,[{...m,devices:[...m.devices,...mOld.devices,...mSpare.devices]}],r);
    ok(await invoke(a,`${root}/${f}/crypto/rosters`,body(r2.packet,1,1)));
    expect(ok(await invoke(a,`${root}/${f}/crypto/state`)).ready).toBe(true);
    await person(a.identity,409); // Fixture checks the public error body as well as the status.

    const recoverySettings:Env = {...enabled,ENVIRONMENT:'staging',GROUP_RECOVERY_CATALOG_ENABLED:'YES',
      MEMBER_RATE_LIMITER:{limit:async()=>({success:true})}};
    const post = (path:string,value:unknown) => send(new Request('https://group.invalid/v3/group-recovery/'+path,
      {method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(value)}),recoverySettings);
    const {challenge} = ok(await post('challenges',{identityPublicKey:a.identity.publicKey,
      operationId:crypto.randomUUID(),purpose:'register'}),201) as {challenge:RecoveryChallenge};
    ok(await post('devices/remove',{challengeId:challenge.id,deviceId:old.deviceId,
      rootSignature:await sign(a.identity.privateKey,recoveryDeviceRemovalTranscript(challenge,old.deviceId))}));
    expect((await invoke(old,`${root}/${f}/crypto/state`)).status).toBe(401);
    const state=ok(await invoke(a,`${root}/${f}/crypto/state`));
    expect(state).toMatchObject({people:[a.id],ready:false,currentEpoch:2});
    expect(state.devices.map((d:{device_id:string})=>d.device_id).sort()).toEqual([a.deviceId,spare.deviceId].sort());

    const replacement=await person(a.identity), mNew=await register(replacement,f,1,2);
    const r3=await packet(a,f,[{...m,devices:[...m.devices,...mSpare.devices,...mNew.devices]}],r2);
    ok(await invoke(a,`${root}/${f}/crypto/rosters`,body(r3.packet,1,2)));
    expect(ok(await invoke(replacement,`${root}/${f}/crypto/state`))).toMatchObject({people:[a.id],ready:true,currentEpoch:3});
    for(const past of [r,r2,r3]) {
      const e=await envelope(a,replacement,r3,past);
      ok(await invoke(a,`${root}/${f}/crypto/keys`,body(e,1,3)));
      expect(ok(await invoke(replacement,`${root}/${f}/crypto/keys/${past.packet.roster.epoch}`)).envelopes).toEqual([e]);
    }
    expect((await invoke(old,`${root}/${f}/crypto/keys/2`)).status).toBe(401);
  });
  it('keeps public routes off, requires membership and an explicit family certificate', async () => {
    const a = await plusOwner(), stranger = await person(), f = await create(a);
    expect((await send(await signed(a, `${root}/${f}/crypto/state`), { ...enabled, FAMILY_NOTEBOOK_API_RUNTIME_ENABLED: 'NO' })).status).toBe(404);
    expect((await invoke(stranger, `${root}/${f}/crypto/state`)).status).toBe(404);
    const wrong = await member(a, crypto.randomUUID());
    expect((await invoke(a, `${root}/${f}/crypto/devices`, body({ personAuthorization: wrong.devices[0]!.personAuthorization }, 1, 0))).data.error.code).toBe('invalid_family_proof');
    expect((await invoke(a, `${root}/${f}/crypto/state`, undefined, { ...enabled, FAMILY_NOTEBOOK_PAYER_RUNTIME_ENABLED: 'NO' })).status).toBe(503);
    await initialize(a, f);
    expect(ok(await invoke(a, `${root}/${f}/crypto/state`))).toMatchObject({ ready: true, currentEpoch: 1, people: [a.id] });
  });

  it('rejects an unadmitted identity and missing devices atomically when installing a roster', async () => {
    const a = await plusOwner(), b = await person(), f = await create(a), ma = await register(a, f), mb = await member(b, f);
    const bad = await packet(a, f, [ma, mb]);
    expect((await invoke(a, `${root}/${f}/crypto/rosters`, body(bad.packet, 1, 0))).data.error.code).toBe('family_notebook_crypto_stale');
    expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_rosters WHERE family_id=?').bind(f).first())?.n).toBe(0);
    const r = await packet(a, f, [ma]); ok(await invoke(a, `${root}/${f}/crypto/rosters`, body(r.packet, 1, 0)));
    await admit(a, b, f); await register(b, f, 2, 1);
    const omitted = await packet(a, f, [ma], r);
    expect((await invoke(a, `${root}/${f}/crypto/rosters`, body(omitted.packet, 2, 1))).status).toBe(409);
    expect(ok(await invoke(a, `${root}/${f}/crypto/state`))).toMatchObject({ ready: false, currentEpoch: 1 });
  });

  it('preserves exact ACKs after rotation and gives new members all old packets and their own history keys', async () => {
    const a = await plusOwner(), b = await person(), f = await create(a), { m, r } = await initialize(a, f);
    const op = await operation(a, r), request = body(op, 1, 1, op.operationId), path = `${root}/${f}/crypto/operations`;
    const receipt = ok(await invoke(a, path, request));
    expect(ok(await invoke(a, path, request))).toEqual(receipt);
    expect((await invoke(a, path, { ...request, expectedGeneration: 2 })).data.error.code).toBe('idempotency_conflict');
    await admit(a, b, f); const mb = await register(b, f, 2, 1);
    const stale = await operation(a, r);
    expect((await invoke(a, path, body(stale, 2, 1, stale.operationId))).data.error.code).toBe('family_notebook_crypto_stale');
    const r2 = await packet(a, f, [m, mb], r); ok(await invoke(a, `${root}/${f}/crypto/rosters`, body(r2.packet, 2, 1)));
    const e = await envelope(a, b, r2, r); ok(await invoke(a, `${root}/${f}/crypto/keys`, body(e, 2, 2)));
    expect(ok(await invoke(b, `${root}/${f}/crypto/keys/1`)).envelopes).toEqual([e]);
    expect(ok(await invoke(a, `${root}/${f}/crypto/keys/1`)).envelopes).toEqual([]);
    expect(ok(await invoke(b, `${root}/${f}/crypto/rosters/1`)).roster).toEqual(r.packet);
    expect(ok(await invoke(b, `${path}/0`)).operations).toEqual([{ sequence: 1, packet: op }]);
    expect(ok(await invoke(a, path, request))).toEqual(receipt);
    expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(f).first())?.n).toBe(1);
  });
  it('recovers the same member on a fresh device and delivers the history keys and R2 photo', async () => {
    const a = await plusOwner(), b = await person(), family = await create(a);
    const { m: owner, r: first } = await initialize(a, family);
    await admit(a, b, family);
    const guest = await register(b, family, 2, 1);
    const joined = await packet(a, family, [owner, guest], first);
    const path = `${root}/${family}`;
    ok(await invoke(a, path + '/crypto/rosters', body(joined.packet, 2, 1)));

    // Reinstallation retains B's person key but creates a new signing and
    // agreement key. Identity registration by itself doesn't join the roster.
    const replacement = await person(b.identity);
    expect(replacement.id).toBe(b.id);
    expect(replacement.deviceId).not.toBe(b.deviceId);
    const joinedState = ok(await invoke(a, path + '/crypto/state'));
    expect(joinedState.devices.map((device: { device_id: string }) => device.device_id)).not.toContain(replacement.deviceId);
    const newDevice = await register(replacement, family, 2, 2);
    const recovered = await packet(a, family, [owner, { ...guest, devices: [...guest.devices, ...newDevice.devices] }], joined);
    ok(await invoke(a, path + '/crypto/rosters', body(recovered.packet, 2, 2)));
    expect(ok(await invoke(replacement, path + '/crypto/state'))).toMatchObject({
      ready: true, currentEpoch: 3, people: [a.id, b.id].sort(),
    });
    for (const epoch of [first, joined, recovered]) {
      const key = await envelope(a, replacement, recovered, epoch);
      ok(await invoke(a, path + '/crypto/keys', body(key, 2, 3)));
      expect(ok(await invoke(replacement, path + '/crypto/keys/' + epoch.packet.roster.epoch)).envelopes).toEqual([key]);
    }

    const photos = path + '/representative-photos';
    const photoEnv = { ...enabled, FAMILY_REPRESENTATIVE_PHOTO_RUNTIME_ENABLED: 'YES' };
    const bytes = crypto.getRandomValues(new Uint8Array(48));
    const assetId = crypto.randomUUID();
    const payload = await operation(a, recovered);
    ok(await invoke(a, photos + '/uploads', {
      schemaVersion: 1, operationId: payload.operationId, slotId: crypto.randomUUID(), assetId,
      expectedRevision: 0, expectedGeneration: 2, keyEpoch: 3, rosterHash: recovered.hash,
      ciphertextBytes: bytes.length, ciphertextSHA256: await sha256Base64url(bytes),
    }, photoEnv), 201);
    const upload = photos + '/uploads/' + assetId;
    ok(await send(await signed(a, upload, bytes, undefined, 'PUT'), photoEnv));
    ok(await invoke(a, upload + '/commit', {
      operationId: payload.operationId, expectedGeneration: 2, expectedRevision: 0, payload,
    }, photoEnv));
    const download = await route(await signed(replacement, photos + '/assets/' + assetId), photoEnv);
    expect(download.status).toBe(200);
    expect(new Uint8Array(await download.arrayBuffer())).toEqual(bytes);
  });

  it('retains history but denies departed people; remaining members rotate without payer private keys', async () => {
    const a = await plusOwner(), b = await person(), f = await create(a), { m, r } = await initialize(a, f);
    const op = await operation(a, r), request = body(op, 1, 1, op.operationId), path = `${root}/${f}/crypto/operations`;
    const receipt = ok(await invoke(a, path, request));
    await admit(a, b, f); const mb = await register(b, f, 2, 1), r2 = await packet(a, f, [m, mb], r);
    ok(await invoke(a, `${root}/${f}/crypto/rosters`, body(r2.packet, 2, 1)));
    ok(await invoke(a, `${root}/${f}/leave`, { operationId: crypto.randomUUID(), expectedGeneration: 2 }));
    expect((await invoke(a, `${path}/0`)).status).toBe(404);
    expect(ok(await invoke(a, path, request))).toEqual(receipt);
    expect(ok(await invoke(b, `${path}/0`)).operations).toHaveLength(1);
    const r3 = await packet(b, f, [mb], r2); ok(await invoke(b, `${root}/${f}/crypto/rosters`, body(r3.packet, 3, 2)));
    const e = await envelope(b, a, r3, r);
    expect((await invoke(b, `${root}/${f}/crypto/keys`, body(e, 3, 3))).data.error.code).toBe('invalid_family_proof');
    const newOp = await operation(b, r3);
    expect((await invoke(b, path, body(newOp, 3, 3, newOp.operationId))).data.error.code).toBe('family_notebook_paused');
  });

  it('rechecks Plus and departure at commit and never ACKs a rejected edit', async () => {
    const a = await plusOwner(), f = await create(a), { r } = await initialize(a, f), op = await operation(a, r);
    const request = body(op, 1, 1, op.operationId), path = `${root}/${f}/crypto/operations`;
    expect((await invoke(a, path, request, beforeCommit(() => pauseOwner(a)))).data.error.code).toBe('family_notebook_paused');
    expect(ok(await invoke(a, `${path}/0`)).operations).toEqual([]);
    expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_receipts WHERE operation_id=?').bind(op.operationId).first())?.n).toBe(0);
    // Restore authority only in the synthetic billing fixture, then retry the
    // exact old bytes. Pausing never consumes the pending logical operation.
    await a.verified.refresh({ revocationDateMs: null, revocationReason: null }, 1);
    ok(await invoke(a, path, request));
    const env = beforeCommit(async () => { ok(await invoke(a, `${root}/${f}/leave`, { operationId: crypto.randomUUID(), expectedGeneration: 1 })); });
    expect((await invoke(a, `${path}/0`, undefined, env)).status).toBe(404);
  });

  it('rejects ciphertext/author substitution and resolves concurrent roster CAS with one winner', async () => {
    const a = await plusOwner(), f = await create(a), { m, r } = await initialize(a, f), op = await operation(a, r);
    expect((await invoke(a, `${root}/${f}/crypto/operations`, body({ ...op, ciphertext: cipher() }, 1, 1, op.operationId))).data.error.code).toBe('invalid_family_proof');
    const r2a = await packet(a, f, [m], r), r2b = await packet(a, f, [m], r);
    const replies = await Promise.all([r2a, r2b].map(v => invoke(a, `${root}/${f}/crypto/rosters`, body(v.packet, 1, 1))));
    expect(replies.map(r => r.status).sort()).toEqual([200, 409]);
    expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_rosters WHERE family_id=?').bind(f).first())?.n).toBe(2);
  });

  it('paginates every immutable edit without losing history or returning another family', async () => {
    const a = await plusOwner(), f = await create(a), { r } = await initialize(a, f), ids = [];
    for (let i = 0; i < 65; i++) {
      const op = await operation(a, r); ids.push(op.operationId);
      ok(await invoke(a, `${root}/${f}/crypto/operations`, body(op, 1, 1, op.operationId)));
    }
    const first = ok(await invoke(a, `${root}/${f}/crypto/operations/0`));
    expect(first).toMatchObject({ nextCursor: 64, headCursor: 65 });
    const second = ok(await invoke(a, `${root}/${f}/crypto/operations/64`));
    expect(second).toMatchObject({ nextCursor: 65, headCursor: 65 });
    expect([...first.operations, ...second.operations].map((o: { packet: { operationId: string } }) => o.packet.operationId)).toEqual(ids);
  });

  it('bounds ciphertext and page bytes, including one maximum-sized signed edit', async () => {
    const a = await plusOwner(), f = await create(a), { r } = await initialize(a, f), path = `${root}/${f}/crypto/operations`;
    const big = await operation(a, r, 1_048_576);
    ok(await invoke(a, path, body(big, 1, 1, big.operationId)));
    const next = await operation(a, r, 65536); ok(await invoke(a, path, body(next, 1, 1, next.operationId)));
    const third = await operation(a, r, 65536); ok(await invoke(a, path, body(third, 1, 1, third.operationId)));
    const first = ok(await invoke(a, `${path}/0`));
    expect(first.operations.length).toBeLessThan(3);
    expect(JSON.stringify(first).length).toBeLessThan(1_501_000);
    const second = ok(await invoke(a, `${path}/${first.nextCursor}`));
    expect([...first.operations, ...second.operations].map((o: { packet: { operationId: string } }) => o.packet.operationId))
      .toEqual([big.operationId, next.operationId, third.operationId]);
    const oversized = await operation(a, r, 1_048_577);
    expect((await invoke(a, path, body(oversized, 1, 1, oversized.operationId))).data.error.code).toBe('invalid_family_proof');
  });

  it('rechecks another device revocation at commit and lets recipients choose a valid key from separate signers', async () => {
    const a = await plusOwner(), b = await person(), f = await create(a), { m, r } = await initialize(a, f);
    await admit(a, b, f); const mb = await register(b, f, 2, 1), r2 = await packet(a, f, [m, mb], r);
    ok(await invoke(a, `${root}/${f}/crypto/rosters`, body(r2.packet, 2, 1)));
    const ea = await envelope(a, b, r2, r), eb = await envelope(b, b, r2, r), path = `${root}/${f}/crypto/keys`;
    ok(await invoke(a, path, body(ea, 2, 2))); ok(await invoke(b, path, body(eb, 2, 2)));
    expect(ok(await invoke(b, `${path}/1`)).envelopes).toHaveLength(2);
    // A signer can replace only their own candidate; a bad HPKE ciphertext
    // cannot occupy the only slot and prevent another member supplying a key.
    ok(await invoke(b, path, body(await envelope(b, b, r2, r), 2, 2)));
    expect(ok(await invoke(b, `${path}/1`)).envelopes).toHaveLength(2);
    const env = beforeCommit(async () => { await db.prepare("UPDATE group_person_devices SET state='revoked',revoked_at=unixepoch() WHERE id=?").bind(a.deviceId).run(); });
    expect((await invoke(b, path, body(await envelope(b, b, r2, r), 2, 2), env)).data.error.code).toBe('family_notebook_crypto_stale');
  });

  it('checks the deletion boundary of a dissolved family with another member窶冱 history', async () => {
    const a = await plusOwner(), b = await person(), f = await create(a), {m,r} = await initialize(a,f);
    await admit(a,b,f);
    const mb = await register(b,f,2,1), next = await packet(a,f,[m,mb],r);
    ok(await invoke(a,`${root}/${f}/crypto/rosters`,body(next.packet,2,1)));
    const op = await operation(b,next), path=`${root}/${f}/crypto/operations`;
    ok(await invoke(b,path,body(op,2,2,op.operationId)));
    const envp=await envelope(a,b,next,r);
    ok(await invoke(a,`${root}/${f}/crypto/keys`,body(envp,2,2)));
    const copy=ok(await invoke(b,path+'/0')).operations;
    const read=async (table:string)=> (await db.prepare(`SELECT * FROM ${table} WHERE family_id=? ORDER BY rowid`).bind(f).all()).results;
    const tables=['family_notebook_crypto_envelopes','family_notebook_crypto_heads','family_notebook_crypto_rosters'];
    const before=await Promise.all(tables.map(read));
    expect(before.map(rows=>rows.length)).toEqual([1,1,2]);
    const history=await read('family_notebook_crypto_operations');
    expect(copy).toEqual([{sequence:1,packet:op}]);
    ok(await invoke(a,`${root}/${f}/dissolve`,{operationId:crypto.randomUUID(),expectedGeneration:2}));
    expect((await invoke(b,path+'/0')).status).toBe(404);
    expect(await read('family_notebook_crypto_operations')).toEqual(history);
    const purge=(family:string)=>db.batch(tables.map(t=>db.prepare(`DELETE FROM ${t} WHERE family_id=? AND EXISTS(SELECT 1 FROM family_notebook_spaces WHERE id=? AND state='closed')`).bind(family,family)));
    await expect(purge(f)).rejects.toThrow(/FOREIGN KEY/i);
    expect(await Promise.all(tables.map(read))).toEqual(before);
    expect(await read('family_notebook_crypto_operations')).toEqual(history);
    expect((await db.prepare('PRAGMA foreign_key_check').all()).results).toEqual([]);
    const empty=await create(a);await initialize(a,empty);
    ok(await invoke(a,`${root}/${empty}/dissolve`,{operationId:crypto.randomUUID(),expectedGeneration:1}));
    const neighborOwner=await plusOwner(), neighborMember=await person(), neighbor=await create(neighborOwner);
    const {r:neighborRoster}=await initialize(neighborOwner,neighbor);
    const neighborOp=await operation(neighborOwner,neighborRoster);
    ok(await invoke(neighborOwner,`${root}/${neighbor}/crypto/operations`,body(neighborOp,1,1,neighborOp.operationId)));
    await admit(neighborOwner,neighborMember,neighbor);
    ok(await invoke(neighborMember,`${root}/${neighbor}/leave`,{operationId:crypto.randomUUID(),expectedGeneration:2}));

    const allTables=[...tables,'family_notebook_crypto_operations','family_notebook_crypto_devices'];
    const snapshot=(id:string)=>Promise.all(allTables.map(async t=>
      (await db.prepare(`SELECT * FROM ${t} WHERE family_id=? ORDER BY rowid`).bind(id).all()).results));
    const preserved=await snapshot(f), nearby=await snapshot(neighbor);
    const dissolvedAt=await db.prepare("SELECT recorded_at FROM family_notebook_governance_events WHERE family_id=? AND action='dissolve'").bind(f).first<number>('recorded_at');
    expect(typeof dissolvedAt).toBe('number');
    const deadline=dissolvedAt!+30*86400;
    await db.prepare('UPDATE family_notebook_runtime_gate SET enabled=0,generation=generation+1 WHERE singleton=1').run();
    await cleanupDissolvedFamilyRosters({DB:db},deadline-1);
    expect(await snapshot(f)).toEqual(preserved);
    expect((await snapshot(empty)).every(rows=>!rows.length)).toBe(true);

    // Fail on the last table; none of the preceding history or epoch deletes may commit.
    await db.prepare("CREATE TRIGGER test_reject_cert_delete BEFORE DELETE ON family_notebook_crypto_devices BEGIN SELECT RAISE(ABORT,'synthetic interruption'); END").run();
    try {
      await expect(cleanupDissolvedFamilyRosters({DB:db},deadline)).rejects.toThrow(/synthetic interruption/);
      expect(await snapshot(f)).toEqual(preserved);
    } finally {
      await db.prepare('DROP TRIGGER test_reject_cert_delete').run();
    }
    await cleanupDissolvedFamilyRosters({DB:db},deadline);
    await cleanupDissolvedFamilyRosters({DB:db},deadline+86400);
    expect((await snapshot(f)).every(rows=>!rows.length)).toBe(true);
    expect(await snapshot(neighbor)).toEqual(nearby);
    expect((await db.prepare('PRAGMA foreign_key_check').all()).results).toEqual([]);
    expect(copy).toEqual([{sequence:1,packet:op}]);
  });
});


describe('family quota atomic boundary',()=>{
  async function limits(test:()=>Promise<void>) {
    await db.prepare('UPDATE family_notebook_quota_policy SET enabled=1,maximum_operations=1 WHERE singleton=1').run();
    try { await test(); } finally { await db.prepare('UPDATE family_notebook_quota_policy SET enabled=0,maximum_operations=500000,maximum_bytes=536870912,daily_operations=10000,daily_bytes=16777216 WHERE singleton=1').run(); }
  }
  it('admits exactly one concurrent operation, keeps its retry, and preserves rejected pending content',async()=>{
    const a=await plusOwner(),f=await create(a),{r}=await initialize(a,f),path=`${root}/${f}/crypto/operations`;
    const packets=await Promise.all([operation(a,r),operation(a,r)]);
    await limits(async()=>{
      const results=await Promise.all(packets.map(op=>invoke(a,path,body(op,1,1,op.operationId))));
      expect(results.map(x=>x.status).sort()).toEqual([200,409]);
      const accepted=results.findIndex(x=>x.status===200),rejected=1-accepted,op=packets[accepted]!;
      expect(results[rejected]!.data.error).toMatchObject({code:'family_notebook_limit_exceeded',reason:'total_operations',maximumOperations:1,usedOperations:1});
      expect(ok(await invoke(a,path,body(op,1,1,op.operationId)))).toEqual(results[accepted]!.data);
      expect(ok(await invoke(a,`${path}/0`)).operations).toHaveLength(1);
      expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_receipts WHERE operation_id=?').bind(packets[rejected]!.operationId).first())?.n).toBe(0);
      expect(await db.prepare('SELECT operations,bytes FROM family_notebook_usage WHERE family_id=?').bind(f).first()).toEqual({operations:1,bytes:new TextEncoder().encode(JSON.stringify(op)).length});
    });
  });
  it('counts exact bytes and distinguishes total and daily limits',async()=>{
    const a=await plusOwner(),f=await create(a),{r}=await initialize(a,f),path=`${root}/${f}/crypto/operations`,one=await operation(a,r),two=await operation(a,r);
    const bytes=new TextEncoder().encode(JSON.stringify(one)).length;
    await limits(async()=>{
      await db.prepare('UPDATE family_notebook_quota_policy SET maximum_operations=500000,maximum_bytes=?').bind(bytes).run();
      ok(await invoke(a,path,body(one,1,1,one.operationId)));
      expect((await invoke(a,path,body(two,1,1,two.operationId))).data.error.reason).toBe('total_bytes');
      await db.prepare('UPDATE family_notebook_quota_policy SET maximum_bytes=536870912,daily_bytes=?').bind(bytes).run();
      expect((await invoke(a,path,body(two,1,1,two.operationId))).data.error.reason).toBe('daily_bytes');
      await db.prepare('UPDATE family_notebook_quota_policy SET daily_bytes=16777216,daily_operations=1').run();
      const denied=(await invoke(a,path,body(two,1,1,two.operationId))).data.error;
      expect(denied.reason).toBe('daily_operations');
      expect(denied.resetsAt).toBeGreaterThan(0);
    });
  });
  it('reconciles deletion/restoration without refunding daily allowance',async()=>{
    const a=await plusOwner(),f=await create(a),{r}=await initialize(a,f),op=await operation(a,r);
    ok(await invoke(a,`${root}/${f}/crypto/operations`,body(op,1,1,op.operationId)));
    const saved=await db.prepare('SELECT * FROM family_notebook_crypto_operations WHERE family_id=?').bind(f).first<Record<string,string|number>>();
    await db.prepare('DELETE FROM family_notebook_crypto_operations WHERE family_id=?').bind(f).run();
    expect(await db.prepare('SELECT operations,bytes FROM family_notebook_usage WHERE family_id=?').bind(f).first()).toEqual({operations:0,bytes:0});
    await db.prepare('INSERT INTO family_notebook_crypto_operations VALUES(?,?,?,?,?,?,?)').bind(saved!.family_id,saved!.sequence,saved!.operation_id,saved!.epoch,saved!.actor_person_id,saved!.actor_device_id,saved!.packet).run();
    expect((await db.prepare('SELECT operations FROM family_notebook_usage WHERE family_id=?').bind(f).first())?.operations).toBe(1);
    expect((await db.prepare('SELECT operations FROM family_notebook_daily_usage WHERE person_id=?').bind(a.id).first())?.operations).toBe(2);
  });
  it('measures synthetic signed packets for a per-person daily allowance',async()=>{
    const a=await plusOwner(),f=await create(a),{r}=await initialize(a,f),measurements=[];
    for(const size of [48,1024,8192,1048576]) {
      const op=await operation(a,r,size),bytes=new TextEncoder().encode(JSON.stringify(op)).length;
      measurements.push({ciphertextBytes:size,packetBytes:bytes,dailyFits:Math.min(10000,Math.floor(16777216/bytes)),totalFits:Math.min(500000,Math.floor(536870912/bytes))});
    }
    expect(measurements[1]!.dailyFits).toBeGreaterThan(5000);
    console.info(JSON.stringify({syntheticFamilyQuota:measurements}));
  });
});


describe('representative photo write contract (photo runtime remains OFF)', () => {
  it('retains reads and committed legacy receipts while rejecting new old/unknown writes', async () => {
    const owner = await plusOwner(), family = await create(owner), {r} = await initialize(owner,family);
    const path = `${root}/${family}/crypto/operations`;
    const prior = await operation(owner,r), priorBody = body(prior,1,1,prior.operationId);
    ok(await invoke(owner,path,priorBody));
    await db.prepare('INSERT INTO family_notebook_write_policy VALUES (?,1)').bind(family).run();
    ok(await invoke(owner,path,priorBody));
    const next = await operation(owner,r), nextBody = body(next,1,1,next.operationId);
    expect((await invoke(owner,path,nextBody)).data.error.code).toBe('photo_protocol_upgrade_required');
    expect((await invoke(owner,path,{...nextBody,writeContract:{version:2,effects:[]}})).data.error.code).toBe('photo_protocol_upgrade_required');
    expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(family).first())?.n).toBe(1);
    const state = ok(await invoke(owner,`${root}/${family}/crypto/state`));
    expect(state.writeContract).toEqual({supportedVersion:1,requiredVersion:1});
    ok(await invoke(owner,`${root}/${family}/crypto/operations/0`));
    ok(await invoke(owner,path,{...nextBody,writeContract:{version:1,effects:[]}}));
    expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(family).first())?.n).toBe(2);
  });
  it('checks the required contract inside the commit batch, not just before it', async () => {
    const owner=await plusOwner(),family=await create(owner),{r}=await initialize(owner,family);
    const packet=await operation(owner,r);
    const env=beforeCommit(async()=>{await db.prepare('INSERT INTO family_notebook_write_policy VALUES (?,1)').bind(family).run();});
    const reply=await invoke(owner,`${root}/${family}/crypto/operations`,body(packet,1,1,packet.operationId),env);
    expect(reply.data.error.code).toBe('photo_protocol_upgrade_required');
    expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(family).first())?.n).toBe(0);
  });
});

describe('representative photo reservation and exchange',()=>{
 const photos:Env={...enabled,FAMILY_REPRESENTATIVE_PHOTO_RUNTIME_ENABLED:'YES'};
 async function upload(p:Person,family:string,r:VerifiedFamilyCryptoRoster,slot=crypto.randomUUID(),revision=0){
  const bytes=new Uint8Array(100).fill(7),assetId=crypto.randomUUID();
  const rootPath=`${root}/${family}/representative-photos`;
  // Foundation encodes UUID values in uppercase; request paths are lowercase.
  const reservation={schemaVersion:1,operationId:crypto.randomUUID().toUpperCase(),slotId:slot.toUpperCase(),assetId:assetId.toUpperCase(),expectedRevision:revision,expectedGeneration:1,keyEpoch:1,rosterHash:r.hash,ciphertextBytes:bytes.length,ciphertextSHA256:await sha256Base64url(bytes)};
  ok(await invoke(p,rootPath+'/uploads',reservation,photos),201);
  const req=await signed(p,rootPath+'/uploads/'+assetId,bytes,undefined,'PUT');
  const reply=await route(req,photos);expect(reply.status).toBe(200);
  const packet=await operation(p,r),commit={operationId:packet.operationId.toUpperCase(),expectedGeneration:1,expectedRevision:revision,
    payload:{...packet,familyId:packet.familyId.toUpperCase(),operationId:packet.operationId.toUpperCase()}};
  const objectKey=(await db.prepare('SELECT object_key FROM family_representative_assets WHERE asset_id=?').bind(assetId).first<{object_key:string}>())!.object_key;
  return {rootPath,reservation,assetId,slot,commit,objectKey};
 }
 it('requires explicit ON and authenticates download; commits one current photo and keeps reads compatible',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f);
  expect((await invoke(p,`${root}/${f}/representative-photos/slots`)).data.error.code).toBe('photo_feature_disabled');
  // The iPhone derives a stable version-8 slot from the family and cat IDs.
  const slot='01234567-89ab-8cde-8fab-0123456789ab';
  const a=await upload(p,f,r,slot);const path=a.rootPath+'/uploads/'+a.assetId+'/commit';
  ok(await invoke(p,path,a.commit,photos));ok(await invoke(p,path,a.commit,photos));
  const download=await route(await signed(p,a.rootPath+'/assets/'+a.assetId),photos);
  expect(download.status).toBe(200);expect((await download.arrayBuffer()).byteLength).toBe(100);
  expect((await invoke(await person(),a.rootPath+'/assets/'+a.assetId,undefined,photos)).status).toBe(404);
  const state=ok(await invoke(p,`${root}/${f}/crypto/state`));expect(state.writeContract.requiredVersion).toBe(1);
  const next=await upload(p,f,r,a.slot,1);ok(await invoke(p,next.rootPath+'/uploads/'+next.assetId+'/commit',next.commit,photos));
  expect((await invoke(p,a.rootPath+'/assets/'+a.assetId,undefined,photos)).data.error.code).toBe('photo_retired');
  const clear=await operation(p,r);
  ok(await invoke(p,`${root}/${f}/crypto/operations`,{...body(clear,1,1,clear.operationId),
    writeContract:{version:1,effects:[{kind:'clearPhoto',slotId:slot.toUpperCase()}]}},photos));
  expect(ok(await invoke(p,a.rootPath+'/slots',undefined,photos)).slots).toEqual([
    expect.objectContaining({slotId:slot,revision:3,assetId:null}),
  ]);
  expect((await invoke(p,a.rootPath+'/assets/'+next.assetId,undefined,photos)).data.error.code).toBe('photo_retired');
  // The staging cron frees the retired objects before another upload to the slot.
  await cleanupFamilyRepresentativePhotos(photos);
  const resent=await upload(p,f,r,slot,3);
  ok(await invoke(p,resent.rootPath+'/uploads/'+resent.assetId+'/commit',resent.commit,photos));
  expect((await db.prepare("SELECT COUNT(*) n FROM family_representative_assets WHERE family_id=? AND state='active'").bind(f).first())?.n).toBe(1);
 });
 it('does not publish when the expected slot revision changes before commit',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),a=await upload(p,f,r);
  const env={...beforeCommit(async()=>{await db.prepare('UPDATE family_representative_slots SET revision=9 WHERE family_id=?').bind(f).run();}),FAMILY_REPRESENTATIVE_PHOTO_RUNTIME_ENABLED:'YES'};
  const reply=await invoke(p,a.rootPath+'/uploads/'+a.assetId+'/commit',a.commit,env);
  expect(reply.data.error.code).toBe('revision_conflict');
  expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(f).first())?.n).toBe(0);
 });
 it('allows replacement at ten slots but rejects the eleventh; failed cleanup retains the charge',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),a=await upload(p,f,r);
  ok(await invoke(p,a.rootPath+'/uploads/'+a.assetId+'/commit',a.commit,photos));
  for(let i=0;i<9;i++)await db.prepare("INSERT INTO family_representative_slots VALUES (?,?,0,NULL,'active')").bind(f,crypto.randomUUID()).run();
  const next=await upload(p,f,r,a.slot,1);
  ok(await invoke(p,next.rootPath+'/uploads/'+next.assetId+'/commit',next.commit,photos));
  const extra={...a.reservation,operationId:crypto.randomUUID(),assetId:crypto.randomUUID(),slotId:crypto.randomUUID()};
  expect((await invoke(p,a.rootPath+'/uploads',extra,photos)).data.error.code).toBe('photo_slots_full');
  const replacement={...extra,slotId:a.slot,expectedRevision:2};
  expect((await invoke(p,a.rootPath+'/uploads',replacement,photos)).data.error.code).toBe('photo_cleanup_pending');
  const failing={...photos,MEDIA:new Proxy(photos.MEDIA!,{get(target,key){if(key==='delete')return async()=>{throw new Error('synthetic storage outage')};const v=Reflect.get(target,key);return typeof v==='function'?v.bind(target):v;}})};
  await cleanupFamilyRepresentativePhotos(failing);
  expect((await invoke(p,a.rootPath+'/uploads',replacement,photos)).data.error.code).toBe('photo_cleanup_pending');
  await cleanupFamilyRepresentativePhotos(photos);
  expect(await photos.MEDIA!.get(a.objectKey)).toBeNull();
  ok(await invoke(p,a.rootPath+'/uploads',replacement,photos),201);
  expect(await photos.MEDIA!.get(next.objectKey)).not.toBeNull();
 });
 it('retains committed receipts after lease expiration and retires a removed cat atomically',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),a=await upload(p,f,r);
  const path=a.rootPath+'/uploads/'+a.assetId+'/commit';
  const saved=ok(await invoke(p,path,a.commit,photos));
  await db.prepare('UPDATE family_representative_assets SET expires_at=1 WHERE asset_id=?').bind(a.assetId).run();
  expect(ok(await invoke(p,path,a.commit,photos))).toEqual(saved);
  const packet=await operation(p,r);
  ok(await invoke(p,`${root}/${f}/crypto/operations`,{...body(packet,1,1,packet.operationId),writeContract:{version:1,effects:[{kind:'retireCat',slotId:a.slot}]}}));
  expect((await invoke(p,a.rootPath+'/assets/'+a.assetId,undefined,photos)).data.error.code).toBe('photo_retired');
  await cleanupFamilyRepresentativePhotos(photos);
  expect(await photos.MEDIA!.get(a.objectKey)).toBeNull();
  expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(f).first())?.n).toBe(2);
 });

 it('reopens cleanup after a late PUT and keeps it pending when deletion fails',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f);
  const bytes=new Uint8Array(100).fill(7),assetId=crypto.randomUUID(),path=`${root}/${f}/representative-photos/uploads`;
  ok(await invoke(p,path,{schemaVersion:1,operationId:crypto.randomUUID(),slotId:crypto.randomUUID(),assetId,expectedRevision:0,expectedGeneration:1,keyEpoch:1,rosterHash:r.hash,ciphertextBytes:bytes.length,ciphertextSHA256:await sha256Base64url(bytes)},photos),201);
  const objectKey=(await db.prepare('SELECT object_key FROM family_representative_assets WHERE asset_id=?').bind(assetId).first<{object_key:string}>())!.object_key;
  const racing={...photos,MEDIA:new Proxy(photos.MEDIA!,{get(target,key){
   if(key==='put')return async(...args:Parameters<R2Bucket['put']>)=>{
    const result=await target.put(...args);
    await db.prepare("UPDATE family_representative_assets SET state='deleted' WHERE asset_id=?").bind(assetId).run();
    return result;
   };
   if(key==='delete')return async()=>{throw new Error('synthetic delete failure')};
   const value=Reflect.get(target,key);return typeof value==='function'?value.bind(target):value;
  }})};
  const request=await signed(p,path+'/'+assetId,bytes,undefined,'PUT');
  let reply:Response;try{reply=await route(request,racing)}catch(error){reply=errorResponse(error)}
  expect(reply.status).toBeGreaterThanOrEqual(400);
  expect((await db.prepare('SELECT state FROM family_representative_assets WHERE asset_id=?').bind(assetId).first())?.state).toBe('retired');
  await cleanupFamilyRepresentativePhotos(photos);
  expect(await photos.MEDIA!.get(objectKey)).toBeNull();
 });

 it('clears a photo atomically without retiring the cat slot',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),a=await upload(p,f,r);
  ok(await invoke(p,a.rootPath+'/uploads/'+a.assetId+'/commit',a.commit,photos));
  const packet=await operation(p,r);
  ok(await invoke(p,`${root}/${f}/crypto/operations`,{...body(packet,1,1,packet.operationId),writeContract:{version:1,effects:[{kind:'clearPhoto',slotId:a.slot}]}}));
  expect(await db.prepare('SELECT state,revision,asset_id FROM family_representative_slots WHERE slot_id=?').bind(a.slot).first()).toEqual({state:'active',revision:2,asset_id:null});
  await cleanupFamilyRepresentativePhotos(photos);
  const next=await upload(p,f,r,a.slot,2);ok(await invoke(p,next.rootPath+'/uploads/'+next.assetId+'/commit',next.commit,photos));
 });
 it('releases an expired never-committed slot and can reuse the same cat slot',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),a=await upload(p,f,r);
  await db.prepare('UPDATE family_representative_assets SET expires_at=1 WHERE asset_id=?').bind(a.assetId).run();
  await cleanupFamilyRepresentativePhotos(photos);
  expect((await db.prepare('SELECT state FROM family_representative_slots WHERE slot_id=?').bind(a.slot).first())?.state).toBe('retired');
  const next=await upload(p,f,r,a.slot,0);ok(await invoke(p,next.rootPath+'/uploads/'+next.assetId+'/commit',next.commit,photos));
 });
 it('retains dissolved photos for thirty days and keeps signed history until physical deletion succeeds',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),a=await upload(p,f,r);
  ok(await invoke(p,a.rootPath+'/uploads/'+a.assetId+'/commit',a.commit,photos));
  ok(await invoke(p,`${root}/${f}/dissolve`,{operationId:crypto.randomUUID(),expectedGeneration:1}));
  const now=(await db.prepare("SELECT recorded_at FROM family_notebook_governance_events WHERE family_id=? AND action='dissolve'").bind(f).first<number>('recorded_at'))!;
  await cleanupFamilyRepresentativePhotos(photos,now+30*86400-1);await cleanupDissolvedFamilyRosters(photos,now+30*86400-1);
  expect(await photos.MEDIA!.head(a.objectKey)).not.toBeNull();
  const failing={...photos,MEDIA:new Proxy(photos.MEDIA!,{get(target,key){if(key==='delete')return async()=>{throw Error('synthetic deletion failure')};const value=Reflect.get(target,key);return typeof value==='function'?value.bind(target):value;}})};
  await cleanupFamilyRepresentativePhotos(failing,now+30*86400);await cleanupDissolvedFamilyRosters(photos,now+30*86400);
  expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(f).first())?.n).toBe(1);
  await cleanupFamilyRepresentativePhotos(photos,now+30*86400);await cleanupDissolvedFamilyRosters(photos,now+30*86400);
  expect(await photos.MEDIA!.head(a.objectKey)).toBeNull();
  expect((await db.prepare('SELECT COUNT(*) n FROM family_notebook_crypto_operations WHERE family_id=?').bind(f).first())?.n).toBe(0);
  expect((await db.prepare('SELECT COUNT(*) n FROM family_representative_assets WHERE family_id=?').bind(f).first())?.n).toBe(0);
 });

 it('isolates a reused public asset ID from the old physical deletion target',async()=>{
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),a=await upload(p,f,r);
  // Simulate the completed physical/metadata cleanup before a later reservation reuses an ID.
  await photos.MEDIA!.delete(a.objectKey);
  await db.prepare('DELETE FROM family_representative_assets WHERE asset_id=?').bind(a.assetId).run();
  const reservation={...a.reservation,operationId:crypto.randomUUID()};
  ok(await invoke(p,a.rootPath+'/uploads',reservation,photos),201);
  const newKey=(await db.prepare('SELECT object_key FROM family_representative_assets WHERE asset_id=?').bind(a.assetId).first<{object_key:string}>())!.object_key;
  expect(newKey).not.toBe(a.objectKey);
  expect((await route(await signed(p,a.rootPath+'/uploads/'+a.assetId,new Uint8Array(100).fill(7),undefined,'PUT'),photos)).status).toBe(200);
  await photos.MEDIA!.delete(a.objectKey);
  expect((await photos.MEDIA!.head(newKey))?.size).toBe(100);
 });

 it('cannot restore representative bytes after identity deletion finishes during a PUT',async()=>{
  await photos.MEDIA!.put('group-identity-deletions/v1/control',JSON.stringify({sequence:0,requestId:''}));
  const p=await plusOwner(),f=await create(p),{r}=await initialize(p,f),bytes=new Uint8Array(100).fill(8),assetId=crypto.randomUUID();
  const path=`${root}/${f}/representative-photos/uploads`;
  ok(await invoke(p,path,{schemaVersion:1,operationId:crypto.randomUUID(),slotId:crypto.randomUUID(),assetId,expectedRevision:0,expectedGeneration:1,keyEpoch:1,rosterHash:r.hash,ciphertextBytes:bytes.length,ciphertextSHA256:await sha256Base64url(bytes)},photos),201);
  const objectKey=(await db.prepare('SELECT object_key FROM family_representative_assets WHERE asset_id=?').bind(assetId).first<{object_key:string}>())!.object_key;
  let reached!:()=>void,resume!:()=>void;
  const atBytes=new Promise<void>(r=>{reached=r;}),continueBytes=new Promise<void>(r=>{resume=r;});
  const racing={...photos,GROUP_IDENTITY_ERASURE_ENABLED:'YES',MEDIA:new Proxy(photos.MEDIA!,{get(target,key){
   if(key==='put')return async(...args:Parameters<R2Bucket['put']>)=>{
    if(args[0]===objectKey && !args[2]?.customMetadata?.scope){reached();await continueBytes;}
    return target.put(...args);
   };
   const value=Reflect.get(target,key);return typeof value==='function'?value.bind(target):value;
  }})};
  const uploadResult=(async()=>{try{return await route(await signed(p,path+'/'+assetId,bytes,undefined,'PUT'),racing)}catch(e){return errorResponse(e)}})();
  await atBytes;
  const deletion={...photos,GROUP_IDENTITY_ERASURE_ENABLED:'YES'},operationId=crypto.randomUUID(),receipt=randomBase64url(32);
  try{
   ok(await invoke(p,'/v3/group-identities/deletion-requests',{operationId,receipt},deletion),202);
   await advanceIdentityDeletion(deletion);
   const response=await route(new Request(`https://group.invalid/v3/group-identities/deletion-requests/${operationId}/status`,{headers:{Authorization:'Bearer '+receipt}}),deletion);
   expect((await response.json() as {state:string}).state).toBe('completed');
  }finally{resume();}
  expect((await uploadResult).status).toBeGreaterThanOrEqual(400);
  expect(await photos.MEDIA!.head(objectKey)).toBeNull();
 });

});


describe('signed notebook participation boundaries',()=>{
 it('carries verified admissions, rejects backfill and environment substitution without restricting old history',async()=>{
  const a=await person(),b=await person(),f=crypto.randomUUID(),ma=await member(a,f),mb=await member(b,f);
  const first=await packet(a,f,[ma]);
  async function proof(r:VerifiedFamilyCryptoRoster,personId:string,admissionEpoch:number){
   const p={environment:'staging',familyId:f,personId,admissionEpoch,rosterHash:r.hash,signerDeviceId:a.deviceId,signature:''};
   p.signature=await sign(a.signing.privateKey,familyParticipationBytes(p));return p;
  }
  first.packet.participationProofs=[await proof(first,a.id,1)];
  await verifyFamilyRoster(first.packet);await validateFamilyParticipationTransition(first,undefined,'staging','YES');
  await expect(validateFamilyParticipationTransition(first,undefined,'staging','NO')).rejects.toThrow();
  const next=await packet(a,f,[ma,mb],first);
  next.packet.participationProofs=[await proof(next,a.id,1),await proof(next,b.id,2)];
  await verifyFamilyRoster(next.packet,first);await validateFamilyParticipationTransition(next,first,'staging','YES');
  await expect(validateFamilyParticipationTransition(next,first,'production','YES')).rejects.toThrow();
  next.packet.participationProofs=[await proof(next,b.id,1)];
  await expect(validateFamilyParticipationTransition(next,first,'staging','YES')).rejects.toThrow();
  const legacy:VerifiedFamilyCryptoRoster={...first,packet:{...first.packet}};delete legacy.packet.participationProofs;
  next.packet.participationProofs=[await proof(next,a.id,1)];
  await expect(validateFamilyParticipationTransition(next,legacy,'staging','YES')).rejects.toThrow();
  next.packet.participationProofs=[];await validateFamilyParticipationTransition(next,legacy,'staging','YES');
 });
});

it('keeps the family creation clock even when the first photo comes from another region', async()=>{
  const family=await create(await plusOwner());
  const clock=()=>db.prepare('SELECT zone,day,resets_at FROM family_photo_quota_clock WHERE family_id=?')
    .bind(family).first<{zone:string;day:number;resets_at:number}>();
  const first=(await clock())!;
  expect(first.zone).toBe('Asia/Tokyo');
  await (await familyQuotaClock(db,'photo',family,first.resets_at-1,'America/Los_Angeles')).run();
  expect(await clock()).toEqual(first);
  await (await familyQuotaClock(db,'photo',family,first.resets_at,'America/New_York')).run();
  expect((await clock())!.resets_at).toBe(first.resets_at+86400);
});

// 452's relay does not upsert either clock. Exercise the insert triggers directly.
it('rolls expired notebook and photo limits forward on legacy writes without a second allowance', async()=>{
  const a=await plusOwner(), f=await create(a);
  await initialize(a,f);
  const now=Math.floor(Date.now()/1000), day=Math.floor(now/86400), end=now-60;
  await db.prepare("INSERT OR REPLACE INTO family_person_quota_clock VALUES (?,?,?,'Asia/Tokyo','America/Chicago')")
    .bind(a.id,day-1,end).run();
  await db.prepare("UPDATE family_photo_quota_clock SET day=?,resets_at=? WHERE family_id=?")
    .bind(day-1,end,f).run();
  await db.prepare('INSERT INTO family_notebook_daily_usage VALUES (?,?,1,2)').bind(a.id,day-1).run();
  await db.prepare('INSERT INTO family_representative_daily_usage VALUES (?,?,20)').bind(f,day-1).run();
  const append=(i:number)=>db.prepare("INSERT INTO family_notebook_crypto_operations VALUES (?,?,?,1,?,?,'{}')")
    .bind(f,i,crypto.randomUUID(),a.id,a.deviceId).run();
  const slot=crypto.randomUUID();
  await db.prepare("INSERT INTO family_representative_slots VALUES (?,?,0,NULL,'active')").bind(f,slot).run();
  const upload=()=>db.prepare("INSERT INTO family_representative_assets VALUES (?,?,?,?,?,?,1,1,'h',?,100,'hash','reserved',?,?,'req')")
    .bind(crypto.randomUUID(),f,slot,crypto.randomUUID(),a.id,a.deviceId,crypto.randomUUID(),now,now+600).run();
  await db.prepare('UPDATE family_notebook_quota_policy SET enabled=1,daily_operations=1 WHERE singleton=1').run();
  try {
    await append(1);
    await expect(append(2)).rejects.toThrow(/family_quota_daily_operations/);
    expect(await db.prepare('SELECT day,resets_at,next_zone FROM family_person_quota_clock WHERE person_id=?').bind(a.id).first())
      .toEqual({day,resets_at:end+86400,next_zone:'America/Chicago'});
    await upload();
    expect(await db.prepare('SELECT uploads FROM family_representative_daily_usage WHERE family_id=? AND day=?').bind(f,day).first('uploads')).toBe(1);
    expect(await db.prepare('SELECT uploads FROM family_representative_daily_usage WHERE family_id=? AND day=?').bind(f,day-1).first('uploads')).toBe(20);
    await db.prepare("UPDATE family_representative_assets SET state='deleted' WHERE family_id=?").bind(f).run();
    await db.prepare('UPDATE family_representative_daily_usage SET uploads=20 WHERE family_id=? AND day=?').bind(f,day).run();
    await expect(upload()).rejects.toThrow(/photo_daily_limit/);
  } finally {
    await db.prepare('UPDATE family_notebook_quota_policy SET enabled=0,daily_operations=10000 WHERE singleton=1').run();
  }
});
