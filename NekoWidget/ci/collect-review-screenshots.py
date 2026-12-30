#!/usr/bin/env python3
"""Turn ReviewScreenshotUITests attachments into named PNGs and an index.

Usage:
  collect-review-screenshots.py collect --set light --output DIR BUNDLE.xcresult [...]
  collect-review-screenshots.py index DIR

`collect` exports the attachments of each result bundle (later bundles win,
so a retried test replaces the first try), copies every
`review-shot__<name>__end` to `<set>/<name>.png`, the screen at a miss to
`<set>/missing/<name>.png`, and writes `index-<set>.txt`. Every expected
name that has no capture is listed as MISSING with its reason.
`index` joins the per-set parts into `index.txt` and removes the parts.
Nothing else from the runner (logs, hierarchies, result bundles) is copied.
"""

from __future__ import annotations

import argparse
import os
import json
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

# この子 under stress (test14CatHomeStress): light, dark and se alike.
STRESS_SCREENS = (
    "40_home_name_1", "40_home_name_2", "40_home_name_4", "40_home_name_6",
    "40_home_name_9", "40_home_name_14", "40_home_name_30", "41_home_menu_open",
    "41b_home_add_page", "42_home_cats_1", "42_home_cats_3", "42_home_cats_8",
    "43_home_photo_bright", "43_home_photo_dark", "43_home_photo_face_low", "43_home_photo_portrait_small",
    "44_home_rows_none", "44_home_rows_all", "44_home_rows_long_values", "44_home_searching",
    "44_home_departed", "45_home_text_xl", "45_home_text_ax3", "46_home_mid_swipe",
)
# この子 and the family notebook (test15FamilyNotebookLink), light and dark.
FAMILY_LINK_SCREENS = (
    "47_home_family_link_question", "47b_home_family_cat_no_photo", "47c_home_add_from_family",
    "48a_cat_menu_reorder", "48_cat_order_mixed", "48b_family_link_confirm", "48c_home_family_farewell",
    "48d_home_family_photo", "48e_family_photo_menu", "48f_family_photo_report", "48g_family_photo_hide",
    "48h_family_photo_unhide",
)
# 機種変更の画面 on sample states (test17RecoveryScreens): light and dark.
RECOVERY_SCREENS = (
    "92_recovery_gallery", "92b_recovery_checking", "92c_recovery_unavailable", "92d_recovery_found",
    "92e_recovery_waiting", "92f_recovery_no_provider", "92g_recovery_fresh_name", "92h_recovery_needs_original",
    "92i_recovery_device_limit", "92j_recovery_device_remove", "92k_recovery_revoked", "92l_recovery_choose",
    "92m_recovery_choose_confirm", "92n_recovery_windows", "92o_recovery_keys_waiting",
    "93_recovery_found_ax5", "93b_recovery_waiting_ax5", "93c_recovery_no_provider_ax5",
    "93d_recovery_needs_original_ax5", "93e_recovery_device_limit_ax5", "93f_recovery_choose_ax5",
)
# 家族の手帳の「通報への返答」 on sample answers (test20FamilyReportReplies): light and dark.
FAMILY_REPORT_SCREENS = ("92p_family_report_replies",)
# まどの中 (test22MadoScreens): hearts, ひとこと and 「メンバー」 on the screen
# fixture; light and dark.
MADO_SCREENS = (
    "50_mado_feed_hearts_top", "50b_mado_feed_hearts_scrolled", "50c_mado_feed_hearts_end",
    "51_mado_photo_hearts_one", "51e_mado_photo_menu_other", "51f_mado_photo_report", "51b_mado_photo_hearts_mine", "51c_mado_photo_hearts_own_two",
    "51d_mado_photo_hearts_own_one", "52_mado_members_pending", "52b_mado_member_menu",
    "52c_mado_members_bottom", "53_mado_members_admitted",
)
# 設定とその下の画面 (test21SettingsTree): each at the standard text size and,
# as `<name>_ax5`, at the largest accessibility size; light and dark.
SETTINGS_TREE_BASES = (
    "60_settings_top", "60_settings_page2", "60_settings_page3",
    "60_settings_bottom", "61_settings_save_row_page", "62_settings_photos",
    "62b_settings_photos_bottom", "62c_settings_photo_source", "62d_settings_excluded_photos",
    "64_settings_widget_guide", "65_settings_blocked_people", "63_settings_appearance_menu",
    "66_family_notebook_top", "66b_family_notebook_bottom", "66c_family_report_replies",
    "67_plus_free_top", "67b_plus_free_bottom", "68_plus_member_top",
    "68b_plus_member_bottom", "70_autosave_off", "70b_autosave_off_bottom",
    "71_autosave_saved", "71b_autosave_saved_bottom", "71c_autosave_account",
    "71d_autosave_pause_confirm", "72_autosave_session_expired", "73_autosave_account_deletion",
    "73b_autosave_account_deletion_confirm",
)
SETTINGS_TREE_SCREENS = tuple(name + suffix for name in SETTINGS_TREE_BASES for suffix in ("", "_ax5"))
# 自動保存 until saving starts, and Plus when the purchase cannot be confirmed (test23AutoSaveFlow, 11/24).
AUTOSAVE_FLOW_SCREENS = (
    "80_autosave_p01", "81_autosave_signed_out_no_plus", "82_autosave_signed_out_plus",
    "83_autosave_link_conflict", "84_autosave_needs_plus", "84b_autosave_after_purchase",
    "85_settings_plus_unknown", "86_plus_offer_unknown", "87_plus_offer_store_transaction",
)
# 設定's Plus section in each state (test24SettingsPlusSection, 11/25).
SETTINGS_PLUS_SCREENS = (
    "88a_settings_plus_unknown", "88b_settings_plus_member", "88c_settings_plus_not_member",
    "88d_settings_plus_checking",
)
# The App Store's in-app purchase review screenshot (test25PlusPurchaseReview, 11/25).
IAP_REVIEW_SCREENS = ("89_iap_review",)
# The まど send confirmation while 「届けています…」 (test26WindowSendWhileSending, 11/25).
WINDOW_SENDING_SCREENS = ("90_window_send_sending",)
# Moments between an action and its result (test27-30 InBetween..., 11/26):
# the keyboard up, typing, right after 保存・届ける・購入, and loading.
IN_BETWEEN_SCREENS = (
    "95a_memo_keyboard_up",
    "95b_memo_typing",
    "95c_memo_long_text",
    "95d_memo_just_saved",
    "95e_memo_saved_1s",
    "95f_name_keyboard_up",
    "95g_name_typed",
    "95h_name_long",
    "95i_name_just_saved",
    "95j_name_saved_1s",
    "95k_add_cat_keyboard_up",
    "95l_add_cat_typed",
    "95m_add_cat_just_added",
    "95n_add_cat_added_1s",
    "95o_vet_keyboard_up",
    "95p_vet_typed",
    "95q_vet_just_back",
    "95r_vet_back_1s",
    "96a_mado_list_just_opened",
    "96b_mado_feed_just_opened",
    "96c_mado_feed_1s",
    "96d_send_caption_keyboard_up",
    "96e_send_caption_typed",
    "96f_send_just_tapped",
    "96g_send_1s",
    "96h_send_3s",
    "96i_report_reason_chosen",
    "96j_report_just_sent",
    "96k_report_sent_1s",
    "97a_notebook_item_keyboard_up",
    "97b_notebook_item_typed",
    "97c_notebook_item_just_back",
    "97d_notebook_item_back_1s",
    "97e_family_report_reason_chosen",
    "97f_family_report_just_sent",
    "97g_family_report_sent_1s",
    "98a_plus_just_tapped",
    "98b_plus_1s",
    "98c_plus_waiting_1s",
    "98d_autosave_just_started",
    "98e_autosave_1s",
    "98f_autosave_3s",
    "98g_appearance_just_changed",
    "98h_appearance_1s",
    "98i_launch_first_frame",
    "98j_launch_1s",
    "98k_scan_first_frame",
    "98l_scan_1s",
    "98m_scan_3s",
)
# Empty-window card configurations. The SE also exercises dark appearance on the same device.
ENTRY_CARDS = ("entry_photo", "entry_plain", "entry_photo_ax5", "entry_plain_ax5")
ENTRY_SCREENS = ENTRY_CARDS + ("entry_create_member", "entry_create_free", "entry_plus", "entry_plus_ax5")
SE_DARK_ENTRY_CARDS = tuple(name + "_dark" for name in ENTRY_CARDS)
REMOVAL_SCREENS = ("vaccine_proof_full", "vaccine_proof_menu", "detached_vaccine_full",
                   "detached_vaccine_menu", "detached_vet_full", "detached_vet_menu")

# Every screen ReviewScreenshotUITests captures, in review order.
FULL_SCREENS = (
    "01_photos_top", "01_photos_scrolled", "02_photo_detail", "03_memo_editor",
    "04_windows_list", "05_window_feed_top", "05_window_feed_bottom", "06_window_send",
    "07_album_shelf_plus", "07b_album_closed_month", "08_album_nonmember", "08b_album_nonmember_work_gate", "09_album_work_open",
    "07c_album_scrolled", "09b_album_print", "09b2_album_month_cover", "09c_album_month_print", "09d_album_pair",
    "09e_album_editor", "09f_album_edited", "09g_album_reopened", "09h_album_year_editor", "09i_album_year_edited", "09j_album_reset",
    "09y_paper_entry", "09z_paper_offer", "09z_paper_saved",
    "10_cat_home", "10b_cat_home_second_cat", "10c_cat_home_no_cat", "10d_cat_home_no_photo",
    "11_cat_care_top", "11_cat_care_bottom", "11b_cat_care_text_page",
    "12_vet_top", "12_vet_bottom", "12b_vet_row_page", "13_vet_read",
    "14_lost_top", "14_lost_bottom", "14b_lost_photo_page", "15_lost_preview", "lost_save_error",
    "16_care_top", "16_care_bottom", "17_care_done",
    "18_evac_top", "18_evac_bottom", "19_evac_now", "20_evac_packing", "21_evac_memo", "22_showcase",
    "purchase_expired",
    "23_plus_offer_top", "23_plus_offer_bottom", "23b_plus_offer_from_work", "23c_plus_offer_onboarding",
    "23d_plus_book_no_trial",
    "plus_features",
    "24_settings_top", "24_settings_bottom", "25_settings_photos", "26_autosave", "27_family_notebook",
    "28_onboarding_1", "28_onboarding_2", "28_onboarding_2b_photos_prompt", "28_onboarding_3_scan_found", "28_onboarding_4_scan_zero",
    "28_onboarding_5_widget_guide", "28b_widget_sample_selected", "28c_onboarding_later",
    "28d_book_trial", "28e_book_standard", "28f_settings_replay", "28g_replay_book", "28h_first_day_offer",
    "29_widget_guide_1", "29_widget_guide_2", "29_widget_guide_3", "29_widget_guide_4", "29_widget_guide_5",
    "90_error_vet_field_page", "90_error_vet_row", "91_error_plus_product_unavailable",
) + STRESS_SCREENS + FAMILY_LINK_SCREENS + RECOVERY_SCREENS + FAMILY_REPORT_SCREENS + SETTINGS_TREE_SCREENS \
    + MADO_SCREENS + AUTOSAVE_FLOW_SCREENS + SETTINGS_PLUS_SCREENS + IAP_REVIEW_SCREENS     + WINDOW_SENDING_SCREENS \
    + IN_BETWEEN_SCREENS + ENTRY_SCREENS + REMOVAL_SCREENS
SE_SCREENS = (
    "07c_album_scrolled", "09b_album_print", "09b2_album_month_cover", "09c_album_month_print", "09d_album_pair",
    "10_cat_home", "10b_cat_home_second_cat", "10c_cat_home_no_cat", "10d_cat_home_no_photo",
    "11_cat_care_top", "12_vet_bottom", "14_lost_bottom", "lost_save_error", "16_care_bottom",
    "purchase_expired",
    "23_plus_offer_top", "23_plus_offer_bottom", "24_settings_top", "28_onboarding_1",
    "28b_widget_sample_selected", "28d_book_trial", "28e_book_standard",
        "28f_settings_replay", "28g_replay_book",
    "plus_features",
) + STRESS_SCREENS + ENTRY_SCREENS + SE_DARK_ENTRY_CARDS + REMOVAL_SCREENS
EXPECTED = {"light": FULL_SCREENS, "dark": FULL_SCREENS, "se": SE_SCREENS}
MARKER = re.compile(r"review-(shot|missing|debug)__([A-Za-z0-9_]+?)__end")
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def png_size(path: Path) -> tuple[int, int] | None:
    data = path.read_bytes()[:24]
    if len(data) < 24 or not data.startswith(PNG_SIGNATURE):
        return None
    return struct.unpack(">II", data[16:24])


def records(node):
    """Every dict in the manifest that names one exported file."""
    if isinstance(node, dict):
        if "exportedFileName" in node:
            yield node
        for value in node.values():
            yield from records(value)
    elif isinstance(node, list):
        for value in node:
            yield from records(value)


def attachments(export_directory: Path):
    for manifest in export_directory.rglob("manifest.json"):
        for record in records(json.loads(manifest.read_text(encoding="utf-8"))):
            exported = manifest.parent / str(record["exportedFileName"])
            text = " ".join(str(value) for value in record.values() if isinstance(value, str))
            match = MARKER.search(text)
            if match and exported.is_file():
                yield match.group(1), match.group(2), exported


UI_TEST = Path(__file__).resolve().parents[1] / "NekoWidgetUITests" / "ReviewScreenshotUITests.swift"


def screens_by_method(source: str) -> dict[str, list[str]]:
    """Each test method's capture names, read from the UI test source."""
    parts = re.split(r"\bfunc\s+(test\w+)\s*\(", source)
    result: dict[str, list[str]] = {}
    for method, body in zip(parts[1::2], parts[2::2]):
        names = re.findall(r'shot\("([A-Za-z0-9_]+)"', body)
        if 'shot("29_widget_guide_\\(page)"' in body:
            names += [f"29_widget_guide_{page}" for page in range(2, 6)]
        # variantShot("<name>", large, ...) captures <name> and <name>_ax5.
        for base in re.findall(r'variantShot\("([A-Za-z0-9_]+)"', body):
            names += [base, base + "_ax5"]
        if method == "test36WindowEntry":
            names = list(ENTRY_CARDS + SE_DARK_ENTRY_CARDS)
        if method == "test37WindowCreation":
            names = ["entry_create_member", "entry_create_free", "entry_plus"]
        result[method] = names
    return result


def expected_screens(review_set: str, only: str = "", source: str | None = None) -> tuple[str, ...]:
    """The set's screens; with `only` (comma-separated methods), just theirs."""
    if only.strip() == "test45InstantWindowActions":
        return ("instant_list", "instant_grid", "instant_feed")
    if only.strip() == "windowCards":
        list_and_detail = ("list_1", "list_3", "list_6", "list_6_scroll", "detail")
        return tuple(name + suffix for name in list_and_detail for suffix in ("", "_ax5")) + (
            "list_mixed", "list_contrast", "detail_many", "detail_5_seats", "detail_6_seats", "detail_empty",
            "confirm_1", "confirm_3", "confirm_multi", "confirm_undeliverable", "detail_sending",
        )
    if only.strip() == "test39WindowCamera":
        return ("camera_entry", "camera_entry_photos_only", "camera_entry_empty",
                "camera_confirm", "camera_denied", "camera_entry_ax5")
    if only.strip() == "test33ShareDeliveryStates":
        return ("share_sending", "share_failed", "share_delivered")
    if only.strip() == "test32TodayWindow":
        return ("01_waiting", "02_mother", "03_self", "04_eight", "05_paused", "06_picker")
    if only.strip() == "test31WindowDelivery":
        return ("delivery_one", "delivery_confirm", "delivery_done", "share_one", "share_previous")
    expected = EXPECTED[review_set]
    methods = [method.strip() for method in only.split(",") if method.strip()]
    if not methods:
        return expected
    by_method = screens_by_method(source if source is not None else UI_TEST.read_text(encoding="utf-8"))
    selected = {name for method in methods for name in by_method.get(method, [])}
    names = tuple(name for name in expected if name in selected)
    if "testLocalizedJourney" in methods:
        names += tuple("locale_" + lang + "_" + screen for lang in ("en", "ja") for screen in
                       ("onboarding", "sample", "widget", "first_day_offer", "age_notice", "photos", "window", "shelf", "cat",
                        "settings", "notebook", "plus"))
    if "testLocalizedRecipientLanguage" in methods:
        names += tuple(f"locale_{language}_{region}_recipient_{page}"
                       for language in ("ja", "en") for region in ("jp", "us") for page in ("push", "email", "reports"))
    if "testLocalizedNotebookDailyLimits" in methods:
        names += tuple(f"locale_{language}_{region}_notebook_{page}"
                       for language in ("ja", "en") for region in ("jp", "us") for page in ("day", "policy"))
    if "testUSContextualUnits" in methods:
        names += ("locale_settings_en_us", "locale_settings_ja_jp")
        names += tuple("locale_vet_preview_" + lang + "_" + region for lang in ("en", "ja") for region in ("us", "jp"))
        names += tuple("locale_document_" + lang + "_" + region for lang in ("en", "ja") for region in ("us", "jp"))
    if "testLocalizedPhotoChoices" in methods:
        names += tuple(f"locale_{lang}_{region}_access_{page}" for lang in ("ja", "en")
                       for region in ("jp", "us") for page in ("welcome", "later", "prompt", "denied"))
        names += ("locale_ja_jp_access_full", "locale_en_us_access_full")
    if "testLocalizedPhotoDestinations" in methods:
        names += tuple(f"locale_{locale}_access_{page}" for locale in ("ja_jp", "en_us")
                       for page in ("returned", "started"))
        names += ("locale_en_jp_access_reopened", "locale_ja_us_access_reopened")
    if "testLocalizedPhotoRecovery" in methods:
        names += tuple(f"locale_{locale}_access_{page}" for locale in ("ja_jp", "en_us")
                       for page in ("limited", "restricted", "retry", "ready"))
        names += tuple(f"locale_{locale}_access_scan_{state}_{library}"
                       for locale in ("ja_jp", "en_us") for state in ("busy", "ready", "unavailable")
                       for library in ("partial", "empty"))
    if "test46PublicWindowHostAndNotice" in methods:
        # The system prompt (4_prompt) shows once per simulator, so it is not required.
        names += tuple(f"locale_{language}_shop_{page}" for language in ("ja", "en")
                       for page in ("1_list", "2_before", "3_received", "5_notice_on", "6_menu"))
        names += tuple(f"locale_{language}_shelter_2_before" for language in ("ja", "en"))
    if "testUSPublicWindowApply" in methods:
        names += tuple(f"locale_{language}_public_{page}" for language in ("ja", "en") for page in ("1_kinds", "2_apply"))
    for method in ("testUSDetails", "testUSStoreAlbum", "testLocalizedBookExport"):
        if method in methods:
            names += tuple(by_method[method])
    return names


def collect(review_set: str, output: Path, bundles: list[Path], only: str = "") -> int:
    expected = expected_screens(review_set, only)
    language = os.environ.get("REVIEW_JOURNEY_LANGUAGE")
    if language in ("en", "ja") and "testLocalizedJourney" in only.split(","):
        prefix = "locale_" + ("ja" if language == "en" else "en") + "_"
        # Mixed-region book checks still require their own Japanese and English images.
        journey = expected_screens(review_set, "testLocalizedJourney")
        expected = tuple(name for name in expected if name not in journey or not name.startswith(prefix))
    shots: dict[str, Path] = {}
    debug: dict[str, Path] = {}
    reasons: dict[str, str] = {}
    with tempfile.TemporaryDirectory() as temporary:
        for index, bundle in enumerate(bundles):
            if not bundle.is_dir():
                continue
            export = Path(temporary) / f"bundle-{index}"
            export.mkdir()
            result = subprocess.run(
                ["xcrun", "xcresulttool", "export", "attachments",
                 "--path", str(bundle), "--output-path", str(export)],
                capture_output=True, text=True)
            if result.returncode != 0:
                print(f"Could not export {bundle.name}: {result.stderr.strip()[:300]}", file=sys.stderr)
                continue
            found: dict[str, Path] = {}
            for kind, name, path in attachments(export):
                if kind == "shot" and png_size(path):
                    found[name] = path
                elif kind == "debug" and png_size(path):
                    debug[name] = path
                elif kind == "missing":
                    reasons[name] = path.read_text(encoding="utf-8", errors="replace").splitlines()[0][:200]
            # A later bundle (a retry) replaces the earlier capture of a name.
            shots.update(found)
            for name in found:
                reasons.pop(name, None)
            # Copy now: the temporary export disappears with this block.
            destination = output / review_set
            destination.mkdir(parents=True, exist_ok=True)
            for name, path in found.items():
                shutil.copyfile(path, destination / f"{name}.png")
            for name, path in list(debug.items()):
                if name in shots:
                    continue
                (destination / "missing").mkdir(exist_ok=True)
                shutil.copyfile(path, destination / "missing" / f"{name}.png")
            debug.clear()

    destination = output / review_set
    destination.mkdir(parents=True, exist_ok=True)
    for name in shots:
        stale = destination / "missing" / f"{name}.png"
        if stale.exists():
            stale.unlink()
    missing_directory = destination / "missing"
    if missing_directory.is_dir() and not any(missing_directory.iterdir()):
        missing_directory.rmdir()

    lines = []
    for name in expected:
        png = destination / f"{name}.png"
        if png.is_file():
            width, height = png_size(png) or (0, 0)
            lines.append(f"captured  {review_set}/{name}.png  {width}x{height}")
        else:
            reason = reasons.get(name, "not attempted (the test stopped before this screen)")
            lines.append(f"MISSING   {review_set}/{name}  {reason}")
    for name in sorted(shots):
        if name not in expected:
            lines.append(f"extra     {review_set}/{name}.png")
    if missing_directory.is_dir():
        for path in sorted(missing_directory.glob("*.png")):
            lines.append(f"debug     {review_set}/missing/{path.name}  (screen at the miss)")
    (output / f"index-{review_set}.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    captured = sum(1 for line in lines if line.startswith("captured"))
    print(f"{review_set}: {captured} of {len(expected)} captured")
    return captured


def build_index(directory: Path) -> None:
    parts = sorted(directory.glob("index-*.txt"))
    body = []
    captured = missing = 0
    for part in parts:
        text = part.read_text(encoding="utf-8")
        captured += sum(1 for line in text.splitlines() if line.startswith("captured"))
        missing += sum(1 for line in text.splitlines() if line.startswith("MISSING"))
        body.append(text.rstrip("\n"))
        part.unlink()
    sets = ", ".join(part.stem.removeprefix("index-") for part in parts) or "(none)"
    header = [
        "ねこのまど review screenshots (synthetic fixtures only)",
        f"sets: {sets}",
        f"captured: {captured}  MISSING: {missing}",
        "",
    ]
    (directory / "index.txt").write_text("\n".join(header + body) + "\n", encoding="utf-8")
    for path in directory.rglob("*"):
        if path.is_file() and path.name != "index.txt" and path.suffix.lower() != ".png":
            path.unlink()
    print("\n".join(header))


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    collect_command = commands.add_parser("collect")
    collect_command.add_argument("--set", required=True, choices=sorted(EXPECTED))
    collect_command.add_argument("--output", required=True, type=Path)
    collect_command.add_argument("--only", default="",
                                 help="comma-separated test methods; only their screens are expected")
    collect_command.add_argument("bundles", nargs="+", type=Path)
    index_command = commands.add_parser("index")
    index_command.add_argument("directory", type=Path)
    arguments = parser.parse_args()
    if arguments.command == "collect":
        collect(arguments.set, arguments.output, arguments.bundles, arguments.only)
    else:
        build_index(arguments.directory)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
