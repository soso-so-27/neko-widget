// One approved iOS update, using the existing protected asc-metadata environment.
// No release endpoint, bearer input, arbitrary network destination or raw response logs.
import {createPrivateKey, sign} from 'node:crypto';
import {pathToFileURL} from 'node:url';

const app = '6801962436', version = '1.0.5', number = '458';
export const whatsNew = `・月ごと、年ごとのアルバムで、写真を選び直したり、順番を入れ替えたりできるようになりました。
・編集した一冊を表紙から最後のページまでPDFにして、保存・共有できます。
・写真が1枚の月にも、日付を添えた一枚が届きます。
・アルバムをめくったときに表紙に戻ることや、下のタブが隠れることがある問題を改善しました。`;
const note = "Version 1.0.5 adds on-device editing and PDF export of monthly and yearly albums. The optional paper book survey is available in the export menu of a full yearly book with at least nine different photos. The price shown is hypothetical. No product is ordered, no payment is taken and no external purchase link is provided. Only after explicit confirmation are the selected option and a random retry token sent for anonymous counting. The survey does not transmit photos, names or account information.";
const draft = ['PREPARE_FOR_SUBMISSION', 'READY_FOR_REVIEW'];
const sent = ['WAITING_FOR_REVIEW', 'IN_REVIEW'];
const state = v => v.attributes.appVersionState ?? v.attributes.appStoreState;
const ref = (type, id) => ({data:{type,id}});
const present = x => typeof x === 'string' && x.trim().length > 0;
const contacts = ['contactFirstName','contactLastName','contactEmail','contactPhone'];
class Stop extends Error {}
function requireThat(ok, code) { if (!ok) throw new Stop(code); }
function idOf(item, type) {
  requireThat(item?.type === type && /^[A-Za-z0-9-]{1,90}$/.test(item.id), 'RESOURCE_SHAPE');
  return item.id;
}
function jwt(env) {
  const b = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const iat = Math.floor(Date.now()/1000);
  const input = b({alg:'ES256',kid:env.APP_STORE_CONNECT_KEY_ID,typ:'JWT'})+'.'+
    b({iss:env.APP_STORE_CONNECT_ISSUER_ID,iat,exp:iat+480,aud:'appstoreconnect-v1'});
  const key = createPrivateKey(Buffer.from(env.APP_STORE_CONNECT_PRIVATE_KEY_BASE64,'base64'));
  return input+'.'+sign('sha256',Buffer.from(input),{key,dsaEncoding:'ieee-p1363'}).toString('base64url');
}
function transport(token) {
  return async (path, method='GET', data, optional=false) => {
    const response = await fetch('https://api.appstoreconnect.apple.com/v1/'+path,{
      method, redirect:'error', signal:AbortSignal.timeout(30000),
      headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},
      body: data === undefined ? undefined : JSON.stringify({data})
    });
    if (response.status===404 && optional) return null;
    if (response.status===204) return null;
    const result = await response.json();
    if (!response.ok) {
      const codes=(result.errors??[]).map(e=>/^[A-Z0-9_.-]{1,90}$/.test(e.code)?e.code:'UNKNOWN');
      const route=path.split('?')[0].split('/').filter((_,i)=>i%2===0).join('/');
      throw new Stop(method+' '+route+' '+response.status+' '+codes.slice(0,4).join(','));
    }
    requireThat(!result.links?.next && Object.hasOwn(result,'data'),'INCOMPLETE_READ');
    return result.data;
  };
}

export async function review(stage, request, log=console.log) {
  requireThat(['inspect','prepare','submit'].includes(stage),'UNKNOWN_STAGE');
  const prepare=stage==='prepare';
  const get=(path,optional=false)=>request(path,'GET',undefined,optional);
  const create=(type,attributes,relationships)=>request(type,'POST',{type,attributes,relationships});
  const update=(type,id,attributes,relationships)=>request(type+'/'+id,'PATCH',{type,id,attributes,relationships});
  const apps='apps/'+app;
  const product=await get(apps);
  requireThat(idOf(product,'apps')===app && product.attributes.bundleId==='jp.nekowidget.app','WRONG_APP');
  const versions=await get(apps+'/appStoreVersions?filter[platform]=IOS&limit=200');
  const prior=versions.find(v=>v.attributes.versionString==='1.0.4');
  let target=versions.find(v=>v.attributes.versionString===version);
  requireThat(versions.filter(v=>v.attributes.versionString===version).length<=1,'DUPLICATE_VERSION');
  const builds=await get('builds?filter[app]='+app+'&filter[version]='+number+'&filter[preReleaseVersion.platform]=IOS&limit=200');
  requireThat(builds.length===1,'BUILD_COUNT');
  const buildID=idOf(builds[0],'builds'), b=builds[0].attributes;
  const pre=(await get('builds/'+buildID+'/preReleaseVersion')).attributes;
  requireThat(pre.platform==='IOS' && pre.version===version && b.version===number &&
    b.processingState==='VALID' && b.buildAudienceType==='APP_STORE_ELIGIBLE' &&
    b.usesNonExemptEncryption===false && b.expired===false,'BUILD_NOT_ELIGIBLE');
  const open=async()=> (await get(apps+'/reviewSubmissions?limit=200'))
    .filter(s=>s.attributes.state!=='COMPLETE' && (!s.attributes.platform||s.attributes.platform==='IOS'));
  const pending=await open();
  log('Verified iOS 1.0.5 (458). Version '+(target?state(target):'absent')+'; open reviews '+pending.length);
  if(target && !draft.includes(state(target))){
    requireThat(stage==='inspect','VERSION_NOT_EDITABLE');
    const current=await get('appStoreVersions/'+idOf(target,'appStoreVersions')+'/build',true);
    log('Manual release '+(target.attributes.releaseType==='MANUAL')+'; attached 458 '+(current?.id===buildID));
    return;
  }
  requireThat(prior && ['READY_FOR_DISTRIBUTION','READY_FOR_SALE'].includes(state(prior)),'PREVIOUS_LIVE_VERSION');
  const old='appStoreVersions/'+idOf(prior,'appStoreVersions');
  requireThat(pending.length<=1 && pending.every(s=>s.attributes.state==='READY_FOR_REVIEW'),'ACTIVE_REVIEW');
  const items=async s=>get('reviewSubmissions/'+idOf(s,'reviewSubmissions')+'/items?include=appStoreVersion&limit=200');
  const onlyTarget=(rows,id)=> rows.length===1 && rows[0].relationships?.appStoreVersion?.data?.id===id
    && rows[0].attributes?.state==='READY_FOR_REVIEW';
  if(pending.length) {
    const rows=await items(pending[0]);
    requireThat(!rows.length || (target && onlyTarget(rows,target.id)),'ANOTHER_ITEM');
  }
  const locales=path=>get(path+'/appStoreVersionLocalizations?limit=200');
  const priorLocs=await locales(old);
  requireThat(priorLocs.length===1 && priorLocs[0].attributes.locale==='ja','CHECK_LOCALES');
  const oldLoc=priorLocs[0].attributes;
  const oldReview=(await get(old+'/appStoreReviewDetail')).attributes;
  const completeContact=attrs=>contacts.every(key=>present(attrs[key]));
  requireThat(completeContact(oldReview),'CHECK_REVIEW_CONTACT');
  log('Previous metadata verified. Sign-in required '+!!oldReview.demoAccountRequired+
    '; review notes length '+(oldReview.notes??'').length+'; old version mention '+/1\.0\.4|\b452\b/.test(oldReview.notes??''));
  if(!target){
    if(stage==='inspect')return;
    requireThat(prepare && pending.length===0,'PREPARE_FIRST');
    target=await create('appStoreVersions',{versionString:version,platform:'IOS',releaseType:'MANUAL',
      copyright:prior.attributes.copyright??undefined},{app:ref('apps',app)});
  }
  const vid=idOf(target,'appStoreVersions'), path='appStoreVersions/'+vid;
  const checkTarget=v=>requireThat(idOf(v,'appStoreVersions')===vid && v.attributes.versionString===version &&
    v.attributes.platform==='IOS' && draft.includes(state(v)) && v.attributes.reviewType!=='NOTARIZATION','WRONG_DRAFT');
  checkTarget(target);
  const current=await get(path+'/build',true);
  requireThat(!current||current.id===buildID,'REPLACE_BUILD_FORBIDDEN');
  const locs=await locales(path);
  requireThat(locs.length===1 && locs[0].attributes.locale==='ja','TARGET_LOCALES');
  const locID=idOf(locs[0],'appStoreVersionLocalizations');
  const loc=locs[0].attributes;
  const clean=s=>(s??'').replaceAll('\r\n','\n').trim();
  const existing=clean(loc.whatsNew);
  requireThat(!existing||existing===clean(oldLoc.whatsNew)||existing===whatsNew,'PRESERVE_EXISTING_NOTES');
  const detail=await get(path+'/appStoreReviewDetail',true);
  const base=clean(detail?.attributes.notes || oldReview.notes);
  const notes=base.includes(note)?base:[base,note].filter(Boolean).join('\n\n');
  requireThat(notes.length<=4000,'REVIEW_NOTES_LENGTH');
  if(prepare) {
    if(!current || target.attributes.releaseType!=='MANUAL')
      await update('appStoreVersions',vid,{releaseType:'MANUAL'},{build:ref('builds',buildID)});
    if(existing!==whatsNew)await update('appStoreVersionLocalizations',locID,{whatsNew});
    if(!detail){
      requireThat(!oldReview.demoAccountRequired,'ACCOUNT_NEEDS_REVIEW');
      const values=Object.fromEntries(contacts.map(key=>[key,oldReview[key]]));
      await create('appStoreReviewDetails',{...values,demoAccountRequired:false,notes},{appStoreVersion:ref('appStoreVersions',vid)});
    } else if(clean(detail.attributes.notes)!==notes){
      await update('appStoreReviewDetails',idOf(detail,'appStoreReviewDetails'),{notes});
    }
  }

  async function confirmVersion(){
    const v=await get(path);
    checkTarget(v);
    const attached=await get(path+'/build',true);
    requireThat(v.attributes.releaseType==='MANUAL' && attached?.id===buildID,'MANUAL_OR_BUILD');
  }
  async function photos(l) {
    const sets=await get('appStoreVersionLocalizations/'+idOf(l,'appStoreVersionLocalizations')+'/appScreenshotSets?limit=200');
    const counts=[];
    for(const set of sets) {
      const list=await get('appScreenshotSets/'+idOf(set,'appScreenshotSets')+'/appScreenshots?limit=200');
      if(!list.length)continue;
      requireThat(list.every(x=>x.attributes.assetDeliveryState?.state==='COMPLETE'),'SCREENSHOT_PROCESSING');
      counts.push(set.attributes.screenshotDisplayType+'='+list.length);
    }
    return counts.sort().join(',');
  }
  const updated=await get('appStoreVersionLocalizations/'+locID);
  const info=await get(path+'/appStoreReviewDetail',true);
  const visible=await photos(locs[0]);
  const previous=await photos(priorLocs[0]);
  const manual=(await get(path)).attributes.releaseType==='MANUAL';
  const attached=(await get(path+'/build',true))?.id===buildID;
  const okCopy=clean(updated.attributes.whatsNew)===whatsNew &&
    ['description','supportUrl','keywords'].every(k=>present(updated.attributes[k]));
  const okReview=!!info && completeContact(info.attributes) && clean(info.attributes.notes).includes(note)
    && !!info.attributes.demoAccountRequired===!!oldReview.demoAccountRequired;
  const okPhotos=visible.length>0 && visible===previous;
  log('Checks: manual='+manual+' attached458='+attached+' JapaneseMetadata='+okCopy+
    ' reviewInfo='+okReview+' screenshotsMatch='+okPhotos+' screenshots='+visible);
  if(stage==='inspect')return;
  requireThat(manual && attached && okCopy && okReview && okPhotos,'INCOMPLETE_DRAFT');
  if(stage==='prepare')return;
  await confirmVersion();
  const reviews=await open();
  requireThat(reviews.length===pending.length && (!reviews.length||reviews[0].id===pending[0].id),'REVIEW_CHANGED');
  const sub=reviews[0]??await create('reviewSubmissions',{platform:'IOS'},{app:ref('apps',app)});
  const sid=idOf(sub,'reviewSubmissions');
  requireThat(sub.attributes.state==='READY_FOR_REVIEW' && (!sub.attributes.platform||sub.attributes.platform==='IOS'),'NOT_READY');
  if(!(await items(sub)).length) {
    await create('reviewSubmissionItems',undefined,{reviewSubmission:ref('reviewSubmissions',sid),appStoreVersion:ref('appStoreVersions',vid)});
  }
  const fresh=await open();
  requireThat(fresh.length===1 && fresh[0].id===sid && fresh[0].attributes.state==='READY_FOR_REVIEW','SUBMISSION_CHANGED');
  await confirmVersion();
  requireThat(onlyTarget(await items(sub),vid),'REQUIRE_458_ONLY');
  await update('reviewSubmissions',sid,{submitted:true});
  log('Apple accepted review request. Read back before any further action.');
  for(let i=0;i<9;i++){
    const r=await get('reviewSubmissions/'+sid);
    const v=await get(path);
    log('Readback: '+r.attributes.state+' / '+state(v)+' / '+v.attributes.releaseType);
    if(sent.includes(r.attributes.state) && sent.includes(state(v)) && v.attributes.releaseType==='MANUAL'){
      requireThat((await get(path+'/build')).id===buildID,'CHECK_SUBMITTED_BUILD');
      log('Verified: iOS 1.0.5 (458) submitted, manual release.');
      return;
    }
    await new Promise(resolve=>setTimeout(resolve,5000));
  }
  throw new Stop('READ_BACK_ONLY');
}

if(process.argv[1] && pathToFileURL(process.argv[1]).href===import.meta.url){
  try {
    requireThat(process.env.GITHUB_REPOSITORY==='soso-so-27/neko-widget' && process.env.GITHUB_REF==='refs/heads/main'
      && process.env.GITHUB_EVENT_NAME==='workflow_dispatch','MAIN_DISPATCH_ONLY');
    await review(process.env.REVIEW_STAGE,transport(jwt(process.env)));
  } catch (error) {
    console.error(error instanceof Stop ? error.message : 'Unexpected response or connection error. Inspect current state first.');
    process.exitCode=1;
  }
}
