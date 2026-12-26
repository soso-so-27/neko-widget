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

## つながっているところ

| 場所 | 役目 | 入るまでの状態 |
|---|---|---|
| `docs/tools/keep.json` | Web に、預かり口の住所（`api`）と Services ID（`client`）を教える | 空。「アプリに残す」のボタンも、送るページ（`/tools/keep/`）も梱包に入らない |
| `NekoWidget/Config.xcconfig` の `WEB_HANDOFF_ORIGIN` | アプリに、預かり口の住所を教える | 空。アプリは入口を出さず、通信もしない |
| `wrangler.staging.json` | 預かり口そのもの | `HANDOFF_ENABLED` が `NO`。配置もしていない |

## 動かす前にやること（どれも持ち主の確認のあと）

1. Apple Developer：Web 用の Services ID を作り、アプリの App ID（`jp.nekowidget.app`）を主にして結び付ける。戻り先に `https://nekonomado.com/tools/keep/` と `https://nekonomado.com/en/tools/keep/` を登録する。
2. Cloudflare：預かり用の KV を作る。`HANDOFF_KEY` を秘密として入れる。`nekonomado.com` の下の名前（例 `handoff.nekonomado.com`）で配る。回数の上限の番号が、ほかの Worker と重ならないことを確かめる。
3. 実機で確かめる（下の一覧）。試しの間は、Web とアプリのどちらも公開物には入れない。
4. 文を出す：プライバシーポリシー（日英）に、預かるもの（本人が選んだ1件の入力内容と写真）、目的（アプリへ渡す）、期間（最長 30 日、受け取ったら削除）、消し方（アプリの「受け取らずに消す」）、預け先（Cloudflare）を足す。App Store のプライバシーの申告も見直す。
5. `docs/tools/keep.json` と `WEB_HANDOFF_ORIGIN` を入れて、Web とアプリを出す。Web の「サーバーに送りません」の文は、梱包のときに「『アプリに残す』を選んだときだけ」に置き換わる。

## 実機で確かめること

- Web とアプリで、同じ Apple Account なら同じ人として扱われること。Apple の資料では、利用者の識別子は開発チームごとに決まり、同じチームのアプリで共通（Services ID は同じチームに作る）。資料どおりかを実機で確かめる。違ったら、この方式は成り立たない。
- iPhone の Safari で：「アプリに残す」→ 別のタブ → Apple の画面 → 戻って「あずけました」まで。元のタブが裏に回っても中身を渡せること。
- Instagram などのアプリ内ブラウザで開いた場合。通らなければ、Safari で開く案内を足す。
- アプリで：受け取り、受け取ったあと預かり口から消えていること、「受け取らずに消す」、別の Apple Account では何も出ないこと、サインインの取り消し。
