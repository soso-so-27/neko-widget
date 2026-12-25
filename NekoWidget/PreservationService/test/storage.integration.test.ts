import { env } from 'cloudflare:workers';
import type { D1Migration } from 'cloudflare:test';
import { expect, it } from 'vitest';
import { DurableAuth } from '../src/auth';
import { ArchiveStore, cleanupArchive } from '../src/storage';
import { encodePhoto } from '../src/documents';
import { randomToken, ServiceError, sha256, type ArchiveDocument, type KeyCustody } from '../src/contracts';
import { RecordRecoveryCopy } from '../src/record-recovery-copy';
import { OwnerRecoveryCopy } from '../src/owner-recovery-copy';
import { type RecoveryObject, type RecoveryVersion, type RecoveryVersionCursor, S3RecoveryCopy } from '../src/s3-recovery-copy';
import { OwnerArchiveRecovery } from '../src/owner-archive-recovery';
import { RecordPhysicalDeletion, type RecordDeletionJob } from '../src/record-physical-deletion';
import { QueuedRecordErasure } from '../src/queued-record-erasure';
import { envelopeKeyCustody } from '../src/key-custody';
import { syntheticKeyAuthority } from './key-fixture';
import worker, { route, type Services, type Env } from '../src/index';
import { PilotControl } from '../src/pilot-control';
import { IntakeControl } from '../src/intake-control';

const binding = env as unknown as { DB: D1Database; ARCHIVE: R2Bucket };
const photo = new Uint8Array([255, 216, 255, 217]); // Synthetic, injected validator; not a real JPEG test.
const document: ArchiveDocument = { formatVersion: 1, text: 'ひざで寝た日', capturedAt: '2023-03-02T05:00:00.000Z',
  writtenAt: null, updatedAt: null, catNames: ['むぎ', 'そら'], photoFile: 'photo.jpg' };

async function fixture(overrides: { quotaBytes?: number; maximumRecords?: number; keys?: KeyCustody } = {}) {
  await binding.DB.prepare(`UPDATE pa_recovery_write_policy SET delete_intent_required=0
    WHERE singleton=1`).run();
  let now = 1_790_035_200_000;
  let state: 'active' | 'expired' | 'unknown' | 'grace' = 'active';
  const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
  const keys: KeyCustody = overrides.keys ?? {
    async seal(value, context) {
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const cipher = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: new TextEncoder().encode(JSON.stringify(context)) }, key, value as BufferSource);
      const output = new Uint8Array(12 + cipher.byteLength); output.set(iv); output.set(new Uint8Array(cipher), 12); return output;
    },
    async open(value, context) {
      return new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: value.slice(0, 12),
        additionalData: new TextEncoder().encode(JSON.stringify(context)) }, key, value.slice(12)));
    },
  };
  const authOptions = { db: binding.DB, keys, identityIndexSecret: randomToken(), now: () => now };
  const auth = new DurableAuth(authOptions);
  const identity = { issuer: 'https://appleid.apple.com', subject: crypto.randomUUID(), refreshToken: randomToken() };
  const session = await auth.establish(identity);
  const options = { db: binding.DB, bucket: binding.ARCHIVE, keys, auth, now: () => now,
    membership: { status: async () => state }, photos: { validateJPEG: async () => true },
    quotaBytes: overrides.quotaBytes ?? 100_000, maximumRecords: overrides.maximumRecords ?? 100 };
  const archive = new ArchiveStore(options);
  const request = (patch: Record<string, unknown> = {}) => ({ expectedRevision: null, consentVersion: 'managed-preservation-v1',
    document, photoBase64: encodePhoto(photo), ...patch });
  return { auth, authOptions, identity, session, archive, options, request,
    setState(value: typeof state) { state = value; }, setNow(value: number) { now = value; } };
}

async function pilotFixture() {
  const f = await fixture();
  const identity = await binding.DB.prepare('SELECT identity_key FROM pa_owners WHERE owner_id=?')
    .bind(f.session.ownerId).first<{ identity_key: string }>();
  const now = f.options.now();
  await binding.DB.prepare(`UPDATE pa_pilot_control SET enabled=1,starts_at=?,ends_at=?,
    reviewed_at=?,valid_until=?,forecast_yen=1718 WHERE singleton=1`)
    .bind(now, now + 7 * 86_400_000, now, now + 86_400_000).run();
  const pilot = new PilotControl(binding.DB, f.options.now, 'YES', JSON.stringify([identity!.identity_key]));
  let billingCalls = 0;
  const options = { ...f.options, pilotStorageAccess: pilot, recovery: syntheticRecovery(f.options.keys).recovery,
    membership: { status: async (): Promise<'unknown'> => { billingCalls++; throw new Error('Apple purchase unavailable'); } } };
  return { ...f, pilot, options, archive: new ArchiveStore(options), billingCalls: () => billingCalls };
}

it('saves and restores for the same approved pilot identity without creating billing rights', async () => {
  const f = await pilotFixture(); const id = crypto.randomUUID();
  expect(await f.archive.put(f.session.token, id, f.request())).toEqual({ recordId: id, revision: 1 });
  await f.auth.revokeSession(f.session.token);
  const fresh = await f.auth.establish(f.identity);
  expect(fresh.ownerId).toBe(f.session.ownerId);
  const restored = await f.archive.read(fresh.token, id);
  expect(restored.document).toEqual(document);
  expect(restored.photoBase64).toBe(encodePhoto(photo));
  expect(f.billingCalls()).toBe(0);
  expect((await binding.DB.prepare('SELECT count(*) total FROM pa_membership_links').first())?.total).toBe(0);
  const stranger = await f.auth.establish({ ...f.identity, subject: crypto.randomUUID() });
  await expect(f.archive.read(stranger.token, id)).rejects.toMatchObject({ code: 'RECORD_NOT_FOUND' });
  await expect(f.archive.put(stranger.token, crypto.randomUUID(), f.request())).rejects.toThrow('Apple purchase unavailable');
});

it('stops a pilot save atomically if the operator pauses intake during object storage', async () => {
  const f = await pilotFixture(); const id = crypto.randomUUID();
  const bucket = new Proxy(binding.ARCHIVE, { get(target, property) {
    if (property === 'put') return async (...args: Parameters<R2Bucket['put']>) => {
      const saved = await target.put(...args);
      await binding.DB.prepare('UPDATE pa_pilot_control SET enabled=0 WHERE singleton=1').run();
      return saved;
    };
    const value = Reflect.get(target, property); return typeof value === 'function' ? value.bind(target) : value;
  } });
  await expect(new ArchiveStore({ ...f.options, bucket }).put(f.session.token, id, f.request()))
    .rejects.toMatchObject({ code: 'REVISION_CONFLICT' });
  expect(await binding.DB.prepare('SELECT 1 FROM pa_records WHERE record_id=?').bind(id).first()).toBeNull();
  expect(f.billingCalls()).toBe(0);
});

function syntheticRecovery(keys: KeyCustody) {
  const objects = new Map<string, Uint8Array>();
  const references: RecoveryObject[] = [];
  let rejectWrites = false;
  let rejectKind: 'photo' | 'record' | 'manifest' | null = null;
  let manifestWritesBeforeFailure: number | null = null;
  const s3 = {
    async putVersioned(key: string, value: Uint8Array): Promise<RecoveryObject> {
      if (rejectWrites || (rejectKind && key.includes(`/${rejectKind}/`))) throw new Error('S3 unavailable');
      if (key.includes('/manifest/') && manifestWritesBeforeFailure !== null) {
        if (manifestWritesBeforeFailure === 0) throw new Error('S3 manifest unavailable');
        manifestWritesBeforeFailure -= 1;
      }
      const sha256 = [...new Uint8Array(await crypto.subtle.digest('SHA-256', value as BufferSource))]
        .map(byte => byte.toString(16).padStart(2, '0')).join('');
      const versionId = 'synthetic-version';
      objects.set(`${key}:${versionId}`, value.slice());
      const reference = { key, sha256, bytes: value.length, versionId };
      references.push(reference);
      return reference;
    },
    async getVerified(item: RecoveryObject): Promise<Uint8Array> {
      const value = objects.get(`${item.key}:${item.versionId}`);
      if (!value) throw new Error('copy unavailable');
      const sha256 = [...new Uint8Array(await crypto.subtle.digest('SHA-256', value as BufferSource))]
        .map(byte => byte.toString(16).padStart(2, '0')).join('');
      if (sha256 !== item.sha256 || value.length !== item.bytes) throw new Error('copy corrupt');
      return value.slice();
    },
    async listOwnerVersionsPage(ownerId: string, cursor?: RecoveryVersionCursor) {
      const live = references.filter(item => item.key.startsWith(`recovery/v1/${ownerId}/`)
        && objects.has(`${item.key}:${item.versionId}`));
      const start = cursor ? live.findIndex(item => item.key === cursor.keyMarker
        && item.versionId === cursor.versionIdMarker) + 1 : 0;
      const versions = live.slice(start, start + 2).map(({ key, versionId, bytes }) =>
        ({ key, versionId, bytes, deleteMarker: false }));
      const last = versions.at(-1);
      return { versions, nextCursor: last && start + versions.length < live.length
        ? { keyMarker: last.key, versionIdMarker: last.versionId } : null };
    },
    async referenceForListedVersion(item: RecoveryVersion) {
      const reference = references.find(ref => ref.key === item.key && ref.versionId === item.versionId);
      if (!reference) throw new Error('missing synthetic reference');
      return reference;
    },
  } as S3RecoveryCopy;
  return { recovery: new RecordRecoveryCopy(keys, s3), s3, objects, references,
    rejectWrites(value: boolean) { rejectWrites = value; },
    rejectKind(value: typeof rejectKind) { rejectKind = value; },
    failManifestAfter(value: number | null) { manifestWritesBeforeFailure = value; } };
}

async function enableRecoveryWritePolicy() {
  await binding.DB.prepare(`UPDATE pa_recovery_write_policy SET delete_intent_required=1
    WHERE singleton=1`).run();
}

it('preserves an owned ciphertext view through R2 verification and recovery without a second upload buffer', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  let sealedPhoto: Uint8Array | undefined;
  let backing: Uint8Array | undefined;
  let original: Uint8Array | undefined;
  const keys: KeyCustody = { ...f.options.keys, async seal(value, context) {
    const sealed = await f.options.keys.seal(value, context);
    if (!context.recordId?.endsWith('/photo')) return sealed;
    backing = new Uint8Array(sealed.length + 24).fill(0xa7);
    backing.set(sealed, 11);
    sealedPhoto = backing.subarray(11, 11 + sealed.length);
    original = backing.slice();
    return sealedPhoto;
  } };
  let writes = 0;
  const bucket = new Proxy(binding.ARCHIVE, { get(target, property) {
    if (property === 'put') return async (...args: Parameters<R2Bucket['put']>) => {
      writes++;
      // This guards the memory requirement as well as the view's privacy boundary.
      expect(args[1]).toBe(sealedPhoto);
      const stored = await target.put(...args);
      expect(backing).toEqual(original);
      expect(sealedPhoto!.byteLength).toBeGreaterThan(0);
      return stored;
    };
    const value = Reflect.get(target, property); return typeof value === 'function' ? value.bind(target) : value;
  } });
  const remote = syntheticRecovery(keys);
  const archive = new ArchiveStore({ ...f.options, keys, bucket, recovery: remote.recovery });
  expect(await archive.put(f.session.token, id, f.request())).toEqual({ recordId: id, revision: 1 });
  expect(writes).toBe(1);
  const row = await binding.DB.prepare('SELECT photo_key FROM pa_records WHERE owner_id=? AND record_id=?')
    .bind(f.session.ownerId, id).first<{ photo_key: string }>();
  const stored = await binding.ARCHIVE.get(row!.photo_key);
  expect(stored!.size).toBe(sealedPhoto!.byteLength);
  expect(new Uint8Array(await stored!.arrayBuffer())).toEqual(sealedPhoto);
  const copiedPhoto = remote.references.find(item => item.key.includes('/photo/'))!;
  expect(remote.objects.get(`${copiedPhoto.key}:${copiedPhoto.versionId}`)).toEqual(sealedPhoto);
  expect(backing).toEqual(original);
  const restored = await archive.read(f.session.token, id);
  expect(restored.document).toEqual(document);
  expect(restored.photoBase64).toBe(encodePhoto(photo));
});

it('rejects a corrupt R2 verification copy before recovery or record commit', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  const remote = syntheticRecovery(f.options.keys);
  let verificationCopy: ArrayBuffer | undefined;
  const bucket = new Proxy(binding.ARCHIVE, { get(target, property) {
    if (property === 'get') return async (key: string) => {
      const object = await target.get(key);
      if (!object) return object;
      return new Proxy(object, { get(readback, field) {
        if (field === 'arrayBuffer') return async () => {
          verificationCopy = await readback.arrayBuffer();
          const corrupted = new Uint8Array(verificationCopy);
          corrupted[corrupted.length - 1] = corrupted[corrupted.length - 1]! ^ 1;
          return verificationCopy;
        };
        const value = Reflect.get(readback, field);
        return typeof value === 'function' ? value.bind(readback) : value;
      } });
    };
    const value = Reflect.get(target, property);
    return typeof value === 'function' ? value.bind(target) : value;
  } });
  const request = f.request(); const original = JSON.stringify(request);
  const archive = new ArchiveStore({ ...f.options, bucket, recovery: remote.recovery });
  await expect(archive.put(f.session.token, id, request))
    .rejects.toMatchObject({ code: 'ARCHIVE_STORAGE_UNAVAILABLE', status: 503 });
  expect(verificationCopy).toBeDefined();
  expect(verificationCopy!.byteLength).toBe(0);
  expect(JSON.stringify(request)).toBe(original);
  expect(remote.references).toHaveLength(0);
  expect(await binding.DB.prepare('SELECT 1 FROM pa_records WHERE owner_id=? AND record_id=?')
    .bind(f.session.ownerId, id).first()).toBeNull();
  expect(await binding.DB.prepare('SELECT 1 FROM pa_uploads WHERE owner_id=?')
    .bind(f.session.ownerId).first()).toBeNull();
});

it('ties each acknowledged D1 revision to an exact recovery version and fails closed on S3 outage', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  const id = crypto.randomUUID();
  remote.rejectWrites(true);
  await expect(archive.put(f.session.token, id, f.request()))
    .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
  expect(await binding.DB.prepare('SELECT record_id FROM pa_records WHERE owner_id=? AND record_id=?')
    .bind(f.session.ownerId, id).first()).toBeNull();
  remote.rejectWrites(false);
  expect(await archive.put(f.session.token, id, f.request())).toEqual({ recordId: id, revision: 1 });
  remote.rejectWrites(true);
  await expect(archive.put(f.session.token, id, f.request({ expectedRevision: 1,
    document: { ...document, text: '未保存の編集' } })))
    .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
  await expect(archive.remove(f.session.token, id, 1))
    .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
  expect((await archive.read(f.session.token, id)).revision).toBe(1);
  remote.rejectWrites(false);
  expect(await archive.put(f.session.token, id, f.request({ expectedRevision: 1,
    document: { ...document, text: '編集後' } }))).toEqual({ recordId: id, revision: 2 });
  expect(await archive.remove(f.session.token, id, 2)).toEqual({ recordId: id, revision: 3 });
  const rows = await binding.DB.prepare(`SELECT revision,record_object_key,record_version_id,
    record_sha256,record_bytes,photo_object_key,photo_version_id,photo_sha256,photo_bytes
    FROM pa_record_recovery_versions WHERE owner_id=? AND record_id=? ORDER BY revision`)
    .bind(f.session.ownerId, id).all<{ revision: number; record_object_key: string;
      record_version_id: string; record_sha256: string; record_bytes: number;
      photo_object_key: string | null; photo_version_id: string | null;
      photo_sha256: string | null; photo_bytes: number | null }>();
  expect(rows.results.map(row => row.revision)).toEqual([1, 2, 3]);
  expect(rows.results[1]?.photo_object_key).toBe(rows.results[0]?.photo_object_key);
  expect(rows.results[1]?.photo_version_id).toBe(rows.results[0]?.photo_version_id);
  expect(remote.references.filter(ref => ref.key.includes('/photo/'))).toHaveLength(1);
  expect(rows.results[2]?.photo_object_key).toBeNull();
  const revisionTwo = rows.results[1]!;
  const restored = await remote.recovery.read(f.session.ownerId, id, {
    record: { key: revisionTwo.record_object_key, versionId: revisionTwo.record_version_id,
      sha256: revisionTwo.record_sha256, bytes: revisionTwo.record_bytes },
    photo: { key: revisionTwo.photo_object_key!, versionId: revisionTwo.photo_version_id!,
      sha256: revisionTwo.photo_sha256!, bytes: revisionTwo.photo_bytes! },
  });
  expect(restored.revision).toBe(2);
  expect(restored.deleted).toBe(false);
  expect(restored.photoCiphertext?.length).toBeGreaterThan(0);
});

it('acknowledges a record only after its owner-wide inventory copy succeeds', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  const id = crypto.randomUUID();
  const seen: number[] = [];
  let ownerCopyAvailable = false;
  const ownerRecovery = { async copyCurrent(db: D1Database, ownerId: string) {
    const row = await db.prepare(`SELECT COUNT(*) AS count FROM pa_record_commit_markers
      WHERE owner_id=?`).bind(ownerId).first<{ count: number }>();
    seen.push(row!.count);
    if (row!.count > 0 && !ownerCopyAvailable) {
      throw new ServiceError('OWNER_RECOVERY_UNAVAILABLE', 503);
    }
  } } as unknown as OwnerRecoveryCopy;
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery,
    ownerRecovery, requireOwnerRecovery: true });
  await expect(archive.put(f.session.token, id, f.request()))
    .rejects.toMatchObject({ code: 'OWNER_RECOVERY_UNAVAILABLE' });
  expect(seen).toContain(1);
  ownerCopyAvailable = true;
  expect(await archive.put(f.session.token, id, f.request()))
    .toEqual({ recordId: id, revision: 1 });
  expect(seen.at(-1)).toBe(1);
  expect(await archive.remove(f.session.token, id, 1)).toEqual({ recordId: id, revision: 2 });
  expect(seen.at(-1)).toBe(2);
});

it('keeps a durable physical deletion job only for the confirmed tombstone', async () => {
  const f = await fixture(), remote = syntheticRecovery(f.options.keys);
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  const record = crypto.randomUUID(), companion = crypto.randomUUID();
  for (const id of [record, companion]) await archive.put(f.session.token, id, f.request());
  const queue = () => binding.DB.prepare(`SELECT record_id,tombstone_revision,requested_at
    FROM pa_record_physical_delete_queue WHERE owner_id=?`).bind(f.session.ownerId).all();
  expect((await queue()).results).toEqual([]);
  await archive.remove(f.session.token, record, 1);
  await archive.remove(f.session.token, record, 1);
  expect((await queue()).results).toEqual([{
    record_id: record, tombstone_revision: 2, requested_at: f.options.now(),
  }]);
  const markers = remote.references.filter(item => item.key.includes('/manifest/'));
  const previous = (await Promise.all(markers.map(item => remote.recovery.inspectManifest(f.session.ownerId, item))))
    .find(item => item.recordId === record && item.kind === 'commit' && item.revision === 1)!;
  if (previous.kind !== 'commit' || !previous.photo) throw new Error('synthetic photo reference missing');
  for (const old of [previous.record, previous.photo]) remote.objects.delete(`${old.key}:${old.versionId}`);
  await expect(remote.recovery.selectRecoveredRecord(f.session.ownerId, record, markers))
    .resolves.toMatchObject({ status: 'ready', image: { deleted: true, revision: 2, metadata: null } });
  await expect(remote.recovery.selectRecoveredRecord(f.session.ownerId, companion, markers))
    .resolves.toMatchObject({ status: 'ready', image: { deleted: false, revision: 1 } });
  expect((await archive.read(f.session.token, companion)).revision).toBe(1);
});

it('only the winning concurrent edit can attach a recovery version to the next revision', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  const id = crypto.randomUUID(); await archive.put(f.session.token, id, f.request());
  const results = await Promise.allSettled(['A', 'B'].map(text => archive.put(f.session.token, id,
    f.request({ expectedRevision: 1, document: { ...document, text } }))));
  expect(results.filter(result => result.status === 'fulfilled')).toHaveLength(1);
  const failure = results.find(result => result.status === 'rejected');
  expect(failure).toMatchObject({ reason: { code: 'REVISION_CONFLICT' } });
  const references = await binding.DB.prepare(`SELECT revision FROM pa_record_recovery_versions
    WHERE owner_id=? AND record_id=? ORDER BY revision`).bind(f.session.ownerId, id)
    .all<{ revision: number }>();
  expect(references.results.map(row => row.revision)).toEqual([1, 2]);
});

it('missing recovery configuration blocks mutations but keeps existing records readable', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  const remote = syntheticRecovery(f.options.keys);
  await enableRecoveryWritePolicy();
  await new ArchiveStore({ ...f.options, recovery: remote.recovery, requireRecovery: true })
    .put(f.session.token, id, f.request());
  const readOnly = new ArchiveStore({ ...f.options, requireRecovery: true });
  expect((await readOnly.read(f.session.token, id)).recordId).toBe(id);
  expect((await readOnly.list(f.session.token)).items.some(item => item.recordId === id)).toBe(true);
  await expect(readOnly.put(f.session.token, crypto.randomUUID(), f.request()))
    .rejects.toMatchObject({ code: 'RECOVERY_COPY_UNAVAILABLE' });
  await expect(readOnly.remove(f.session.token, id, 1))
    .rejects.toMatchObject({ code: 'RECOVERY_COPY_UNAVAILABLE' });
  expect((await readOnly.read(f.session.token, id)).revision).toBe(1);
});

it('only migration-pinned legacy revisions stay readable and are copied before the first edit', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  const remote = syntheticRecovery(f.options.keys);
  const guarded = new ArchiveStore({ ...f.options, recovery: remote.recovery, requireRecovery: true });
  await expect(guarded.read(f.session.token, id)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
  await expect(guarded.usage(f.session.token)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
  await binding.DB.prepare(`INSERT INTO pa_record_legacy_baseline(owner_id,record_id,revision,
    initial_operation,initial_fingerprint,photo_key,photo_bytes,quota_bytes,deleted)
    SELECT owner_id,record_id,revision,initial_operation,initial_fingerprint,
      photo_key,photo_bytes,quota_bytes,deleted
    FROM pa_records WHERE owner_id=? AND record_id=?`).bind(f.session.ownerId, id).run();
  expect((await guarded.read(f.session.token, id)).revision).toBe(1);
  expect((await guarded.usage(f.session.token)).records.saved).toBe(1);
  await expect(enableRecoveryWritePolicy()).rejects.toThrow(/RECOVERY_COVERAGE_INCOMPLETE/u);
  const preparing = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  expect(await preparing.put(f.session.token, id, f.request({ expectedRevision: 1,
    document: { ...document, text: '移行後の編集' } }))).toEqual({ recordId: id, revision: 2 });
  await enableRecoveryWritePolicy();
  const refs = await binding.DB.prepare(`SELECT revision FROM pa_record_commit_markers
    WHERE owner_id=? AND record_id=? ORDER BY revision`).bind(f.session.ownerId, id)
    .all<{ revision: number }>();
  expect(refs.results.map(row => row.revision)).toEqual([1, 2]);
  expect((await guarded.read(f.session.token, id)).document.text).toBe('移行後の編集');
});

it('repairs all legacy owners in bounded batches without one damaged photo starving later rows', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  const ids = [crypto.randomUUID(), crypto.randomUUID()].sort();
  for (const id of ids) await f.archive.put(f.session.token, id, f.request());
  await binding.DB.prepare(`INSERT INTO pa_record_legacy_baseline(owner_id,record_id,revision,
    initial_operation,initial_fingerprint,photo_key,photo_bytes,quota_bytes,deleted)
    SELECT owner_id,record_id,revision,initial_operation,initial_fingerprint,
      photo_key,photo_bytes,quota_bytes,deleted FROM pa_records WHERE owner_id=?`)
    .bind(f.session.ownerId).run();
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  const before = await archive.recoveryLedgerCoverage();
  expect(before.legacyUnbacked).toBe(2);
  const first = await binding.DB.prepare(`SELECT photo_key FROM pa_records
    WHERE owner_id=? AND record_id=?`).bind(f.session.ownerId, ids[0])
    .first<{ photo_key: string }>();
  const ciphertext = new Uint8Array(await (await binding.ARCHIVE.get(first!.photo_key))!.arrayBuffer());
  await binding.ARCHIVE.delete(first!.photo_key);
  expect(await archive.repairRecoveryBatch(2)).toEqual({ processed: 2, failed: 1 });
  expect(await archive.recoveryLedgerCoverage()).toMatchObject({
    confirmed: before.confirmed + 1, legacyUnbacked: 1 });
  expect(await binding.DB.prepare(`SELECT attempts FROM pa_recovery_repair_failures
    WHERE owner_id=? AND record_id=?`).bind(f.session.ownerId, ids[0]).first())
    .toMatchObject({ attempts: 1 });
  await binding.ARCHIVE.put(first!.photo_key, ciphertext);
  expect(await archive.repairRecoveryBatch(2)).toEqual({ processed: 1, failed: 0 });
  expect(await archive.recoveryLedgerCoverage()).toMatchObject({
    confirmed: before.confirmed + 2, legacyUnbacked: 0 });
});

it('does not create a new record recovery version for a fenced owner during maintenance', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  await binding.DB.prepare(`INSERT INTO pa_record_legacy_baseline(owner_id,record_id,revision,
    initial_operation,initial_fingerprint,photo_key,photo_bytes,quota_bytes,deleted)
    SELECT owner_id,record_id,revision,initial_operation,initial_fingerprint,
      photo_key,photo_bytes,quota_bytes,deleted FROM pa_records
    WHERE owner_id=? AND record_id=?`).bind(f.session.ownerId, id).run();
  const fenceId = crypto.randomUUID();
  const at = 1_790_035_200_000;
  await binding.DB.prepare(`INSERT INTO pa_purge_fences(fence_id,owner_id,state,owner_epoch,
    inventory_generation,retention_episode,retention_revision,due_at,delivered_at,
    delivery_event_id,contact_updated_at,created_at,updated_at,lease_expires_at)
    VALUES(?,?,'fenced',1,1,1,1,?,?,?,?,?,?,?)`)
    .bind(fenceId, f.session.ownerId, at - 1, at - 31 * 86_400_000,
      `delivery-${crypto.randomUUID()}`, at - 32 * 86_400_000,
      at, at, at + 600_000).run();
  await binding.DB.prepare(`UPDATE pa_owners SET disabled=1,epoch=epoch+1,
    purge_fence_id=? WHERE owner_id=?`).bind(fenceId, f.session.ownerId).run();
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  expect(await archive.repairRecoveryBatch(2)).toEqual({ processed: 0, failed: 0 });
  expect(remote.references).toHaveLength(0);
  // Leave this shared-file fixture eligible for later write-policy tests.
  await binding.DB.prepare(`UPDATE pa_owners SET disabled=0,epoch=epoch+1,
    purge_fence_id=NULL WHERE owner_id=?`).bind(f.session.ownerId).run();
  await binding.DB.prepare(`UPDATE pa_purge_fences SET state='aborted'
    WHERE fence_id=?`).bind(fenceId).run();
  expect(await archive.repairRecoveryBatch(2)).toEqual({ processed: 1, failed: 0 });
});

it('repairs pending commit markers without restarting legacy backfill', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  const legacy = crypto.randomUUID(), pending = crypto.randomUUID();
  await f.archive.put(f.session.token, legacy, f.request());
  await binding.DB.prepare(`INSERT INTO pa_record_legacy_baseline(owner_id,record_id,revision,
    initial_operation,initial_fingerprint,photo_key,photo_bytes,quota_bytes,deleted)
    SELECT owner_id,record_id,revision,initial_operation,initial_fingerprint,
      photo_key,photo_bytes,quota_bytes,deleted FROM pa_records WHERE owner_id=? AND record_id=?`)
    .bind(f.session.ownerId, legacy).run();
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  await archive.put(f.session.token, pending, f.request());
  remote.failManifestAfter(1);
  await expect(archive.remove(f.session.token, pending, 1))
    .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
  remote.failManifestAfter(null);
  const recordCopies = remote.references.filter(ref => /\/(record|photo)\//u.test(ref.key));
  expect(await archive.repairRecoveryBatch(20, { includeLegacy: false }))
    .toEqual({ processed: 1, failed: 0 });
  expect(remote.references.filter(ref => /\/(record|photo)\//u.test(ref.key))).toEqual(recordCopies);
  expect(await binding.DB.prepare(`SELECT revision FROM pa_record_commit_markers
    WHERE owner_id=? AND record_id=? ORDER BY revision`).bind(f.session.ownerId, pending).all())
    .toMatchObject({ results: [{ revision: 1 }, { revision: 2 }] });
  expect(await binding.DB.prepare(`SELECT 1 FROM pa_record_recovery_versions
    WHERE owner_id=? AND record_id=?`).bind(f.session.ownerId, legacy).first()).toBeNull();
  expect((await archive.read(f.session.token, legacy)).document).toEqual(document);
  expect(await archive.repairRecoveryBatch(20, { includeLegacy: false }))
    .toEqual({ processed: 0, failed: 0 });
  // Resolve the explicitly registered synthetic legacy fixture for later
  // whole-file rollout-policy tests; this is not the pending-only path.
  expect(await archive.repairRecoveryBatch()).toEqual({ processed: 1, failed: 0 });
});

it('does not acknowledge a D1 commit until the independent S3 marker exists; retries finish it', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  await enableRecoveryWritePolicy();
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery, requireRecovery: true });
  const id = crypto.randomUUID();
  remote.rejectKind('manifest');
  await expect(archive.put(f.session.token, id, f.request()))
    .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
  expect(await binding.DB.prepare('SELECT revision FROM pa_records WHERE owner_id=? AND record_id=?')
    .bind(f.session.ownerId, id).first<{ revision: number }>()).toMatchObject({ revision: 1 });
  await expect(archive.read(f.session.token, id)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
  await expect(archive.list(f.session.token)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
  await expect(archive.usage(f.session.token)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
  remote.rejectKind(null);
  expect(await archive.put(f.session.token, id, f.request())).toEqual({ recordId: id, revision: 1 });
  expect((await archive.read(f.session.token, id)).revision).toBe(1);
  remote.rejectKind('manifest');
  const edit = f.request({ expectedRevision: 1, document: { ...document, text: '記録の編集' } });
  await expect(archive.put(f.session.token, id, edit))
    .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
  await expect(archive.read(f.session.token, id)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
  remote.rejectKind(null);
  expect(await archive.put(f.session.token, id, edit)).toEqual({ recordId: id, revision: 2 });
  expect((await archive.read(f.session.token, id)).document.text).toBe('記録の編集');
  const markers = await binding.DB.prepare(`SELECT revision FROM pa_record_commit_markers
    WHERE owner_id=? AND record_id=? ORDER BY revision`).bind(f.session.ownerId, id)
    .all<{ revision: number }>();
  expect(markers.results.map(row => row.revision)).toEqual([1, 2]);
});

it('keeps a deleted photo quarantined if its post-D1 S3 commit marker fails', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  await enableRecoveryWritePolicy();
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery, requireRecovery: true });
  const id = crypto.randomUUID();
  await archive.put(f.session.token, id, f.request());
  remote.failManifestAfter(1); // durable delete intent succeeds; post-D1 commit fails.
  await expect(archive.remove(f.session.token, id, 1))
    .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
  expect(await binding.DB.prepare('SELECT revision,deleted FROM pa_records WHERE owner_id=? AND record_id=?')
    .bind(f.session.ownerId, id).first()).toMatchObject({ revision: 2, deleted: 1 });
  const manifests = remote.references.filter(ref => ref.key.includes('/manifest/'));
  expect(await remote.recovery.selectRecoveredRecord(f.session.ownerId, id, manifests))
    .toEqual({ status: 'quarantined' });
  await expect(archive.usage(f.session.token)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
  remote.failManifestAfter(null);
  expect(await archive.remove(f.session.token, id, 1)).toEqual({ recordId: id, revision: 2 });
  expect(await remote.recovery.selectRecoveredRecord(f.session.ownerId, id,
    remote.references.filter(ref => ref.key.includes('/manifest/'))))
    .toMatchObject({ status: 'ready', image: { revision: 2, deleted: true } });
});

it('resumes a committed deletion before capturing the owner inventory that requires its marker', async () => {
  const f = await fixture(); const remote = syntheticRecovery(f.options.keys);
  const ownerRecovery = new OwnerRecoveryCopy(f.options.keys, remote.s3, f.authOptions.identityIndexSecret);
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery,
    ownerRecovery, requireOwnerRecovery: true });
  // Global rollout policy is covered separately; this fixture uses the real
  // owner/record recovery implementations without changing other test owners.
  const usageReader = new ArchiveStore({ ...f.options, recovery: remote.recovery, requireRecovery: true });
  const id = crypto.randomUUID(), kept = crypto.randomUUID();
  try {
    await archive.put(f.session.token, id, f.request());
    await archive.put(f.session.token, kept, f.request());
    remote.failManifestAfter(1);
    await expect(archive.remove(f.session.token, id, 1))
      .rejects.toMatchObject({ code: 'RECOVERY_RECORD_UNAVAILABLE' });
    expect(await binding.DB.prepare(`SELECT revision,deleted FROM pa_records WHERE record_id=?`)
      .bind(id).first()).toEqual({ revision: 2, deleted: 1 });
    await expect(usageReader.usage(f.session.token)).rejects.toMatchObject({ code: 'RECOVERY_PENDING' });
    remote.failManifestAfter(null);
    await expect(ownerRecovery.copyCurrent(binding.DB, f.session.ownerId, f.options.now()))
      .rejects.toMatchObject({ code: 'OWNER_RECOVERY_UNAVAILABLE' });
    const beforeRetry = remote.references.length;
    await expect(archive.remove(f.session.token, id, 2)).rejects.toMatchObject({ code: 'REVISION_CONFLICT' });
    const stranger = await f.auth.establish({ ...f.identity, subject: crypto.randomUUID() });
    await expect(archive.remove(stranger.token, id, 1)).rejects.toMatchObject({ code: 'RECORD_NOT_FOUND' });
    await expect(archive.remove(f.session.token, kept, 1)).rejects.toMatchObject({ code: 'OWNER_RECOVERY_UNAVAILABLE' });
    expect(remote.references).toHaveLength(beforeRetry);
    expect(await binding.DB.prepare(`SELECT revision,deleted FROM pa_records WHERE record_id=?`)
      .bind(kept).first()).toEqual({ revision: 1, deleted: 0 });
    expect(await binding.DB.prepare(`SELECT 1 FROM pa_record_delete_intents WHERE record_id=?`).bind(kept).first()).toBeNull();
    expect(await binding.DB.prepare(`SELECT 1 FROM pa_tool_part_delete_claims WHERE part_id=?`).bind(kept).first()).toBeNull();
    expect(await archive.remove(f.session.token, id, 1)).toEqual({ recordId: id, revision: 2 });
    expect((await usageReader.usage(f.session.token)).records.saved).toBe(1);
    expect((await archive.read(f.session.token, kept)).document).toEqual(document);
    await expect(archive.read(f.session.token, id)).rejects.toMatchObject({ code: 'RECORD_NOT_FOUND' });
  } finally {
    await binding.DB.prepare(`UPDATE pa_recovery_write_policy SET owner_snapshot_required=0 WHERE singleton=1`).run();
  }
});

it('erases only the committed record keys and confirms absence before dequeuing', async () => {
  const authority = await syntheticKeyAuthority();
  const f = await fixture({ keys: envelopeKeyCustody({ enabled: true, wrapper: authority.make() }) });
  const remote = syntheticRecovery(f.options.keys);
  const ownerRecovery = new OwnerRecoveryCopy(f.options.keys, remote.s3, f.authOptions.identityIndexSecret);
  const recovery = new OwnerArchiveRecovery(remote.s3, ownerRecovery, remote.recovery);
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery, ownerRecovery, requireOwnerRecovery: true });
  const id = crypto.randomUUID(), kept = crypto.randomUUID(), ownerId = f.session.ownerId;
  const readJob = () => binding.DB.prepare(`SELECT owner_id,record_id,tombstone_revision,requested_at
    FROM pa_record_physical_delete_queue WHERE owner_id=? AND record_id=?`).bind(ownerId, id).first<RecordDeletionJob>();
  await archive.put(f.session.token, id, f.request());
  const recordPayloads = new Set(remote.references.filter(ref => /\/(photo|record)\//.test(ref.key))
    .map(ref => `${ref.key}:${ref.versionId}`));
  expect(recordPayloads.size).toBe(2);
  const oldRecord = remote.references.find(ref => ref.key.includes('/record/'))!;
  const interrupted = await remote.s3.putVersioned(`recovery/v1/${ownerId}/record/${crypto.randomUUID()}`,
    await remote.s3.getVerified(oldRecord));
  await archive.put(f.session.token, kept, f.request());
  await archive.remove(f.session.token, id, 1);
  const job = await readJob();
  expect(job).toMatchObject({ owner_id: ownerId, record_id: id, tombstone_revision: 2 });

  const erased: string[] = [];
  const listed: string[] = [];
  let providerRemoves = false;
  const executor = new QueuedRecordErasure({ db: binding.DB, bucket: binding.ARCHIVE,
    records: remote.recovery, now: f.options.now,
    inventory: { async listRecordKeyVersionsPage(owner, key) {
      expect(owner).toBe(ownerId);
      listed.push(key);
      const versions = remote.references.filter(item => item.key === key
        && remote.objects.has(`${item.key}:${item.versionId}`))
        .map(({ key, versionId, bytes }) => ({ key, versionId, bytes, deleteMarker: false }));
      return { versions, nextCursor: null };
    } },
    eraser: { async requestExactVersionDeletion(owner, item) {
      expect(owner).toBe(ownerId);
      const version = `${item.key}:${item.versionId}`;
      expect(recordPayloads.has(version)).toBe(true);
      erased.push(version);
      if (providerRemoves) remote.objects.delete(version);
    } },
  });
  const orphan = await remote.s3.putVersioned(`recovery/v1/${ownerId}/photo/${crypto.randomUUID()}`, photo);
  const targetR2 = () => binding.ARCHIVE.list({ prefix: `personal/${ownerId}/${id}/` });
  expect(await executor.step(job!)).toBe('processing');
  expect(await readJob()).toEqual(job);
  expect((await targetR2()).objects).toHaveLength(0);

  const original = await binding.DB.prepare(`SELECT photo_object_key FROM pa_record_recovery_versions
    WHERE owner_id=? AND record_id=? AND revision=1`).bind(ownerId, kept).first<string>('photo_object_key');
  const targetPhoto = remote.references.find(ref => ref.key.includes('/photo/'))!;
  const changeKept = (key: string) => binding.DB.prepare(`UPDATE pa_record_recovery_versions SET photo_object_key=?
    WHERE owner_id=? AND record_id=? AND revision=1`).bind(key, ownerId, kept).run();
  await changeKept(targetPhoto.key);
  try {
    await expect(executor.step(job!)).rejects.toMatchObject({ code: 'RECORD_ERASURE_SCOPE_UNVERIFIED' });
    expect(listed).toEqual([]);
    expect(erased).toEqual([]);
  } finally { await changeKept(original!); }

  expect(await executor.step(job!)).toBe('processing');
  expect(await readJob()).toEqual(job);
  providerRemoves = true;
  expect(await executor.step(job!)).toBe('complete');
  expect(new Set(erased)).toEqual(recordPayloads);
  expect(new Set(listed)).toEqual(new Set([targetPhoto.key, oldRecord.key]));
  expect(remote.objects.has(`${orphan.key}:${orphan.versionId}`)).toBe(true);
  expect(remote.objects.has(`${interrupted.key}:${interrupted.versionId}`)).toBe(true);
  expect(await readJob()).toBeNull();
  expect(await archive.read(f.session.token, kept)).toMatchObject({ document, photoBase64: encodePhoto(photo) });
  expect(await recovery.assembleQuarantineCandidate(ownerId, f.options.now())).toMatchObject({
    status: 'ready-for-quarantine', verifiedRecords: 2,
  });
});

it('reviews one fixed deletion backlog and reports the four counts using the pre-queue schema', async () => {
  await binding.DB.prepare('DELETE FROM pa_pending_deletes').run();
  const authority = await syntheticKeyAuthority();
  const f = await fixture({ keys: envelopeKeyCustody({ enabled: true, wrapper: authority.make() }) });
  const owner = f.session.ownerId, remote = syntheticRecovery(f.options.keys);
  const owners = new OwnerRecoveryCopy(f.options.keys, remote.s3, f.authOptions.identityIndexSecret, { pagedWrites: true });
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery, ownerRecovery: owners, requireOwnerRecovery: true });
  const recovery = new OwnerArchiveRecovery(remote.s3, owners, remote.recovery);
  const db = new Proxy(binding.DB, { get(target, key) {
    if (key !== 'prepare') throw new Error('Only SELECT is available during review');
    return (sql: string) => {
      expect(sql).toMatch(/^SELECT /);
      expect(sql).not.toMatch(/physical_delete_(queue|candidates)/);
      return target.prepare(sql);
    };
  } });
  const objectsBefore = await binding.ARCHIVE.list({ prefix: `personal/${owner}/` });
  expect(objectsBefore.objects).toHaveLength(0);
  const simulatedPages: RecoveryObject[] = [];
  let trustSimulatedPages = false;
  let changeBeforeErasure = false;
  let inventoryPasses = 0;
  const erased: string[] = [];
  const review = new RecordPhysicalDeletion({ db, bucket: binding.ARCHIVE, archive: recovery,
    records: remote.recovery, inventory: remote.s3, now: f.options.now });
  const approved = new RecordPhysicalDeletion({ db, bucket: binding.ARCHIVE, records: remote.recovery,
    inventory: { referenceForListedVersion: item => remote.s3.referenceForListedVersion(item),
      getVerified: ref => remote.s3.getVerified(ref), async listOwnerVersionsPage(ownerId, cursor) {
      const page = await remote.s3.listOwnerVersionsPage(ownerId,cursor);
      if (changeBeforeErasure && cursor === undefined && ++inventoryPasses === 3) {
        page.versions.push({ key:`recovery/v1/${owner}/record/${crypto.randomUUID()}`,
          versionId:'changed-before-erasure',bytes:4,deleteMarker:false });
      }
      return page;
    } }, now: f.options.now, archive: { async assembleQuarantineCandidate(ownerId, now, inventory) {
      const result = await recovery.assembleQuarantineCandidate(ownerId, now, inventory);
      if (trustSimulatedPages && result.status === 'ready-for-quarantine' && result.erasureEvidence) {
        result.erasureEvidence.pages.push(...simulatedPages);
      }
      return result;
    } },
    eraser: { async requestExactVersionDeletion(ownerId, item) {
      expect(ownerId).toBe(owner);
      const identity = `${item.key}:${item.versionId}`;
      expect(remote.objects.delete(identity)).toBe(true);
      erased.push(identity);
    } },
  });
  const copyBody = async (ref: RecoveryObject) => remote.s3.putVersioned(
    `recovery/v1/${owner}/record/${crypto.randomUUID()}`, await remote.s3.getVerified(ref));
  const putRecord = async (withPhoto = true) => {
    const id = crypto.randomUUID();
    const request = withPhoto ? f.request() : f.request({ photoBase64: null, document: { ...document, photoFile: null } });
    await archive.put(f.session.token, id, request);
    const body = await binding.DB.prepare(`SELECT record_object_key AS key,record_version_id AS versionId,
      record_bytes AS bytes,record_sha256 AS sha256 FROM pa_record_recovery_versions WHERE owner_id=? AND record_id=?`)
      .bind(owner,id).first<RecoveryObject>();
    if (!body) throw new Error('Missing test recovery body');
    return { id, body };
  };

  try {
    const kept = await putRecord(false), first = await putRecord();
    await copyBody(kept.body);
    await copyBody(first.body);
    const jobs = [first.id];
    for (let index = 1; index < 13; index++) jobs.push((await putRecord()).id);
    for (const id of jobs) await archive.remove(f.session.token, id, 1);
    const scope = await sha256(JSON.stringify(jobs.sort().map(id => [owner,id,2,f.options.now()])));
    const listed = remote.references.map(ref => ({ ...ref, deleteMarker: false }));
    const graph = await recovery.assembleQuarantineCandidate(owner, f.options.now(), listed);
    expect(graph.status).toBe('ready-for-quarantine');
    if (graph.status !== 'ready-for-quarantine') throw new Error('Missing test recovery graph');
    const protectedPages = graph.erasureEvidence!.pages.length;
    expect(protectedPages).toBeGreaterThan(0);
    const unresolvedVersions = 755 - protectedPages - 2;
    for (let index = 0; index < unresolvedVersions; index++) {
      simulatedPages.push(await remote.s3.putVersioned(`recovery/v1/${owner}/record/${crypto.randomUUID()}`, photo));
    }
    const s3Count = remote.objects.size;
    const r2Count = (await binding.ARCHIVE.list({ prefix: `personal/${owner}/` })).objects.length;
    await expect(review.review('0'.repeat(64))).rejects.toMatchObject({ code: 'RECORD_ERASURE_SCOPE_UNVERIFIED' });
    await expect(review.review(scope)).resolves.toEqual({
      protectedPages, olderTargetBodies: 1, orphanBodies: 1, unresolvedVersions, durationMs: 0,
    });
    expect(remote.objects.size).toBe(s3Count);
    expect((await binding.ARCHIVE.list({ prefix: `personal/${owner}/` })).objects).toHaveLength(r2Count);
    await expect(approved.eraseReviewed(scope,f.options.now()+14*60_000))
      .rejects.toMatchObject({code:'RECORD_ERASURE_SCOPE_UNVERIFIED'});
    expect(erased).toHaveLength(0);
    expect((await binding.ARCHIVE.list({ prefix: `personal/${owner}/` })).objects).toHaveLength(r2Count);

    // Earlier assertions use real encrypted pages. Delegate the bulk synthetic
    // pages to the archive verifier's trusted interface for the success case.
    trustSimulatedPages = true;
    await expect(approved.eraseReviewed(scope,f.options.now()+1000))
      .rejects.toMatchObject({code:'RECORD_ERASURE_SCOPE_UNVERIFIED'});
    expect(erased).toHaveLength(0);
    changeBeforeErasure = true;
    await expect(approved.eraseReviewed(scope,f.options.now()+14*60_000))
      .rejects.toMatchObject({code:'RECORD_ERASURE_SCOPE_UNVERIFIED'});
    changeBeforeErasure = false;
    expect(erased).toHaveLength(0);
    expect((await binding.ARCHIVE.list({ prefix: `personal/${owner}/` })).objects).toHaveLength(r2Count);
    await expect(approved.eraseReviewed(scope,f.options.now()+14*60_000)).resolves.toMatchObject({
      protectedPages:protectedPages+unresolvedVersions,olderTargetBodies:1,orphanBodies:1,unresolvedVersions:0,
      requestsConfirmed:true,r2Removed:13,s3Removed:28,orphanVersionsRemoved:1,retainedReadable:true,targetsRemaining:0,
    });
    expect(remote.objects.size).toBe(s3Count-28);
    expect((await binding.ARCHIVE.list({ prefix: `personal/${owner}/` })).objects).toHaveLength(0);
    await expect(archive.read(f.session.token,kept.id)).resolves.toMatchObject({
      document:{...document,photoFile:null},
    });
  } finally {
    await binding.DB.prepare('UPDATE pa_recovery_write_policy SET owner_snapshot_required=0 WHERE singleton=1').run();
  }
}, 30_000);

it('backfills existing tombstones only when they were in the R2 cleanup backlog', async () => {
  const f = await fixture();
  const remote = syntheticRecovery(f.options.keys);
  const archive = new ArchiveStore({ ...f.options, recovery: remote.recovery });
  const pending = crypto.randomUUID(), historical = crypto.randomUUID(), owner = f.session.ownerId;
  await archive.put(f.session.token, pending, f.request());
  await archive.put(f.session.token, historical, f.request({ photoBase64: null, document: { ...document, photoFile: null } }));
  await archive.remove(f.session.token, pending, 1);
  await archive.remove(f.session.token, historical, 1);
  await binding.DB.prepare('DELETE FROM pa_record_physical_delete_queue WHERE owner_id=?').bind(owner).run();
  const migration = (env as unknown as { TEST_MIGRATIONS: D1Migration[] }).TEST_MIGRATIONS
    .find(item => item.name === '0052_record_physical_delete_queue.sql');
  expect(migration?.queries.at(-1)).toContain('FROM pa_record_physical_delete_candidates c');
  await binding.DB.prepare(migration!.queries.at(-1)!).run();
  const actual = await binding.DB.prepare('SELECT record_id FROM pa_record_physical_delete_queue WHERE owner_id=?')
    .bind(owner).all();
  expect(actual.results).toEqual([{ record_id: pending }]);
});

it('real D1/R2 round trip survives new auth/store instances and expires membership without losing access', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  f.setState('expired');
  const auth = new DurableAuth(f.authOptions); const session = await auth.establish(f.identity);
  const archive = new ArchiveStore({ ...f.options, auth });
  const restored = await archive.read(session.token, id);
  expect(restored.document).toEqual(document); expect(restored.photoBase64).toBe(encodePhoto(photo));
  const row = await binding.DB.prepare('SELECT metadata FROM pa_records WHERE owner_id=? AND record_id=?')
    .bind(session.ownerId, id).first<{ metadata: number[] }>();
  expect(new TextDecoder().decode(new Uint8Array(row!.metadata))).not.toContain('ひざ');
  await expect(archive.put(session.token, crypto.randomUUID(), f.request())).rejects.toMatchObject({ code: 'NEW_SAVE_REQUIRES_MEMBERSHIP' });
  await archive.put(session.token, id, f.request({ expectedRevision: 1, consentVersion: null,
    document: { ...document, text: '解約後に編集' } }));
  expect((await archive.read(session.token, id)).document.text).toBe('解約後に編集');
  await archive.remove(session.token, id, 2);
  await expect(archive.read(session.token, id)).rejects.toMatchObject({ code: 'RECORD_NOT_FOUND' });
  expect(await archive.remove(session.token, id, 2)).toEqual({ recordId: id, revision: 3 });
  await expect(archive.put(session.token, id, f.request())).rejects.toMatchObject({ code: 'RECORD_DELETED' });
});

it('another verified Apple identity cannot read, edit or delete another owner records', async () => {
  const f = await fixture(); const id = crypto.randomUUID(); await f.archive.put(f.session.token, id, f.request());
  const other = await f.auth.establish({ ...f.identity, subject: crypto.randomUUID() });
  expect((await f.archive.list(other.token)).items).toEqual([]);
  await expect(f.archive.read(other.token, id)).rejects.toMatchObject({ code: 'RECORD_NOT_FOUND' });
  await expect(f.archive.put(other.token, id, f.request({ expectedRevision: 1 }))).rejects.toMatchObject({ code: 'REVISION_CONFLICT' });
  await expect(f.archive.remove(other.token, id, 1)).rejects.toMatchObject({ code: 'RECORD_NOT_FOUND' });
});

it('photo-only first memo remains editable after expiry; text-only exports no invented photo', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request({ document: { ...document, text: '' } }));
  const textOnly = crypto.randomUUID();
  await f.archive.put(f.session.token, textOnly, f.request({ document: { ...document, photoFile: null }, photoBase64: null }));
  f.setState('unknown');
  await f.archive.put(f.session.token, id, f.request({ expectedRevision: 1 }));
  expect((await f.archive.read(f.session.token, id)).document.text).toBe(document.text);
  expect((await f.archive.read(f.session.token, textOnly)).photoBase64).toBeNull();
});

it('lost create reply retry after later edit preserves the newer memo', async () => {
  const f = await fixture(); const id = crypto.randomUUID(); await f.archive.put(f.session.token, id, f.request());
  await f.archive.put(f.session.token, id, f.request({ expectedRevision: 1, document: { ...document, text: '新しいメモ' } }));
  f.setState('expired');
  expect(await f.archive.put(f.session.token, id, f.request())).toEqual({ recordId: id, revision: 2 });
  expect((await f.archive.read(f.session.token, id)).document.text).toBe('新しいメモ');
});

it('parallel revision edits have one winner; photo replacement cannot bypass new-save membership', async () => {
  const f = await fixture(); const id = crypto.randomUUID(); await f.archive.put(f.session.token, id, f.request());
  const results = await Promise.allSettled(['a', 'b'].map((text) => f.archive.put(f.session.token, id,
    f.request({ expectedRevision: 1, document: { ...document, text } }))));
  expect(results.filter((result) => result.status === 'fulfilled')).toHaveLength(1);
  await expect(f.archive.put(f.session.token, id, f.request({ expectedRevision: 2, photoBase64: encodePhoto(new Uint8Array([1, 2, 3])) })))
    .rejects.toMatchObject({ code: 'PHOTO_REPLACEMENT_REQUIRES_NEW_RECORD' });
});

it('consent, grace, unknown entitlement and capacity boundaries are distinct', async () => {
  const f = await fixture({ maximumRecords: 1 });
  await expect(f.archive.put(f.session.token, crypto.randomUUID(), f.request({ consentVersion: null })))
    .rejects.toMatchObject({ code: 'PRESERVATION_CONSENT_REQUIRED' });
  f.setState('unknown');
  await expect(f.archive.put(f.session.token, crypto.randomUUID(), f.request())).rejects.toMatchObject({ code: 'ACCESS_UNCONFIRMED' });
  f.setState('grace'); await f.archive.put(f.session.token, crypto.randomUUID(), f.request());
  await expect(f.archive.put(f.session.token, crypto.randomUUID(), f.request())).rejects.toMatchObject({ code: 'ARCHIVE_CAPACITY_REACHED' });
  const small = await fixture({ quotaBytes: 1 });
  await expect(small.archive.put(small.session.token, crypto.randomUUID(), small.request())).rejects.toMatchObject({ code: 'ARCHIVE_CAPACITY_REACHED' });
});

it('concurrent reservations cannot exceed the owner record limit', async () => {
  const f = await fixture({ maximumRecords: 1 });
  const results = await Promise.allSettled([crypto.randomUUID(), crypto.randomUUID()]
    .map((id) => f.archive.put(f.session.token, id, f.request())));
  expect(results.filter((value) => value.status === 'fulfilled')).toHaveLength(1);
  expect((await f.archive.list(f.session.token)).items).toHaveLength(1);
});

it('cleanup advances beyond its first page and one failed object does not block the rest', async () => {
  const prefix = crypto.randomUUID(); const now = Date.now();
  const keys = Array.from({ length: 23 }, (_, index) => `${prefix}/${String(index).padStart(2, '0')}`);
  for (const key of keys) {
    await binding.ARCHIVE.put(key, 'encrypted');
    await binding.DB.prepare('INSERT INTO pa_pending_deletes(object_key,created_at) VALUES(?,?)').bind(key, now).run();
  }
  const bucket = new Proxy(binding.ARCHIVE, { get(target, property) {
    if (property === 'delete') return async (key: string) => {
      if (key === keys[0]) throw new Error('injected storage outage');
      return target.delete(key);
    };
    const value = Reflect.get(target, property); return typeof value === 'function' ? value.bind(target) : value;
  } });
  await expect(cleanupArchive({ db: binding.DB, bucket, now: () => now }, 20))
    .rejects.toMatchObject({ code: 'CLEANUP_INCOMPLETE' });
  await cleanupArchive({ db: binding.DB, bucket, now: () => now }, 20);
  expect(await binding.ARCHIVE.get(keys[22]!)).toBeNull();
  expect(await binding.ARCHIVE.get(keys[0]!)).not.toBeNull();
  await cleanupArchive({ db: binding.DB, bucket: binding.ARCHIVE, now: () => now + 3_600_001 }, 100);
  expect(await binding.ARCHIVE.get(keys[0]!)).toBeNull();
});

it('maintenance works while Apple, membership and public requests are disabled', async () => {
  const key = crypto.randomUUID(); await binding.ARCHIVE.put(key, 'encrypted');
  await binding.DB.prepare('INSERT INTO pa_pending_deletes(object_key,created_at) VALUES(?,?)').bind(key, Date.now()).run();
  await worker.scheduled({} as ScheduledEvent, { ...binding, CLEANUP_ENABLED: 'YES' });
  expect(await binding.ARCHIVE.get(key)).toBeNull();
});

it('can prune expired authentication metadata without running archive cleanup', async () => {
  const now=Date.now(),key=crypto.randomUUID(),expired=crypto.randomUUID(),live=crypto.randomUUID();
  await binding.ARCHIVE.put(key,'encrypted');
  await binding.DB.prepare('INSERT INTO pa_pending_deletes(object_key,created_at) VALUES(?,?)').bind(key,now).run();
  for(const [id,deadline] of [[expired,now-1],[live,now+60_000]] as const){
    await binding.DB.prepare('INSERT INTO pa_auth_challenges(challenge_id,proof_hash,nonce,created_at,expires_at) VALUES(?,?,?,?,?)')
      .bind(id,'synthetic-proof','synthetic-nonce',now-5000,deadline).run();
  }
  await worker.scheduled({} as ScheduledEvent,{...binding,CLEANUP_ENABLED:'NO',AUTH_EPHEMERAL_CLEANUP_ENABLED:'YES'});
  expect(await binding.DB.prepare('SELECT 1 FROM pa_auth_challenges WHERE challenge_id=?').bind(expired).first()).toBeNull();
  expect(await binding.DB.prepare('SELECT 1 FROM pa_auth_challenges WHERE challenge_id=?').bind(live).first()).not.toBeNull();
  expect(await binding.DB.prepare('SELECT 1 FROM pa_pending_deletes WHERE object_key=?').bind(key).first()).not.toBeNull();
  expect(await binding.ARCHIVE.get(key)).not.toBeNull();
});

it('required owner snapshots cannot silently skip scheduled repair when S3 is unavailable', async () => {
  const pending = await binding.DB.prepare(`SELECT g.owner_id,g.generation
    FROM pa_owner_recovery_generations g LEFT JOIN pa_owner_recovery_versions v
      ON v.owner_id=g.owner_id AND v.generation=g.generation WHERE v.owner_id IS NULL`)
    .all<{ owner_id: string; generation: number }>();
  const inserted: string[] = [];
  try {
    for (const row of pending.results) {
      const key = `recovery/v1/${row.owner_id}/owner/${crypto.randomUUID()}`;
      await binding.DB.prepare(`INSERT INTO pa_owner_recovery_versions
        (owner_id,generation,object_key,version_id,sha256,bytes,confirmed_at)
        VALUES(?,?,?,'synthetic-v1',?,1,1)`)
        .bind(row.owner_id, row.generation, key, 'a'.repeat(64)).run();
      inserted.push(key);
    }
    await binding.DB.prepare(`UPDATE pa_recovery_write_policy
      SET owner_snapshot_required=1 WHERE singleton=1`).run();
    await expect(worker.scheduled({} as ScheduledEvent, { ...binding, CLEANUP_ENABLED: 'NO' }))
      .rejects.toMatchObject({ code: 'PRESERVATION_UNAVAILABLE' });
  } finally {
    await binding.DB.prepare(`UPDATE pa_recovery_write_policy
      SET owner_snapshot_required=0 WHERE singleton=1`).run();
    for (const key of inserted) {
      await binding.DB.prepare('DELETE FROM pa_owner_recovery_versions WHERE object_key=?').bind(key).run();
    }
  }
});

it('session revoked during R2 upload cannot commit and leaves no live record/reservation', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  const bucket = new Proxy(binding.ARCHIVE, { get(target, property) {
    if (property === 'put') return async (...args: Parameters<R2Bucket['put']>) => {
      const result = await target.put(...args); await f.auth.revokeSession(f.session.token); return result;
    };
    const value = Reflect.get(target, property); return typeof value === 'function' ? value.bind(target) : value;
  } });
  const archive = new ArchiveStore({ ...f.options, bucket });
  await expect(archive.put(f.session.token, id, f.request())).rejects.toMatchObject({ status: 401 });
  const row = await binding.DB.prepare('SELECT 1 FROM pa_records WHERE owner_id=? AND record_id=?').bind(f.session.ownerId, id).first();
  expect(row).toBeNull();
  expect(await binding.DB.prepare('SELECT 1 FROM pa_uploads WHERE owner_id=?').bind(f.session.ownerId).first()).toBeNull();
});

it('invalid JPEG cannot become a saved record and missing/corrupt object is not a successful recovery', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  const strict = new ArchiveStore({ ...f.options, photos: { validateJPEG: async () => false } });
  await expect(strict.put(f.session.token, id, f.request())).rejects.toMatchObject({ code: 'INVALID_JPEG' });
  await f.archive.put(f.session.token, id, f.request());
  const row = await binding.DB.prepare('SELECT photo_key FROM pa_records WHERE owner_id=? AND record_id=?')
    .bind(f.session.ownerId, id).first<{ photo_key: string }>();
  await binding.ARCHIVE.delete(row!.photo_key);
  await expect(f.archive.read(f.session.token, id)).rejects.toMatchObject({ code: 'ARCHIVE_PHOTO_UNAVAILABLE' });
});

it('listing is paged and carries a mutation generation without downloading images', async () => {
  const f = await fixture();
  for (let i = 0; i < 3; i++) await f.archive.put(f.session.token, crypto.randomUUID(), f.request());
  const first = await f.archive.list(f.session.token, '', 2);
  expect(first.items).toHaveLength(2); expect(first.nextCursor).not.toBeNull();
  const last = await f.archive.list(f.session.token, first.nextCursor!, 2);
  expect(last.items).toHaveLength(1); expect(last.nextCursor).toBeNull(); expect(last.generation).toBe(first.generation);
  expect(JSON.stringify(first)).not.toContain('photoBase64');
});

it('visible listing filters 1500 internal parts before key use while preserving manual and source-missing records and cursors', async () => {
  const f = await fixture(); const ids=[crypto.randomUUID(),crypto.randomUUID(),crypto.randomUUID()].sort();
  for(const id of ids)await f.archive.put(f.session.token,id,f.request());
  // An old manual index remains visible; missing legacy source rows also remain.
  await binding.DB.prepare(`INSERT INTO pa_tool_record_sources(owner_id,record_id,snapshot_id,kind)
    VALUES(?,?,?,'index')`).bind(f.session.ownerId,ids[1],ids[1]).run();
  await binding.DB.prepare(`WITH RECURSIVE ids(n) AS(SELECT 1 UNION ALL SELECT n+1 FROM ids WHERE n<1500)
    INSERT INTO pa_records(owner_id,record_id,revision,initial_fingerprint,initial_operation,metadata,quota_bytes)
    SELECT ?,'00000000-0000-4000-8000-'||printf('%012d',n),1,'synthetic','synthetic',X'01',1 FROM ids`)
    .bind(f.session.ownerId).run();
  await binding.DB.prepare(`INSERT INTO pa_tool_record_sources(owner_id,record_id,snapshot_id,kind,upload_snapshot_id)
    SELECT owner_id,record_id,record_id,CASE WHEN CAST(substr(record_id,25) AS INTEGER)%3=0 THEN 'index'
      WHEN CAST(substr(record_id,25) AS INTEGER)%3=1 THEN 'json' ELSE 'photo' END,
      CASE WHEN CAST(substr(record_id,25) AS INTEGER)%3=0 THEN record_id ELSE NULL END
    FROM pa_records WHERE owner_id=? AND metadata=X'01'`).bind(f.session.ownerId).run();
  let opens=0;
  const archive=new ArchiveStore({...f.options,keys:{...f.options.keys,async open(value,context){
    opens++;return f.options.keys.open(value,context);
  }}});
  const services:Services={auth:f.auth,archive,verifier:{verifyNativeAuthorization:async()=>f.identity}};
  const headers={authorization:`Bearer ${f.session.token}`};
  const first=await (await route(new Request('https://preservation.test/v1/records?view=visible&limit=2',{headers}),services)).json() as
    {items:{recordId:string}[];nextCursor:string;generation:number};
  expect(first.items.map(x=>x.recordId)).toEqual(ids.slice(0,2));expect(first.nextCursor).toBe(ids[1]);
  const last=await archive.list(f.session.token,first.nextCursor,2,true);
  expect(last.items.map(x=>x.recordId)).toEqual(ids.slice(2));expect(last.nextCursor).toBeNull();expect(last.generation).toBe(first.generation);
  expect(opens).toBe(3);
  // Omitted mode still attempts to decrypt the raw synthetic internal rows.
  await expect(archive.list(f.session.token,'',2)).rejects.toMatchObject({code:'ARCHIVE_INTEGRITY_FAILED'});
  for(const query of ['view=unknown','view=','view=visible&view=visible'])await expect(route(
    new Request(`https://preservation.test/v1/records?${query}`,{headers}),services)).rejects.toMatchObject({code:'INVALID_REQUEST'});
});

it('HTTP stays disabled until both the environment gate and recovery policy are active', async () => {
  const request = new Request('https://preservation.test/v1/records', { headers: { 'CF-Connecting-IP': '192.0.2.1' } });
  const closed = await worker.fetch(request, binding as Env);
  expect(closed.status).toBe(503); expect(closed.headers.get('cache-control')).toBe('no-store');
  expect(await closed.json()).toEqual({ error: { code: 'PRESERVATION_DISABLED' } });
  const missing = await worker.fetch(request, { ...binding, PRESERVATION_ENABLED: 'YES',
    REQUEST_LIMITER: { limit: async () => ({ success: true }) } });
  expect(await missing.json()).toEqual({ error: { code: 'RECOVERY_POLICY_INACTIVE' } });
});

it('HTTP record endpoints use bearer identity and fixed document fields, never caller-supplied owner', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  const services: Services = { auth: f.auth, archive: f.archive, verifier: { verifyNativeAuthorization: async () => f.identity } };
  const url = `https://preservation.test/v1/records/${id}`;
  const headers = { authorization: `Bearer ${f.session.token}`, 'content-type': 'application/json' };
  const put = await route(new Request(url, { method: 'PUT', headers, body: JSON.stringify(f.request()) }), services);
  expect(put.status).toBe(200); expect(await put.json()).toEqual({ recordId: id, revision: 1 });
  await expect(route(new Request(url, { method: 'PUT', headers, body: JSON.stringify(f.request({ ownerId: 'other' })) }), services))
    .rejects.toMatchObject({ code: 'INVALID_RECORD' });
  const get = await route(new Request(url, { headers }), services);
  expect((await get.json() as { document: ArchiveDocument }).document).toEqual(document);
});

it('usage starts empty without creating inventory and never queries membership, keys or photos', async () => {
  const f = await fixture();
  const unavailable = async (): Promise<never> => { throw new Error('must not be called'); };
  const archive = new ArchiveStore({ ...f.options, membership: { status: unavailable },
    keys: { seal: unavailable, open: unavailable }, photos: { validateJPEG: unavailable } });
  expect(await archive.usage(f.session.token)).toEqual({ version: 1, accounting: 'encrypted-records-v1',
    toolSnapshots: { maximumIndexVersion: 4, strictPartDeletion: true, metadataBatchVersion: 0,
      supportedTools: ['CareHandoff','CatCare','CatIdentity','CatPreparedness','EvacuationPreparation','FamilyNotebook','LostCatDrafts','PhotoMemoryNotes','ShowcasePhotos','VeterinaryVisits'] },
    storage: { usedBytes: 0, reservedBytes: 0, limitBytes: 100_000, availableBytes: 100_000, overLimit: false },
    records: { saved: 0, pending: 0, maximumRecords: 100, creationLimitReached: false } });
  expect(await binding.DB.prepare('SELECT 1 FROM pa_inventory WHERE owner_id=?').bind(f.session.ownerId).first()).toBeNull();
});

it('exposes product policy without relabelling physical usage or changing existing records', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  const before = await f.archive.usage(f.session.token);
  const archive = new ArchiveStore({ ...f.options, productQuotaSettings: {} });
  const response = await route(new Request('https://preserve.example/v1/usage?productQuotaVersion=2', {
    headers: { authorization: `Bearer ${f.session.token}` },
  }), { auth: f.auth, archive } as Services);
  expect(response.status).toBe(200);
  const result = await response.json() as typeof before & { productQuota: { usage: null } };
  expect(result.storage).toEqual(before.storage);
  expect(result.records).toEqual(before.records);
  expect(result.productQuota).toMatchObject({ usage: null, accountingStatus: 'not_available',
    enforcementStatus: 'not_enabled', policy: { version: 2, plus: { limitBytes: 3_000_000_000, maximumRecords: 3000, includesAppleFamily: false } } });
  for(const query of ['', '?productQuotaVersion=1']) {
    const old = await route(new Request('https://preserve.example/v1/usage'+query, {headers: {authorization:`Bearer ${f.session.token}`}}), {auth:f.auth,archive} as Services);
    const legacy = await old.json() as typeof before;
    expect(old.status).toBe(200);expect(legacy.productQuota).toBeUndefined();
    expect(legacy.storage).toEqual(before.storage);expect(legacy.records).toEqual(before.records);
  }
  const malformed = new ArchiveStore({ ...f.options, productQuotaSettings: { PRODUCT_PLUS_BYTES: 'bad' } });
  expect((await malformed.usage(f.session.token,2)).productQuota).toMatchObject({ configurationStatus: 'invalid', policy: null });
  expect((await malformed.read(f.session.token, id)).revision).toBe(1);
  const expanded = new ArchiveStore({ ...f.options, productQuotaSettings: { PRODUCT_PLUS_BYTES: '5000000000' } });
  expect((await expanded.usage(f.session.token)).storage).toEqual(before.storage);
  expect((await expanded.read(f.session.token, id)).document).toEqual(document);
});

it('deleted IDs prevent replay without consuming a new active record slot', async () => {
  const f = await fixture({ maximumRecords: 1 }); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  const saved = await f.archive.usage(f.session.token);
  expect(saved.records).toEqual({ saved: 1, pending: 0, maximumRecords: 1, creationLimitReached: true });
  expect(saved.storage.usedBytes).toBeGreaterThan(photo.length);
  expect(saved.storage.availableBytes).toBe(100_000 - saved.storage.usedBytes);
  f.setState('expired');
  await f.archive.put(f.session.token, id, f.request({ expectedRevision: 1,
    document: { ...document, text: document.text.repeat(10) } }));
  expect((await f.archive.usage(f.session.token)).storage.usedBytes).toBeGreaterThan(saved.storage.usedBytes);
  await f.archive.remove(f.session.token, id, 2);
  const removed = await f.archive.usage(f.session.token);
  expect(removed.storage.usedBytes).toBe(0); expect(removed.storage.availableBytes).toBe(100_000);
  expect(removed.records).toEqual({ saved: 0, pending: 0, maximumRecords: 1, creationLimitReached: false });
  // Pending physical erasure is not customer quota, nor a seven-day undo period.
  expect(await binding.DB.prepare('SELECT 1 FROM pa_pending_deletes').first()).not.toBeNull();
  f.setState('active');
  const replacement = crypto.randomUUID();
  await f.archive.put(f.session.token, replacement, f.request());
  expect((await f.archive.usage(f.session.token)).records)
    .toEqual({ saved: 1, pending: 0, maximumRecords: 1, creationLimitReached: true });
  await expect(f.archive.put(f.session.token, id, f.request()))
    .rejects.toMatchObject({ code: 'RECORD_DELETED' });
  await expect(f.archive.put(f.session.token, crypto.randomUUID(), f.request()))
    .rejects.toMatchObject({ code: 'ARCHIVE_CAPACITY_REACHED' });
  await f.archive.remove(f.session.token, replacement, 1);
  const concurrent = await Promise.allSettled([crypto.randomUUID(), crypto.randomUUID()]
    .map(nextId => f.archive.put(f.session.token, nextId, f.request())));
  expect(concurrent.filter(result => result.status === 'fulfilled')).toHaveLength(1);
  expect(concurrent.filter(result => result.status === 'rejected'))
    .toMatchObject([{ reason: { code: 'ARCHIVE_CAPACITY_REACHED' } }]);
});

it('pauses only new intake before decoding and preserves retry/read/edit/delete', async () => {
  const f = await fixture();
  const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  let admissions = 0; let decodes = 0;
  const paused = new ArchiveStore({ ...f.options, requireIntakeControl: true,
    intakeControl: { async admit() { admissions++; throw new ServiceError('PRESERVATION_INTAKE_PAUSED', 503); } },
    photos: { async validateJPEG() { decodes++; return true; } } });
  await expect(paused.put(f.session.token, crypto.randomUUID(), f.request()))
    .rejects.toMatchObject({ code: 'PRESERVATION_INTAKE_PAUSED', status: 503 });
  expect(decodes).toBe(0);
  expect(await paused.put(f.session.token, id, f.request())).toEqual({ recordId: id, revision: 1 });
  expect((await paused.read(f.session.token, id)).document.text).toBe(document.text);
  expect((await paused.usage(f.session.token)).records.saved).toBe(1);
  await paused.put(f.session.token, id, f.request({ expectedRevision: 1,
    document: { ...document, text: '新規停止中も既存メモは残す' } }));
  await paused.remove(f.session.token, id, 2);
  expect(admissions).toBe(1);
  const missing = new ArchiveStore({ ...f.options, requireIntakeControl: true });
  await expect(missing.put(f.session.token, crypto.randomUUID(), f.request()))
    .rejects.toMatchObject({ code: 'PRESERVATION_INTAKE_PAUSED' });
});

it('reserves new intake before recovery, key use or malformed photo/document parsing', async () => {
  const f = await fixture();
  let work = 0; const unavailable = async (): Promise<never> => { work++; throw new Error('must not run'); };
  const amounts: number[] = [];
  const archive = new ArchiveStore({ ...f.options, requireIntakeControl: true, requireOwnerRecovery: true,
    ownerRecovery: { copyCurrent: unavailable } as unknown as OwnerRecoveryCopy,
    keys: { seal: unavailable, open: unavailable }, photos: { validateJPEG: unavailable },
    intakeControl: { async admit(amount) {
      amounts.push(amount); throw new ServiceError('PRESERVATION_INTAKE_PAUSED', 503);
    } } });
  for (const input of [f.request(), f.request({ document: null }),
    f.request({ photoBase64: '!'.repeat(1_000_000) }), f.request({ expectedRevision: 1 }), null]) {
    await expect(archive.put(f.session.token, crypto.randomUUID(), input))
      .rejects.toMatchObject({ code: 'PRESERVATION_INTAKE_PAUSED' });
  }
  expect(work).toBe(0); expect(amounts).toHaveLength(5);
  expect(amounts[2]).toBe(750_000 + 512 * 1024 + 8192);
  f.setState('expired');
  await expect(archive.put(f.session.token, crypto.randomUUID(), f.request()))
    .rejects.toMatchObject({ code: 'NEW_SAVE_REQUIRES_MEMBERSHIP' });
  expect(amounts).toHaveLength(5);
});

it('pilot mutation stop covers edit and retry without stopping existing read/list/delete', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  let attempts = 0;
  const archive = new ArchiveStore({ ...f.options, mutationAdmission: {
    async admitMutation(ownerId) {
      expect(ownerId).toBe(f.session.ownerId); attempts++;
      throw new ServiceError('PILOT_WRITES_PAUSED', 503);
    },
  } });
  for (const request of [f.request(), f.request({ expectedRevision: 1 }), f.request({ document: null })]) {
    await expect(archive.put(f.session.token, id, request)).rejects.toMatchObject({ code: 'PILOT_WRITES_PAUSED' });
  }
  expect(attempts).toBe(3);
  expect((await archive.read(f.session.token, id)).document).toEqual(document);
  expect((await archive.list(f.session.token)).items).toHaveLength(1);
  await archive.remove(f.session.token, id, 1);
  expect(attempts).toBe(3);
});

it('charges general edit/retry/malformed PUT bytes before work and preserves reads/list/delete at the byte stop', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  const amount = Math.ceil(encodePhoto(photo)!.length / 4) * 3 + 512 * 1024 + 8192;
  const now = f.options.now();
  await binding.DB.prepare(`UPDATE pa_intake_control SET enabled=1,reviewed_at=?,valid_until=?,
    forecast_yen=1,pause_forecast_yen=2,daily_mutation_limit=100,monthly_mutation_limit=100,
    monthly_mutation_bytes_limit=?,mutation_month='1970-01',monthly_mutation_bytes=0`)
    .bind(now, now + 86_400_000, amount * 3).run();
  await binding.DB.prepare('UPDATE pa_intake_renewal SET enabled=1,approved_until=?').bind(now+86_400_000).run();
  const archive = new ArchiveStore({...f.options,
    mutationAdmission: new IntakeControl(binding.DB, f.options.now, {requireRenewalAuthority: true})});
  await expect(archive.put(f.session.token, id, f.request({document: null})))
    .rejects.toMatchObject({code: 'INVALID_RECORD'});
  await archive.put(f.session.token, id, f.request()); // An unchanged retry is still charged.
  await archive.put(f.session.token, id, f.request({expectedRevision: 1,
    document: {...document, text: '再送も計数する'}}));
  expect(await binding.DB.prepare('SELECT monthly_mutations,monthly_mutation_bytes FROM pa_intake_control').first())
    .toEqual({monthly_mutations: 3, monthly_mutation_bytes: amount * 3});
  let work = 0; const unavailable = async () => { work++; throw new Error('must not run'); };
  const stopped = new ArchiveStore({...f.options, requireOwnerRecovery: true,
    ownerRecovery: {copyCurrent: unavailable} as unknown as OwnerRecoveryCopy,
    keys: {seal: unavailable, open: unavailable}, photos: {validateJPEG: unavailable},
    mutationAdmission: new IntakeControl(binding.DB, f.options.now, {requireRenewalAuthority: true})});
  for (const nextId of [id, crypto.randomUUID()]) {
    await expect(stopped.put(f.session.token, nextId, f.request({expectedRevision: 2})))
      .rejects.toMatchObject({code: 'PRESERVATION_INTAKE_PAUSED'});
  }
  expect(work).toBe(0);
  expect((await archive.read(f.session.token, id)).document.text).toBe('再送も計数する');
  expect((await archive.list(f.session.token)).items).toHaveLength(1);
  await archive.remove(f.session.token, id, 2);
  expect(await binding.DB.prepare('SELECT monthly_mutation_bytes FROM pa_intake_control').first())
    .toEqual({monthly_mutation_bytes: amount * 3});
});

it('usage accounts for an in-flight upload exactly once before and after its atomic commit', async () => {
  const f = await fixture({ maximumRecords: 1 });
  let release!: () => void; let entered!: () => void;
  const gate = new Promise<void>(resolve => { release = resolve; });
  const waiting = new Promise<void>(resolve => { entered = resolve; });
  const bucket = new Proxy(binding.ARCHIVE, { get(target, property) {
    if (property === 'put') return async (...args: Parameters<R2Bucket['put']>) => {
      entered(); await gate; return target.put(...args);
    };
    const value = Reflect.get(target, property); return typeof value === 'function' ? value.bind(target) : value;
  } });
  const archive = new ArchiveStore({ ...f.options, bucket });
  const upload = archive.put(f.session.token, crypto.randomUUID(), f.request());
  let reserved = 0;
  try {
    await waiting;
    const during = await archive.usage(f.session.token);
    reserved = during.storage.reservedBytes;
    expect(reserved).toBeGreaterThan(0); expect(during.storage.usedBytes).toBe(0);
    expect(during.records).toEqual({ saved: 0, pending: 1, maximumRecords: 1, creationLimitReached: true });
    expect(during.storage.availableBytes).toBe(100_000 - reserved);
  } finally { release(); await upload; }
  const after = await archive.usage(f.session.token);
  expect(after.storage.usedBytes).toBe(reserved); expect(after.storage.reservedBytes).toBe(0);
  expect(after.records).toEqual({ saved: 1, pending: 0, maximumRecords: 1, creationLimitReached: true });
});

it('expired reservations remain allocated until cleanup releases them, not merely until the clock passes', async () => {
  const f = await fixture(); const now = 1_790_035_200_000;
  await binding.DB.prepare('INSERT INTO pa_inventory(owner_id) VALUES(?)').bind(f.session.ownerId).run();
  await binding.DB.prepare(`INSERT INTO pa_uploads(operation_id,owner_id,record_id,object_key,reserved_bytes,expires_at)
    VALUES(?,?,?,?,?,?)`).bind(crypto.randomUUID(), f.session.ownerId, crypto.randomUUID(), crypto.randomUUID(), 500, now - 1).run();
  expect((await f.archive.usage(f.session.token)).storage.reservedBytes).toBe(500);
  await f.archive.cleanup();
  expect((await f.archive.usage(f.session.token)).storage.reservedBytes).toBe(0);
  expect((await f.archive.usage(f.session.token)).records.pending).toBe(0);
});

it('concurrent byte reservations cannot overbook while a lower quota never deletes or locks existing records', async () => {
  const f = await fixture(); const id = crypto.randomUUID();
  await f.archive.put(f.session.token, id, f.request());
  const size = (await f.archive.usage(f.session.token)).storage.usedBytes;
  const bounded = new ArchiveStore({ ...f.options, quotaBytes: size * 2 });
  const attempts = await Promise.allSettled([crypto.randomUUID(), crypto.randomUUID()]
    .map(newId => bounded.put(f.session.token, newId, f.request())));
  expect(attempts.filter(value => value.status === 'fulfilled')).toHaveLength(1);
  expect(attempts.filter(value => value.status === 'rejected')).toMatchObject([
    { reason: { code: 'ARCHIVE_CAPACITY_REACHED' } }]);
  expect((await bounded.usage(f.session.token)).storage).toEqual({ usedBytes: size * 2,
    reservedBytes: 0, limitBytes: size * 2, availableBytes: 0, overLimit: false });
  const reduced = new ArchiveStore({ ...f.options, quotaBytes: 1 });
  f.setState('expired');
  expect((await reduced.usage(f.session.token)).storage).toMatchObject({ availableBytes: 0, overLimit: true });
  expect((await reduced.read(f.session.token, id)).document).toEqual(document);
  await reduced.put(f.session.token, id, f.request({ expectedRevision: 1, document: { ...document, text: '期限後も編集' } }));
  expect((await reduced.list(f.session.token)).items).toHaveLength(2);
});

it('atomically bounds new storage across owners without blocking existing records', async () => {
  const baseline = (await binding.DB.prepare(`SELECT coalesce(sum(used_bytes+reserved_bytes),0) AS bytes
    FROM pa_inventory`).first<{ bytes: number }>())!.bytes;
  const f = await fixture();
  const firstId = crypto.randomUUID();
  await f.archive.put(f.session.token, firstId, f.request());
  const bytes = (await f.archive.usage(f.session.token)).storage.usedBytes;
  const other = await f.auth.establish({ ...f.identity, subject: crypto.randomUUID() });
  const bounded = new ArchiveStore({ ...f.options, globalActiveBytesLimit: baseline + bytes * 2 });
  const attempts = await Promise.allSettled([
    bounded.put(f.session.token, crypto.randomUUID(), f.request()),
    bounded.put(other.token, crypto.randomUUID(), f.request()),
  ]);
  expect(attempts.filter(value => value.status === 'fulfilled'),
    JSON.stringify(attempts.map(value => value.status === 'rejected'
      ? { status: value.status, reason: String(value.reason), code: value.reason?.code } : value)))
    .toHaveLength(1);
  expect(attempts.filter(value => value.status === 'rejected'))
    .toMatchObject([{ reason: { code: 'ARCHIVE_CAPACITY_REACHED' } }]);
  const total = await binding.DB.prepare('SELECT sum(used_bytes+reserved_bytes) AS bytes FROM pa_inventory')
    .first<{ bytes: number }>();
  expect(total?.bytes).toBe(baseline + bytes * 2);
  const closed = new ArchiveStore({ ...f.options, globalActiveBytesLimit: 1 });
  expect((await closed.read(f.session.token, firstId)).recordId).toBe(firstId);
  expect((await closed.list(f.session.token)).items.length).toBeGreaterThan(0);
  await expect(closed.put(f.session.token, crypto.randomUUID(), f.request()))
    .rejects.toMatchObject({ code: 'ARCHIVE_CAPACITY_REACHED' });
  const unconfigured = new ArchiveStore({ ...f.options, requireGlobalAdmissionLimit: true });
  await expect(unconfigured.put(f.session.token, crypto.randomUUID(), f.request()))
    .rejects.toMatchObject({ code: 'PRESERVATION_NOT_CONFIGURED' });
  expect((await unconfigured.read(f.session.token, firstId)).recordId).toBe(firstId);
  await unconfigured.put(f.session.token, firstId, f.request({ expectedRevision: 1,
    document: { ...document, text: '保存済みのメモを編集' } }));
  expect((await unconfigured.read(f.session.token, firstId)).revision).toBe(2);
  expect(() => new ArchiveStore({ ...f.options, globalActiveBytesLimit: Number.NaN }))
    .toThrowError(expect.objectContaining({ code: 'PRESERVATION_NOT_CONFIGURED' }));
});

it('applies the global capacity fence to concurrent growth while allowing smaller edits', async () => {
  const f = await fixture();
  const { token } = f.session;
  const ids = [crypto.randomUUID(), crypto.randomUUID()];
  for (const id of ids) await f.archive.put(token, id, f.request());
  const occupied = (await binding.DB.prepare('SELECT sum(used_bytes+reserved_bytes) AS n FROM pa_inventory').first<{ n: number }>())!.n;
  const archive = new ArchiveStore({ ...f.options, globalActiveBytesLimit: occupied + 230 });
  const results = await Promise.allSettled(ids.map(id => archive.put(token, id, f.request({
    expectedRevision: 1, document: { ...document, text: 'x'.repeat(170) },
  }))));
  expect(results.filter(result => result.status === 'fulfilled')).toHaveLength(1);
  expect(results.find(result => result.status === 'rejected')).toMatchObject({ reason: { code: 'ARCHIVE_CAPACITY_REACHED' } });
  const id = ids[results.findIndex(result => result.status === 'fulfilled')]!;
  const over = new ArchiveStore({ ...f.options, globalActiveBytesLimit: 1 });
  await expect(over.put(token, id, f.request({ expectedRevision: 2, document: { ...document, text: '短い記録' } })))
    .resolves.toMatchObject({ revision: 3 });
});

it('usage rejects inconsistent inventory instead of reporting an empty or inflated archive', async () => {
  const f = await fixture(); await f.archive.put(f.session.token, crypto.randomUUID(), f.request());
  await binding.DB.prepare('UPDATE pa_inventory SET used_bytes=used_bytes+1 WHERE owner_id=?').bind(f.session.ownerId).run();
  await expect(f.archive.usage(f.session.token)).rejects.toMatchObject({ code: 'ARCHIVE_ACCOUNTING_UNAVAILABLE' });
  await binding.DB.prepare('DELETE FROM pa_inventory WHERE owner_id=?').bind(f.session.ownerId).run();
  await expect(f.archive.usage(f.session.token)).rejects.toMatchObject({ code: 'ARCHIVE_ACCOUNTING_UNAVAILABLE' });
  expect((await f.archive.list(f.session.token)).items).toHaveLength(1);
});

it('usage rechecks session revocation after its snapshot and refuses expired or disabled owners', async () => {
  const f = await fixture(); let reads = 0;
  const archive = new ArchiveStore({ ...f.options, auth: { requireSession: async token => {
    if (++reads === 2) await f.auth.revokeSession(token);
    return f.auth.requireSession(token);
  } } });
  await expect(archive.usage(f.session.token)).rejects.toMatchObject({ status: 401 });
  const second = await f.auth.establish(f.identity);
  await f.auth.revokeOwner(second.ownerId);
  await expect(f.archive.usage(second.token)).rejects.toMatchObject({ status: 401 });
  const expired = await fixture(); expired.setNow(1_790_035_200_000 + 15 * 60_000);
  await expect(expired.archive.usage(expired.session.token)).rejects.toMatchObject({ status: 401 });
});

it('HTTP usage is owner-isolated, read-only, no-store, and accepts neither owner selectors nor anonymous requests', async () => {
  const f = await fixture(); await f.archive.put(f.session.token, crypto.randomUUID(), f.request());
  const other = await f.auth.establish({ ...f.identity, subject: crypto.randomUUID() });
  const services: Services = { auth: f.auth, archive: f.archive, verifier: { verifyNativeAuthorization: async () => f.identity } };
  const url = 'https://preservation.test/v1/usage';
  const headers = { authorization: `Bearer ${other.token}` };
  const result = await route(new Request(url, { headers }), services);
  expect(result.status).toBe(200); expect(result.headers.get('cache-control')).toBe('no-store');
  const data = await result.json() as { records: { saved: number }; storage: { usedBytes: number } };
  expect(data.records.saved).toBe(0); expect(data.storage.usedBytes).toBe(0);
  expect(JSON.stringify(data)).not.toContain(f.session.ownerId);
  await expect(route(new Request(`${url}?ownerId=${f.session.ownerId}`, { headers }), services))
    .rejects.toMatchObject({ code: 'INVALID_REQUEST' });
  await expect(route(new Request(url), services)).rejects.toMatchObject({ status: 401 });
  await expect(route(new Request(url, { headers, method: 'POST' }), services)).rejects.toMatchObject({ status: 404 });
  expect((await worker.fetch(new Request(url, { headers }), binding as Env)).status).toBe(503);
});

it('the additive owner index preserves populated accounting and avoids scanning other owners uploads', async () => {
  const f = await fixture(); await f.archive.put(f.session.token, crypto.randomUUID(), f.request());
  await binding.DB.prepare(`INSERT INTO pa_uploads(operation_id,owner_id,record_id,object_key,reserved_bytes,expires_at)
    VALUES(?,?,?,?,?,?)`).bind(crypto.randomUUID(), f.session.ownerId, crypto.randomUUID(), crypto.randomUUID(), 500, 1_790_035_200_001).run();
  const before = await f.archive.usage(f.session.token);
  // Local isolated test DB only: reproduce the populated pre-0004 schema, then
  // run the actual migration SQL. Never edit a previously-applied migration.
  await binding.DB.prepare('DROP INDEX pa_upload_owner_bytes').run();
  const migration = (env as unknown as { TEST_MIGRATIONS: D1Migration[] }).TEST_MIGRATIONS
    .find(item => item.name === '0004_upload_owner_index.sql');
  expect(migration).toBeDefined();
  await binding.DB.batch(migration!.queries.map(query => binding.DB.prepare(query)));
  expect(await f.archive.usage(f.session.token)).toEqual(before);
  for (const expression of ['count(*)', 'coalesce(sum(reserved_bytes),0)']) {
    const plan = await binding.DB.prepare(`EXPLAIN QUERY PLAN SELECT ${expression} FROM pa_uploads u WHERE u.owner_id=?`)
      .bind(f.session.ownerId).all<{ detail: string }>();
    expect(plan.results.some(row => row.detail.includes('SEARCH u USING COVERING INDEX pa_upload_owner_bytes'))).toBe(true);
    expect(plan.results.some(row => row.detail.includes('SCAN u'))).toBe(false);
  }
});
