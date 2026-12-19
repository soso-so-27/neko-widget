#!/usr/bin/env bash
set -euo pipefail
work="$RUNNER_TEMP/review"
bundle="$work/delivery.xcresult"
mkdir -p "$work/shots"
if [[ "$REVIEW_ONLY" == test45InstantWindowActions ]]; then
  for check in test-family-window-widget-boundaries test-ux-stuck-1122n test-a11y-motion-feedback test-tidy-1123a; do
    python3 "ci/$check.py"
  done
fi
xcodebuild -project NekoWidget.xcodeproj -scheme NekoWidget -configuration Debug \
  -destination "platform=iOS Simulator,id=$REVIEW_DEVICE" -derivedDataPath "$work/DerivedData" \
  COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES ONLY_ACTIVE_ARCH=YES \
  'OTHER_SWIFT_FLAGS=$(inherited) -DMADO_SHARE_CAPTURE' \
  SHARING_RELEASE_MODE=production GROUP_WINDOWS_ENABLED=YES OFFICIAL_WINDOW_FEED_URL= \
  MANAGED_PRESERVATION_ORIGIN= MANAGED_PRESERVATION_ENABLED=NO PLUS_BILLING_API_BASE_URL= \
  PLUS_BILLING_CLIENT_ENABLED=NO PLUS_STOREFRONT_ENABLED=NO PERSONAL_ARCHIVE_ENABLED=NO \
  SHARING_FEATURE_ENABLED=NO SHARING_MEDIA_ENABLED=NO SHARING_SHARE_EXTENSION_HANDOFF_ENABLED=NO \
  SHARING_SHARE_EXTENSION_SEND_ENABLED=NO SHARING_REVIEW_PREVIEW_ENABLED=NO SHARING_API_BASE_URL= \
  SHARING_MODERATION_KEY_ID= SHARING_MODERATION_PUBLIC_KEY= \
  SHARE_EXTENSION_INFOPLIST_FILE=NekoWidgetShareExtension/Info.plist \
  build-for-testing >"$work/build.log" 2>&1 || { grep -m12 'error:' "$work/build.log"; exit 1; }
app="$work/DerivedData/Build/Products/Debug-iphonesimulator/NekoWidget.app"
for key in SharingAPIBaseURL PlusBillingAPIBaseURL OfficialWindowFeedURL ManagedPreservationOrigin; do
  [[ -z "$(/usr/libexec/PlistBuddy -c "Print $key" "$app/Info.plist" 2>/dev/null || true)" ]]
done
plan=$(find "$work/DerivedData/Build/Products" -maxdepth 1 -name '*.xctestrun' -print)
status=0
class=NekoWidgetUITests/WindowDeliveryCaptureUITests
selection=("-only-testing:$class/$REVIEW_ONLY")
if [[ "$REVIEW_ONLY" == windowCards ]]; then
  methods=(
    test31WindowDelivery testAppTwoWindows test32TodayWindow test39WindowCamera
    testHostedShareOneWindow testHostedShareTwoWindows test33ShareDeliveryStates
    test45InstantWindowActions test42WindowCardLists test43WindowCardScenes test44WindowCardDelivery
    test44WindowCardStoppedConfirmation test44WindowCardRemainingRecipient
    test44WindowCardSendingSeats test44WindowCardPartialRetry
    test44WindowCardClosedDuringCamera test44WindowCardSystemPhoto
  )
  selection=()
  for method in "${methods[@]}"; do
    selection+=("-only-testing:$class/$method")
  done
  xcrun simctl addmedia "$REVIEW_DEVICE" ci/fixtures/cats/cat-orange-square.png
fi
if [[ "$REVIEW_ONLY" == test45InstantWindowActions ]]; then
  # The app-hosted XCTest job runs SendAfterLeavingTests in the unit-test scheme.
  selection+=("-only-testing:$class/test44WindowCardPartialRetry" "-only-testing:$class/testPartialSealKeepsTheSheetAndOffersBothChoices")
  selection+=("-only-testing:$class/testDailyLimitPhotoIsNotKeptToResend")
fi
if [[ "$REVIEW_ONLY" == test31WindowDelivery ]]; then
  selection+=("-only-testing:$class/testHostedShareOneWindow" "-only-testing:$class/testHostedShareTwoWindows")
fi
xcodebuild test-without-building -xctestrun "$plan" -destination "platform=iOS Simulator,id=$REVIEW_DEVICE" \
  "${selection[@]}" \
  -parallel-testing-enabled NO \
  -resultBundlePath "$bundle" -testLanguage en -testRegion US >"$work/test.log" 2>&1 || status=$?
grep -E 'TAPS |SUGGESTION |SIRIKIT |error:|Test Case' "$work/test.log" | cut -c1-1500 || true
grep -E 'TAPS |SUGGESTION |SIRIKIT |rejected SiriKit donation' "$work/test.log" >"$work/shots/taps-$REVIEW_SET.txt" || true
python3 ci/collect-review-screenshots.py collect --set "$REVIEW_SET" --only "$REVIEW_ONLY" \
  --output "$work/shots" "$bundle"
if grep -q '^MISSING' "$work/shots/index-$REVIEW_SET.txt"; then status=1; fi
if [[ "$status" != 0 ]]; then
  grep -E -A110 -m8 'error:|failed -|Failure:' "$work/test.log" | cut -c1-1000 > "$work/shots/diagnostic-$REVIEW_SET.txt" || true
fi
exit "$status"
