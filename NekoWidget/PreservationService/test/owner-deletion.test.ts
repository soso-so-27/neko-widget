import { env } from 'cloudflare:workers';
import { describe, expect, it, vi } from 'vitest';
import { DurableAuth } from '../src/auth';
import { randomToken, sha256, type KeyCustody } from '../src/contracts';
import { OwnerDeletionJournal } from '../src/owner-deletion-journal';
import { OwnerDeletionExecutor, OwnerDeletionRequests } from '../src/owner-deletion';
import { inspectOwnerD1Residue } from '../src/owner-d1-residue';
import type { S3RecoveryCopy, RecoveryVersion } from '../src/s3-recovery-copy';
import { route } from '../src/index';
import { RecoveryWriteLease } from '../src/recovery-write-lease';
import { OwnerQuarantineRestore } from '../src/owner-quarantine-restore';
import { insertOwnerWork } from './owner-work-fixture';
import { MembershipLinks } from '../src/membership-links';

const { DB: db, ARCHIVE: bucket } = env as unknown as { DB: D1Database; ARCHIVE: R2Bucket };
const now = () => 100_000;
const keys: KeyCustody = {
  async seal(bytes) { return bytes.slice(); },
  async open(bytes) { return bytes.slice(); },
};

async function fixture(enabled = true) {
  await db.prepare('UPDATE pa_recovery_write_policy SET owner_snapshot_required=0 WHERE singleton=1').run();
  await bucket.put('__owner_deletion/v1/format.json', '{"version":1}');
  const journal = new OwnerDeletionJournal(bucket);
  const auth = new DurableAuth({ db, keys, identityIndexSecret: 'd'.repeat(64), now, ownerDeletion: journal });
  const identity = { issuer: 'https://appleid.apple.com', subject: crypto.randomUUID(), refreshToken: 'synthetic-only' };
  const session = await auth.establish(identity);
  const receipt = randomToken();
  const requests = new OwnerDeletionRequests({ db, journal, auth, now });
  const versions: RecoveryVersion[] = [];
  const recovery = { async listOwnerVersionsPage(ownerId: string) {
    return { versions: versions.filter(v => v.key.startsWith(`recovery/v1/${ownerId}/`)), nextCursor: null };
  } } as S3RecoveryCopy;
  const revokeRefreshToken = vi.fn(async (_token: string) => {});
  const deleteVersion = vi.fn(async (ownerId: string, item: RecoveryVersion) => {
    expect(item.key).toMatch(new RegExp(`^recovery/v1/${ownerId}/`));
    const index = versions.findIndex(v => v.key === item.key && v.versionId === item.versionId);
    if (index >= 0) versions.splice(index, 1);
  });
  const executor = new OwnerDeletionExecutor({ enabled, db, bucket, journal, now,
    recovery, keys, revokeRefreshToken, versionPurge: { requestExactVersionDeletion: deleteVersion } });
  return { journal, auth, identity, session, receipt, requests, versions, executor, revokeRefreshToken, deleteVersion };
}

async function finish(executor: OwnerDeletionExecutor, ownerId: string) {
  for (let attempt = 0; attempt < 60; attempt++) {
    if (await executor.step(ownerId) === 'completed') return;
  }
  throw new Error('deletion did not finish');
}

describe('explicit owner-requested deletion', () => {
  it.each(['cursor', 'pa_tool_metadata_batches', 'pa_owner_delta_work', 'pa_owner_delta_nodes'] as const)
    ('blocks the old owner DELETE with %s residue and lets the current eraser clear it', async residueKind => {
      const f = await fixture(); const owner = f.session.ownerId;
      await f.requests.request(f.session.token, f.receipt);
      // Advance the real current executor only to the old final DELETE boundary.
      // All older child rows are gone; deletion authority remains real D1 state.
      let ready = false;
      for (let attempt = 0; attempt < 60; attempt++) {
        const residue = await inspectOwnerD1Residue(db, owner);
        if (residue.contentTotal === 1 && residue.content.pa_owners === 1) { ready = true; break; }
        expect(await f.executor.step(owner)).toBe('processing');
      }
      expect(ready).toBe(true);
      const request = await f.journal.request(owner);
      expect(request).not.toBeNull();
      expect(await db.prepare('SELECT owner_id FROM pa_owner_requested_erasing_authority WHERE owner_id=?')
        .bind(owner).first()).toEqual({ owner_id: owner });
      if (residueKind === 'cursor') {
        await db.prepare('UPDATE pa_retention_scan_cursor SET last_owner_id=?,revision=7,retry_pending=1 WHERE singleton=1')
          .bind(owner).run();
      } else {
        await insertOwnerWork(db, owner);
        for (const table of ['pa_tool_metadata_batches', 'pa_owner_delta_work', 'pa_owner_delta_nodes']) {
          if (table !== residueKind) await db.prepare(`DELETE FROM ${table} WHERE owner_id=?`).bind(owner).run();
        }
      }
      // Same final owner DELETE used by the old owner-requested executor.
      await expect(db.prepare(`DELETE FROM pa_owners WHERE rowid IN
        (SELECT rowid FROM pa_owners WHERE owner_id=? LIMIT 128)
        AND EXISTS(SELECT 1 FROM pa_owner_requested_erasing_authority WHERE owner_id=? AND request_id=?)`)
        .bind(owner, owner, request!.requestId).run())
        .rejects.toThrow(residueKind === 'cursor' ? 'RETENTION_SCAN_CURSOR_NOT_CLEARED' : 'FOREIGN KEY');
      expect(await db.prepare('SELECT owner_id FROM pa_owners WHERE owner_id=?').bind(owner).first())
        .toEqual({ owner_id: owner });
      expect(await f.requests.status(owner, f.receipt)).toEqual({ state: 'processing' });
      await finish(f.executor, owner);
      expect(await f.requests.status(owner, f.receipt)).toEqual({ state: 'completed' });
      expect((await inspectOwnerD1Residue(db, owner)).contentTotal).toBe(0);
      if (residueKind === 'cursor') {
        expect(await db.prepare('SELECT revision,last_owner_id,retry_pending FROM pa_retention_scan_cursor').first())
          .toEqual({ revision: 8, last_owner_id: '', retry_pending: 0 });
      }
    });

  it('visits later requests when the first batch remains blocked', async () => {
    const f = await fixture();
    for (let i = 0; i < 12; i++) {
      await f.journal.prepare({ version: 1, ownerId: crypto.randomUUID(), requestId: crypto.randomUUID(),
        receiptHash: await sha256(randomToken()), ownerEpoch: 1, requestedAt: now() });
    }
    const first = await f.journal.pending(10);
    expect(first).toHaveLength(10);
    for (const request of first) await f.journal.markAttempt(request.ownerId);
    const next = await f.journal.pending(10);
    const visited = new Set([...first, ...next].map(r => r.ownerId));
    expect(visited.size).toBe(12);
    expect(new Set(next.map(r => r.ownerId)).size).toBe(next.length);
  });

  it('requires explicit confirmation and derives ownership from a session, not a submitted ID', async () => {
    const f = await fixture();
    const services = { auth: f.auth, ownerDeletion: f.requests } as Parameters<typeof route>[1];
    const request = (body: unknown) => new Request('https://local/v1/account-deletion', {
      method: 'POST', headers: { authorization: `Bearer ${f.session.token}`, 'content-type': 'application/json' }, body: JSON.stringify(body) });
    await expect(route(request({ confirmation: 'delete-service-account', receipt: f.receipt, ownerId: crypto.randomUUID() }), services))
      .rejects.toMatchObject({ code: 'INVALID_REQUEST' });
    await expect(route(request({ receipt: f.receipt }), services)).rejects.toMatchObject({ code: 'INVALID_REQUEST' });
    await expect(route(request({ confirmation: 'delete-service-account', receipt: f.receipt }), services))
      .rejects.toMatchObject({ code: 'INVALID_REQUEST' });
    expect(await f.journal.request(f.session.ownerId)).toBeNull();
    // The signed challenge itself is exercised in device-sessions.integration.
    vi.spyOn(f.auth.devices, 'authorizeOwnerDeletion').mockResolvedValueOnce(undefined);
    const result = await route(request({ confirmation: 'delete-service-account', receipt: f.receipt,
      challengeId: randomToken(), deviceProof: 'synthetic-test-proof' }), services);
    expect(result.status).toBe(202);
    await expect(f.auth.requireSession(f.session.token)).rejects.toThrow();
    expect(await f.requests.status(f.session.ownerId, f.receipt)).toEqual({ state: 'processing' });
    await expect(f.requests.status(f.session.ownerId, randomToken())).rejects.toMatchObject({ code: 'OWNER_DELETION_NOT_FOUND' });
  });

  it('blocks old login/session state when a request survived a D1 rollback, before any deletion', async () => {
    const f = await fixture();
    await f.journal.prepare({ version: 1, ownerId: f.session.ownerId, requestId: crypto.randomUUID(),
      receiptHash: await sha256(f.receipt), ownerEpoch: 1, requestedAt: now() });
    // D1 is still the old active image, as in a lost response/rollback.
    await expect(f.auth.requireSession(f.session.token)).rejects.toMatchObject({ code: 'OWNER_DELETION_PENDING' });
    await expect(f.auth.establish(f.identity)).rejects.toMatchObject({ code: 'OWNER_DELETION_PENDING' });
    expect(f.revokeRefreshToken).not.toHaveBeenCalled();
    const write = vi.fn(async () => {});
    await expect(new RecoveryWriteLease(db, now, f.journal).withOwnerWrite(f.session.ownerId, write))
      .rejects.toMatchObject({ code: 'OWNER_DELETION_PENDING' });
    expect(write).not.toHaveBeenCalled();
    const restore = new OwnerQuarantineRestore({} as never, {} as never, db, bucket,
      {} as never, f.journal);
    await expect(restore.restore(f.session.ownerId, now())).rejects.toMatchObject({ code: 'OWNER_DELETION_PENDING' });
  });

  it('erases all cloud versions and D1 content, resumes after interruption, leaves the other owner intact', async () => {
    const f = await fixture();
    const other = await f.auth.establish({ ...f.identity, subject: crypto.randomUUID() });
    await insertOwnerWork(db, f.session.ownerId);
    await insertOwnerWork(db, other.ownerId);
    await db.prepare('UPDATE pa_retention_scan_cursor SET last_owner_id=?,revision=7,retry_pending=1 WHERE singleton=1')
      .bind(f.session.ownerId).run();
    const exportLease = crypto.randomUUID();
    await db.prepare(`UPDATE pa_owners SET http_request_count=30,
      http_request_minute=CAST(unixepoch()/60 AS INTEGER),export_lease_id=?,export_lease_expires_at=?
      WHERE owner_id IN (?,?)`).bind(exportLease, Date.now() + 60_000, f.session.ownerId, other.ownerId).run();
    const photo = `personal/${f.session.ownerId}/${crypto.randomUUID()}/${crypto.randomUUID()}`;
    const otherPhoto = `personal/${other.ownerId}/${crypto.randomUUID()}/${crypto.randomUUID()}`;
    await bucket.put(photo, 'encrypted-photo');
    await bucket.put(otherPhoto, 'other-encrypted-photo');
    const key = `recovery/v1/${f.session.ownerId}/photo/${crypto.randomUUID()}`;
    f.versions.push({ key, versionId: 'old', deleteMarker: false, bytes: 4 },
      { key, versionId: 'current', deleteMarker: false, bytes: 8 },
      { key, versionId: 'marker', deleteMarker: true, bytes: null },
      { key: `recovery/v1/${other.ownerId}/photo/${crypto.randomUUID()}`, versionId: 'other', deleteMarker: false, bytes: 6 });
    await db.prepare('INSERT INTO pa_membership_links(owner_id,billing_account_id,created_at) VALUES(?,?,?)')
      .bind(f.session.ownerId, crypto.randomUUID(), now()).run();
    const [toolIndex, toolPhoto, claimedPart] = [crypto.randomUUID(), crypto.randomUUID(), crypto.randomUUID()];
    for (const id of [toolIndex, toolPhoto, claimedPart]) {
      await db.prepare(`INSERT INTO pa_records(owner_id,record_id,revision,initial_fingerprint,initial_operation,
        metadata,photo_bytes,quota_bytes) VALUES(?,?,1,?,?,?,0,1)`)
        .bind(f.session.ownerId, id, 'a'.repeat(64), crypto.randomUUID(), new Uint8Array([1]).buffer).run();
    }
    await db.prepare('INSERT INTO pa_tool_snapshot_references(owner_id,snapshot_id,part_id) VALUES(?,?,?)')
      .bind(f.session.ownerId, toolIndex, toolPhoto).run();
    await db.prepare('INSERT INTO pa_tool_part_delete_claims(owner_id,part_id) VALUES(?,?)')
      .bind(f.session.ownerId, claimedPart).run();
    await db.prepare(`INSERT INTO pa_owner_recovery_versions(owner_id,generation,
      object_key,version_id,sha256,bytes,confirmed_at)
      SELECT owner_id,generation,'recovery/v1/'||owner_id||'/owner/'||?,
        'synthetic-snapshot',?,1,? FROM pa_owner_recovery_generations`)
      .bind(crypto.randomUUID(), 'a'.repeat(64), now()).run();
    await db.prepare('UPDATE pa_recovery_write_policy SET owner_snapshot_required=1 WHERE singleton=1').run();
    await f.requests.request(f.session.token, f.receipt);
    await f.executor.step(f.session.ownerId);
    expect(f.revokeRefreshToken).toHaveBeenCalledOnce();
    expect(await f.requests.status(f.session.ownerId, f.receipt)).toEqual({ state: 'processing' });
    // The same durable request restarts without a new login or new confirmation.
    await finish(f.executor, f.session.ownerId);
    expect(f.revokeRefreshToken).toHaveBeenCalledOnce();
    expect(f.deleteVersion).toHaveBeenCalledTimes(3);
    expect(await bucket.head(photo)).toBeNull();
    expect(await bucket.head(otherPhoto)).not.toBeNull();
    expect(f.versions).toHaveLength(1);
    expect(await f.auth.requireSession(other.token)).toMatchObject({ ownerId: other.ownerId });
    const residue = await inspectOwnerD1Residue(db, f.session.ownerId);
    expect(await db.prepare('SELECT http_request_count FROM pa_owners WHERE owner_id=?')
      .bind(f.session.ownerId).first()).toBeNull();
    expect(await db.prepare('SELECT http_request_count,export_lease_id FROM pa_owners WHERE owner_id=?')
      .bind(other.ownerId).first()).toEqual({ http_request_count: 30, export_lease_id: exportLease });
    expect(residue.contentTotal).toBe(0);
    expect(residue.content.pa_tool_snapshot_references).toBe(0);
    expect(residue.content.pa_tool_part_delete_claims).toBe(0);
    const otherResidue = await inspectOwnerD1Residue(db, other.ownerId);
    for (const table of ['pa_tool_metadata_batches', 'pa_owner_delta_work', 'pa_owner_delta_nodes']) {
      expect(residue.content[table]).toBe(0);
      expect(otherResidue.content[table]).toBe(1);
    }
    expect(residue.recoveryRepairCursors.pa_retention_scan_cursor).toBe(0);
    expect(await db.prepare('SELECT last_owner_id,revision,retry_pending FROM pa_retention_scan_cursor WHERE singleton=1').first())
      .toEqual({ last_owner_id: '', revision: 8, retry_pending: 0 });
    expect(residue.purgeWorkTotal).toBe(0);
    expect(await f.requests.status(f.session.ownerId, f.receipt)).toEqual({ state: 'completed' });
    await expect(f.journal.assertNotRequested(f.session.ownerId)).rejects.toThrow();
  });

  it('retains credentials and cloud data when Apple revocation fails, then resumes', async () => {
    const f = await fixture();
    await f.requests.request(f.session.token, f.receipt);
    f.revokeRefreshToken.mockRejectedValueOnce(new Error('synthetic Apple outage'));
    await expect(f.executor.step(f.session.ownerId)).rejects.toThrow();
    expect(await db.prepare('SELECT 1 FROM pa_identity_credentials WHERE owner_id=?').bind(f.session.ownerId).first()).not.toBeNull();
    expect(f.deleteVersion).not.toHaveBeenCalled();
    expect(await f.requests.status(f.session.ownerId, f.receipt)).toEqual({ state: 'processing' });
    await finish(f.executor, f.session.ownerId);
  });

  it('releases the purchase after verified cloud erasure, before clearing the old D1 records', async () => {
    const f = await fixture();
    const oldOwner = f.session.ownerId;
    const next = await f.auth.establish({ ...f.identity, subject: crypto.randomUUID() });
    const account = crypto.randomUUID();
    const verify = vi.fn(async () => {});
    const links = new MembershipLinks({ db, auth: f.auth, now, audience: 'local-preservation-v1',
      authority: { verify, status: async () => 'active' } });
    const proof = { billingKeyId: 'a'.repeat(22), nonce: 'b'.repeat(22), signature: 'c'.repeat(86), timestamp: '1800000000' };
    const link = async (token: string) => {
      const { challenge } = await links.issue(token, account);
      return links.complete(token, challenge.challengeId, proof);
    };
    const currentLink = () => db.prepare('SELECT owner_id FROM pa_membership_links WHERE billing_account_id=?')
      .bind(account).first<{ owner_id: string }>();
    await link(f.session.token);
    await expect(link(next.token)).rejects.toMatchObject({ code: 'MEMBERSHIP_LINK_CONFLICT' });
    const record = crypto.randomUUID();
    await db.prepare(`INSERT INTO pa_records(owner_id,record_id,revision,initial_fingerprint,initial_operation,metadata)
      VALUES(?,?,1,?,?,?)`).bind(oldOwner, record, 'a'.repeat(64), crypto.randomUUID(), new Uint8Array([1]).buffer).run();
    f.versions.push({ key: `recovery/v1/${oldOwner}/owner/${crypto.randomUUID()}`,
      versionId: 'still-present', bytes: 3, deleteMarker: false });
    await f.requests.request(f.session.token, f.receipt);
    f.deleteVersion.mockImplementationOnce(async () => {});
    await f.executor.step(oldOwner);
    expect(await currentLink()).toEqual({ owner_id: oldOwner });
    await expect(link(next.token)).rejects.toMatchObject({ code: 'MEMBERSHIP_LINK_CONFLICT' });
    await f.executor.step(oldOwner);
    expect(await currentLink()).toEqual({ owner_id: oldOwner });
    await f.executor.step(oldOwner);
    expect(await currentLink()).toBeNull();
    expect(await f.requests.status(oldOwner, f.receipt)).toEqual({ state: 'processing' });
    await expect(f.auth.requireSession(f.session.token)).rejects.toMatchObject({ status: 401 });
    expect(await db.prepare('SELECT owner_id FROM pa_records WHERE record_id=?').bind(record).first())
      .toEqual({ owner_id: oldOwner });
    verify.mockRejectedValueOnce(new Error('invalid proof'));
    await expect(link(next.token)).rejects.toThrow('invalid proof');
    await expect(link(next.token)).resolves.toEqual({ linked: true });
    await finish(f.executor, oldOwner);
    expect(await currentLink()).toEqual({ owner_id: next.ownerId });
    expect(await db.prepare('SELECT owner_id FROM pa_records WHERE record_id=?').bind(record).first()).toBeNull();
  });

  it('does not discard an old uncertain write lease to make deletion finish', async () => {
    const f = await fixture();
    await db.prepare('INSERT INTO pa_recovery_write_leases(write_id,owner_id,started_at) VALUES(?,?,1)')
      .bind(crypto.randomUUID(), f.session.ownerId).run();
    await f.requests.request(f.session.token, f.receipt);
    const blocked = vi.fn();
    expect(await f.executor.step(f.session.ownerId, { blocked, progress() {} })).toBe('waiting');
    expect(blocked).toHaveBeenCalledExactlyOnceWith('write-lease');
    expect(f.revokeRefreshToken).not.toHaveBeenCalled();
    expect(f.deleteVersion).not.toHaveBeenCalled();
  });

  it('does not claim completion when a successful S3 DELETE leaves a listed version', async () => {
    const f = await fixture();
    f.versions.push({ key: `recovery/v1/${f.session.ownerId}/owner/${crypto.randomUUID()}`,
      versionId: 'still-present', bytes: 3, deleteMarker: false });
    f.deleteVersion.mockImplementation(async () => {});
    await f.requests.request(f.session.token, f.receipt);
    await f.executor.step(f.session.ownerId);
    await f.executor.step(f.session.ownerId);
    expect(await f.requests.status(f.session.ownerId, f.receipt)).toEqual({ state: 'processing' });
    expect(await db.prepare('SELECT 1 FROM pa_identity_credentials WHERE owner_id=?').bind(f.session.ownerId).first()).not.toBeNull();
  });

  it('fails closed if the external journal has been lost', async () => {
    const f = await fixture();
    await bucket.delete('__owner_deletion/v1/format.json');
    await expect(f.auth.requireSession(f.session.token)).rejects.toMatchObject({ code: 'OWNER_DELETION_UNAVAILABLE' });
    expect(f.deleteVersion).not.toHaveBeenCalled();
  });

  it('keeps the executor disabled without its explicit enable switch', async () => {
    const f = await fixture(false);
    await f.requests.request(f.session.token, f.receipt);
    await expect(f.executor.step(f.session.ownerId)).rejects.toMatchObject({ code: 'OWNER_DELETION_DISABLED' });
    expect(f.revokeRefreshToken).not.toHaveBeenCalled();
    expect(f.deleteVersion).not.toHaveBeenCalled();
  });

  it('stops on a newly appeared version rather than expanding the sealed deletion plan', async () => {
    const f = await fixture();
    await bucket.put(`personal/${f.session.ownerId}/${crypto.randomUUID()}/${crypto.randomUUID()}`, 'ciphertext');
    await f.requests.request(f.session.token, f.receipt);
    await f.executor.step(f.session.ownerId);
    f.versions.push({ key: `recovery/v1/${f.session.ownerId}/photo/${crypto.randomUUID()}`,
      versionId: 'unplanned', bytes: 1, deleteMarker: false });
    await expect(f.executor.step(f.session.ownerId)).rejects.toMatchObject({ code: 'OWNER_DELETION_UNAVAILABLE' });
    expect(f.deleteVersion).not.toHaveBeenCalled();
    expect(await f.requests.status(f.session.ownerId, f.receipt)).toEqual({ state: 'processing' });
  });
});
it('keeps the stuck clock through retries and advances it only after verified remaining work falls', async () => {
  const f = await fixture();
  await f.requests.request(f.session.token, f.receipt);
  const request = (await f.journal.request(f.session.ownerId))!;
  const t = request.requestedAt;
  const cloud = (remaining: number) => ({ phase: 'cloud' as const, remaining });
  const database = (remaining: number) => ({ phase: 'database' as const, remaining });
  expect(await f.journal.observeProgress(request, cloud(3), t + 1)).toBe(t);
  expect(await f.journal.observeProgress(request, cloud(3), t + 3_600_000)).toBe(t);
  expect(await f.journal.observeProgress(request, undefined, t + 3_600_100)).toBe(t);
  expect(await f.journal.observeProgress(request, cloud(2), t + 3_600_200)).toBe(t + 3_600_200);
  expect(await f.journal.observeProgress(request, cloud(4), t + 3_600_300)).toBe(t + 3_600_200);
  expect(await f.journal.observeProgress(request, database(8), t + 3_600_400)).toBe(t + 3_600_400);
  expect(await f.journal.observeProgress(request, cloud(1), t + 3_600_500)).toBe(t + 3_600_400);
});
