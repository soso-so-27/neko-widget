import assert from "node:assert/strict";
import test from "node:test";

import {
  checkPublicPolicySite,
  requireSingleHtmlCsp,
  isPublicIpAddress,
  normalizePublicHttpsSiteBase,
  publicPolicyProfiles,
  resolvePublicPolicyCheckInput,
} from "../scripts/public-policy-site-check-lib.mjs";

const revision = "2026-08-24";
const sharingBeta = Object.freeze({
  profile: "sharing-beta",
  siteBase: "https://policy.example.net/neko-widget/",
  definition: publicPolicyProfiles["sharing-beta"],
});
const localOnly = Object.freeze({
  profile: "local-only",
  siteBase: "https://policy.example.net/neko-widget/app/",
  definition: publicPolicyProfiles["local-only"],
});

const publicOne = Object.freeze({
  profile: "public-1.0", siteBase: "https://policy.example.net/neko-widget/",
  definition: publicPolicyProfiles["public-1.0"],
});

function profileUrls(profileCase) {
  return profileCase.definition.pages.map(
    (page) => new URL(page.path, profileCase.siteBase).href,
  );
}

function requiredCrossProfileUrls(profileCase) {
  return profileCase.definition.requiredSharingBetaLink
    ? [new URL("../", profileCase.siteBase).href]
    : [];
}

function pageHtml(profileCase, page, overrides = {}) {
  const h1 = overrides.h1 ?? page.h1;
  const pageRevision = overrides.revision ?? revision;
  const links = overrides.links ?? [
    ...profileUrls(profileCase),
    ...requiredCrossProfileUrls(profileCase),
  ];
  const phrases = overrides.phrases ?? page.requiredPhrases;
  const extraHead = overrides.extraHead ?? "";
  const extraBody = overrides.extraBody ?? "";
  const [year, month, day] = (page.visibleRevisionDate ?? revision).split("-").map(Number);
  const visibleRevision = page.visibleRevision
    ? `<p>最終更新日：${year}年${month}月${day}日</p>`
    : "";
  return `<!doctype html>
<html lang="ja"><head>
<meta charset="utf-8">
<meta name="neko-policy-revision" content="${pageRevision}">
${extraHead}
<title>ねこのまど</title></head><body>
<h1>${h1}</h1>
${visibleRevision}
${phrases.map((phrase) => `<p>${phrase}</p>`).join("\n")}
${extraBody}
${links.map((href) => `<a href="${href}">link</a>`).join("\n")}
</body></html>`;
}

function makeFetch(profileCase, overrides = new Map()) {
  return async (url, options) => {
    assert.equal(options.method, "GET");
    assert.equal(options.redirect, "manual");
    assert.equal(options.headers.Accept, "text/html; charset=utf-8");
    const page = profileCase.definition.pages.find(
      (candidate) => new URL(candidate.path, profileCase.siteBase).href === url,
    );
    assert.ok(page, `unexpected URL: ${url}`);
    const override = overrides.get(page.name);
    if (override instanceof Response) return override;
    const html = override ?? pageHtml(profileCase, page);
    return new Response(html, {
      status: 200,
      headers: {
        "Content-Type": "text/html; charset=utf-8",
        "Content-Security-Policy": "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; style-src 'self'",
      },
    });
  };
}

const publicDns = async () => [
  { address: "8.8.8.8", family: 4 },
  { address: "2606:4700:4700::1111", family: 6 },
];

async function check(profileCase = sharingBeta, overrides = new Map(), options = {}) {
  return checkPublicPolicySite({
    profile: profileCase.profile,
    siteBase: profileCase.siteBase,
    expectedRevision: revision,
    fetchImpl: makeFetch(profileCase, overrides),
    lookupImpl: publicDns,
    ...options,
  });
}

test("requires the published media-staging privacy revision only on the approved Pages base", async () => {
  const githubPages = { ...publicOne, siteBase: "https://soso-so-27.github.io/neko-widget/" };
  const privacy = publicOne.definition.pages.find(page => page.name === "privacy");
  const disclosure = "家族の手帳を作った人の猫ごとの代表写真";
  const mediaPage = { ...privacy, visibleRevisionDate: "2026-11-23" };
  const updated = pageHtml(githubPages, mediaPage, { phrases: [...privacy.requiredPhrases, disclosure] });

  const stalePage = { ...privacy, visibleRevisionDate: "2026-11-19" };
  await assert.rejects(check(githubPages, new Map([["privacy", pageHtml(githubPages, stalePage, { phrases: [...privacy.requiredPhrases, disclosure] })]])),
    /privacy is missing the visible policy revision/u);
  await assert.rejects(check(githubPages), /privacy is missing the visible policy revision/u);
  await assert.rejects(check(githubPages, new Map([["privacy", pageHtml(githubPages, mediaPage)]])),
    /privacy is missing required policy content/u);
  assert.equal((await check(githubPages, new Map([["privacy", updated]]))).pages.length, 6);

  const publicDomain = { ...publicOne, siteBase: "https://nekonomado.com/" };
  assert.equal((await check(publicDomain)).pages.length, 6);
  for (const omitted of ["Meta Platforms, Inc.", "初日とそれ以降に分けて件数を集計していました"]) {
    const phrases = privacy.requiredPhrases.filter(phrase => phrase !== omitted);
    await assert.rejects(check(publicDomain, new Map([["privacy", pageHtml(publicDomain, privacy, { phrases })]])),
      /privacy is missing required policy content/u);
  }
  await assert.rejects(check(publicDomain, new Map([["privacy", pageHtml(publicDomain, stalePage)]])),
    /privacy is missing the visible policy revision/u);
});

test("only the official overview can link to press and report, while both overview and guide can link to articles", async () => {
  const site = { ...publicOne, siteBase: "https://nekonomado.com/" };
  const linked = (profile, name, links) => {
    const page = profile.definition.pages.find(entry => entry.name === name);
    const html = pageHtml(profile, page, { links: [...profileUrls(profile), ...links] });
    return check(profile, new Map([[name, html]]));
  };
  await linked(site, "overview", ["guide/first-week/", "guide/vet-visit/", "guide/first-apps/", "guide/choosing-photos/", "guide/cat-care-note/", "guide/adoption-update/", "guide/cat-id-photos/", "guide/two-cats/", "guide/family-meals/", "guide/cat-documents/", "guide/photo-widget/", "guide/lost-cat-first-steps/", "guide/cat-emergency-kit/", "guide/cat-sitter-handover/", "guide/cat-weight-record/", "press/", "report/", "tools/", "tools/lost-cat-poster/", "tools/vet-visit-notes/", "tools/cat-sitter-instructions/", "tools/emergency-packing-list/", "tools/cat-profile/"]);
  await linked(site, "guide", ["first-week/", "vet-visit/", "first-apps/", "choosing-photos/"]);
  for (const [profile, name, path] of [
    [site, "overview", "guide/other/"],
    [site, "overview", "press/other/"],
    [site, "overview", "tools/other/"],
    [site, "guide", "../tools/"],
    [site, "overview", "report/other/"],
    [site, "guide", "../report/"],
    [publicOne, "overview", "report/"],
    [site, "guide", "../press/"],
    [publicOne, "overview", "press/"],
    [site, "guide", "first-week/private/"],
    [site, "privacy", "../guide/first-week/"],
    [publicOne, "guide", "vet-visit/"],
  ]) {
    await assert.rejects(linked(profile, name, [path]), /unresolved internal policy link/u);
  }
  await assert.rejects(linked(site, "guide", ["vet-visit/?id=1"]), /outside the policy site/u);
});

test("accepts the complete sharing-beta policy profile", async () => {
  const result = await check();
  assert.equal(result.profile, "sharing-beta");
  assert.deepEqual(result.pages.map(({ name, status, revision: actual }) => ({ name, status, revision: actual })), [
    { name: "overview", status: 200, revision },
    { name: "privacy", status: 200, revision },
    { name: "community", status: 200, revision },
    { name: "support", status: 200, revision },
  ]);
});

test("accepts the separate local-only App Store policy profile", async () => {
  const result = await check(localOnly);
  assert.equal(result.profile, "local-only");
  assert.deepEqual(result.pages.map(({ name, status }) => ({ name, status })), [
    { name: "overview", status: 200 },
    { name: "privacy", status: 200 },
    { name: "support", status: 200 },
  ]);
});

test("local-only pages require the exact explicit sharing-beta root link", async () => {
  const page = localOnly.definition.pages[0];
  await assert.rejects(
    check(localOnly, new Map([[
      "overview",
      pageHtml(localOnly, page, { links: profileUrls(localOnly) }),
    ]])),
    /does not link to the sharing-beta policy root/u,
  );
  await assert.rejects(
    check(localOnly, new Map([[
      "overview",
      pageHtml(localOnly, page, {
        links: [...profileUrls(localOnly), "https://policy.example.net/neko-widget/other/"],
      }),
    ]])),
    /unresolved internal policy link/u,
  );
});

test("requires every page to link to every page in its own profile", async () => {
  for (const profileCase of [sharingBeta, localOnly]) {
    const page = profileCase.definition.pages[0];
    const links = [
      ...profileUrls(profileCase).slice(0, -1),
      ...requiredCrossProfileUrls(profileCase),
    ];
    await assert.rejects(
      check(profileCase, new Map([[
        "overview",
        pageHtml(profileCase, page, { links }),
      ]])),
      /does not link to every page in its policy profile/u,
    );
  }
});

test("fails closed on unknown or mismatched profile and base combinations", async () => {
  await assert.rejects(
    checkPublicPolicySite({
      profile: "unknown",
      siteBase: sharingBeta.siteBase,
      expectedRevision: revision,
    }),
    /policy profile must be/u,
  );
  await assert.rejects(
    checkPublicPolicySite({
      profile: "local-only",
      siteBase: sharingBeta.siteBase,
      expectedRevision: revision,
      fetchImpl: makeFetch(localOnly),
      lookupImpl: publicDns,
    }),
    /local-only policy site base must end in \/app\//u,
  );
  await assert.rejects(
    checkPublicPolicySite({
      profile: "sharing-beta",
      siteBase: localOnly.siteBase,
      expectedRevision: revision,
      fetchImpl: makeFetch(sharingBeta),
      lookupImpl: publicDns,
    }),
    /sharing-beta policy site base must not end in \/app\//u,
  );
});

test("resolves complete CLI arguments or complete environment input", () => {
  const expected = {
    profile: "sharing-beta",
    siteBase: sharingBeta.siteBase,
    expectedRevision: revision,
  };
  assert.deepEqual(resolvePublicPolicyCheckInput({
    argv: [
      "--profile", expected.profile,
      "--site-base", expected.siteBase,
      "--expected-revision", expected.expectedRevision,
    ],
    environment: {},
  }), expected);
  assert.deepEqual(resolvePublicPolicyCheckInput({
    argv: [],
    environment: {
      NEKO_PUBLIC_POLICY_PROFILE: expected.profile,
      NEKO_PUBLIC_POLICY_SITE_BASE: expected.siteBase,
      NEKO_PUBLIC_POLICY_REVISION: expected.expectedRevision,
    },
  }), expected);
});

test("CLI input rejects mixed sources, duplicates, unknowns, and missing fields", () => {
  const completeArgs = [
    "--profile", "sharing-beta",
    "--site-base", sharingBeta.siteBase,
    "--expected-revision", revision,
  ];
  assert.throws(() => resolvePublicPolicyCheckInput({
    argv: completeArgs,
    environment: { NEKO_PUBLIC_POLICY_PROFILE: "sharing-beta" },
  }), /arguments or environment, not both/u);
  assert.throws(() => resolvePublicPolicyCheckInput({
    argv: [...completeArgs, "--profile", "sharing-beta"],
    environment: {},
  }), /duplicate argument/u);
  assert.throws(() => resolvePublicPolicyCheckInput({
    argv: ["--unknown", "value"],
    environment: {},
  }), /unknown or incomplete argument/u);
  assert.throws(() => resolvePublicPolicyCheckInput({
    argv: ["--profile"],
    environment: {},
  }), /unknown or incomplete argument/u);
  assert.throws(() => resolvePublicPolicyCheckInput({
    argv: ["--profile", "sharing-beta"],
    environment: {},
  }), /missing required siteBase/u);
});

test("accepts only canonical public HTTPS site bases", () => {
  assert.equal(normalizePublicHttpsSiteBase(sharingBeta.siteBase), sharingBeta.siteBase);
  for (const unsafe of [
    "http://policy.example.net/neko-widget/",
    "https://policy.example.net/neko-widget",
    "https://user:pass@policy.example.net/neko-widget/",
    "https://policy.example.net:8443/neko-widget/",
    "https://policy.example.net/neko-widget/?draft=1",
    "https://policy.example.net/neko-widget/#top",
    "https://localhost/neko-widget/",
    "https://127.0.0.1/neko-widget/",
    "https://service.internal/neko-widget/",
    ` ${sharingBeta.siteBase}`,
  ]) {
    assert.throws(() => normalizePublicHttpsSiteBase(unsafe));
  }
});

test("recognizes public and non-public IP address ranges", () => {
  for (const address of ["8.8.8.8", "1.1.1.1", "2606:4700:4700::1111"]) {
    assert.equal(isPublicIpAddress(address), true, address);
  }
  for (const address of [
    "0.0.0.0",
    "10.0.0.1",
    "100.64.0.1",
    "127.0.0.1",
    "169.254.1.1",
    "172.16.0.1",
    "192.168.1.1",
    "192.0.2.1",
    "198.51.100.1",
    "203.0.113.1",
    "::",
    "::1",
    "fc00::1",
    "fe80::1",
    "ff02::1",
    "2001:db8::1",
    "2001:2::1",
    "2001:10::1",
    "2001:20::1",
    "3fff::1",
  ]) {
    assert.equal(isPublicIpAddress(address), false, address);
  }
});

test("requires DNS to resolve and return only public addresses", async () => {
  await assert.rejects(
    check(sharingBeta, new Map(), { lookupImpl: async () => [] }),
    /did not resolve in public DNS/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map(), {
      lookupImpl: async () => [
        { address: "8.8.8.8", family: 4 },
        { address: "10.0.0.1", family: 4 },
      ],
    }),
    /only to public IP addresses/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map(), {
      lookupImpl: async () => { throw new Error("not found"); },
    }),
    /did not resolve in public DNS: not found/u,
  );
});

test("rejects redirects and non-200 responses", async () => {
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      new Response(null, { status: 302, headers: { Location: "https://example.org/" } }),
    ]])),
    /overview returned a redirect/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map([[
      "privacy",
      new Response("missing", {
        status: 404,
        headers: { "Content-Type": "text/html; charset=utf-8" },
      }),
    ]])),
    /privacy returned HTTP 404; expected 200/u,
  );
});

test("requires text/html with one explicit UTF-8 charset", async () => {
  const page = sharingBeta.definition.pages[0];
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      new Response(pageHtml(sharingBeta, page), {
        status: 200,
        headers: { "Content-Type": "text/plain; charset=utf-8" },
      }),
    ]])),
    /did not return text\/html/u,
  );
  for (const contentType of ["text/html", "text/html; charset=utf-8; charset=utf-8"]) {
    await assert.rejects(
      check(sharingBeta, new Map([[
        "overview",
        new Response(pageHtml(sharingBeta, page), {
          status: 200,
          headers: { "Content-Type": contentType },
        }),
      ]])),
      /did not declare charset=utf-8/u,
    );
  }
});

test("enforces both declared and streamed response size limits", async () => {
  const page = sharingBeta.definition.pages[0];
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      new Response(pageHtml(sharingBeta, page), {
        status: 200,
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Content-Length": "999999",
        },
      }),
    ]])),
    /exceeds the 262144-byte response limit/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map(), { maximumBytes: 32 }),
    /exceeds the 32-byte response limit/u,
  );
});

test("rejects malformed UTF-8 bodies", async () => {
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      new Response(new Uint8Array([0xc3, 0x28]), {
        status: 200,
        headers: { "Content-Type": "text/html; charset=utf-8" },
      }),
    ]])),
    /body is not valid UTF-8/u,
  );
});

test("requires exactly one expected h1", async () => {
  const page = sharingBeta.definition.pages[0];
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      pageHtml(sharingBeta, page, { h1: "wrong" }),
    ]])),
    /unexpected h1/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      pageHtml(sharingBeta, page).replace("</h1>", "</h1><h1>duplicate</h1>"),
    ]])),
    /exactly one complete h1/u,
  );
});

test("requires one exact policy revision on every page", async () => {
  const page = sharingBeta.definition.pages[0];
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      pageHtml(sharingBeta, page, { revision: "2026-08-23" }),
    ]])),
    /policy revision 2026-08-23; expected 2026-08-24/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map([[
      "overview",
      pageHtml(sharingBeta, page, {
        extraHead: '<meta name="neko-policy-revision" content="2026-08-24">',
      }),
    ]])),
    /exactly one neko-policy-revision/u,
  );
});

test("requires the visible revision wherever the profile specifies it", async () => {
  for (const profileCase of [sharingBeta, localOnly]) {
    const page = profileCase.definition.pages.find((candidate) => candidate.visibleRevision);
    await assert.rejects(
      check(profileCase, new Map([[
        page.name,
        pageHtml(profileCase, page).replace("<p>最終更新日：2026年8月24日</p>", ""),
      ]])),
      /is missing the visible policy revision/u,
    );
  }
});

test("requires profile-specific safety content", async () => {
  const sharingPage = sharingBeta.definition.pages[1];
  await assert.rejects(
    check(sharingBeta, new Map([[
      "privacy",
      pageHtml(sharingBeta, sharingPage, {
        phrases: sharingPage.requiredPhrases.filter(
          (phrase) => phrase !== "新規の暗号化通報受付は停止",
        ),
      }),
    ]])),
    /privacy is missing required policy content: 新規の暗号化通報受付は停止/u,
  );

  const localPage = localOnly.definition.pages[1];
  await assert.rejects(
    check(localOnly, new Map([[
      "privacy",
      pageHtml(localOnly, localPage, {
        phrases: localPage.requiredPhrases.filter(
          (phrase) => phrase !== "開発者によるデータ収集を行いません",
        ),
      }),
    ]])),
    /privacy is missing required policy content: 開発者によるデータ収集を行いません/u,
  );
});

test("requires the PhotoAlbumService disclosure only in the local-only policy", async () => {
  const albumPhrase = "写真アプリに「うちの子」アルバムを作成・更新";
  const localPage = localOnly.definition.pages[0];
  await assert.rejects(
    check(localOnly, new Map([[
      localPage.name,
      pageHtml(localOnly, localPage, {
        phrases: localPage.requiredPhrases.filter((phrase) => phrase !== albumPhrase),
      }),
    ]])),
    new RegExp(`${localPage.name} is missing required policy content`, "u"),
  );

  const sharingPage = sharingBeta.definition.pages.find(({ name }) => name === "privacy");
  assert.equal(sharingPage.requiredPhrases.includes(albumPhrase), false);
  await assert.rejects(
    check(sharingBeta, new Map([[
      sharingPage.name,
      pageHtml(sharingBeta, sharingPage, { extraBody: `<p>${albumPhrase}</p>` }),
    ]])),
    new RegExp(`${sharingPage.name} contains forbidden policy content`, "u"),
  );
});

test("rejects false local-only persistence, export, and contact claims", async () => {
  const page = localOnly.definition.pages[0];
  for (const phrase of page.forbiddenPhrases) {
    await assert.rejects(
      check(localOnly, new Map([[
        page.name,
        pageHtml(localOnly, page, { extraBody: `<p>${phrase}</p>` }),
      ]])),
      new RegExp(`${page.name} contains forbidden policy content`, "u"),
    );
  }
});

test("rejects a sharing privacy claim that hides opaque APNs routing identifiers", async () => {
  const page = sharingBeta.definition.pages.find(({ name }) => name === "privacy");
  assert.ok(page);
  for (const phrase of page.forbiddenPhrases) {
    await assert.rejects(
      check(sharingBeta, new Map([[
        page.name,
        pageHtml(sharingBeta, page, { extraBody: phrase }),
      ]])),
      new RegExp(`privacy contains forbidden policy content: ${phrase}`, "u"),
    );
  }
});

test("requires explicit export risk and submission blocker copy on every local-only page", async () => {
  const required = [
    "写真PDFには利用者が選んだ写真が含まれます",
    "非公開で連絡できるプライバシー問い合わせ窓口は現在未掲載です",
  ];
  for (const page of localOnly.definition.pages) {
    for (const phrase of required) {
      await assert.rejects(
        check(localOnly, new Map([[
          page.name,
          pageHtml(localOnly, page, {
            phrases: page.requiredPhrases.filter((value) => value !== phrase),
          }),
        ]])),
        new RegExp(`${page.name} is missing required policy content`, "u"),
      );
    }
  }
});

test("requires the limited external TestFlight boundary on every sharing-beta page", async () => {
  const boundary = "この共有仕様は、招待した少人数だけの限定外部TestFlightベータとして確認中です。App Storeで一般提供している版ではありません。";
  for (const page of sharingBeta.definition.pages) {
    await assert.rejects(
      check(sharingBeta, new Map([[
        page.name,
        pageHtml(sharingBeta, page, {
          phrases: page.requiredPhrases.filter((phrase) => phrase !== boundary),
        }),
      ]])),
      new RegExp(`${page.name} is missing required policy content`, "u"),
    );
  }
});

test("rejects unresolved, escaping, credentialed, and non-HTTPS links", async () => {
  const page = sharingBeta.definition.pages[3];
  for (const unsafe of [
    [...profileUrls(sharingBeta), `${sharingBeta.siteBase}missing/`],
    [...profileUrls(sharingBeta), "https://policy.example.net/outside/"],
    [...profileUrls(sharingBeta), "https://user:pass@example.org/"],
    [...profileUrls(sharingBeta), "http://example.org/"],
  ]) {
    await assert.rejects(
      check(sharingBeta, new Map([[
        "support",
        pageHtml(sharingBeta, page, { links: unsafe }),
      ]])),
    );
  }
});

test("rejects invalid revisions and option limits before fetching", async () => {
  await assert.rejects(
    checkPublicPolicySite({
      profile: sharingBeta.profile,
      siteBase: sharingBeta.siteBase,
      expectedRevision: "2026/08/24",
      fetchImpl: makeFetch(sharingBeta),
      lookupImpl: publicDns,
    }),
    /must use YYYY-MM-DD/u,
  );
  await assert.rejects(
    checkPublicPolicySite({
      profile: sharingBeta.profile,
      siteBase: sharingBeta.siteBase,
      expectedRevision: "2026-02-31",
      fetchImpl: makeFetch(sharingBeta),
      lookupImpl: publicDns,
    }),
    /must be a real calendar date/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map(), { timeoutMs: 0 }),
    /timeout must be an integer/u,
  );
  await assert.rejects(
    check(sharingBeta, new Map(), { maximumBytes: 1024 * 1024 + 1 }),
    /maximum response bytes/u,
  );
});

test("fails closed when a page request exceeds its timeout", async () => {
  const fetchImpl = async (_url, { signal }) => new Promise((_resolve, reject) => {
    signal.addEventListener("abort", () => reject(signal.reason), { once: true });
  });
  await assert.rejects(
    checkPublicPolicySite({
      profile: sharingBeta.profile,
      siteBase: sharingBeta.siteBase,
      expectedRevision: revision,
      fetchImpl,
      lookupImpl: publicDns,
      timeoutMs: 10,
    }),
    /timed out/u,
  );
});

// Synthetic pages: guide publication and the four existing navigation updates
// are separately approved. No live request is made by these tests.
test("public 1.0 requires the legal page and a link to it from support", async () => {
  const result = await check(publicOne);
  const core = ["overview", "privacy", "community", "support", "guide"];
  const legal = "tokushoho";
  assert.deepEqual(result.pages.map(page => page.name), [...core, legal]);
  const relative = new Map(publicOne.definition.pages.map(page => [page.name, pageHtml(publicOne, page, {
    links: publicOne.definition.pages
      .filter(target => target.name !== legal || page.name === "support")
      .map(target => `${page.path ? "../" : "./"}${target.path}`),
  })]));
  assert.equal((await check(publicOne, relative)).pages.length, 6);
  await assert.rejects(check(publicOne, new Map([[legal, new Response("missing", { status: 404 })]])),
    /tokushoho returned HTTP 404/u);
  const legalUrl = new URL("tokushoho/", publicOne.siteBase).href;
  for (const page of publicOne.definition.pages) {
    for (const missing of profileUrls(publicOne).filter(url => url !== legalUrl || page.name === "support")) {
      await assert.rejects(check(publicOne, new Map([[page.name, pageHtml(publicOne, page, {
        links: profileUrls(publicOne).filter(url => url !== missing),
      })]])), /does not link to every page/u);
    }
  }
});

test("public guide requires the exact title, revision, daily free copy and sharing boundaries", async () => {
  const guide = publicOne.definition.pages.find(page => page.name === "guide");
  assert.deepEqual(guide.requiredPhrases, ["「猫を探す」を押します", "毎日新しい1枚に入れ替わります", "くもりのまどと「もう一枚」も無料で使えます", "家族の手帳を作って、家族で一緒に書く", "1つのまどに届けられるのは、1人1日5枚まで",
    "1つのまどにつき新しいものから500枚まで", "招待されて入るのは無料です", "月額980円です", "解約しても、写真・まど・メモは消えません"]);
  assert.deepEqual(guide.forbiddenPhrases, publicOne.definition.pages[0].forbiddenPhrases);
  for (const phrase of guide.requiredPhrases) {
    await assert.rejects(check(publicOne, new Map([["guide", pageHtml(publicOne, guide, {
      phrases: guide.requiredPhrases.filter(value => value !== phrase),
    })]])), /guide is missing required policy content/u);
  }
  for (const phrase of guide.forbiddenPhrases) {
    await assert.rejects(check(publicOne, new Map([["guide", pageHtml(publicOne, guide, { extraBody: phrase })]])),
      /guide contains forbidden policy content/u);
  }
  await assert.rejects(check(publicOne, new Map([["guide", pageHtml(publicOne, guide, { h1: "wrong" })]])), /unexpected h1/u);
  await assert.rejects(check(publicOne, new Map([["guide", pageHtml(publicOne, guide).replace("<p>最終更新日：2026年11月22日</p>", "")]])), /missing the visible policy revision/u);
  await assert.rejects(check(publicOne, new Map([["guide", new Response("missing", { status: 404 })]])), /guide returned HTTP 404/u);
  await assert.rejects(check(publicOne, new Map([["guide", pageHtml(publicOne, guide, {
    links: [...profileUrls(publicOne), "http://policy.example.net/unsafe"],
  })]])), /non-HTTPS/u);
});


test("public support requires its exact content date while the policy revision stays shared", async () => {
  const page = publicOne.definition.pages.find(page => page.name === "support");
  assert.equal(page.visibleRevisionDate, "2026-11-22");
  for (const wrong of ["2026年11月9日", "2026年11月10日", ""]) {
    const html = pageHtml(publicOne, page).replace("2026年11月22日", wrong);
    await assert.rejects(check(publicOne, new Map([["support", html]])), /visible policy revision/);
  }
  const result = await check(publicOne);
  assert.ok(result.pages.filter(page => page.name !== "tokushoho").every(page => page.revision === revision));
  assert.equal(result.pages.find(page => page.name === "tokushoho").revision, null);
});


test("official public preflight rejects missing, duplicate and CSS-blocking CSP", async () => {
  const official = { ...publicOne, siteBase: "https://nekonomado.com/" };
  const page = official.definition.pages[0];
  const policy = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; style-src 'self'";
  assert.equal((await check(official)).pages.length, 6);
  for (const csp of [null, policy + ", default-src 'none'", "default-src 'none'", "default-src 'none'; style-src https://other.example"]) {
    const headers = new Headers({"Content-Type": "text/html; charset=utf-8"});
    if (csp !== null) headers.set("Content-Security-Policy", csp);
    await assert.rejects(check(official, new Map([[page.name, new Response(pageHtml(official, page), {headers})]])),
      /exactly one Content-Security-Policy|CSP must include style-src 'self'/u);
  }
  const repeated = new Headers();
  repeated.append("Content-Security-Policy", policy);
  repeated.append("Content-Security-Policy", "default-src 'none'");
  assert.throws(() => requireSingleHtmlCsp({headers: repeated}, "/"), /exactly one/u);
});
