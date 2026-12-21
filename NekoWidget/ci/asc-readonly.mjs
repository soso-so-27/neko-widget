// No raw API output, credentials, resource IDs, feedback text, or attachments in CI logs.
import { read106 } from './inspect-106.mjs';
import { spawnSync } from 'node:child_process';
import { createPrivateKey, sign } from 'node:crypto';
import { pathToFileURL } from 'node:url';

export function safeText(value, secrets = []) {
  let s = String(value ?? '');
  for (const secret of secrets.filter(Boolean).sort((a,b) => b.length-a.length)) s = s.split(secret).join('[redacted]');
  return s.replace(/https?:\/\/\S+/g, '[URL]').replace(/[\w.+-]+@[\w.-]+/g, '[email]')
    .replace(/\b[0-9a-f]{8}-[0-9a-f-]{27,}\b/gi, '[resource]')
    .replace(/\b\d{8,}\b/g, '[resource]').replace(/[\r\n]/g, ' ').slice(0, 1600);
}
export function validationSummary(report, secrets) {
  return {
    summary: report.summary,
    checks: (report.checks ?? []).map(c => Object.fromEntries(
      ['id','severity','locale','field','message','remediation'].filter(k => c[k] !== undefined)
        .map(k => [k, safeText(c[k], [...secrets, report.appId, report.versionId, c.resourceId])]))),
  };
}
// A completed, empty lookup is distinct from a failed or partial Apple response.
// Processing and invalid builds also occupy their number.
export function lookupIOSBuild(read, app, build) {
  if (app !== '6801962436' || !/^\d{1,6}$/.test(build)) throw Error('Unexpected app or build');
  const builds = read(['builds','list','--app',app,'--platform','IOS','--build-number',build,
    '--processing-state','all','--include','betaGroups,buildBetaDetail,appStoreVersion','--output','json']);
  const rows = builds?.data;
  const total = builds?.meta?.paging?.total;
  if (!Array.isArray(rows) || builds.errors != null || builds.links?.next ||
      (total !== undefined && total !== rows.length) || rows.length > 1) {
    throw Error('Build lookup incomplete');
  }
  if (rows.length === 0) return null;
  const [result] = rows;
  if (result?.type !== 'builds' || !result.id || result.attributes?.version !== build) {
    throw Error('Unexpected build identity');
  }
  return {builds, result};
}

// Read relationship IDs only. Never log tester IDs, addresses or group names.
export function checkAssignments(read, result, ownerID) {
  const groups = result.relationships?.betaGroups;
  const assigned = Boolean(ownerID && Array.isArray(groups?.data) &&
    groups.data.some(group => group?.type === 'betaGroups' && group.id === ownerID));
  const ownerGroupOnly = assigned && groups.data.length === 1 && !groups.links?.next &&
    (groups.meta?.paging?.total ?? 1) === 1;
  let noIndividualTesters = false;
  if (ownerGroupOnly) {
    const links = read(['builds','links','view','--build-id',result.id,
      '--type','individualTesters','--limit','1','--output','json']);
    noIndividualTesters = Array.isArray(links?.data) && links.data.length === 0 &&
      links.errors == null && !links.links?.next && (links.meta?.paging?.total ?? 0) === 0;
  }
  return {ownerGroupAssigned: assigned, ownerGroupOnly, noIndividualTesters,
    internalOnly: result.attributes?.buildAudienceType === 'INTERNAL_ONLY'};
}

// A TestFlight upload may not be attached to any App Store version yet.
export function attachedVersion({builds, result}) {
  const rel = result.relationships?.appStoreVersion;
  if (rel?.data == null) return null;
  const id = rel.data.id;
  const rows = builds.included?.filter(item => item.type === 'appStoreVersions' && item.id === id);
  const attributes = rows?.[0]?.attributes;
  if (!id || rel.data.type !== 'appStoreVersions' || rows?.length !== 1 ||
      attributes?.platform !== 'IOS' || typeof attributes.versionString !== 'string' ||
      !/^\d+(?:\.\d+){0,2}$/.test(attributes.versionString)) throw Error('Invalid App Store version linkage');
  return attributes.versionString;
}

async function main() {
  const env = {...process.env, ASC_TELEMETRY_DISABLED:'1', DO_NOT_TRACK:'1'};
  const build = env.ASC_READ_BUILD;
  if (!/^\d{1,6}$/.test(build ?? '')) throw Error('Invalid build number');
  const secrets = [env.APP_STORE_CONNECT_KEY_ID, env.APP_STORE_CONNECT_ISSUER_ID, env.OWNER_INTERNAL_GROUP_ID];
  function read(args, allowFindings = false) {
    const r = spawnSync('asc', args, {env, encoding:'utf8', timeout:240000, maxBuffer:32*1024*1024});
    let data; try { data = JSON.parse(r.stdout); } catch { /* Never echo raw output. */ }
    if (r.error || !data || (r.status !== 0 && !(allowFindings && Array.isArray(data.checks)))) {
      const http = (r.stderr ?? '').match(/\b(401|403|429|500|502|503)\b/)?.[1] ?? 'unknown';
      throw Error(`Read unavailable (${args.slice(0,2).join(' ')}, exit=${r.status}, HTTP=${http}); no writes attempted`);
    }
    return data;
  }
  const now = Math.floor(Date.now()/1000);
  const b64 = x => Buffer.from(JSON.stringify(x)).toString('base64url');
  const unsigned = b64({alg:'ES256',kid:env.APP_STORE_CONNECT_KEY_ID,typ:'JWT'})+'.'+b64({iss:env.APP_STORE_CONNECT_ISSUER_ID,iat:now,exp:now+1200,aud:'appstoreconnect-v1'});
  const key = createPrivateKey(Buffer.from(env.APP_STORE_CONNECT_PRIVATE_KEY_BASE64, 'base64'));
  const token = unsigned+'.'+sign('sha256',Buffer.from(unsigned),{key,dsaEncoding:'ieee-p1363'}).toString('base64url');
  if (env.ASC_INSPECT_106 === 'true') {
    if (build !== '462') throw Error('The 1.0.6 preflight only checks candidate 462');
    const status = await read106(token);
    console.log('IOS_106 '+JSON.stringify(status));
    return;
  }
  for (const name of Object.keys(env)) {
    if (name.startsWith('APP_STORE_CONNECT_') || name.startsWith('OWNER_INTERNAL_') || name === 'ASC_BEARER_TOKEN') delete env[name];
  }
  if (read(['telemetry','status']).enabled !== false) throw Error('Telemetry not disabled');
  env.ASC_BEARER_TOKEN = token;
  const apps = read(['apps','list','--name','ねこのまど','--output','json']);
  const matches = apps.data?.filter(a => a.attributes?.name === 'ねこのまど');
  if (matches?.length !== 1) throw Error('App identity is not unique');
  const app = matches[0].id; secrets.push(app);
  const lookup = lookupIOSBuild(read, app, build);
  if (!lookup) {
    console.log(JSON.stringify({build, platform:'IOS', found:false}));
    return;
  }
  const {builds, result} = lookup;
  const assignments = checkAssignments(read, result, process.env.OWNER_INTERNAL_GROUP_ID);
  const detail = builds.included?.find(d => d.type === 'buildBetaDetails' && d.relationships?.build?.data?.id === result.id)
    ?? builds.included?.find(d => d.type === 'buildBetaDetails');
  console.log(JSON.stringify({build,processingState:result.attributes.processingState,expired:result.attributes.expired,
    ...assignments,internalBuildState:detail?.attributes?.internalBuildState ?? 'unverified'}));
  const version = attachedVersion(lookup);
  if (version) {
    const report = read(['validate','--app',app,'--version',version,'--output','json'],true);
    console.log('VALIDATION '+JSON.stringify({version,...validationSummary(report,secrets)}));
  } else {
    console.log('No attached App Store version verified. Version readiness not checked.');
  }
  for (const kind of ['crashes','feedback']) {
    const reports = read(['testflight',kind,'list','--app',app,'--include','build','--paginate','--output','json']);
    const versions = new Map((reports.included ?? []).filter(x=>x.type==='builds').map(x=>[x.id,x.attributes?.version]));
    const counts = {};
    for (const item of reports.data ?? []) {
      const version = versions.get(item.relationships?.build?.data?.id) ?? 'unverified';
      const label = /^\d{1,6}$/.test(version) ? version : 'unverified';
      counts[label] = (counts[label] ?? 0)+1;
    }
    console.log(JSON.stringify({kind,count:reports.data?.length ?? 0,byBuild:counts,detail:'Free text and attachments omitted for privacy'}));
  }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { await main(); } catch (e) { console.error(e.message.startsWith('Read unavailable') ? e.message : 'Read-only report stopped; no raw diagnostic or credential output'); process.exitCode=1; }
}
