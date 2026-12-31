import html.parser
import json
import pathlib
import subprocess
import textwrap
import unittest
import urllib.parse


ROOT = pathlib.Path(__file__).resolve().parents[2]
SITE = ROOT / "docs"
TESTFLIGHT_WORKFLOW = ROOT / ".github" / "workflows" / "testflight.yml"
PHOTO_ALBUM_SERVICE = ROOT / "NekoWidget" / "NekoWidget" / "Services" / "PhotoAlbumService.swift"
SETTINGS_VIEW = ROOT / "NekoWidget" / "NekoWidget" / "Views" / "SettingsView.swift"
INFO_PLIST = ROOT / "NekoWidget" / "NekoWidget" / "Info.plist"
LIKED_PHOTOS_VIEW = ROOT / "NekoWidget" / "NekoWidget" / "Views" / "LikedPhotosView.swift"
LOG_VIEW = ROOT / "NekoWidget" / "NekoWidget" / "Views" / "LogView.swift"
PHOTO_BOOK_EXPORTER = ROOT / "NekoWidget" / "NekoWidget" / "Services" / "PhotoBookPDFExporter.swift"
JSON_EXPORTER = ROOT / "NekoWidget" / "NekoWidget" / "Services" / "JSONExporter.swift"
BASE_PAGES = (
    SITE / "index.html",
    SITE / "privacy" / "index.html",
    SITE / "community" / "index.html",
    SITE / "support" / "index.html",
)
GUIDE_PAGE = SITE / "guide" / "index.html"
GUIDE_PHRASES = (
    "「猫を探す」を押します",
    "毎日新しい1枚に入れ替わります",
    "くもりのまどと「もう一枚」も無料で使えます",
    "家族の手帳を作って、家族で一緒に書く",
    "1つのまどに届けられるのは、1人1日5枚まで",
    "1つのまどにつき新しいものから500枚まで",
    "招待されて入るのは無料です",
    "月額980円です",
    "解約しても、写真・まど・メモは消えません",
)
# Check the current four files unchanged until separately approved #716 adds
# guide. Once present, all generic page checks include it, including full nav.
# The runtime public-1.0 checker always requires all five (never optional).
PAGES = BASE_PAGES + ((GUIDE_PAGE,) if GUIDE_PAGE.is_file() else ())


class PageParser(html.parser.HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.links: list[str] = []
        self.meta: dict[str, str] = {}
        self.text: list[str] = []
        self.h1: list[str] = []
        self.in_h1 = False

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        if tag == "h1":
            self.in_h1 = True
            self.h1.append("")
        if tag == "a":
            href = attributes.get("href")
            if href:
                self.links.append(href)
        if tag == "meta":
            name = attributes.get("name")
            content = attributes.get("content")
            if name and content:
                self.meta[name] = content

    def handle_endtag(self, tag):
        if tag == "h1":
            self.in_h1 = False

    def handle_data(self, data):
        self.text.append(data)
        if self.in_h1:
            self.h1[-1] += data


class PublicPolicySiteTests(unittest.TestCase):
    def test_invitation_deploy_assets_follow_docs(self):
        result = subprocess.run(
            ["node", "--test", str(ROOT / "NekoWidget/SharingService/test/invitation-assets.node-tests.mjs")],
            capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def parsed(self, path: pathlib.Path) -> PageParser:
        parser = PageParser()
        parser.feed(path.read_text(encoding="utf-8"))
        parser.close()
        return parser

    def assert_guide_contract(self, source, content_revision=None):
        parser = PageParser()
        parser.feed(source)
        parser.close()
        text = "".join(parser.text)
        self.assertEqual(parser.h1, ["ねこのまどの使い方"])
        self.assertRegex(parser.meta.get("neko-policy-revision", ""), r"^\d{4}-\d{2}-\d{2}$")
        year, month, day = map(int, (content_revision or parser.meta["neko-policy-revision"]).split("-"))
        self.assertIn(f"最終更新日：{year}年{month}月{day}日", text)
        for phrase in GUIDE_PHRASES:
            self.assertIn(phrase, text)
        for href in parser.links:
            scheme = urllib.parse.urlparse(href).scheme
            if scheme:
                self.assertEqual(scheme, "https")
        for forbidden in ("todo", "tbd", "example.com", "example.invalid", "your-email", "replace-me", "gmail.com"):
            self.assertNotIn(forbidden, source.lower())

    def test_guide_contract_with_fixture_before_separate_publication(self):
        source = ('<meta name="neko-policy-revision" content="2026-11-03">'
                  '<h1>ねこのまどの使い方</h1><p>最終更新日：2026年11月3日</p>'
                  + "".join(f"<p>{phrase}</p>" for phrase in GUIDE_PHRASES)
                  + '<a href="https://nekonomado.com/guide/">使い方</a>')
        self.assert_guide_contract(source)
        for invalid in [*(source.replace(phrase, "") for phrase in GUIDE_PHRASES),
                        source.replace("https://", "http://"), source + "contact@gmail.com",
                        source + "your-email@example.invalid", source.replace("最終更新日：", ""),
                        source.replace("<h1>ねこのまどの使い方</h1>", "<h1>wrong</h1>")]:
            with self.assertRaises(AssertionError):
                self.assert_guide_contract(invalid)

    @unittest.skipUnless(GUIDE_PAGE.is_file(), "guide source awaits separately approved #716; fixture is checked")
    def test_published_guide_source_contract(self):
        self.assert_guide_contract(GUIDE_PAGE.read_text(encoding="utf-8"), content_revision="2026-11-22")

    def test_expected_pages_and_mobile_metadata_exist(self):
        for page in PAGES:
            self.assertTrue(page.is_file(), page)
            source = page.read_text(encoding="utf-8")
            self.assertIn('lang="ja"', source)
            self.assertIn('name="viewport"', source)
            self.assertIn("ねこのまど", source)

    def test_usage_choice_is_separate_from_earlier_versions(self):
        for lang, page, current, legacy in [
            ("ja", SITE / "privacy" / "index.html", (
                "1.0.11以降を新しく入れた場合、「利用統計を送る」は最初からオンです", "「送る」を選ぶまで集計も送信もしません",
                "1.0.7〜1.0.10では、ご自身でオンにするまでオフです", "利用統計を送る",
                "過去7日分", "未送信の統計を削除します", "すでに届いた統計は取り消せません",
                "Metaの広告計測用SDKを組み込んでいません",
            ), ("1.0.6にはこの統計を止める設定はありません", "1.0.4（452）", "この別集計を送りません")),
            ("en", SITE / "en" / "privacy" / "index.html", (
                "If you first installed version 1.0.11 or later", "counts and sends nothing until you choose Send",
                "In versions 1.0.7 to 1.0.10, sharing is off until you turn it on", "Send usage data",
                "past seven days", "deletes unsent reports", "Reports already received cannot be recalled",
                "do not include the Meta advertising SDK",
            ), ("Version 1.0.6 has no in-app switch for this reporting", "build 452", "sends this separate report")),
        ]:
            with self.subTest(lang=lang):
                source = page.read_text(encoding="utf-8")
                intro, choice = source.split('id="usage-choice"')
                choice, earlier = choice.split('id="earlier"')
                self.assertIn('href="#usage-choice"', intro)
                self.assertIn("1.0.7", choice)
                for phrase in current:
                    self.assertIn(phrase, choice)
                for phrase in legacy:
                    self.assertIn(phrase, earlier)
                    self.assertNotIn(phrase, choice)
                self.assertIn("1.0.6", earlier.split('id="meta-sdk"')[1].split("</h3>")[0])

    def test_meta_ad_controls_in_both_languages(self):
        for lang, page, phrases in [
            ("ja", SITE / "privacy" / "index.html", (
                "購入の自動計測を有効にしています", "レシート情報",
                "他のビジネスからのアクティビティ", "許可しない",
                "すべて止まるわけではありません", "Metaへの送信を止める設定はありません",
            )),
            ("en", SITE / "en" / "privacy" / "index.html", (
                "December 31, 2026", "Automatic purchase measurement is on", "App Store receipt",
                "Activity from other businesses", "Choose not to allow",
                "does not stop all data sharing", "no in-app switch to stop sending events to Meta",
            )),
        ]:
            with self.subTest(lang=lang):
                source = page.read_text(encoding="utf-8")
                parsed = self.parsed(page)
                for anchor in ("usage-choice", "earlier", "meta-sdk", "ad-choices"):
                    self.assertEqual(source.count(f'id="{anchor}"'), 1)
                    self.assertIn(f"#{anchor}", parsed.links)
                self.assertLess(source.index('href="#ad-choices"'), source.index("<h2"))
                for help_id in ("568137493302217", "1455040619735222"):
                    self.assertIn(f"https://www.facebook.com/help/{help_id}/", parsed.links)
                for phrase in phrases:
                    self.assertIn(phrase, "".join(parsed.text))

    def test_internal_links_resolve(self):
        # Each tool has its own address, built at packaging from tools/pages.json (invitation-assets.mjs).
        # It has no file here, so a link to it must name a slug that file lists.
        tools = json.loads((SITE / "tools" / "pages.json").read_text(encoding="utf-8"))
        built = {(SITE / "tools" / tool["slug"] / "index.html").resolve() for tool in tools.values()}
        for page in PAGES:
            for href in self.parsed(page).links:
                parsed = urllib.parse.urlparse(href)
                if parsed.scheme or href.startswith("#"):
                    continue
                target = (page.parent / parsed.path).resolve()
                if parsed.path.endswith("/") or target.is_dir():
                    target /= "index.html"
                self.assertTrue(target.is_file() or target in built, f"{page}: {href} -> {target}")

    def test_external_links_are_https(self):
        for page in PAGES:
            for href in self.parsed(page).links:
                parsed = urllib.parse.urlparse(href)
                if parsed.scheme:
                    self.assertEqual(parsed.scheme, "https", f"{page}: {href}")

    def test_every_page_links_to_every_public_policy_page(self):
        expected = {page.resolve() for page in PAGES}
        for page in PAGES:
            linked: set[pathlib.Path] = set()
            for href in self.parsed(page).links:
                parsed = urllib.parse.urlparse(href)
                if parsed.scheme or href.startswith("#"):
                    continue
                target = (page.parent / parsed.path).resolve()
                if parsed.path.endswith("/") or target.is_dir():
                    target /= "index.html"
                linked.add(target)
            self.assertTrue(expected.issubset(linked), f"{page}: missing {expected - linked}")

    def test_service_language_and_time_zone_notice(self):
        page = next(p for p in PAGES if p.parent.name == "privacy")
        html = page.read_text(encoding="utf-8")
        for phrase in ("日本語と英語の両方に対応するバージョンから", "言語とタイムゾーンの使い方", "記入は利用者ごと", "代表写真は手帳ごと", "通報ごと", "メールの言語", "GPSの位置情報は使いません"):
            self.assertIn(phrase, html)

        for phrase in ("日本時間の午前0時に戻ります",
                       "この上限の管理にiPhoneのタイムゾーンを送りません",
                       "通知は日本語で届く場合があります",
                       "言語を選んでも配信は始まりません",
                       "最初に通報したときの言語を引き継ぎます", "期限が切れた端末では再取得できません"):
            self.assertIn(phrase, html)
        for obsolete in ("作成や記入、代表写真の登録時にタイムゾーンを送ります",
                         "変更先のタイムゾーンも保存します",
                         "最長で約37日"):
            self.assertNotIn(obsolete, html)

    def test_policy_revision_is_valid_and_shared(self):
        revisions: dict[pathlib.Path, str] = {}
        for page in PAGES:
            revision = self.parsed(page).meta.get("neko-policy-revision", "")
            self.assertRegex(revision, r"^\d{4}-\d{2}-\d{2}$", page)
            revisions[page] = revision
        self.assertEqual(1, len(set(revisions.values())), revisions)

        year, month, day = (int(part) for part in next(iter(revisions.values())).split("-"))
        visible_revision = f"最終更新日：{year}年{month}月{day}日"
        for page in PAGES[1:]:
            # 11/19: the privacy page describes the family notebook's representative photo.
            pinned = {"privacy": "最終更新日：2026年12月31日", "community": "最終更新日：2026年12月31日", "support": "最終更新日：2026年11月22日", "guide": "最終更新日：2026年11月22日"}
            expected = pinned.get(page.parent.name, visible_revision)
            self.assertIn(expected, "".join(self.parsed(page).text), page)

    def test_private_window_capability_boundary_is_consistent(self):
        required_by_page = (
            (
                'iPhoneの写真から猫の写真を見つけて',
                'アルバムとホーム画面のウィジェットに出すアプリ',
                'お気に入りの1枚は「まど」で、家族や猫友に届けられます',
                '公開フィード、検索、フォロー、匿名の出会いはありません',
                '広告もありません',
                'iPhoneの中だけで扱うもの',
                'まど・家族の手帳・自動保存で扱う情報',
                '保持と削除を説明します',
                '通報とブロック、対応の方針',
            ),
            (
                '1つのまどは6人まで',
                '1つのまどにつき1人1日5枚まで',
                'エンドツーエンド暗号化してから送ります',
                '中身を読む鍵を持ちません',
                '確認用の画像は7日で消えます',
                '問題なし・解除と決めたものは決定から1年で消します',
                'Appleが無効と返したときに削除対象',
                '購読の終わりから12か月',
                '知らせが届いてから少なくとも30日は待ちます',
            ),
            (
                '1つのまどは6人まで',
                '入れるのは招待された人だけ',
                '届け先が、意図した名前のまどであることを確認する',
                '運営者だけが開ける鍵で暗号化して送ります',
                '受付番号が出る',
                'その相手からの新しい写真を止められます',
                '確認用の画像は7日で消し',
                '停止が続いている間は残し、問題なし・解除と決めたものは決定から1年で消します',
            ),
            (
                '変わらないときは、ウィジェットを編集して「ねこのまど」の設定を確かめ',
                'まどを作った人がPlusを使っている必要があります',
                '招待された人は無料',
                '1人1日5枚まで',
                '1つのまどにつき新しいものから500枚まで',
                '写真アプリに保存してください',
                'それまでの記録は消えません',
                '鍵はiPhoneごとに作る',
                '緊急通報先ではありません',
            ),
        )
        legacy_family_copy = (
            "家族のまど",
            "家族共有",
            "招待した家族",
            "家族間",
            "少人数の家族",
            "写真は家族へ",
        )
        for page, required in zip(BASE_PAGES, required_by_page, strict=True):
            text = "".join(self.parsed(page).text)
            for phrase in required:
                self.assertIn(phrase, text, page)
            for phrase in legacy_family_copy:
                self.assertNotIn(phrase, text, page)

        privacy = "".join(self.parsed(PAGES[1]).text)
        self.assertIn("写真・ひとこと・まどの名前・表示名は、まどの鍵でエンドツーエンド暗号化してから送ります", privacy)
        self.assertNotIn("写真共有が有効な現行版では", privacy)
        # The app no longer writes a 「うちの子」 album (10/31); the page must not promise one.
        self.assertNotIn("「うちの子」アルバム", privacy)

    def test_received_memory_import_is_explicit_and_permanent(self):
        required_by_page = (
            (
                '長辺2,048px以下のJPEG',
                '位置情報などの元情報は除きます',
                '受け取ったiPhoneの中に、1つのまどにつき新しいものから500枚まで残ります',
                'すでに相手のiPhoneに届いた写真',
                '相手が写真アプリに保存した写真',
                '本サービスから消せません',
                '「写真を書き出す」を明示的に選んだ場合だけ',
                '位置情報、撮影日時、元のファイル名、EXIFなどの元情報を除いて',
                'iOSの共有シートへ渡します',
                'アプリ自身が管理する書き出し用の一時ファイルは作りません',
                '開発者のサーバーへ自動送信せず',
                '共有先は利用者が選び',
                'そのサービスとポリシーが適用されます',
                'iOSまたは共有先が処理のためにデータのコピーを作成・保持する場合があります',
                'まどを抜けたとき・まどを閉じたとき',
                '新しい写真は届かなくなり、サーバーから新しく受け取る権限も止まります',
                'すでにあなたのiPhoneに届いた写真は「前のまど」として残ります',
            ),
            (
                '1つのまどにつき新しいものから500枚まで',
                'そのiPhoneの中に残ります',
                '残したい写真は、写真アプリに保存してください',
                '招待された人は無料',
                '1つのまどに届けられるのは、1人1日5枚まで',
                '通知を許可していれば',
                '届いたときに知らせます',
                'それまでの記録は消えません',
                '自分の記録と、メモやツールに足した写真が自動保存から戻ります（写真アプリの写真は含みません）',
                'もう一度招待を受けて参加してください',
                '鍵はiPhoneごとに作る',
                '解約しても、写真・まど・メモは消えません',
                '通報とブロックができます',
                'ブロックすると、その相手からの写真は届かなくなります',
                '通報すると通報番号が出る',
                '写真や個人の情報は、公開の場所に書かないでください',
            ),
        )
        for page, required in zip((PAGES[1], PAGES[3]), required_by_page, strict=True):
            text = "".join(self.parsed(page).text)
            for phrase in required:
                self.assertIn(phrase, text, f"{page}: {phrase}")
            self.assertNotIn("memory mark", text, page)
            self.assertNotIn("無料・期限付き", text, page)
            self.assertNotIn("まど内履歴", text, page)
            # The local store keeps 500 per window with no time limit (1102a).
            self.assertNotIn("90日", text, page)
            self.assertNotIn("見る権限も止まります", text, page)

    def test_release_safety_facts_are_present(self):
        privacy = "".join(self.parsed(PAGES[1]).text)
        community = "".join(self.parsed(PAGES[2]).text)
        support = "".join(self.parsed(PAGES[3]).text)
        overview = "".join(self.parsed(PAGES[0]).text)
        for phrase in ("通報時の例外", "通報、ブロック"):
            self.assertNotIn(phrase, overview)
        for phrase in (
            "エンドツーエンド暗号化",
            "確認用の画像は7日で消えます",
            "対応の記録は、停止が続いている間は残し、問題なし・解除と決めたものは決定から1年で消します",
            "受領確認から7日後と送信から30日後のうち、早い方まで",
            "あなたが通報したときの確認用の画像、あなたが「写真を書き出す」で共有先に渡したもの",
            "受け取れるのは、送信から最長30日",
            "中継用のコピーは削除対象",
            "1つのまどにつき新しいものから500枚まで残ります",
            "通知用デバイストークン",
            "Appleが無効と返したときに削除対象",
            "Apple Push Notification service（APNs）",
            "まどと写真の不透明な識別子",
            "写真そのもの、まど名、相手名、撮影日時、取得URL、暗号鍵を含めません",
            "写真を含まないサーバー側記録",
            "生成AIの学習に利用しません",
            "お気に入りや届いた写真で「写真を書き出す」を明示的に選んだ場合だけ",
            "長辺2,048px以下のJPEG",
            "アプリ自身が管理する書き出し用の一時ファイルは作りません",
            "iOSまたは共有先が処理のためにデータのコピーを作成・保持する場合があります",
        ):
            self.assertIn(phrase, privacy)
        self.assertNotIn("一般的な通知文だけを送ります", privacy)
        self.assertNotIn("写真ID、取得URL", privacy)
        for phrase in (
            '確認用の画像は7日で消し',
            '停止が続いている間は残し、問題なし・解除と決めたものは決定から1年で消します',
            '○○さんをブロック',
            '運営者だけが開ける鍵で暗号化して送ります',
            '48時間以内',
            '通報されていない通常の写真を、運営者が復号して中身を見ることはありません',
        ):
            self.assertIn(phrase, community)
        self.assertNotIn("7日の期限を超えて保持しません", community)
        # 12/31: the page also covers みんなに公開するまど (1.0.12), so it no longer
        # says there is no public place, and it promises no response time for it.
        self.assertNotIn("公開フィード", community)
        public_rules = community.partition("対応方針")[2].partition("みんなに公開するまど")[2].partition("お問い合わせ")[0]
        for phrase in ("運営者が、まどの名前・紹介のひとこと・入れてもらったリンクを見て確かめます",
                       "そのまどのページと配信を自動で止めます", "止めること、消すことがあります"):
            self.assertIn(phrase, public_rules)
        self.assertNotIn("時間以内", public_rules)
        for phrase in ("リンクを知っている人はだれでも見られ、運営者も見られます", "「このまどについて」", "「このまどを通報」",
                       "「受け取りをやめる」", "「出した写真を取り消す」", "support@nekonomado.com"):
            self.assertIn(phrase, community)
        english_community = (SITE / "en" / "community" / "index.html").read_text(encoding="utf-8")
        self.assertNotIn("invitation-only space for cat photos. These rules", english_community)
        for phrase in ("Anyone who has the link can see them, and so can the operator", "About this window", "Report this window",
                       "Stop receiving photos", "Take back a photo", "The operator may pause or remove a window",
                       "support@nekonomado.com"):
            self.assertIn(phrase, english_community)
        for word in ("無料", "有料", "円"):
            self.assertNotIn(word, community)
        for word in ("free", "paid", "Plus</a> to"):
            self.assertNotIn(word, english_community.partition("<main")[2].partition("</main>")[0])
        for phrase in (
            'support@nekonomado.com',
            '1つのまどにつき新しいものから500枚まで',
            '「わたしのPlusで再開する」を押すか、だれかがPlusを始めると戻ります',
            '確かめられると自動で戻ります',
            '通報とブロックができます',
            'ブロックすると、その相手からの写真は届かなくなります',
            '通報すると通報番号が出る',
            '緊急通報先ではありません',
            '1人1日5枚まで',
            '切り替わる時刻はiOSが決める',
            '写真アプリに保存してください',
            '写真、招待リンク、他の人の名前やメールアドレスは送らないでください',
        ):
            self.assertIn(phrase, support)

    def test_no_placeholder_or_personal_email_is_published(self):
        sources = "\n".join(page.read_text(encoding="utf-8") for page in PAGES)
        lowered = sources.lower()
        for forbidden in (
            "todo",
            "tbd",
            "example.com",
            "example.invalid",
            "your-email",
            "replace-me",
            "gmail.com",
        ):
            self.assertNotIn(forbidden, lowered)

    def test_optional_paper_book_survey_disclosure(self):
        privacy = (SITE / "privacy" / "index.html").read_text(encoding="utf-8")
        section = privacy.partition('<h3 id="paper-book">')[2].split("<h", 1)[0]
        self.assertIn("任意のアンケート", section)
        self.assertIn("iPhoneの地域設定が日本の場合だけ", section)
        self.assertIn("地域設定は回答に含めません", section)
        self.assertIn("ランダムな番号", section)
        self.assertIn("写真、猫の名前、アカウント情報は送りません", section)
        self.assertIn("受付から7日と23時間", section)

    def test_deletion_name_and_owner_proof_match_the_app(self):
        # 11/16: the policy names the deletion the way 設定 shows it, and the
        # LP does not ask to turn the sensitive-content warning on (11/6).
        privacy = (SITE / "privacy" / "index.html").read_text(encoding="utf-8")
        settings = SETTINGS_VIEW.read_text(encoding="utf-8")
        name = "まどと家族の手帳のデータを消す"
        self.assertIn(f'Label("{name}"', settings)
        self.assertNotIn("まどの利用者IDを削除", privacy)
        self.assertGreaterEqual(privacy.count(f"「{name}」"), 3)
        self.assertIn("<h3>まどの管理者の証明</h3>", privacy)
        self.assertIn("写真、まどの名前、表示名は入りません。", privacy)
        # 11/16: matches 0081 (person / space / owner ids, owner key,
        # signature, environment) and the backfill when the app opens.
        self.assertIn("すでに参加しているまどがあるときはアプリを開いたときに", privacy)
        self.assertIn("まど・あなた・作った人の識別子", privacy)
        self.assertIn("本番用かどうかの区分", privacy)
        self.assertNotIn("まどを作ったときと入ったときに", privacy)
        # 12/30: the owner proof still does not travel by iCloud Keychain. The
        # key of a みんなに公開するまど does (PublicWindowOwnerStore), and the
        # policy says so in its own section only.
        proof = privacy.partition("<h3>まどの管理者の証明</h3>")[2].split("<h2", 1)[0]
        self.assertNotIn("iCloudキーチェーン", proof)
        public = privacy.partition('<h2 id="public-windows">')[2].split("<h2", 1)[0]
        self.assertEqual(privacy.count("iCloudキーチェーン"), public.count("iCloudキーチェーン"))
        for phrase in ("エンドツーエンド暗号化をしません", "リンクを知っている人はだれでも見られ", "運営者も見られます",
                       "新しいものから30枚まで", "50人まで", "1日3枚まで", "サーバーに残すのは鍵のハッシュだけです"):
            self.assertIn(phrase, public)
        english = (SITE / "en" / "privacy" / "index.html").read_text(encoding="utf-8")
        english_public = english.partition('<h2 id="public-windows">')[2].split("<h2", 1)[0]
        for phrase in ("not end-to-end encrypted", "Anyone who has the link can see them", "newest 30 photos",
                       "Up to 50 people", "three photos a day", "keeps only a hash"):
            self.assertIn(phrase, english_public)
        lp = ROOT / "lp" / "index.html"
        if lp.is_file():
            landing = lp.read_text(encoding="utf-8")
            self.assertNotIn("「センシティブな内容の警告」をオンにしてください", landing)
            self.assertIn("センシティブな写真は届けず、表示もしません。", landing)

    def test_photo_album_disclosure_stays_aligned_with_implementation(self):
        service = PHOTO_ALBUM_SERVICE.read_text(encoding="utf-8")
        info = INFO_PLIST.read_text(encoding="utf-8")
        for phrase in (
            "PHAssetCollectionChangeRequest.creationRequestForAssetCollection",
            "request.addAssets(desiredAssets)",
            "request.addAssets(additions)",
            "request.removeAssets(removals)",
        ):
            self.assertIn(phrase, service)
        self.assertIn("PHAssetCreationRequest.forAsset()", service)
        self.assertIn("request.addResource", service)
        # The album's Settings screen was removed (10/31); the app no longer
        # carries this sentence. The public privacy page still describes the
        # album and is updated separately with the owner's approval.
        self.assertIn("NSPhotoLibraryAddUsageDescription", info)
        self.assertIn("届いた写真で「自分のお気に入りに追加」を選んだとき", info)
        self.assertIn("写真を自動で追加することはありません", info)
        # 11/12: the app writes no album to Photos, so the add purpose names none.
        add_text = info.split("<key>NSPhotoLibraryAddUsageDescription</key>", 1)[1].split("</string>", 1)[0]
        for term in ("うちの子", "アルバム", "写真ライブラリ"):
            self.assertNotIn(term, add_text)

    def test_explicit_export_disclosure_stays_aligned_with_implementation(self):
        liked_photos = LIKED_PHOTOS_VIEW.read_text(encoding="utf-8")
        settings = SETTINGS_VIEW.read_text(encoding="utf-8")
        log_view = LOG_VIEW.read_text(encoding="utf-8")
        photo_book = PHOTO_BOOK_EXPORTER.read_text(encoding="utf-8")
        json_exporter = JSON_EXPORTER.read_text(encoding="utf-8")
        memory_jpeg_exporter = photo_book.split("enum PhotoBookPDFExportError", 1)[0]
        self.assertIn("explicitly selected", photo_book)
        self.assertIn("image.draw", photo_book)
        self.assertIn(
            "uniqueSelection.count == selectedIdentifiers.count",
            photo_book,
        )
        for phrase in (
            "struct MemoryPhotoJPEGExporter",
            "MemoryPhotoExportPolicy.selection",
            "WidgetSourceImageNormalizer.normalizedUIImage",
            "MomentCanonicalPreviewBuilder.build(image: normalized)",
            "options.version = .current",
            "options.resizeMode = .exact",
            "options.deliveryMode = .highQualityFormat",
            "options.isNetworkAccessAllowed = true",
            "jpeg: preview.jpeg",
        ):
            self.assertIn(phrase, memory_jpeg_exporter)
        self.assertNotIn("PHAssetResource", memory_jpeg_exporter)
        self.assertNotIn("temporaryDirectory", memory_jpeg_exporter)
        self.assertIn("UIActivityViewController", liked_photos)
        for phrase in (
            'Label("写真を書き出す", systemImage: "square.and.arrow.up")',
            "NSItemProvider()",
            'itemProvider.suggestedName = "neko-memory.jpg"',
            "UTType.jpeg.identifier",
            "UIActivityItemsConfiguration(itemProviders: [itemProvider])",
            "UIActivityViewController(activityItemsConfiguration: configuration)",
        ):
            self.assertIn(phrase, liked_photos)
        self.assertIn("検証データをJSONで書き出す", settings)
        self.assertIn("UIActivityViewController", settings)
        self.assertIn("Diagnostic log export failed", log_view)
        self.assertIn("UIActivityViewController", log_view)
        self.assertIn("container.encode(snapshot.assets", json_exporter)
        self.assertIn("albumLocalIdentifier", json_exporter)

    def test_testflight_checks_the_exact_policy_profile_before_signing(self):
        workflow = TESTFLIGHT_WORKFLOW.read_text(encoding="utf-8")
        selector_name = "- name: Select fail-closed release mode"
        setup_name = "- name: Set up Node.js for public policy gate"
        gate_name = "- name: Validate public policy for selected release mode"
        signing_name = "- name: Install distribution certificate and provisioning profiles"
        self.assertLess(workflow.index(setup_name), workflow.index(selector_name))
        self.assertLess(workflow.index(selector_name), workflow.index(gate_name))
        self.assertLess(workflow.index(gate_name), workflow.index(signing_name))

        selector = workflow.split(selector_name, 1)[1].split("\n      - name:", 1)[0]
        self.assertIn('echo "Unknown release_mode: $SELECTED_RELEASE_MODE"', selector)
        self.assertIn("exit 1", selector)

        setup = workflow.split(setup_name, 1)[1].split("\n      - name:", 1)[0]
        self.assertIn(
            "actions/setup-node@a0853c24544627f65ddf259abe73b1d18a591444",
            setup,
        )
        self.assertIn('node-version: "22"', setup)

        gate = workflow.split(gate_name, 1)[1].split("\n      - name:", 1)[0]
        self.assertEqual(gate.count('policy_revision="2026-11-09"'), 2)
        self.assertNotIn("2026-08-", gate)
        disabled = gate.split("disabled)", 1)[1].split(";;", 1)[0]
        self.assertIn("Local-only public policy retired; disabled release is unavailable.", disabled)
        self.assertIn("exit 1", disabled)
        self.assertNotIn("policy_site_base=", disabled)
        media = gate.split("media-staging)", 1)[1].split(";;", 1)[0]
        self.assertIn('policy_revision="2026-11-09"', media)
        self.assertIn('policy_profile="public-1.0"', media)
        self.assertIn(
            'policy_site_base="https://nekonomado.com/"',
            media,
        )
        skipped = gate.split("review-preview|pairing-only)", 1)[1].split(";;", 1)[0]
        self.assertIn(
            "SKIP public policy gate: release_mode=$SELECTED_RELEASE_MODE does not use a public policy profile.",
            skipped,
        )
        self.assertIn("exit 0", skipped)
        for fragment in (
            'node "$PROJECT_DIRECTORY/SharingService/scripts/check-public-policy-site.mjs"',
            '--profile "$policy_profile"',
            '--site-base "$policy_site_base"',
            '--expected-revision "$policy_revision"',
        ):
            with self.subTest(fragment=fragment):
                self.assertIn(fragment, gate)
        for forbidden in ("wrangler", "emergency-off", "curl -x", "cloudflare"):
            with self.subTest(forbidden=forbidden):
                self.assertNotIn(forbidden, gate.lower())

        shell_source = (
            textwrap.dedent(gate.split("run: |", 1)[1]).lstrip().replace("\r", "")
        )
        syntax = subprocess.run(
            ["bash", "-n"],
            input=shell_source.encode("utf-8"),
            capture_output=True,
            check=False,
        )
        self.assertEqual(
            syntax.returncode,
            0,
            syntax.stderr.decode("utf-8", errors="replace"),
        )


if __name__ == "__main__":
    unittest.main()
