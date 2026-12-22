# 本番保存受付の自動更新（OFFで準備）

このWorkerは非公開・cronなし・INTAKE_RENEWAL_ENABLED=NO。0050は制御行を1件追加するだけで、既存受付・上限・カウンターを変更しない。AWS/Cloudflareの資格が未設定なら費用は取得できず、更新もしない。

## 本番有効化前に必要なこと

- 専用AWS IAM主体にproduction-cost-reader-policy.jsonだけを付ける。Cost Explorerはresource指定に対応しないためResourceは`*`だが、ActionはGetCostAndUsageのみ。console、S3、KMS、D1の管理権限を付けない。Workerへroot/CLI資格をコピーしない。
- 対象Cloudflare accountだけの請求読取資格を用意し、billable-usageの実応答でBillingAccountId/通貨/周期/欠落を確かめる。現在のWrangler OAuthは403。ブラウザーへログイン済みであることとAPIの請求読取権限は別。
- COST_AWS_ACCESS_KEY_ID / COST_AWS_SECRET_ACCESS_KEY / COST_CLOUDFLARE_TOKENはsecretで投入。providerの実応答、請求周期の最初の1日、初回30日履歴不足、未知のサービス/訂正/empty時の閉鎖を確認する。現時点の実provider試験は未完了。
- 初期枠は100人、登録10/日、新規保存試行200/日・6200/月・3.1GB/月、mutation600/日・18600/月・6.2GB/月を提案。100人×1日1写真＋1メモ、1操作最大3 PUT、平均写真1MBの仮定。初回1GB×100人の一括投入枠ではない。実際の内部呼出/平均bytesを測り直し、上限拡大が必要なら別判断。既存の0枠はこの準備で変更しない。
- 1102cの警戒5000円・停止10000円・保全3000円を保持。forecastはmax(100人モデルの5610円、AWS/Cloudflare全accountの31日換算＋Workers/Apple/domain/CEの費用)に保全3000円を加える。通貨は見積りの160円/USD、実測系には税係数1.1。初期モデルの予測は8610円。警戒メールは実測換算5000円以上で送る。保全費用は請求上限の保証ではなく、月額予測の外へ除外しないための枠。
- 成功してもDBの既存上限がコードの固定値と一致し、更新許可の期限内でなければ開かない。公開の保存/課金gateは別承認。試験のためにYESへ変えない。
- 許可の期限は運営判断で明示する（無期限なし）。有効期限は8時間、取得は6時間ごと。cron `0 */6 * * *` の有効化と月額増加は別承認。作成時のcronは空。

## 取得回数と費用

1つの6時間枠で費用を取得するWorkerは1つ。通信失敗・応答なし・HTTP 408/5xx・タイムアウトだけ、取得先ごとに0.5秒、1.5秒後に最大2回やり直す。1回の取得は最大5秒。AWS最大4回とCloudflare最大3回に待ち時間4秒を足すと39秒で、60秒の処理権のうち署名・判定・D1書き込み等に21秒残る。AWSは最大2ページで再試行2回を共有する。1日4枠で最大16リクエスト、税別0.16 USD。31日分の予測には最大4.96 USDを加える。Cloudflareだけが失敗したときにAWSを取り直さない。

Cost Explorerは少なくとも24時間ごとの更新で、リアルタイムの請求上限にはならない。全account利用を含めるため他用途の費用によって早く閉じることもある。無料枠やcreditを推定控除しない。Cloudflare usage APIは従量のみなので、固定契約を別加算する。データが48時間より古い、欠落・通貨/account違い、将来時刻、二重明細は閉鎖側とする。本番APIの形は資格を接続後に実観測が必要。

## Cloudflare の請求期間が切り替わる日の判定

日次明細がまだ1日分そろわない間は、判定開始時と終了時に有効な受付だけを継続できる。上限は通常の8時間と、対象の契約ごとの請求期間開始から24時間のうち最も早い時刻。再試行で起点をずらさない。停止中や期限切れの受付は、通常の明細がそろうまで再開しない。

- 新期間の行がないときは、直前の期間を開始から末尾まで連続して確認する。最終日が未反映の場合は、アカウント全体の最新時刻がちょうど切り替えの1日前で、その時刻まで連続している場合だけ認める。
- 新期間の一部があるときは、前期間の末尾と新期間の先頭の一致、継続する費目、重複、期間内の欠落を検査する。新しい費用はすぐに月換算し、契約ごとに前期間との高い方を採る。暫定期間中の予測額は直前の承認額を下回らない。AWS費用、受付上限、停止額は通常と同じ条件で毎回検査する。
- 履歴の `billing_rollover` は暫定継続、`rollover_continuation_denied` は有効な承認または継続可能時間の不足を表す。新期間の開始から24時間を過ぎても明細が不足していれば通常の拒否となる。受付や期限を手動で書き換えない。

## 停止と競合

管理者停止は、同一D1 batchでpa_intake_renewal.enabled=0・generationを増分し、pa_intake_control.enabled=0・valid_until=reviewed_atにする。新しいWorker/受付のglobal gateを閉じる操作も独立して可能。古いclaimはgenerationの比較で再開できない。

取得中と、一時的な取得失敗を再試行しても回復しなかったときは、直前の有効な承認だけを期限まで使う。失敗で期限を延長しない。03時承認・09時取得失敗なら11時の期限から保存は停止し、15時の成功で再開する。明細拒否・予測額超過・資格拒否はすぐに閉じる。承認と上限と世代を同じD1トランザクションで照合し、処理中の新しい保存が消費したカウンターは引き継ぐ。0054は各枠の結果・取得先・段階・分類・HTTP状態・予測額を60枠分記録する。取得に失敗して前回の承認が有効な間はメールを送らない。

Sources: https://aws.amazon.com/aws-cost-management/aws-cost-explorer/pricing/ ; https://aws.amazon.com/aws-cost-management/aws-cost-explorer/ ; https://developers.cloudflare.com/api/resources/billing/subresources/usage/methods/paygo/
## Stage 6 operator notification boundary (1102zq)

Warning uses measured AWS/Cloudflare 31-day usage plus fixed costs. It excludes future cost-API polling, the model floor and preservation reserve. Stop forecasting still includes all three. The notification sender reuses the report mail binding and fixed templates; recipients and sender addresses must be Worker secrets, with the private binding restricted to the approved mailbox/sender. No separate provider API key is needed for the native binding.

Migration 0051 adds only notification state. A state transition emits a fixed structured log and, when mail is explicitly enabled, a fixed message. Concurrent claims suppress duplicates. Failed or uncertain delivery retries no sooner than six hours; provider acknowledgement is not proof of inbox delivery. Logs never contain provider diagnostics, mailbox, photo, report identifier or credentials. Rejected credentials (401/403) are distinct from unavailable cost evidence. Expired authorization can be observed without collecting costs. An in-progress collection is not a closure alert.

The production renewal gate, mail gate and cron remain OFF. The scheduled path observes status after a permitted renewal invocation; it is not an independent watchdog while cron is OFF, and cannot report a scheduler/platform outage by itself. Enabling production gates/cron and registering the production operator are separate owner steps. Do not copy staging operator keys or registered credentials. A production read/decision test requires the production origin, Access audience and per-action WebAuthn verification.
