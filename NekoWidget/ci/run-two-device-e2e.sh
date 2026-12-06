#!/usr/bin/env bash
# The Swift side of the two-device test. Only .github/workflows/two-device-e2e.yml
# runs it, after it has started the local SharingService Worker on 127.0.0.1
# with throwaway D1/R2 (not part of run-quick-ios-checks.sh). Needs
# NEKO_TWO_DEVICE_ORIGIN and NEKO_TWO_DEVICE_FIXTURES from that workflow.
# NEKO_TWO_DEVICE_ONLY=S4 runs one scenario.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${NEKO_TWO_DEVICE_ORIGIN:?Start the local Worker first (see two-device-e2e.yml)}"
: "${NEKO_TWO_DEVICE_FIXTURES:?Pass the fixtures.json written by e2e-seed.mjs}"
build="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/two-device-e2e"
mkdir -p "$build"

# Focused synthetic filesystem diagnosis for the sender's failed S24 assertion.
cat > "$build/preview-probe.swift" <<'SWIFT'
import Foundation
enum GroupCanonical { static func validID(_ id: String) -> Bool { !id.isEmpty } }
enum GroupClientError: Error { case invalidResponse }
@main struct PreviewProbe {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("neko-two-device-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let writer = GroupSharePreviewStore(root: root.appendingPathComponent("shared-previews"))
        let record = GroupShareDeliveryPreview(operationID: UUID(), windowID: "room", participantID: "sender", jpeg: Data([1]), createdAt: Date())
        try writer.begin(record)
        let directory = writer.root.appendingPathComponent("room", isDirectory: true)
        let expected = directory.appendingPathComponent(record.operationID.uuidString + ".plist")
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        for url in files {
            let saved = try PropertyListDecoder().decode(GroupShareDeliveryPreview.self, from: Data(contentsOf: url))
            print("PREVIEW-PROBE wrote=\(saved == record) urlEqual=\(url == expected) pathEqual=\(url.path == expected.path) filenameEqual=\(url.lastPathComponent == expected.lastPathComponent) date=\(String(describing: try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate))")
            print("PREVIEW-PROBE readURL=\(url) expectedURL=\(expected)")
        }
        print("PREVIEW-PROBE visibleCount=\(writer.previews(windowID: "room", participantID: "sender").count)")
    }
}
SWIFT
xcrun --sdk macosx swiftc -parse-as-library NekoWidget/Services/GroupShareDeliveryPreview.swift "$build/preview-probe.swift" -o "$build/preview-probe"
"$build/preview-probe"
export NEKO_TWO_DEVICE_ONLY=S24

# The app's own sources: the family notebook's (run-family-notebook-network-checks.sh)
# with the usual client and the recovery builder (verify-group-adapter /
# run-group-recovery-client-checks.sh), the cat bridge (run-family-notebook-checks.sh)
# and the まど photo store (verify-group-window-choices-survive-reinstall.swift).
# No -D INTERNAL_PRESENTATION or DEBUG: the App Store build's branches. (The
# owner-trial narrowing of recovery candidates is in GroupRecoveryLiveModel.connected(),
# iOS only, and not compiled here either way.)
sources=(
  Shared/Sharing/GroupWindowCore.swift NekoWidget/Services/GroupWindowContract.swift
  NekoWidget/Services/GroupWindowWire.swift NekoWidget/Services/GroupInvitationLink.swift NekoWidget/Services/GroupWindowStorage.swift
  NekoWidget/Services/GroupWindowOperationStore.swift Shared/Sharing/ClientUpgradeRequirement.swift NekoWidget/Services/GroupWindowTransport.swift
  Shared/Models/AppSettings.swift Shared/Models/NekoCalendar.swift Shared/Models/NormalizedRect.swift
  Shared/Models/CatCandidateCuration.swift Shared/Models/CatHouseholdIdentity.swift
  Shared/Models/CatProfileTransfer.swift Shared/Models/NekoWidgetError.swift
  Shared/Models/WidgetRenderPlan.swift Shared/Models/WidgetManifest.swift
  Shared/Storage/AtomicJSON.swift Shared/AppGroup/SharedContainer.swift
  NekoWidget/Services/FamilyNotebookCore.swift NekoWidget/Services/FamilyNotebookStore.swift
  NekoWidget/Services/FamilyNotebookCrypto.swift NekoWidget/Services/FamilyNotebookTransport.swift
  NekoWidget/Services/FamilyNotebookInvitationCrypto.swift NekoWidget/Services/FamilyNotebookKeyCoordinator.swift
  NekoWidget/Services/FamilyNotebookSharingContract.swift NekoWidget/Services/FamilyNotebookMembershipClient.swift
  NekoWidget/Services/FamilyNotebookSync.swift NekoWidget/Services/FamilyNotebookAdmissionClient.swift
  NekoWidget/Services/FamilyNotebookRepresentativePhoto.swift Shared/Sharing/GroupReportCrypto.swift
  NekoWidget/Services/ProductionFamilyNotebookSharingService.swift
  NekoWidget/Services/GroupWindowAPIModels.swift NekoWidget/Services/GroupWindowPhotoValidation.swift
  NekoWidget/Services/ProductionGroupWindowClient.swift
  NekoWidget/Services/GroupRecoveryClient.swift NekoWidget/Views/GroupRecoveryPresentation.swift
  NekoWidget/Services/GroupRecoveryAdapter.swift NekoWidget/Services/GroupRecoveryLiveSession.swift
  NekoWidget/Services/RootSyncStore.swift
  NekoWidget/Services/FamilyNotebookRecordOrigin.swift NekoWidget/Services/CatCareCore.swift
  NekoWidget/Services/CareHandoffPlan.swift NekoWidget/Services/PhotoMemoryNoteStore.swift
  NekoWidget/Services/VeterinaryVisitStore.swift NekoWidget/Services/FamilyNotebookMigration.swift
  NekoWidget/Services/FamilyNotebookCatCareBridge.swift NekoWidget/Services/FamilyNotebookToolBridge.swift
  NekoWidget/Services/FamilyNotebookCatLink.swift NekoWidget/Services/SharingAutoCheckPolicy.swift
  NekoWidget/Services/GroupWindowLocalPhotoStore.swift
  NekoWidget/Services/GroupShareAccess.swift NekoWidget/Services/GroupShareDeliveryPreview.swift NekoWidgetShareExtension/GroupShareService.swift
  ci/two-device/Harness.swift ci/two-device/Scenarios.swift ci/two-device/RevokedDevice.swift
)
echo "Compiling the two-device driver (${#sources[@]} files)" >&2
xcrun --sdk macosx swiftc -D NEKO_TWO_DEVICE_E2E -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  "${sources[@]}" -o "$build/two-device-e2e"
"$build/two-device-e2e"
