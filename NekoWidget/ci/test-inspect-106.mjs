import test from 'node:test';
import assert from 'node:assert/strict';
import { inspect106, read106 } from './inspect-106.mjs';

const base = '/v1/apps/6801962436';
const versions = base + '/appStoreVersions?filter[platform]=IOS&limit=200';
const reviews = base + '/reviewSubmissions?limit=200';
const builds = '/v1/builds?filter[app]=6801962436&filter[version]=462&filter[preReleaseVersion.platform]=IOS&limit=200';
const entity = (type, id, attributes) => ({type, id, attributes});
const previous = () => entity('appStoreVersions', 'old', {
  platform:'IOS', versionString:'1.0.5', appVersionState:'READY_FOR_DISTRIBUTION', appStoreState:'READY_FOR_SALE',
});
const target = () => entity('appStoreVersions', 'new', {
  platform:'IOS', versionString:'1.0.6', appVersionState:'PREPARE_FOR_SUBMISSION', releaseType:'MANUAL',
});
const review = (id, state, platform='IOS') => entity('reviewSubmissions', id, {state,platform});
const build = () => entity('builds','candidate',{version:'462', expired:true});
const page = (...data) => ({data, meta:{paging:{total:data.length}}, links:{next:null}});
function setup() {
  const db = {
    [base]: {data:entity('apps','6801962436',{bundleId:'jp.nekowidget.app', other:'OMIT_ME'})},
    [versions]:page(previous()), [reviews]:page(), [builds]:page(),
  };
  const calls=[];
  const run=()=>inspect106(async (...args)=>{
    calls.push(args);
    return db[args[0]];
  });
  return {db,calls,run};
}
test('four fixed GET paths only; missing target is distinct from a non-draft',async()=>{
  const {calls,run}=setup();
  assert.deepEqual(await run(), {live105:true,exists106:false,draft106:null,manual106:null,openIOSReviews:0,occupied462:false});
  assert.deepEqual(calls, [base,versions,reviews,builds].map(path=>[path]));
});
test('manual draft, open iOS only, occupied even if expired',async()=>{
  const {db,run}=setup();
  db[versions]=page(previous(),target());
  db[reviews]=page(review('a','COMPLETE'),review('b','IN_REVIEW'),review('c','READY_FOR_REVIEW','MAC_OS'));
  db[builds]=page(build());
  assert.deepEqual(await run(), {live105:true,exists106:true,draft106:true,manual106:true,openIOSReviews:1,occupied462:true});
});
test('report non-live prior, non-draft and automatic release separately',async()=>{
  const {db,run}=setup();
  const older=previous(), newer=target();
  delete older.attributes.appVersionState;
  older.attributes.appStoreState='REMOVED_FROM_SALE';
  Object.assign(newer.attributes,{releaseType:'AFTER_APPROVAL',appVersionState:'WAITING_FOR_REVIEW'});
  db[versions]=page(older,newer);
  assert.deepEqual(await run(),{live105:false,exists106:true,draft106:false,manual106:false,openIOSReviews:0,occupied462:false});
});
for (const [name,change] of Object.entries({
  wrongApp:d=>d[base].data.id='123',
  wrongBundle:d=>d[base].data.attributes.bundleId='example',
  wrongPlatform:d=>d[versions].data[0].attributes.platform='MAC_OS',
  wrongBuildApp:d=>{ const b=build(); b.relationships={app:{data:{type:'apps',id:'987'}}}; d[builds]=page(b); },
  wrongNumber:d=>{const b=build(); b.attributes.version='461'; d[builds]=page(b);},
  wrongType:d=>d[builds]=page(review('a','COMPLETE')),
  missingPrior:d=>d[versions]=page(),
  mismatchedStates:d=>d[versions].data[0].attributes.appStoreState='IN_REVIEW',
  missingRelease:d=>{const t=target(); delete t.attributes.releaseType; d[versions]=page(previous(),t);},
  duplicateVersion:d=>d[versions]=page(previous(),target(),{...target(),id:'other'}),
  duplicateBuild:d=>d[builds]=page(build(),{...build(),id:'second'}),
  duplicateReview:d=>d[reviews]=page(review('a','COMPLETE'),review('a','COMPLETE')),
  missingPlatform:d=>d[reviews]=page(review('a','READY_FOR_REVIEW',null)),
  missingReviewState:d=>d[reviews]=page(review('a',undefined)),
  incompleteBuilds:d=>d[builds].meta.paging.total=1,
  unknownTotal:d=>delete d[reviews].meta,
  partialPage:d=>d[versions].links.next='OMIT_ME',
  apiError:d=>d[builds].errors=[{detail:'OMIT_ME'}],
  badEnvelope:d=>d[versions]=null,
})){
  test('reject '+name,async()=>{
    const {db,run}=setup();
    change(db);
    await assert.rejects(run,{message:'ASC106_INCOMPLETE_OR_AMBIGUOUS'});
  });
}
test('transport errors are redacted',async()=>{
  await assert.rejects(inspect106(async()=>{throw Error('OMIT_ME');}),{message:'ASC106_GET_FAILED'});
});

test('the transport only issues fixed Apple GETs with no redirect or body', async () => {
  const {db} = setup();
  const calls = [];
  const result = await read106('fake-token', async (url, options) => {
    calls.push(url);
    assert.equal(options.method, 'GET');
    assert.equal(options.body, undefined);
    assert.equal(options.redirect, 'error');
    assert.equal(options.headers.Authorization, 'Bearer fake-token');
    assert.ok(options.signal instanceof AbortSignal);
    return {status:200, json:async()=>db[url.slice('https://api.appstoreconnect.apple.com'.length)]};
  });
  assert.deepEqual(calls, [base,versions,reviews,builds].map(p=>'https://api.appstoreconnect.apple.com'+p));
  assert.equal(result.occupied462, false);
  assert.doesNotMatch(JSON.stringify(result), /private|fake-token|OMIT_ME|6801962436/);
});
for (const status of [206,302,401,403,404,429,500]) {
  test('HTTP '+status+' never establishes an empty list', async () => {
    const {db} = setup();
    await assert.rejects(read106('fake-token', async url => {
      const path = url.slice('https://api.appstoreconnect.apple.com'.length);
      return {status:path===builds ? status : 200, json:async()=>db[path]};
    }), {message:'ASC106_GET_FAILED'});
  });
}
test('the transport rejects unreadable responses', async () => {
  await assert.rejects(read106('fake-token', async () => ({status:200, json:async()=>{throw Error("OMIT_ME")}})),
    {message:'ASC106_GET_FAILED'});
});
