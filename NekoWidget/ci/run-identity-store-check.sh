#!/usr/bin/env bash
set -euo pipefail
xcrun --sdk macosx swiftc \
  -parse-as-library -D FILE_LOCK_MEASUREMENT \
  Shared/Models/AppSettings.swift Shared/Models/NekoCalendar.swift \
  Shared/Models/NormalizedRect.swift \
  Shared/Models/CatCandidateCuration.swift \
  Shared/Models/CatHouseholdIdentity.swift \
  Shared/Models/CatProfileTransfer.swift \
  Shared/Models/NekoWidgetError.swift \
  Shared/Models/WidgetRenderPlan.swift \
  Shared/Models/WidgetManifest.swift \
  Shared/Storage/SuspensionSafeFileLock.swift Shared/Storage/AtomicJSON.swift \
  Shared/AppGroup/SharedContainer.swift \
  NekoWidget/Services/CatHouseholdIdentityStore.swift \
  ci/verify-cat-household-identity.swift \
  -o "$RUNNER_TEMP/verify-cat-household-identity"
"$RUNNER_TEMP/verify-cat-household-identity"
