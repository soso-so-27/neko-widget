# 公式まどのローカルcatalog生成

承認済みのローカル画像から公開まど配信の確認用ファイルを生成する Python CLI です。既定channelは従来どおり `official-cats` です。**アップロード、配信、公開、外部への通信は行いません。** 出力ができても公開されたことにはなりません。協力者、写真の公開同意、配信サーバーが既に用意されているとは仮定しません。

## 実行環境

- Python 3.11 以降、Pillow 12.3 系（色変換に Pillow の ImageCms を使用）
- `python -m pip install -r requirements.txt`
- 元写真、提供元JSON、生成物はリポジトリ外の作業領域へ置き、commitしないでください。このフォルダー内の `.private/`、`inputs/`、`outputs/` もgit対象から除外します。
- 画像dir、JSON、出力先はローカルのファイルシステムのみ。URL、UNC共有、Windowsのネットワークドライブは対象外です。

## 提供元JSON

UTF-8のJSONで、最上位は `photos` 配列だけです。入力は最大60件、`id` は配列全体で一意にします。未来・期限切れの行も承認・形式・期間・パスを検証するため、未承認の候補一覧をそのまま渡す用途ではありません。

以下は形式説明です。実行日時に合わせて公開期間を設定し、実在する承認済み画像を指定してください。サンプルの同意や写真は存在しません。

```json
{
  "photos": [
    {
      "id": "example-20260910-01",
      "catID": "example-cat",
      "catName": "猫の公開名",
      "credit": "提供者の公開クレジット",
      "caption": "任意の説明。改行は2個まで。",
      "photographedOn": "2026-09-01",
      "publishedAt": "2026-09-10T00:00:00Z",
      "expiresAt": "2026-09-17T00:00:00Z",
      "sourceFilename": "approved/photo.jpg",
      "publicationApproved": true,
      "internal": {
        "permissionRecord": "operatorが別途管理する承認記録の参照"
      }
    }
  ]
}
```

- `publicationApproved` はJSONの真偽値 `true` が必須。`false`、省略、文字列 `"true"`、数値 `1` はエラーです。CLIは同意の実在や範囲を検証しません。公開提供の確認はoperatorの別業務です。
- `sourceFilename` は `--images-dir` 内の相対パス。区切りは `/`。絶対パス、`..`、外へ出るsymlink、Windowsの代替データストリームは拒否します。
- `id`、`catID` は `[a-z0-9-]` の1〜64文字です。
- `catName` は1〜30文字、`credit` は1〜80文字。空白だけ、前後の空白、制御文字は拒否します。
- `caption` は省略可能で100文字以内、LF改行は2個以内（最大3行）。`photographedOn` は省略可能で、実在する日付 `YYYY-MM-DD` にします。文字数はPythonのUnicodeコードポイント数で数えます。
- `publishedAt`、`expiresAt` はUTC秒精度の `YYYY-MM-DDTHH:MM:SSZ`。小数秒やUTCオフセット表記は拒否します。`publishedAt < expiresAt`、差は14日以内です。
- `internal` は任意の内部記録です。公開catalogへは出力しません。その他の未知のキーは誤記として拒否します。公開される `credit` や `caption` に内部情報を書かないでください。

## 通常生成

このディレクトリを作業ディレクトリとして実行します。

```powershell
python .\build_catalog.py --input C:\official-window-private\source.json --images-dir C:\official-window-private\images --output C:\official-window-review\batch-001
```

`--output` の親ディレクトリはあらかじめ用意します。指定した出力ディレクトリ自体は**存在してはいけません**。空の既存ディレクトリ、ファイル、symlinkも上書きしません。再生成は新しい名前で行います。

- 生成時刻は実行時のUTC、catalogの有効期限は既定48時間後です。`--valid-for-hours 24` のように1〜48時間を指定できます。
- `publishedAt <= 生成時刻＋24時間` かつ `生成時刻 < expiresAt` の承認済み写真を新しい公開日時順に収録します。同時刻はid順です。翌日0時JST分を前日に含めて画像を先読みできます。表示選択はApp側の `publishedAt <= now` を維持します。24時間より先・期限切れだけ、または入力0件なら `enabled: true, photos: []` が生成されます。
- EXIFの向きを適用し、縦横比を保って長辺最大2048pxへ縮小します。拡大はしません。Pillowで読める単一フレーム画像が対象で、動画・アニメーション・複数ページ画像は拒否します。HEIC対応はこのツールに追加していません。
- 埋め込みICCがあればsRGBへ色変換してから除去します。透過部分は白に合成します。新しいRGB画素だけをJPEG（quality 88）へ書き、元のEXIF/GPS、ICC、XMP、コメント、PNGテキスト等は引き継ぎません。JPEGとして必要な新規の形式ヘッダーは含まれます。元画像は変更しません。
- ファイル名は生成JPEGのSHA-256小文字hex + `.jpg`。同じJPEGは同じ1ファイルへまとめます。公開schemaの `imageFilename`、`sha256`、`width`、`height` は生成結果から設定します。
- 出力は `catalog.json` と収録写真のJPEGだけ。権利確認記録、元ファイル名、元ディレクトリ、承認フラグはcatalogへ出しません。
- 入力検証・JPEG生成をすべて終えてから出力先を作り、catalogを最後に書きます。容量不足などのI/O障害では新規出力先が不完全なまま残る可能性があります。終了コード0以外の出力は利用・公開しないでください。既存の出力や写真を自動削除する処理はありません。

## 停止catalog

元画像やJSONがなくても生成できます。入力指定との併用は拒否します。

```powershell
python .\build_catalog.py --paused --output C:\official-window-review\paused-001
```

`enabled: false, photos: []` の `catalog.json` だけを生成します。有効期限は通常と同じです。**これは停止ファイルのローカル生成だけです。実際の公開先の切替や、既に配信されたJPEGの削除は行いません。**

## 別の公開まどを生成する（2026-09-13・未配備）

`--channel-id` に `[a-z0-9-]` の1〜64文字を指定します。省略時のコマンド・schema・画像処理は変わりません。次は形式例で、写真提供者や公開許可を新たに作るものではありません。

```powershell
python .\build_catalog.py --channel-id example-window --input C:\official-window-private\example-source.json --images-dir C:\official-window-private\images --output C:\official-window-review\example-001
python .\build_catalog.py --channel-id example-window --paused --output C:\official-window-review\example-paused-001
```

出力は窓ごとに独立した `catalog.json` とJPEGです。`channelID` が変わっても、承認必須、metadata除去、4 MiB・2048px、48時間／14日の上限は変わりません。同じ写真ID・JPEGを別channelに使えますが、掲載の許可範囲は別途確認してください。停止版も対象channelを明示します。他の窓の出力を書き換える処理はありません。

複数窓を一つの配備候補へまとめる手順は [配信サービスのREADME](../../OfficialWindowService/README.md) を参照してください。この追加はローカル生成・配備準備までで、新しい窓の公開・定時配信は行っていません。

## 検証

```powershell
python -m unittest discover -s . -p "test_*.py" -v
```

テストは一時ディレクトリ内の合成画像だけを使用します。向きと画素、寸法、metadata除去、hash、公開schema、承認、期間境界、24時間の先読み境界、停止、入力上限、パス境界、既存出力保護を確認します。symlink作成権限がないWindowsでは当該1件だけskipします。

## 公開運用へ進む前に残ること

- 提供元の同意・公開範囲・credit・休止/取り下げ手順を確認し、画像と文章を人が確認すること。
- 審査済み出力を公開する仕組み、HTTPS配信先、catalogとJPEGの整合した更新、生成失敗時の扱い。CLIには配信機能を足していません。
- 定期再生成、48時間のcatalog失効、写真ごとの失効を踏まえた運用頻度。24時間より先の予約写真は次回生成が必要です。
- 停止・取り下げ後の**旧JPEGの物理削除**、CDN/HTTP cache期限と無効化、端末内cacheの期限・削除、保持済みコピーの扱い。catalogから外すことは公開済みファイルを消すことではありません。
- Swift受信側との実ファイル相互運用、実写真の色・向き・表示品質、実際の公開権限・配信状態。このツールの合成テストだけでは確認済みにしません。

## お店・団体のまどを足すとき（2026-12-28）

写真の作り方は上と同じです。まどごとに一度だけ、次の3か所を足します。どれも公開や配布はしません。

1. `Shared/Storage/OfficialWindowStore.swift` の `definitions` に、`host:`（お店か団体か・名前・場所・入口のページ）と `hasPage: true` を付けた定義を足す。入口は `https` だけ。名前と場所は40文字まで。アプリに組み込みなので、足すには新しい版が要る。
2. `docs/w/<まどのID>.html` を足す。`docs/w/black-cats.html` と同じ型で、「アプリで開く」は `nekowidget://public-window?window=<まどのID>`。
3. `SharingService/scripts/invitation-assets.mjs` の `windowPaths` に `/w/<まどのID>` を足す。ここに無いページは公式サイトに配られない。

`https://nekonomado.com/w/<まどのID>` が、お店が自分の SNS に載せるリンクです。サイトの関連づけ（apple-app-site-association）には載せていないので、リンクはいつもページを開き、アプリへはページの「アプリで開く」から入ります。
