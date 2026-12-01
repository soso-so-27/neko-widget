import CryptoKit
import CoreGraphics
import Foundation

enum DailySharingProtocol {
    static let version = 1
    static let maximumSlotCount = 20
    static let maximumCanonicalPixelDimension = 2_048
    static let maximumMediaCiphertextBytes = 300 * 1_024
    static let maximumManifestCiphertextBytes = 64 * 1_024
    static let chachaCombinedOverheadBytes = 12 + 16
    static let maximumJPEGBytes = maximumMediaCiphertextBytes - chachaCombinedOverheadBytes
    static let coordinateScale = 1_000_000
    static let rendererVersion = WidgetRenderPlanner.rendererVersion
}

enum DailySharingError: LocalizedError, Equatable {
    case featureDisabled
    case notPaired
    case invalidLocalManifest
    case localPhotoUnavailable
    case degradedPhoto
    case insufficientPhotoResolution
    case canonicalEncodingFailed
    case invalidSharedManifest
    case invalidCiphertext
    case responseTooLarge
    case retryableServer(retryAfterSeconds: Int?)
    case waitingForReconciliation
    case stateUnavailable
    case stateChanged

    var errorDescription: String? {
        switch self {
        case .featureDisabled:
            return NSLocalizedString("このビルドでは写真の共有が有効になっていません。", comment: "")
        case .notPaired:
            return NSLocalizedString("写真を届けるには、先に相手とまどを作ってください。", comment: "")
        case .invalidLocalManifest:
            return NSLocalizedString("写真を準備できませんでした。もう一度お試しください。", comment: "")
        case .localPhotoUnavailable:
            return NSLocalizedString("今日の写真を準備できませんでした。", comment: "")
        case .degradedPhoto:
            return NSLocalizedString("写真をきれいに読み込めなかったため、前の写真のままにします。", comment: "")
        case .insufficientPhotoResolution:
            return NSLocalizedString("写真の画質が足りないため、前の写真のままにします。", comment: "")
        case .canonicalEncodingFailed:
            return NSLocalizedString("写真を準備できませんでした。", comment: "")
        case .invalidSharedManifest, .invalidCiphertext:
            return NSLocalizedString("届いた写真を開けませんでした。", comment: "")
        case .responseTooLarge:
            return NSLocalizedString("うまく読み込めませんでした。少し待ってから、もう一度お試しください。", comment: "")
        case .retryableServer:
            return NSLocalizedString("混み合っています。少し待ってから自動でもう一度試します。", comment: "")
        case .waitingForReconciliation:
            return NSLocalizedString("少し待ってから、自動で続きを再開します。", comment: "")
        case .stateUnavailable:
            return NSLocalizedString("まどを読み込めませんでした。", comment: "")
        case .stateChanged:
            return NSLocalizedString("ほかの変更が先に終わったため、最新の内容から続けます。", comment: "")
        }
    }
}

/// Network-safe fixed-point normalized geometry. Local Widget manifests keep
/// using `Double`; only this quantized representation crosses devices.
struct SharingNormalizedRect: Codable, Equatable, Hashable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    init(_ local: WidgetRenderRect) {
        let integerScale = DailySharingProtocol.coordinateScale
        let scale = Double(integerScale)
        func quantizedEndpoint(_ value: Double) -> Int {
            guard value.isFinite else { return 0 }
            let clamped = min(1, max(0, value))
            return min(integerScale, max(0, Int((clamped * scale).rounded())))
        }

        // Quantize the two endpoints, not origin and extent independently.
        // Otherwise two individually rounded values can sum to scale + 1 for
        // a valid edge-clamped crop (for example 0.0546875 + 0.9453125).
        let minX = quantizedEndpoint(local.x)
        let minY = quantizedEndpoint(local.y)
        let maxX = quantizedEndpoint(local.x + local.width)
        let maxY = quantizedEndpoint(local.y + local.height)
        x = minX
        y = minY
        width = maxX - minX
        height = maxY - minY
    }

    var localRect: WidgetRenderRect {
        let scale = Double(DailySharingProtocol.coordinateScale)
        return WidgetRenderRect(
            CGRect(
                x: Double(x) / scale,
                y: Double(y) / scale,
                width: Double(width) / scale,
                height: Double(height) / scale
            )
        )
    }

    var isValid: Bool {
        let scale = DailySharingProtocol.coordinateScale
        return x >= 0 && y >= 0 && width > 0 && height > 0
            && x <= scale && y <= scale && width <= scale && height <= scale
            && x + width <= scale && y + height <= scale
    }

    static let fullSource = SharingNormalizedRect(.fullSource)
}

struct SharingFamilyRenderPlan: Codable, Equatable, Hashable, Sendable {
    var sourceRect: SharingNormalizedRect
    var compositionMode: WidgetCompositionMode

    init(_ local: WidgetFamilyRenderPlan) {
        sourceRect = SharingNormalizedRect(local.sourceRect)
        compositionMode = local.compositionMode
    }
}

struct SharingRenderPlans: Codable, Equatable, Hashable, Sendable {
    var small: SharingFamilyRenderPlan
    var medium: SharingFamilyRenderPlan
    var large: SharingFamilyRenderPlan

    init(_ local: WidgetRenderPlans) {
        small = SharingFamilyRenderPlan(local.small)
        medium = SharingFamilyRenderPlan(local.medium)
        large = SharingFamilyRenderPlan(local.large)
    }

    func plan(for variant: WidgetImageVariant) -> SharingFamilyRenderPlan {
        switch variant {
        case .small: small
        case .medium: medium
        case .large: large
        }
    }

    var localPlans: WidgetRenderPlans {
        func local(_ value: SharingFamilyRenderPlan) -> WidgetFamilyRenderPlan {
            WidgetFamilyRenderPlan(
                sourceRect: value.sourceRect.localRect,
                compositionMode: value.compositionMode
            )
        }
        return WidgetRenderPlans(
            small: local(small),
            medium: local(medium),
            large: local(large)
        )
    }

    func validated(sourcePixelSize: WidgetSourcePixelSize) throws -> Self {
        guard sourcePixelSize.isValid,
              sourcePixelSize.width <= DailySharingProtocol.maximumCanonicalPixelDimension,
              sourcePixelSize.height <= DailySharingProtocol.maximumCanonicalPixelDimension
        else { throw DailySharingError.invalidSharedManifest }

        for variant in WidgetImageVariant.allCases {
            let value = plan(for: variant)
            guard value.sourceRect.isValid else {
                throw DailySharingError.invalidSharedManifest
            }
            switch value.compositionMode {
            case .mediumUpperFocus:
                guard variant == .medium else {
                    throw DailySharingError.invalidSharedManifest
                }
            case .blurredFitFallback:
                guard value.sourceRect == .fullSource else {
                    throw DailySharingError.invalidSharedManifest
                }
                continue
            case .catFullBleed:
                break
            }

            let rect = value.sourceRect.localRect
            let cropWidth = rect.width * Double(sourcePixelSize.width)
            let cropHeight = rect.height * Double(sourcePixelSize.height)
            guard cropWidth > 0, cropHeight > 0 else {
                throw DailySharingError.invalidSharedManifest
            }
            let expected = Double(variant.pixelWidth) / Double(variant.pixelHeight)
            let relativeError = abs(cropWidth / cropHeight - expected) / expected
            // Fixed-point quantization plus source-pixel alignment is bounded
            // to a small rendering-only tolerance.
            guard relativeError <= 0.003 else {
                throw DailySharingError.invalidSharedManifest
            }
        }
        return self
    }
}

/// Metadata authenticated both by the encrypted manifest and the media AAD.
/// It deliberately contains no PhotoKit identifier, date, bounding box, or
/// analysis fingerprint.
struct SharingMediaBinding: Codable, Equatable, Hashable, Sendable {
    var rendererVersion: String
    var canonicalPixelSize: WidgetSourcePixelSize
    var renderPlans: SharingRenderPlans

    init(canonicalPixelSize: WidgetSourcePixelSize, renderPlans: WidgetRenderPlans) {
        rendererVersion = DailySharingProtocol.rendererVersion
        self.canonicalPixelSize = canonicalPixelSize
        self.renderPlans = SharingRenderPlans(renderPlans)
    }

    func validated() throws -> Self {
        guard rendererVersion == DailySharingProtocol.rendererVersion else {
            throw DailySharingError.invalidSharedManifest
        }
        _ = try renderPlans.validated(sourcePixelSize: canonicalPixelSize)
        return self
    }

    func canonicalData() throws -> Data {
        _ = try validated()
        var fields = [
            "NW1.MEDIA-BINDING",
            String(DailySharingProtocol.version),
            rendererVersion,
            String(DailySharingProtocol.coordinateScale),
            String(canonicalPixelSize.width),
            String(canonicalPixelSize.height)
        ]
        for variant in WidgetImageVariant.allCases {
            let plan = renderPlans.plan(for: variant)
            fields.append(contentsOf: [
                variant.rawValue,
                plan.compositionMode.rawValue,
                String(plan.sourceRect.x),
                String(plan.sourceRect.y),
                String(plan.sourceRect.width),
                String(plan.sourceRect.height)
            ])
        }
        return try PairingCanonicalEncoder.encode(fields)
    }

    func bindingHash() throws -> Data {
        PairingCrypto.sha256(try canonicalData())
    }
}

struct DailySharedManifestMedia: Codable, Equatable, Sendable {
    var mediaID: String
    var binding: SharingMediaBinding
    var ciphertextSize: Int
    var ciphertextSHA256: String
    var canonicalJPEGPlaintextSHA256: String
}

/// The only plaintext structure encrypted as the shared generation manifest.
/// Slot order can repeat a media ID; the media table remains unique and sorted.
struct DailySharedManifest: Codable, Equatable, Sendable {
    var protocolVersion: Int = DailySharingProtocol.version
    var media: [DailySharedManifestMedia]
    var slots: [String]

    func validated() throws -> Self {
        guard protocolVersion == DailySharingProtocol.version,
              !media.isEmpty,
              media.count <= DailySharingProtocol.maximumSlotCount,
              !slots.isEmpty,
              slots.count <= DailySharingProtocol.maximumSlotCount
        else { throw DailySharingError.invalidSharedManifest }

        let identifiers = media.map(\.mediaID)
        guard identifiers == identifiers.sorted(),
              Set(identifiers).count == identifiers.count,
              identifiers.allSatisfy(PairingValidation.isOpaqueIdentifier),
              Set(slots) == Set(identifiers)
        else { throw DailySharingError.invalidSharedManifest }
        for value in media {
            _ = try value.binding.validated()
            guard (DailySharingProtocol.chachaCombinedOverheadBytes + 1 ... DailySharingProtocol.maximumMediaCiphertextBytes)
                .contains(value.ciphertextSize),
                  Data(base64URLString: value.ciphertextSHA256)?.count == 32,
                  Data(base64URLString: value.canonicalJPEGPlaintextSHA256)?.count == 32
            else { throw DailySharingError.invalidSharedManifest }
        }
        return self
    }

    func encoded() throws -> Data {
        _ = try validated()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func decodeValidated(_ data: Data) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: data).validated()
        } catch let error as DailySharingError {
            throw error
        } catch {
            throw DailySharingError.invalidSharedManifest
        }
    }
}

enum DailySharingCrypto {
    static func mediaAAD(
        spaceID: String,
        sourceID: String,
        publisherMemberID: String,
        generationID: String,
        shareDayKey: Int,
        mediaID: String,
        mediaBindingHash: Data
    ) throws -> Data {
        guard [spaceID, sourceID, publisherMemberID, generationID, mediaID]
            .allSatisfy(PairingValidation.isOpaqueIdentifier),
              (0...10_000_000).contains(shareDayKey),
              mediaBindingHash.count == 32
        else { throw DailySharingError.invalidCiphertext }
        return try PairingCanonicalEncoder.encode([
            "NW1.SHARED-MEDIA",
            String(DailySharingProtocol.version),
            spaceID,
            sourceID,
            publisherMemberID,
            generationID,
            String(shareDayKey),
            mediaID,
            mediaBindingHash.base64URLEncodedString()
        ])
    }

    static func manifestAAD(
        spaceID: String,
        sourceID: String,
        publisherMemberID: String,
        generationID: String,
        shareDayKey: Int,
        prepareAttemptID: String,
        prepareAttemptRevision: Int,
        reservedRevision: Int,
        rotationAnchorUTC: Int,
        itemCount: Int
    ) throws -> Data {
        guard [spaceID, sourceID, publisherMemberID, generationID]
            .allSatisfy(PairingValidation.isOpaqueIdentifier),
              PairingValidation.isOpaqueIdentifier(prepareAttemptID),
              (0...10_000_000).contains(shareDayKey),
              prepareAttemptRevision > 0,
              reservedRevision > 0,
              rotationAnchorUTC > 0,
              (1...DailySharingProtocol.maximumSlotCount).contains(itemCount)
        else { throw DailySharingError.invalidCiphertext }
        return try PairingCanonicalEncoder.encode([
            "NW1.SHARED-MANIFEST",
            String(DailySharingProtocol.version),
            spaceID,
            sourceID,
            publisherMemberID,
            generationID,
            String(shareDayKey),
            prepareAttemptID,
            String(prepareAttemptRevision),
            String(reservedRevision),
            String(rotationAnchorUTC),
            String(itemCount)
        ])
    }

    static func sealMedia(_ jpeg: Data, roomKey: Data, aad: Data) throws -> Data {
        guard !jpeg.isEmpty, jpeg.count <= DailySharingProtocol.maximumJPEGBytes else {
            throw DailySharingError.canonicalEncodingFailed
        }
        let sealed = try seal(jpeg, roomKey: roomKey, aad: aad, domain: "NW1.MEDIA.KEY")
        guard sealed.count <= DailySharingProtocol.maximumMediaCiphertextBytes else {
            throw DailySharingError.canonicalEncodingFailed
        }
        return sealed
    }

    static func openMedia(_ ciphertext: Data, roomKey: Data, aad: Data) throws -> Data {
        guard ciphertext.count >= DailySharingProtocol.chachaCombinedOverheadBytes + 1,
              ciphertext.count <= DailySharingProtocol.maximumMediaCiphertextBytes
        else { throw DailySharingError.invalidCiphertext }
        return try open(ciphertext, roomKey: roomKey, aad: aad, domain: "NW1.MEDIA.KEY")
    }

    static func sealManifest(_ plaintext: Data, roomKey: Data, aad: Data) throws -> Data {
        let sealed = try seal(plaintext, roomKey: roomKey, aad: aad, domain: "NW1.MANIFEST.KEY")
        guard sealed.count <= DailySharingProtocol.maximumManifestCiphertextBytes else {
            throw DailySharingError.invalidSharedManifest
        }
        return sealed
    }

    static func openManifest(_ ciphertext: Data, roomKey: Data, aad: Data) throws -> Data {
        guard ciphertext.count >= DailySharingProtocol.chachaCombinedOverheadBytes + 1,
              ciphertext.count <= DailySharingProtocol.maximumManifestCiphertextBytes
        else { throw DailySharingError.invalidCiphertext }
        return try open(ciphertext, roomKey: roomKey, aad: aad, domain: "NW1.MANIFEST.KEY")
    }

    private static func seal(
        _ plaintext: Data,
        roomKey: Data,
        aad: Data,
        domain: String
    ) throws -> Data {
        let key = try derivedKey(roomKey: roomKey, domain: domain, aad: aad)
        return try ChaChaPoly.seal(plaintext, using: key, authenticating: aad).combined
    }

    private static func open(
        _ ciphertext: Data,
        roomKey: Data,
        aad: Data,
        domain: String
    ) throws -> Data {
        do {
            let key = try derivedKey(roomKey: roomKey, domain: domain, aad: aad)
            return try ChaChaPoly.open(
                ChaChaPoly.SealedBox(combined: ciphertext),
                using: key,
                authenticating: aad
            )
        } catch {
            throw DailySharingError.invalidCiphertext
        }
    }

    private static func derivedKey(
        roomKey: Data,
        domain: String,
        aad: Data
    ) throws -> SymmetricKey {
        guard roomKey.count == 32 else { throw PairingError.malformedCredential }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: roomKey),
            // Exact object context is part of key derivation as well as AEAD.
            // This prevents accidental key reuse across media, generations,
            // and manifest prepare attempts even with independent nonces.
            salt: PairingCrypto.sha256(aad),
            info: Data(domain.utf8),
            outputByteCount: 32
        )
    }
}
