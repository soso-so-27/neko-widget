// A validated GET transport supplies the entire JSON:API document, never just data.
// This module has no credentials, network client, writes, or logging.
const appID = '6801962436';
const app = '/v1/apps/' + appID;
const live = ['READY_FOR_DISTRIBUTION', 'READY_FOR_SALE'];
const draft = ['PREPARE_FOR_SUBMISSION', 'READY_FOR_REVIEW'];
const object = value => value != null && typeof value === 'object' && !Array.isArray(value);
const token = value => typeof value === 'string' && /^[A-Z][A-Z_]{0,79}$/.test(value);
function check(ok) {
  if (!ok) throw new Error('ASC106_INCOMPLETE_OR_AMBIGUOUS');
}

function resource(item, type) {
  check(item?.type === type && typeof item.id === 'string' && /^[A-Za-z0-9-]{1,90}$/.test(item.id));
  const relation = item.relationships?.app;
  if (relation && Object.hasOwn(relation, 'data')) {
    check(relation.data?.type === 'apps' && relation.data.id === appID);
  }
  check(object(item.attributes));
  return item.attributes;
}

function state(row) {
  const {appVersionState: current, appStoreState: legacy} = row;
  check(token(current ?? legacy));
  if (current != null && legacy != null) {
    check(current === legacy || (live.includes(current) && live.includes(legacy)));
  }
  return current ?? legacy;
}

export async function inspect106(getV1) {
  async function read(path, type, collection = false) {
    let response;
    try { response = await getV1(path); }
    catch { throw new Error('ASC106_GET_FAILED'); }
    check(object(response) && response.errors == null && response.links?.next == null);
    const rows = response.data;
    if (!collection) {
      if (type === 'apps') check(rows?.id === appID);
      return resource(rows, type);
    }
    check(Array.isArray(rows) && rows.length <= 200 && response.meta?.paging?.total === rows.length);
    const attrs = rows.map(row => resource(row, type));
    check(new Set(rows.map(row => row.id)).size === rows.length);
    return attrs;
  }

  const product = await read(app, 'apps');
  check(product.bundleId === 'jp.nekowidget.app');
  const versions = await read(app + '/appStoreVersions?filter[platform]=IOS&limit=200', 'appStoreVersions', true);
  for (const row of versions) {
    check(row.platform === 'IOS' && typeof row.versionString === 'string' && row.versionString.length > 0);
  }
  const prior = versions.filter(row => row.versionString === '1.0.5');
  const target = versions.filter(row => row.versionString === '1.0.6');
  check(prior.length === 1 && target.length <= 1);
  const live105 = live.includes(state(prior[0]));
  const current = target[0];
  if (current) check(['MANUAL', 'AFTER_APPROVAL', 'SCHEDULED'].includes(current.releaseType));
  const draft106 = current ? draft.includes(state(current)) : null;

  const reviews = await read(app + '/reviewSubmissions?limit=200', 'reviewSubmissions', true);
  for (const row of reviews) {
    check(['IOS', 'MAC_OS', 'TV_OS', 'VISION_OS'].includes(row.platform) && token(row.state));
  }
  const openIOSReviews = reviews.filter(row => row.platform === 'IOS' && row.state !== 'COMPLETE').length;

  const builds = await read('/v1/builds?filter[app]=' + appID +
    '&filter[version]=462&filter[preReleaseVersion.platform]=IOS&limit=200', 'builds', true);
  check(builds.length <= 1 && builds.every(row => row.version === '462'));
  return {
    live105,
    exists106: Boolean(current),
    draft106,
    manual106: current ? current.releaseType === 'MANUAL' : null,
    openIOSReviews,
    occupied462: builds.length === 1,
  };
}

// Only the four fixed API routes in inspect106 use the protected runner token.
// Do not follow a redirect or print the document (even for a failed request).
export async function read106(token, request = fetch) {
  check(typeof token === 'string' && token.length > 0);
  return inspect106(async path => {
    const response = await request('https://api.appstoreconnect.apple.com' + path, {
      method: 'GET', redirect: 'error', signal: AbortSignal.timeout(30000),
      headers: {Authorization: 'Bearer ' + token, Accept: 'application/json'},
    });
    check(response.status === 200);
    return response.json();
  });
}
