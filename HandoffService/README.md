# Web から アプリへの引き継ぎ（預かり口）

`nekonomado.com/tools/` で作ったもの（迷子ポスター、通院メモなど）を、アプリに渡すための小さな預かり口。
Web で「Apple でサインイン」して1件を預け、アプリが同じ Apple Account で受け取って消す。

**まだどこにも配置していない。** 配置、Apple Developer の設定、プライバシーポリシーの変更は、どれも持ち主の確認が要る。

## 守ること

- 預けたものは 30 日で自動的に消える。アプリが受け取ったら、その場で消す。本人はアプリからまとめて消せる。
- 1人が預けられるのは 10 件まで。写真は JPEG で 3,000,000 バイトまで。
- Apple の利用者識別子そのものは保存しない。保存先の名前は、鍵つきのハッシュ。
- Web のサインインでは預けるだけ、アプリのサインインでは受け取りと削除だけができる。
- 共有（まど）、課金、保存（Plus）のサービスとは、保存先も秘密も共有しない。
- `HANDOFF_ENABLED` が `YES` で、設定がすべてそろっているときだけ動く。それ以外は 503。

## 呼び方

| 呼び出し | 誰が | 内容 |
|---|---|---|
| `GET /v1/nonce` | Web・アプリ | サインインに入れる合言葉（10分有効）を返す |
| `POST /v1/drafts` | Web | `{identityToken, nonce, record}` を預ける。201 で `{id, expires}` |
| `GET /v1/drafts` | アプリ | 預かっている一覧 `{items:[{id, bytes, expires}]}` |
| `GET /v1/drafts/<id>` | アプリ | 1件の中身（`jp.nekowidget.web-record` 版 1） |
| `DELETE /v1/drafts/<id>` | アプリ | 1件を消す |
| `DELETE /v1/drafts` | アプリ | 本人の分をすべて消す |

アプリは `Authorization: Bearer <identityToken>` と `X-Handoff-Nonce: <nonce>` を付ける。
合言葉は、Web では Apple のサインインの `nonce` に、アプリでは `ASAuthorizationAppleIDRequest.nonce` にそのまま入れる。
本人確認は、Apple の署名（RS256）、発行元、宛先（Web は Services ID、アプリは Bundle ID）、発行から 10 分以内、合言葉の一致。

断るときの答えは `{"error": "<理由>"}`。400 形が違う／401 本人確認できない／409 10件を超える／413 大きすぎる／429 混み合っている／503 止めている。

## 設定

| 名前 | 中身 |
|---|---|
| `HANDOFF_ENABLED` | `YES` のときだけ動く |
| `WEB_CLIENT_ID` | Web の「Apple でサインイン」の Services ID |
| `APP_BUNDLE_ID` | アプリの Bundle ID |
| `WEB_ORIGIN` | 呼び出してよい Web の場所（`https://nekonomado.com`） |
| `HANDOFF_KEY` | 秘密（43文字以上）。合言葉の署名と、保存先の名前に使う |
| `DRAFTS` | 預かり用の Workers KV |
| `LIMIT_ALL`、`LIMIT_OWNER` | 回数の上限（全体、1人あたり） |

`HANDOFF_KEY` を替えると、預かり中のものは受け取れなくなる（30日で消える）。

`wrangler.staging.json` の KV の id と Services ID は仮の値。配置するときに作って入れる（それまでは配置できない）。

## 確かめ方

```
node --test HandoffService/worker.test.mjs
```

追加の部品は要らない。Apple の鍵と保存先は、検査の中で作った代わりを使う。本物の Apple と Cloudflare ではまだ動かしていない。
