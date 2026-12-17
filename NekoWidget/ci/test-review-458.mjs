import test from 'node:test';
import assert from 'node:assert/strict';
import {review, whatsNew} from './review-458.mjs';
function fixture(){
  const record=(type,id,attributes)=>({type,id,attributes});
  const app='apps/6801962436';
  const attrs={platform:'IOS',releaseType:'MANUAL'};
  const live=record('appStoreVersions','live',{...attrs,versionString:'1.0.4',appVersionState:'READY_FOR_DISTRIBUTION'});
  const version=record('appStoreVersions','current',{...attrs,versionString:'1.0.5',appVersionState:'PREPARE_FOR_SUBMISSION'});
  const build=record('builds','expected',{version:'458',processingState:'VALID',expired:false,
    usesNonExemptEncryption:false,buildAudienceType:'APP_STORE_ELIGIBLE'});
  const locale={locale:'ja',whatsNew:'',description:'d',keywords:'k',supportUrl:'https://example.com'};
  const reviewInfo={contactFirstName:'A',contactLastName:'B',contactEmail:'x@example.com',contactPhone:'1',demoAccountRequired:false,notes:'prior'};
  const base='appStoreVersions/';
  const db={
    [app]:{type:'apps',id:'6801962436',attributes:{bundleId:'jp.nekowidget.app'}},
    [app+'/appStoreVersions']:[live],
    builds:[build],
    'builds/expected/preReleaseVersion':{attributes:{version:'1.0.5',platform:'IOS'}},
    [app+'/reviewSubmissions']:[],
    'reviewSubmissions/sub/items':[],
    [base+'current/build']:null,
    [base+'current']:version,
  };
  for(const id of ['live','current']){
    const loc=record('appStoreVersionLocalizations',id,{...locale});
    db[base+id+'/appStoreVersionLocalizations']=[loc];
    db['appStoreVersionLocalizations/'+id]=loc;
    db[base+id+'/appStoreReviewDetail']=record('appStoreReviewDetails',id,{...reviewInfo});
    db['appStoreVersionLocalizations/'+id+'/appScreenshotSets']=[record('appScreenshotSets',id,{screenshotDisplayType:'APP_IPHONE_67'})];
    db['appScreenshotSets/'+id+'/appScreenshots']=[{attributes:{assetDeliveryState:{state:'COMPLETE'}}}];
  }
  const changes=[];
  async function call(url,method='GET',body){
    const key=url.split('?')[0];
    if(method==='GET'){assert.ok(Object.hasOwn(db,key),key);return structuredClone(db[key])}
    changes.push([method,key,body]);
    if(key==='appStoreVersions'){
      assert.equal(body.attributes.releaseType,'MANUAL');
      db[app+'/appStoreVersions'].push(version);
      return version;
    }
    if(key===base+'current'){
      assert.equal(body.relationships.build.data.id,build.id);
      db[base+'current/build']=build;
      return version;
    }
    if(key==='appStoreVersionLocalizations/current')Object.assign(db[key].attributes,body.attributes);
    else if(key==='appStoreReviewDetails/current')Object.assign(db[base+'current/appStoreReviewDetail'].attributes,body.attributes);
    else if(key==='reviewSubmissions'){
      const sub=record('reviewSubmissions','sub',{platform:'IOS',state:'READY_FOR_REVIEW'});
      db[app+'/reviewSubmissions'].push(sub);
      return db['reviewSubmissions/sub']=sub;
    }else if(key==='reviewSubmissionItems'){
      assert.deepEqual(body.relationships.appStoreVersion.data,{type:'appStoreVersions',id:'current'});
      db['reviewSubmissions/sub/items'].push({...body,attributes:{state:'READY_FOR_REVIEW'}});
    }else if(key==='reviewSubmissions/sub'){
      assert.deepEqual(body.attributes,{submitted:true});
      version.attributes.appVersionState='WAITING_FOR_REVIEW';
      db[key].attributes.state='WAITING_FOR_REVIEW';
    }else assert.fail(key);
  }
  return {db,build,version,changes,run:stage=>review(stage,call,()=>{})};
}
test('read only, prepare, resume, submit just once and keep manual release',async()=>{
  const f=fixture();
  await f.run('inspect');
  assert.equal(f.changes.length,0);
  await f.run('prepare');
  assert.equal(f.db['appStoreVersionLocalizations/current'].attributes.whatsNew,whatsNew);
  assert.match(f.db['appStoreVersions/current/appStoreReviewDetail'].attributes.notes,/^prior\n\nVersion 1.0.5/);
  const n=f.changes.length;
  await f.run('prepare');
  assert.equal(f.changes.length,n);
  await f.run('submit');
  await f.run('inspect');
  await assert.rejects(f.run('submit'),/VERSION_NOT_EDITABLE/);
  assert.deepEqual(f.changes.slice(n).map(x=>x[1]),['reviewSubmissions','reviewSubmissionItems','reviewSubmissions/sub']);
});
for(const [name,alter] of Object.entries({
  auto:f=>f.version.attributes.releaseType='AFTER_APPROVAL',
  differentBuild:f=>f.db['appStoreVersions/current/build']={id:'other'},
  wrongVersion:f=>f.db['builds/expected/preReleaseVersion'].attributes.version='1.0.6',
  internalOnly:f=>f.build.attributes.buildAudienceType='INTERNAL_ONLY',
  foreignItem:f=>{
    f.db['apps/6801962436/reviewSubmissions'].push({id:'sub',type:'reviewSubmissions',attributes:{state:'READY_FOR_REVIEW',platform:'IOS'}});
    f.db['reviewSubmissions/sub/items'].push({relationships:{appEvent:{data:{id:'other'}}}});
  },
  wrongApp:f=>f.db['apps/6801962436'].attributes.bundleId='different',
  missingScreens:f=>f.db['appScreenshotSets/current/appScreenshots']=[],
  differentNotes:f=>f.db['appStoreVersionLocalizations/current'].attributes.whatsNew='another editor',
})){
  test('no submission mutations: '+name,async()=>{
    const f=fixture();await f.run('prepare');alter(f);
    const n=f.changes.length;
    await assert.rejects(f.run('submit'));
    assert.equal(f.changes.length,n);
  });
}
