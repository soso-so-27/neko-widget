import test from 'node:test';
import assert from 'node:assert/strict';
import { lookupIOSBuild, safeText, validationSummary } from './asc-readonly.mjs';
test('summary excludes identities, links, and remediation command IDs', () => {
  const result=validationSummary({appId:'1234567890',versionId:'private-version',summary:{errors:1},checks:[{
    id:'build.missing',severity:'error',resourceId:'private-build',message:'App 1234567890 private-version key-secret person@example.com',
    remediation:'https://example.com/private-build private-build',resourceType:'builds'}]},['key-secret']);
  const text=JSON.stringify(result);
  for (const value of ['1234567890','private-version','private-build','key-secret','person@example.com','https://']) assert.ok(!text.includes(value));
  assert.equal(result.checks[0].id,'build.missing');
  assert.equal(result.summary.errors,1);
});
test('unknown IDs and newlines cannot leak through free-form findings',()=>{
  assert.equal(safeText('1234567890\nabc@example.com'), '[resource] [email]');
});

const app = '6801962436';
const build = '461';
const empty = {data: [], links: {next: null}, meta: {paging: {total: 0}}};
const row = {type: 'builds', id: 'fake-id', attributes: {version: build}};

test('checks the exact iOS app and build across all processing states', () => {
  const reads = [];
  assert.equal(lookupIOSBuild(args => { reads.push(args); return empty; }, app, build), null);
  assert.deepEqual(reads, [['builds','list','--app',app,'--platform','IOS','--build-number',build,
    '--processing-state','all','--include','betaGroups,buildBetaDetail','--output','json']]);
});

test('a build in any processing state is never reported as absent', () => {
  for (const state of ['VALID','PROCESSING','INVALID','FAILED']) {
    const result = {...row, attributes: {...row.attributes, processingState: state}};
    const response = {data: [result], included: [{type: 'buildBetaDetails'}]};
    assert.deepEqual(lookupIOSBuild(() => response, app, build), {builds: response, result});
  }
});

test('an incomplete or mismatched result cannot establish absence', () => {
  for (const response of [null, {}, {data: null}, {data: {}}, {...empty, errors: [{}]},
    {...empty, links: {next: 'next'}}, {...empty, meta: {paging: {total: 1}}},
    {data: [row, row]}, {data: [null]}, {data: [{...row, type: 'apps'}]},
    {data: [{...row, attributes: {version: '460'}}]}]) {
    assert.throws(() => lookupIOSBuild(() => response, app, build));
  }
  assert.throws(() => lookupIOSBuild(() => { throw Error('Read unavailable'); }, app, build), /Read unavailable/);
  assert.throws(() => lookupIOSBuild(() => empty, 'different-app', build));
  assert.throws(() => lookupIOSBuild(() => empty, app, '--help'));
});
