import { lookup as dnsLookup } from "node:dns/promises";
import { isIP } from "node:net";

const DEFAULT_TIMEOUT_MS = 10_000;
const DEFAULT_MAX_BODY_BYTES = 256 * 1024;
const SHARING_BETA_BOUNDARY_PHRASE = "この共有仕様は、招待した少人数だけの限定外部TestFlightベータとして確認中です。App Storeで一般提供している版ではありません。";
const PHOTO_ALBUM_DISCLOSURE_PHRASES = Object.freeze([
  "写真アプリに「うちの子」アルバムを作成・更新",
  "元写真のアルバム所属を追加・解除",
  "このアルバム連携では元写真を複製、書き出し、アップロードせず",
  "写真アプリとiCloud写真の同期はAppleと利用者の設定によります",
  "「うちの子」アルバムの構成がほかのApple端末へ同期されることがあります",
]);
const LOCAL_ONLY_DELETION_PHRASES = Object.freeze([
  "アプリを削除しても、「うちの子」アルバムやその構成が写真アプリに残ることがあります",
  "アプリとWidgetの専用領域にあるデータはiOSにより削除されます",
]);
const USER_INITIATED_EXPORT_PHRASES = Object.freeze([
  "本アプリが写真やデータを自動で開発者のサーバーへアップロードすることはありません",
  "PDF、検証JSON、診断ログの書き出しを明示的に選ぶと、iOSの共有シートが開きます",
  "共有先のサービスとポリシーが適用されます",
  "写真PDFには利用者が選んだ写真が含まれます",
  "識別子や診断情報が含まれる場合があります",
  "内容と共有先を確認してから共有してください",
]);
const LOCAL_ONLY_SUBMISSION_BLOCKER_PHRASES = Object.freeze([
  "非公開で連絡できるプライバシー問い合わせ窓口は現在未掲載です",
  "App Storeで一般提供する前に、このページへ有効な非公開窓口を掲載する必要があります",
  "一般公開の提出準備は完了していません",
]);
const LOCAL_ONLY_FORBIDDEN_POLICY_PHRASES = Object.freeze([
  "写真アプリやiCloudへ独自に保存することもありません",
  "写真アプリやiCloudへ独自に保存することはありません",
  "写真アプリやiCloudへ独自に保存しません",
  "共有・招待・送信・受信はなく",
  "選んだ写真、縮小画像、Widget表示用の派生画像を外部へ送信しません",
  "写真、縮小画像、判定結果、Widget表示用画像などの派生画像を、開発者やその他の外部サーバーへ送信しません",
  "技術的な問い合わせとプライバシーに関する連絡方法は",
]);

const SHARING_BETA_PAGES = Object.freeze([
  Object.freeze({
    name: "overview",
    path: "",
    h1: "名前を付けたまどへ、一枚ずつ",
    visibleRevision: false,
    requiredPhrases: Object.freeze([
      SHARING_BETA_BOUNDARY_PHRASE,
      "1台のiPhoneで合計3個までの名前付き非公開なまど",
      "設定中のまどは同時に1個",
      "端末内の保存形式は最大20個を保持でき",
      "既存のまどが3個を超えていても削除・非表示にはしません",
      "1つのまどは作成者と信頼できる招待相手1人だけ",
      "各参加者は、承認した最大4台のiPhone",
      "家族に限定しません",
      "公開フィード、検索、フォロー、匿名の出会いはありません",
    ]),
    forbiddenPhrases: Object.freeze([
      "通報時の例外",
      "通報、ブロック",
    ]),
  }),
  Object.freeze({
    name: "privacy",
    path: "privacy/",
    h1: "プライバシーポリシー",
    visibleRevision: true,
    requiredPhrases: Object.freeze([
      SHARING_BETA_BOUNDARY_PHRASE,
      "エンドツーエンド暗号化",
      "新規の暗号化通報受付は停止",
      "通報用暗号文を送信・保存しません",
      "ACK後7日",
      "未受領の通常暗号文：commit後30日",
      "生成AIの学習に利用しません",
      "まどと写真の不透明な識別子",
      "受信写真の「思い出に残す」",
      "明示的に選んだ場合だけ",
      "位置情報を除いた最大2,048pxの受信写真を写真アプリへ新しく保存",
      "本アプリの通常の「思い出」と写真まとめの対象",
      "相手には通知しません",
      "「思い出から外す」を選んでも写真アプリからは削除せず",
      "ハートの送信や受信だけで自動保存することはありません",
    ]),
    forbiddenPhrases: Object.freeze([
      "一般的な通知文だけを送ります",
      "写真ID、取得URL",
      "その一枚を通報専用公開鍵へ別に暗号化します",
      // The app stopped writing the 「うちの子」 album (#650), so the policy no longer describes it (#652).
      PHOTO_ALBUM_DISCLOSURE_PHRASES[0],
    ]),
  }),
  Object.freeze({
    name: "community",
    path: "community/",
    h1: "コミュニティ基準",
    visibleRevision: true,
    requiredPhrases: Object.freeze([
      SHARING_BETA_BOUNDARY_PHRASE,
      "新規の暗号化通報受付は停止",
      "TestFlightの「ベータ版フィードバックを送信」",
      "この相手をブロック",
      "ブロックしてまどを解除",
      "48時間以内",
      "再試行",
    ]),
    forbiddenPhrases: Object.freeze([
      "その一枚だけが通報専用鍵で暗号化",
    ]),
  }),
  Object.freeze({
    name: "support",
    path: "support/",
    h1: "サポート",
    visibleRevision: true,
    requiredPhrases: Object.freeze([
      SHARING_BETA_BOUNDARY_PHRASE,
      "GitHub Issues",
      "TestFlight",
      "新規の暗号化通報受付は停止",
      "この相手をブロック",
      "ブロックしてまどを解除",
      "招待コード",
      "緊急通報先ではありません",
      "届いた写真の「思い出」",
      "最長90日、最大500枚、256MiB",
      "受信写真の「思い出に残す」",
      "位置情報を除いた最大2,048pxの写真を写真アプリへ保存",
      "通常の「思い出」と写真まとめに加えます",
      "相手には通知しません",
      "ハートを送っただけでは保存しません",
      "共有解除、ブロック、アプリ削除のあとも写真アプリには残り",
    ]),
  }),
]);

const LOCAL_ONLY_COMMON_PHRASES = Object.freeze([
  "完全ローカル版",
  "現在の共有ベータ版とは別の仕様",
  "この完全ローカル版では",
  "写真の読み込み、解析、猫判定、一覧、Widget用画像の処理は端末内だけ",
  "ほかの利用者とのネットワーク写真共有・招待・自動送信・受信機能はなく",
  "アプリから開発者のサーバーへ通信しません",
  "公開フィード、検索、フォローもありません",
  "開発者の解析サービスへ自動接続せず、広告やトラッキングを行いません",
  ...PHOTO_ALBUM_DISCLOSURE_PHRASES,
  ...LOCAL_ONLY_DELETION_PHRASES,
  ...USER_INITIATED_EXPORT_PHRASES,
  ...LOCAL_ONLY_SUBMISSION_BLOCKER_PHRASES,
]);

const LOCAL_ONLY_PAGES = Object.freeze([
  Object.freeze({
    name: "overview",
    path: "",
    h1: "端末の中だけで、ねこの写真をウィジェットへ",
    visibleRevision: true,
    requiredPhrases: Object.freeze([
      ...LOCAL_ONLY_COMMON_PHRASES,
    ]),
    forbiddenPhrases: LOCAL_ONLY_FORBIDDEN_POLICY_PHRASES,
  }),
  Object.freeze({
    name: "privacy",
    path: "privacy/",
    h1: "プライバシーポリシー",
    visibleRevision: true,
    requiredPhrases: Object.freeze([
      ...LOCAL_ONLY_COMMON_PHRASES,
      "開発者によるデータ収集を行いません",
      "CloudKitやアプリ独自のiCloudコンテナも使用しません",
      "共有相手、招待、送信待ち、届いた写真の一覧、サーバー上の写真は作成しません",
      "開発者の共有サーバーや解析サービスへ自動接続しません",
      "データ販売、生成AIの学習にも利用しません",
    ]),
    forbiddenPhrases: LOCAL_ONLY_FORBIDDEN_POLICY_PHRASES,
  }),
  Object.freeze({
    name: "support",
    path: "support/",
    h1: "サポート",
    visibleRevision: true,
    requiredPhrases: Object.freeze([
      ...LOCAL_ONLY_COMMON_PHRASES,
      "TestFlight",
      "GitHub Issues",
      "Build番号",
      "公開してよい情報だけ",
      "緊急通報先ではありません",
    ]),
    forbiddenPhrases: LOCAL_ONLY_FORBIDDEN_POLICY_PHRASES,
  }),
]);

const PUBLIC_1_0_PAGES = Object.freeze([
  { name: "overview", path: "", h1: "うちの猫の写真を、毎日1枚。", visibleRevision: false,
    requiredPhrases: ["アルバムとホーム画面のウィジェットに出すアプリ", "公開フィード、検索、フォロー、匿名の出会いはありません", "広告もありません"] },
  { name: "privacy", path: "privacy/", h1: "プライバシーポリシー", visibleRevision: true, visibleRevisionDate: "2026-12-17",
    requiredPhrases: ["1つのまどは6人まで", "エンドツーエンド暗号化してから送ります", "中身を読む鍵を持ちません", "確認用の画像は7日で消えます", "Appleが無効と返したときに削除対象", "購読の終わりから12か月", "知らせが届いてから少なくとも30日は待ちます", "参加する前に家族の手帳へ書かれた記録を読めます", "家族と共有している家族の手帳の内容は、自動保存の控えに含まれません", "出所が判別できない項目は、個人の記録として残します", "言語とタイムゾーンの使い方", "記入は利用者ごと", "代表写真は手帳ごと", "メールの言語", "iPhoneの地域設定が日本の場合だけ", "地域設定は回答に含めません"] },
  { name: "community", path: "community/", h1: "コミュニティ基準", visibleRevision: true,
    requiredPhrases: ["1つのまどは6人まで", "入れるのは招待された人だけ", "運営者だけが開ける鍵で暗号化して送ります", "受付番号が出る", "その相手からの新しい写真を止められます", "確認用の画像は7日で消し"] },
  { name: "support", path: "support/", h1: "サポート", visibleRevision: true, visibleRevisionDate: "2026-11-22",
    requiredPageLinks: ["tokushoho/"],
    requiredPhrases: ["変わらないときは、ウィジェットを編集して「ねこのまど」の設定を確かめ", "まどを作った人がPlusを使っている必要があります", "招待された人は無料", "1人1日5枚まで", "500枚まで", "写真アプリに保存してください", "それまでの記録は消えません", "緊急通報先ではありません", "販売について", "月額980円（税込）", "7日間無料", "氏名・住所・電話番号", "家族が入れない", "iOS 17.1以上", "家族にもう一度招待してもらうと戻ります", "証明の写真は、招待の前でも「この子のこと」で開けます", "まどには、新しいiPhoneでもう一度招待を受けて参加してください"] },
  { name: "guide", path: "guide/", h1: "ねこのまどの使い方", visibleRevision: true, visibleRevisionDate: "2026-11-22",
    requiredPhrases: ["「猫を探す」を押します", "毎日新しい1枚に入れ替わります", "くもりのまどと「もう一枚」も無料で使えます", "家族の手帳を作って、家族で一緒に書く", "1つのまどに届けられるのは、1人1日5枚まで", "1つのまどにつき新しいものから500枚まで", "招待されて入るのは無料です", "月額980円です", "解約しても、写真・まど・メモは消えません"] },
  { name: "tokushoho", path: "tokushoho/", h1: "特定商取引法に基づく表記",
    visibleRevision: true, visibleRevisionDate: "2026-11-23", auxiliary: true,
    requiredPhrases: ["月額980円（税込）", "7日間は無料"] },
].map(page => Object.freeze({ ...page, forbiddenPhrases: [SHARING_BETA_BOUNDARY_PHRASE, "完全ローカル版", "新規の暗号化通報受付は停止",
  "毎日の入れ替わりはPlusの機能", "毎日新しい1枚に入れ替わるのはPlusの機能", "最初の1枚がそのまま残ります"] })));

const CURRENT_PUBLIC_PAGES = PUBLIC_1_0_PAGES.map(page => page.name === "privacy"
  ? Object.freeze({
      ...page,
      visibleRevisionDate: "2026-12-31",
      requiredPhrases: [
        ...page.requiredPhrases, "Meta Platforms, Inc.", "初日とそれ以降に分けて件数を集計していました",
        "日本時間の午前0時に戻ります",
        "この上限の管理にiPhoneのタイムゾーンを送りません",
        "通知は日本語で届く場合があります",
        "言語を選んでも配信は始まりません",
        "受領確認から7日後と送信から30日後のうち、早い方まで",
        "中継用のコピーは削除対象",
        "期限が切れた端末では再取得できません",
        "購入の自動計測を有効にしています", "他のビジネスからのアクティビティ",
        "Metaへの送信を止める設定はありません",
        // 12/27 (owner): on for a new install from 1.0.11; an earlier install is asked once.
        "1.0.11以降を新しく入れた場合、「利用統計を送る」は最初からオンです",
        "「送る」を選ぶまで集計も送信もしません",
        "未送信の統計を削除します",
        "Metaの広告計測用SDKを組み込んでいません",
        "1.0.6にはこの統計を止める設定はありません",
      ],
      forbiddenPhrases: [
        ...page.forbiddenPhrases,
        "作成や記入、代表写真の登録時にタイムゾーンを送ります",
        "変更先のタイムゾーンも保存します",
        "最長で約37日",
      ],
    })
  // 12/31: the community page was rewritten for windows for everyone; its consent revision is unchanged.
  : page.name === "community" ? Object.freeze({ ...page, visibleRevisionDate: "2026-12-31" }) : page);

const MEDIA_STAGING_POLICY_BASE = "https://soso-so-27.github.io/neko-widget/";
const MEDIA_STAGING_PUBLIC_PAGES = PUBLIC_1_0_PAGES.map(page => page.name === "privacy"
  ? {
      ...page,
      visibleRevisionDate: "2026-11-23",
      requiredPhrases: [...page.requiredPhrases, "家族の手帳を作った人の猫ごとの代表写真"],
    }
  : page.name === "community" ? { ...page, visibleRevisionDate: "2026-12-31" } : page);

const PROFILE_DEFINITIONS = Object.freeze({
  "public-1.0": Object.freeze({ pages: CURRENT_PUBLIC_PAGES, forbiddenBaseSuffix: "/app/", requiredSharingBetaLink: false }),
  "sharing-beta": Object.freeze({
    pages: SHARING_BETA_PAGES,
    requiredBaseSuffix: undefined,
    forbiddenBaseSuffix: "/app/",
    requiredSharingBetaLink: false,
  }),
  "local-only": Object.freeze({
    pages: LOCAL_ONLY_PAGES,
    requiredBaseSuffix: "/app/",
    forbiddenBaseSuffix: undefined,
    requiredSharingBetaLink: true,
  }),
});

const CLI_FIELDS = Object.freeze({
  "--profile": Object.freeze({ key: "profile", environment: "NEKO_PUBLIC_POLICY_PROFILE" }),
  "--site-base": Object.freeze({ key: "siteBase", environment: "NEKO_PUBLIC_POLICY_SITE_BASE" }),
  "--expected-revision": Object.freeze({ key: "expectedRevision", environment: "NEKO_PUBLIC_POLICY_REVISION" }),
});

function ipv4Number(address) {
  const parts = address.split(".").map(Number);
  if (parts.length !== 4 || parts.some((part) => !Number.isInteger(part) || part < 0 || part > 255)) {
    return undefined;
  }
  return (((parts[0] * 256 + parts[1]) * 256 + parts[2]) * 256 + parts[3]) >>> 0;
}

function ipv4InRange(value, network, prefix) {
  const networkValue = ipv4Number(network);
  const mask = prefix === 0 ? 0 : (0xffffffff << (32 - prefix)) >>> 0;
  return networkValue !== undefined && (value & mask) === (networkValue & mask);
}

function isPublicIpv4(address) {
  const value = ipv4Number(address);
  if (value === undefined) return false;
  const nonPublicRanges = [
    ["0.0.0.0", 8],
    ["10.0.0.0", 8],
    ["100.64.0.0", 10],
    ["127.0.0.0", 8],
    ["169.254.0.0", 16],
    ["172.16.0.0", 12],
    ["192.0.0.0", 24],
    ["192.0.2.0", 24],
    ["192.168.0.0", 16],
    ["198.18.0.0", 15],
    ["198.51.100.0", 24],
    ["203.0.113.0", 24],
    ["224.0.0.0", 4],
    ["240.0.0.0", 4],
  ];
  return !nonPublicRanges.some(([network, prefix]) => ipv4InRange(value, network, prefix));
}

function isPublicIpv6(address) {
  const normalized = address.toLowerCase().split("%")[0];
  if (normalized.startsWith("::ffff:")) {
    const mapped = normalized.slice("::ffff:".length);
    return isIP(mapped) === 4 && isPublicIpv4(mapped);
  }
  const firstGroup = Number.parseInt(normalized.split(":", 1)[0], 16);
  return Number.isInteger(firstGroup)
    && (firstGroup & 0xe000) === 0x2000
    && !normalized.startsWith("2001:2:")
    && !/^2001:0?1[0-9a-f]:/u.test(normalized)
    && !/^2001:0?2[0-9a-f]:/u.test(normalized)
    && !normalized.startsWith("2001:db8:")
    && !normalized.startsWith("3fff:");
}

export function isPublicIpAddress(address) {
  const family = isIP(address);
  if (family === 4) return isPublicIpv4(address);
  if (family === 6) return isPublicIpv6(address);
  return false;
}

export function normalizePublicHttpsSiteBase(input) {
  if (typeof input !== "string" || input.length === 0 || input.trim() !== input) {
    throw new Error("policy site base must be a non-empty canonical HTTPS URL");
  }

  let url;
  try {
    url = new URL(input);
  } catch {
    throw new Error("policy site base must be a valid HTTPS URL");
  }

  const hostname = url.hostname.replace(/^\[|\]$/gu, "").toLowerCase();
  if (
    url.protocol !== "https:"
    || url.username !== ""
    || url.password !== ""
    || url.port !== ""
    || !url.pathname.endsWith("/")
    || url.search !== ""
    || url.hash !== ""
    || url.href !== input
  ) {
    throw new Error("policy site base must be canonical HTTPS without credentials, port, query, or fragment and must end in /");
  }
  if (
    hostname.length === 0
    || isIP(hostname) !== 0
    || hostname === "localhost"
    || hostname.endsWith(".localhost")
    || hostname.endsWith(".local")
    || hostname.endsWith(".internal")
  ) {
    throw new Error("policy site base must use a public DNS hostname");
  }

  return url.href;
}

export function resolvePublicPolicyCheckInput({ argv, environment }) {
  if (!Array.isArray(argv) || environment === null || typeof environment !== "object") {
    throw new Error("CLI arguments and environment are required");
  }

  const argumentValues = new Map();
  for (let index = 0; index < argv.length; index += 1) {
    const flag = argv[index];
    const field = CLI_FIELDS[flag];
    const value = argv[index + 1];
    if (field === undefined || typeof value !== "string" || value.length === 0 || value.startsWith("--")) {
      throw new Error(`unknown or incomplete argument: ${flag ?? "<missing>"}`);
    }
    if (argumentValues.has(field.key)) {
      throw new Error(`duplicate argument: ${flag}`);
    }
    argumentValues.set(field.key, value);
    index += 1;
  }

  const result = {};
  for (const field of Object.values(CLI_FIELDS)) {
    const argumentValue = argumentValues.get(field.key);
    const environmentValue = environment[field.environment];
    if (argumentValue !== undefined && environmentValue !== undefined) {
      throw new Error(`${field.key} must be supplied by arguments or environment, not both`);
    }
    const value = argumentValue ?? environmentValue;
    if (typeof value !== "string" || value.length === 0) {
      throw new Error(`missing required ${field.key}`);
    }
    result[field.key] = value;
  }
  return Object.freeze(result);
}

async function requirePublicDns(hostname, lookupImpl) {
  let records;
  try {
    records = await lookupImpl(hostname, { all: true, verbatim: true });
  } catch (error) {
    const message = error instanceof Error ? error.message : "unknown DNS error";
    throw new Error(`policy site hostname did not resolve in public DNS: ${message}`);
  }
  if (!Array.isArray(records) || records.length === 0) {
    throw new Error("policy site hostname did not resolve in public DNS");
  }
  for (const record of records) {
    if (record === null || typeof record !== "object" || !isPublicIpAddress(record.address)) {
      throw new Error("policy site hostname must resolve only to public IP addresses");
    }
  }
}

function decodeHtmlEntities(value) {
  return value.replace(/&(#x[0-9a-f]+|#\d+|amp|lt|gt|quot|apos|nbsp);/giu, (match, entity) => {
    const lowered = entity.toLowerCase();
    if (lowered.startsWith("#x")) return String.fromCodePoint(Number.parseInt(lowered.slice(2), 16));
    if (lowered.startsWith("#")) return String.fromCodePoint(Number.parseInt(lowered.slice(1), 10));
    return {
      amp: "&",
      lt: "<",
      gt: ">",
      quot: "\"",
      apos: "'",
      nbsp: " ",
    }[lowered] ?? match;
  });
}

function visibleText(html) {
  const withoutNonContent = html
    .replace(/<!--[\s\S]*?-->/gu, " ")
    .replace(/<(script|style|template)\b[^>]*>[\s\S]*?<\/\1\s*>/giu, " ");
  return decodeHtmlEntities(withoutNonContent.replace(/<[^>]*>/gu, " "))
    .replace(/\s+/gu, " ")
    .trim();
}

function visibleHtml(html) {
  return html
    .replace(/<!--[\s\S]*?-->/gu, " ")
    .replace(/<(script|style|template)\b[^>]*>[\s\S]*?<\/\1\s*>/giu, " ");
}

function parseAttributes(tag) {
  const attributes = new Map();
  const pattern = /([:\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/gu;
  for (const match of tag.matchAll(pattern)) {
    attributes.set(match[1].toLowerCase(), decodeHtmlEntities(match[2] ?? match[3] ?? ""));
  }
  return attributes;
}

function extractPolicyRevision(html, label) {
  const revisions = [];
  for (const match of visibleHtml(html).matchAll(/<meta\b[^>]*>/giu)) {
    const attributes = parseAttributes(match[0]);
    if (attributes.get("name")?.toLowerCase() === "neko-policy-revision") {
      revisions.push(attributes.get("content"));
    }
  }
  if (revisions.length !== 1 || revisions[0] === undefined) {
    throw new Error(`${label} must expose exactly one neko-policy-revision meta value`);
  }
  return revisions[0];
}

function extractH1(html, label) {
  const content = visibleHtml(html);
  const openingCount = [...content.matchAll(/<h1\b[^>]*>/giu)].length;
  const matches = [...content.matchAll(/<h1\b[^>]*>([\s\S]*?)<\/h1\s*>/giu)];
  if (openingCount !== 1 || matches.length !== 1) {
    throw new Error(`${label} must contain exactly one complete h1`);
  }
  return visibleText(matches[0][1]);
}

function extractLinks(html) {
  const links = [];
  for (const match of visibleHtml(html).matchAll(/<a\b[^>]*>/giu)) {
    const href = parseAttributes(match[0]).get("href");
    if (href !== undefined) links.push(href);
  }
  return links;
}

// Fetch combines repeated CSP fields with commas. Each policy is enforced,
// so one missing style-src can block the stylesheet even when HTTP is 200.
export function requireSingleHtmlCsp(response, label) {
  const value = response.headers.get("content-security-policy");
  if (!value || value.includes(",")) {
    throw new Error(`${label} must return exactly one Content-Security-Policy`);
  }
  const directives = value.split(";").map(part => part.trim().split(/\s+/u));
  const styles = directives.filter(([name]) => name.toLowerCase() === "style-src");
  if (styles.length !== 1 || !styles[0].slice(1).includes("'self'")) {
    throw new Error(`${label} CSP must include style-src 'self'`);
  }
}

function requireUtf8Html(response, label) {
  const contentType = response.headers.get("content-type");
  if (contentType === null) {
    throw new Error(`${label} did not return a Content-Type header`);
  }
  const parts = contentType.split(";").map((part) => part.trim());
  if (parts.shift()?.toLowerCase() !== "text/html") {
    throw new Error(`${label} did not return text/html`);
  }
  const charsets = parts
    .map((part) => part.match(/^charset\s*=\s*"?([^";\s]+)"?$/iu)?.[1]?.toLowerCase())
    .filter((value) => value !== undefined);
  if (charsets.length !== 1 || charsets[0] !== "utf-8") {
    throw new Error(`${label} did not declare charset=utf-8`);
  }
}

async function readBoundedUtf8Body(response, label, maximumBytes) {
  const contentLength = response.headers.get("content-length");
  if (contentLength !== null) {
    if (!/^\d+$/u.test(contentLength)) {
      throw new Error(`${label} returned an invalid Content-Length`);
    }
    if (Number(contentLength) > maximumBytes) {
      throw new Error(`${label} exceeds the ${maximumBytes}-byte response limit`);
    }
  }
  if (response.body === null) {
    throw new Error(`${label} returned an empty response body`);
  }

  const chunks = [];
  let total = 0;
  const reader = response.body.getReader();
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maximumBytes) {
        await reader.cancel();
        throw new Error(`${label} exceeds the ${maximumBytes}-byte response limit`);
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const body = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    body.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    return { html: new TextDecoder("utf-8", { fatal: true }).decode(body), bytes: total };
  } catch {
    throw new Error(`${label} body is not valid UTF-8`);
  }
}

function validateLinks({
  html,
  pageUrl,
  baseUrl,
  expectedPageUrls,
  requiredPageUrls,
  requiredSameOriginUrls,
  label,
}) {
  const internal = new Set();
  const requiredSameOrigin = new Set();
  for (const href of extractLinks(html)) {
    let target;
    try {
      target = new URL(href, pageUrl);
    } catch {
      throw new Error(`${label} contains an invalid link`);
    }
    if (target.protocol !== "https:" || target.username !== "" || target.password !== "") {
      throw new Error(`${label} contains a non-HTTPS or credentialed link`);
    }
    if (target.origin !== baseUrl.origin) continue;
    if (target.search !== "") {
      throw new Error(`${label} contains an internal link outside the policy site`);
    }
    target.hash = "";
    if (expectedPageUrls.has(target.href)) {
      internal.add(target.href);
    } else if (requiredSameOriginUrls.has(target.href)) {
      requiredSameOrigin.add(target.href);
    } else {
      throw new Error(`${label} contains an unresolved internal policy link: ${target.pathname}`);
    }
  }
  const missing = requiredPageUrls.filter((url) => !internal.has(url));
  if (missing.length > 0) {
    throw new Error(`${label} does not link to every page in its policy profile`);
  }
  const missingRequired = [...requiredSameOriginUrls]
    .filter((url) => !requiredSameOrigin.has(url));
  if (missingRequired.length > 0) {
    throw new Error(`${label} does not link to the sharing-beta policy root`);
  }
}

async function fetchPolicyPage({
  page,
  pageUrl,
  baseUrl,
  expectedPageUrls,
  requiredPageUrls,
  requiredSameOriginUrls,
  expectedRevision,
  fetchImpl,
  timeoutMs,
  maximumBytes,
}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  let response;
  try {
    response = await fetchImpl(pageUrl.href, {
      method: "GET",
      headers: { Accept: "text/html; charset=utf-8" },
      redirect: "manual",
      signal: controller.signal,
    });
    if (response.status >= 300 && response.status < 400) {
      throw new Error(`${page.name} returned a redirect`);
    }
    if (response.status !== 200) {
      throw new Error(`${page.name} returned HTTP ${response.status}; expected 200`);
    }
    requireUtf8Html(response, page.name);
    if (baseUrl.origin === "https://nekonomado.com") requireSingleHtmlCsp(response, page.name);
    const { html, bytes } = await readBoundedUtf8Body(response, page.name, maximumBytes);
    const h1 = extractH1(html, page.name);
    if (h1 !== page.h1) {
      throw new Error(`${page.name} returned an unexpected h1`);
    }
    const revision = page.auxiliary ? null : extractPolicyRevision(html, page.name);
    if (revision !== null && revision !== expectedRevision) {
      throw new Error(`${page.name} returned policy revision ${revision}; expected ${expectedRevision}`);
    }
    const text = visibleText(html);
    if (page.visibleRevision) {
      const [year, month, day] = (page.visibleRevisionDate ?? expectedRevision).split("-").map(Number);
      const visibleRevision = `最終更新日：${year}年${month}月${day}日`;
      if (!text.includes(visibleRevision)) {
        throw new Error(`${page.name} is missing the visible policy revision`);
      }
    }
    for (const phrase of page.requiredPhrases) {
      if (!text.includes(phrase)) {
        throw new Error(`${page.name} is missing required policy content: ${phrase}`);
      }
    }
    for (const phrase of page.forbiddenPhrases ?? []) {
      if (text.includes(phrase)) {
        throw new Error(`${page.name} contains forbidden policy content: ${phrase}`);
      }
    }
    validateLinks({
      html,
      pageUrl,
      baseUrl,
      expectedPageUrls,
      requiredPageUrls,
      requiredSameOriginUrls,
      label: page.name,
    });
    return Object.freeze({
      name: page.name,
      url: pageUrl.href,
      status: response.status,
      bytes,
      h1,
      revision,
    });
  } catch (error) {
    if (controller.signal.aborted) {
      throw new Error(`${page.name} timed out`);
    }
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

export async function checkPublicPolicySite({
  profile,
  siteBase,
  expectedRevision,
  fetchImpl = globalThis.fetch,
  lookupImpl = dnsLookup,
  timeoutMs = DEFAULT_TIMEOUT_MS,
  maximumBytes = DEFAULT_MAX_BODY_BYTES,
}) {
  const profileDefinition = PROFILE_DEFINITIONS[profile];
  if (profileDefinition === undefined) {
    throw new Error("policy profile must be 'sharing-beta', 'local-only' or 'public-1.0'");
  }
  const normalizedBase = normalizePublicHttpsSiteBase(siteBase);
  if (typeof expectedRevision !== "string" || !/^\d{4}-\d{2}-\d{2}$/u.test(expectedRevision)) {
    throw new Error("expected policy revision must use YYYY-MM-DD");
  }
  const [year, month, day] = expectedRevision.split("-").map(Number);
  const parsedRevision = new Date(Date.UTC(year, month - 1, day));
  if (
    parsedRevision.getUTCFullYear() !== year
    || parsedRevision.getUTCMonth() !== month - 1
    || parsedRevision.getUTCDate() !== day
  ) {
    throw new Error("expected policy revision must be a real calendar date");
  }
  if (typeof fetchImpl !== "function" || typeof lookupImpl !== "function") {
    throw new Error("fetch and DNS lookup implementations are required");
  }
  if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60_000) {
    throw new Error("timeout must be an integer from 1 through 60000 milliseconds");
  }
  if (!Number.isSafeInteger(maximumBytes) || maximumBytes < 1 || maximumBytes > 1024 * 1024) {
    throw new Error("maximum response bytes must be an integer from 1 through 1048576");
  }

  const baseUrl = new URL(normalizedBase);
  if (
    profileDefinition.requiredBaseSuffix !== undefined
    && !baseUrl.pathname.endsWith(profileDefinition.requiredBaseSuffix)
  ) {
    throw new Error(`${profile} policy site base must end in ${profileDefinition.requiredBaseSuffix}`);
  }
  if (
    profileDefinition.forbiddenBaseSuffix !== undefined
    && baseUrl.pathname.endsWith(profileDefinition.forbiddenBaseSuffix)
  ) {
    throw new Error(`${profile} policy site base must not end in ${profileDefinition.forbiddenBaseSuffix}`);
  }
  await requirePublicDns(baseUrl.hostname, lookupImpl);
  // Media-staging follows the GitHub Pages publication. The public custom
  // domain uses its own reviewed content date under the same contract revision.
  const expectedPages = profile === "public-1.0" && normalizedBase === MEDIA_STAGING_POLICY_BASE
    ? MEDIA_STAGING_PUBLIC_PAGES : profileDefinition.pages;
  const pageUrls = expectedPages.map((page) => new URL(page.path, baseUrl));
  const expectedPageUrls = new Set(pageUrls.map((url) => url.href));
  // The editorial articles are linked from the official landing page and
  // guide. They do not replace any of the required policy pages.
  const readingLinks = profile === "public-1.0" && normalizedBase === "https://nekonomado.com/"
    ? new Set([...expectedPageUrls, new URL("guide/first-week/", baseUrl).href,
        new URL("guide/vet-visit/", baseUrl).href, new URL("guide/first-apps/", baseUrl).href,
        new URL("guide/choosing-photos/", baseUrl).href, new URL("guide/cat-care-note/", baseUrl).href,
        new URL("guide/adoption-update/", baseUrl).href, new URL("guide/cat-id-photos/", baseUrl).href, new URL("guide/two-cats/", baseUrl).href,
        new URL("guide/family-meals/", baseUrl).href, new URL("guide/cat-documents/", baseUrl).href,
        new URL("guide/photo-widget/", baseUrl).href, new URL("guide/lost-cat-first-steps/", baseUrl).href,
        new URL("guide/cat-emergency-kit/", baseUrl).href, new URL("guide/cat-sitter-handover/", baseUrl).href,
        new URL("guide/cat-weight-record/", baseUrl).href])
    : expectedPageUrls;
  // Only the official overview links to the press kit and standalone tools:
  // the tools index and, since 12/28, each of its five tools by name.
  const overviewLinks = profile === "public-1.0" && normalizedBase === "https://nekonomado.com/"
    ? new Set([...readingLinks, new URL("press/", baseUrl).href, new URL("report/", baseUrl).href, new URL("tools/", baseUrl).href,
        ...["lost-cat-poster", "vet-visit-notes", "cat-sitter-instructions", "emergency-packing-list", "cat-profile"]
          .map((tool) => new URL("tools/" + tool + "/", baseUrl).href)])
    : readingLinks;
  const corePageUrls = pageUrls.filter((_, index) => !expectedPages[index].auxiliary)
    .map((url) => url.href);
  const requiredSameOriginUrls = new Set(
    profileDefinition.requiredSharingBetaLink ? [new URL("../", baseUrl).href] : [],
  );
  // A Japanese page may link only to its matching translation on the official host.
  // The deployment check verifies the English documents and their slashless routes.
  function allowedLinks(page) {
    const links = page.name === "overview" ? overviewLinks :
      page.name === "guide" ? readingLinks : expectedPageUrls;
    if (profile !== "public-1.0" || normalizedBase !== "https://nekonomado.com/" ||
        !["", "privacy/", "support/", "community/"].includes(page.path)) return links;
    return new Set([...links, new URL("en/" + page.path, baseUrl).href]);
  }
  const pages = await Promise.all(expectedPages.map((page, index) => fetchPolicyPage({
    page,
    pageUrl: pageUrls[index],
    baseUrl,
    expectedPageUrls: allowedLinks(page),
    requiredPageUrls: [
      ...corePageUrls,
      ...(page.requiredPageLinks ?? []).map((path) => new URL(path, baseUrl).href),
    ],
    requiredSameOriginUrls,
    expectedRevision,
    fetchImpl,
    timeoutMs,
    maximumBytes,
  })));

  return Object.freeze({
    profile,
    siteBase: normalizedBase,
    expectedRevision,
    pages: Object.freeze(pages),
  });
}

export const publicPolicyProfiles = PROFILE_DEFINITIONS;
