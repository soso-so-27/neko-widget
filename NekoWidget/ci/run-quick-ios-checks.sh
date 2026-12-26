#!/usr/bin/env bash
# Ordinary CI: real unit tests, Release build, and one fresh-install launch.
# Full Photos/Widget/UI regressions remain in the opt-in workflow jobs.
set -euo pipefail
cd "$(dirname "$0")/.."
check_mode="${1:-all}"
case "$check_mode" in all|public|public-build|owner) ;; *) echo "Use all, public, public-build, or owner" >&2; exit 2 ;; esac

# P2 synthetic adapter checks precede expensive builds. No real Keychain calls.
if [[ "$check_mode" != owner ]]; then
python3 ci/test-root-sync-boundary.py
bash ci/run-group-recovery-client-checks.sh
# 11/19: the store ships with 機種変更 (the relay's gate decides); its tests run
# as the public build compiles it, without internal or DEBUG conditions.
xcrun --sdk macosx swiftc -parse-as-library \
  NekoWidget/Services/RootSyncStore.swift ci/verify-root-sync-store.swift \
  -o "$RUNNER_TEMP/root-sync-tests"
"$RUNNER_TEMP/root-sync-tests"
xcrun --sdk macosx swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  NekoWidget/Views/WebCatRecord.swift ci/verify-web-cat-records.swift -o "$RUNNER_TEMP/web-records"
"$RUNNER_TEMP/web-records"
fi

# 11/16: tool photos must pass the save server's JPEG rule (max 4096 px, no MPF).
xcrun --sdk macosx swiftc -parse-as-library NekoWidget/Services/PreservationJPEGEnvelope.swift   ci/verify-preservation-jpeg-envelope.swift -o "$RUNNER_TEMP/preservation-jpeg-envelope"
"$RUNNER_TEMP/preservation-jpeg-envelope" .

# Shared photo/memo fixtures remain available after removing the pair-window UI.
# Parse DEBUG sources too: the shipping Release build does not compile these branches.
xcrun swiftc -frontend -parse -D DEBUG \
  NekoWidget/Views/PhotoDetailComponents.swift NekoWidget/Views/PhotoNoteInput.swift \
  NekoWidget/Views/PhotoMemoryNoteFixture.swift NekoWidget/App/AppStoreScreenshotFixture.swift \
  NekoWidget/App/NekoWidgetApp.swift NekoWidget/Views/MainTabView.swift \
  NekoWidgetUITests/PhotoPermissionUITests.swift NekoWidget/Services/SharingRuntimeSelfTest.swift

# Parse the public, internal Release and DEBUG presentation variants. The
# ordinary Release build below supplies the public type/link check.
internal_boundary_sources=(
  Shared/Models/OfficialWindowCatalog.swift
  NekoWidget/Services/AppRecordPersistence.swift
  NekoWidget/Services/BillingFreshAccountAuthorization.swift
  NekoWidget/Services/BillingKeychainStore.swift
  NekoWidget/Services/GroupReporting.swift
  NekoWidget/Services/GroupReportingProvider.swift
  NekoWidget/Services/GroupWindowContract.swift
  NekoWidget/Services/MembershipOfferModel.swift
  NekoWidget/Services/PhotoBookPolicy.swift
  NekoWidget/Services/ProductionGroupWindowClient.swift
  NekoWidget/Views/AlbumPrototypeView.swift
  NekoWidget/Views/GroupWindowView.swift
  NekoWidget/Views/LikedPhotosView.swift
  NekoWidget/Views/LogView.swift
  NekoWidget/Views/ManagedPreservationView.swift
  NekoWidget/Views/SettingsView.swift
)
# macOS ships bash 3.2: expanding an empty array under nounset fails there.
xcrun swiftc -frontend -parse "${internal_boundary_sources[@]}"
xcrun swiftc -frontend -parse -D INTERNAL_PRESENTATION "${internal_boundary_sources[@]}"
xcrun swiftc -frontend -parse -D DEBUG "${internal_boundary_sources[@]}"

xcrun --sdk macosx swiftc -parse-as-library \
  NekoWidget/Services/PlusAuthorityCache.swift NekoWidget/Services/PlusRenewalPresentation.swift \
  ci/verify-plus-authority-cache.swift \
  -o "$RUNNER_TEMP/plus-cache-tests"
"$RUNNER_TEMP/plus-cache-tests"

# Cheap executor / intent observations precede either expensive product build.
python3 ci/prepare-autosave-background-probe.py "$RUNNER_TEMP/autosave-background.swift"
xcrun --sdk macosx swiftc -parse-as-library "$RUNNER_TEMP/autosave-background.swift" -o "$RUNNER_TEMP/autosave-background"
"$RUNNER_TEMP/autosave-background"
python3 ci/prepare-preservation-rebind-probe.py "$RUNNER_TEMP/preservation-rebind-probe.swift"
xcrun --sdk macosx swiftc -parse-as-library "$RUNNER_TEMP/preservation-rebind-probe.swift" -o "$RUNNER_TEMP/preservation-rebind-probe"
"$RUNNER_TEMP/preservation-rebind-probe"

owner_build_settings=(
  INTERNAL_PRESENTATION_CONDITION=INTERNAL_PRESENTATION
  OWNER_INTERNAL_REPORTS_DISABLED=YES GROUP_REPORTING_PRODUCTION_ENABLED=NO GROUP_WINDOWS_ENABLED=YES
  SHARING_RELEASE_MODE=media-staging SHARING_FEATURE_ENABLED=YES SHARING_MEDIA_ENABLED=YES
  SHARING_SHARE_EXTENSION_HANDOFF_ENABLED=YES SHARING_SHARE_EXTENSION_SEND_ENABLED=NO
  SHARING_REVIEW_PREVIEW_ENABLED=NO
  USAGE_REPORT_URL=https://neko-usage-staging.nakanishisoya.workers.dev/v1/usage
  SHARING_API_BASE_URL=https://neko-window-sharing-staging.nakanishisoya.workers.dev
  SHARING_MODERATION_KEY_ID=moderation-v2
  SHARING_MODERATION_PUBLIC_KEY=T5C7__1xlc4XmIDr6zTJqMtdhBjPnMD10O3vFK_bYWg
  SHARING_PRIVACY_URL=https://soso-so-27.github.io/neko-widget/privacy/
  SHARING_SUPPORT_URL=https://soso-so-27.github.io/neko-widget/support/
  SHARING_COMMUNITY_STANDARDS_URL=https://soso-so-27.github.io/neko-widget/community/
)
# -xcconfig overrides command-line settings, including OFF=YES. Match the
# release workflow's command-line route and resolve it before compilation.
xcodebuild -project NekoWidget.xcodeproj -scheme NekoWidget -configuration Release \
  -sdk iphonesimulator "${owner_build_settings[@]}" -showBuildSettings -json \
  > "$RUNNER_TEMP/owner-internal-build-settings.json"
python3 - "$RUNNER_TEMP/owner-internal-build-settings.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1]))
assert rows and any(row['target'] == 'NekoWidget' for row in rows)
for row in rows:
    settings = row['buildSettings']
    assert settings['OWNER_INTERNAL_REPORTS_DISABLED'] == 'YES', 'owner OFF overlay was overridden'
    assert settings['SHARING_RELEASE_MODE'] == 'media-staging'
    assert 'INTERNAL_PRESENTATION' in settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'].split()
    assert settings['GROUP_REPORTING_PRODUCTION_ENABLED'] == 'NO'
    assert settings['SHARING_API_BASE_URL'] == 'https://neko-window-sharing-staging.nakanishisoya.workers.dev'
print('PASS resolved owner build settings before compilation')
PY
owner_settings_paths=("$RUNNER_TEMP/owner-internal-build-settings.json")
production_settings_paths=("$RUNNER_TEMP/production-group-share-settings.json")
for target in NekoWidgetShareExtension NekoWidgetWidgetExtension; do
  owner_output="$RUNNER_TEMP/owner-$target-settings.json"
  production_output="$RUNNER_TEMP/production-$target-settings.json"
  xcodebuild -project NekoWidget.xcodeproj -target "$target" -configuration Release \
    -sdk iphonesimulator "${owner_build_settings[@]}" -showBuildSettings -json > "$owner_output"
  xcodebuild -project NekoWidget.xcodeproj -target "$target" -configuration Release \
    -sdk iphonesimulator -xcconfig Config.Production.xcconfig -showBuildSettings -json > "$production_output"
  owner_settings_paths+=("$owner_output")
  production_settings_paths+=("$production_output")
done
python3 ci/preflight-group-share-settings.py "${owner_settings_paths[@]}" --owner-internal
xcodebuild -project NekoWidget.xcodeproj -scheme NekoWidget -configuration Release \
  -sdk iphonesimulator -xcconfig Config.Production.xcconfig -showBuildSettings -json \
  > "$RUNNER_TEMP/production-group-share-settings.json"
python3 ci/preflight-group-share-settings.py "${production_settings_paths[@]}"

check_owner_products() {
  # Owner-only reporting-OFF products: compile, inspect all three products, and
  # execute the configuration policy against those exact plists. Do not install
  # this staging-connected product or contact services from CI.
  xcodebuild -project NekoWidget.xcodeproj -scheme NekoWidget \
    -configuration Release -sdk iphonesimulator "${owner_build_settings[@]}" \
    -destination "generic/platform=iOS Simulator" ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" \
    -derivedDataPath "$RUNNER_TEMP/QuickOwnerBuild" \
    SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=singlefile \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES \
    build
  local app="$RUNNER_TEMP/QuickOwnerBuild/Build/Products/Release-iphonesimulator/NekoWidget.app"
  python3 ci/distribution_profile.py --profile owner-internal --mode media-staging \
    --internal-reports false --app "$app"
  xcrun --sdk macosx swiftc -parse-as-library Shared/Sharing/SharingAPIConfiguration.swift \
    ci/verify-owner-internal-products.swift -o "$RUNNER_TEMP/owner-internal-products"
  "$RUNNER_TEMP/owner-internal-products" "$app"
}

if [[ "$check_mode" == owner ]]; then
  check_owner_products
  exit 0
fi

xcrun swiftc -parse-as-library \
  NekoWidget/Views/OnboardingPresentation.swift \
  ci/verify-onboarding-presentation.swift -o "$RUNNER_TEMP/onboarding-tests"
"$RUNNER_TEMP/onboarding-tests"
xcrun swiftc -parse-as-library \
  Shared/Models/AppSettings.swift Shared/Models/NekoCalendar.swift Shared/Models/NormalizedRect.swift \
  Shared/Models/CatDetection.swift Shared/Models/AssetRecord.swift \
  Shared/Models/ScanState.swift Shared/Models/LibrarySnapshot.swift \
  NekoWidget/Views/GrowthAlbumSelector.swift \
  NekoWidget/Views/AppPresentationModels.swift \
  NekoWidget/Views/HouseholdAlbumCatalogCoordinator.swift \
  ci/verify-album-catalog-coordinator.swift ci/verify-album-grouping.swift \
  -o "$RUNNER_TEMP/album-tests"
"$RUNNER_TEMP/album-tests"

xcrun swiftc -parse-as-library \
  Shared/Sharing/PairingCore.swift Shared/Models/WidgetRenderPlan.swift \
  Shared/Models/WidgetManifest.swift Shared/Sharing/MomentSharingCore.swift \
  Shared/Sharing/FamilyRecordCore.swift ci/verify-family-records.swift \
  -o "$RUNNER_TEMP/family-record-tests"
"$RUNNER_TEMP/family-record-tests"
xcrun --sdk macosx swiftc -parse-as-library \
  Shared/Routing/DeepLink.swift NekoWidget/Views/MomentSharingPresentation.swift \
  ci/verify-moment-sharing-presentation.swift -o "$RUNNER_TEMP/moment-sharing-presentation-tests"
"$RUNNER_TEMP/moment-sharing-presentation-tests"
python3 ci/test-family-window-widget-boundaries.py
python3 ci/test-single-cat-photos.py
python3 ci/test-cat-home-care.py
python3 ci/test-app-bugs-1121.py
python3 ci/test-cats-1121b.py
python3 ci/test-plus-1121c.py
python3 ci/test-tools-1121d.py
python3 ci/test-mado-1121e.py
python3 ci/test-save-1121g.py
python3 ci/test-widget-1121h.py
python3 ci/test-wall-1121i.py
python3 ci/test-ux-mado-1122f.py
python3 ci/test-friend-seats-1123.py
python3 ci/test-ux-notebook-1122g.py
python3 ci/test-ux-quiet-1122i.py
python3 ci/test-ux-stuck-1122n.py
python3 ci/test-ux-delight-1122p.py
python3 ci/test-ux-press-1122o.py
python3 ci/test-month-menu-1122k.py
python3 ci/test-start-tab-1122q.py
python3 ci/test-export-in-menu-1122m.py
python3 ci/test-left-1121k.py
python3 ci/test-family-1121l.py
python3 ci/test-mado2-1121m.py
python3 ci/test-cat-1121n.py
python3 ci/test-photo-1121o.py
python3 ci/test-vet-1121q.py
python3 ci/test-family2-1121r.py
python3 ci/test-mado3-1121s.py
python3 ci/test-hide-movie-1122b.py
python3 ci/test-plus-prompt-1122az.py
python3 ci/test-ux-1122c.py
python3 ci/test-ux-restore-1122h.py
python3 ci/test-tidy-1123a.py
python3 ci/test-family-cat-link.py
python3 ci/test-family-cat-order.py
python3 ci/test-record-commit-notice-hang.py
python3 ci/test-album-link-followups.py
python3 ci/test-cat-threshold.py
python3 ci/test-confident-cats.py
python3 ci/test-new-photo-tomorrow.py
python3 ci/test-day-words.py
python3 ci/test-app-limits.py
python3 ci/test-family-journey.py
python3 ci/test-preservation-call-budget.py
python3 ci/test-when-stuck.py
python3 ci/test-launch-work.py
python3 ci/test-scan-pipeline-defects.py
python3 ci/test-review-eye.py
python3 ci/test-a11y-voiceover-type.py
python3 ci/test-a11y-motion-feedback.py
python3 ci/test-group-recovery-screens.py
python3 ci/test-data-integrity-1120.py

xcrun --sdk macosx swiftc -D DEBUG -parse-as-library \
  -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift \
  NekoWidget/Services/GroupWindowContract.swift \
  NekoWidget/Services/GroupWindowFixture.swift ci/verify-group-windows.swift \
  -o "$RUNNER_TEMP/group-window-tests"
"$RUNNER_TEMP/group-window-tests" ci/fixtures/group-roster-v3.json
xcrun --sdk macosx swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0"   Shared/Sharing/GroupWindowCore.swift NekoWidget/Services/GroupWindowContract.swift   NekoWidget/Views/GroupRecoveryPresentation.swift ci/verify-group-recovery-presentation.swift   -o "$RUNNER_TEMP/group-recovery-presentation"
"$RUNNER_TEMP/group-recovery-presentation"

xcrun --sdk macosx swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift NekoWidget/Services/GroupWindowContract.swift \
  NekoWidget/Services/GroupWindowWire.swift NekoWidget/Services/FamilyNotebookCore.swift \
  NekoWidget/Services/FamilyNotebookCrypto.swift ci/verify-family-notebook-crypto.swift \
  -o "$RUNNER_TEMP/family-notebook-crypto-tests"
"$RUNNER_TEMP/family-notebook-crypto-tests" | node ci/verify-family-notebook-crypto.mjs
xcrun --sdk macosx swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift NekoWidget/Services/GroupWindowContract.swift \
  NekoWidget/Services/GroupWindowWire.swift NekoWidget/Services/GroupInvitationLink.swift NekoWidget/Services/GroupWindowStorage.swift \
  NekoWidget/Services/FamilyNotebookCore.swift NekoWidget/Services/FamilyNotebookCrypto.swift \
  NekoWidget/Services/FamilyNotebookInvitationCrypto.swift ci/verify-family-notebook-invitation.swift \
  -o "$RUNNER_TEMP/family-notebook-invitation-tests"
"$RUNNER_TEMP/family-notebook-invitation-tests"
xcrun --sdk macosx swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift NekoWidget/Services/GroupWindowContract.swift \
  NekoWidget/Services/GroupWindowWire.swift NekoWidget/Services/GroupInvitationLink.swift NekoWidget/Services/GroupWindowStorage.swift \
  NekoWidget/Services/GroupWindowOperationStore.swift Shared/Sharing/ClientUpgradeRequirement.swift NekoWidget/Services/GroupWindowTransport.swift \
  NekoWidget/Services/FamilyNotebookCore.swift NekoWidget/Services/FamilyNotebookCrypto.swift \
  NekoWidget/Services/FamilyNotebookTransport.swift NekoWidget/Services/FamilyNotebookInvitationCrypto.swift \
  NekoWidget/Services/FamilyNotebookKeyCoordinator.swift NekoWidget/Services/SharingAutoCheckPolicy.swift \
  ci/verify-family-notebook-key-delivery.swift \
  -o "$RUNNER_TEMP/family-notebook-key-delivery-tests"
"$RUNNER_TEMP/family-notebook-key-delivery-tests"
# 1115v-4: the automatic-save server's owner limit, counted on a synthetic clock.
xcrun --sdk macosx swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift NekoWidget/Services/GroupWindowContract.swift \
  NekoWidget/Services/GroupWindowWire.swift NekoWidget/Services/GroupInvitationLink.swift NekoWidget/Services/GroupWindowStorage.swift \
  NekoWidget/Services/GroupWindowOperationStore.swift Shared/Sharing/ClientUpgradeRequirement.swift NekoWidget/Services/GroupWindowTransport.swift \
  NekoWidget/Services/FamilyNotebookCore.swift NekoWidget/Services/FamilyNotebookCrypto.swift \
  NekoWidget/Services/FamilyNotebookTransport.swift NekoWidget/Services/FamilyNotebookInvitationCrypto.swift \
  NekoWidget/Services/FamilyNotebookKeyCoordinator.swift NekoWidget/Services/SharingAutoCheckPolicy.swift \
  ci/verify-preservation-call-budget.swift \
  -o "$RUNNER_TEMP/preservation-call-budget-tests"
"$RUNNER_TEMP/preservation-call-budget-tests"

bash ci/run-family-notebook-network-checks.sh
python3 ci/prepare-preservation-signin-probe.py "$RUNNER_TEMP/preservation-signin-probe.swift"
xcrun --sdk macosx swiftc -parse-as-library "$RUNNER_TEMP/preservation-signin-probe.swift" -o "$RUNNER_TEMP/preservation-signin-probe"
python3 ci/prepare-preservation-opening-probe.py "$RUNNER_TEMP/opening.swift"
swiftc -parse-as-library "$RUNNER_TEMP/opening.swift" -o "$RUNNER_TEMP/opening"
"$RUNNER_TEMP/opening"
"$RUNNER_TEMP/preservation-signin-probe"

xcrun --sdk macosx swiftc -D INTERNAL_PRESENTATION -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift NekoWidget/Services/GroupWindowContract.swift \
  NekoWidget/Services/GroupWindowWire.swift NekoWidget/Services/GroupInvitationLink.swift NekoWidget/Services/GroupWindowStorage.swift \
  NekoWidget/Services/GroupWindowOperationStore.swift Shared/Sharing/ClientUpgradeRequirement.swift NekoWidget/Services/GroupWindowTransport.swift \
  NekoWidget/Services/GroupWindowAPIModels.swift NekoWidget/Services/GroupWindowPhotoValidation.swift \
  NekoWidget/Services/ProductionGroupWindowClient.swift NekoWidget/Services/GroupRecoveryClient.swift NekoWidget/Views/GroupRecoveryPresentation.swift ci/verify-group-adapter.swift \
  -o "$RUNNER_TEMP/group-adapter-tests"
"$RUNNER_TEMP/group-adapter-tests" ci/fixtures/group-http-v3.json ci/fixtures/group-roster-v3.json | node ci/verify-native-group-http.mjs
xcrun --sdk macosx swiftc -D GROUP_REPORT_CRYPTO_CHECKS -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/SharingAPIConfiguration.swift Shared/Sharing/GroupReportCrypto.swift ci/verify-group-report-crypto.swift \
  -o "$RUNNER_TEMP/group-report-crypto-tests"
"$RUNNER_TEMP/group-report-crypto-tests" ci/fixtures/group-report-v3.json | node ci/verify-group-report-crypto.mjs --swift-stdin
xcrun --sdk macosx swiftc -D INTERNAL_PRESENTATION -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift Shared/Sharing/GroupReportCrypto.swift \
  NekoWidget/Services/GroupWindowContract.swift NekoWidget/Services/GroupWindowWire.swift \
  NekoWidget/Services/GroupInvitationLink.swift NekoWidget/Services/GroupWindowStorage.swift Shared/Sharing/ClientUpgradeRequirement.swift NekoWidget/Services/GroupWindowTransport.swift \
  NekoWidget/Services/GroupWindowOperationStore.swift NekoWidget/Services/GroupReporting.swift \
  NekoWidget/Services/GroupReportingProvider.swift NekoWidget/Services/GroupReportDraftStore.swift \
  NekoWidget/Services/ProductionGroupReporting.swift ci/verify-group-reporting.swift \
  -o "$RUNNER_TEMP/group-reporting-tests"
"$RUNNER_TEMP/group-reporting-tests" ci/fixtures/group-report-v3.json
# 11/20: hiding, blocking, removing and reporting in a まど survive deleting
# the app (in-memory Keychain, temporary folders, synthetic IDs only).
xcrun --sdk macosx swiftc -D INTERNAL_PRESENTATION -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Shared/Sharing/GroupWindowCore.swift Shared/Sharing/GroupReportCrypto.swift \
  NekoWidget/Services/GroupWindowContract.swift NekoWidget/Services/GroupWindowWire.swift \
  NekoWidget/Services/GroupInvitationLink.swift NekoWidget/Services/GroupWindowStorage.swift Shared/Sharing/ClientUpgradeRequirement.swift NekoWidget/Services/GroupWindowTransport.swift \
  NekoWidget/Services/GroupWindowOperationStore.swift NekoWidget/Services/GroupReporting.swift \
  NekoWidget/Services/GroupReportingProvider.swift NekoWidget/Services/GroupReportDraftStore.swift \
  NekoWidget/Services/ProductionGroupReporting.swift NekoWidget/Services/GroupWindowLocalPhotoStore.swift \
  ci/verify-group-window-choices-survive-reinstall.swift \
  -o "$RUNNER_TEMP/group-window-choices-tests"
"$RUNNER_TEMP/group-window-choices-tests" ci/fixtures/group-report-v3.json
xcrun --sdk macosx swiftc -parse-as-library \
  -target "$(uname -m)-apple-macos14.0" \
  NekoWidget/Services/GroupInvitationLink.swift ci/verify-group-invitation-link.swift \
  -o "$RUNNER_TEMP/group-invitation-link-tests"
"$RUNNER_TEMP/group-invitation-link-tests"

xcrun --sdk macosx swiftc -parse-as-library \
  -target "$(uname -m)-apple-macos14.0" \
  NekoWidget/Services/FamilyNotebookRecordOrigin.swift \
  Shared/Models/NekoCalendar.swift NekoWidget/Services/CatCareCore.swift ci/verify-cat-care.swift \
  -o "$RUNNER_TEMP/cat-care-tests"
"$RUNNER_TEMP/cat-care-tests"

xcrun --sdk macosx swiftc -parse-as-library \
  -target "$(uname -m)-apple-macos14.0" \
  Shared/Models/NekoCalendar.swift NekoWidget/Services/EvacuationPlan.swift ci/verify-evacuation-plan.swift \
  -o "$RUNNER_TEMP/evacuation-plan-tests"
"$RUNNER_TEMP/evacuation-plan-tests"

# 11/8: what the tools print (care memo, evacuation sheet, vet and lost-cat
# lines) from synthetic cats, so an output mistake stops CI, not a TestFlight build.
xcrun --sdk macosx swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  NekoWidget/Services/FamilyNotebookRecordOrigin.swift \
  Shared/Models/NekoCalendar.swift NekoWidget/Services/CatCareCore.swift NekoWidget/Services/CareHandoffPlan.swift \
  NekoWidget/Services/EvacuationPlan.swift NekoWidget/Services/CatCareOutputLines.swift \
  NekoWidget/Services/LostCatIncident.swift \
  ci/verify-tool-outputs.swift -o "$RUNNER_TEMP/tool-output-tests"
"$RUNNER_TEMP/tool-output-tests"



settings_paths=()
for target in NekoWidget NekoWidgetWidgetExtension NekoWidgetShareExtension; do
  output="$RUNNER_TEMP/${target}ReleaseBuildSettings.json"
  xcodebuild -project NekoWidget.xcodeproj -target "$target" \
    -configuration Release -sdk iphonesimulator -showBuildSettings -json > "$output"
  settings_paths+=("$output")
done
python3 ci/validate-disabled-release-build-settings.py "${settings_paths[@]}"

# Compile before creating/booting the smoke-test device. A device left booted
# throughout compilation is not the fresh-runtime condition of the launch probe.
python3 ci/production_candidate.py fixture --synthetic --contract "$RUNNER_TEMP/synthetic-production.json"
python3 ci/production_candidate.py build --synthetic --contract "$RUNNER_TEMP/synthetic-production.json" -- \
  -sdk iphonesimulator -destination "generic/platform=iOS Simulator" ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" \
  -derivedDataPath "$RUNNER_TEMP/QuickBuild" \
  SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=singlefile \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES build
app="$RUNNER_TEMP/QuickBuild/Build/Products/Release-iphonesimulator/NekoWidget.app"
python3 ci/production_candidate.py products --synthetic --contract "$RUNNER_TEMP/synthetic-production.json" --path "$app"
python3 ci/check-meta-sdk.py --synthetic-app "$app"
# Transfer only this validated synthetic Simulator build to the clean launch job.
python3 - "$app" "$RUNNER_TEMP/quick-launch-app.tar.gz" <<'PYARCHIVE'
import sys
from pathlib import Path
sys.path.insert(0, 'ci')
from quick_launch_diagnostics import archive_candidate
from production_candidate import fixture
archive_candidate(Path(sys.argv[1]), fixture(), Path(sys.argv[2]))
PYARCHIVE
if [[ "$check_mode" == public-build ]]; then exit 0; fi
bash ci/run-quick-launch.sh

if [[ "$check_mode" == all ]]; then check_owner_products; fi
