"""Explicit app UI selection; shared runtime and release checks are never reduced."""

from __future__ import annotations

import argparse
import ast
import difflib
import hashlib
import json
import os
import plistlib
from pathlib import Path
import re

from app_icon_ci import ICON_SCOPE, ICON_PATHS, ICON_DOC_PATHS, ICON_WORKFLOW_STEPS, LEGACY_ICON_WORKFLOW_STEPS, icon_workflow_wired


MODERATION_RESOLUTION_SCOPE = "reviewed-moderation-resolution-v1"
MODERATION_RESOLUTION_BUILD_TEST = "NekoWidget/ci/test-window-entry-and-cover-presentation.py"
MODERATION_RESOLUTION_EXPORT_VIEW = "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift"
MODERATION_RESOLUTION_PRIVATE_COVER_TEST = "NekoWidget/ci/test-private-window-cover.py"
MODERATION_RESOLUTION_BLOBS = {
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj": [
        "05d8a051f63a73c19a12e2fa00d30a8a6bb55105",
        "ec3aa65cd43617a6b6a0e4f255b8f4386cd41b9e"
    ],
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift": [
        "8f72072aa64ccc7cb5c32c4c891cb6b59e1723be",
        "f76e457d6787d77462f5e9d6f612a023407cf872"
    ],
    "NekoWidget/NekoWidget/Services/FamilyRecordClient.swift": [
        "890ca61c986e590a11ac3793646d1ebaf4d97a11",
        "5097f68931ad5645e01f99c6211cb057f8595da9"
    ],
    "NekoWidget/NekoWidget/Services/MomentBackgroundRefreshService.swift": [
        "f196a788d6760c333dbf3fbdc09e74c0a6d5e5e0",
        "34572e452ffd1dd025eaf456bcd459a85702dc54"
    ],
    "NekoWidget/NekoWidget/Services/MomentSharingAPIClient.swift": [
        "4078882475c77d2cc84a9dee72b63ded454bcac2",
        "9205aa70488ab5108368ae37feb8b378137db108"
    ],
    "NekoWidget/NekoWidget/Services/MomentSharingCoordinator.swift": [
        "4fa3d65a5955d2dd259a8e4cd5a5b5f96db1bb9a",
        "5850c5950f225292918d3837fd4f80320601f641"
    ],
    "NekoWidget/NekoWidget/Services/PrivateWindowCoverPhotoService.swift": [
        "77956563c50ac31528a98ce0a2f32877bde87adb",
        "d903a10b35de8e81a826ca1924634d6852920cf7"
    ],
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift": [
        "3643a994993eb91ca8abc7a0d6bde1975e893977",
        "8a54062ac6254b0a4232bd0264e00ddedf887126"
    ],
    "NekoWidget/NekoWidget/Services/WidgetCacheBuilder.swift": [
        "ff2cecbbaf2a922a540a9e8bbf6863edad91f95c",
        "03e0467d81176007dd9a8d915b3847b276481b8b"
    ],
    "NekoWidget/NekoWidget/ViewModels/AppViewModel.swift": [
        "d9dfc95d7cb55877857c5027abeba591921cd676",
        "89c57083c3ec2285b100bea2bdfe550f1aef3156"
    ],
    "NekoWidget/NekoWidget/ViewModels/MomentSharingViewModel.swift": [
        "728635b74b5efc1a9727aedb026c4c0d0a20fb16",
        "7fd609cc49e45c4335d609e967dd439e87f5e67d"
    ],
    "NekoWidget/NekoWidget/Views/FamilyRecordView.swift": [
        "5da1fce827115488ae2bec69fbc4a7fd8a7c2ab7",
        "179fe710987fad1d6de06e50657b750ba416f76f"
    ],
    "NekoWidget/NekoWidget/Views/FamilyWindowView.swift": [
        "77847befbce3640c0a4529ea863ffc772f88ae71",
        "64afd57a5a20687145745c4298e01e938084f64e"
    ],
    "NekoWidget/NekoWidget/Views/MomentSharingPresentation.swift": [
        "f0e9adae55543195e8b64e7e890269fbe5ae64b1",
        "cf4546d2832a45b670112700536f780b3c7a82f6"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "3d38e13e9f938d3f21a86d27b22ed672738e0c72",
        "20ddec85b8a34ec1369bf503adf0a6582e7dcd8a"
    ],
    "NekoWidget/NekoWidgetWidget/NekoWidgetEntry.swift": [
        "ff981ffa551cc98502ffdc79c5a2afd0dbdec746",
        "dc7a62101a9058f5958ec99d25c54a7f531bc06d"
    ],
    "NekoWidget/NekoWidgetWidget/WidgetCacheImageLoader.swift": [
        "2e6413172c1a23793c10d3501a7552ee0ae829bb",
        "b2a94d91adbce7c651decd9790f315632cc0dfa9"
    ],
    "NekoWidget/NekoWidgetWidget/WidgetManifestReader.swift": [
        "d5efceb69937261adde5756e8c37206388ab1437",
        "de26b9163f91fc1f1b2613059d9a874a2bb203b2"
    ],
    "NekoWidget/Shared/AppGroup/SharedContainer.swift": [
        "6ce836a5193e8649299790e6f9b86c64794ca041",
        "7faacacc5a2bdd8b06ec62e8aa7662e020426560"
    ],
    "NekoWidget/Shared/Sharing/MomentSharingCore.swift": [
        "4fe26da7b2b9cab8e5edd2ea0614c0c1f4581cff",
        "540f208fdcfc6b0c3d89aa527af0546636995752"
    ],
    "NekoWidget/Shared/Sharing/MomentSharingStore.swift": [
        "3298079f00d1525fbcc8f1473e8aab2a06fd6c34",
        "566ceab07f5b759f48bb9a99b0776755504f5079"
    ],
    "NekoWidget/SharingService/migrations/0032_moderation_resolution.sql": [
        "0000000000000000000000000000000000000000",
        "37221fcee436a87b38d9858afb1c4442b98f9778"
    ],
    "NekoWidget/SharingService/scripts/billing-sponsorship-local-drill.mjs": [
        "ba673e772c1239747b325393af315d4138126b43",
        "2fb8df62521efc1c554b6083695d238562b7458f"
    ],
    "NekoWidget/SharingService/scripts/staging-config.node-tests.mjs": [
        "0cf5c0eeee8cd44af93b28ac205a527735544bca",
        "66c5fa922690035a3ad0dffbb84fa4fc17e2ded2"
    ],
    "NekoWidget/SharingService/src/family-records.ts": [
        "577bbfbd71302fb28b9df09741bd09332d7e4990",
        "43969741a346f65ae2e8b34ff0e7611495e54fcc"
    ],
    "NekoWidget/SharingService/src/index.ts": [
        "55b3b5131ccf67df8f5e167abbdeaf216991ab72",
        "6ef6f77789f9cf4e93ba341c1a405b51e33a8c48"
    ],
    "NekoWidget/SharingService/src/moderation-operator-console.ts": [
        "4ab861f87d096387a0d1ae84d224d7842854e99b",
        "0943d4d7cbe8613429570c49d4646df4282aa4c2"
    ],
    "NekoWidget/SharingService/src/moderation-operator-triage-local.ts": [
        "e3f300e141418cf7b0ff5a3824589479d6fbdc00",
        "4417406391bed3a7be308ebf275a2191b53c7fee"
    ],
    "NekoWidget/SharingService/src/moderation-owner-console.ts": [
        "0400b6856d111f48c13b1608c668f76b60fe26df",
        "ed14463d049c71a71eaf7d24d9022011e25cb89d"
    ],
    "NekoWidget/SharingService/src/moderation-resolution-local.ts": [
        "0000000000000000000000000000000000000000",
        "dc8f9086b588f6ed5b4a1d68126028056ed63b47"
    ],
    "NekoWidget/SharingService/src/moments.ts": [
        "795152141fb9061535727151cebeface7624f75a",
        "9099b1bfaa3080df2896462fed7efcedcf66b482"
    ],
    "NekoWidget/SharingService/test/billing-sponsorship-local-drill.node-tests.mjs": [
        "1db4e89ea35816c40f92c53dc8968340cd5cfdbe",
        "b19220d345e266cb69fb808ed4420f4b37b5deb5"
    ],
    "NekoWidget/SharingService/test/fixtures/moderation-operator.ts": [
        "d9896f894d489ed119a94e38f817f4d79b163d94",
        "0d38eb7e8297f2a580fd9141117e90ed8f84422a"
    ],
    "NekoWidget/SharingService/test/fixtures/moderation-resolution.ts": [
        "0000000000000000000000000000000000000000",
        "cc3dd2374341ff3af4eda193ffb999c450bad0fd"
    ],
    "NekoWidget/SharingService/test/moderation-operator-triage.integration.test.ts": [
        "4bc5039cd3ddd84fb78161069a1fc552fe3e1bcc",
        "7efabe76a4cc06203e915c44db73c15f2596e8e0"
    ],
    "NekoWidget/SharingService/test/moderation-resolution.integration.test.ts": [
        "0000000000000000000000000000000000000000",
        "6ef6bdb6b88612816b02fbcb423ec7b718de56c5"
    ],
    "NekoWidget/SharingService/test/moments.integration.test.ts": [
        "1a8280130e24fa07c71ba7000d030218e2dac375",
        "5953eddb0753cc4c591e58a64b6c03e66e43e161"
    ],
    "NekoWidget/ci/test-app-store-screenshot-workflow.py": [
        "afd713b100858f4d2a0550df3bb43b81c8e522ac",
        "b78922e7115223a21b5db6bc4c9f3ac0c80a402b"
    ],
    "NekoWidget/ci/test-background-moment-refresh.py": [
        "a66d25a884c69c10eab3913560f1aecb550027de",
        "cdb5d0f8990e8419eebc67a00ad845d7fc0c842f"
    ],
    "NekoWidget/ci/test-family-window-widget-boundaries.py": [
        "07f10dd0faf855a81fd17b8ce1e07b0eaf31ef35",
        "93ab8c7f314fa612e71d58bf72168d13f3767bf7"
    ],
    "NekoWidget/ci/verify-moment-sharing-core.swift": [
        "9f695d4adeb93384ce713a06fb0e0da0d8b3759f",
        "9c41aeddf0b13a62715305739cec9fdcf84f6d95"
    ],
    "NekoWidget/ci/verify-moment-sharing-presentation.swift": [
        "c8ea1c6461d8466449d1b361b9ee872945a38e8d",
        "5a379006a90cc70e48cdc8812b705fc0c43e648f"
    ]
}
MODERATION_RESOLUTION_PATHS = frozenset(MODERATION_RESOLUTION_BLOBS)
MODERATION_RESOLUTION_MODIFIED_PATHS = frozenset((
    'NekoWidget/NekoWidget.xcodeproj/project.pbxproj',
    'NekoWidget/NekoWidget/App/NekoWidgetApp.swift',
    'NekoWidget/NekoWidget/Services/FamilyRecordClient.swift',
    'NekoWidget/NekoWidget/Services/MomentBackgroundRefreshService.swift',
    'NekoWidget/NekoWidget/Services/MomentSharingAPIClient.swift',
    'NekoWidget/NekoWidget/Services/MomentSharingCoordinator.swift',
    'NekoWidget/NekoWidget/Services/PrivateWindowCoverPhotoService.swift',
    'NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift',
    'NekoWidget/NekoWidget/Services/WidgetCacheBuilder.swift',
    'NekoWidget/NekoWidget/ViewModels/AppViewModel.swift',
    'NekoWidget/NekoWidget/ViewModels/MomentSharingViewModel.swift',
    'NekoWidget/NekoWidget/Views/FamilyRecordView.swift',
    'NekoWidget/NekoWidget/Views/FamilyWindowView.swift',
    'NekoWidget/NekoWidget/Views/MomentSharingPresentation.swift',
    'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift',
    'NekoWidget/NekoWidgetWidget/NekoWidgetEntry.swift',
    'NekoWidget/NekoWidgetWidget/WidgetCacheImageLoader.swift',
    'NekoWidget/NekoWidgetWidget/WidgetManifestReader.swift',
    'NekoWidget/Shared/AppGroup/SharedContainer.swift',
    'NekoWidget/Shared/Sharing/MomentSharingCore.swift',
    'NekoWidget/Shared/Sharing/MomentSharingStore.swift',
    'NekoWidget/SharingService/scripts/billing-sponsorship-local-drill.mjs',
    'NekoWidget/SharingService/scripts/staging-config.node-tests.mjs',
    'NekoWidget/SharingService/src/family-records.ts',
    'NekoWidget/SharingService/src/index.ts',
    'NekoWidget/SharingService/src/moderation-operator-console.ts',
    'NekoWidget/SharingService/src/moderation-operator-triage-local.ts',
    'NekoWidget/SharingService/src/moderation-owner-console.ts',
    'NekoWidget/SharingService/src/moments.ts',
    'NekoWidget/SharingService/test/billing-sponsorship-local-drill.node-tests.mjs',
    'NekoWidget/SharingService/test/fixtures/moderation-operator.ts',
    'NekoWidget/SharingService/test/moderation-operator-triage.integration.test.ts',
    'NekoWidget/SharingService/test/moments.integration.test.ts',
    'NekoWidget/ci/test-app-store-screenshot-workflow.py',
    'NekoWidget/ci/test-background-moment-refresh.py',
    'NekoWidget/ci/test-family-window-widget-boundaries.py',
    'NekoWidget/ci/verify-moment-sharing-core.swift',
    'NekoWidget/ci/verify-moment-sharing-presentation.swift',
))
MODERATION_RESOLUTION_IMMUTABLE_BLOBS = {
    ".github/workflows/ios-build.yml": "5e8de065dc2c11a0085d9c04cf5e2462f3a98f90",
    ".github/workflows/ios-ui-diagnostic.yml": "862c2d00497dd20349440edd1010c5633971684e",
    ".github/workflows/preservation-service.yml": "8bef1a5e40cd3cb1da4c6780e369530bfb77ce99",
    ".github/workflows/sharing-service.yml": "8038107503651173741b1502aa3e836a2cb2790a",
    ".github/workflows/testflight.yml": "a7025c9d71bd20a43765df7ce9e52b00412b02c6",
    "NekoWidget/PreservationService/package-lock.json": "21124c4a904cac48b81253276b723c845c3cb308",
    "NekoWidget/PreservationService/package.json": "5af1d4ce4e5633db6b508ef10c8f7919245fe085",
    "NekoWidget/SharingService/migrations/0003_append_only_moments.sql": "751f131b511cdd5dab52bada39cebee4c4e714e9",
    "NekoWidget/SharingService/migrations/0012_moderation_case_lifecycle.sql": "8ead7ad4aa37849ce85c7bd0eaf73bc777fa0f1f",
    "NekoWidget/SharingService/migrations/0013_moderation_operator_control_plane.sql": "18001937269dc39abcb6e123dc227e686927c10d",
    "NekoWidget/SharingService/migrations/0014_moderation_evidence_ledger.sql": "e68eec69b1e91a40352f0c849d40b02ab8ff9add",
    "NekoWidget/SharingService/migrations/0015_moderation_operator_routes.sql": "e25d6e6078e5fba09fa629badb13ee2e5b52fccd",
    "NekoWidget/SharingService/migrations/0016_moderation_operator_access_audit.sql": "a99ff8f96b252a10b2926495c710fef3f2231af5",
    "NekoWidget/SharingService/migrations/0017_moderation_operator_enrollment_trust.sql": "a508ca77ec3e23ee0981d7f8f56780444d2ec187",
    "NekoWidget/SharingService/migrations/0018_moderation_operator_case_reference_binding.sql": "662edd000130325944440352a44e48702f6596ec",
    "NekoWidget/SharingService/migrations/0030_moderation_advisory_jobs.sql": "9eccf8ef17e074b90505126ff25c49c2afeeff31",
    "NekoWidget/SharingService/migrations/0031_moderation_owner_flow.sql": "dca28e3506c7cbfb0347961370b73804da2fcbf9",
    "NekoWidget/SharingService/package-lock.json": "33b3fad11913776e790374c165bea00ce938232f",
    "NekoWidget/SharingService/package.json": "acba8c0d598a0ae9ba32e9169fc9ec49dac74ee6",
    "NekoWidget/SharingService/scripts/moderation-bound-review-lib.mjs": "55ad1ceb205fddd5d3e4f85354625a563083a3a4",
    "NekoWidget/SharingService/scripts/moderation-report-lib.mjs": "1450993f3bd0183c6faf8cab9919effea37689a9",
    "NekoWidget/SharingService/scripts/moderation-report-tool.mjs": "f6e5603be92fc8bef73e2b7f97170418fd24d579",
    "NekoWidget/SharingService/src/encoding.ts": "80953281b1d4823bcca2728b2490d4083f69f700",
    "NekoWidget/SharingService/src/moderation-evidence-export.ts": "baea9219c50f1d857f09a8771110e09a5086b8c1",
    "NekoWidget/SharingService/src/moderation-operator-auth.ts": "64946255c70caeef181699b51e12c8bb4c0c2970",
    "NekoWidget/SharingService/src/moderation-operator-case-reference.ts": "24201118902d513b7ecf4706a9367d00716f4d29",
    "NekoWidget/SharingService/src/moderation-operator-identity.ts": "8f18c5a99be3218182d743ceee14b627456105cc",
    "NekoWidget/SharingService/src/moderation-operator-webauthn.ts": "33b4201b20fb7077815e3dbe6b2aac23f5ee1aee",
    "NekoWidget/SharingService/src/moderation-operator-worker.ts": "6e72b99b16a093f7f83b0d13fe50e6e7ad57b7ec",
    "NekoWidget/SharingService/src/moderation-owner-local.ts": "4fa477e34b456d5a26e4713df0f4e13a55495080",
    "NekoWidget/SharingService/src/moderation-review-source.ts": "96fff2fdbc641f79089f7b6e35a007ad9c5b3192",
    "NekoWidget/SharingService/test/moderation-bound-review.node-tests.mjs": "5ac92957287a6d11c22c5f0275ea68f5dcec493c",
    "NekoWidget/SharingService/test/moderation-report-tool.node-tests.mjs": "d915e3dcb89c78988d823dc380e04d599a3a3486",
    "NekoWidget/SharingService/test/moderation-report-windows-boundary.node-tests.mjs": "de598d77063b3e177a68175913c8e4bdb19f0dd9",
    "NekoWidget/SharingService/test/moderation-review-source.test.ts": "f862d8d385042c3ba6bc151e6eb60b1fb313e122",
    "NekoWidget/SharingService/test/setup.ts": "9d7bef258a554d026d8253159997bd3e154415b2",
    "NekoWidget/SharingService/vitest.config.ts": "4f676f517cb2481e5ad6cc076457e18dd9180a9a",
    "NekoWidget/SharingService/wrangler.jsonc": "66333343d7aeb71bb64c1de76ba5205d82989f25",
    "NekoWidget/SharingService/wrangler.moderation-operator.disabled.jsonc": "da7c48551cd1db4f90033ac01d6285cd135a5b2e",
    "NekoWidget/ci/run-sharing-runtime-matrix.sh": "875b4e1e1cf3cb084a164a9df09ee08f6ef85164",
    "NekoWidget/ci/run-simulator-smoke.sh": "077161146c780ae191abcf3bb39408f0a596b154",
    "NekoWidget/ci/validate-sharing-release.py": "ea80e02c35ecff1bf6a64f0e8e49b552e34583e8",
    "NekoWidget/ci/validate-sharing-runtime-self-test.py": "8a49ea121717b26ee5a21e16d835ab4742907cea"
}
MODERATION_RESOLUTION_IMMUTABLE_PATHS = frozenset(MODERATION_RESOLUTION_IMMUTABLE_BLOBS)

FULL_SCOPE = "full-v1"
PHOTO_SCOPE = "photo-ui-v1"
OFFICIAL_SCOPE = "official-ui-v1"
COMBINED_SCOPE = "photo-official-ui-v1"
WIDGET_BEHAVIOR_SCOPE = "widget-behavior-v1"
WIDGET_LAYOUT_SCOPE = "widget-layout-v1"
WIDGET_STYLE_SCOPE = "widget-style-v1"
CI_SELECTION_SCOPE = "ci-selection-v1"
APP_VIEW_SCOPE = "app-view-ui-v1"
APP_DATA_SCOPE = "app-private-data-ui-v1"
BILLING_LOCAL_PREPARATION_SCOPE = "billing-local-preparation-v1"
LOST_CAT_PHOTO_SCOPE = "lost-cat-photo-ui-v2"
LOST_CAT_UX_SCOPE = "lost-cat-photo-ui-v3"
EVACUATION_SCOPE = "reviewed-evacuation-ui-v1"
CARE_HANDOFF_SCOPE = "reviewed-care-handoff-ui-v1"
TOOL_CAT_AUTOFILL_SCOPE = "reviewed-tool-cat-autofill-v1"
TOOL_CANDIDATE_REFRESH_SCOPE = "reviewed-tool-candidate-refresh-v1"
JOURNAL_IDENTITY_SCOPE = "reviewed-journal-identity-v1"
RESTORE_PAGES_SCOPE = "reviewed-selected-restore-pages-v1"
SAVE_SETTINGS_LIST_RACE_SCOPE = "reviewed-save-settings-list-race-v1"
VET_SAVED_CAT_SCOPE = "reviewed-vet-saved-cat-ui-v1"
MEMBERSHIP_COPY_SCOPE = "reviewed-membership-copy-ui-v1"
PRESERVATION_USAGE_SCOPE = "reviewed-preservation-usage-ui-v1"
MEMBERSHIP_TOOLS_SCOPE = "reviewed-membership-tools-v1"
TOOLS_HUB_SCOPE = "reviewed-tools-hub-ui-v1"
WINDOW_HUB_SCOPE = "reviewed-window-hub-ui-v1"
FAMILY_WINDOW_UI_SCOPE = "family-window-ui-v2"
REPORT_REPLY_ENTRY_SCOPE = "reviewed-report-reply-entry-ui-v1"
REPORT_REPLY_ENTRY_DIGESTS = {'NekoWidget/NekoWidget/Views/FamilyWindowView.swift': ('dc63d1f7f110a78be2c37efa095dce8afdf4a819daa33292c0530765348ab441', 'a34c5b564949956aa3e53e8add683f1a2471440bc988e25aac9509d0c9ef4a2c'), 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('b2c0b484207e5f0ab6b0906deb7fa06ca577bf3a3ba41dd375e586f1c0381754', '8a9658354055524d71673806cce28c9738956bf2ebe277b682e6933dbc1e31bf'), 'NekoWidget/ci/moderation-v2-readiness.json': ('845cc1383f0761c56e550727b4057a9f17f2119a9bcb0c6ca669c9dfe6ca0e73', '631087d5b28f77262eb8ebe847bb9451905f443d3d1f1895e86e6c4e96768df4'), 'NekoWidget/ci/verify-moderation-readiness.mjs': ('9bf1fe4c298c59195beabd0a53ee53de3f41f883fd8e656a2182dfbbd82e0f08', '3b90b7f2ef85e523280cde1fdb6870424b22a489d9cd2d5985ecc04ecbfa0dca'), 'NekoWidget/ci/test-moderation-readiness.mjs': ('e4428b19275ada511d7e71c4a937ae5c85031e9d32fec7b5202eda543807381e', '498b20baf356af37c43e9e5afa732f785fb1fcc5c9556fc7d634ad195c9b2169')}
REPORT_RUNTIME_CONTINUATION_DIGESTS = {'NekoWidget/SharingService/scripts/check-staging-runtime.mjs': ('4f6a488305d896150cf3948cc04f5c88efd5bb84310d8aa12145770d97f7d2c8', 'e24bda3cb8b213437324fdd25636834713d5f031af05f9a707fca220fc3d8881'), 'NekoWidget/SharingService/scripts/staging-runtime-check-lib.mjs': ('84ca42bad89ce8e0319e7f432c7ba7eb360d684f4af9aefa2f531de4989138f0', 'c20a8c11e68160baef0c44d3c7af952d1191af32e1a4be12f351f7f527fd1289'), 'NekoWidget/SharingService/test/staging-runtime-check.node-tests.mjs': ('4ffbf6f4c48a0cca3288afa44cbdaf2270b834500c1d0a7310d3eb254ccd63b8', '4be02d23ec4cd9cfb91196f50b817728a3fea7f1590d921f8767d98a6f005f15'), 'NekoWidget/ci/moderation-v2-readiness.json': ('631087d5b28f77262eb8ebe847bb9451905f443d3d1f1895e86e6c4e96768df4', '98fe21a672c37d8708f2348eb64d5c8f97f3da0328e74b58b465d3d2e8aae9b9')}
REPORT_RUNTIME_ORDER_DIGESTS = {'.github/workflows/testflight.yml': ('c72baf8dd852ba74ee40f9b09a10676d4b20c58cca21a5ee1d78df35a7c475b2', '240e699377bf0e0570f09094969cdba4da8f251927c03af3ab6f501342e4d270'), 'NekoWidget/ci/test-media-staging-release-config.py': ('9c0b73e48fb179dc97d129212475acc2bf679cc9c04430599eb115736eedaab7', '722b5037c7ce39d95379c46a34e69d54e8a7c934d5907bcafb067fd2ef2f0bcf'), 'NekoWidget/ci/moderation-v2-readiness.json': ('98fe21a672c37d8708f2348eb64d5c8f97f3da0328e74b58b465d3d2e8aae9b9', 'c0327eb9eea1126aefdd81fe6b125f37a5927ac61d075ff6830e34ca9f793a7e')}
REPORT_REPLY_ENTRY_TESTS = tuple("NekoWidgetUITests/MomentDeliveryComposerUITests/" + name for name in (
    "testReportReplyEntryIsVisibleBeforeScrollingAndOpensSavedReply",
    "testReportReplyEntryRemainsVisibleWithLargestText",
    "testReportResponsesUseFixedTemplatesAndRecoverFromEmptyOrFailure",
    "testReportResponsesExpireAndClearWhenIdentityChanges",
))
REVIEWED_FAMILY_EXPORT_SCOPE = "reviewed-family-export-v1"
# This one frozen evidence-maintenance batch is plan-only, never iOS evidence.
# Deliberately absent from SCOPES and native/release scope lookup.
CI_EVIDENCE_SCOPE = "ci-evidence-maintenance-v1"
CI_EVIDENCE_PATHS = frozenset("NekoWidget/ci/" + name for name in (
    "plan-ios-ci.py", "test-plan-ios-ci.py", "ios_ci_scope.py",
))
# Full before/after sources against main 41e64ce. Only this exact literal is
# canonicalized for the selector's self digest; no workflow/product exception.
CI_EVIDENCE_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "11b0580d2b94e26001d0df54cad45ad52b89b6c93e44f4811c7bd784916c68f5",
        "70b5a26cc7fdafc087032e00db4486e45effa121bb0cbce5fc06dee76cfdc016"
    ],
    "NekoWidget/ci/plan-ios-ci.py": [
        "367bd2ee2e01b6cf9a21aa17834c1ba91efcfa23e0f21df16a936b99f62c21e9",
        "6c5b35975a2dcbf9d798ad9a864395caa3d96d8e7d9a8c53c488786eb640c273"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "b1f912925dad23023c60d5e42a8ca217bd9ae58edd8336fee9074dded8cba225",
        "37fc742e9f05db41979af912cc9ec62f0e53e68a23a4d8da5eec7d2e6b6dd6da"
    ]
}
REVIEWED_APP_SCOPE = "reviewed-app-ui-v1"
ARCHIVE_PICKER_SCOPE = "archive-picker-ui-v1"
# v2 also covers the reviewed Photos sections and their existing fixture.
# The version separates its nine required operations from v1's seven-test proof.
REVIEWED_MEMORY_SCOPE = "reviewed-memory-read-ui-v2"
REVIEWED_MEMORY_FAMILY_SCOPE = "reviewed-memory-read-ui-v3"
REVIEWED_CAT_NOTE_SCOPE = "reviewed-cat-note-ui-v1"
REVIEWED_PHOTO_ACTIONS_SCOPE = "reviewed-photo-actions-ui-v1"
REVIEWED_MEMBERSHIP_OFFER_SCOPE = "reviewed-membership-offer-ui-v1"
PRESERVATION_EXPORT_SCOPE = "reviewed-preservation-export-v1"
REVIEWED_PURCHASE_CATALOG_SCOPE = "reviewed-purchase-catalog-v1"
REVIEWED_MEMBERSHIP_STATE_SCOPE = "reviewed-membership-state-v1"
REVIEWED_MEMBERSHIP_MANAGEMENT_SCOPE = "reviewed-membership-management-v1"
REVIEWED_MEMBERSHIP_ACCESS_SCOPE = "reviewed-membership-access-v1"
REVIEWED_DELIVERY_MEMBERSHIP_SCOPE = "reviewed-delivery-membership-v1"
REVIEWED_WINDOW_SUPPORT_SCOPE = "reviewed-window-support-resume-v1"
REVIEWED_RECORD_PORTABILITY_SCOPE = "reviewed-record-portability-v1"
REVIEWED_MANAGED_PRESERVATION_SCOPE = "reviewed-managed-preservation-app-v6"
OWNER_CLOUD_SCOPE = "reviewed-owner-cloud-v1"
OWNER_CLOUD_BLOBS = {
    ".github/workflows/sharing-service.yml": [
        "8038107503651173741b1502aa3e836a2cb2790a",
        "7dda83f373dbf254c0c5d2931a2a1834d1f6a8b6"
    ],
    ".github/workflows/testflight.yml": [
        "a7025c9d71bd20a43765df7ce9e52b00412b02c6",
        "49bfdbeb810ba6242129d5096f68fe2cba7c9a7d"
    ],
    "NekoWidget/SharingService/migrations/0035_moderation_owner_scope_adoption.sql": [
        "0000000000000000000000000000000000000000",
        "06be80f53139fd5207267bc68fa7667fe155138d"
    ],
    "NekoWidget/SharingService/migrations/0036_moderation_owner_report_key.sql": [
        "0000000000000000000000000000000000000000",
        "8ce77e36683f5cf2fac097a59e63b419b946c77f"
    ],
    "NekoWidget/SharingService/package.json": [
        "041348065c85deec3879e55b4b97ef879118061c",
        "90d7506579c8f9b084f85723a6a5d69cc3a7919f"
    ],
    "NekoWidget/SharingService/scripts/billing-sponsorship-local-drill.mjs": [
        "752739de541931d4a297f2f41b401995a305f114",
        "42819095df17e1a1c4495375d80b21ad444cd8f2"
    ],
    "NekoWidget/SharingService/scripts/moderation-operator-local-server.mjs": [
        "b553242b87a8d840b3e9b0fe275b1537dd7b1db8",
        "9a3c17399cc8376d38181a1488aeb2971be71ee3"
    ],
    "NekoWidget/SharingService/scripts/moderation-operator-local-start.mjs": [
        "b449060cd19dc7be16ef9203dc8a2c88d0674bea",
        "1c363978bfbb2ac634d68cda2673f3b9e903401a"
    ],
    "NekoWidget/SharingService/scripts/moderation-operator-staging-start.mjs": [
        "0000000000000000000000000000000000000000",
        "ac21d7504d5a23b3b4c1e8af5aaaa8db55d005d9"
    ],
    "NekoWidget/SharingService/scripts/moderation-owner-file-transport.mjs": [
        "0000000000000000000000000000000000000000",
        "8af7637ce09f5b1d5896fff888a0aa849f6349b4"
    ],
    "NekoWidget/SharingService/scripts/moderation-owner-key-check-broker-windows.ps1": [
        "0000000000000000000000000000000000000000",
        "7e5acf2dc10e752be2002b55d9b1e088041ce1d1"
    ],
    "NekoWidget/SharingService/scripts/moderation-owner-key-check-client-windows.ps1": [
        "0000000000000000000000000000000000000000",
        "c94dc9e898df16770e17ade96441da5dc3ee82a8"
    ],
    "NekoWidget/SharingService/scripts/moderation-owner-r2-transport.mjs": [
        "0000000000000000000000000000000000000000",
        "db7a06b4ebf100783a33814125125444dc405b36"
    ],
    "NekoWidget/SharingService/scripts/moderation-staging-keygen-windows-security.ps1": [
        "fa1f15ba3c59cf5dbc6bf3dcbf13038c9cb897c6",
        "6054a7ed5d1bc34ebce6d661f433bec14090b1fd"
    ],
    "NekoWidget/SharingService/scripts/staging-config.node-tests.mjs": [
        "a6741326e1bc181ed8f111c45a34eeea4b21337b",
        "dd9955e2674f1a90895fe4454312a86c2f589270"
    ],
    "NekoWidget/SharingService/src/moderation-operator-auth.ts": [
        "64946255c70caeef181699b51e12c8bb4c0c2970",
        "6d7515ff9195a8a5044be05581119a66b2dd013d"
    ],
    "NekoWidget/SharingService/src/moderation-operator-console.ts": [
        "0943d4d7cbe8613429570c49d4646df4282aa4c2",
        "d146eb25e4ad7cbcdf69ae75d567547edda0bc09"
    ],
    "NekoWidget/SharingService/src/moderation-operator-enrollment-console.ts": [
        "6863550c050009531a770cea47e930655c53d301",
        "89d0355a1e9a84dd41b7c0726d154aa9b5903dec"
    ],
    "NekoWidget/SharingService/src/moderation-operator-enrollment-local.ts": [
        "4e84b94dcd619fe41101790cfda295151e3793de",
        "81e3f4b87e1850af1de6d0ae62752b3e9236b04b"
    ],
    "NekoWidget/SharingService/src/moderation-operator-host-local.ts": [
        "dcdaefbf73b81a7240c4c5e93f11c17dc4d8508f",
        "f309d20497ba8ef767816537f26ae777e360a613"
    ],
    "NekoWidget/SharingService/src/moderation-operator-identity.ts": [
        "8f18c5a99be3218182d743ceee14b627456105cc",
        "5925eaa6c298805040a3fb73b00537491d2a85f8"
    ],
    "NekoWidget/SharingService/src/moderation-operator-request.ts": [
        "ef9f4df26f590a46477207e38f6854169f2d5ac8",
        "206edfb8e429474547eb1901331eb108ed56a40b"
    ],
    "NekoWidget/SharingService/src/moderation-operator-triage-local.ts": [
        "4417406391bed3a7be308ebf275a2191b53c7fee",
        "46e2a411f3cf2d4b19fcaea7364acf2533d6a0d9"
    ],
    "NekoWidget/SharingService/src/moderation-operator-webauthn.ts": [
        "33b4201b20fb7077815e3dbe6b2aac23f5ee1aee",
        "5eb121f2ffa0b287f49fa8f85b32d4b00d99a985"
    ],
    "NekoWidget/SharingService/src/moderation-owner-console.ts": [
        "ed14463d049c71a71eaf7d24d9022011e25cb89d",
        "70943d090d43875ba6b6df1ae0564e06b00912a9"
    ],
    "NekoWidget/SharingService/src/moderation-owner-local.ts": [
        "4fa477e34b456d5a26e4713df0f4e13a55495080",
        "2290a82b3036676888fe89448826f27e43696057"
    ],
    "NekoWidget/SharingService/src/moderation-owner-scope-adoption.ts": [
        "0000000000000000000000000000000000000000",
        "17c4481058164263f145e722901f4a7badf9ad88"
    ],
    "NekoWidget/SharingService/src/moderation-report-key-policy.ts": [
        "0000000000000000000000000000000000000000",
        "d78b6d7e1bd5be2673dd8164c66617f1f8d67477"
    ],
    "NekoWidget/SharingService/src/moments.ts": [
        "9099b1bfaa3080df2896462fed7efcedcf66b482",
        "a65fd9f9519ae6d88446dbaa00c53a2df5573911"
    ],
    "NekoWidget/SharingService/test/fixtures/moderation-enrollment.ts": [
        "cc35df78798fa49bbd33aa46ad0b4dc231554eb4",
        "3a183a123b29b87efab96e422213bf5abc1d6a76"
    ],
    "NekoWidget/SharingService/test/moderation-operator-auth.integration.test.ts": [
        "cef7205cdf6498aabc3f5fb945242c084de48a42",
        "41aa20337bc24ab76af32baede0c8d5be81e96f9"
    ],
    "NekoWidget/SharingService/test/moderation-operator-enrollment-console.node-tests.mjs": [
        "0000000000000000000000000000000000000000",
        "909b7365c0eeff648c89a3f0957cf3cc3365dec2"
    ],
    "NekoWidget/SharingService/test/moderation-operator-enrollment-local.test.ts": [
        "058375c60e54da29d28cbdaaed6ee16602dec7cf",
        "a94dad62899f9573d478e8dd20384590ed3f12fc"
    ],
    "NekoWidget/SharingService/test/moderation-operator-webauthn.test.ts": [
        "6424368e592cf8cd74c8f00ab80a79b0839d41a3",
        "02cfe5a0ab0d044a4149b18ad0acd598adc2d5b2"
    ],
    "NekoWidget/SharingService/test/moderation-owner-file-transport.node-tests.mjs": [
        "0000000000000000000000000000000000000000",
        "1210929a41f972e34234a741d5146b7aa8fb2ee7"
    ],
    "NekoWidget/SharingService/test/moderation-owner-r2-transport.node-tests.mjs": [
        "0000000000000000000000000000000000000000",
        "d7290bfea54f5e22364e5c8c4210919870f2762c"
    ],
    "NekoWidget/SharingService/test/moderation-owner-report-key.node-tests.mjs": [
        "0000000000000000000000000000000000000000",
        "87de21a869f346c7a6d7488aa1ec4ac78cfd32e5"
    ],
    "NekoWidget/SharingService/test/moderation-owner-scope-adoption.test.ts": [
        "0000000000000000000000000000000000000000",
        "250802dc0bc9be0c741aff43560f2ef9b210af02"
    ],
    "NekoWidget/SharingService/test/moderation-owner.integration.test.ts": [
        "264ff54d275ddab79ad7adf46ff4141036e13e8c",
        "e4cf0f6978fafb2234acad81eca26d45441e00c7"
    ],
    "NekoWidget/ci/moderation-client-rollout-policy.json": [
        "957c3f0bb497fe1c00a8249e688d43ff598e157d",
        "2cdbb3bd1d1a07f927ef735d613be08ed2b449f9"
    ],
    "NekoWidget/ci/moderation-v2-readiness.json": [
        "0000000000000000000000000000000000000000",
        "6fa75329d05f69e83f88e1ae360d8da61f999bb3"
    ],
    "NekoWidget/ci/moderation_readiness.py": [
        "0000000000000000000000000000000000000000",
        "a1de07dace40174194e2f07ef08ba1f4bee3a7e7"
    ],
    "NekoWidget/ci/test-media-staging-release-config.py": [
        "9c760456b5d00b9171602f7011796be2ef64254b",
        "5a247a1f9f08ebb72ebd254a139517bbe7b40e32"
    ],
    "NekoWidget/ci/test-moderation-readiness.mjs": [
        "0000000000000000000000000000000000000000",
        "0dfa9d141c0f564eaf4280dc9e4f9bc11977577d"
    ],
    "NekoWidget/ci/verify-moderation-readiness.mjs": [
        "0000000000000000000000000000000000000000",
        "4c805a4c6a46527b5ed3fa64231fcbd7394cefb9"
    ],
    "NekoWidget/ci/write-moderation-release-metadata.py": [
        "fc5273627a1c6e4da2d8aa30e0f96b893cec6232",
        "575a676fde3b47da1807a238273fe0d42128454f"
    ],
    "NekoWidget/docs/Media-Staging-TestFlight\u624b\u9806.md": [
        "afa152af83e6a2892b39a595bafa4bb62ab1904f",
        "aff8c09c81af9d6aa535fbcbc624061e10dd926d"
    ]
}
OWNER_CLOUD_PATHS = frozenset(OWNER_CLOUD_BLOBS)
OWNER_CLOUD_CORRECTION_BLOBS = {
    'NekoWidget/SharingService/migrations/0037_moderation_enrollment_counter_floor.sql': ('0000000000000000000000000000000000000000', 'd74e709a49237eac95873a1d21dbec579ee57391'),
    'NekoWidget/SharingService/scripts/billing-sponsorship-local-drill.mjs': ('42819095df17e1a1c4495375d80b21ad444cd8f2', '4c4ca0e81bb400cabf550731b31c188d34dcf2f2'),
    'NekoWidget/SharingService/scripts/staging-config.node-tests.mjs': ('dd9955e2674f1a90895fe4454312a86c2f589270', 'b793284c305b46630666b05d649430e0caa8ef72'),
    'NekoWidget/SharingService/test/billing-sponsorship-local-drill.node-tests.mjs': ('40d19dd20e58c182167c8ba9783ea05505bcebca', '391f65b03672192c06e56019ad0204ed9ce83ee9'),
    'NekoWidget/SharingService/test/moderation-resolution.integration.test.ts': ('6ef6bdb6b88612816b02fbcb423ec7b718de56c5', 'e39c1a0ff0a9f02c7387fec9605c45c8c8b21948'),
    'NekoWidget/ci/moderation-v2-readiness.json': ('6fa75329d05f69e83f88e1ae360d8da61f999bb3', 'e0714e26c3c16a8258f1514346e5e0d554698b13'),
    'NekoWidget/ci/test-public-policy-site.py': ('a1e65de9ed9492447c5f9d34c5733f0c752d533c', '4ff0b706c54f3ee68bb9b2fc0cd78299b2d06509'),
    'NekoWidget/ci/verify-moderation-readiness.mjs': ('4c805a4c6a46527b5ed3fa64231fcbd7394cefb9', '8cb3bdaad7d6b096c9c801a84fe7f7ed59b03b1e'),
    'NekoWidget/SharingService/test/fixtures/moderation-operator.ts': ('0d38eb7e8297f2a580fd9141117e90ed8f84422a', '9ec00b96f89706cf339cd935ded98ff6cc648e22'),
}
OWNER_CLOUD_CORRECTED_PATHS = OWNER_CLOUD_PATHS | frozenset(OWNER_CLOUD_CORRECTION_BLOBS)
OWNER_CLOUD_CORRECTION_TREE_SHA256 = "89ee4dfd25338a918303d4e36656f1a114e4d5d9a61d11ef0481d71c915d221f"
OWNER_CLOUD_CONTROLS = frozenset(('NekoWidget/ci/ios_ci_scope.py', 'NekoWidget/ci/plan-ios-ci.py', 'NekoWidget/ci/preflight-ci.py', 'NekoWidget/ci/release-testflight.py', 'NekoWidget/ci/test-ci-lanes.py', 'NekoWidget/ci/test-plan-ios-ci.py', 'NekoWidget/ci/test-preflight-ci.py', 'NekoWidget/ci/test-release-testflight.py', 'NekoWidget/ci/test-widget-ci-scope.py'))
OWNER_CLOUD_IMMUTABLE_TREE_SHA256 = '13544fd9144dcb91b986a5a4967cdfbc4e5eb199d6497a9af617b3f9e8321dc9'
INTERNAL_REPORT_SCOPE = "reviewed-internal-report-v1"
INTERNAL_REPORT_BLOBS = {
    "NekoWidget/NekoWidgetShareExtension/Info.Disabled.plist": [
        "de0f2444ca407aa22d5f77a95454403be23d7755",
        "25532e5357a4302a98a8160f8f13813b87e644c7"
    ],
    ".github/workflows/testflight.yml": [
        "49bfdbeb810ba6242129d5096f68fe2cba7c9a7d",
        "5d9d8d0d3c044eda28f1f84bf254db8b4ef403d1"
    ],
    "NekoWidget/NekoWidget/Info.plist": [
        "9f845d765a1e00521f0a0269f68c34a700e23bb0",
        "d232b8388cd0984305637420e760f2b2a1b831e1"
    ],
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift": [
        "8a54062ac6254b0a4232bd0264e00ddedf887126",
        "a42303b7b13a4e80e6b8aeb05c4a24c41787f0ab"
    ],
    "NekoWidget/NekoWidget/Views/FamilyWindowView.swift": [
        "64afd57a5a20687145745c4298e01e938084f64e",
        "0c11b353e54ed4acfe1848dbd848e44ee7f8cfa0"
    ],
    "NekoWidget/NekoWidgetShareExtension/Info.plist": [
        "702db21529957fd14d80061cbe828eaac878ee2b",
        "cf9ae3a48bf6ddf46b7d8eac53d1d838a88d7b44"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "20ddec85b8a34ec1369bf503adf0a6582e7dcd8a",
        "2840a806e909b6ccba37ac03470559ce651e03b8"
    ],
    "NekoWidget/NekoWidgetWidget/Info.plist": [
        "c99fa5698ec34744f7bcff4b5352e1f5f347b8ee",
        "838f19e55e15c7e45c72f31c8788c683b11300be"
    ],
    "NekoWidget/Shared/Sharing/SharingAPIConfiguration.swift": [
        "bd45d9c2a8638099887e7b564bd2299dc6bdb448",
        "838289603e84b6c770900831a2f608fa4d0d73d3"
    ],
    "NekoWidget/SharingService/scripts/check-staging-runtime.mjs": [
        "f370eb52f34bde7c769bbe08131f304937f15dad",
        "3360ab01843904cb6af0cca73ecfdf5104de8131"
    ],
    "NekoWidget/SharingService/scripts/staging-runtime-check-lib.mjs": [
        "da98dd72bbcfe8c83cf3b3addd46c8e7ccfaf3a3",
        "34719ddef978f486d0a57fc7ba73995feed182ac"
    ],
    "NekoWidget/SharingService/test/staging-runtime-check.node-tests.mjs": [
        "de55b2f46049ca00a6ba278a01fb1e53a067353f",
        "ef25fe8b60ac03e751e4e22a69945202fd441630"
    ],
    "NekoWidget/ci/internal_report_release.py": [
        "0000000000000000000000000000000000000000",
        "a2742099c9d19005df353f214c1cc27ea1479ca3"
    ],
    "NekoWidget/ci/moderation-v2-readiness.json": [
        "e0714e26c3c16a8258f1514346e5e0d554698b13",
        "c51f1c1148614c08c3a4a37aeaafd271729c506d"
    ],
    "NekoWidget/ci/release-testflight.py": [
        "2a86f9830adbb0163ae7d732f6282cfbd0f2df51",
        "ca9fab4d9da8bb6cd83338eb0734a50830131c7e"
    ],
    "NekoWidget/ci/test-internal-report-release.py": [
        "0000000000000000000000000000000000000000",
        "0fdcfca2c633f3dd5d48669a278236266c14952c"
    ],
    "NekoWidget/ci/test-limited-external-beta-reporting.py": [
        "37e722c19f5ab6531f996a25de9c23cbfdeceba6",
        "69a4a596977ed028dd5a64ff9675061ec3e9e8cc"
    ],
    "NekoWidget/ci/test-media-staging-release-config.py": [
        "5a247a1f9f08ebb72ebd254a139517bbe7b40e32",
        "ca98ccdd3d8a3bcea9243a2739fc3de82ba6d591"
    ],
    "NekoWidget/ci/test-release-testflight.py": [
        "37a2a730a189c42f53ac9700df06505f9968bc4a",
        "c10fc4a6eec29a9d98d71c44f048512cc2b32ebd"
    ],
    "NekoWidget/ci/test-verify-moderation-upload-payload.py": [
        "c9296d685f2b5abaed77938b7d7dcaf2fe0944dc",
        "efe8ecf88495439e49132d0c9d40b7354e29af06"
    ],
    "NekoWidget/ci/test-verify-signed-artifact-contents.py": [
        "c1d248509bac79948e18ca613dd795975f4078f7",
        "a9ea3bf67158f9b8f811670ab34c7a0b611dee1c"
    ],
    "NekoWidget/ci/verify-moderation-readiness.mjs": [
        "8cb3bdaad7d6b096c9c801a84fe7f7ed59b03b1e",
        "719cfcb942d78807b97bc38c47b4c5952e270b21"
    ],
    "NekoWidget/ci/verify-moderation-upload-payload.py": [
        "ca1ade0095d864a54b7253374836ffb17775dfc4",
        "43a0105eae358795fcf244e60871e46e502c1663"
    ],
    "NekoWidget/ci/verify-signed-artifact-contents.py": [
        "115c2d1e6e40343183a31840707475cf62485bf6",
        "38ea64b830557e89da2d1bc001c124ac957e8e80"
    ],
    "NekoWidget/ci/write-moderation-release-metadata.py": [
        "575a676fde3b47da1807a238273fe0d42128454f",
        "ba47e5f0a664f4058654769e8525454d145695bc"
    ]
}
INTERNAL_REPORT_PATHS = frozenset(INTERNAL_REPORT_BLOBS)
INTERNAL_REPORT_CONTROLS = frozenset(('NekoWidget/ci/ios_ci_scope.py', 'NekoWidget/ci/plan-ios-ci.py', 'NekoWidget/ci/preflight-ci.py', 'NekoWidget/ci/test-widget-ci-scope.py'))
INTERNAL_REPORT_IMMUTABLE_TREE_SHA256 = '3a9c9ef8d0fee18887338222a200a084b83b3862bd139212c86d4227ea727f61'
INTERNAL_REPORT_METADATA_REPAIR_BLOBS = {
    '.github/workflows/testflight.yml': '076fc195237fab83150d5ca6afaf57a46f2170e7',
    'NekoWidget/ci/release-testflight.py': '218f4f3e0d6862fef0c6c0f0f5769889e12da863',
    'NekoWidget/ci/test-release-testflight.py': '71283b1a47bae838dcb17e2dfd18c1c9a4d86004',
    'NekoWidget/ci/moderation-v2-readiness.json': 'c468264db0056dec7603e7c9f215fa081ab78df6',
}
INTERNAL_REPORT_METADATA_REPAIR_PATHS = frozenset(INTERNAL_REPORT_METADATA_REPAIR_BLOBS)
# Fixed product 14e1135; focused feedback remains separate from the required graph.
# The separately reviewed control must land on main before this route is used.
TOOL_STORAGE_SCOPE = "reviewed-tool-storage-completion-v1"
TOOL_STORAGE_PATHS = frozenset(('NekoWidget/NekoWidget/App/AppRootView.swift',
 'NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift',
 'NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift',
 'NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift',
 'NekoWidget/NekoWidget/Services/ToolPreservation.swift',
 'NekoWidget/NekoWidget/Views/ManagedPreservationView.swift',
 'NekoWidget/NekoWidget/Views/RestoredToolsView.swift',
 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift',
 'NekoWidget/PreservationService/migrations/0037_tool_snapshot_references.sql',
 'NekoWidget/PreservationService/src/documents.ts',
 'NekoWidget/PreservationService/src/index.ts',
 'NekoWidget/PreservationService/src/owner-d1-residue.ts',
 'NekoWidget/PreservationService/src/owner-quarantine-restore.ts',
 'NekoWidget/PreservationService/src/record-recovery-copy.ts',
 'NekoWidget/PreservationService/src/storage.ts',
 'NekoWidget/PreservationService/test/owner-deletion.test.ts',
 'NekoWidget/PreservationService/test/owner-quarantine-restore.test.ts',
 'NekoWidget/PreservationService/test/record-recovery-copy.test.ts',
 'NekoWidget/PreservationService/test/storage.integration.test.ts',
 'NekoWidget/PreservationService/test/tool-document.test.ts',
 'NekoWidget/PreservationService/test/tool-storage.integration.test.ts',
 'NekoWidget/PreservationService/test/tool-trial-resume-repair.integration.test.ts'))
TOOL_STORAGE_READINESS_PATH = "NekoWidget/ci/moderation-v2-readiness.json"

TOOL_PRESERVATION_SCOPE = "reviewed-tool-preservation-ui-v1"
TOOL_PRESERVATION_BLOBS = {'NekoWidget/NekoWidget.xcodeproj/project.pbxproj': ('ec3aa65cd43617a6b6a0e4f255b8f4386cd41b9e',
                                                     'd299764d0cc68f8c0b4af95f23c0ca91bb893007'),
 'NekoWidget/NekoWidget/App/NekoWidgetApp.swift': ('f76e457d6787d77462f5e9d6f612a023407cf872',
                                                   '6d9aeb2593c12bb6c0b0624e58936efa6fce5ff6'),
 'NekoWidget/NekoWidget/Services/CareHandoffStore.swift': ('b5e42d22994a646a79756e147053273b2540408e',
                                                           '250734b7b1eb8d9c073a920fe5b425cb2dfac228'),
 'NekoWidget/NekoWidget/Services/CatPreparednessStore.swift': ('c878f82c16074896837021a3f10193a961845675',
                                                               '02acc837965b38eac28e7f145d0c8de3464bd588'),
 'NekoWidget/NekoWidget/Services/EvacuationStore.swift': ('e2ccb44d3ae8f36beae808ac7eabde9f492114d6',
                                                          '01a1a9521c4f8a023331ca379de944bba8d326e1'),
 'NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift': ('213c8e93785b785635ec2d69618538e6450bb2e2',
                                                                    '9c7b25524d7be8644537c134a17a780c0da2ea3c'),
 'NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift': ('4f8b7f5b7518f59a012521e57b22cd51acb715d0',
                                                                         '70108a39bb5c49e5fb379e3ab9126b11d1aee8f4'),
 'NekoWidget/NekoWidget/Services/PhotoMemoryNoteExporter.swift': ('287e777c34e850b9d00e8f7f04edaeccc3f88a5e',
                                                                  '04a0a0a802aac3136b4c94aa4d7df537114b4242'),
 'NekoWidget/NekoWidget/Services/ToolPreservation.swift': ('0000000000000000000000000000000000000000',
                                                           'a64ef0a777e4cb447eb3797fd17a3400589c7690'),
 'NekoWidget/NekoWidget/Views/ManagedPreservationView.swift': ('3960967840c1520f840dc499c92e290020b04ab6',
                                                               '99a19b30543ab06e852f0e8370174f0d5250d0f4'),
 'NekoWidget/NekoWidget/Views/RestoredToolsView.swift': ('0000000000000000000000000000000000000000',
                                                         '81e811d42d82c9b212fd250ce98dd8e9ff63b8dc'),
 'NekoWidget/NekoWidget/Views/SettingsView.swift': ('a62cd558efd0a9b96eb28a362fa4d45815069c6b',
                                                    'a700baa54958e30e41d5e3455a94da83ee50bf61'),
 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('8fc872b2fcae3fa4649424d9ec7d20641ae5e9ee',
                                                               'b4cf25fdf60e3314bec5c6164241b1e703138c84'),
 'NekoWidget/PreservationService/src/contracts.ts': ('a3d351a8ffc7dd2aa901f00c500d932a60c81703',
                                                     'ddc776610a94f8e4f5f528febab3ce61d27de39b'),
 'NekoWidget/PreservationService/src/documents.ts': ('fd0c2556e397255101b279ab8b692f92c98d4d6c',
                                                     '1e3f97e2dd32b19fab2f2837667b23a8a5a6db33'),
 'NekoWidget/PreservationService/src/storage.ts': ('dddb89a26736e7580c69f5dd7cfd422adc5ccb92',
                                                   'f5c115e209a14d1b2902e3869ac3818200297bd2'),
 'NekoWidget/PreservationService/test/tool-document.test.ts': ('0000000000000000000000000000000000000000',
                                                               '9ba41668a56387a789e255e2f542a8be9cf97dbf'),
 'NekoWidget/PreservationService/test/tool-storage.integration.test.ts': ('0000000000000000000000000000000000000000',
                                                                          'c22e65649de4351e78087a544e2b7efb5bed9515'),
 'handoffs/2026-10-14-public-policy.json': ('4c7e6d9a4ce8bf933ee284f01b395f147a66c662',
                                            'bd47b7553954901a52ecd70bf0f00f3e015e9c3b')}
TOOL_PRESERVATION_PATHS = frozenset(TOOL_PRESERVATION_BLOBS)
TOOL_PRESERVATION_SOURCE = "14e113561c2543289256eb7168a4bba473e6bc68"
TOOL_PRESERVATION_CONTROLS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "preflight-ci.py", "release-testflight.py",
    "test-plan-ios-ci.py", "test-preflight-ci.py", "test-release-testflight.py"))
TOOL_PRESERVATION_IMMUTABLE_TREE_SHA256 = "6480dd5b2f1ca995cff087c5de62043afa4ddd84417764a47e9f6e1dec807b7d"
TOOL_PRESERVATION_ADDITIONS = frozenset(('NekoWidget/NekoWidget/Services/ToolPreservation.swift', 'NekoWidget/NekoWidget/Views/RestoredToolsView.swift', 'NekoWidget/PreservationService/test/tool-document.test.ts', 'NekoWidget/PreservationService/test/tool-storage.integration.test.ts'))
TOOL_PRESERVATION_IMMUTABLE = {'.github/workflows/ios-build.yml': '5e8de065dc2c11a0085d9c04cf5e2462f3a98f90',
 '.github/workflows/ios-ui-diagnostic.yml': '862c2d00497dd20349440edd1010c5633971684e',
 '.github/workflows/preservation-service.yml': '8bef1a5e40cd3cb1da4c6780e369530bfb77ce99',
 '.github/workflows/preservation-image-validator.yml': '60d26ce8d94730f7fa81eb09bb19d15f111b497f',
 '.github/workflows/sharing-service.yml': '7dda83f373dbf254c0c5d2931a2a1834d1f6a8b6',
 'NekoWidget/ci/run-sharing-runtime-matrix.sh': '875b4e1e1cf3cb084a164a9df09ee08f6ef85164'}
TOOL_PRESERVATION_IMMUTABLE_TREES = {'NekoWidget/Shared': 'a7b8d03f81a1ba7eee6a7689f6737b8e74ab3253',
 'NekoWidget/NekoWidgetWidget': 'ea9be13387a69bdc482a15e1533f17805767d6f6',
 'NekoWidget/SharingService': '6fe0cb54c58f4fa6504ea4398889c13adb827588',
 'NekoWidget/BillingVerificationService': 'd3be3620dd75ccf83331f9e4ea434ce760e51106',
 'NekoWidget/PreservationImageValidator': '7ba58342c98a0f69ab642a9d69ccf9eeb92491db',
 'NekoWidget/ci/fixtures': '909b481af565c2594b6dfb5cef0c81d158f30f13'}
TOOL_PRESERVATION_SERVICE_TREES = ('2c49f4f5985f49ee394426b89eb8bcec7bfe9910', 'fae9e52b364f3a4432992cbe76ba01c94c91a30c')
TOOL_PRESERVATION_PROJECT = "NekoWidget/NekoWidget.xcodeproj/project.pbxproj"
TOOL_PRESERVATION_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + method for method in (
    "testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity",
    "testManagedPreservationDisabledHidesEntries",
    "testManagedPreservationLostCopyResultShowsConfirmationAndStoredState",
    "testManagedPreservationMembershipLinkConsentAndRetry",
    "testManagedPreservationAccountDeletionRetainsReceiptAndCompletes",
    "testMembershipOfferExplainsExpiryWithoutChangingThePlan",
    "testMemoryNoteExportCancellationKeepsText",
    "testPersonalArchiveExportCancellationKeepsPhotoAndText",
))


TOOL_STORAGE_TESTS = TOOL_PRESERVATION_TESTS + (
    "NekoWidgetUITests/SoloMemoriesUITests/testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion",
)

SCOPES = (RESTORE_PAGES_SCOPE, SAVE_SETTINGS_LIST_RACE_SCOPE, JOURNAL_IDENTITY_SCOPE, TOOL_STORAGE_SCOPE, TOOL_PRESERVATION_SCOPE, INTERNAL_REPORT_SCOPE, OWNER_CLOUD_SCOPE, MODERATION_RESOLUTION_SCOPE, PRESERVATION_EXPORT_SCOPE, FULL_SCOPE, PHOTO_SCOPE, OFFICIAL_SCOPE, COMBINED_SCOPE,
          WIDGET_BEHAVIOR_SCOPE, WIDGET_LAYOUT_SCOPE, WIDGET_STYLE_SCOPE, CI_SELECTION_SCOPE,
          APP_VIEW_SCOPE, APP_DATA_SCOPE, BILLING_LOCAL_PREPARATION_SCOPE, LOST_CAT_PHOTO_SCOPE, LOST_CAT_UX_SCOPE, EVACUATION_SCOPE, CARE_HANDOFF_SCOPE, TOOL_CAT_AUTOFILL_SCOPE, TOOL_CANDIDATE_REFRESH_SCOPE, VET_SAVED_CAT_SCOPE, MEMBERSHIP_COPY_SCOPE, PRESERVATION_USAGE_SCOPE, MEMBERSHIP_TOOLS_SCOPE, TOOLS_HUB_SCOPE, WINDOW_HUB_SCOPE, FAMILY_WINDOW_UI_SCOPE, REPORT_REPLY_ENTRY_SCOPE, REVIEWED_FAMILY_EXPORT_SCOPE,
          REVIEWED_APP_SCOPE, ARCHIVE_PICKER_SCOPE, REVIEWED_MEMORY_SCOPE, REVIEWED_MEMORY_FAMILY_SCOPE,
          REVIEWED_CAT_NOTE_SCOPE, REVIEWED_PHOTO_ACTIONS_SCOPE, REVIEWED_MEMBERSHIP_OFFER_SCOPE, REVIEWED_PURCHASE_CATALOG_SCOPE, REVIEWED_MEMBERSHIP_STATE_SCOPE, REVIEWED_MEMBERSHIP_MANAGEMENT_SCOPE, REVIEWED_MEMBERSHIP_ACCESS_SCOPE, REVIEWED_DELIVERY_MEMBERSHIP_SCOPE, REVIEWED_WINDOW_SUPPORT_SCOPE, REVIEWED_RECORD_PORTABILITY_SCOPE, REVIEWED_MANAGED_PRESERVATION_SCOPE, ICON_SCOPE)
SHARING_JOB_PREFIX = "Sharing runtime self-test (iOS 18.5 / 26.2)"
LANES = ("runtime", "app-ui", "gallery-normal", "gallery-variants")
FULL_APP_UI_LANES = ("app-ui-solo-1", "app-ui-solo-2", "app-ui-other")
SOLO_ORIGINAL_METHODS = (
    'testAlbumCoversAndFavoritesRemainReachableWithLargestText',
    'testAlbumGroupedScanFailureDoesNotRemainPreparing',
    'testAlbumMemoReadFailureCanRetryAndKeepRecoveredMemoOnReturn',
    'testAlbumRelatedPhotoRoutesPreserveScopeAndReturnToOrigin',
    'testAlbumRootUpdatesAndPreservesFavoritesAndReflectionDestinations',
    'testCareHandoffAutofillIsRealOutputAndEditedValueSurvivesRestart',
    'testCareHandoffSelectionPrivacyAndPDF',
    'testCareHandoffUnregisteredCatSavesAtLargeText',
    'testCatPhotoAlbumsLargeTextEmptyFilterAndDismissal',
    'testCatPhotoRootFilterLargeTextAndViewerReturn',
    'testCommonCatFilterPersistsAcrossPhotoModesAndViewer',
    'testEmptyAndSingleFavoriteRemainReachableIncludingDeniedAccess',
    'testEvacuationAutofillKeepsMealDetailsAndIndependentPhotoAtLargeText',
    'testEvacuationPackingPersistsAndPrivateFieldsStayOutOfPreview',
    'testEvacuationUnregisteredCatCanCreateAndRestoreRecord',
    'testHighlightsPageThroughTheirPhotosAndReopenFromTheCard',
    'testInitialScanPreviewPreservesUnavailableLabelAndOpensPhoto',
    'testLocalPhotoFailureCanReloadTheSamePhoto',
    'testLostCatDraftOffersThisCatsPhotosBeforeEntireLibrary',
    'testLostCatPhotoTapSelectsOnlyTheTappedCandidate',
    'testManagedPreservationAccountDeletionRetainsReceiptAndCompletes',
    'testManagedPreservationDisabledHidesEntries',
    'testManagedPreservationLostCopyResultShowsConfirmationAndStoredState',
    'testManagedPreservationMembershipLinkConsentAndRetry',
    'testMembershipAccessPreservesExistingMemoAndDistinguishesUnknown',
    'testMembershipDailyToolsKeepExistingRecordsAccessible',
    'testMembershipOfferExplainsExpiryWithoutChangingThePlan',
    'testMembershipOfferPreviewReturnsToPurpose',
    'testMembershipOfferPreviewWaitingAndRestore',
    'testMembershipShowcaseBoundaryKeepsEmergencyToolsFree',
    'testMemoryNoteExportCancellationKeepsText',
    'testMonthJumpReachesPhotoBeyondInitialGridBatch',
    'testMonthlySaveUsesConfirmedStateAndCanBeRemoved',
    'testPartialPhotoRetryPreservesZoomAndVisibleRegion',
    'testPersonalArchiveExportCancellationKeepsPhotoAndText',
    'testPersonalArchiveRestoresPhotoAndTextAndExplicitlySavesNewText',
    'testPhotoGridRevealsFollowingBatchesAndKeepsReturnPosition',
    'testPhotosOpenEachCatsPhotosDirectlyAndKeepManagementInSettings',
    'testPhotosStayUsableWithoutCatRegistrationAndOfferSourceRecoveryOnlyWhenNeeded',
    'testSameDayRediscoveryOpensAndSavesTheTappedPhoto',
    'testShowcaseGalleryKeepsSelectedCatThroughDetailAndEditing',
    'testShowcaseOpensSquareGalleryAndReturnsWithoutAuthentication',
    'testShowcasePickerOffersOnlyCatPhotoCandidates',
    'testSparsePhotosAndDeniedAccessDoNotOfferEmptyHighlights',
    'testToolsReplaceAlbumShowcaseEntryAtStandardAndLargeText',
    'testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF',
    'testVeterinarySelectionIsExplicitAndRemovalKeepsSource',
    'testVeterinaryWithoutPhotoKeepsUnknownMeasurementDayAtLargestText',
    'testWeightOnlyMemoRemainsReadableAndEditable',
    'testWidgetPhotoOutsideCurrentScopeOffersAPathBack',
)

# Keep historical slots intact. Filtering before striding would move
# surviving tests between the two jobs and invalidate prior assignments.
SOLO_REMOVED_METHODS = frozenset((
    "testCareHandoffUnregisteredCatSavesAtLargeText",
    "testCatPhotoAlbumsLargeTextEmptyFilterAndDismissal",
    "testEvacuationUnregisteredCatCanCreateAndRestoreRecord",
    "testMemoryNoteExportCancellationKeepsText",
    "testPersonalArchiveExportCancellationKeepsPhotoAndText",
    "testPersonalArchiveRestoresPhotoAndTextAndExplicitlySavesNewText",
))
SOLO_NEW_METHODS = {
    "testAutomaticSaveDestinationRebind": 0,
    "testAutomaticSaveRefreshesVisibleUsage": 1,
    "testCareHandoffSeparateFamilyPeriods": 0,
    "testFamilyProofOpensAfterRestoreAndReconnects": 0,
}
SOLO_TEST_METHODS = tuple(sorted(
    tuple(name for name in SOLO_ORIGINAL_METHODS if name not in SOLO_REMOVED_METHODS)
    + tuple(SOLO_NEW_METHODS)))

SOLO_RETIRED_METHODS = ("testWindowSettingsPrioritizeDisplayAndKeepSafetyReachable",)
SOLO_SAVE_PROBE_METHODS = (
    "testAutomaticSaveEfficiencyAndCleanupPriority",
    "testAutomaticSaveSettingsDoNotInvalidateSession",
    "testAutomaticPartialSaveAcrossRemoteRevision",
)

# Historical pre-addition sources remain supported only by their exact digest;
# current sources must declare the complete reviewed inventory.
SOLO_PRE_TOOL_BACKUP_SOURCE_DIGEST = "8a9658354055524d71673806cce28c9738956bf2ebe277b682e6933dbc1e31bf"
SOLO_PRE_AUTOMATIC_RESTORE_SOURCE_DIGEST = "8118f420fc1df78f5d7f503dba3a19897e943d884d4ff01f350b406894155930"
SOLO_PRE_PARTITIONED_RECORDS_SOURCE_DIGEST = "19852592adb28d3f31df8dd4020cc9c0a2b32cb755036528ff67f354eb84646d"
SOLO_PARTITIONED_RECORDS_METHOD = "testAutomaticPartitionedRecordsMigrationAndRestore"
SOLO_AUTOMATIC_RESTORE_METHODS = (
    "testAutomaticRestoreProtectsUnsavedMemoDraft",
    "testAutomaticRestoredShowcaseWithoutPhotoAccess",
)
SOLO_FAMILY_MEMBERSHIP_METHODS = (
    "testFamilyNotebookUnshareRequiresConfirmation",
    "testMembershipRestoreFailureStaysVisible",
    "testRestorationDoesNotRequireProductCatalog",
)
SOLO_ADDITIONAL_TEST_METHODS = {
    "testFamilyNotebookUnshareRequiresConfirmation": 0,
    "testMembershipRestoreFailureStaysVisible": 0,
    "testRestorationDoesNotRequireProductCatalog": 1,
    "testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity": 1,
    "testAutomaticRestoreProtectsUnsavedMemoDraft": 0,
    "testAutomaticRestoredShowcaseWithoutPhotoAccess": 1,
    SOLO_PARTITIONED_RECORDS_METHOD: 0,
    "testAutomaticSaveEfficiencyAndCleanupPriority": 0,
    "testAutomaticSaveSettingsDoNotInvalidateSession": 1,
    "testAutomaticPartialSaveAcrossRemoteRevision": 1,
}

LANE_JOB_PREFIX = "Sharing checks"
GALLERY_CONDITIONS = {
    "gallery-normal": "",
    "long-white-large": "WIDGET_VISUAL_REVIEW_LONG_CAPTION WIDGET_VISUAL_REVIEW_WHITE_BACKGROUND WIDGET_VISUAL_REVIEW_LARGE_TEXT",
    "no-caption": "WIDGET_VISUAL_REVIEW_NO_CAPTION",
}

# FamilyWindowView contains shared detail/zoom and settings; PairingView and
# SettingsView also own permission/security actions. They remain outside the
# generic map; a Settings UI diff needs the exact reviewed-memory manifest.
# Other new files, helpers and test/fixture changes need a fresh mapping review.
PHOTO_VIEWS = frozenset("NekoWidget/NekoWidget/Views/" + name for name in (
    "HomeView.swift", "LikedPhotosView.swift", "MonthlyWindowView.swift",
    "PhotoAssetImageView.swift", "CatProfilesView.swift",
    "CatProfilePhotoCurationViews.swift",
))
OFFICIAL_VIEW = "NekoWidget/NekoWidget/Views/OfficialWindowView.swift"
MAPPED_VIEWS = PHOTO_VIEWS | {OFFICIAL_VIEW}

# Reviewed Widget-only consumers. General photo/cache builders, shared stores,
# networking, app startup and navigation are deliberately outside this map.
WIDGET_BEHAVIOR_PATHS = frozenset(
    "NekoWidget/NekoWidgetWidget/" + name for name in (
        "NekoWidgetEntry.swift", "NekoWidgetTimelineProvider.swift",
        "WidgetManifestReader.swift", "DailyPersonalPhotoIntent.swift",
        "ToggleWidgetLikeIntent.swift", "NekoWidgetConfigurationIntent.swift",
    )
) | {
    "NekoWidget/Shared/Storage/PersonalRediscoveryStore.swift",
    "NekoWidget/NekoWidget/Views/PersonalRediscoveryHistoryView.swift",
    "NekoWidget/NekoWidget/Services/PersonalWidgetBackgroundRefresh.swift",
}
WIDGET_LAYOUT_PATHS = frozenset(
    "NekoWidget/NekoWidgetWidget/" + name for name in (
        "NekoWidgetView.swift", "WidgetCacheImageLoader.swift",
    )
)
CI_WORKFLOW = ".github/workflows/ios-build.yml"
CI_DIAGNOSTIC_WORKFLOW = ".github/workflows/ios-ui-diagnostic.yml"
CI_DIAGNOSTIC_MATRIX = "NekoWidget/ci/run-sharing-runtime-matrix.sh"
# Exact reviewed diagnostic additions. A later change to their execution must
# be reviewed again, never hidden by a broad marker or workflow exemption.
PREVIOUS_DIAGNOSTIC_WORKFLOW_DIGEST = "3ed6f6160bedc6297e645e18f46722c1d49cc0bd3dab940ad288e4a56ed97b2d"
INTERMEDIATE_DIAGNOSTIC_WORKFLOW_DIGEST = "27e3a21f42709a87b6f8d6e99866f138827be6a1052ead5918a72a9124d135fe"
PREVIOUS_DIAGNOSTIC_BLOCKS_DIGEST = "6560b0e7f7d3383ff2c64a4293d93f10229a8c3ad122ae34fc1f7ace4070086e"
PROFILE_DIAGNOSTIC_WORKFLOW_DIGEST = "922c3e21dfe35347d4d974dfdffa811c4b38317d1503c7cbbfe7c78b27510f70"
WHITE_DIAGNOSTIC_WORKFLOW_BASE_DIGEST = "ea83e077b3025b357e1cc326baecfb059cbe263262cbf15099d68626c219eeed"
DIAGNOSTIC_WORKFLOW_DIGEST = "a3e7b0b1ab84d908904f7d1e60d76e80766dae2e9c530997c2ea73f20d74b1df"
WHITE_DIAGNOSTIC_BLOCKS_BASE_DIGEST = "f1319d5060a5a0d44efd76c21faf9693b5092b0c5cf4623b26f14747aa3b314c"
DIAGNOSTIC_BLOCKS_DIGEST = "84c45daacf063b3e47508ece6a7f9fffd510a422f84d6411abec74d819fb838a"
CI_SMOKE_SCRIPT = "NekoWidget/ci/run-simulator-smoke.sh"
CI_NEW_TEST_PATHS = frozenset({
    CI_DIAGNOSTIC_WORKFLOW,
    "NekoWidget/ci/test-widget-ci-scope.py", "NekoWidget/ci/test-ci-smoke-scope.py",
    "NekoWidget/ci/reviewed-app-ui.json",
    "NekoWidget/ci/archive-picker-ui.json",
    "NekoWidget/ci/app_icon_ci.py", "NekoWidget/ci/verify-app-icon.py",
    "NekoWidget/ci/test-app-icon-ci.py", "NekoWidget/ci/watch-ci-run.py",
    "NekoWidget/ci/test-watch-ci-run.py",
    "NekoWidget/ci/preflight-ci.py", "NekoWidget/ci/test-preflight-ci.py",
    "NekoWidget/ci/ci-timing-baseline.json",
})
CI_SELECTION_PATHS = CI_NEW_TEST_PATHS | {CI_WORKFLOW, CI_SMOKE_SCRIPT, CI_DIAGNOSTIC_MATRIX} | frozenset(
    "NekoWidget/ci/" + name for name in (
        "ios_ci_scope.py", "plan-ios-ci.py", "check-development-flow.py",
        "test-plan-ios-ci.py", "test-ci-lanes.py", "test-runtime-preparation.py",
        "test-app-store-screenshot-workflow.py",
    )
)
REVIEW_MANIFEST = "NekoWidget/ci/reviewed-app-ui.json"
REVIEWABLE_APP_PATHS = PHOTO_VIEWS | frozenset({
    "NekoWidget/NekoWidget/Views/MainTabView.swift",
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift",
    "NekoWidget/NekoWidgetUITests/AppStoreScreenshotUITests.swift",
})
# Not a general reviewed-app path: only the exact placeholder replacement below
# may accompany the cat-list presentation batch, with both full-source hashes.
CAT_ENTRY_PATH = "NekoWidget/NekoWidget/Views/CatProfilesView.swift"
CAT_ENTRY_SEARCH_COMPANION = "NekoWidget/NekoWidget/Views/PhotoMemoryNoteLibraryView.swift"
# Only exact independently reviewed UI/read-projection batches use this profile.
# These are not added to the generic photo or reviewed-app allowlists.
MEMORY_TEST_PATH = "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift"
MEMORY_PROJECTION_PATHS = frozenset({
    "NekoWidget/NekoWidget/Services/PersonalArchiveStore.swift",
    "NekoWidget/ci/verify-personal-archive.swift",
})
REVIEWABLE_MEMORY_PATHS = frozenset({
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteLibraryView.swift",
    "NekoWidget/NekoWidget/Views/PersonalArchiveView.swift",
    "NekoWidget/NekoWidget/Views/LikedPhotosView.swift",
    "NekoWidget/NekoWidget/Views/MainTabView.swift",
    "NekoWidget/NekoWidget/Views/HomeView.swift",
    "NekoWidget/NekoWidget/Views/SettingsView.swift",
    "NekoWidget/NekoWidget/App/AppStoreScreenshotFixture.swift",
    "NekoWidget/NekoWidgetUITests/AppStoreScreenshotUITests.swift",
    "NekoWidget/ci/test-family-window-widget-boundaries.py",
    "NekoWidget/ci/test-app-store-screenshot-workflow.py",
    MEMORY_TEST_PATH,
}) | MEMORY_PROJECTION_PATHS
# These are app-target sources and their UI fixture, not Widget extension or
# shared-model sources. A service enters this list only after its target
# membership and consumers have been checked. Keep all app UI suites for
# behavior changes, but do not run Widget Gallery with no Widget input.
APP_VIEW_PATHS = frozenset({
    # App presentation entry, including app-side Widget deep links. These use
    # the retained app UI/launch suites, not the unchanged Widget renderer.
    "NekoWidget/NekoWidget/App/AppRootView.swift",
    "NekoWidget/NekoWidget/Views/MainTabView.swift",
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteLibraryView.swift",
    "NekoWidget/NekoWidget/Services/ShowcasePhotoStore.swift",
    "NekoWidget/NekoWidget/Services/CatPreparednessStore.swift",
    MEMORY_TEST_PATH,
})
APP_VIEW_PRODUCT_PATHS = APP_VIEW_PATHS - {MEMORY_TEST_PATH}
LOST_CAT_PHOTO_PATH = "NekoWidget/NekoWidget/Views/CatPreparednessView.swift"
LOST_CAT_STORE_PATH = "NekoWidget/NekoWidget/Services/CatPreparednessStore.swift"
LOST_CAT_PHOTO_TEST_NAMES = frozenset((
    "testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF",
    "testLostCatDraftOffersThisCatsPhotosBeforeEntireLibrary",
    "testLostCatPhotoTapSelectsOnlyTheTappedCandidate",
))
FAMILY_WINDOW_UI_PATHS = frozenset({
    "NekoWidget/NekoWidget/Views/FamilyWindowView.swift",
    "NekoWidget/NekoWidget/Views/FamilyRecordView.swift",
})
FAMILY_WINDOW_CONTRACT_TEST = "NekoWidget/ci/test-family-window-widget-boundaries.py"
FAMILY_WINDOW_NATIVE_TESTS = tuple(
    "NekoWidgetUITests/MomentDeliveryComposerUITests/" + name for name in (
        "testFamilyRecordKeepsOtherAuthorsWordsWhenPhotoIsWithdrawnAndRevokesAccess",
        "testReceivedPhotosKeepTheirFramesAcrossAspectRatiosAndTextSizes",
        "testReceivedProductControlsBindRequestsAndPendingStateToTheVisiblePhoto",
        "testSharedAlbumMixesBothSidesAndOpensTheSelectedPhoto",
        "testSentHistoryKeepsPhotosVisibleAndMissingPhotosCompact",
    )
)
FAMILY_WINDOW_TEST_NAMES = frozenset(test.rsplit("/", 1)[1] for test in FAMILY_WINDOW_NATIVE_TESTS)
# App-only view sources have no Widget compilation membership. Project/shared
# model/fixture changes still select their own checks or the full suite. The
# planner also checks the entire diff and regular file modes before using this.
APP_ONLY_VIEWS = frozenset(
    path.relative_to(Path(__file__).resolve().parents[2]).as_posix()
    for path in (Path(__file__).resolve().parents[1] / "NekoWidget" / "Views").rglob("*.swift")
)
# This exact independently reviewed export candidate touches app-only sources.
# It does not change Widget render inputs. Freeze both sides of every changed
# file: a different export, incomplete batch, or project change runs full.
APP_ONLY_RECORD_EXPORT_PATHS = frozenset({
    "NekoWidget/NekoWidget/Services/FamilyRecordClient.swift",
    "NekoWidget/NekoWidget/Services/PhotoMemoryNoteExporter.swift",
    "NekoWidget/NekoWidget/Views/FamilyRecordView.swift",
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift",
    "NekoWidget/Shared/Sharing/FamilyRecordCore.swift",
    "NekoWidget/ci/verify-family-records.swift",
    "NekoWidget/ci/verify-photo-memory-note-export.swift",
})
APP_ONLY_RECORD_EXPORT_DIGESTS = {
    "NekoWidget/NekoWidget/Services/FamilyRecordClient.swift": (
        "9e0866bd19e30e6ccd04c9d2f146f84532f15791fdc713098162dffab6d97936",
        "76a4022d9abd8b63127ecbd3e54840617c57edfcdd582a045f95810265562843"),
    "NekoWidget/NekoWidget/Services/PhotoMemoryNoteExporter.swift": (
        "63ed488b234637f7b3dadca1cad1a127cdf3c0195627c1879814b4b91c16d556",
        "30a934a3b4c5a1b88d754281e2a6480c380df4e9ecd11dd3d9c094834bb294a3"),
    "NekoWidget/NekoWidget/Views/FamilyRecordView.swift": (
        "6563cfef08a1553934c2eb89bb19cfd4fd33fd1b028969e623232333136eb9a5",
        "7cb212a833b6bf056a05ad7a84950cf1c823819b17ae440c3a0fffb841e7a422"),
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": (
        "d6ea8bebf3d9d4072ff2df1275c1b88d4133c0fd371757bc80b9801b880ed4c6",
        "3dc473e497b955158b77651ee4defc223af6da5d29836dc2bc3c8486385cb23d"),
    "NekoWidget/Shared/Sharing/FamilyRecordCore.swift": (
        "164718ec133337776d23e90e29982bc84e036ca5db8f7248b35caef484124574",
        "b6a1dc5acf0bb7835cc2763757d0106496c87b5e4a987f9081325f7bcd324f4a"),
    "NekoWidget/ci/verify-family-records.swift": (
        "ca811d79911034bbf3fed32a034712ba348ded0ab8e636001b7aa20dcc2df0c6",
        "d63c10007faa1a9ff82655a8c18be57edbbef80b359f2d688fda0613ac8b9b00"),
    "NekoWidget/ci/verify-photo-memory-note-export.swift": (
        "98910b2dea5c12479bfdaee2ce189f9f4d56c9a3993985089e95e7ea47d353cd",
        "eb9c1e44e2d6d2c495a7b3bae245b3e06e9546d57e52d20689d9888faeeb41bd"),
}
# v3 is an exact reviewed presentation pair, not permission to change shared
# authorisation, persistence, transport or revocation implementations.
FAMILY_PRESENTATION_PATH = "NekoWidget/NekoWidget/Views/FamilyRecordView.swift"
PAIRING_EXPLANATION_PATH = "NekoWidget/NekoWidget/Views/PairingView.swift"
FAMILY_PRESENTATION_DIGESTS = ("49573947eff46d9d3708e3530d9cf04c7611cc39523c8cf00f03307ea8e4f59c", "b97025afd981fbd052a6c4057d3dcf18ca20324bb3983086daf14d111a003035")
FAMILY_COMPANION_PATHS = frozenset({FAMILY_PRESENTATION_PATH, PAIRING_EXPLANATION_PATH})
# Optional v3 companion: only the independently reviewed local-editor account
# guard plus its DEBUG notification regression hook. Not a generic UI allowlist.
LOCAL_EDITOR_PATH = "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift"
LOCAL_EDITOR_DIGESTS = ("35a03ba505d53dd6ecaa2d614ab6f34d4bb1a3ed17ff257a592f110b466748ac", "31728c285f32eab590803ebe60cb72bed2de9beafbeb3fd2c451238480156e56")
LOCAL_EDITOR_DATA_REVIEW = "local-editor-account-boundary"

# One independently reviewed memo input/explicit-sharing and delivered-moment
# identity batch, not a general UI or storage allowance. All changed sources,
# including the client, identity core and its verifier, must match both this
# frozen table and the complete review manifest. Existing author, lifecycle,
# revision/conflict, encryption and server/schema contracts remain mandatory.
CAT_NOTE_PATHS = frozenset("NekoWidget/NekoWidget/Views/" + name for name in (
    "MomentDeliveryComposer.swift", "PhotoMemoryNoteView.swift",
    "PhotoWindowDeliveryView.swift", "FamilyRecordView.swift",
    "FamilyWindowView.swift", "LikedPhotosView.swift",
)) | {
    MEMORY_TEST_PATH,
    "NekoWidget/NekoWidget/Services/FamilyRecordClient.swift",
    "NekoWidget/Shared/Sharing/FamilyRecordCore.swift",
    "NekoWidget/ci/verify-family-records.swift",
}
CAT_NOTE_DATA_REVIEW = "explicit-memo-sharing-boundary"
# One reviewed repair of the received-sheet route and test caret operation.
# These exact companion sources may travel with that product candidate; this
# does not approve future selector/workflow edits or change evidence reuse.
CAT_NOTE_REPAIR_PATHS = frozenset({
    "NekoWidget/ci/ios_ci_scope.py",
    "NekoWidget/ci/test-plan-ios-ci.py",
    "NekoWidget/ci/ci-timing-baseline.json",
})
# Only this exact literal is canonicalized to avoid a recursive self digest.
# Every other byte of the selector, including product bindings, stays pinned.
CAT_NOTE_REPAIR_DIGESTS = {
    "NekoWidget/ci/ci-timing-baseline.json": [
        "8eb88d93c6d2b8b94183d4451bc31b2e293bc4f97f21259603ea11bf6b937ea0",
        "0f58223adf0885dce7a5ec4ab9373d751cc8f43259e501c402c66c66793ec391"
    ],
    "NekoWidget/ci/ios_ci_scope.py": [
        "4a3f8ea0ec65021b9781ee924d4e906e6ecd4751ac1053918ee22aa99a8a59f9",
        "500abd9881262e6fc9102bbb85afc4231fdeaee9c6f4403e3e590ae86aa5b154"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "5cc32682c46ed125def5c2c9d598b6d460b7fe2a64a35102d8ad03774304753d",
        "3377758f9962871f437a6001de54a1e836fa4ad3d9d4206e2e06f86fea1db0e4"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "3a2f953a8c6322f53b03ca3dfb13ddcaf75d4c01459e5b120246b158f1de4bc0",
        "eea27c475f48aaa523ee5f27868d7f9b4c74f78184d18178326ed3f22275ad58"
    ]
}

# Frozen after independent review of the 2026-09-21 product batch against
# main 379e84f. Changed source requires a new review, not a manifest-only rehash.
CAT_NOTE_DIGESTS: dict[str, tuple[str, str]] = {
    "NekoWidget/NekoWidget/Services/FamilyRecordClient.swift": (
        "3eda268890ee9cc38ed82fda78c3a749009d980f054b9740601987d6b49ad679",
        "9e0866bd19e30e6ccd04c9d2f146f84532f15791fdc713098162dffab6d97936"),
    "NekoWidget/NekoWidget/Views/FamilyRecordView.swift": (
        "b97025afd981fbd052a6c4057d3dcf18ca20324bb3983086daf14d111a003035",
        "ae4dc75def94da77f63f6393420f3a67151cd366c25cd1f6582b4941477a3031"),
    "NekoWidget/NekoWidget/Views/FamilyWindowView.swift": (
        "a9d36e4514c5bf48c519aad97d1f17c551b9b480839f8bbc5ad56fe397f7c77b",
        "4c0e3ce87159ef4cd60e4207d2ec846453917971df601c1156eec7fd64bcb7a0"),
    "NekoWidget/NekoWidget/Views/LikedPhotosView.swift": (
        "0291261ae80425173101ba2523c925e8dd8ee4397cd8ac8d7e1bc30db620b337",
        "5a10c276ba90559ac2a48c2735d0bb655cfd6b5960f14a1241d3db8f1dc1d1ed"),
    "NekoWidget/NekoWidget/Views/MomentDeliveryComposer.swift": (
        "fbb58952b91f7830e5e07b72a0fb3bc6311e6cdec3e68dd4670594abe16df1ef",
        "03d5fd4132e91f0c42f5a5fbaa9f09ab4a4c6b016859b2eeef0b5899fb9c90ca"),
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift": (
        "31728c285f32eab590803ebe60cb72bed2de9beafbeb3fd2c451238480156e56",
        "e18221d6e90ccd631bea05144e996a09e3343916e659642cc5ef665f2440c7e2"),
    "NekoWidget/NekoWidget/Views/PhotoWindowDeliveryView.swift": (
        "b4520eeaea3b5a4ffd9f2fc5072decfcf07b963d042b2f104cd82c37fcb96d8a",
        "0f7a3105703b514f6833193df70d9d333d733da13b1914e5552ff3ab81c58818"),
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": (
        "f183d40f30bb36797abdf585f79b5f12eaef06cb4a8dc488ee38ca684294058f",
        "8233c85ac62dca21ebf48469bf0dee5ce62951506ad5b63cb1ed2387ab700fbb"),
    "NekoWidget/Shared/Sharing/FamilyRecordCore.swift": (
        "82eb5c2238aaada407722a1a291cbacac6abda53247847f15e94e44751870395",
        "164718ec133337776d23e90e29982bc84e036ca5db8f7248b35caef484124574"),
    "NekoWidget/ci/verify-family-records.swift": (
        "62a8c5c5475114c0f4b43026fdeae3132d675d9d92f9ac4e4e36dee7f4305e1f",
        "ca811d79911034bbf3fed32a034712ba348ded0ab8e636001b7aa20dcc2df0c6"),
}

# One independently reviewed photo-action/read-projection batch against
# main 76043aa. No storage, author, identity, delivery or permission exception.
PHOTO_ACTIONS_PATHS = frozenset("NekoWidget/NekoWidget/Views/" + name for name in (
    "LikedPhotosView.swift", "FamilyRecordView.swift", "FamilyWindowView.swift",
    "PhotoWindowDeliveryView.swift",  # Exact DEBUG fixture-store isolation only.
)) | {MEMORY_TEST_PATH}
PHOTO_ACTIONS_COMPANION_PATHS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "test-plan-ios-ci.py", "test-ci-lanes.py",
))
PHOTO_ACTIONS_DATA_REVIEW = "photo-actions-read-projection"
# Frozen after independent review of this product and its CI companions.
PHOTO_ACTIONS_DIGESTS = {
    "NekoWidget/NekoWidget/Views/FamilyRecordView.swift": (
        "ae4dc75def94da77f63f6393420f3a67151cd366c25cd1f6582b4941477a3031",
        "77a50a0fef14942798734607ee7fc63de36cc3e37ff85323627a0063dfc3b3a9"),
    "NekoWidget/NekoWidget/Views/FamilyWindowView.swift": (
        "4c0e3ce87159ef4cd60e4207d2ec846453917971df601c1156eec7fd64bcb7a0",
        "aff858d1450736eded381c346f53ccc845a60a561e9f835607e6969ae1f948f1"),
    "NekoWidget/NekoWidget/Views/LikedPhotosView.swift": (
        "5a10c276ba90559ac2a48c2735d0bb655cfd6b5960f14a1241d3db8f1dc1d1ed",
        "37e7ff3fa884fd627609ab99e8cfee58a0dab05dba64098c17eaa7eed8667595"),
    "NekoWidget/NekoWidget/Views/PhotoWindowDeliveryView.swift": (
        "0f7a3105703b514f6833193df70d9d333d733da13b1914e5552ff3ab81c58818",
        "9241cd2a5306efe13eb3aa42740745d1ec7b098536572e1724f8a3934a9ae0b5"),
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": (
        "8233c85ac62dca21ebf48469bf0dee5ce62951506ad5b63cb1ed2387ab700fbb",
        "48ff3e40a551958cbaa8089a1d3e2f33901ba8a954959d2d80175e685efefa2b"),
}
# Canonicalize only this exact literal to avoid a recursive selector digest.
PHOTO_ACTIONS_COMPANION_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "e50bd273db41ffc1e48b0fcf1636d341eac810eab5f7f21d3b04cb92d2cf5521",
        "665f496f0af669fb033aa2f1ee12f0f99a3ec75f0d73ec77da3200973f6c2686"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "3377758f9962871f437a6001de54a1e836fa4ad3d9d4206e2e06f86fea1db0e4",
        "efb71d2aa14729fb81901d912680c490ac3edf92e8ca7ec9c018686da01e3779"
    ],
    "NekoWidget/ci/test-ci-lanes.py": [
        "90f7fc5fd41376aaa000131b156a9ee7c149f646035a1097451f905e424efa6f",
        "51fc43de7637decd5902a36d868d206e04e4c43d61fb89e43c1f689ccfafa121"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "eea27c475f48aaa523ee5f27868d7f9b4c74f78184d18178326ed3f22275ad58",
        "eba4ae1998d987bd1116fbf82508c2dd3c5ec514bc80bfb73e2b7affe6219665"
    ]
}

# One reviewed server/client delivery-support batch. Exact sources and raw
# modes are pinned; workflow, render inputs and existing authorization stay fixed.
DELIVERY_MEMBERSHIP_NEW_PATHS = frozenset({
    "NekoWidget/SharingService/src/window-delivery-membership.ts",
})
DELIVERY_MEMBERSHIP_PATHS = DELIVERY_MEMBERSHIP_NEW_PATHS | {
    "NekoWidget/NekoWidget/Services/MomentSharingAPIClient.swift",
    "NekoWidget/NekoWidget/Services/MomentSharingCoordinator.swift",
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift",
    "NekoWidget/NekoWidget/ViewModels/MomentSharingViewModel.swift",
    "NekoWidget/NekoWidget/Views/FamilyRecordView.swift",
    "NekoWidget/NekoWidget/Views/FamilyWindowView.swift",
    "NekoWidget/NekoWidget/Views/MomentPhotoDeliveryProgressView.swift",
    "NekoWidget/NekoWidget/Views/MomentSharingPresentation.swift",
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift",
    "NekoWidget/Shared/Logging/DiagnosticLogPrivacy.swift",
    "NekoWidget/Shared/Sharing/MomentSharingCore.swift",
    "NekoWidget/SharingService/src/env.ts",
    "NekoWidget/SharingService/src/family-records.ts",
    "NekoWidget/SharingService/src/moments.ts",
    "NekoWidget/SharingService/src/sharing.ts",
    "NekoWidget/SharingService/test/billing-window-sponsorship.integration.test.ts",
    "NekoWidget/SharingService/test/moments.integration.test.ts",
    "NekoWidget/SharingService/test/sharing.integration.test.ts",
    "NekoWidget/ci/verify-moment-sharing-core.swift",
    "NekoWidget/ci/verify-moment-sharing-presentation.swift",
}
DELIVERY_MEMBERSHIP_COMPANION_PATHS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "test-ci-lanes.py",
))
DELIVERY_MEMBERSHIP_DATA_REVIEW = "explicit-delivery-support-boundary"
DELIVERY_MEMBERSHIP_DIGESTS = {'NekoWidget/NekoWidget/Services/MomentSharingAPIClient.swift': ('7cd15950d009ce7329ff73aa98af1bc12658af971abfd9f5e0a63822a7333754',
                                                                 '3463d38b82f62f8b04181e86ef5b383b8c962e6784e2f6737cba66f59cbc35ed'),
 'NekoWidget/NekoWidget/Services/MomentSharingCoordinator.swift': ('ad7451ae4d63554e185955dc959a14865bda701d71ea0794ccb6c297027099d4',
                                                                   '9d7972ca38cd29e0d9dff24cd1bf3f8d459b924c2f5c873567efe54afed9034c'),
 'NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift': ('0c52664ce4352a732d99bb3d863f4a7d2dd6aba3bdb139f3d1b0da2e5fe1d2f3',
                                                                 'ebbab813d1415b71994eef7408d4f1c432e027924a51e61b330f8ad8ab49b19e'),
 'NekoWidget/NekoWidget/ViewModels/MomentSharingViewModel.swift': ('64697baee6cfc60eac9daec5889be82fed671e26890126fac520f195708e6e74',
                                                                   '1420e61f94a1e333bf8a564be31f65a10e567ef946fbb1c49c8deff3ea208fe2'),
 'NekoWidget/NekoWidget/Views/FamilyRecordView.swift': ('77a50a0fef14942798734607ee7fc63de36cc3e37ff85323627a0063dfc3b3a9',
                                                        '9ef44069110a26d8d943748ad67dc22e4b0bf60a79ed81d61bdac14435cc0afc'),
 'NekoWidget/NekoWidget/Views/FamilyWindowView.swift': ('aff858d1450736eded381c346f53ccc845a60a561e9f835607e6969ae1f948f1',
                                                        '2e0e8036c2cbcee892ddd7760123b00bf8fa5da0ab73a70965ccaa4eb806fbeb'),
 'NekoWidget/NekoWidget/Views/MomentPhotoDeliveryProgressView.swift': ('028c216095a002f9af80979a7e696a1e95acdcd8912ae47595afde6d3371aa70',
                                                                       '18b1f42b182b35918e5a31979d0129f22d2f3d01d44dee99bd38b5fbb4f1a61e'),
 'NekoWidget/NekoWidget/Views/MomentSharingPresentation.swift': ('53533a0bc6970e1341484abfdefcdfb770287ffea42e67ceed879135d6017027',
                                                                 'e3c55c40181140d9a11a5f8576014d35eca756a02c76d73fb9cc028d4bed8724'),
 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('2cbc9801d7d5de425a6d417575746fce4bb810626f5d8044025f980f17c2c1a2',
                                                               '199ea7502afb844272fb30b884540755ab1b955ccfa5ef9d02301176f5a66f1f'),
 'NekoWidget/Shared/Logging/DiagnosticLogPrivacy.swift': ('c9bda8a4e32c6d4be494e29c594c4e067a431f524788e59aa14ef79bb0aa6ae5',
                                                          '7a77bd04823ffc79cf9f85a1e7d70fa6c021de297c126274c6d0565e38c0fe40'),
 'NekoWidget/Shared/Sharing/MomentSharingCore.swift': ('03854ad486ecdefdaecab1ba8855e787b05e8075c7e6f1074b690abdf154246e',
                                                       '5e684fe7d0a01b5174f8904e6848456999a0d3b3a5f7fcaa418e62c71c9b83ed'),
 'NekoWidget/SharingService/src/env.ts': ('b781497be089443ec8d8bad70d8f4ee2917252e448c097dfa37ebb3bfe98b3d8',
                                          'b82282b98d422ef6dfbcdb38720c461d4cd3a5dc2ece15b35a1eb8692fa344c4'),
 'NekoWidget/SharingService/src/family-records.ts': ('5b59a01fb6d0617d6efc93b346045ee674fbf316ac56430f861b5539bdd3eeb0',
                                                     'ed45d854d4228a534656ab0b5e544c006fe1d182f69b0775682d36f129cb84c1'),
 'NekoWidget/SharingService/src/moments.ts': ('17f52bbbba4b0502a475df02ae9f61b2386549fbb89468f855f2dbcf796793f0',
                                              '8cd9493d384ee57f88ff3006a0d45c8ccbbdb901e13e1d9cfee26279114e7472'),
 'NekoWidget/SharingService/src/sharing.ts': ('8071e7cad534f106471d818f753350822b9d6c19e23dcef40ee7ef80bf1d7a4c',
                                              '90b3f04aa4a0c2488383fbb9622eb4180c3928aa6e6ad6698f34cf39aa9836c1'),
 'NekoWidget/SharingService/src/window-delivery-membership.ts': ('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
                                                                 '2b4d2c12f2f82875021bc3f3472de41fee0c0aa20e913d2aebd3dd3806984568'),
 'NekoWidget/SharingService/test/billing-window-sponsorship.integration.test.ts': ('2d64673b2a5e3bc32ead6d22f7126bb85a9614b10bba34e98a567f49b48e96cd',
                                                                                   'a066997e9d1dae6a6ab8872c18fca88d44734b11fe6342066fbf83daf213b98a'),
 'NekoWidget/SharingService/test/moments.integration.test.ts': ('3bde626dbcc73b12ee352af779b63f99c4608cff5c20099ceb60dbbde8622e97',
                                                                'e317c931790f76617c8dd139e8110cc3f86890d3de6b774910c7d850857d5f86'),
 'NekoWidget/SharingService/test/sharing.integration.test.ts': ('9c99056c34f1e34d328c411de725158d675e060e508dcb22a9d7e75ce18a610a',
                                                                'bc5202c20137aa2986203d3f8d800845e3a6c9e9d118c61fe8f62e1d1aa7f2c6'),
 'NekoWidget/ci/verify-moment-sharing-core.swift': ('ab09896157e67b9a28f7094441e5f15ee5d22567cab32930f788bd0fdaef9dfb',
                                                    'f4bae83747fa8b468c9fba0bf010dc868aea985fb58b6f21c09b8a451a255a05'),
 'NekoWidget/ci/verify-moment-sharing-presentation.swift': ('85097a99b6a1ff557537bbbde0526dc6db1f6b1157bd011836ed6ae126e9069e',
                                                            '9224b7d7baaa398c52d324662b2d1ec33bb0f96b99d69fd73652a68608a8d765')}
# Only this exact literal is canonicalized for the selector's self digest.
DELIVERY_MEMBERSHIP_COMPANION_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "604dec979e68623ae0aedbfc7162787c547551114fd5d3147d9923cbe4ca60a7",
        "2390775d2d48d8cc19d81a94980b9fee4e0077f13d366e6880b8985b86723dc8"
    ],
    "NekoWidget/ci/plan-ios-ci.py": [
        "60ab4df06ed3ec717e9b30b727f9f571c1171d0e1832ed8437dd2046e37a4552",
        "688ac5aa91cd4324fc226d30929d725fc8977f166ed1ff3f346fbfde5e33085c"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "16210a94b9be1f75eb5b4706fc13c94c90bbbed09fd6bedda780789ba676e3f7",
        "54c04816bb45109a12a83882ef8bf0483c159a5b1f1071950e88cd4e00a6abbd"
    ],
    "NekoWidget/ci/test-ci-lanes.py": [
        "55f13392f5fcf71da8c47a7578a6361f9fa7a537a6c650c5d63aead98061b51f",
        "3dcc544887c7fc47c2718f9d6d021b9f53ed68112e9dda21417ca28bef819eeb"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "3f96d1e290d79095e5fadf09c655a6a1737c09e8006e7ac93b2145a41f6a411f",
        "5e0088abb86835d01b0b00a383aa1a2481d2577ddd65031854dab97e5797a908"
    ]
}
# The support-resume batch is closed until the independently reviewed sources
# and companion bindings are frozen. No workflow or rendering allowance.
WINDOW_SUPPORT_NEW_PATHS = frozenset({
    "NekoWidget/NekoWidget/Services/WindowSupportResumeClient.swift",
    "NekoWidget/NekoWidget/Services/WindowSupportResumeModel.swift",
    "NekoWidget/NekoWidget/Views/WindowSupportResumeView.swift",
    "NekoWidget/SharingService/src/window-support-requests.ts",
    "NekoWidget/SharingService/migrations/0028_window_support_requests.sql",
})
WINDOW_SUPPORT_PATHS = WINDOW_SUPPORT_NEW_PATHS | {
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj",
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift",
    "NekoWidget/NekoWidget/Services/BillingAPIClient.swift",
    "NekoWidget/NekoWidget/Services/BillingClientCore.swift",
    "NekoWidget/NekoWidget/Services/MembershipAccessContext.swift",
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift",
    "NekoWidget/NekoWidget/Views/FamilyWindowView.swift",
    "NekoWidget/NekoWidget/Views/SettingsView.swift",
    MEMORY_TEST_PATH,
    "NekoWidget/SharingService/src/index.ts",
    "NekoWidget/SharingService/test/billing-window-sponsorship.integration.test.ts",
    "NekoWidget/ci/validate-sharing-runtime-self-test.py",
    "NekoWidget/ci/test-validate-sharing-runtime-self-test.py",
    "NekoWidget/ci/test-billing-client-foundation.py",
    "NekoWidget/SharingService/scripts/staging-config.node-tests.mjs",
    "NekoWidget/SharingService/scripts/billing-sponsorship-local-drill.mjs",
    "NekoWidget/SharingService/test/billing-sponsorship-local-drill.node-tests.mjs",
    "NekoWidget/BillingVerificationService/test/apple-notification-history.test.ts",
}
WINDOW_SUPPORT_COMPANION_PATHS = DELIVERY_MEMBERSHIP_COMPANION_PATHS
WINDOW_SUPPORT_DATA_REVIEW = "explicit-owner-approved-support-resume"
WINDOW_SUPPORT_DIGESTS = {'NekoWidget/BillingVerificationService/test/apple-notification-history.test.ts': ('4ff2c4a20548ea152d00f1a745f5db69405e4e9eef73ce3d7c7d56fd850b9fd5',
                                                                                   'c043a6446efef3e61eaca80d3f84df499436d133ee3f7993b619f8ac7f8a9cdc'),
 'NekoWidget/NekoWidget.xcodeproj/project.pbxproj': ('c4769d9f3be8183f296224d7498c624bf0355236ccc02cbb97b9893d71aa125e',
                                                     '77f7f3f89df9baec82fc805aa58c3eb9c2270e519ad11ab8f1e803f3f82ba997'),
 'NekoWidget/NekoWidget/App/NekoWidgetApp.swift': ('3409a87de7fb2428406e1b72de52bdd28137bf346ac972aed2a5da6350c44ac3',
                                                   '0034a011f67b44cccb1a9f940babc962ba6dd291d3fe8d11d9a811a9840f8831'),
 'NekoWidget/NekoWidget/Services/BillingAPIClient.swift': ('ffbe17d88966fc9f3fea453ed9717ad5cefdd8baaa7739f338ec8026436102e3',
                                                           '0e23ebb57def1bc8e7e807b0b510db02dbc814c32e12e73116f64121fe348c03'),
 'NekoWidget/NekoWidget/Services/BillingClientCore.swift': ('6ed845f5e94e933cebe6133933e07b92611dc0c4d97132c65cfbc3a3ec76449c',
                                                            '41aa827193354b41bb18ad1d171cda21a440d46b5b129c6af33e397b29554a3d'),
 'NekoWidget/NekoWidget/Services/MembershipAccessContext.swift': ('c848b555a68fd192ec1381a022d232b18805315ba32a6a3c254979dbf72f1cf5',
                                                                  '0690f24faaa43234946953d2775cbc576cdd848959f0b68948debe38a99bb2f3'),
 'NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift': ('ebbab813d1415b71994eef7408d4f1c432e027924a51e61b330f8ad8ab49b19e',
                                                                 'f1e8b6f448b20ff1e6b7622c7fad91ddee67ae459a995c12bd7e849018130c71'),
 'NekoWidget/NekoWidget/Services/WindowSupportResumeClient.swift': ('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
                                                                    'f05c2ec8909d401c26d480fbf548204e2327c6fe015a6b6b71804b01022d057c'),
 'NekoWidget/NekoWidget/Services/WindowSupportResumeModel.swift': ('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
                                                                   'db0859cba9bed95923273e193439f104e8506b37229d918a8e59577d6271b6b5'),
 'NekoWidget/NekoWidget/Views/FamilyWindowView.swift': ('2e0e8036c2cbcee892ddd7760123b00bf8fa5da0ab73a70965ccaa4eb806fbeb',
                                                        'f2136c746788836b825aecc3c1bcea36c7def121be9d280c1d5246722a713711'),
 'NekoWidget/NekoWidget/Views/SettingsView.swift': ('99a7586bb10a776bdda193521501b1c1b532ffb161dbfb776a02ce319d803910',
                                                    'acc3b67c7865335050e3f696759c76e4900f46c5ef461493c3cd5a5782670f43'),
 'NekoWidget/NekoWidget/Views/WindowSupportResumeView.swift': ('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
                                                               'b5ceda2c460903867debe0fb1a2380240bea77b3b28127b5711e5866ce0a2938'),
 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('199ea7502afb844272fb30b884540755ab1b955ccfa5ef9d02301176f5a66f1f',
                                                               'b7531c8800cb0dc97d9b7e783e0ec175e55078634994ab71e9c97aa4da633a64'),
 'NekoWidget/SharingService/migrations/0028_window_support_requests.sql': ('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
                                                                           '15a76aa5b5047d0668597f8c8b48fda68759cb0fd24c123c4251e515f08b4ef0'),
 'NekoWidget/SharingService/scripts/billing-sponsorship-local-drill.mjs': ('d3a0e8a9b718645f5b7b9c4b872e025b4e8e9cda8015d01fd563ea6c5063353e',
                                                                           '183db4b15059560d3fb10f22ee9a1c4877d5780a0b29c83b294de8271039bf8a'),
 'NekoWidget/SharingService/scripts/staging-config.node-tests.mjs': ('30208a41114e19084f7ba8fb1b8b4440b05e3704ace5bc922089c1613b090da9',
                                                                     '222d320872b235bf1d8f88aede93bfef9607e2ec73ad8f6b2436b34fbb1b1cf0'),
 'NekoWidget/SharingService/src/index.ts': ('64502f8608834664fdc4be74767c60bb409ffab524408bc0863deee63b972da5',
                                            'a8556dc0f328f344e9fefba3b1c4031f903fb07dc4087b2b86339eef4901b1c3'),
 'NekoWidget/SharingService/src/window-support-requests.ts': ('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
                                                              'f3774f5e1a9ebbac3a25bc9d687f4f856d1746e4ef28aaec6e73a0cd6a932a2b'),
 'NekoWidget/SharingService/test/billing-sponsorship-local-drill.node-tests.mjs': ('4a5b629f3954ceffafa714f2655e5d7f8a1af81a84a90b02aa57efee54b9c1bc',
                                                                                   '0a6e14fc56d51468feb351bad9ca1d32e1a4c2c0d5d6194a365fe0674c1cd96a'),
 'NekoWidget/SharingService/test/billing-window-sponsorship.integration.test.ts': ('a066997e9d1dae6a6ab8872c18fca88d44734b11fe6342066fbf83daf213b98a',
                                                                                   '03efe2b69908f93a85f610467fb06459eb8ea948e4bf192f0f9b1f69bf875f5c'),
 'NekoWidget/ci/test-billing-client-foundation.py': ('07d7bdf72b63e3eedbe8ed4b493453d48158b1d13395f8814a034b0121a3a071',
                                                     '284afc6de420f1070320cf970a68586c7169007c73dd11067a829b7482c840b0'),
 'NekoWidget/ci/test-validate-sharing-runtime-self-test.py': ('5d600aaf207008e42e143663143cdb30868977b54a4f59367e79edc0c1bf3d59',
                                                              '49a6dbc59c5df324cd341e9f11d140d71fc81616a3f213002350d6e12789cba6'),
 'NekoWidget/ci/validate-sharing-runtime-self-test.py': ('702850e95e7528c1321192eeeaacee6ea964e4033c19f5ceabc0931960393a61',
                                                         '39d466c60f8f2ccfaf4f5447c467d8040a8da69f6e6996bb330ff9d53f9c18f7')}
WINDOW_SUPPORT_COMPANION_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "bcf220c84d48e1fffbc8fc4d4d87f7d5d48df80c770b7c79218d3ba6cba16f8d",
        "f8172bba10ac4a99f145df7759acd2ffdf0c846e9c3a8f080027afb293e3ed7d"
    ],
    "NekoWidget/ci/plan-ios-ci.py": [
        "688ac5aa91cd4324fc226d30929d725fc8977f166ed1ff3f346fbfde5e33085c",
        "c8a1d4ad2c8fc5d7dae06efc49c4215821ee56d0a53949b170935ca959976445"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "54c04816bb45109a12a83882ef8bf0483c159a5b1f1071950e88cd4e00a6abbd",
        "bc06065df4577922b925f60d2f3459396d87b960a88e3aea0636696a332445b9"
    ],
    "NekoWidget/ci/test-ci-lanes.py": [
        "3dcc544887c7fc47c2718f9d6d021b9f53ed68112e9dda21417ca28bef819eeb",
        "3d650c3d1cd363ac26abd5fc3824b6f0c2a5b6aa4babdfcc7742e8c5e7ea9df1"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "5e0088abb86835d01b0b00a383aa1a2481d2577ddd65031854dab97e5797a908",
        "777e29363aa7e658be36b85f7b8b35b2cee1d89432a5c7a26c17a271467b74e6"
    ]
}

RECORD_PORTABILITY_NEW_PATHS = frozenset()
RECORD_PORTABILITY_PATHS = frozenset({
    "NekoWidget/NekoWidget/Services/PhotoMemoryNoteExporter.swift",
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift",
    "NekoWidget/NekoWidget/Views/PersonalArchiveView.swift",
    "NekoWidget/NekoWidget/Views/SettingsView.swift",
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift",
    "NekoWidget/ci/verify-photo-memory-note-export.swift",
})
RECORD_PORTABILITY_COMPANION_PATHS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "test-plan-ios-ci.py", "test-ci-lanes.py",
))
RECORD_PORTABILITY_DATA_REVIEW = "explicit-private-record-export-without-source-mutation"
# Whole-source bindings against main b6c1a9c; only the exact companion literal is canonicalized.
RECORD_PORTABILITY_DIGESTS = {'NekoWidget/NekoWidget/Services/PhotoMemoryNoteExporter.swift': ('7325e640cf568cedd3a8582b5aa7e23176f076e5e22b7dd7b10d6fa113ad49b7',
                                                                  'b4026d4cdad626103cf7e751dff696bee2f3c3305d5e75c951db3279cd4b10ab'),
 'NekoWidget/NekoWidget/Views/PersonalArchiveView.swift': ('304bb24157a0b7a55cd7601854cab5625820e976af391f1e03f3a553119df6c0',
                                                           'b02f0214f77cca11d437d2ff5eaf07182bac625dce1153a19e6255079bdf45a6'),
 'NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift': ('9098cfcf06b1644aca75c9071ddf0555b97838ccd443a4b7538223a04649909c',
                                                           '33fa1893ab3876dedcbb9f6f4da5e610f0b5947d9eaa905ed3cfbe35d48dbaa0'),
 'NekoWidget/NekoWidget/Views/SettingsView.swift': ('acc3b67c7865335050e3f696759c76e4900f46c5ef461493c3cd5a5782670f43',
                                                    'c464d3399efcbf94f63ef152775e2cdfba19e47e3f8f220d9ed1f8e5b795299f'),
 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('b7531c8800cb0dc97d9b7e783e0ec175e55078634994ab71e9c97aa4da633a64',
                                                               'efdc46b47351ea09823ddbd74606d75fdfdf100bae62900c7dc0d91fa59c3f11'),
 'NekoWidget/ci/verify-photo-memory-note-export.swift': ('3c4b4b45b400d15ae7990c5da9db70d68a0e59701632370a71ece5117908e917',
                                                         'ccc6896d61f4af5cd96cf941f83865a0ef77875515dca9cc613545516c83e9ed')}
RECORD_PORTABILITY_COMPANION_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "72cac89d200806abcf2583b4ce799c5b0f0ee9763779a476f08b7a61a0f8cbc9",
        "1640ec155f08cf4f037831b1d84160b95f8e69170149e8db7ff459e396627101"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "bc06065df4577922b925f60d2f3459396d87b960a88e3aea0636696a332445b9",
        "89cee751ae1b93908e780f41bb538e56b86263a73ae97d74a5c63bd2e3ee7427"
    ],
    "NekoWidget/ci/test-ci-lanes.py": [
        "3d650c3d1cd363ac26abd5fc3824b6f0c2a5b6aa4babdfcc7742e8c5e7ea9df1",
        "ac1f91afe019252e5a506035ed07b50821df2a11b0ec81244ddf2e8d05bc2df6"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "777e29363aa7e658be36b85f7b8b35b2cee1d89432a5c7a26c17a271467b74e6",
        "0a2c9095f0af200c93ebca42c5f37861e2184b6d09942cb7de4a0a68fc39cf84"
    ]
}

MANAGED_PRESERVATION_NEW_PATHS = frozenset({
})
MANAGED_PRESERVATION_PATHS = frozenset({
    'NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift',
    'NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift',
    'NekoWidget/NekoWidget/Services/ManagedPreservationSessionStore.swift',
    'NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift',
    'NekoWidget/NekoWidget/Views/FamilyRecordView.swift',
    'NekoWidget/NekoWidget/Views/ManagedPreservationView.swift',
    'NekoWidget/NekoWidget/Views/PairingView.swift',
    'NekoWidget/NekoWidget/Views/SettingsView.swift',
    'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift',
})
MANAGED_PRESERVATION_COMPANION_PATHS = frozenset({
    'NekoWidget/ci/ios_ci_scope.py',
    'NekoWidget/ci/plan-ios-ci.py',
    'NekoWidget/ci/preflight-ci.py',
    'NekoWidget/ci/test-plan-ios-ci.py',
    'NekoWidget/ci/test-preflight-ci.py',
    'NekoWidget/ci/test-ci-lanes.py',
})
MANAGED_PRESERVATION_DATA_REVIEW = "owner-deletion-receipt-and-membership-entry-boundary"
MANAGED_PRESERVATION_RUNTIME_CASES = (
    "managed-preservation-export-boundary", "managed-preservation-membership-boundary",
    "managed-preservation-pilot-boundary",
)
# One frozen v6 account-deletion and membership-entry batch. Exact product and CI
# before/after bindings exclude unrelated Widget, signing and service changes.
MANAGED_PRESERVATION_DIGESTS = {'NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift': ('2b2f498ea23894900a20cced27da58ec2dea6564cda126df8993a5fcb7c9c99f',
                                                                    'a67a83c01db86ef168fd3fa83aec95ffc0da300ff17409ef228ddf14772c9539'),
 'NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift': ('8830b922038147feaffa54a837c6d40aadb7a8dc0ea9cf96c29106952d2f046b',
                                                                         '53c7d26e1bf06aa256f342e9ada56769e21b5e1f363651613d9f43d506a0100c'),
 'NekoWidget/NekoWidget/Services/ManagedPreservationSessionStore.swift': ('15d4664391fec705aa54bd79b37e29dbe4e07b3df208c1adeeded191286cd05e',
                                                                          '2deb5d5fe4d43327b7c4439f7bbd285b9d4bc980d1f5b7769c6bc3687cff666b'),
 'NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift': ('cbf51bb695be8631a01867fbb46377ec289599756bc6da990176435aa3c51668',
                                                                 'ff60014cc19c5cc54267352bf12160fff6dc0ee00244842ce09d58b7a41edaf0'),
 'NekoWidget/NekoWidget/Views/FamilyRecordView.swift': ('561297a3a8f16058b12b3926728815d56dee288e461663b4cf5da0e61dd48a0c',
                                                        'c27206b64feae006ef08ec4ab5ee818273044874ecbe7cf63d29442de626b828'),
 'NekoWidget/NekoWidget/Views/ManagedPreservationView.swift': ('28cebd71d237fdaf50b7dc326346de0abd420d7980933497b1a9dd492c2eb360',
                                                               '3801364b07b3a9b534c6151f6a4327be18e40133fc5fcd8ac2854e24f11549b7'),
 'NekoWidget/NekoWidget/Views/PairingView.swift': ('c1d3e05fe2bee6ba79c9462a7ab6d17f8ae8b605b976b580cdf764317172d25f',
                                                   'e7af66f832525a7d918dfaba80ec594112075524ba7fc1d5c54fa4f7c3fde69a'),
 'NekoWidget/NekoWidget/Views/SettingsView.swift': ('1020846a398fc917f7e36ff65dceae9a1fbbdede7066ee85e623255357e9e7dd',
                                                    '7df80ce7b72761e5fd2590ef82548dae1799cf5e7074d7c5c3c030d0ceb87577'),
 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('7159e3e76da95f72ed457721f351fb3837199b5775cd3b3d9ac684b9c6279bda',
                                                               '967e9cb9d51fc7da7740f47bcfc0415e0d49003c0a5436cfbe9218233ba77825')}
MANAGED_PRESERVATION_COMPANION_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "54846c4f490686840064c33793f636a188a278a9371441734408b3e277e1a5c4",
        "a31a0d243e5844bddf2ffb4b97828100de826dc6d38449facd3e8824c34cec93"
    ],
    "NekoWidget/ci/plan-ios-ci.py": [
        "8ea09121ebdc28b79817246af1b5b167a9db20e28a408bf10b45b73041203093",
        "1054a6fcec3eb524cd27798b2b5bf1d58212ee9db1b58261fd62b4e744e6eef1"
    ],
    "NekoWidget/ci/preflight-ci.py": [
        "0c8de9807ccae6e430938cf4ede972b9bbfea1b722c7e180c77793cc281fa605",
        "de9ec55d64a39281c67fa8ff230deae5849860c0ab5b9cfe21ce2d30714a452e"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "90f8782618128dbb20e05a2b3af2c058174ceff8070a8419c1c15dc87d917565",
        "ff0ed16a37bd419b8894b1c8b9d34705b78d1bec99bd9aedf89e343ea16b1ffd"
    ],
    "NekoWidget/ci/test-ci-lanes.py": [
        "837880fe3b94358cbb9479c5f2b488f4f11e20451cac9a0fe4a754212f892691",
        "c7dd916991b684a00652a969bff3f38501ee6bf02d84530ad5500df332f6a9ad"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "41cb739e17148301c98a319091a1c2dc6cef6619dc4001815052728585890c87",
        "3c58d5e7f0e2b88bb7ac1e37619dd9205fd12df7e663d20214cbdea3023f6ad5"
    ],
    "NekoWidget/ci/test-preflight-ci.py": [
        "6fb7f29feec618ea9b9e6ad2a85885a78c2c6a4abe31d38371c8de832be7465e",
        "ebcb7b0e28401f197dce04dc39c919bfee751a1463c48259700682540a40b4ea"
    ]
}

# Gallery can be omitted only when render/selection inputs and Widget target
# membership are unchanged. The reviewed shared core/log edits are still built
# and exercised by the required runtime jobs; they are not rendering changes.
DELIVERY_GALLERY_INPUT_PREFIXES = (
    "NekoWidget/NekoWidgetWidget/", "NekoWidget/Shared/Models/",
    "NekoWidget/Shared/UI/", "NekoWidget/NekoWidget/Assets.xcassets/",
)
DELIVERY_GALLERY_INPUT_PATHS = WIDGET_BEHAVIOR_PATHS | WIDGET_LAYOUT_PATHS | {
    "NekoWidget/Shared/PersonalWidgetMembershipStore.swift",
    "NekoWidget/NekoWidget/Services/CanonicalPreviewBuilder.swift",
}

# One reviewed beta-disabled access-policy and personal Widget batch. Names
# and full sources are pinned; this is not a generic shared/storage allowance.
MEMBERSHIP_ACCESS_NEW_PATHS = frozenset({
    "NekoWidget/NekoWidget/Services/MembershipAccessContext.swift",
    "NekoWidget/Shared/MembershipAccessPolicy.swift",
    "NekoWidget/Shared/PersonalWidgetMembershipStore.swift",
    "NekoWidget/ci/verify-membership-access.swift",
    "NekoWidget/ci/verify-personal-widget-membership.swift",
})
MEMBERSHIP_ACCESS_PATHS = MEMBERSHIP_ACCESS_NEW_PATHS | {
    CI_WORKFLOW,
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj",
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift",
    "NekoWidget/NekoWidget/Info.plist",
    "NekoWidget/NekoWidget/Views/LikedPhotosView.swift",
    "NekoWidget/NekoWidget/Views/MainTabView.swift",
    "NekoWidget/NekoWidget/Views/PairingView.swift",
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift",
    MEMORY_TEST_PATH,
    "NekoWidget/NekoWidgetUITests/WidgetPlacementScreenshotUITests.swift",
    "NekoWidget/NekoWidgetWidget/DailyPersonalPhotoIntent.swift",
    "NekoWidget/NekoWidgetWidget/Info.plist",
    "NekoWidget/NekoWidgetWidget/NekoWidgetEntry.swift",
    "NekoWidget/NekoWidgetWidget/NekoWidgetTimelineProvider.swift",
    "NekoWidget/NekoWidgetWidget/NekoWidgetView.swift",
    "NekoWidget/Shared/Storage/PersonalRediscoveryStore.swift",
    "NekoWidget/ci/verify-personal-rediscovery.swift",
}
MEMBERSHIP_ACCESS_COMPANION_PATHS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "preflight-ci.py", "test-preflight-ci.py",
))
MEMBERSHIP_ACCESS_DATA_REVIEW = "beta-disabled-membership-access"
# Frozen after product review against the verified maintenance baseline 00a6c5a.
MEMBERSHIP_ACCESS_DIGESTS = {
    ".github/workflows/ios-build.yml": (
        "4dc939b36d7b9b5c4564671364acd764977aeb7007421b4a87aaf71cf6d89f2f",
        "090c248bd85a2929804e40d86748496d3493f0add340f6e3a364e6ca3afb905c"),
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj": (
        "b753df528a35a9d4c2a4f3afd80923b5e9be06cf847a1fe48a274bec9073155a",
        "c4769d9f3be8183f296224d7498c624bf0355236ccc02cbb97b9893d71aa125e"),
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift": (
        "0529d509155c6e971a5d03c9b8cacc19f695a9e23fec71f444f904f9a364de31",
        "3409a87de7fb2428406e1b72de52bdd28137bf346ac972aed2a5da6350c44ac3"),
    "NekoWidget/NekoWidget/Info.plist": (
        "26887a735c6525eb0294a3aee9a7f02c0d06cbc917ad0da69aef64b810a4b822",
        "f6a99d273d4456d1a692e6aa11268aabe9731acda464f191c50f7da4525a4bb7"),
    "NekoWidget/NekoWidget/Services/MembershipAccessContext.swift": (
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "c848b555a68fd192ec1381a022d232b18805315ba32a6a3c254979dbf72f1cf5"),
    "NekoWidget/NekoWidget/Views/LikedPhotosView.swift": (
        "37e7ff3fa884fd627609ab99e8cfee58a0dab05dba64098c17eaa7eed8667595",
        "697bb628875ff60c75e2dd132ada81791f7de8ef709cce9ba5c7bb7a5ac2b2d3"),
    "NekoWidget/NekoWidget/Views/MainTabView.swift": (
        "06d3a463747689da0bbd54010d2676f248764e0a549a0c839196cb97f0fb5fea",
        "da95b47e229a4879d75ecf2ddcb94ca9be337962405ccf12a044bb2edf48b792"),
    "NekoWidget/NekoWidget/Views/PairingView.swift": (
        "726f6e5d66f1f431a242f1301f268cfbf69020b2685e9969d07153fb619d852e",
        "c1d3e05fe2bee6ba79c9462a7ab6d17f8ae8b605b976b580cdf764317172d25f"),
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift": (
        "e18221d6e90ccd631bea05144e996a09e3343916e659642cc5ef665f2440c7e2",
        "9098cfcf06b1644aca75c9071ddf0555b97838ccd443a4b7538223a04649909c"),
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": (
        "18b99383c189fecfd099455c3b8ba7e3ff43ca4f972be3569dbe32b815c4330a",
        "2cbc9801d7d5de425a6d417575746fce4bb810626f5d8044025f980f17c2c1a2"),
    "NekoWidget/NekoWidgetUITests/WidgetPlacementScreenshotUITests.swift": (
        "70db4808ff0a9e8f07569b484b4acd432989b41c1b4359da95400fc5f4bd8e77",
        "c3c081a87c02d1407e576d059ab16b2e07fb79502d73dbae76bb12f89ac3fc34"),
    "NekoWidget/NekoWidgetWidget/DailyPersonalPhotoIntent.swift": (
        "01608c4581dfea53093f464a8657559e5f81ebdbfe250991c5b2fed61e9963f8",
        "8dedc3eedf885e060aadd51683cebe7c3d9454862c7699859803e5b71021752f"),
    "NekoWidget/NekoWidgetWidget/Info.plist": (
        "98a6c9eca88e12c293b2af6e3a03324127b6121a4e42b030b9859b88085c304a",
        "f20d79c59d3dc48e777d990a07d3e7b4858e8550c109baa61e84be758f23d109"),
    "NekoWidget/NekoWidgetWidget/NekoWidgetEntry.swift": (
        "ab0b2783745d37fc02336b046471c473a6e6b50eed9a516867ecebb326b9a5d4",
        "a9f856f4c472d6d7c9cebe66c2925bd9758a3a9c2a10931d8718e2485301a267"),
    "NekoWidget/NekoWidgetWidget/NekoWidgetTimelineProvider.swift": (
        "d013a90bf03125a562d94d0054daf5f8d00a618435fc067dc05537c627b0d532",
        "97c64e07d95cb1be67470c0e5079a80562949975fe47f6f9c899204d8a25004e"),
    "NekoWidget/NekoWidgetWidget/NekoWidgetView.swift": (
        "e407227ba9de3ba7557896e2146df7e96da7a24a47896d70b4c5fd4725fabee7",
        "a8c7fdfd67e6150c4e7d41711cec7549aee4b7472fc7cf5b784e80583f335d2d"),
    "NekoWidget/Shared/MembershipAccessPolicy.swift": (
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "df932aa88492e21407386dda36153991c7b5f4b63c769dbf203fc8847dd30a33"),
    "NekoWidget/Shared/PersonalWidgetMembershipStore.swift": (
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "7280f5aec7a3d73d36fa6ed54f870a517c070517d0bb836292ff00a3ede998e6"),
    "NekoWidget/Shared/Storage/PersonalRediscoveryStore.swift": (
        "78806d2f02bea421994714697109de9c557a059806c6297691778cf9159761c7",
        "35863bb0a2bbbbd94b0a68cfdf4facadca32e04e6ee1639059c9e41db5ca18f2"),
    "NekoWidget/ci/verify-membership-access.swift": (
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "c4d249ce17932482f218d3eb124de9b0439ab27521270f90711cee67f67472e4"),
    "NekoWidget/ci/verify-personal-rediscovery.swift": (
        "24136ae98b721c1cff64b007bba81a027e66436baa8d121b6195fbce841d2fdf",
        "891dcbcbb344637ad8478c4f11f41b794e303bfc6031bbf77d59d64301eff462"),
    "NekoWidget/ci/verify-personal-widget-membership.swift": (
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "b103a5260b17d1dc37a70b709569d5702a18a20e1ccfa1a2e0ead55cef8cc329"),
}
# Canonicalize only this exact literal for the selector's recursive binding.
MEMBERSHIP_ACCESS_COMPANION_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "a80329eff4f7e370926bcd2192a59b511349ec386399b80d26664a074b7b0f72",
        "e4d3acad7d0f33dc724f50d47e19a611f737e80fbd971a5e9afe2e23a6713472"
    ],
    "NekoWidget/ci/plan-ios-ci.py": [
        "6c5b35975a2dcbf9d798ad9a864395caa3d96d8e7d9a8c53c488786eb640c273",
        "60ab4df06ed3ec717e9b30b727f9f571c1171d0e1832ed8437dd2046e37a4552"
    ],
    "NekoWidget/ci/preflight-ci.py": [
        "28a1b707f3e3e6ac57e130b0262687015f82a85b08d53a466448313c5405df2c",
        "e3676597b870ef3d2de1820a61183cf490418a5fceb0d45d0f9a5a1b97ae8ac3"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "f74bc554cf4f7e1e7df977d21aac0b64884fdd98edc579c0e38fabe1ba2001ad",
        "16210a94b9be1f75eb5b4706fc13c94c90bbbed09fd6bedda780789ba676e3f7"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "37fc742e9f05db41979af912cc9ec62f0e53e68a23a4d8da5eec7d2e6b6dd6da",
        "3f96d1e290d79095e5fadf09c655a6a1737c09e8006e7ac93b2145a41f6a411f"
    ],
    "NekoWidget/ci/test-preflight-ci.py": [
        "056bfc101e76fad17e3edd4a323643bb8002f8593c867dd55f37f03310ef1d46",
        "156c1f68831e93e30828ea70126795e98e91dbe321080031a8722b3e00544669"
    ]
}
MEMBERSHIP_ACCESS_WORKFLOW_ADDITION = r'''      - name: Verify membership operation boundaries
        working-directory: NekoWidget
        shell: bash
        run: |
          set -euo pipefail
          xcrun swiftc -parse-as-library Shared/MembershipAccessPolicy.swift \
            ci/verify-membership-access.swift -o "$RUNNER_TEMP/verify-membership-access"
          "$RUNNER_TEMP/verify-membership-access"
          xcrun swiftc -parse-as-library Shared/MembershipAccessPolicy.swift \
            Shared/PersonalWidgetMembershipStore.swift ci/verify-personal-widget-membership.swift \
            -o "$RUNNER_TEMP/verify-personal-widget-membership"
          "$RUNNER_TEMP/verify-personal-widget-membership"

'''

# One disabled membership-offer batch against main 4bfd23c. The added-file
# exception is limited to these two names and still requires full-source hashes.
MEMBERSHIP_OFFER_NEW_PATHS = frozenset({
    "NekoWidget/NekoWidget/Services/MembershipOfferModel.swift",
    "NekoWidget/NekoWidget/Views/MembershipOfferView.swift",
})
MEMBERSHIP_OFFER_PATHS = MEMBERSHIP_OFFER_NEW_PATHS | {
    "NekoWidget/NekoWidget/Services/PlusPurchaseStore.swift",
    "NekoWidget/NekoWidget/Services/BillingAPIClient.swift",
    "NekoWidget/NekoWidget/Views/SettingsView.swift",
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift",
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj",
    "NekoWidget/ci/test-plus-purchase-foundation.py",
    MEMORY_TEST_PATH,
}
MEMBERSHIP_OFFER_COMPANION_PATHS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "test-ci-lanes.py",
))
MEMBERSHIP_OFFER_DATA_REVIEW = "disabled-membership-offer"
# Frozen after independent review against main 4bfd23c; native rendering is still required.
MEMBERSHIP_OFFER_DIGESTS = {
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj": (
        "aa087996972ec11b7f4bb6026df7cb853721b87624bb14de8c5335650de8b3ab",
        "b753df528a35a9d4c2a4f3afd80923b5e9be06cf847a1fe48a274bec9073155a"),
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift": (
        "6e8e034963f28383462ee082c924260d8d5d775a1150a35d4f16975af331fbad",
        "0529d509155c6e971a5d03c9b8cacc19f695a9e23fec71f444f904f9a364de31"),
    "NekoWidget/NekoWidget/Services/BillingAPIClient.swift": (
        "721ce6f8362b090174a8938fd3461c9d64f66d70bc644db37b185c25ee7b3157",
        "ffbe17d88966fc9f3fea453ed9717ad5cefdd8baaa7739f338ec8026436102e3"),
    "NekoWidget/NekoWidget/Services/MembershipOfferModel.swift": (
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "6e7a3230b4b90895ff13ada6e94281fb93c12980c6e18836617ac7a46c09f19e"),
    "NekoWidget/NekoWidget/Services/PlusPurchaseStore.swift": (
        "42beaa2e57babc0bc95a1a2fa310ad52c7d009074811e10033d3b11160adb3fc",
        "cd65fc08544973df139a3fc9a35e0ddb6827624001abbcc71b25cf0ec0e5f0a0"),
    "NekoWidget/NekoWidget/Views/MembershipOfferView.swift": (
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "4c9f016cb91a70508550cdd7b9e372c739bb182d6dc67b15b7dc64964cde4f7c"),
    "NekoWidget/NekoWidget/Views/SettingsView.swift": (
        "1cbce0c9db5eb1dc879c3ec48ce5b63e41829ac0609506a6e9ca163061f1b28d",
        "99a7586bb10a776bdda193521501b1c1b532ffb161dbfb776a02ce319d803910"),
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": (
        "48ff3e40a551958cbaa8089a1d3e2f33901ba8a954959d2d80175e685efefa2b",
        "18b99383c189fecfd099455c3b8ba7e3ff43ca4f972be3569dbe32b815c4330a"),
    "NekoWidget/ci/test-plus-purchase-foundation.py": (
        "9830f3bc4051a9fa6a03cd6824da584269d9e7564979f91c73c4b42cff3ffdae",
        "80caa5bfefcef3e642281704bfd01338462527ea0f590cc20f926998bab8d08e"),
}
# Canonicalize only this exact literal to avoid a recursive selector digest.
MEMBERSHIP_OFFER_COMPANION_DIGESTS = {
    "NekoWidget/ci/ios_ci_scope.py": [
        "d8f9da63a05dcacf2cc0dade83bfdea5a9f019902dfa22de5143bd17ba30f0fe",
        "0c3a151cb4a21ea54f07e4c1fbde65dc71b61041f6af2a723eb54cc7994cb069"
    ],
    "NekoWidget/ci/plan-ios-ci.py": [
        "d17140c3a735ee3bedca22098d988295776cde11dd2d03e4122feca86e9624e1",
        "367bd2ee2e01b6cf9a21aa17834c1ba91efcfa23e0f21df16a936b99f62c21e9"
    ],
    "NekoWidget/ci/reviewed-app-ui.json": [
        "efb71d2aa14729fb81901d912680c490ac3edf92e8ca7ec9c018686da01e3779",
        "f74bc554cf4f7e1e7df977d21aac0b64884fdd98edc579c0e38fabe1ba2001ad"
    ],
    "NekoWidget/ci/test-ci-lanes.py": [
        "51fc43de7637decd5902a36d868d206e04e4c43d61fb89e43c1f689ccfafa121",
        "55f13392f5fcf71da8c47a7578a6361f9fa7a537a6c650c5d63aead98061b51f"
    ],
    "NekoWidget/ci/test-plan-ios-ci.py": [
        "eba4ae1998d987bd1116fbf82508c2dd3c5ec514bc80bfb73e2b7affe6219665",
        "b1f912925dad23023c60d5e42a8ca217bd9ae58edd8336fee9074dded8cba225"
    ]
}

PAIRING_EXPLANATION_BEFORE = '                return "相手との共有を停止できたことを確認してから、このiPhoneの共有鍵と一時的な届いた写真を削除します。通信に失敗した場合は削除しません。相手が「自分のお気に入りに追加」で写真アプリへ保存した写真は削除できません。"'
PAIRING_EXPLANATION_AFTER = '                return "相手との共有を停止できたことを確認してから、このiPhoneの共有鍵と一時的な届いた写真を削除します。通信に失敗した場合は削除しません。共同記録も開けなくなるため、取り下げたい自分の写真や言葉があれば、先に共同記録で操作してください。相手が「自分のお気に入りに追加」で写真アプリへ保存した写真は削除できません。"'

def family_presentation_changes(changes):
    if not FAMILY_COMPANION_PATHS <= changes.keys():
        return False
    if tuple(source_digest(text) for text in changes[FAMILY_PRESENTATION_PATH]) != FAMILY_PRESENTATION_DIGESTS:
        return False
    before, after = changes[PAIRING_EXPLANATION_PATH]
    return (before.count(PAIRING_EXPLANATION_BEFORE) == 1
            and after == before.replace(PAIRING_EXPLANATION_BEFORE, PAIRING_EXPLANATION_AFTER, 1))


ARCHIVE_PICKER_MANIFEST = "NekoWidget/ci/archive-picker-ui.json"
# One reviewed integration batch, not general permission to change these files.
# Require all three: the real picker regression and its seed must accompany the
# presentation fix. Storage, configuration, AppRoot and workflow stay outside.
ARCHIVE_PICKER_PATHS = frozenset({
    "NekoWidget/NekoWidget/Views/PersonalArchiveView.swift",
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift",
    "NekoWidget/ci/run-sharing-runtime-matrix.sh",
})
# Exact app-only candidate 1a25992 against a4df484; not a generic service exemption.
# CI mapping is merged independently before the product; mixed CI/product diffs
# and any changed project membership or source contents fall back to full.
EVACUATION_DIGESTS = {
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj": [
        "9ded4b4678a9bcce8986d56ea449a39784b219c9de33b487e4f4901e87095dfd",
        "a9e87b8c968fefee4897e6f9466cd8aa9a01136d76c75d727b4b26c9466fb687"
    ],
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift": [
        "5ca2c4327955ed343e8ba8b1f38d8155e42dfe43f9e5cb163c6966c82fcdff79",
        "630aed404a3fe4716dfd173a1a9750a0e9a8bfd33a1ed2b905b423bf060ac07e"
    ],
    "NekoWidget/NekoWidget/Services/EvacuationExporter.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "97ce4fa197c50302398e61a4856a03c9573a4d08a00437c67622c11ffc0973a3"
    ],
    "NekoWidget/NekoWidget/Services/EvacuationPlan.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "b510c99c3ae133950fa64b6ea80dccdf2cea773010faa640f92dcbb44fe9ff11"
    ],
    "NekoWidget/NekoWidget/Services/EvacuationStore.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "2b9c041e97b3c172fafaa47ca1d8beff7487033d869e41a8cf904e8292ed24bc"
    ],
    "NekoWidget/NekoWidget/Views/EvacuationFixtureView.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "b682cae3a23b50ae434eadaa87c3247e8061dbae2b7d039497b2b5e8af3018df"
    ],
    "NekoWidget/NekoWidget/Views/EvacuationPreparationView.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "a0f91f48080e8562c6ea6af46419f8330c0c5c8a3e8f11f581f9d9c4db3e3b5f"
    ],
    "NekoWidget/NekoWidget/Views/MainTabView.swift": [
        "6c1dab0aae15847507c745869598dd63b5062e43efd10446e8a5367c98b4ed75",
        "0e31956254fdf61505a7ac879bd264211359abd314ab166dcb2fcf228f6cb2eb"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "50dee0129496b71d3081330d84973e7d0373d5de32ecc9541f7bed605e049bbf",
        "3c09ece1962d10f05aa8bd93be9694bf0d528453e19bb15ea706c0c947f5d797"
    ]
}
EVACUATION_PATHS = frozenset(EVACUATION_DIGESTS)
EVACUATION_NEW_PATHS = frozenset(path for path, pair in EVACUATION_DIGESTS.items()
                                if pair[0] == hashlib.sha256(b"").hexdigest())
EVACUATION_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testEvacuationPackingPersistsAndPrivateFieldsStayOutOfPreview",
    "testEvacuationUnregisteredCatCanCreateAndRestoreRecord",
    "testToolsReplaceAlbumShowcaseEntryAtStandardAndLargeText",
))


def reviewed_evacuation_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == EVACUATION_PATHS
            and all(list(map(source_digest, changes[path])) == EVACUATION_DIGESTS[path]
                    for path in EVACUATION_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], EVACUATION_TESTS))


# Independently reviewed care handoff b01ca71 against main d0fee4f.
# All nine before/after sources are fixed; no general exemption for new services.
CARE_HANDOFF_DIGESTS = {
    "NekoWidget/NekoWidget.xcodeproj/project.pbxproj": [
        "a9e87b8c968fefee4897e6f9466cd8aa9a01136d76c75d727b4b26c9466fb687",
        "d1b604d3f2821eb01905e7157c9b719b753eed737c3e1624d85d60496981d9d7"
    ],
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift": [
        "630aed404a3fe4716dfd173a1a9750a0e9a8bfd33a1ed2b905b423bf060ac07e",
        "8d2f1f301013c69d95bd5938d12ca45aa0d59fb13875dd10471b42520ffb884e"
    ],
    "NekoWidget/NekoWidget/Services/CareHandoffExporter.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "9e4f9d62783402f1dbedeb93259e96038320acc7fcbddc4556ec239a2b94991c"
    ],
    "NekoWidget/NekoWidget/Services/CareHandoffPlan.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "ff2725661ca6fcaae9154d6dbaa402853d90386fa81fe6bd6811677022d3bb02"
    ],
    "NekoWidget/NekoWidget/Services/CareHandoffStore.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "8ffcd64e8c9e257abbb933aa7e20bbcfcae80f746a4c1ce29f3f09caad651ccb"
    ],
    "NekoWidget/NekoWidget/Views/CareHandoffFixtureView.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "19e6426cc384e178067b030de6d93daf111d3c8c713b60d103e329f2d1e325fd"
    ],
    "NekoWidget/NekoWidget/Views/CareHandoffView.swift": [
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "4fa48bd4e0adaf66023eff35015ca473e1b21f23606ec0600d9fb35fa2917a2a"
    ],
    "NekoWidget/NekoWidget/Views/MainTabView.swift": [
        "0e31956254fdf61505a7ac879bd264211359abd314ab166dcb2fcf228f6cb2eb",
        "dbe2ef1d35ed00405f525372cbf80108dc6a96ca348934917876f4be17cbe328"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "4bf5660570114cf9994d7fcaec79a7ac608a71669b82f6beed4e2bab6e35a06d",
        "739c8f8e91760402f6e65bf487cca8828fda497d653ea2aedb3625e5830728c3"
    ]
}
CARE_HANDOFF_PATHS = frozenset(CARE_HANDOFF_DIGESTS)
CARE_HANDOFF_NEW_PATHS = frozenset(path for path, pair in CARE_HANDOFF_DIGESTS.items()
                                  if pair[0] == hashlib.sha256(b"").hexdigest())
CARE_HANDOFF_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testCareHandoffUnregisteredCatSavesAtLargeText",
    "testCareHandoffSelectionPrivacyAndPDF",
    "testToolsReplaceAlbumShowcaseEntryAtStandardAndLargeText",
))


def reviewed_care_handoff_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == CARE_HANDOFF_PATHS
            and all(list(map(source_digest, changes[path])) == CARE_HANDOFF_DIGESTS[path]
                    for path in CARE_HANDOFF_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], CARE_HANDOFF_TESTS))


# One independently reviewed app-only snapshot batch against 7b79cb6.
# Exact complete before/after sources; no arbitrary storage/fixture exception.
# Mapping is merged separately, so mixing control-plane files fails closed.
TOOL_CAT_AUTOFILL_DIGESTS = {
    "NekoWidget/NekoWidget/Services/CareHandoffPlan.swift": ["ff2725661ca6fcaae9154d6dbaa402853d90386fa81fe6bd6811677022d3bb02", "086a37e76a380633ec274f78f7d35d3e9776ca73236a28189d8b0ad92929221b"],
    "NekoWidget/NekoWidget/Services/CareHandoffStore.swift": ["8ffcd64e8c9e257abbb933aa7e20bbcfcae80f746a4c1ce29f3f09caad651ccb", "513db4e3dcb9bd131d25a8e88ba2e5696538e120c2ab684f1a3345000288ea99"],
    "NekoWidget/NekoWidget/Services/EvacuationPlan.swift": ["b510c99c3ae133950fa64b6ea80dccdf2cea773010faa640f92dcbb44fe9ff11", "41f8ea8687420287a25f6cc48403e799fcf40be8a8396c20cdd0b574a144d67a"],
    "NekoWidget/NekoWidget/Services/EvacuationStore.swift": ["2b9c041e97b3c172fafaa47ca1d8beff7487033d869e41a8cf904e8292ed24bc", "69d4f1653c54f7ec02c5fd0ae5321ce7b251a620f0ba24a888c1b9423dd75d61"],
    "NekoWidget/NekoWidget/Views/CareHandoffFixtureView.swift": ["19e6426cc384e178067b030de6d93daf111d3c8c713b60d103e329f2d1e325fd", "30f3b00bf7ddca9b6e78fc73aafc30abd91d7765125d714e31c6fbd534c3d18b"],
    "NekoWidget/NekoWidget/Views/CareHandoffView.swift": ["4fa48bd4e0adaf66023eff35015ca473e1b21f23606ec0600d9fb35fa2917a2a", "2f88925559fc7d2f7f7838f722b7cec7e423d8b9371902018ffe27c819faa8c2"],
    "NekoWidget/NekoWidget/Views/EvacuationFixtureView.swift": ["b682cae3a23b50ae434eadaa87c3247e8061dbae2b7d039497b2b5e8af3018df", "aea6313e1f514bac82f532f6992da974643d317757f2907b83380b5fc7c3f374"],
    "NekoWidget/NekoWidget/Views/EvacuationPreparationView.swift": ["a0f91f48080e8562c6ea6af46419f8330c0c5c8a3e8f11f581f9d9c4db3e3b5f", "4d531748502840a71c343611b720bfada66a82ac2043ddb5b6e7122c54186106"],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": ["ad132430d184c9b7f2f224c06f58e36d0884596e4ad402b72e9665a3b4eea002", "07cfaf51da95a73c5bf8203fc072588f6611fd135a968aa3366efc6dc924d182"]
}
TOOL_CAT_AUTOFILL_PATHS = frozenset(TOOL_CAT_AUTOFILL_DIGESTS)
TOOL_CAT_AUTOFILL_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testCareHandoffAutofillIsRealOutputAndEditedValueSurvivesRestart",
    "testEvacuationAutofillKeepsMealDetailsAndIndependentPhotoAtLargeText",
    "testCareHandoffUnregisteredCatSavesAtLargeText",
    "testCareHandoffSelectionPrivacyAndPDF",
    "testEvacuationPackingPersistsAndPrivateFieldsStayOutOfPreview",
    "testEvacuationUnregisteredCatCanCreateAndRestoreRecord",
))


def reviewed_tool_cat_autofill_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == TOOL_CAT_AUTOFILL_PATHS
            and all(list(map(source_digest, changes[path])) == TOOL_CAT_AUTOFILL_DIGESTS[path]
                    for path in TOOL_CAT_AUTOFILL_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], TOOL_CAT_AUTOFILL_TESTS))


# Text candidate refresh against main 252642b; exactly ten reviewed app-only
# sources and three existing owning cases. Photos, manually edited/cleared or
# checked records and immutable public copies remain unchanged. This is not a
# generic storage allowance; control files must be merged separately first.
TOOL_CANDIDATE_REFRESH_DIGESTS = {
    "NekoWidget/NekoWidget/Services/CareHandoffPlan.swift": ["086a37e76a380633ec274f78f7d35d3e9776ca73236a28189d8b0ad92929221b","a36ad9cdf6d238b6bd7a0f2838a89358df885ff51f789d6d299cc7eccd5e2743"],
    "NekoWidget/NekoWidget/Services/CareHandoffStore.swift": ["513db4e3dcb9bd131d25a8e88ba2e5696538e120c2ab684f1a3345000288ea99","99813dceb50471f50602f59c3c3a377092588e7b20c504487f92e6190b197384"],
    "NekoWidget/NekoWidget/Services/CatPreparednessStore.swift": ["a92e7d7a49be45e0334310b3c520e6af5893d63fcedfa93b2f111fe54a6d5a59","d4494fd8751086c7f5b7a030ae9a3cfd8e516c0a1dcd738bde2063929394bc8c"],
    "NekoWidget/NekoWidget/Services/EvacuationStore.swift": ["69d4f1653c54f7ec02c5fd0ae5321ce7b251a620f0ba24a888c1b9423dd75d61","2dee7a1ea5e42a1d885a932c7733c3e18c6a2fc5f3739a0479c58f806a39a766"],
    "NekoWidget/NekoWidget/Views/CareHandoffFixtureView.swift": ["30f3b00bf7ddca9b6e78fc73aafc30abd91d7765125d714e31c6fbd534c3d18b","c7deb6a4b7381bb956c39bf5945da5ddebbafa95252d5488141ca36e3790d019"],
    "NekoWidget/NekoWidget/Views/CareHandoffView.swift": ["2f88925559fc7d2f7f7838f722b7cec7e423d8b9371902018ffe27c819faa8c2","ff57b6fefca8351b771494eebf5c6a83ba4e6ac9f60bc10528a021b8a9b24012"],
    "NekoWidget/NekoWidget/Views/CatPreparednessView.swift": ["59329e7d5f6730cb68d2a79a044320cf6a95f18572e7519fa01d8c8ecad3e6fb","9b85b12e80672facd0a23a3bdb8c2f4a3ba95816605847b34407a2d2651cc4ea"],
    "NekoWidget/NekoWidget/Views/EvacuationFixtureView.swift": ["24afb79a9832d638b693cb2d502b633c9abd5f9a7917ef498af145327727e150","f832d5bb7b26df3df15f86546cdc22c773990b71283c3e1ec608b3092d57000d"],
    "NekoWidget/NekoWidget/Views/EvacuationPreparationView.swift": ["4d531748502840a71c343611b720bfada66a82ac2043ddb5b6e7122c54186106","2f2e6251d4ffec24778232ce9937e365b2e7376a83d9c39d3865c7b6b99e0eab"],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": ["02d7a9a7434586d344f07eb4d26c12bf7f9fca95786bc7c2b4c5395bfbe049c3","8d9f0b41438a83bcd6a981a126a9a614fad35f4e391982cd42d764b3991cc732"],
}
TOOL_CANDIDATE_REFRESH_PATHS = frozenset(TOOL_CANDIDATE_REFRESH_DIGESTS)
TOOL_CANDIDATE_REFRESH_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testCareHandoffAutofillIsRealOutputAndEditedValueSurvivesRestart",
    "testEvacuationAutofillKeepsMealDetailsAndIndependentPhotoAtLargeText",
    "testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF",
))


def reviewed_tool_candidate_refresh_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == TOOL_CANDIDATE_REFRESH_PATHS
            and all(list(map(source_digest, changes[path])) == TOOL_CANDIDATE_REFRESH_DIGESTS[path]
                    for path in TOOL_CANDIDATE_REFRESH_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], TOOL_CANDIDATE_REFRESH_TESTS))

# Fixed selected export + renewable native restore batch. Other tracked inputs,
# including the unchanged owning UI inventory, are fenced by the planner.
# c0a1363 -> 7dc988f; merge reviewed controls before candidate native work.
RESTORE_PAGES_DIGESTS = {
    "NekoWidget/NekoWidget/Services/AppRecordPersistence.swift": [
        "e464c372660a9d21a26b80ff6df95f994a61fd410cf827803c4d0f682fbc1e67",
        "985d024153f1602a8eca7a0f42ee70d85edb30fa6f1fb24a0e564923d74e44f9"
    ],
    "NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift": [
        "9c72c83db626518536b56066574d17a6f8b08bafe72ab2bd847f8a73b8bcaa9d",
        "4300d8415f95f0b81c5d0680bf461837fc16ed593f65142f56751b43f08fadc4"
    ],
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift": [
        "586058c2cacf97bd0ea7e020a38d21ff1fe0044ee6b4279228575968ec3aa85c",
        "7a95acdec58c4bfd353777703e9f294b9bfcb6467146fea268727ff999cf9855"
    ],
    "NekoWidget/NekoWidget/Services/ToolPreservation.swift": [
        "854ac2538c9bd0621e0bbf40b2750f75842839896a38e9a87a2694e4c903bfff",
        "4c6ce3a1234e45ba57ca63aa1abd1133306fe30e201723e426943160bda7734c"
    ],
    "NekoWidget/PreservationService/src/export-page.ts": [
        "936ffaaa1196338356db0959c1542e3c0a25e114e09464837c139139eeb992f0",
        "324bb3a5d4fad1a663d9c01f0d9da990f4e82d3da9944ac6ca80c932fbfaef4a"
    ],
    "NekoWidget/PreservationService/test/export-page.test.ts": [
        "1d2bbf1dd4d6f1ef094a2cac032e388802db2937c59b7b12011c3ac59f22edff",
        "d1362f8ad70045f84fe88049c431fc152cc5ec3d57ecec540b75007e93750414"
    ]
}
RESTORE_PAGES_PATHS = frozenset(RESTORE_PAGES_DIGESTS)
RESTORE_PAGES_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testAutomaticPartitionedRecordsMigrationAndRestore",
    "testAutomaticRestoreProtectsUnsavedMemoDraft",
    "testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity",
    "testManagedPreservationMembershipLinkConsentAndRetry",
    "testManagedPreservationAccountDeletionRetainsReceiptAndCompletes",
))


def reviewed_restore_pages_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == RESTORE_PAGES_PATHS
            and all(list(map(source_digest, changes[path])) == RESTORE_PAGES_DIGESTS[path]
                    for path in RESTORE_PAGES_PATHS)
            and memory_tests_available(managed_validation_source(changes, MEMORY_TEST_PATH), RESTORE_PAGES_TESTS))


# Account-only settings avoid the archive list; archive presentation is unchanged.
# Fixed sources: fbed075458dde5c111dbe15f13fccb08dc50423e ->
# b77cbc1dc837fa3f7e8cadce17c940f9354b30cc. These complete app/test inputs
# retain full Build, Photos bootstrap, both-OS runtime and three owning UI cases.
# Merge controls first; mixed controls, storage, backend, Widget or workflow
# changes cannot enter this exact batch.
SAVE_SETTINGS_LIST_RACE_DIGESTS = {
    "NekoWidget/NekoWidget/Services/AppRecordPersistence.swift": ["3db31bb36da7f54c63a4f143dba2a91a505b3c28ccd1ba996e4251f2fc63a328", "e464c372660a9d21a26b80ff6df95f994a61fd410cf827803c4d0f682fbc1e67"],
    "NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift": ["7cc1f7563a3dbc3a83866e42baa90f3e4b288e52bb61901f88d08cf9a91588ca", "76397ffdecb4da7c7fa596a2a509a39fff7278eefd0ad3daf291624b0039225f"],
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift": ["8f13a836f44d042fb4ef182da72f92dea0bf531b4b35388ad571ae7ff72bf00b", "586058c2cacf97bd0ea7e020a38d21ff1fe0044ee6b4279228575968ec3aa85c"],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": ["d47d906bab36fc9e5c56e6a192702883f8c9ed4232c754d76fc9e2da3d1c0834", "ec1fa276c94f55f9a1d4eac79d888f0910e73c93264b78e4faecb3c1383054e3"],
}
SAVE_SETTINGS_LIST_RACE_PATHS = frozenset(SAVE_SETTINGS_LIST_RACE_DIGESTS)
SAVE_SETTINGS_LIST_RACE_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testAutomaticRestoreProtectsUnsavedMemoDraft",
    "testManagedPreservationMembershipLinkConsentAndRetry",
    "testManagedPreservationAccountDeletionRetainsReceiptAndCompletes",
))


def reviewed_save_settings_list_race_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == SAVE_SETTINGS_LIST_RACE_PATHS
            and all(list(map(source_digest, changes[path])) == SAVE_SETTINGS_LIST_RACE_DIGESTS[path]
                    for path in SAVE_SETTINGS_LIST_RACE_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], SAVE_SETTINGS_LIST_RACE_TESTS))


# A single owner-bound journal filename comparison and its DEBUG/native probes.
# Full before/after sources are pinned, including both existing owning cases.
# No other stores, lifecycle, transfer/delete logic, UI, Widget, backend, signing,
# dependency or workflow inputs may change in this batch. Merge controls first.
JOURNAL_IDENTITY_DIGESTS = {
    "NekoWidget/NekoWidget/Services/ToolPreservation.swift": ["de11bb5b1fb6191b1a4218478fc5bce867a23a0816bf02cea3661b1f1e7ee677", "b2a8bd5d6bc8a7fc9b1018f470cfbb83bd08255e466533a8cb4a4bf224253e3e"],
    "NekoWidget/NekoWidget/Services/AppRecordPersistence.swift": ["98d7e3cfcd220b10d1932006708a5b111a97c50f51316c3e8f3173795dc04911", "839c32b5ebc88fb79a052fb7abb40403978f48aaeeaa689dbc3bf4364b948749"],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": ["624ffc0d888552db7ad179eaee25eb9e62e92984324adbbff89f8682beb7e293", "19852592adb28d3f31df8dd4020cc9c0a2b32cb755036528ff67f354eb84646d"],
}
JOURNAL_IDENTITY_PATHS = frozenset(JOURNAL_IDENTITY_DIGESTS)
JOURNAL_IDENTITY_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion",
    "testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity",
))


def reviewed_journal_identity_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == JOURNAL_IDENTITY_PATHS
            and all(list(map(source_digest, changes[path])) == JOURNAL_IDENTITY_DIGESTS[path]
                    for path in JOURNAL_IDENTITY_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], JOURNAL_IDENTITY_TESTS))

# Exact app-only identity/weight chooser batch against main 201c757.
# No model, migration, Widget, registration or workflow changes are admitted.
VET_SAVED_CAT_DIGESTS = {
    "NekoWidget/NekoWidget/Views/EvacuationFixtureView.swift": ["aea6313e1f514bac82f532f6992da974643d317757f2907b83380b5fc7c3f374", "24afb79a9832d638b693cb2d502b633c9abd5f9a7917ef498af145327727e150"],
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift": ["0badda5b62680993d67cace1ccdc94a85c78c70f8cd9f57513c22b1e2117ce75", "c78219faebdb02a35d989135e808ee09e51fcc6c7c52fe38b492e8428dc7653e"],
    "NekoWidget/NekoWidget/Views/VeterinaryVisitView.swift": ["2586726ca4db6cf8bf363f9599df7000e651d0c8bd8740c47339df9dea1acd75", "9969a6d280886b6e4224d1a57bd41494728c47becf4bb74deb274de3197cf3d9"],
    MEMORY_TEST_PATH: ["106f7e4b81d56c6e18ad416f33ae4d7503af79f1bc15ec3467d1f3b7be790773", "bdeff8b9a2d3899af790de67be0325c9816563548d3555ad55746b5283497fa1"],
}
VET_SAVED_CAT_PATHS = frozenset(VET_SAVED_CAT_DIGESTS)
VET_SAVED_CAT_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testWeightOnlyMemoRemainsReadableAndEditable",
    "testVeterinarySelectionIsExplicitAndRemovalKeepsSource",
    "testVeterinaryWithoutPhotoKeepsUnknownMeasurementDayAtLargestText",
))


def reviewed_vet_saved_cat_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == VET_SAVED_CAT_PATHS
            and all(list(map(source_digest, changes[path])) == VET_SAVED_CAT_DIGESTS[path]
                    for path in VET_SAVED_CAT_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], VET_SAVED_CAT_TESTS))


# Fixed presentation-only offer batch against main f52764e, product 49a6a65.
# Prices, eligibility, purchase/restore, triggers, policy and release flags are
# unchanged. One existing reading case covers both standard and AX5 text.
# Whole sources pin the XCTest additions to that case; no arbitrary helper,
# other-test, framework, registration, model or control changes are admitted.
MEMBERSHIP_COPY_DIGESTS = {
    "NekoWidget/NekoWidget/Views/MembershipOfferView.swift": [
        "c35bb3c64234e448de25ffae636525b0de5d1bf0be1e812cfe4a44546a489655",
        "f0b2d8073e3a0c3dc2284fa22f24f5f1c0a246c00213d5286b1e166be600ec75"],
    MEMORY_TEST_PATH: [
        "bdeff8b9a2d3899af790de67be0325c9816563548d3555ad55746b5283497fa1",
        "02d7a9a7434586d344f07eb4d26c12bf7f9fca95786bc7c2b4c5395bfbe049c3"],
}
MEMBERSHIP_COPY_PATHS = frozenset(MEMBERSHIP_COPY_DIGESTS)
MEMBERSHIP_COPY_TESTS = (
    "NekoWidgetUITests/SoloMemoriesUITests/testMembershipOfferExplainsExpiryWithoutChangingThePlan",
)


def reviewed_membership_copy_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == MEMBERSHIP_COPY_PATHS
            and all(list(map(source_digest, changes[path])) == MEMBERSHIP_COPY_DIGESTS[path]
                    for path in MEMBERSHIP_COPY_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], MEMBERSHIP_COPY_TESTS))


# Count/limit DTO validation and decimal capacity display, after the separately
# validated backend has reached main. Full source pairs include the existing
# runtime boundary helper and UI fixture; arbitrary client/test changes cannot
# borrow this profile. No Widget or shared storage input changes.
PRESERVATION_USAGE_DIGESTS = {
    "NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift": [
        "a67a83c01db86ef168fd3fa83aec95ffc0da300ff17409ef228ddf14772c9539",
        "03d2c4fcfc825ef90a4f6f8f8b5ef081830178987ab0603dc20ad08c9f849ecb"],
    "NekoWidget/NekoWidget/Views/ManagedPreservationView.swift": [
        "3801364b07b3a9b534c6151f6a4327be18e40133fc5fcd8ac2854e24f11549b7",
        "d1498a3d96088dcbeb142448ffbb10ca57fb3d731ebf86ca01c9398e420dcfdc"],
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift": [
        "ff60014cc19c5cc54267352bf12160fff6dc0ee00244842ce09d58b7a41edaf0",
        "676387c98d6eb129b2b41680b678f506c7afb5d95091c81490d0159a02b0e971"],
    MEMORY_TEST_PATH: [
        "967e9cb9d51fc7da7740f47bcfc0415e0d49003c0a5436cfbe9218233ba77825",
        "748f78e10fea47b0089696bd39968544c70aaf6c73ae7c9e47dca0d15812aeec"],
}
PRESERVATION_USAGE_PATHS = frozenset(PRESERVATION_USAGE_DIGESTS)
PRESERVATION_USAGE_TESTS = (
    "NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationMembershipLinkConsentAndRetry",
)


def reviewed_preservation_usage_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == PRESERVATION_USAGE_PATHS
            and all(list(map(source_digest, changes[path])) == PRESERVATION_USAGE_DIGESTS[path]
                    for path in PRESERVATION_USAGE_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], PRESERVATION_USAGE_TESTS))


# Exact reviewed presentation/assets in product 78a2c45 against main a178f8b,
# with the evidence-based unregistered-cat XCTest expectation in 008dc43.
# Git blob pairs include binary pixels; no arbitrary Assets or fixture allowance.
TOOLS_HUB_BLOBS = {
    "NekoWidget/NekoWidget/App/AppStoreScreenshotFixture.swift": ("0744d172120eb952a6b45723fe8ad3201421fec1", "485bf145e2325f66e6fdf7014349949138a695d9"),
    "NekoWidget/NekoWidget/Views/MainTabView.swift": ("74264327a6da9bb8e854fd48f794b5384d03e076", "2be7515f47e86fa27c60cf98e5f6858c117ad5c0"),
    MEMORY_TEST_PATH: ("d6f1f87a42aba8c632e59d9141f2a44b3fca7d01", "d1d9b2f49f2fe4eea90013df3c430035a8bc1cea"),
}
for _pose, _json, _png in (
    ("hide", "c74f4f752227cd900084dd02eba17c457286241a", "468f65001194c03df20da6f15b99b8fe9970c508"),
    ("peek", "5503acd2a2d7e0c6513061746a710d51d288167f", "dd135a34bd346204762362ef65804c7f77d6a284"),
    ("side-eye", "800b10d3a11d7dc4f9948df37805234b196c234d", "f0f4fe2cff1bd246fcd31d6607b2b616c5ee688b"),
    ("snug", "ababc5e9887fb353618932200ff3032ddd13f822", "c662fb814ef604d2a8ffc233a12f65edfb5568be"),
    ("tilt", "16fd71957aa12f9801425609fc7838dc2d8293c0", "29aeb97a1593590c0d4bcb5a4e17864a81261a4c"),
):
    _directory = f"NekoWidget/NekoWidget/Assets.xcassets/ToolCat-{_pose}.imageset/"
    TOOLS_HUB_BLOBS[_directory + "Contents.json"] = ("0" * 40, _json)
    TOOLS_HUB_BLOBS[_directory + f"cat-{_pose}.png"] = ("0" * 40, _png)
TOOLS_HUB_PATHS = frozenset(TOOLS_HUB_BLOBS)
TOOLS_HUB_COMPANIONS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "test-ci-lanes.py",
))
TOOLS_HUB_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testToolsReplaceAlbumShowcaseEntryAtStandardAndLargeText",
    "testShowcaseOpensSquareGalleryAndReturnsWithoutAuthentication",
    "testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF",
))


# Exact reviewed window-shelf presentation and owning tests, 02ca041..05e76ec.
# Identity, transport, retention, stores, Widget, project and release inputs are
# not covered. Every source and every CI companion must match the frozen pair.
WINDOW_HUB_BLOBS = {
    "NekoWidget/NekoWidget/Views/MainTabView.swift": ("2be7515f47e86fa27c60cf98e5f6858c117ad5c0", "77419dfa495b954c05648ac7d13cafcd3e1114f6"),
    OFFICIAL_VIEW: ("ef0bf5f3f61ea9cf54ad5b5ef697e210d046d4ee", "2ca68f8f710efcf383a41e4e2feedad8c1c76544"),
    MEMORY_TEST_PATH: ("d1d9b2f49f2fe4eea90013df3c430035a8bc1cea", "39eca48cf6969addbee5402b39e0f7ac2d604566"),
}
WINDOW_HUB_PATHS = frozenset(WINDOW_HUB_BLOBS)
WINDOW_HUB_COMPANIONS = TOOLS_HUB_COMPANIONS | {
    CI_DIAGNOSTIC_WORKFLOW, "NekoWidget/ci/test-widget-ci-scope.py",
    "NekoWidget/ci/test-family-window-widget-boundaries.py",
}
WINDOW_HUB_TESTS = tuple("NekoWidgetUITests/OfficialWindowUITests/" + name for name in (
    "testDiscoverReceiveGuideAndStopUpdatesWindowList",
    "testWindowListLargeTextKeepsDiscoveryAndPhotoReachable",
))


# One independently reviewed live membership presentation batch against main
# 7e19afc. Complete Git blobs bind all behavior and tests after product review
# including every membership-sheet dismissal. The selector cannot accept later edits.
# This is a new unmeasured scope, not an extension of prior billing evidence.
MEMBERSHIP_STATE_BLOBS = {'NekoWidget/NekoWidget/App/NekoWidgetApp.swift': ('bed1b157f9c2de380aebcf43e85e4e46a4b3fa18', '8f72072aa64ccc7cb5c32c4c891cb6b59e1723be'), 'NekoWidget/NekoWidget/Services/PlusPurchaseStore.swift': ('7cdcffb550b7c1b10cd4dd1d257bdc64bde3d0cc', '331666f567faf759064142e99a100115b7cffdf5'), 'NekoWidget/NekoWidget/Services/MembershipOfferModel.swift': ('cde97dd160aacc3ce6179119b7c84d96d6ad6868', 'f81dce1c4e52d2abc4f57bc1dfac2ab220095189'), 'NekoWidget/NekoWidget/Views/MembershipOfferView.swift': ('0b72ccb60649f9bc7842a9b28161d3036865ca68', '57f857d6a62ea499207552d2c46f89783acf8530'), 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('7df2ccef0a9674522afab2e1b10bdd0aa3d5e91f', '6721d9248ea619791c96804f59f9356f93a752b0'), 'NekoWidget/ci/test-plus-purchase-foundation.py': ('acd13c6510a1ef952e1285b2abc6a852b54f94e4', '257faaa54dc53effd0bd6dcdfa38b1325d6f73c5'), 'NekoWidget/NekoWidget/Views/WindowSupportResumeView.swift': ('168b44fcbf0604e5e55294869d59f2e0618e4ba5', '9bef43aabfa61ceeacbea61f6869b8d33aa27bc8')}
MEMBERSHIP_STATE_PATHS = frozenset(MEMBERSHIP_STATE_BLOBS)
MEMBERSHIP_STATE_COMPANIONS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "test-widget-ci-scope.py",
))
MEMBERSHIP_STATE_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testMembershipOfferPreviewReturnsToPurpose",
    "testMembershipOfferPreviewWaitingAndRestore",
    "testMembershipOfferExplainsExpiryWithoutChangingThePlan",
    "testMembershipAccessPreservesExistingMemoAndDistinguishesUnknown",
))



# Reviewed catalog refresh and explicit quote confirmation, frozen at db1b044.
# Frozen launch batch. Native inputs, private backends and handoff are bound
# separately; unreviewed contents and partial companion sets never qualify.
PRESERVATION_EXPORT_BLOBS = {
    "NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift": [
        "3e390cb7c3f7fe3e42efabc34a53516d1c04b017",
        "213c8e93785b785635ec2d69618538e6450bb2e2"
    ],
    "NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift": [
        "9dcd9189ec3d7be03c4b83f9d0dd316c79646b0e",
        "4f8b7f5b7518f59a012521e57b22cd51acb715d0"
    ],
    "NekoWidget/NekoWidget/Services/PhotoMemoryNoteExporter.swift": [
        "22f222640219fd4d17b9cd1b059645d209ad5f90",
        "287e777c34e850b9d00e8f7f04edaeccc3f88a5e"
    ],
    "NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift": [
        "40453cd843bd174036d950c8fc135a1908e82c52",
        "3643a994993eb91ca8abc7a0d6bde1975e893977"
    ],
    "NekoWidget/NekoWidget/Views/ManagedPreservationView.swift": [
        "d4becff00e659c4c9669a2f1268c84a6a02ac25a",
        "3960967840c1520f840dc499c92e290020b04ab6"
    ],
    "NekoWidget/NekoWidget/Views/PhotoMemoryNoteView.swift": [
        "296ae384347920e38deacb951f1cac6a99ec8955",
        "3f773269272db6e02e46e846b0be5f7da8db5bfd"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "55f9e5b227b3c20b7c10cd1270eb365cf9e09090",
        "2da33158b4277cb282e103042dc64b60da4b1ace"
    ],
    "NekoWidget/PreservationService/README.md": [
        "a121271963a5b83dc7efcb6ef68f89e28b53d979",
        "48bbfdb9da783bd79b2cbf257e019dea88b6908b"
    ],
    "NekoWidget/PreservationService/migrations/0032_owner_request_limit.sql": [
        "0000000000000000000000000000000000000000",
        "550a1620e0741c45a94b86c0ad3bab1aa24c96d5"
    ],
    "NekoWidget/PreservationService/migrations/0033_export_page_lease.sql": [
        "0000000000000000000000000000000000000000",
        "18e09a12c3ad40642e64909ec4bbbd05d9dcec24"
    ],
    "NekoWidget/PreservationService/scripts/operating-readiness.mjs": [
        "12f2f1de4c49f28baf161cadd763e3386d5792fe",
        "53a3cd7bc5382245a4a5350a6659b0c8e207c125"
    ],
    "NekoWidget/PreservationService/src/documents.ts": [
        "37b7844d3690ebbbdbb830efd36a2f3c5c93c90a",
        "40b134a436985b13ddf900b93c705e802e11e82d"
    ],
    "NekoWidget/PreservationService/src/export-page.ts": [
        "0000000000000000000000000000000000000000",
        "bb6f7922a2b246ce4d5f8c222e4dbc897ecec86c"
    ],
    "NekoWidget/PreservationService/src/index.ts": [
        "30a980ae2e84341436b6f1976a27a3f4e4fadec9",
        "6c87c8f9dbf049adeee04be2c8b078cdeac3f9be"
    ],
    "NekoWidget/PreservationService/src/owner-request-limiter.ts": [
        "0000000000000000000000000000000000000000",
        "aae4866036608a395abdc89635373688c141719c"
    ],
    "NekoWidget/PreservationService/src/payload-work.ts": [
        "0000000000000000000000000000000000000000",
        "5147e17fd70929411c7158479fda361daab4372c"
    ],
    "NekoWidget/PreservationService/src/record-frame.ts": [
        "0000000000000000000000000000000000000000",
        "e46135289835d7e06299dde3b3702c70e6967691"
    ],
    "NekoWidget/PreservationService/src/storage.ts": [
        "4851ecb539ad694311731d021f9d70bcfc496dea",
        "9ba3543c9a3150809e5895a41eb65611f58f0d6b"
    ],
    "NekoWidget/PreservationService/test/export-page.test.ts": [
        "0000000000000000000000000000000000000000",
        "12713d016eff75a9480e86e14d55a5b2cd807669"
    ],
    "NekoWidget/PreservationService/test/operating-readiness.node-tests.mjs": [
        "4fed0d83122741bdbc2eaa50156c642ca818fe55",
        "2e311a4b59c60b5dff2030e1fbb441da1e7453e4"
    ],
    "NekoWidget/PreservationService/test/owner-deletion.test.ts": [
        "33c8456d711f11e15a9f6b07e29f40375b6284c2",
        "6f4e234206ec149d1efbbc95e9cfc9a9cd0c52b4"
    ],
    "NekoWidget/PreservationService/test/owner-quarantine-restore.test.ts": [
        "03bc2c87df0664cd323fa327e380b22f3f5e9c8d",
        "d64a0452b9b110f88cacdeb17d248a137fab7740"
    ],
    "NekoWidget/PreservationService/test/owner-request-limiter.test.ts": [
        "0000000000000000000000000000000000000000",
        "f3e91b51f3ff396591c5e896bddcc5aec38fa3dd"
    ],
    "NekoWidget/PreservationService/test/payload-work.test.ts": [
        "0000000000000000000000000000000000000000",
        "6f53da486341a7aea2c23e622c65c4977935d22b"
    ],
    "NekoWidget/PreservationService/test/pilot-wiring.test.ts": [
        "52223e829dbeddc93a564080fc7bf726ed33397a",
        "5908171abc820277af390b73ccb6026a8eb2ab74"
    ],
    "NekoWidget/PreservationService/test/record-frame.test.ts": [
        "0000000000000000000000000000000000000000",
        "0002d138c1c6859f74f402b6b07519418dbfcb29"
    ],
    "NekoWidget/SharingService/MODERATION_RUNBOOK.md": [
        "4d59f7b98301f7b67142ce49aa39d5a41a416d18",
        "4af9f6539811abf240054de2f46301f25f19e694"
    ],
    "NekoWidget/SharingService/src/moderation-operator-request.ts": [
        "0000000000000000000000000000000000000000",
        "ef9f4df26f590a46477207e38f6854169f2d5ac8"
    ],
    "NekoWidget/SharingService/src/moderation-operator-triage-local.ts": [
        "0000000000000000000000000000000000000000",
        "3026bc15e4bca7faf5e62817bc08099d52b9adcb"
    ],
    "NekoWidget/SharingService/test/moderation-operator-triage.integration.test.ts": [
        "0000000000000000000000000000000000000000",
        "d747ddda66b0d6d75087b3b765d2cdc2631327db"
    ],
    "NekoWidget/SharingService/test/moderation-operator-webauthn.test.ts": [
        "41528ed2d0b25b566b44b1b81c38919bed44cde0",
        "6424368e592cf8cd74c8f00ab80a79b0839d41a3"
    ]
}
PRESERVATION_EXPORT_PATHS = frozenset(PRESERVATION_EXPORT_BLOBS)
PRESERVATION_EXPORT_DOC_BLOBS = {
    "handoffs/2026-10-08-launch-preservation-readiness.md": [
        "0000000000000000000000000000000000000000",
        "9bf3e860d3e4e2a475db4c9abb1dd4a04b112be7"
    ]
}
PRESERVATION_EXPORT_COMPANIONS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "test-widget-ci-scope.py",
    "release-testflight.py", "test-release-testflight.py",
))
PRESERVATION_EXPORT_TESTS = (
    "NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationMembershipLinkConsentAndRetry",
    "NekoWidgetUITests/SoloMemoriesUITests/testMemoryNoteExportCancellationKeepsText",
    "NekoWidgetUITests/SoloMemoriesUITests/testPersonalArchiveExportCancellationKeepsPhotoAndText",
)

PURCHASE_CATALOG_BLOBS = {
    "NekoWidget/NekoWidget/Services/PlusPurchaseStore.swift": [
        "331666f567faf759064142e99a100115b7cffdf5",
        "aa909fec78418360dd2fb228812a7cb035010a01"
    ],
    "NekoWidget/NekoWidget/Services/MembershipOfferModel.swift": [
        "14061a3b6c220ece02cb2ec2d28b5e24bf67b5b4",
        "8bdb4e5a82b60739ebe025f90c9857da68b9ebe1"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "63ff8997efd1fc267166962b6304551bd6d99d1b",
        "55f9e5b227b3c20b7c10cd1270eb365cf9e09090"
    ],
    "NekoWidget/ci/test-plus-purchase-foundation.py": [
        "257faaa54dc53effd0bd6dcdfa38b1325d6f73c5",
        "10283232582fdd866492124fb73ac6e9ef8f2a31"
    ]
}
PURCHASE_CATALOG_PATHS = frozenset(PURCHASE_CATALOG_BLOBS)
PURCHASE_CATALOG_COMPANIONS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "test-widget-ci-scope.py",
))
PURCHASE_CATALOG_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testMembershipOfferPreviewReturnsToPurpose",
    "testMembershipOfferPreviewWaitingAndRestore",
    "testMembershipOfferExplainsExpiryWithoutChangingThePlan",
    "testMembershipAccessPreservesExistingMemoAndDistinguishesUnknown",
))


# Explicit Apple subscription management presentation only, against e829868.
# Complete blobs frozen after independent product review at e8fc9f9.
# No grant, Widget or storage input is exempted.
MEMBERSHIP_MANAGEMENT_BLOBS = {
    "NekoWidget/NekoWidget/Services/MembershipOfferModel.swift": [
        "f81dce1c4e52d2abc4f57bc1dfac2ab220095189",
        "14061a3b6c220ece02cb2ec2d28b5e24bf67b5b4"
    ],
    "NekoWidget/NekoWidget/Views/MembershipOfferView.swift": [
        "57f857d6a62ea499207552d2c46f89783acf8530",
        "de8f3ce04ea6c2375216b10959891a696a113a3f"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "6721d9248ea619791c96804f59f9356f93a752b0",
        "63ff8997efd1fc267166962b6304551bd6d99d1b"
    ]
}
MEMBERSHIP_MANAGEMENT_PATHS = frozenset(MEMBERSHIP_MANAGEMENT_BLOBS)
MEMBERSHIP_MANAGEMENT_COMPANIONS = frozenset("NekoWidget/ci/" + name for name in (
    "ios_ci_scope.py", "plan-ios-ci.py", "test-plan-ios-ci.py", "test-widget-ci-scope.py",
))
MEMBERSHIP_MANAGEMENT_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testMembershipOfferPreviewReturnsToPurpose",
    "testMembershipOfferPreviewWaitingAndRestore",
    "testMembershipOfferExplainsExpiryWithoutChangingThePlan",
    "testMembershipAccessPreservesExistingMemoAndDistinguishesUnknown",
))


# These private app stores are not Widget/cache/selection inputs. Storage,
# migration, privacy, Photos, runtime and BOTH app UI shards remain required;
# only the three unrelated Widget gallery lanes are omitted. Do not generalize
# this to Services/**, Shared/**, app startup, fixtures or arbitrary new files.
# Owner-only local preparation reviewed as exact source pairs. The files also
# own broader billing behavior, so future edits cannot borrow this exclusion.
BILLING_LOCAL_PREPARATION_DIGESTS = {'NekoWidget/NekoWidget/Services/BillingFreshAccountAuthorization.swift': ('6e25a3540d6a23eb1f184894ece48a0c48817e94965e2ca21f58ef0eb9be2f9a', '97c75752707bbe0ccf1e8ea1e469656df1f68146a9fcda99ecf1550e3ed274ab'), 'NekoWidget/NekoWidget/Services/BillingKeychainStore.swift': ('bb514a42fc8add6a14af020c25d891f69c25c8d76237ac94a7c9cc46159144af', '73c70dcf4bceaa7398f89a66b20fd676915a569cd5fd95b9dcf49b1d1bd997b6'), 'NekoWidget/NekoWidget/Services/MembershipOfferModel.swift': ('b2f114f7fbf79f628bda3ce180c5f27a83def525dc68e9bfbf47ebf6b64f8676', '75049a999363eb2fbc1353ef5b93a09ad64d7886f06717eed0fbfe8419508dbf'), 'NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift': ('def69cd0b95170cbcf31ee0edd9db28b50df4a73b978bc39beedc0044e8b72ff', '46627cb8555afd3e14056b4540fae8790589fe5431e56e4487f68301eaf8f6e4'), 'NekoWidget/ci/test-billing-client-foundation.py': ('d60954a73abc683d4d28c124f2afb473b43aada429b32cc6b4b36e4cbb526ce2', 'be0f7ac455c7a8a3f5dfb6b388201fb935d2983b7350e99aa069f845217addff')}
BILLING_LOCAL_PREPARATION_PRODUCTS = frozenset(path for path in BILLING_LOCAL_PREPARATION_DIGESTS
    if path.startswith("NekoWidget/NekoWidget/Services/"))
BILLING_LOCAL_PREPARATION_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testMembershipOfferPreviewReturnsToPurpose",
    "testMembershipOfferPreviewWaitingAndRestore",
    "testMembershipOfferExplainsExpiryWithoutChangingThePlan",
))

APP_DATA_PRODUCT_PATHS = frozenset("NekoWidget/NekoWidget/Services/" + name for name in (
    "PhotoMemoCoordinator.swift", "PhotoMemoryNoteStore.swift", "PhotoMemoryNoteExporter.swift",
    "PersonalArchiveStore.swift", "PersonalArchiveCloudClient.swift", "VeterinaryVisitStore.swift",
    "ManagedPreservationClient.swift", "ManagedPreservationCoordinator.swift",
    "BillingFreshAccountAuthorization.swift", "BillingKeychainStore.swift", "MembershipOfferModel.swift",
)) | frozenset("NekoWidget/NekoWidget/Views/" + name for name in (
    "PhotoMemoryNoteView.swift", "PhotoMemoryNoteLibraryView.swift", "PersonalArchiveView.swift",
    "ManagedPreservationView.swift", "VeterinaryVisitView.swift", "MainTabView.swift",
))
APP_DATA_PROJECT = "NekoWidget/NekoWidget.xcodeproj/project.pbxproj"
APP_DATA_DIAGNOSTIC = ".github/workflows/memo-model-diagnostic.yml"
APP_DATA_DIAGNOSTIC_DIGEST = "d45be1c0008f61cc85dcbbcd2712b5d27c9e078fad3c93b1169c28114995e8a9"
APP_DATA_REGISTRATIONS = {
    "VeterinaryVisitStore.swift": ("D02609300000000000000001", "D02609300000000000000002", "C00000000000000000000003"),
    "VeterinaryVisitView.swift": ("D02609300000000000000003", "D02609300000000000000004", "C00000000000000000000005"),
}
APP_DATA_PATHS = APP_DATA_PRODUCT_PATHS | {
    APP_DATA_PROJECT, APP_DATA_DIAGNOSTIC, CI_WORKFLOW, MEMORY_TEST_PATH,
    "NekoWidget/ci/test-billing-client-foundation.py",
    "NekoWidget/PreservationService/src/contracts.ts",
    "NekoWidget/PreservationService/src/documents.ts",
    "NekoWidget/PreservationService/test/weight-document.test.ts",
    "NekoWidget/docs/ADR-026-うちの子との時間と会員体験.md",
} | frozenset("NekoWidget/ci/" + name for name in (
    "verify-photo-memory-notes.swift", "verify-photo-memory-note-export.swift",
    "verify-personal-archive.swift", "verify-veterinary-visits.swift",
))
APP_DATA_NEW_PATHS = frozenset({
    "NekoWidget/NekoWidget/Services/VeterinaryVisitStore.swift",
    "NekoWidget/NekoWidget/Views/VeterinaryVisitView.swift",
    "NekoWidget/ci/verify-veterinary-visits.swift",
    "NekoWidget/PreservationService/test/weight-document.test.ts", APP_DATA_DIAGNOSTIC,
})
APP_DATA_MODEL_CHECK = '''          xcrun swiftc -parse-as-library \\
            NekoWidget/Services/PhotoMemoryNoteStore.swift \\
            NekoWidget/Services/VeterinaryVisitStore.swift \\
            ci/verify-veterinary-visits.swift -o "$RUNNER_TEMP/verify-veterinary-visits"
          "$RUNNER_TEMP/verify-veterinary-visits"
'''


def app_data_project_unchanged(before: str, after: str) -> bool:
    """Accept only app-target Swift registration; every other byte stays fixed."""
    before, after = (text.replace("\r\n", "\n") for text in (before, after))
    remainder = after
    for name, (build_id, file_id, group_id) in APP_DATA_REGISTRATIONS.items():
        # Already registered files cannot be moved, renamed or reconfigured.
        if name in before or name not in after:
            continue
        escaped = re.escape(name)
        patterns = (
            rf'(?m)^[\t ]*{build_id} /\* {escaped} in Sources \*/ = \{{isa = PBXBuildFile; fileRef = {file_id} /\* {escaped} \*/; \}};\n',
            rf'(?m)^[\t ]*{file_id} /\* {escaped} \*/ = \{{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {escaped}; sourceTree = "<group>"; \}};\n',
            rf'(?m)^[\t ]*{file_id} /\* {escaped} \*/,\n',
            rf'(?m)^[\t ]*{build_id} /\* {escaped} in Sources \*/,\n',
        )
        # No source registration in Widget, share extension or test targets,
        # even if its filename/comment says it belongs to the private app.
        for object_id, entry in (("A00000000000000000000021", build_id), (group_id, file_id)):
            blocks = re.findall(rf'(?ms)^[\t ]*{object_id} /\* [^\n]* \*/ = \{{.*?^[\t ]*\}};', after)
            if len(blocks) != 1 or not re.search(rf'(?m)^[\t ]*{entry} /\* ', blocks[0]):
                return False
        for pattern in patterns:
            if len(re.findall(pattern, remainder)) != 1:
                return False
            remainder = re.sub(pattern, "", remainder)
    return before == remainder


def app_data_changes(changes, *, project_source=None) -> bool:
    product_paths = APP_DATA_PRODUCT_PATHS - {"NekoWidget/NekoWidget/Views/MainTabView.swift"}
    if not changes or not set(changes) <= APP_DATA_PATHS or not set(changes) & product_paths:
        return False
    if any(not after.strip() for before, after in changes.values()):
        return False
    if set(changes) & BILLING_LOCAL_PREPARATION_PRODUCTS:
        if set(changes) != set(BILLING_LOCAL_PREPARATION_DIGESTS):
            return False
        if any(tuple(map(source_digest, changes[path])) != pair
               for path, pair in BILLING_LOCAL_PREPARATION_DIGESTS.items()):
            return False
    project_pair = changes.get(APP_DATA_PROJECT)
    if project_pair is not None:
        if not app_data_project_unchanged(*project_pair):
            return False
        project_source = project_pair[1]
    if project_source is None:
        return False
    # The actual Widget source phase must exist and must not contain private
    # memo/clinical sources. A changed project is otherwise compared in full.
    widget = re.findall(r'(?ms)^[\t ]*A00000000000000000000025 /\* Sources \*/ = \{.*?^[\t ]*\};', project_source)
    if len(widget) != 1:
        return False
    files = re.findall(r'(?ms)^[\t ]*files = \(\n(.*?)^[\t ]*\);', widget[0])
    if len(files) != 1:
        return False
    # Resolve source IDs through actual fileRef/path fields, not comments.
    # Renaming a comment cannot hide a private store linked into Widget.
    build_entries = re.findall(r'(?m)^[\t ]*([A-F0-9]{24}) /\* [^\n]* \*/ = \{isa = PBXBuildFile; fileRef = ([A-F0-9]{24}) /\* [^\n]* \*/; \};', project_source)
    file_entries = re.findall(r'(?m)^[\t ]*([A-F0-9]{24}) /\* [^\n]* \*/ = \{isa = PBXFileReference;[^\n]*? path = ("[^"\n]*"|[^;\n]*);[^\n]*\};', project_source)
    builds, references = dict(build_entries), dict(file_entries)
    if len(builds) != len(build_entries) or len(references) != len(file_entries):
        return False
    private_names = {Path(path).name for path in APP_DATA_PRODUCT_PATHS}
    entries = re.findall(r'(?m)^[\t ]*([A-F0-9]{24}) /\* [^\n]* \*/,', files[0])
    if not entries:
        return False
    for entry in entries:
        reference = builds.get(entry)
        filename = references.get(reference)
        if filename is None or Path(filename.strip('"')).name in private_names:
            return False
    if len(entries) != len(files[0].strip().splitlines()):
        return False
    if CI_WORKFLOW in changes:
        before, after = (text.replace("\r\n", "\n") for text in changes[CI_WORKFLOW])
        # One additive persistence verifier is permitted, not edits to jobs,
        # safety checks, commands, fixture preparation or gallery execution.
        if before == after or before.count(APP_DATA_MODEL_CHECK) or after.count(APP_DATA_MODEL_CHECK) != 1:
            return False
        if before != after.replace(APP_DATA_MODEL_CHECK, "", 1):
            return False
    if APP_DATA_DIAGNOSTIC in changes:
        before, after = changes[APP_DATA_DIAGNOSTIC]
        if before or source_digest(after) != APP_DATA_DIAGNOSTIC_DIGEST:
            return False
    return True


# Fixed daily-tool membership batch against main 59de0a6. The complete
# sources are independently reviewed; no rollout, product IDs, StoreKit,
# Widget rotation/rendering, migration, server or workflow inputs change.
# This is not a generic permission/storage exception. Control is merged
# separately, and unknown/partial/mode/type changes retain full selection.
MEMBERSHIP_TOOLS_DIGESTS = {
    "NekoWidget/NekoWidget/App/AppRootView.swift": [
        "67e6a7e150be3e061bef92dd63feae9f9ca1dff95e82b9b62c3a7e4611a247ae",
        "3ac5424ddaf8cfbc1cf34a3c9038279b845118f41c948c8365244e6c679813d8"
    ],
    "NekoWidget/NekoWidget/App/NekoWidgetApp.swift": [
        "8d2f1f301013c69d95bd5938d12ca45aa0d59fb13875dd10471b42520ffb884e",
        "4ebc545e0d6fb5554ae1d7ebf9781944970b238f17b9edf3ad59ec90e6349093"
    ],
    "NekoWidget/NekoWidget/Services/CareHandoffStore.swift": [
        "99813dceb50471f50602f59c3c3a377092588e7b20c504487f92e6190b197384",
        "dd1a6eb44ab4ce55e3aed338db35f2c7bda20538d94dc7d7036297350c33e08d"
    ],
    "NekoWidget/NekoWidget/Services/MembershipAccessContext.swift": [
        "0690f24faaa43234946953d2775cbc576cdd848959f0b68948debe38a99bb2f3",
        "1130a1024591e002746ccc3ad412dd6b9e9890d1b485aade9f315cf5ceb1736b"
    ],
    "NekoWidget/NekoWidget/Services/PlusPurchaseStore.swift": [
        "cd65fc08544973df139a3fc9a35e0ddb6827624001abbcc71b25cf0ec0e5f0a0",
        "3a471ebfcbfa36a341e9808dd0bb457b86833c12cd6514c7753632c23547f4bb"
    ],
    "NekoWidget/NekoWidget/Services/VeterinaryVisitStore.swift": [
        "4fbbd23ceb57600df7dadf001b92bc32e494972f2e4fad9eb7a2476d6dd82909",
        "f5726e8b0781ca13d507cc7ad3e329a427b7e4fe10b2261429f8e52fa8af49cb"
    ],
    "NekoWidget/NekoWidget/Views/CareHandoffFixtureView.swift": [
        "c7deb6a4b7381bb956c39bf5945da5ddebbafa95252d5488141ca36e3790d019",
        "600c72d52ddd6a9ad5661b44b2edad4daff169c976996a9d296011bb911e0da8"
    ],
    "NekoWidget/NekoWidget/Views/CareHandoffView.swift": [
        "ff57b6fefca8351b771494eebf5c6a83ba4e6ac9f60bc10528a021b8a9b24012",
        "8ad08bb2c6df1338a47f2529ab3ec71fe80aa9ab2ce1b567755f8c84f10bc259"
    ],
    "NekoWidget/NekoWidget/Views/CatPreparednessView.swift": [
        "9b85b12e80672facd0a23a3bdb8c2f4a3ba95816605847b34407a2d2651cc4ea",
        "56a961baa035cb80bb10280d51fce4bbeb79a13fb8d733b199befe7c8ac42bff"
    ],
    "NekoWidget/NekoWidget/Views/MainTabView.swift": [
        "6d6ea71b40a71708bfbb7ca3ea54a137ad961f2c8f38248d246fdad5454b408e",
        "aa8e55091969edd238689ee4ad48a094020a1141bfef5552409de956ea115626"
    ],
    "NekoWidget/NekoWidget/Views/VeterinaryVisitView.swift": [
        "9969a6d280886b6e4224d1a57bd41494728c47becf4bb74deb274de3197cf3d9",
        "77568b9dbfd9714061f66ab716e8c4d1f9911be34d98976217911b0a0482672b"
    ],
    "NekoWidget/NekoWidgetUITests/PhotoPermissionUITests.swift": [
        "7fbea4d596a553cac44adb17ae1c6756249cbce52141f98e4381ade88503c8b7",
        "50384f1e84dc9c28df1296a70c9c4e01ad1d99344c5c47f560316330ff5f03e4"
    ],
    "NekoWidget/Shared/MembershipAccessPolicy.swift": [
        "df932aa88492e21407386dda36153991c7b5f4b63c769dbf203fc8847dd30a33",
        "8e70178e1439e46bb02fce1db83f2ba5e78900de07ea9ade0802cda465d6cc4a"
    ],
    "NekoWidget/ci/verify-membership-access.swift": [
        "c4d249ce17932482f218d3eb124de9b0439ab27521270f90711cee67f67472e4",
        "9b1abc7405fe334c292d6ad3ba939ec4388d74ef23ea8645876c91340a97899f"
    ],
    "NekoWidget/ci/verify-veterinary-visits.swift": [
        "bb98c00def1175edac683da2167237f4c8151d874c8cb3eea5a94988026ddc68",
        "f4f86828329949883e9a4fe5fe56edd311c96ffee90cdd6d8360def4bb3a8d06"
    ]
}
MEMBERSHIP_TOOLS_PATHS = frozenset(MEMBERSHIP_TOOLS_DIGESTS)
MEMBERSHIP_TOOLS_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testMembershipDailyToolsKeepExistingRecordsAccessible",
    "testMembershipShowcaseBoundaryKeepsEmergencyToolsFree",
    "testMembershipAccessPreservesExistingMemoAndDistinguishesUnknown",
    "testCareHandoffAutofillIsRealOutputAndEditedValueSurvivesRestart",
    "testVeterinarySelectionIsExplicitAndRemovalKeepsSource",
))


def reviewed_membership_tools_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == MEMBERSHIP_TOOLS_PATHS
            and all(list(map(source_digest, changes[path])) == MEMBERSHIP_TOOLS_DIGESTS[path]
                    for path in MEMBERSHIP_TOOLS_PATHS)
            and memory_tests_available(changes[MEMORY_TEST_PATH][1], MEMBERSHIP_TOOLS_TESTS))


MAPPED_PATHS = RESTORE_PAGES_PATHS | SAVE_SETTINGS_LIST_RACE_PATHS | JOURNAL_IDENTITY_PATHS | TOOL_STORAGE_PATHS | {TOOL_STORAGE_READINESS_PATH} | (TOOL_PRESERVATION_PATHS | frozenset(REPORT_REPLY_ENTRY_DIGESTS) | frozenset(REPORT_RUNTIME_CONTINUATION_DIGESTS) | frozenset(REPORT_RUNTIME_ORDER_DIGESTS) | PRESERVATION_EXPORT_PATHS | PRESERVATION_EXPORT_COMPANIONS | PURCHASE_CATALOG_PATHS | PURCHASE_CATALOG_COMPANIONS | MEMBERSHIP_MANAGEMENT_PATHS | MEMBERSHIP_MANAGEMENT_COMPANIONS | MEMBERSHIP_STATE_PATHS | MEMBERSHIP_STATE_COMPANIONS | PRESERVATION_USAGE_PATHS | MEMBERSHIP_TOOLS_PATHS | APP_DATA_PATHS | WINDOW_HUB_PATHS | WINDOW_HUB_COMPANIONS | TOOLS_HUB_PATHS | CARE_HANDOFF_PATHS | EVACUATION_PATHS | MAPPED_VIEWS | WIDGET_BEHAVIOR_PATHS | WIDGET_LAYOUT_PATHS
                | APP_ONLY_VIEWS | APP_VIEW_PATHS | APP_ONLY_RECORD_EXPORT_PATHS | CI_SELECTION_PATHS | REVIEWABLE_APP_PATHS | ARCHIVE_PICKER_PATHS | REVIEWABLE_MEMORY_PATHS
                | FAMILY_COMPANION_PATHS | {LOCAL_EDITOR_PATH} | CAT_NOTE_PATHS | PHOTO_ACTIONS_PATHS | MEMBERSHIP_OFFER_PATHS | MEMBERSHIP_ACCESS_PATHS | DELIVERY_MEMBERSHIP_PATHS | WINDOW_SUPPORT_PATHS | RECORD_PORTABILITY_PATHS | MANAGED_PRESERVATION_PATHS | ICON_PATHS | ICON_DOC_PATHS)


def archive_picker_changes(changes: dict[str, tuple[str, str]]) -> bool:
    if set(changes) != ARCHIVE_PICKER_PATHS | {ARCHIVE_PICKER_MANIFEST}:
        return False
    try:
        review = json.loads(changes[ARCHIVE_PICKER_MANIFEST][1])
        if (set(review) != {"schemaVersion", "scope", "purpose", "files"}
                or type(review["schemaVersion"]) is not int or review["schemaVersion"] != 1
                or review["scope"] != ARCHIVE_PICKER_SCOPE
                or not isinstance(review["purpose"], str) or not review["purpose"].strip()
                or set(review["files"]) != ARCHIVE_PICKER_PATHS):
            return False
        return all(review["files"][path] == {
            "before": source_digest(changes[path][0]),
            "after": source_digest(changes[path][1]),
        } for path in ARCHIVE_PICKER_PATHS)
    except (ValueError, KeyError, TypeError, AttributeError):
        return False


def reviewed_app_changes(changes: dict[str, tuple[str, str]]) -> bool:
    """A reviewed batch is bound to exact old/new contents, never a file exemption.

    The author records the reviewed UI diff and user-owned visual check. Builds,
    runtime, photo access and security checks still run. Any extra edit, model,
    storage, Widget, project or CI change falls back to the full suite.
    """
    if REVIEW_MANIFEST not in changes:
        return False
    app = {path: value for path, value in changes.items() if path != REVIEW_MANIFEST}
    if not app:
        return False
    extra = set(app) - REVIEWABLE_APP_PATHS
    if extra:
        if extra != {CAT_ENTRY_SEARCH_COMPANION} or CAT_ENTRY_PATH not in app:
            return False
        before, after = app[CAT_ENTRY_SEARCH_COMPANION]
        old = '\n        bar.placeholder = "言葉・猫の名前で探す"\n'
        new = '\n        bar.placeholder = "メモを検索"\n'
        if before.splitlines().count(old.strip("\n")) != 1 or after != before.replace(old, new, 1):
            return False
    try:
        review = json.loads(changes[REVIEW_MANIFEST][1])
        if "scope" in review:
            return False  # Named profiles cannot fall back to the legacy four tests.
        if review.get("schemaVersion") != 1 or review.get("visualReview") != "user-device":
            return False
        records = review["files"]
        if set(records) != set(app) or not review.get("purpose", "").strip():
            return False
        for path, (before, after) in app.items():
            expected = {"before": source_digest(before), "after": source_digest(after)}
            if records[path] != expected:
                return False
        return True
    except (ValueError, KeyError, TypeError, AttributeError):
        return False


def reviewed_memory_changes(changes: dict[str, tuple[str, str]], *, family: bool = False) -> bool:
    """Reviewed UI and read-only projection, never arbitrary storage changes.

    The exact Store diff and verifier must be reviewed together: no write,
    migration, encryption, cloud schema or network changes are in this profile.
    Hashes bind that review; they cannot themselves establish semantic safety.
    """
    app = set(changes) - {REVIEW_MANIFEST}
    allowed = REVIEWABLE_MEMORY_PATHS | FAMILY_COMPANION_PATHS | {LOCAL_EDITOR_PATH} if family else REVIEWABLE_MEMORY_PATHS
    if REVIEW_MANIFEST not in changes or not app or not app <= allowed:
        return False
    if family and not family_presentation_changes(changes):
        return False
    has_editor = LOCAL_EDITOR_PATH in app
    if has_editor and (not family or tuple(source_digest(text) for text in changes[LOCAL_EDITOR_PATH]) != LOCAL_EDITOR_DIGESTS):
        return False
    data_review = LOCAL_EDITOR_DATA_REVIEW if has_editor else "read-only-projection"
    projection = app & MEMORY_PROJECTION_PATHS
    if projection and projection != MEMORY_PROJECTION_PATHS:
        return False

    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate review key")
            result[key] = value
        return result

    try:
        review = json.loads(changes[REVIEW_MANIFEST][1], object_pairs_hook=unique_object)
        if set(review) != {"schemaVersion", "scope", "purpose", "visualReview", "dataReview", "files"}:
            return False
        if (type(review["schemaVersion"]) is not int or review["schemaVersion"] != 1
                or review["scope"] != (REVIEWED_MEMORY_FAMILY_SCOPE if family else REVIEWED_MEMORY_SCOPE)
                or review["visualReview"] != "user-device"
                or review["dataReview"] != data_review
                or not isinstance(review["purpose"], str) or not review["purpose"].strip()
                or set(review["files"]) != app):
            return False
        for path in app:
            before, after = changes[path]
            if not before or not after or review["files"][path] != {
                "before": source_digest(before), "after": source_digest(after)
            }:
                return False
        return True
    except (ValueError, KeyError, TypeError, AttributeError):
        return False


def reviewed_cat_note_changes(changes: dict[str, tuple[str, str]]) -> bool:
    """Only the complete frozen product batch can use its eleven UI operations."""
    product_paths = CAT_NOTE_PATHS | {REVIEW_MANIFEST}
    if set(CAT_NOTE_DIGESTS) != CAT_NOTE_PATHS:
        return False
    if set(changes) != product_paths:
        if (set(changes) != product_paths | CAT_NOTE_REPAIR_PATHS
                or set(CAT_NOTE_REPAIR_DIGESTS) != CAT_NOTE_REPAIR_PATHS | {REVIEW_MANIFEST}):
            return False
        for path, pair in CAT_NOTE_REPAIR_DIGESTS.items():
            before, after = changes[path]
            if path == "NekoWidget/ci/ios_ci_scope.py":
                binding = "CAT_NOTE_REPAIR_DIGESTS = " + json.dumps(
                    CAT_NOTE_REPAIR_DIGESTS, indent=4, sort_keys=True) + "\n"
                after = after.replace("\r\n", "\n")
                if after.count(binding) != 1:
                    return False
                after = after.replace(binding, "CAT_NOTE_REPAIR_DIGESTS = {}\n", 1)
            if not before or not after or list(map(source_digest, (before, after))) != pair:
                return False
    for path in CAT_NOTE_PATHS:
        before, after = changes[path]
        if not before or not after or tuple(map(source_digest, (before, after))) != CAT_NOTE_DIGESTS[path]:
            return False

    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate review key")
            result[key] = value
        return result

    try:
        review = json.loads(changes[REVIEW_MANIFEST][1], object_pairs_hook=unique_object)
        if (set(review) != {"schemaVersion", "scope", "purpose", "visualReview", "dataReview", "files"}
                or type(review["schemaVersion"]) is not int or review["schemaVersion"] != 1
                or review["scope"] != REVIEWED_CAT_NOTE_SCOPE
                or review["visualReview"] != "user-device"
                or review["dataReview"] != CAT_NOTE_DATA_REVIEW
                or not isinstance(review["purpose"], str) or not review["purpose"].strip()
                or set(review["files"]) != CAT_NOTE_PATHS):
            return False
        return all(review["files"][path] == {"before": pair[0], "after": pair[1]}
                   for path, pair in CAT_NOTE_DIGESTS.items())
    except (ValueError, KeyError, TypeError, AttributeError):
        return False


def reviewed_photo_actions_changes(changes: dict[str, tuple[str, str]]) -> bool:
    """Only the complete frozen product batch can use its eight UI operations."""
    product_paths = PHOTO_ACTIONS_PATHS | {REVIEW_MANIFEST}
    if (set(PHOTO_ACTIONS_DIGESTS) != PHOTO_ACTIONS_PATHS
            or set(changes) != product_paths | PHOTO_ACTIONS_COMPANION_PATHS
            or set(PHOTO_ACTIONS_COMPANION_DIGESTS) != PHOTO_ACTIONS_COMPANION_PATHS | {REVIEW_MANIFEST}):
        return False
    for path, pair in PHOTO_ACTIONS_COMPANION_DIGESTS.items():
        before, after = changes[path]
        if path == "NekoWidget/ci/ios_ci_scope.py":
            binding = "PHOTO_ACTIONS_COMPANION_DIGESTS = " + json.dumps(
                PHOTO_ACTIONS_COMPANION_DIGESTS, indent=4, sort_keys=True) + "\n"
            after = after.replace("\r\n", "\n")
            if after.count(binding) != 1:
                return False
            after = after.replace(binding, "PHOTO_ACTIONS_COMPANION_DIGESTS = {}\n", 1)
        if not before or not after or list(map(source_digest, (before, after))) != pair:
            return False
    for path in PHOTO_ACTIONS_PATHS:
        before, after = changes[path]
        if not before or not after or tuple(map(source_digest, (before, after))) != PHOTO_ACTIONS_DIGESTS[path]:
            return False

    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate review key")
            result[key] = value
        return result

    try:
        review = json.loads(changes[REVIEW_MANIFEST][1], object_pairs_hook=unique_object)
        if (set(review) != {"schemaVersion", "scope", "purpose", "visualReview", "dataReview", "files"}
                or type(review["schemaVersion"]) is not int or review["schemaVersion"] != 1
                or review["scope"] != REVIEWED_PHOTO_ACTIONS_SCOPE
                or review["visualReview"] != "user-device"
                or review["dataReview"] != PHOTO_ACTIONS_DATA_REVIEW
                or not isinstance(review["purpose"], str) or not review["purpose"].strip()
                or set(review["files"]) != PHOTO_ACTIONS_PATHS):
            return False
        return all(review["files"][path] == {"before": pair[0], "after": pair[1]}
                   for path, pair in PHOTO_ACTIONS_DIGESTS.items())
    except (ValueError, KeyError, TypeError, AttributeError):
        return False


def reviewed_membership_access_changes(changes: dict[str, tuple[str, str]]) -> bool:
    """Only the frozen beta-disabled product batch can use its selected operations."""
    product_paths = MEMBERSHIP_ACCESS_PATHS | {REVIEW_MANIFEST}
    if (set(MEMBERSHIP_ACCESS_DIGESTS) != MEMBERSHIP_ACCESS_PATHS
            or set(changes) != product_paths | MEMBERSHIP_ACCESS_COMPANION_PATHS
            or set(MEMBERSHIP_ACCESS_COMPANION_DIGESTS) != MEMBERSHIP_ACCESS_COMPANION_PATHS | {REVIEW_MANIFEST}):
        return False
    for path, pair in MEMBERSHIP_ACCESS_COMPANION_DIGESTS.items():
        before, after = changes[path]
        if path == "NekoWidget/ci/ios_ci_scope.py":
            binding = "MEMBERSHIP_ACCESS_COMPANION_DIGESTS = " + json.dumps(
                MEMBERSHIP_ACCESS_COMPANION_DIGESTS, indent=4, sort_keys=True) + "\n"
            after = after.replace("\r\n", "\n")
            if after.count(binding) != 1:
                return False
            after = after.replace(binding, "MEMBERSHIP_ACCESS_COMPANION_DIGESTS = {}\n", 1)
        if not before or not after or list(map(source_digest, (before, after))) != pair:
            return False
    for path in MEMBERSHIP_ACCESS_PATHS:
        before, after = changes[path]
        if (not after or (not before) != (path in MEMBERSHIP_ACCESS_NEW_PATHS)
                or tuple(map(source_digest, (before, after))) != MEMBERSHIP_ACCESS_DIGESTS[path]):
            return False

    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate review key")
            result[key] = value
        return result

    try:
        before, after = (source.replace("\r\n", "\n") for source in changes[CI_WORKFLOW])
        anchor = "      - name: Verify personal Widget photo rotation\n"
        if (before.count(anchor) != 1 or MEMBERSHIP_ACCESS_WORKFLOW_ADDITION in before
                or after != before.replace(anchor, MEMBERSHIP_ACCESS_WORKFLOW_ADDITION + anchor, 1)):
            return False
        for path in ("NekoWidget/NekoWidget/Info.plist", "NekoWidget/NekoWidgetWidget/Info.plist"):
            if plistlib.loads(changes[path][1].encode("utf-8")).get("MembershipAccessEnforced") is not False:
                return False
        review = json.loads(changes[REVIEW_MANIFEST][1], object_pairs_hook=unique_object)
        if (set(review) != {"schemaVersion", "scope", "purpose", "visualReview", "dataReview", "files"}
                or type(review["schemaVersion"]) is not int or review["schemaVersion"] != 1
                or review["scope"] != REVIEWED_MEMBERSHIP_ACCESS_SCOPE
                or review["visualReview"] != "native-ui-required"
                or review["dataReview"] != MEMBERSHIP_ACCESS_DATA_REVIEW
                or not isinstance(review["purpose"], str) or not review["purpose"].strip()
                or set(review["files"]) != MEMBERSHIP_ACCESS_PATHS):
            return False
        return all(review["files"][path] == {"before": pair[0], "after": pair[1]}
                   for path, pair in MEMBERSHIP_ACCESS_DIGESTS.items())
    except (ValueError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException):
        return False


def delivery_gallery_inputs_unchanged(changes) -> bool:
    if any(path.startswith(DELIVERY_GALLERY_INPUT_PREFIXES) or path in DELIVERY_GALLERY_INPUT_PATHS
           for path in changes):
        return False
    project = "NekoWidget/NekoWidget.xcodeproj/project.pbxproj"
    if project not in changes:
        return True
    before, after = (source.replace("\r\n", "\n") for source in changes[project])
    # App-only Swift registration must not alter Widget source membership,
    # build settings, resources, frameworks or target configuration.
    patterns = [r"(?ms)^\t\tA00000000000000000000025 /\* Sources \*/ = \{.*?^\t\t\};"]
    patterns += [r"(?s)/\* Begin " + section + r" section \*/.*?/\* End " + section + r" section \*/"
                 for section in ("PBXNativeTarget", "XCBuildConfiguration", "XCConfigurationList",
                                 "PBXResourcesBuildPhase", "PBXFrameworksBuildPhase")]
    for pattern in patterns:
        old, new = re.findall(pattern, before), re.findall(pattern, after)
        if len(old) != 1 or old != new:
            return False
    return True


def reviewed_delivery_membership_changes(changes: dict[str, tuple[str, str]], *, resuming=False, exporting=False, managed=False) -> bool:
    """Fixed reviewed profiles share the exact same closed-source checks."""
    if sum((exporting, resuming, managed)) > 1:
        return False
    if managed:
        paths, new_paths, digests = MANAGED_PRESERVATION_PATHS, MANAGED_PRESERVATION_NEW_PATHS, MANAGED_PRESERVATION_DIGESTS
        companions, bindings = MANAGED_PRESERVATION_COMPANION_PATHS, MANAGED_PRESERVATION_COMPANION_DIGESTS
        binding_name = "MANAGED_PRESERVATION_COMPANION_DIGESTS"
        selected_scope, data_review = REVIEWED_MANAGED_PRESERVATION_SCOPE, MANAGED_PRESERVATION_DATA_REVIEW
    elif exporting:
        paths, new_paths, digests = RECORD_PORTABILITY_PATHS, RECORD_PORTABILITY_NEW_PATHS, RECORD_PORTABILITY_DIGESTS
        companions, bindings = RECORD_PORTABILITY_COMPANION_PATHS, RECORD_PORTABILITY_COMPANION_DIGESTS
        binding_name = "RECORD_PORTABILITY_COMPANION_DIGESTS"
        selected_scope, data_review = REVIEWED_RECORD_PORTABILITY_SCOPE, RECORD_PORTABILITY_DATA_REVIEW
    elif resuming:
        paths, new_paths, digests = WINDOW_SUPPORT_PATHS, WINDOW_SUPPORT_NEW_PATHS, WINDOW_SUPPORT_DIGESTS
        companions, bindings = WINDOW_SUPPORT_COMPANION_PATHS, WINDOW_SUPPORT_COMPANION_DIGESTS
        binding_name = "WINDOW_SUPPORT_COMPANION_DIGESTS"
        selected_scope, data_review = REVIEWED_WINDOW_SUPPORT_SCOPE, WINDOW_SUPPORT_DATA_REVIEW
    else:
        paths, new_paths, digests = DELIVERY_MEMBERSHIP_PATHS, DELIVERY_MEMBERSHIP_NEW_PATHS, DELIVERY_MEMBERSHIP_DIGESTS
        companions, bindings = DELIVERY_MEMBERSHIP_COMPANION_PATHS, DELIVERY_MEMBERSHIP_COMPANION_DIGESTS
        binding_name = "DELIVERY_MEMBERSHIP_COMPANION_DIGESTS"
        selected_scope, data_review = REVIEWED_DELIVERY_MEMBERSHIP_SCOPE, DELIVERY_MEMBERSHIP_DATA_REVIEW
    if not delivery_gallery_inputs_unchanged(changes):
        return False
    product_paths = paths | {REVIEW_MANIFEST}
    if (set(digests) != paths
            or set(changes) != product_paths | companions
            or set(bindings) != companions | {REVIEW_MANIFEST}):
        return False
    for path, pair in bindings.items():
        before, after = changes[path]
        if path == "NekoWidget/ci/ios_ci_scope.py":
            binding = binding_name + " = " + json.dumps(
                bindings, indent=4, sort_keys=True) + "\n"
            after = after.replace("\r\n", "\n")
            if after.count(binding) != 1:
                return False
            after = after.replace(binding, binding_name + " = {}\n", 1)
        if not before or not after or list(map(source_digest, (before, after))) != pair:
            return False
    for path in paths:
        before, after = changes[path]
        if (not after or (not before) != (path in new_paths)
                or tuple(map(source_digest, (before, after))) != digests[path]):
            return False

    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate review key")
            result[key] = value
        return result

    try:
        review = json.loads(changes[REVIEW_MANIFEST][1], object_pairs_hook=unique_object)
        if (set(review) != {"schemaVersion", "scope", "purpose", "visualReview", "dataReview", "files"}
                or type(review["schemaVersion"]) is not int or review["schemaVersion"] != 1
                or review["scope"] != selected_scope
                or review["visualReview"] != "native-ui-required"
                or review["dataReview"] != data_review
                or not isinstance(review["purpose"], str) or not review["purpose"].strip()
                or set(review["files"]) != paths):
            return False
        return all(review["files"][path] == {"before": pair[0], "after": pair[1]}
                   for path, pair in digests.items())
    except (ValueError, KeyError, TypeError, AttributeError):
        return False


def reviewed_membership_offer_changes(changes: dict[str, tuple[str, str]]) -> bool:
    """Only the complete frozen product batch can use its two UI operations."""
    product_paths = MEMBERSHIP_OFFER_PATHS | {REVIEW_MANIFEST}
    if (set(MEMBERSHIP_OFFER_DIGESTS) != MEMBERSHIP_OFFER_PATHS
            or set(changes) != product_paths | MEMBERSHIP_OFFER_COMPANION_PATHS
            or set(MEMBERSHIP_OFFER_COMPANION_DIGESTS) != MEMBERSHIP_OFFER_COMPANION_PATHS | {REVIEW_MANIFEST}):
        return False
    for path, pair in MEMBERSHIP_OFFER_COMPANION_DIGESTS.items():
        before, after = changes[path]
        if path == "NekoWidget/ci/ios_ci_scope.py":
            binding = "MEMBERSHIP_OFFER_COMPANION_DIGESTS = " + json.dumps(
                MEMBERSHIP_OFFER_COMPANION_DIGESTS, indent=4, sort_keys=True) + "\n"
            after = after.replace("\r\n", "\n")
            if after.count(binding) != 1:
                return False
            after = after.replace(binding, "MEMBERSHIP_OFFER_COMPANION_DIGESTS = {}\n", 1)
        if not before or not after or list(map(source_digest, (before, after))) != pair:
            return False
    for path in MEMBERSHIP_OFFER_PATHS:
        before, after = changes[path]
        if (not after or (not before) != (path in MEMBERSHIP_OFFER_NEW_PATHS)
                or tuple(map(source_digest, (before, after))) != MEMBERSHIP_OFFER_DIGESTS[path]):
            return False

    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate review key")
            result[key] = value
        return result

    try:
        review = json.loads(changes[REVIEW_MANIFEST][1], object_pairs_hook=unique_object)
        if (set(review) != {"schemaVersion", "scope", "purpose", "visualReview", "dataReview", "files"}
                or type(review["schemaVersion"]) is not int or review["schemaVersion"] != 1
                or review["scope"] != REVIEWED_MEMBERSHIP_OFFER_SCOPE
                or review["visualReview"] != "native-ui-required"
                or review["dataReview"] != MEMBERSHIP_OFFER_DATA_REVIEW
                or not isinstance(review["purpose"], str) or not review["purpose"].strip()
                or set(review["files"]) != MEMBERSHIP_OFFER_PATHS):
            return False
        return all(review["files"][path] == {"before": pair[0], "after": pair[1]}
                   for path, pair in MEMBERSHIP_OFFER_DIGESTS.items())
    except (ValueError, KeyError, TypeError, AttributeError):
        return False


def swift_declaration_source(source: str) -> str | None:
    """Mask comments/ordinary strings, including interpolation; do not parse Swift.

    Nested block comments are supported. Extended/multiline literals and
    conditional declarations are deliberately unknown and therefore full.
    """
    masked = ["\n" if char == "\n" else " " for char in source]
    states = [("code", 0)]
    index = 0
    while index < len(source):
        mode, depth = states[-1]
        char = source[index]
        pair = source[index:index + 2]
        if mode == "comment":
            if pair == "/*":
                states[-1] = (mode, depth + 1)
                index += 2
                continue
            if pair == "*/":
                if depth == 1:
                    states.pop()
                else:
                    states[-1] = (mode, depth - 1)
                index += 2
                continue
        elif mode == "string":
            if pair == "\\(":
                states.append(("interpolation", 1))
                index += 2
                continue
            if char == "\\":
                index += 2
                continue
            if char == '"':
                states.pop()
            elif char in "\r\n":
                return None
        else:
            if pair == "//":
                end = source.find("\n", index)
                index = len(source) if end == -1 else end
                continue
            if pair == "/*":
                states.append(("comment", 1))
                index += 2
                continue
            if pair in ("*/", '#"', "#/") or source.startswith('"""', index):
                return None
            if char == '"':
                states.append(("string", 0))
            elif mode == "interpolation":
                if char == "(":
                    states[-1] = (mode, depth + 1)
                elif char == ")":
                    if depth == 1:
                        states.pop()
                    else:
                        states[-1] = (mode, depth - 1)
            else:
                masked[index] = char
        index += 1
    if len(states) != 1:
        return None
    result = "".join(masked)
    if re.search(r"^\s*#(?:if|elseif|else|endif)\b", result, re.M):
        return None
    return result


DIAGNOSTIC_CLASSES = ("MomentDeliveryComposerUITests", "SoloMemoriesUITests", "CatProfilePhotoFlowUITests", "OfficialWindowUITests", "WidgetPlacementScreenshotUITests")


def diagnostic_tests(test_class: str, methods: str, source: str | None = None) -> tuple[str, ...]:
    """Bounded input, one class; optionally prove each real declaration exists."""
    names = methods.split(",")
    if (test_class not in DIAGNOSTIC_CLASSES or not 1 <= len(names) <= 3
            or len(set(names)) != len(names)
            or any(re.fullmatch(r"test[A-Za-z0-9_]+", name) is None for name in names)):
        raise ValueError("Specify one supported class and one to three distinct comma-separated method names.")
    if (test_class == "WidgetPlacementScreenshotUITests"
            and names != ["testCaptureSharedWidgetWhiteBackgroundAllSupportedSizes"]):
        raise ValueError("The Widget diagnostic is restricted to the single white-background test.")
    if source is not None:
        masked = swift_declaration_source(source)
        if masked is None:
            raise ValueError("Cannot prove XCTest declarations.")
        classes = re.findall(rf"(?ms)^final class {re.escape(test_class)}: XCTestCase \{{\n(.*?)^\}}", masked)
        if len(classes) != 1 or any(len(re.findall(
                rf"(?m)^    func {re.escape(name)}\(\)(?: async)?(?: throws)? \{{", classes[0])) != 1 for name in names):
            raise ValueError("Every requested method must exist once in the selected XCTest class.")
    return tuple(f"NekoWidgetUITests/{test_class}/{name}" for name in names)


def memory_tests_available(source: str | None, required=None) -> bool:
    # Read current head even when tests are unchanged; never select missing
    # or commented-out methods as evidence that this profile can execute.
    if not source:
        return False
    source = swift_declaration_source(source)
    if source is None:
        return False
    classes = list(re.finditer(r"^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase\b", source, re.M))
    methods = []
    for index, match in enumerate(classes):
        end = classes[index + 1].start() if index + 1 < len(classes) else len(source)
        methods.extend(f"NekoWidgetUITests/{match.group(1)}/{method}" for method in
                       re.findall(r"\bfunc\s+(test\w+)\s*\(", source[match.end():end]))
    return all(methods.count(test) == 1 for test in (required or REVIEWED_MEMORY_TESTS))


def source_digest(source: str) -> str:
    # Match git text reads on Windows and Mac without ignoring meaningful edits.
    return hashlib.sha256(source.replace("\r\n", "\n").rstrip("\n").encode("utf-8")).hexdigest()


def family_window_test_methods(source: str, *,
                               owner_class: str = "MomentDeliveryComposerUITests",
                               required_names: frozenset[str] = FAMILY_WINDOW_TEST_NAMES):
    """Return direct XCTest methods and brace-bounded bodies, or fail closed."""
    masked = swift_declaration_source(source)
    if masked is None:
        return None
    classes = list(re.finditer(
        rf"(?ms)^final class {re.escape(owner_class)}: XCTestCase \{{\n.*?^\}}", masked))
    if len(classes) != 1:
        return None
    owner = classes[0]
    methods = {}
    pattern = re.compile(r"(?m)^    (?:(?:private|fileprivate|nonisolated|static) )*func (\w+)\([^\n]*\)"
                         r"(?: async)?(?: throws)?(?: -> [^{\n]+)? \{")
    for match in pattern.finditer(masked, owner.start(), owner.end()):
        name = match.group(1)
        if name in methods:
            return None
        opening = match.end() - 1
        depth = 0
        closing = None
        for index in range(opening, owner.end()):
            if masked[index] == "{":
                depth += 1
            elif masked[index] == "}":
                depth -= 1
                if depth == 0:
                    closing = index
                    break
        if closing is None:
            return None
        start = match.start()
        # New private helpers may carry ordinary actor isolation, but no test
        # annotation or neighboring method decorator becomes editable.
        previous = source.rfind("\n", 0, start - 1) + 1
        if source[previous:start].strip() == "@MainActor":
            start = previous
        methods[name] = (start, match.start(), opening + 1, closing, closing + 1,
                         "private func " in match.group() or "private nonisolated" in match.group())
    if not required_names <= methods.keys():
        return None
    return methods


def family_window_test_changes(before: str, after: str) -> bool:
    old = family_window_test_methods(before)
    new = family_window_test_methods(after)
    if old is None or new is None or not old.keys() <= new.keys():
        return False
    added = new.keys() - old.keys()
    if any(not new[name][5] or name.startswith("test") for name in added):
        return False
    if any(re.search(rf"\b{re.escape(name)}\s*\(", after[new[other][2]:new[other][3]])
           for name in added for other in new.keys() - FAMILY_WINDOW_TEST_NAMES - added):
        return False
    # New helpers must be reachable from a selected test. An unchanged test
    # outside this set cannot begin using one, because its body is compared.
    reachable = set(FAMILY_WINDOW_TEST_NAMES)
    while True:
        found = {name for name in added - reachable if any(
            re.search(rf"\b{re.escape(name)}\s*\(", after[new[caller][2]:new[caller][3]])
            for caller in reachable)}
        if not found:
            break
        reachable |= found
    if not added <= reachable:
        return False

    def fixed(source, methods, remove_helpers):
        spans = [(methods[name][2], methods[name][3]) for name in FAMILY_WINDOW_TEST_NAMES]
        spans += [(methods[name][0], methods[name][4]) for name in remove_helpers]
        result = source
        for start, end in sorted(spans, reverse=True):
            result = result[:start] + result[end:]
        return "\n".join(line for line in result.splitlines() if line.strip())

    return fixed(before, old, ()) == fixed(after, new, added)


def report_runtime_continuation_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes) == set(REPORT_RUNTIME_CONTINUATION_DIGESTS)
            and all(tuple(source_digest(text) for text in changes[path]) == pair
                    for path, pair in REPORT_RUNTIME_CONTINUATION_DIGESTS.items()))

def report_runtime_order_changes(changes: dict[str, tuple[str, str]]) -> bool:
    return (set(changes)==set(REPORT_RUNTIME_ORDER_DIGESTS)
            and all(tuple(source_digest(text) for text in changes[path])==pair
                    for path,pair in REPORT_RUNTIME_ORDER_DIGESTS.items()))


def report_reply_entry_changes(changes: dict[str, tuple[str, str]]) -> bool:
    # Exact reviewed UI movement and simulator fixture; no model, network,
    # storage, identity, project, dependency, workflow or release input edits.
    return (set(changes) == set(REPORT_REPLY_ENTRY_DIGESTS)
            and all(tuple(source_digest(text) for text in changes[path]) == pair
                    for path, pair in REPORT_REPLY_ENTRY_DIGESTS.items()))


def family_window_ui_changes(changes: dict[str, tuple[str, str]]) -> bool:
    """Window views with edits confined to selected XCTest operations.

    No per-candidate hashes: run the owned operations and photo-link smoke.
    Imports, other classes, unselected tests and existing helpers stay fixed.
    """
    if not set(changes) & FAMILY_WINDOW_UI_PATHS or not set(changes) <= FAMILY_WINDOW_UI_PATHS | {MEMORY_TEST_PATH, FAMILY_WINDOW_CONTRACT_TEST}:
        return False
    if FAMILY_WINDOW_CONTRACT_TEST in changes:
        # Only the existing collection UI contract may evolve with these views.
        # Widget/runtime/privacy tests and all helpers/imports stay identical.
        surrounding = []
        for source in changes[FAMILY_WINDOW_CONTRACT_TEST]:
            try:
                tree = ast.parse(source)
            except SyntaxError:
                return False
            methods = [node for node in ast.walk(tree) if isinstance(node, ast.FunctionDef)
                       and node.name == "test_family_window_combines_photos_without_exposing_report_only_sends"]
            if len(methods) != 1:
                return False
            method = methods[0]
            lines = source.splitlines(keepends=True)
            # Keep the signature, own decorators, next test's decorators and
            # class-level statements outside the editable body.
            start = method.body[0].lineno - 1
            surrounding.append("".join(lines[:start] + lines[method.end_lineno:]))
        if surrounding[0] != surrounding[1]:
            return False
    if any(conditional_blocks(text) is None for pair in changes.values() for text in pair):
        return False
    return MEMORY_TEST_PATH not in changes or family_window_test_changes(*changes[MEMORY_TEST_PATH])


def lost_cat_photo_test_changes(before: str, after: str) -> bool:
    """Only the three owned Solo tests may change; the third may be added."""
    existing = LOST_CAT_PHOTO_TEST_NAMES - {"testLostCatPhotoTapSelectsOnlyTheTappedCandidate"}
    old = family_window_test_methods(
        before, owner_class="SoloMemoriesUITests", required_names=existing)
    new = family_window_test_methods(
        after, owner_class="SoloMemoriesUITests", required_names=LOST_CAT_PHOTO_TEST_NAMES)
    if old is None or new is None or not old.keys() <= new.keys():
        return False
    added = new.keys() - old.keys()
    if not added <= LOST_CAT_PHOTO_TEST_NAMES:
        return False

    def without_owned_bodies(source, methods, added_methods):
        spans = [(methods[name][2], methods[name][3])
                 for name in (LOST_CAT_PHOTO_TEST_NAMES & methods.keys()) - added_methods]
        spans += [(methods[name][0], methods[name][4]) for name in added_methods]
        for start, end in sorted(spans, reverse=True):
            source = source[:start] + source[end:]
        return "\n".join(line for line in source.splitlines() if line.strip())

    return (without_owned_bodies(before, old, set())
            == without_owned_bodies(after, new, added))


def lost_cat_photo_ui_changes(changes: dict[str, tuple[str, str]],
                              memory_test_source: str | None) -> bool:
    paths = set(changes)
    if LOST_CAT_PHOTO_PATH not in paths or not paths <= {LOST_CAT_PHOTO_PATH, MEMORY_TEST_PATH}:
        return False
    if any(conditional_blocks(source) is None for pair in changes.values() for source in pair):
        return False
    if MEMORY_TEST_PATH in changes:
        if not lost_cat_photo_test_changes(*changes[MEMORY_TEST_PATH]):
            return False
        source = changes[MEMORY_TEST_PATH][1]
    else:
        source = memory_test_source
    return memory_tests_available(source, LOST_CAT_PHOTO_TESTS)


def matching_swift_brace(masked: str, opening: int) -> int | None:
    """Find a declaration's close after strings and comments are masked."""
    if opening < 0 or masked[opening] != "{":
        return None
    depth = 0
    for index in range(opening, len(masked)):
        if masked[index] == "{":
            depth += 1
        elif masked[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    return None


# Independently reviewed app-only lost-draft snapshot addition. Match the entire
# store, including unchanged legacy persistence and public rendering, not a path.
# No other store diff, project registration, widget input or CI companion is admitted.
LOST_CAT_SAVED_INFO_STORE_DIGESTS = (
    "32accdc798aca7b36b62a84c9202a6d0f0d94ec757465cb16876742fcdbf78ad",
    "a92e7d7a49be45e0334310b3c520e6af5893d63fcedfa93b2f111fe54a6d5a59",
)


def lost_cat_store_changes(before: str, after: str) -> bool:
    """Admit the reviewed snapshot pair, otherwise keep legacy storage intact.

    The public draft/renderer may change. The sole allowed draft-store addition
    is removePhoto; its concrete privacy and data-loss behavior needs review.
    """
    if tuple(map(source_digest, (before, after))) == LOST_CAT_SAVED_INFO_STORE_DIGESTS:
        return True
    masked_before, masked_after = swift_declaration_source(before), swift_declaration_source(after)
    if masked_before is None or masked_after is None:
        return False
    marker = "struct LostCatPublicDraft {"
    if before.count(marker) != 1 or after.count(marker) != 1:
        return False
    old_prefix = before[:before.index(marker)]
    new_prefix = after[:after.index(marker)]
    if old_prefix != new_prefix:
        old_lines = old_prefix.splitlines(keepends=True)
        new_lines = new_prefix.splitlines(keepends=True)
        edits = [operation for operation in difflib.SequenceMatcher(
            None, old_lines, new_lines, autojunk=False).get_opcodes()
            if operation[0] != "equal"]
        if len(edits) != 1 or edits[0][0] != "insert":
            return False
        _, old_start, old_end, new_start, new_end = edits[0]
        insertion = "".join(new_lines[new_start:new_end])
        old_offset = sum(map(len, old_lines[:old_start]))
        insert_mask = swift_declaration_source(insertion)
        if (old_start != old_end or old_prefix[old_offset:].lstrip()[:11] != "func image("
                or insert_mask is None):
            return False
        method = re.search(r"\bfunc removePhoto\(", insert_mask)
        if method is None or len(re.findall(r"\bfunc\b", insert_mask)) != 1:
            return False
        opening = insert_mask.find("{", method.end())
        closing = matching_swift_brace(insert_mask, opening)
        if closing is None or insert_mask[:method.start()].strip() or insert_mask[closing + 1:].strip():
            return False
        owner = re.search(r"(?m)^final class LostCatDraftStore: ObservableObject \{", masked_before)
        if owner is None:
            return False
        owner_end = matching_swift_brace(masked_before, masked_before.index("{", owner.start()))
        if owner_end is None or not owner.end() < old_offset < owner_end:
            return False
    # No extra top-level declarations or executable code outside the two
    # reviewed public-rendering types.
    tail = masked_after[after.index(marker):]
    public = re.match(r"struct LostCatPublicDraft \{", tail)
    if public is None:
        return False
    public_end = matching_swift_brace(tail, public.end() - 1)
    if public_end is None:
        return False
    renderer = re.match(r"\s*enum LostCatFlyerRenderer \{", tail[public_end + 1:])
    if renderer is None:
        return False
    renderer_open = public_end + 1 + renderer.end() - 1
    renderer_end = matching_swift_brace(tail, renderer_open)
    return renderer_end is not None and not tail[renderer_end + 1:].strip()


def lost_cat_ux_changes(changes: dict[str, tuple[str, str]],
                        memory_test_source: str | None) -> bool:
    paths = set(changes)
    if not {LOST_CAT_PHOTO_PATH, LOST_CAT_STORE_PATH} <= paths or not paths <= {
            LOST_CAT_PHOTO_PATH, LOST_CAT_STORE_PATH, MEMORY_TEST_PATH}:
        return False
    if not lost_cat_store_changes(*changes[LOST_CAT_STORE_PATH]):
        return False
    if any(conditional_blocks(source) is None for pair in changes.values() for source in pair):
        return False
    if MEMORY_TEST_PATH in changes:
        if not lost_cat_photo_test_changes(*changes[MEMORY_TEST_PATH]):
            return False
        source = changes[MEMORY_TEST_PATH][1]
    else:
        source = memory_test_source
    return memory_tests_available(source, LOST_CAT_PHOTO_TESTS)


def reviewed_app_record_export_changes(changes: dict[str, tuple[str, str]]) -> bool:
    if set(changes) != APP_ONLY_RECORD_EXPORT_PATHS or set(APP_ONLY_RECORD_EXPORT_DIGESTS) != APP_ONLY_RECORD_EXPORT_PATHS:
        return False
    return all(tuple(map(source_digest, changes[path])) == APP_ONLY_RECORD_EXPORT_DIGESTS[path]
               for path in APP_ONLY_RECORD_EXPORT_PATHS)


def evidence_maintenance_changes(changes) -> bool:
    if set(changes) != CI_EVIDENCE_PATHS or set(CI_EVIDENCE_DIGESTS) != CI_EVIDENCE_PATHS:
        return False
    for path, pair in CI_EVIDENCE_DIGESTS.items():
        before, after = changes[path]
        if path == "NekoWidget/ci/ios_ci_scope.py":
            binding = "CI_EVIDENCE_DIGESTS = " + json.dumps(CI_EVIDENCE_DIGESTS, indent=4, sort_keys=True) + "\n"
            after = after.replace("\r\n", "\n")
            if after.count(binding) != 1:
                return False
            after = after.replace(binding, "CI_EVIDENCE_DIGESTS = {}\n", 1)
        if not before or not after or list(map(source_digest, (before, after))) != pair:
            return False
    return True


def workflow_execution(source: str) -> tuple[str, ...]:
    """Ignore only reviewed selection wiring; keep builds/security/commands."""
    for steps in (ICON_WORKFLOW_STEPS, LEGACY_ICON_WORKFLOW_STEPS):
        if icon_workflow_wired(source, steps):
            source = source.replace(steps, "")
    source = source.replace('  push:\n    # Manual diagnostic runs use a separate workflow and are not release evidence.\n'
                            '    branches-ignore:\n      - "diagnostic/**"\n', '  push:\n', 1)
    selection_lines = {
        "      build_name: ${{ steps.scope.outputs.build_name }}",
        "    name: Build disabled app and extensions without signing",
        "    name: ${{ needs.plan.outputs.build_name }}",
        "      smoke_name: ${{ steps.scope.outputs.smoke_name }}",
        "      app_ui: ${{ steps.scope.outputs.app_ui }}",
        "      matrix_parallelism: ${{ steps.scope.outputs.matrix_parallelism }}",
        "    name: Launch app and scan fixtures in Simulator",
        "    name: ${{ needs.plan.outputs.smoke_name }}",
        "    if: needs.plan.outputs.sharing == 'true'",
        "    if: needs.plan.outputs.app_ui == 'true'",
        "        env:",
        "          NEKO_IOS_RUNTIME_SCOPE: ${{ needs.plan.outputs.runtime_scope }}",
        "      max-parallel: 2",
        "      max-parallel: ${{ fromJSON(needs.plan.outputs.matrix_parallelism) }}",
    }
    return tuple(line.rstrip() for line in source.splitlines()
                 if line.strip() and not line.lstrip().startswith("#")
                 and line.rstrip() not in selection_lines)


def smoke_execution(source: str) -> str:
    begin, end = "# BEGIN CI_SMOKE_SELECTION", "# END CI_SMOKE_SELECTION"
    if begin in source or end in source:
        if source.count(begin) != 1 or source.count(end) != 1:
            raise ValueError("Ambiguous smoke selection block")
        start, finish = source.index(begin), source.index(end)
        if start >= finish:
            raise ValueError("Invalid smoke selection block")
        source = source[:start] + source[finish + len(end):]
    selectors = {
        '    -only-testing:NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess \\',
        '    -only-testing:NekoWidgetUITests/OfficialWindowUITests \\',
        '    -only-testing:NekoWidgetUITests/PersonalRediscoveryUITests \\',
        '    "${SMOKE_TEST_ARGUMENTS[@]}" \\',
    }
    return "\n".join(line.rstrip() for line in source.splitlines()
                     if line.strip() and line.rstrip() not in selectors)


def normalize_photo_source_check_upgrade(before: str, after: str) -> str:
    """Allow only the reviewed old-to-compatible AX source checks.

    The command, literals, indentation and target file are exact. Normalize
    only the before side: removing either alternative after rollout is not
    equivalent. No other grep/build/privacy/runtime command is ignored.
    """
    checks = (
        ('accessibilityIdentifier("albums-favorites")',
         'accessibilityIdentifier("saved-memories-gallery")'),
        (r'accessibilityLabel("お気に入り、\(photos.count.formatted())枚")',
         r'accessibilityValue("お気に入り、\(photos.count.formatted())枚")'),
    )
    for old, new in checks:
        target = "            NekoWidget/Views/LikedPhotosView.swift\n"
        legacy = f"\n          grep -Fq '{old}' \\\n" + target
        compatible = ("\n          grep -Fq \\\n"
                      f"            -e '{old}' \\\n"
                      f"            -e '{new}' \\\n" + target)
        if (before.count(legacy) == 1 and after.count(compatible) == 1
                and compatible not in before and legacy not in after):
            before = before.replace(legacy, compatible)
    return before


def ci_selection_only(changes: dict[str, tuple[str, str]]) -> bool:
    if not changes or not set(changes) <= CI_SELECTION_PATHS:
        return False
    if CI_DIAGNOSTIC_WORKFLOW in changes:
        before, after = changes[CI_DIAGNOSTIC_WORKFLOW]
        if source_digest(after) != DIAGNOSTIC_WORKFLOW_DIGEST or (before and source_digest(before) not in {PREVIOUS_DIAGNOSTIC_WORKFLOW_DIGEST, INTERMEDIATE_DIAGNOSTIC_WORKFLOW_DIGEST, PROFILE_DIAGNOSTIC_WORKFLOW_DIGEST, WHITE_DIAGNOSTIC_WORKFLOW_BASE_DIGEST, DIAGNOSTIC_WORKFLOW_DIGEST}):
            return False
    if CI_DIAGNOSTIC_MATRIX in changes:
        normalized = []
        for index, source in enumerate(changes[CI_DIAGNOSTIC_MATRIX]):
            pattern = r"(?m)^# BEGIN DIAGNOSTIC-ONLY [^\n]+\n[\s\S]*?^# END DIAGNOSTIC-ONLY [^\n]+\n"
            blocks = re.findall(pattern, source)
            accepted = {DIAGNOSTIC_BLOCKS_DIGEST, WHITE_DIAGNOSTIC_BLOCKS_BASE_DIGEST, PREVIOUS_DIAGNOSTIC_BLOCKS_DIGEST} if index == 0 else {DIAGNOSTIC_BLOCKS_DIGEST}
            if (blocks or index == 1) and (len(blocks) != 3 or source_digest("".join(blocks)) not in accepted):
                return False
            normalized.append(re.sub(pattern, "", source))
        if normalized[0] != normalized[1]:
            return False
    if CI_WORKFLOW in changes:
        before, after = changes[CI_WORKFLOW]
        if ("verify-app-icon.py" in before or "verify-app-icon.py" in after) and not icon_workflow_wired(after):
            return False
        before = normalize_photo_source_check_upgrade(before, after)
        if workflow_execution(before) != workflow_execution(after):
            return False
    if CI_SMOKE_SCRIPT in changes:
        try:
            before, after = changes[CI_SMOKE_SCRIPT]
            if smoke_execution(before) != smoke_execution(after):
                return False
        except ValueError:
            return False
    return True


def is_handoff(path: str) -> bool:
    if path.startswith("handoffs/") and path.endswith(".md"):
        return True
    # Release candidate notes are prose consumed by reviewers, not by the app,
    # Widget, build, or release helper. Keep this to regular, one-level notes;
    # planner still rejects a changed file type or executable mode.
    return re.fullmatch(r"NekoWidget/ci/release-candidates/\d{4}-\d{2}-\d{2}-[a-z0-9-]+\.md", path) is not None


def source_paths(paths):
    return {path for path in paths if not is_handoff(path)} if paths else set()


def accepts_paths(scope: str, paths) -> bool:
    sources = source_paths(paths)
    if scope == RESTORE_PAGES_SCOPE:
        return bool(paths) and len(paths) == len(set(paths)) and sources == RESTORE_PAGES_PATHS
    if scope == SAVE_SETTINGS_LIST_RACE_SCOPE:
        return bool(paths) and len(paths) == len(set(paths)) and sources == SAVE_SETTINGS_LIST_RACE_PATHS
    if scope == JOURNAL_IDENTITY_SCOPE:
        return bool(paths) and len(paths) == len(set(paths)) and sources == JOURNAL_IDENTITY_PATHS
    if scope == TOOL_STORAGE_SCOPE:
        return (bool(paths) and len(paths) == len(set(paths))
                and sources in (TOOL_STORAGE_PATHS, TOOL_STORAGE_PATHS | {TOOL_STORAGE_READINESS_PATH}))
    if scope == TOOL_PRESERVATION_SCOPE:
        return bool(paths) and len(paths) == len(set(paths)) and sources == TOOL_PRESERVATION_PATHS
    if scope == INTERNAL_REPORT_SCOPE:
        return (bool(paths) and len(paths) == len(set(paths)) and
                (sources == INTERNAL_REPORT_PATHS or
                 INTERNAL_REPORT_METADATA_REPAIR_PATHS <= sources <=
                 INTERNAL_REPORT_METADATA_REPAIR_PATHS | INTERNAL_REPORT_CONTROLS))
    if scope == OWNER_CLOUD_SCOPE:
        return sources in (OWNER_CLOUD_PATHS, OWNER_CLOUD_CORRECTED_PATHS)
    if scope == MODERATION_RESOLUTION_SCOPE:
        return (bool(paths) and len(paths) == len(set(paths))
                and sources in (MODERATION_RESOLUTION_PATHS,
                                MODERATION_RESOLUTION_PATHS | {MODERATION_RESOLUTION_BUILD_TEST},
                                MODERATION_RESOLUTION_PATHS | {MODERATION_RESOLUTION_BUILD_TEST, MODERATION_RESOLUTION_EXPORT_VIEW},
                                MODERATION_RESOLUTION_PATHS | {MODERATION_RESOLUTION_BUILD_TEST, MODERATION_RESOLUTION_EXPORT_VIEW, MODERATION_RESOLUTION_PRIVATE_COVER_TEST}))
    if scope == PRESERVATION_EXPORT_SCOPE:
        return sources in (PRESERVATION_EXPORT_PATHS, PRESERVATION_EXPORT_PATHS | PRESERVATION_EXPORT_COMPANIONS)
    if scope == PRESERVATION_USAGE_SCOPE:
        return sources == PRESERVATION_USAGE_PATHS
    if scope == MEMBERSHIP_TOOLS_SCOPE:
        return sources == MEMBERSHIP_TOOLS_PATHS
    if scope == TOOL_CANDIDATE_REFRESH_SCOPE:
        return sources == TOOL_CANDIDATE_REFRESH_PATHS
    if scope == MEMBERSHIP_COPY_SCOPE:
        return sources == MEMBERSHIP_COPY_PATHS
    if scope == BILLING_LOCAL_PREPARATION_SCOPE:
        return sources == set(BILLING_LOCAL_PREPARATION_DIGESTS)
    if scope == APP_DATA_SCOPE:
        return bool(sources & APP_DATA_PRODUCT_PATHS and sources <= APP_DATA_PATHS)
    if scope == TOOL_CAT_AUTOFILL_SCOPE:
        return sources == TOOL_CAT_AUTOFILL_PATHS
    if scope == VET_SAVED_CAT_SCOPE:
        return sources == VET_SAVED_CAT_PATHS
    if scope == EVACUATION_SCOPE:
        return sources == EVACUATION_PATHS
    if scope == CARE_HANDOFF_SCOPE:
        return sources == CARE_HANDOFF_PATHS
    if scope == REVIEWED_MEMBERSHIP_MANAGEMENT_SCOPE:
        return sources in (MEMBERSHIP_MANAGEMENT_PATHS, MEMBERSHIP_MANAGEMENT_PATHS | MEMBERSHIP_MANAGEMENT_COMPANIONS)
    if scope == REVIEWED_PURCHASE_CATALOG_SCOPE:
        return sources in (PURCHASE_CATALOG_PATHS, PURCHASE_CATALOG_PATHS | PURCHASE_CATALOG_COMPANIONS)
    if scope == REVIEWED_MEMBERSHIP_STATE_SCOPE:
        return sources in (MEMBERSHIP_STATE_PATHS, MEMBERSHIP_STATE_PATHS | MEMBERSHIP_STATE_COMPANIONS)
    if scope == TOOLS_HUB_SCOPE:
        return sources in (TOOLS_HUB_PATHS, TOOLS_HUB_PATHS | TOOLS_HUB_COMPANIONS)
    if scope == WINDOW_HUB_SCOPE:
        return sources in (WINDOW_HUB_PATHS, WINDOW_HUB_PATHS | WINDOW_HUB_COMPANIONS)
    if scope == LOST_CAT_UX_SCOPE:
        return {LOST_CAT_PHOTO_PATH, LOST_CAT_STORE_PATH} <= sources and sources <= {
            LOST_CAT_PHOTO_PATH, LOST_CAT_STORE_PATH, MEMORY_TEST_PATH}
    if scope == LOST_CAT_PHOTO_SCOPE:
        return LOST_CAT_PHOTO_PATH in sources and sources <= {
            LOST_CAT_PHOTO_PATH, MEMORY_TEST_PATH}
    if scope == REPORT_REPLY_ENTRY_SCOPE:
        return bool(paths) and len(paths) == len(set(paths)) and sources in (set(REPORT_REPLY_ENTRY_DIGESTS), set(REPORT_RUNTIME_CONTINUATION_DIGESTS), set(REPORT_RUNTIME_ORDER_DIGESTS))
    if scope == FAMILY_WINDOW_UI_SCOPE:
        return bool(sources & FAMILY_WINDOW_UI_PATHS and sources <= FAMILY_WINDOW_UI_PATHS | {MEMORY_TEST_PATH, FAMILY_WINDOW_CONTRACT_TEST})
    if scope == REVIEWED_FAMILY_EXPORT_SCOPE:
        return bool(sources and sources <= APP_ONLY_RECORD_EXPORT_PATHS)
    if scope == APP_VIEW_SCOPE:
        # The sole reviewed UI-test file belongs only to the app UI-test
        # target. Its isolated edits need both full app UI shards, but do not
        # change the Widget gallery fixture or any shipped product source.
        return bool(sources and sources <= APP_VIEW_PATHS | APP_ONLY_VIEWS | APP_ONLY_RECORD_EXPORT_PATHS)
    if scope == REVIEWED_APP_SCOPE and CAT_ENTRY_SEARCH_COMPANION in sources:
        # Path prefilter only; reviewed_app_changes must first prove the exact
        # one-line content change and complete manifest before selecting scope.
        return CAT_ENTRY_PATH in sources and sources <= (
            REVIEWABLE_APP_PATHS | {REVIEW_MANIFEST, CAT_ENTRY_SEARCH_COMPANION})
    allowed = {
        PHOTO_SCOPE: PHOTO_VIEWS, OFFICIAL_SCOPE: {OFFICIAL_VIEW},
        COMBINED_SCOPE: MAPPED_VIEWS,
        WIDGET_BEHAVIOR_SCOPE: WIDGET_BEHAVIOR_PATHS,
        WIDGET_LAYOUT_SCOPE: WIDGET_BEHAVIOR_PATHS | WIDGET_LAYOUT_PATHS,
        WIDGET_STYLE_SCOPE: WIDGET_LAYOUT_PATHS,
        CI_SELECTION_SCOPE: CI_SELECTION_PATHS,
        REVIEWED_APP_SCOPE: REVIEWABLE_APP_PATHS | {REVIEW_MANIFEST},
        REVIEWED_MEMORY_SCOPE: REVIEWABLE_MEMORY_PATHS | {REVIEW_MANIFEST},
        REVIEWED_MEMORY_FAMILY_SCOPE: REVIEWABLE_MEMORY_PATHS | FAMILY_COMPANION_PATHS | {REVIEW_MANIFEST, LOCAL_EDITOR_PATH},
        REVIEWED_CAT_NOTE_SCOPE: CAT_NOTE_PATHS | {REVIEW_MANIFEST} | CAT_NOTE_REPAIR_PATHS,
        REVIEWED_PHOTO_ACTIONS_SCOPE: PHOTO_ACTIONS_PATHS | {REVIEW_MANIFEST} | PHOTO_ACTIONS_COMPANION_PATHS,
        REVIEWED_MEMBERSHIP_OFFER_SCOPE: MEMBERSHIP_OFFER_PATHS | {REVIEW_MANIFEST} | MEMBERSHIP_OFFER_COMPANION_PATHS,
        REVIEWED_MEMBERSHIP_ACCESS_SCOPE: MEMBERSHIP_ACCESS_PATHS | {REVIEW_MANIFEST} | MEMBERSHIP_ACCESS_COMPANION_PATHS,
        REVIEWED_DELIVERY_MEMBERSHIP_SCOPE: DELIVERY_MEMBERSHIP_PATHS | {REVIEW_MANIFEST} | DELIVERY_MEMBERSHIP_COMPANION_PATHS,
        REVIEWED_WINDOW_SUPPORT_SCOPE: WINDOW_SUPPORT_PATHS | {REVIEW_MANIFEST} | WINDOW_SUPPORT_COMPANION_PATHS,
        REVIEWED_RECORD_PORTABILITY_SCOPE: RECORD_PORTABILITY_PATHS | {REVIEW_MANIFEST} | RECORD_PORTABILITY_COMPANION_PATHS,
        REVIEWED_MANAGED_PRESERVATION_SCOPE: MANAGED_PRESERVATION_PATHS | {REVIEW_MANIFEST} | MANAGED_PRESERVATION_COMPANION_PATHS,
        TOOL_PRESERVATION_SCOPE: TOOL_PRESERVATION_PATHS,
        ARCHIVE_PICKER_SCOPE: ARCHIVE_PICKER_PATHS | {ARCHIVE_PICKER_MANIFEST},
        ICON_SCOPE: ICON_PATHS | ICON_DOC_PATHS,
    }
    return scope == FULL_SCOPE or bool(sources and sources <= allowed.get(scope, set()))

PHOTO_TESTS = (
    "NekoWidgetUITests/MomentDeliveryComposerUITests",
    "NekoWidgetUITests/CatProfilePhotoFlowUITests",
    "NekoWidgetUITests/SoloMemoriesUITests",
)
OFFICIAL_TESTS = ("NekoWidgetUITests/OfficialWindowUITests",)
REVIEWED_APP_TESTS = tuple("NekoWidgetUITests/" + identifier for identifier in (
    "SoloMemoriesUITests/testPhotosOpenEachCatsPhotosDirectlyAndKeepManagementInSettings",
    "SoloMemoriesUITests/testEmptyAndSingleFavoriteRemainReachableIncludingDeniedAccess",
    "SoloMemoriesUITests/testAlbumRootUpdatesAndPreservesFavoritesAndReflectionDestinations",
    "MomentDeliveryComposerUITests/testPhotoBrowserDeliversVisiblePhotoAfterDestinationConfirmation",
))
REVIEWED_MEMORY_TESTS = tuple("NekoWidgetUITests/" + identifier for identifier in (
    "MomentDeliveryComposerUITests/testMemoryLibraryEntryReadsEditsAndOpensTheOriginalPhoto",
    "MomentDeliveryComposerUITests/testMemoryLibraryWithoutPhotoSupportsLargestTextEditingAndDeletion",
    "MomentDeliveryComposerUITests/testExistingMemoryReflectsOptedInEditsAndKeepsLocalNoteAfterArchiveDeletion",
    "MomentDeliveryComposerUITests/testPersonalMemoryNoteSurvivesReopenStaysWithPhotoAndNeverBecomesCaption",
    "SoloMemoriesUITests/testPersonalArchiveRestoresPhotoAndTextAndExplicitlySavesNewText",
    "SoloMemoriesUITests/testAlbumRootUpdatesAndPreservesFavoritesAndReflectionDestinations",
    "SoloMemoriesUITests/testPhotosOpenEachCatsPhotosDirectlyAndKeepManagementInSettings",
    "SoloMemoriesUITests/testEmptyAndSingleFavoriteRemainReachableIncludingDeniedAccess",
))
REVIEWED_MEMORY_FAMILY_TESTS = REVIEWED_MEMORY_TESTS + tuple("NekoWidgetUITests/" + identifier for identifier in (
    "MomentDeliveryComposerUITests/testFamilyRecordKeepsOtherAuthorsWordsWhenPhotoIsWithdrawnAndRevokesAccess",
    "SoloMemoriesUITests/testAlbumRelatedPhotoRoutesPreserveScopeAndReturnToOrigin",
))
REVIEWED_CAT_NOTE_TESTS = tuple("NekoWidgetUITests/" + identifier for identifier in (
    "MomentDeliveryComposerUITests/testMemoryLibraryEntryReadsEditsAndOpensTheOriginalPhoto",
    "MomentDeliveryComposerUITests/testMemoryLibraryWithoutPhotoSupportsLargestTextEditingAndDeletion",
    "MomentDeliveryComposerUITests/testExistingMemoryReflectsOptedInEditsAndKeepsLocalNoteAfterArchiveDeletion",
    "MomentDeliveryComposerUITests/testPersonalMemoryNoteSurvivesReopenStaysWithPhotoAndNeverBecomesCaption",
    "SoloMemoriesUITests/testPersonalArchiveRestoresPhotoAndTextAndExplicitlySavesNewText",
))
REVIEWED_PHOTO_ACTIONS_TESTS = tuple("NekoWidgetUITests/" + identifier for identifier in (
    "SoloMemoriesUITests/testEmptyAndSingleFavoriteRemainReachableIncludingDeniedAccess",
    "SoloMemoriesUITests/testAlbumRelatedPhotoRoutesPreserveScopeAndReturnToOrigin",
    "MomentDeliveryComposerUITests/testPersonalMemoryNoteSurvivesReopenStaysWithPhotoAndNeverBecomesCaption",
    "MomentDeliveryComposerUITests/testExistingMemoryReflectsOptedInEditsAndKeepsLocalNoteAfterArchiveDeletion",
))
REVIEWED_MEMBERSHIP_OFFER_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + method for method in (
    "testMembershipOfferPreviewReturnsToPurpose",
    "testMembershipOfferPreviewWaitingAndRestore",
    # ADR-027: the one Plus screen's copy and its entry contexts.
    "testMembershipOfferExplainsExpiryWithoutChangingThePlan",
))
REVIEWED_MEMBERSHIP_ACCESS_TESTS = (
    "NekoWidgetUITests/SoloMemoriesUITests/testMembershipAccessPreservesExistingMemoAndDistinguishesUnknown",
    "NekoWidgetUITests/PersonalRediscoveryUITests/testDailyTurnKeepsYesterdayAndPreviousPhotoWithExistingPhotoActions",
)
# Filled with the real new support operation and 1-2 existing delivery paths
# after the app fixture is finished; an empty list cannot approve a candidate.
REVIEWED_DELIVERY_MEMBERSHIP_TESTS = (
    "NekoWidgetUITests/MomentDeliveryComposerUITests/testPhotoDeliveryProgressAllowsOtherActionsAndShowsTruthfulStates",
    "NekoWidgetUITests/MomentDeliveryComposerUITests/testPhotoWindowRetryPreservesConfirmedPhotoAndCaption",
    "NekoWidgetUITests/MomentDeliveryComposerUITests/testFamilyRecordKeepsOtherAuthorsWordsWhenPhotoIsWithdrawnAndRevokesAccess",
)
REVIEWED_WINDOW_SUPPORT_TESTS = tuple("NekoWidgetUITests/MomentDeliveryComposerUITests/" + name for name in (
    "testWindowSupportResumeRequiresApprovalAndKeepsUnknownSeparate",
    "testWindowSupportOwnerApprovalWaitsForOtherMembersConfirmation",
))
REVIEWED_RECORD_PORTABILITY_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testMemoryNoteExportCancellationKeepsText",
    "testPersonalArchiveExportCancellationKeepsPhotoAndText",
))
REVIEWED_MANAGED_PRESERVATION_TESTS = (
    'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationDisabledHidesEntries',
    'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationLostCopyResultShowsConfirmationAndStoredState',
    'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationMembershipLinkConsentAndRetry',
    'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationAccountDeletionRetainsReceiptAndCompletes',
    'NekoWidgetUITests/SoloMemoriesUITests/testMembershipOfferExplainsExpiryWithoutChangingThePlan',
)
ARCHIVE_PICKER_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testPersonalArchiveRestoresPhotoAndTextAndExplicitlySavesNewText",
))
LOST_CAT_PHOTO_TESTS = tuple("NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
    "testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF",
    "testLostCatDraftOffersThisCatsPhotosBeforeEntireLibrary",
    "testLostCatPhotoTapSelectsOnlyTheTappedCandidate",
))
GALLERY_TEST = (
    "NekoWidgetUITests/WidgetPlacementScreenshotUITests/"
    "testCaptureSharedWidgetAllSupportedSizes"
)
WIDGET_UI_TESTS = tuple("NekoWidgetUITests/" + identifier for identifier in (
    "OfficialWindowUITests/testWidgetURLsColdOpenPhotoBeforeSourceResolvesAndCloseOnce",
    "OfficialWindowUITests/testWidgetURLsActiveAppReplacesPhotosAndRestoresPresentations",
    "OfficialWindowUITests/testWidgetURLsMissingPhotoNeverSubstituteAvailableFixturePhoto",
    "PersonalRediscoveryUITests/testDailyTurnKeepsYesterdayAndPreviousPhotoWithExistingPhotoActions",
    "PersonalRediscoveryUITests/testOneCandidateShowsPhotoWithoutSpendingADailyTurn",
    "SoloMemoriesUITests/testWidgetPhotoOutsideCurrentScopeOffersAPathBack",
))


# The pair-window UI operations removed in 934e24ea are retired from
# these seven selections. Existing group contracts run in the normal quick/
# safety jobs; they are not XCTest identifiers or proof of v3 UI interaction.
GROUP_CONTRACT_SCOPES = frozenset({
    WINDOW_HUB_SCOPE, REVIEWED_CAT_NOTE_SCOPE, REVIEWED_PHOTO_ACTIONS_SCOPE,
    REVIEWED_MEMBERSHIP_STATE_SCOPE, REVIEWED_PURCHASE_CATALOG_SCOPE,
    PRESERVATION_EXPORT_SCOPE, WIDGET_BEHAVIOR_SCOPE, WIDGET_LAYOUT_SCOPE,
})
GROUP_CONTRACT_CHECKS = (
    ("ci/run-quick-ios-checks.sh", "ci/verify-group-windows.swift",
     '"$RUNNER_TEMP/group-window-tests" ci/fixtures/group-roster-v3.json'),
    ("ci/run-quick-ios-checks.sh", "ci/verify-group-adapter.swift",
     '"$RUNNER_TEMP/group-adapter-tests" ci/fixtures/group-http-v3.json ci/fixtures/group-roster-v3.json | node ci/verify-native-group-http.mjs'),
    ("ci/run-quick-ios-checks.sh", "ci/verify-group-reporting.swift",
     '"$RUNNER_TEMP/group-reporting-tests" ci/fixtures/group-report-v3.json'),
    ("ci/run-cheap-safety-checks.sh", "ci/verify-group-share.swift",
     '"$RUNNER_TEMP/group-share-tests"'),
)


def group_contract_checks(scope: str) -> tuple[tuple[str, str, str], ...]:
    if scope not in SCOPES:
        raise ValueError("Unknown iOS runtime scope")
    return GROUP_CONTRACT_CHECKS if scope in GROUP_CONTRACT_SCOPES else ()


def smoke_tests(scope: str) -> tuple[str, ...]:
    if scope not in SCOPES:
        raise ValueError("Unknown iOS runtime scope")
    bootstrap = ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                 "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary")
    return (bootstrap + OFFICIAL_TESTS + ("NekoWidgetUITests/PersonalRediscoveryUITests",)
            if scope in (FULL_SCOPE, APP_VIEW_SCOPE, APP_DATA_SCOPE) else bootstrap)


def sharing_job(scope: str) -> str:
    if scope not in SCOPES:
        raise ValueError("Unknown iOS runtime scope")
    return f"{SHARING_JOB_PREFIX} [scope {scope}]"


MODERATION_RESOLUTION_TESTS = FAMILY_WINDOW_NATIVE_TESTS + (
    'NekoWidgetUITests/OfficialWindowUITests/testWidgetURLsColdOpenPhotoBeforeSourceResolvesAndCloseOnce',
    'NekoWidgetUITests/OfficialWindowUITests/testWidgetURLsActiveAppReplacesPhotosAndRestoresPresentations',
    'NekoWidgetUITests/OfficialWindowUITests/testWidgetURLsMissingPhotoNeverSubstituteAvailableFixturePhoto',
    'NekoWidgetUITests/MomentDeliveryComposerUITests/testModerationOverlayHidesAndReleasesLinkedPhotoWithoutLosingPrivateData',
    'NekoWidgetUITests/MomentDeliveryComposerUITests/testReportResponsesUseFixedTemplatesAndRecoverFromEmptyOrFailure',
    'NekoWidgetUITests/MomentDeliveryComposerUITests/testReportResponsesExpireAndClearWhenIdentityChanges',
)


def native_tests(scope: str) -> tuple[str, ...]:
    if scope == RESTORE_PAGES_SCOPE:
        return RESTORE_PAGES_TESTS
    if scope == SAVE_SETTINGS_LIST_RACE_SCOPE:
        return SAVE_SETTINGS_LIST_RACE_TESTS
    if scope == JOURNAL_IDENTITY_SCOPE:
        return JOURNAL_IDENTITY_TESTS
    if scope == TOOL_STORAGE_SCOPE:
        return TOOL_STORAGE_TESTS
    if scope == TOOL_PRESERVATION_SCOPE:
        return TOOL_PRESERVATION_TESTS
    if scope == INTERNAL_REPORT_SCOPE:
        return MODERATION_RESOLUTION_TESTS + ("NekoWidgetUITests/MomentDeliveryComposerUITests/testInternalReportActionUsesExplicitAvailabilityAndConsent",)
    if scope == OWNER_CLOUD_SCOPE:
        return ()  # Runtime lane runs the complete executable self-test, no UI selection.
    if scope == MODERATION_RESOLUTION_SCOPE:
        return MODERATION_RESOLUTION_TESTS
    if scope == PRESERVATION_EXPORT_SCOPE:
        return PRESERVATION_EXPORT_TESTS
    if scope == REVIEWED_MEMBERSHIP_MANAGEMENT_SCOPE:
        return MEMBERSHIP_MANAGEMENT_TESTS
    if scope == REVIEWED_PURCHASE_CATALOG_SCOPE:
        return PURCHASE_CATALOG_TESTS
    if scope == REVIEWED_MEMBERSHIP_STATE_SCOPE:
        return MEMBERSHIP_STATE_TESTS
    if scope == BILLING_LOCAL_PREPARATION_SCOPE:
        return BILLING_LOCAL_PREPARATION_TESTS
    if scope == PRESERVATION_USAGE_SCOPE:
        return PRESERVATION_USAGE_TESTS
    if scope == MEMBERSHIP_TOOLS_SCOPE:
        return MEMBERSHIP_TOOLS_TESTS
    if scope == TOOL_CANDIDATE_REFRESH_SCOPE:
        return TOOL_CANDIDATE_REFRESH_TESTS
    if scope == MEMBERSHIP_COPY_SCOPE:
        return MEMBERSHIP_COPY_TESTS
    if scope == VET_SAVED_CAT_SCOPE:
        return VET_SAVED_CAT_TESTS
    if scope == TOOL_CAT_AUTOFILL_SCOPE:
        return TOOL_CAT_AUTOFILL_TESTS
    if scope == TOOLS_HUB_SCOPE:
        return TOOLS_HUB_TESTS
    if scope == WINDOW_HUB_SCOPE:
        return WINDOW_HUB_TESTS
    if scope == EVACUATION_SCOPE:
        return EVACUATION_TESTS
    if scope == CARE_HANDOFF_SCOPE:
        return CARE_HANDOFF_TESTS
    if scope in (LOST_CAT_PHOTO_SCOPE, LOST_CAT_UX_SCOPE):
        return LOST_CAT_PHOTO_TESTS
    if scope == REPORT_REPLY_ENTRY_SCOPE:
        return REPORT_REPLY_ENTRY_TESTS
    if scope == FAMILY_WINDOW_UI_SCOPE:
        return FAMILY_WINDOW_NATIVE_TESTS + (
                "NekoWidgetUITests/OfficialWindowUITests/testWidgetURLsColdOpenPhotoBeforeSourceResolvesAndCloseOnce",
                "NekoWidgetUITests/OfficialWindowUITests/testWidgetURLsActiveAppReplacesPhotosAndRestoresPresentations",
                "NekoWidgetUITests/OfficialWindowUITests/testWidgetURLsMissingPhotoNeverSubstituteAvailableFixturePhoto")
    if scope == REVIEWED_FAMILY_EXPORT_SCOPE:
        return ("NekoWidgetUITests/MomentDeliveryComposerUITests/"
                "testFamilyRecordKeepsOtherAuthorsWordsWhenPhotoIsWithdrawnAndRevokesAccess",)
    if scope == REVIEWED_MANAGED_PRESERVATION_SCOPE:
        return REVIEWED_MANAGED_PRESERVATION_TESTS
    if scope == REVIEWED_RECORD_PORTABILITY_SCOPE:
        return REVIEWED_RECORD_PORTABILITY_TESTS
    if scope == REVIEWED_WINDOW_SUPPORT_SCOPE:
        return REVIEWED_WINDOW_SUPPORT_TESTS
    if scope == REVIEWED_DELIVERY_MEMBERSHIP_SCOPE:
        return REVIEWED_DELIVERY_MEMBERSHIP_TESTS
    if scope == REVIEWED_MEMBERSHIP_ACCESS_SCOPE:
        return REVIEWED_MEMBERSHIP_ACCESS_TESTS + (GALLERY_TEST,)
    if scope == REVIEWED_MEMBERSHIP_OFFER_SCOPE:
        return REVIEWED_MEMBERSHIP_OFFER_TESTS
    if scope == REVIEWED_PHOTO_ACTIONS_SCOPE:
        return REVIEWED_PHOTO_ACTIONS_TESTS
    if scope == REVIEWED_CAT_NOTE_SCOPE:
        return REVIEWED_CAT_NOTE_TESTS
    if scope == REVIEWED_MEMORY_FAMILY_SCOPE:
        return REVIEWED_MEMORY_FAMILY_TESTS
    if scope == REVIEWED_MEMORY_SCOPE:
        return REVIEWED_MEMORY_TESTS
    if scope == ARCHIVE_PICKER_SCOPE:
        return ARCHIVE_PICKER_TESTS
    if scope == ICON_SCOPE:
        return ()  # The build job installs/captures the real app once.
    if scope == REVIEWED_APP_SCOPE:
        return REVIEWED_APP_TESTS
    if scope in (APP_VIEW_SCOPE, APP_DATA_SCOPE):
        return PHOTO_TESTS + OFFICIAL_TESTS + ("NekoWidgetUITests/PersonalRediscoveryUITests",)
    if scope in (WIDGET_BEHAVIOR_SCOPE, WIDGET_LAYOUT_SCOPE, CI_SELECTION_SCOPE):
        return WIDGET_UI_TESTS + (GALLERY_TEST,)
    if scope == WIDGET_STYLE_SCOPE:
        return (GALLERY_TEST,)
    if scope == PHOTO_SCOPE:
        return PHOTO_TESTS
    if scope == OFFICIAL_SCOPE:
        return OFFICIAL_TESTS
    if scope == COMBINED_SCOPE:
        return PHOTO_TESTS + OFFICIAL_TESTS
    if scope == FULL_SCOPE:
        return PHOTO_TESTS + OFFICIAL_TESTS + ("NekoWidgetUITests/PersonalRediscoveryUITests", GALLERY_TEST)
    raise ValueError("Unknown iOS runtime scope")


def lanes(scope: str) -> tuple[str, ...]:
    native_tests(scope)  # Validate even when no Gallery is selected.
    if scope == OWNER_CLOUD_SCOPE:
        return ("runtime",)
    if scope == FULL_SCOPE:
        return ("runtime",) + FULL_APP_UI_LANES + LANES[2:]
    if scope in (APP_VIEW_SCOPE, APP_DATA_SCOPE):
        return ("runtime",) + FULL_APP_UI_LANES
    if scope == ICON_SCOPE:
        return ()
    if scope == WIDGET_STYLE_SCOPE:
        return tuple(lane for lane in LANES if lane != "app-ui")
    if scope in (WIDGET_BEHAVIOR_SCOPE, CI_SELECTION_SCOPE):
        return LANES[:3]
    if scope in (WIDGET_LAYOUT_SCOPE, REVIEWED_MEMBERSHIP_ACCESS_SCOPE):
        return LANES
    return LANES[:2]


def matrix_lanes(scope: str) -> tuple[str, ...]:
    """App UI runs independently; the remaining lanes share two Mac slots."""
    return tuple(lane for lane in lanes(scope) if not lane.startswith("app-ui"))


def app_ui_lanes(scope: str) -> tuple[str, ...]:
    return tuple(lane for lane in lanes(scope) if lane.startswith("app-ui"))


def lane_job(scope: str, lane: str) -> str:
    if lane not in lanes(scope):
        raise ValueError("Lane is not required by this scope")
    return f"{LANE_JOB_PREFIX} [{lane}; scope {scope}]"


def sharing_jobs(scope: str) -> tuple[str, ...]:
    return tuple(lane_job(scope, lane) for lane in lanes(scope))


def solo_test_methods(source: str) -> tuple[str, ...]:
    """Fail closed unless the explicit shards cover every direct Solo test."""
    methods = family_window_test_methods(source, owner_class="SoloMemoriesUITests",
                                         required_names=frozenset())
    if methods is None:
        raise ValueError("Could not enumerate SoloMemoriesUITests")
    masked = swift_declaration_source(source)
    owner = re.search(r"(?ms)^final class SoloMemoriesUITests: XCTestCase \{\n.*?^\}", masked)
    # Also count direct test declarations the existing method parser could not
    # understand (for example a new modifier or multiline signature).
    if re.search(r"\bextension\s+SoloMemoriesUITests\b", masked):
        raise ValueError("Solo test extensions require an explicit coverage review")
    declarations = re.findall(r"\bfunc\s+(test\w+)\b", owner.group())
    actual = tuple(sorted(name for name, body in methods.items()
                          if name.startswith("test") and not body[5]))
    if sorted(declarations) != list(actual):
        raise ValueError("Unsupported direct Solo test declaration")
    complete = tuple(sorted(SOLO_TEST_METHODS + tuple(SOLO_ADDITIONAL_TEST_METHODS)))
    foreground = "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion"
    if foreground in actual or set(actual) & set(SOLO_AUTOMATIC_RESTORE_METHODS):
        complete = tuple(sorted(complete + (foreground,)))
    # Admit the unchanged main source while the product tests land separately.
    # A missing probe in any other source, including partial additions, fails.
    before_partitioned = tuple(name for name in complete if name != SOLO_PARTITIONED_RECORDS_METHOD and name not in SOLO_FAMILY_MEMBERSHIP_METHODS)
    before_automatic = tuple(name for name in before_partitioned if name not in SOLO_AUTOMATIC_RESTORE_METHODS)
    # Keep the pre-retirement snapshots tied to their original digest. The
    # removed method was last, so no surviving base method changes its shard.
    historical_base = tuple(sorted(SOLO_ORIGINAL_METHODS + SOLO_RETIRED_METHODS))
    original = tuple(sorted(SOLO_ORIGINAL_METHODS + tuple(name for name in complete if name not in SOLO_TEST_METHODS)))
    historical_complete = tuple(sorted(
        tuple(name for name in original if name not in SOLO_SAVE_PROBE_METHODS + SOLO_FAMILY_MEMBERSHIP_METHODS)
        + SOLO_RETIRED_METHODS))
    historical_partitioned = tuple(name for name in historical_complete if name != SOLO_PARTITIONED_RECORDS_METHOD)
    historical_automatic = tuple(name for name in historical_partitioned if name not in SOLO_AUTOMATIC_RESTORE_METHODS)
    historical = (
        actual == historical_base and source_digest(source) == SOLO_PRE_TOOL_BACKUP_SOURCE_DIGEST
        or actual == historical_automatic and source_digest(source) == SOLO_PRE_AUTOMATIC_RESTORE_SOURCE_DIGEST
        or actual == historical_partitioned and source_digest(source) == SOLO_PRE_PARTITIONED_RECORDS_SOURCE_DIGEST)
    # Pre-retirement sources without the window settings test used the
    # original base too. Retain their existing exact-source digest check.
    def prior_inventory(methods):
        return tuple(sorted(SOLO_ORIGINAL_METHODS + tuple(name for name in methods if name not in SOLO_TEST_METHODS)))

    if (len(actual) != len(set(actual))
            or len(complete) != len(set(complete))
            or any(shard not in (0, 1) for shard in (*SOLO_ADDITIONAL_TEST_METHODS.values(), *SOLO_NEW_METHODS.values()))
            or actual != complete and not historical and not (
                actual in (SOLO_TEST_METHODS, prior_inventory(SOLO_TEST_METHODS)) and source_digest(source) == SOLO_PRE_TOOL_BACKUP_SOURCE_DIGEST
                or actual in (before_automatic, prior_inventory(before_automatic)) and source_digest(source) == SOLO_PRE_AUTOMATIC_RESTORE_SOURCE_DIGEST
                or actual in (before_partitioned, prior_inventory(before_partitioned)) and source_digest(source) == SOLO_PRE_PARTITIONED_RECORDS_SOURCE_DIGEST)):
        raise ValueError("SoloMemoriesUITests changed: update both explicit shards")
    return actual


def lane_tests(scope: str, lane: str) -> tuple[str, ...]:
    if lane == "smoke":
        return smoke_tests(scope)
    if lane == "all":
        return native_tests(scope)  # Retain the local serial entry point.
    lane_job(scope, lane)
    if lane == "runtime":
        return ()
    if lane.startswith("app-ui"):
        tests = tuple(test for test in native_tests(scope) if test != GALLERY_TEST)
        if lane in ("app-ui-solo-1", "app-ui-solo-2"):
            source = (Path(__file__).resolve().parents[1] / "NekoWidgetUITests" /
                      "PhotoPermissionUITests.swift").read_text(encoding="utf-8")
            methods = solo_test_methods(source)
            offset = 0 if lane == "app-ui-solo-1" else 1
            # Append reviewed additions without moving prior shard assignments.
            base = SOLO_ORIGINAL_METHODS + SOLO_RETIRED_METHODS
            assigned = tuple(name for name in base[offset::2] if name in methods)
            assigned += tuple(name for name, shard in SOLO_NEW_METHODS.items()
                              if shard == offset and name in methods)
            assigned += tuple(
                method for method, shard in SOLO_ADDITIONAL_TEST_METHODS.items()
                if shard == offset and method in methods)
            foreground = "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion"
            if offset == 1 and foreground in methods:
                assigned += (foreground,)
            return tuple("NekoWidgetUITests/SoloMemoriesUITests/" + method
                         for method in assigned)
        if lane == "app-ui-other":
            return tuple(test for test in tests if not test.startswith("NekoWidgetUITests/SoloMemoriesUITests"))
        return tests
    if lane == "gallery-variants":
        return (GALLERY_TEST.replace("testCaptureSharedWidgetAllSupportedSizes",
                                    "testCaptureSharedWidgetWhiteBackgroundAllSupportedSizes"), GALLERY_TEST)
    return (GALLERY_TEST,)


def conditional_blocks(source: str) -> tuple[str, ...] | None:
    """Protect complete conditional blocks, including inline DEBUG fixtures.

    Treat every #if, not only DEBUG, as protected. This is a line-level guard,
    not a Swift parser; malformed/nested-unbalanced directives fail closed.
    """
    blocks: list[str] = []
    current: list[str] = []
    depth = 0
    has_else: list[bool] = []
    for line in source.splitlines(keepends=True):
        directive = re.match(r"\s*#(if|elseif|else|endif)\b", line)
        word = directive.group(1) if directive else None
        if word == "if":
            if not line[directive.end():].strip():
                return None
            depth += 1
            has_else.append(False)
        elif word in ("elseif", "else", "endif") and depth == 0:
            return None
        elif word in ("elseif", "else"):
            if has_else[-1] or (word == "elseif" and not line[directive.end():].strip()):
                return None
            if word == "else":
                has_else[-1] = True
        if depth:
            current.append(line)
        if word == "endif":
            depth -= 1
            has_else.pop()
            if depth == 0:
                blocks.append("".join(current))
                current = []
    return tuple(blocks) if depth == 0 else None


SENSITIVE = re.compile(
    r"authorization|permission|entitlement|consent|privacy|"
    r"requestAccess|requestAuthorization|PHPhotoLibrary|"
    r"UNUserNotificationCenter|SensitiveContentAnalysis|"
    r"fixture|--[a-z][a-z-]+",
    re.IGNORECASE,
)


NUMBER = r"(?:0|[1-9]\d*)(?:\.\d+)?"
WEIGHT = r"\.(?:ultraLight|thin|light|regular|medium|semibold|bold|heavy|black)"
FONT = r"\.(?:largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption2?)"
ALIGNMENT = r"\.(?:leading|center|trailing|top|bottom|topLeading|topTrailing|bottomLeading|bottomTrailing)"
COLOR = r"(?:Color)?\.(?:primary|secondary|tertiary|tint|accentColor|red|orange|green|blue|white|black|clear)"
FRAME_ARGUMENT = rf"(?:(?:width|height|minWidth|minHeight|idealWidth|idealHeight|maxWidth|maxHeight):\s*(?:{NUMBER}|\.infinity)|alignment:\s*{ALIGNMENT})"
PURE_MODIFIERS = (
    rf"\.font\({FONT}(?:\.(?:bold\(\)|italic\(\)|weight\({WEIGHT}\)))?\)",
    rf"\.font\(\.system\(size:\s*{NUMBER}(?:,\s*weight:\s*{WEIGHT})?(?:,\s*design:\s*\.(?:default|rounded|serif|monospaced))?\)\)",
    rf"\.fontWeight\({WEIGHT}\)",
    rf"\.padding\((?:{NUMBER}|\.(?:all|horizontal|vertical|top|bottom|leading|trailing)(?:,\s*{NUMBER})?)?\)",
    rf"\.frame\({FRAME_ARGUMENT}(?:,\s*{FRAME_ARGUMENT})*\)",
    rf"\.(?:foregroundStyle|foregroundColor)\({COLOR}\)",
    rf"\.(?:lineSpacing|kerning|tracking)\({NUMBER}\)",
    r"\.multilineTextAlignment\(\.(?:leading|center|trailing)\)",
)
MODIFIER = "(?:" + "|".join(PURE_MODIFIERS) + ")"
# No interpolation, raw/multiline literal or arbitrary expression. Modifiers
# may be chained to Text or placed on their own line in an existing chain.
TEXT = r'Text\("(?:[^"\\]|\\["\\nrt0])*"\)'
PURE_PRESENTATION_LINE = re.compile(rf"(?:{TEXT}(?:\s*{MODIFIER})*|{MODIFIER}(?:\s*{MODIFIER})*)")


def pure_presentation_line(line: str) -> bool:
    return not line.strip() or PURE_PRESENTATION_LINE.fullmatch(line.strip()) is not None


def presentation_only(changes: dict[str, tuple[str, str]]) -> bool:
    for before, after in changes.values():
        # This first tier does not parse Swift. Ambiguous string contexts are
        # full, as are structures, control flow, actions, helper calls, state,
        # accessibility identifiers and every other unlisted changed line.
        if any('"""' in text or re.search(r'#+"', text) for text in (before, after)):
            return False
        protected = conditional_blocks(before)
        if protected is None or protected != conditional_blocks(after):
            return False
        old, new = before.splitlines(), after.splitlines()
        for kind, i, j, x, y in difflib.SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
            if kind != "equal":
                lines = old[i:j] + new[x:y]
                if any(SENSITIVE.search(line) or not pure_presentation_line(line) for line in lines):
                    return False
    return True


def managed_validation_source(changes: dict[str, tuple[str, str]], path: str) -> str:
    # A closed diff already rejects modifications outside the frozen product set.
    # Read unchanged, tracked test inventory from the candidate checkout instead
    # of requiring a no-op edit merely to include it in the review manifest.
    if path in changes:
        return changes[path][1]
    if path not in (MEMORY_TEST_PATH, "NekoWidget/ci/validate-sharing-runtime-self-test.py"):
        return ""
    try:
        return (Path(__file__).resolve().parents[2] / path).read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return ""


def select_scope(changes: dict[str, tuple[str, str]] | None, *,
                 memory_test_source: str | None = None, project_source: str | None = None) -> str:
    # The planner first proves existing regular source files, modification-only
    # and unchanged modes. Handoff prose is not an app or CI input.
    if not changes:
        return FULL_SCOPE
    changes = {path: values for path, values in changes.items() if not is_handoff(path)}
    if not changes or not set(changes) <= MAPPED_PATHS:
        return FULL_SCOPE
    if reviewed_restore_pages_changes(changes):
        return RESTORE_PAGES_SCOPE
    if reviewed_save_settings_list_race_changes(changes):
        return SAVE_SETTINGS_LIST_RACE_SCOPE
    if reviewed_journal_identity_changes(changes):
        return JOURNAL_IDENTITY_SCOPE
    if reviewed_membership_tools_changes(changes):
        return MEMBERSHIP_TOOLS_SCOPE
    if reviewed_tool_candidate_refresh_changes(changes):
        return TOOL_CANDIDATE_REFRESH_SCOPE
    if reviewed_tool_cat_autofill_changes(changes):
        return TOOL_CAT_AUTOFILL_SCOPE
    if reviewed_membership_copy_changes(changes):
        return MEMBERSHIP_COPY_SCOPE
    if reviewed_preservation_usage_changes(changes):
        return PRESERVATION_USAGE_SCOPE
    if reviewed_vet_saved_cat_changes(changes):
        return VET_SAVED_CAT_SCOPE
    if reviewed_care_handoff_changes(changes):
        return CARE_HANDOFF_SCOPE
    if set(changes) & CARE_HANDOFF_NEW_PATHS:
        return FULL_SCOPE
    if reviewed_evacuation_changes(changes):
        return EVACUATION_SCOPE
    # A partial or mutated instance of this frozen batch is not a generic UI edit.
    if set(changes) & EVACUATION_NEW_PATHS:
        return FULL_SCOPE
    if report_reply_entry_changes(changes) or report_runtime_continuation_changes(changes) or report_runtime_order_changes(changes):
        return REPORT_REPLY_ENTRY_SCOPE
    if family_window_ui_changes(changes):
        return FAMILY_WINDOW_UI_SCOPE

    if lost_cat_ux_changes(changes, memory_test_source):
        return LOST_CAT_UX_SCOPE

    if lost_cat_photo_ui_changes(changes, memory_test_source):
        return LOST_CAT_PHOTO_SCOPE
    if set(changes) <= APP_VIEW_PATHS and (set(changes) & APP_VIEW_PRODUCT_PATHS or
                                          set(changes) == {MEMORY_TEST_PATH}):
        return APP_VIEW_SCOPE
    if reviewed_app_record_export_changes(changes):
        return REVIEWED_FAMILY_EXPORT_SCOPE
    if archive_picker_changes(changes):
        return ARCHIVE_PICKER_SCOPE
    if reviewed_delivery_membership_changes(changes, managed=True):
        runtime = changes["NekoWidget/NekoWidget/Services/SharingRuntimeSelfTest.swift"][1]
        validator = managed_validation_source(changes, "NekoWidget/ci/validate-sharing-runtime-self-test.py")
        return (REVIEWED_MANAGED_PRESERVATION_SCOPE if len(REVIEWED_MANAGED_PRESERVATION_TESTS) == 5
                and len(set(REVIEWED_MANAGED_PRESERVATION_TESTS)) == 5
                and memory_tests_available(managed_validation_source(changes, MEMORY_TEST_PATH), REVIEWED_MANAGED_PRESERVATION_TESTS)
                and len(MANAGED_PRESERVATION_RUNTIME_CASES) == 3
                and len(set(MANAGED_PRESERVATION_RUNTIME_CASES)) == 3
                and all(f'runAsync("{case}")' in runtime and f'"{case}",' in validator
                        for case in MANAGED_PRESERVATION_RUNTIME_CASES) else FULL_SCOPE)
    if reviewed_delivery_membership_changes(changes, exporting=True):
        return (REVIEWED_RECORD_PORTABILITY_SCOPE if len(REVIEWED_RECORD_PORTABILITY_TESTS) == 2
                and memory_tests_available(changes[MEMORY_TEST_PATH][1], REVIEWED_RECORD_PORTABILITY_TESTS) else FULL_SCOPE)
    if reviewed_delivery_membership_changes(changes, resuming=True):
        return (REVIEWED_WINDOW_SUPPORT_SCOPE if len(REVIEWED_WINDOW_SUPPORT_TESTS) == 2
                and memory_tests_available(changes[MEMORY_TEST_PATH][1], REVIEWED_WINDOW_SUPPORT_TESTS) else FULL_SCOPE)
    if reviewed_delivery_membership_changes(changes):
        return (REVIEWED_DELIVERY_MEMBERSHIP_SCOPE
                if 2 <= len(REVIEWED_DELIVERY_MEMBERSHIP_TESTS) <= 3
                and memory_tests_available(changes[MEMORY_TEST_PATH][1], REVIEWED_DELIVERY_MEMBERSHIP_TESTS) else FULL_SCOPE)
    if reviewed_membership_access_changes(changes):
        return (REVIEWED_MEMBERSHIP_ACCESS_SCOPE
                if memory_tests_available(changes[MEMORY_TEST_PATH][1], REVIEWED_MEMBERSHIP_ACCESS_TESTS) else FULL_SCOPE)
    if reviewed_membership_offer_changes(changes):
        return (REVIEWED_MEMBERSHIP_OFFER_SCOPE
                if memory_tests_available(changes[MEMORY_TEST_PATH][1], REVIEWED_MEMBERSHIP_OFFER_TESTS) else FULL_SCOPE)
    if reviewed_photo_actions_changes(changes):
        return (REVIEWED_PHOTO_ACTIONS_SCOPE
                if memory_tests_available(changes[MEMORY_TEST_PATH][1], REVIEWED_PHOTO_ACTIONS_TESTS) else FULL_SCOPE)
    if reviewed_cat_note_changes(changes):
        return (REVIEWED_CAT_NOTE_SCOPE
                if memory_tests_available(changes[MEMORY_TEST_PATH][1], REVIEWED_CAT_NOTE_TESTS) else FULL_SCOPE)
    if reviewed_memory_changes(changes, family=True):
        source = changes.get(MEMORY_TEST_PATH, (None, memory_test_source))[1]
        return REVIEWED_MEMORY_FAMILY_SCOPE if memory_tests_available(source, REVIEWED_MEMORY_FAMILY_TESTS) else FULL_SCOPE
    if reviewed_memory_changes(changes):
        source = changes.get(MEMORY_TEST_PATH, (None, memory_test_source))[1]
        return REVIEWED_MEMORY_SCOPE if memory_tests_available(source) else FULL_SCOPE
    if reviewed_app_changes(changes):
        return REVIEWED_APP_SCOPE
    if app_data_changes(changes, project_source=project_source):
        if set(changes) & BILLING_LOCAL_PREPARATION_PRODUCTS:
            return (BILLING_LOCAL_PREPARATION_SCOPE
                    if memory_tests_available(changes[MEMORY_TEST_PATH][1], BILLING_LOCAL_PREPARATION_TESTS)
                    else FULL_SCOPE)
        return APP_DATA_SCOPE
    if any(path in changes and source_digest(changes[path][0]) == pair[0]
           for path, pair in CI_EVIDENCE_DIGESTS.items()):
        # The reviewed base must match the whole batch. A partial, enlarged or
        # edited version cannot silently become a generic selection-only run.
        return CI_EVIDENCE_SCOPE if evidence_maintenance_changes(changes) else FULL_SCOPE
    if set(changes) <= CI_SELECTION_PATHS:
        return CI_SELECTION_SCOPE if ci_selection_only(changes) else FULL_SCOPE
    if set(changes) <= WIDGET_BEHAVIOR_PATHS | WIDGET_LAYOUT_PATHS:
        # Inline fixtures and conditional implementations participate in other
        # checks. Do not treat a changed test-only branch as a shipping style.
        if any(conditional_blocks(before) is None
               or conditional_blocks(before) != conditional_blocks(after)
               for before, after in changes.values()):
            return FULL_SCOPE
        if set(changes) <= WIDGET_LAYOUT_PATHS and presentation_only(changes):
            return WIDGET_STYLE_SCOPE
        return WIDGET_LAYOUT_SCOPE if set(changes) & WIDGET_LAYOUT_PATHS else WIDGET_BEHAVIOR_SCOPE
    if set(changes) <= APP_ONLY_VIEWS | APP_VIEW_PATHS and not (
            set(changes) <= MAPPED_VIEWS and presentation_only(changes)):
        if any(conditional_blocks(before) is None or conditional_blocks(after) is None
               for before, after in changes.values()):
            return FULL_SCOPE
        return APP_VIEW_SCOPE
    if not set(changes) <= MAPPED_VIEWS or not presentation_only(changes):
        return FULL_SCOPE
    has_photo = bool(set(changes) & PHOTO_VIEWS)
    has_official = OFFICIAL_VIEW in changes
    if has_photo and has_official:
        return COMBINED_SCOPE
    return PHOTO_SCOPE if has_photo else OFFICIAL_SCOPE


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scope", choices=SCOPES, required=True)
    parser.add_argument("--lane", choices=("all", "smoke") + LANES + FULL_APP_UI_LANES, default="all")
    parser.add_argument("--metadata", type=Path, required=True)
    parser.add_argument("--tests", type=Path, required=True)
    args = parser.parse_args()
    tests = lane_tests(args.scope, args.lane)
    args.metadata.write_text(json.dumps({
        "schemaVersion": 1,
        "scope": args.scope,
        "lane": args.lane,
        "commit": os.environ.get("GITHUB_SHA"),
        "sharingRuntime": ([] if args.lane == "smoke" else ["ios-18-5", "ios-26-2"] if args.lane in ("all", "runtime")
                           else ["ios-26-2"]),
        "photoBootstrapRuntime": os.environ.get("SMOKE_IOS_RUNTIME") if args.lane == "smoke" else None,
        "nativeTests": tests,
        "widgetGallery": "gallery-normal" in lanes(args.scope) and args.lane not in ("runtime", "app-ui", "smoke"),
        "fixtureConditions": ("" if args.lane in ("runtime", "smoke", "gallery-variants") else
            "APP_STORE_SCREENSHOT_WIDGET_FIXTURE WIDGET_VISUAL_REVIEW_FIXTURE "
            + GALLERY_CONDITIONS.get(args.lane, "")).strip(),
        "scenarioFixtureConditions": ({scenario: (
            "APP_STORE_SCREENSHOT_WIDGET_FIXTURE WIDGET_VISUAL_REVIEW_FIXTURE "
            + GALLERY_CONDITIONS[scenario]).strip()
            for scenario in ("long-white-large", "no-caption")}
            if args.lane == "gallery-variants" else {}),
    }, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    args.tests.write_text("".join(f"-only-testing:{test}\n" for test in tests), encoding="utf-8")


if __name__ == "__main__":
    main()
