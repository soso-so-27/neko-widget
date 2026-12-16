# ねこのまど 1.0.5（458）審査用

## このバージョンの最新情報

- 月ごと、年ごとのアルバムで、写真を選び直したり、順番を入れ替えたりできるようになりました。
- 編集した一冊を表紙から最後のページまでPDFにして、保存・共有できます。
- 写真が1枚の月にも、日付を添えた一枚が届きます。
- アルバムをめくったときに表紙に戻ることや、下のタブが隠れることがある問題を改善しました。

## 審査メモの追記

Version 1.0.5 adds on-device editing and PDF export of monthly and yearly albums. The optional paper book survey is available in the export menu of a full yearly book with at least nine different photos. The price shown is hypothetical. No product is ordered, no payment is taken and no external purchase link is provided. Only after explicit confirmation are the selected option and a random retry token sent for anonymous counting. The survey does not transmit photos, names or account information.

## 確認事項

- 457と同じアプリのソース（747fabe）から審査用に署名。457は内部テスト専用。公開方法は手動を指定する。
- 457の実機で年の本の表紙を確認。紙の本のアンケートは「同じ回答を再送する」から受付完了と本番集計への反映を確認した。
- 同名の猫の診察メモを切り替えても、別の猫の記録・体重・選択候補は混ざらない。切り替え後の「なし」の読み取りは自動検査では失敗。実機のVoiceOverは未確認。
- 通常のUI検査では模擬写真を読み込めず、写真の確認中の文言の検査に失敗。停止の応答後に追加・送信ボタンが消えることは確認した。まどの画面撮影用検査2件も未通過。
- 読み込める合成写真を使った専用検査では、まどが停止すると送信できなくなることを確認。9件中7件が通過し、残り2件は診断ブランチの個別検査で通過。停止後に残った宛先だけを選べること、システムの写真一覧から確認画面に進めることを確認した。最初の失敗の原因は未確定。
- 2026年12月17日、公式サイトの[プライバシーポリシー](https://nekonomado.com/privacy/#paper-book)に、回答の任意性、送信項目、集計と重複防止用の値の保持期間を追記。公開中のHTMLと原稿の一致を確認した。
