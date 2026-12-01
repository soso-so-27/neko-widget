import CryptoKit
import Foundation

enum GroupProtocolError: Error {
    case invalidRoster, invalidSignature, invalidEnvelope, staleRevision, invalidPhoto
}

/// Length-prefixed fields, never ambiguous JSON or delimiter concatenation.
enum GroupCanonical {
    static func fields(_ fields: [Data]) throws -> Data {
        var result = Data()
        for field in fields {
            guard field.count <= Int(UInt16.max) else { throw GroupProtocolError.invalidRoster }
            result.append(UInt8(field.count >> 8)); result.append(UInt8(field.count & 255))
            result.append(field)
        }
        return result
    }
    static func text(_ text: String) -> Data { Data(text.utf8) }
    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    static func validID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

struct GroupRosterDevice: Codable, Equatable, Sendable {
    let id: String
    let signingPublicKey: Data
    let hpkePublicKey: Data
    /// Person identity signature, scoped to this exact window and both device keys.
    let personAuthorization: Data

    func authorizationBytes(windowID: String, personID: String) throws -> Data {
        try GroupCanonical.fields(["NW3.DEVICE", windowID, personID, id].map(GroupCanonical.text)
            + [signingPublicKey, hpkePublicKey])
    }
}

struct GroupRosterMember: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case owner, member }
    let participantID: String
    let personID: String
    let identityPublicKey: Data
    let role: Role
    let devices: [GroupRosterDevice]
}

/// Only active members/devices. Historical sender IDs remain in the relay's
/// separate membership/history records, never by rewriting old photo records.
struct GroupRoster: Codable, Equatable, Sendable {
    let windowID: String
    let revision: Int
    let keyEpoch: Int
    let previousHash: Data
    let ownerPersonID: String
    let members: [GroupRosterMember]

    /// Certificates are validated separately. Ordering or re-signing the same
    /// device authorization is not a membership/key change.
    fileprivate func membershipKeyBytes() throws -> Data {
        var fields = [GroupCanonical.text(ownerPersonID)]
        for member in members.sorted(by: { $0.participantID < $1.participantID }) {
            fields += [GroupCanonical.text(member.participantID), GroupCanonical.text(member.personID),
                       member.identityPublicKey, GroupCanonical.text(member.role.rawValue),
                       GroupCanonical.text(String(member.devices.count))]
            for device in member.devices.sorted(by: { $0.id < $1.id }) {
                fields += [GroupCanonical.text(device.id), device.signingPublicKey, device.hpkePublicKey]
            }
        }
        return try GroupCanonical.fields(fields)
    }

    func canonicalBytes() throws -> Data {
        guard GroupCanonical.validID(windowID), GroupCanonical.validID(ownerPersonID),
              (1...9_007_199_254_740_991).contains(revision), (1...9_007_199_254_740_991).contains(keyEpoch), previousHash.count == 32,
              (1...6).contains(members.count),
              Set(members.map(\.participantID)).count == members.count,
              Set(members.map(\.personID)).count == members.count,
              Set(members.map(\.identityPublicKey)).count == members.count,
              members.filter({ $0.role == .owner && $0.personID == ownerPersonID }).count == 1,
              members.filter({ $0.role == .owner }).count == 1 else { throw GroupProtocolError.invalidRoster }
        let allDevices = members.flatMap(\.devices)
        guard Set(allDevices.map(\.id)).count == allDevices.count,
              Set(allDevices.map(\.signingPublicKey)).count == allDevices.count,
              Set(allDevices.map(\.hpkePublicKey)).count == allDevices.count else { throw GroupProtocolError.invalidRoster }
        var fields = ["NW3.ROSTER", "3", windowID, String(revision)].map(GroupCanonical.text)
        fields += [previousHash, GroupCanonical.text(String(keyEpoch)), GroupCanonical.text(ownerPersonID),
                   GroupCanonical.text(String(members.count))]
        for member in members.sorted(by: { $0.participantID.utf8.lexicographicallyPrecedes($1.participantID.utf8) }) {
            guard GroupCanonical.validID(member.participantID), GroupCanonical.validID(member.personID),
                  member.identityPublicKey.count == 32, (1...3).contains(member.devices.count) else { throw GroupProtocolError.invalidRoster }
            let identity = try Curve25519.Signing.PublicKey(rawRepresentation: member.identityPublicKey)
            fields += [GroupCanonical.text(member.participantID), GroupCanonical.text(member.personID),
                       member.identityPublicKey, GroupCanonical.text(member.role.rawValue),
                       GroupCanonical.text(String(member.devices.count))]
            for device in member.devices.sorted(by: { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }) {
                guard GroupCanonical.validID(device.id), device.signingPublicKey.count == 32,
                      device.hpkePublicKey.count == 32, device.personAuthorization.count == 64,
                      identity.isValidSignature(device.personAuthorization,
                        for: try device.authorizationBytes(windowID: windowID, personID: member.personID))
                else { throw GroupProtocolError.invalidRoster }
                fields += [GroupCanonical.text(device.id), device.signingPublicKey,
                           device.hpkePublicKey, device.personAuthorization]
            }
        }
        let bytes = try GroupCanonical.fields(fields)
        guard bytes.count <= 65_536 else { throw GroupProtocolError.invalidRoster }
        return bytes
    }
}

struct GroupTrustAnchor: Codable, Equatable, Sendable {
    /// Obtained from local creation or the invitation, never replaced by relay JSON.
    let windowID: String
    let ownerPersonID: String
    let ownerIdentityPublicKey: Data
}

/// Immutable personal attestation of a pin learned locally/from an invitation.
/// No timestamp ranking: different owner pins for one scope are a conflict.
struct GroupAnchorReceipt: Codable, Equatable, Sendable {
    let environment: String
    let personID: String
    let anchor: GroupTrustAnchor
    let rootSignature: Data

    private static func identifier(_ key: Data) -> String {
        GroupCanonical.hash(key).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    func transcript() throws -> Data {
        guard ["production", "staging"].contains(environment), GroupCanonical.validID(personID),
              GroupCanonical.validID(anchor.windowID), anchor.ownerIdentityPublicKey.count == 32,
              anchor.ownerPersonID == Self.identifier(anchor.ownerIdentityPublicKey)
        else { throw GroupProtocolError.invalidSignature }
        return try GroupCanonical.fields(["NW3.ANCHOR.RECEIPT.V1", environment, personID,
            anchor.windowID, anchor.ownerPersonID].map(GroupCanonical.text) + [anchor.ownerIdentityPublicKey])
    }
    static func make(environment: String, anchor: GroupTrustAnchor, root: Curve25519.Signing.PrivateKey) throws -> Self {
        let unsigned = Self(environment: environment, personID: identifier(root.publicKey.rawRepresentation),
            anchor: anchor, rootSignature: Data())
        return try Self(environment: environment, personID: unsigned.personID, anchor: anchor,
            rootSignature: root.signature(for: unsigned.transcript()))
    }
    func verifies(root: Data, environment: String, windowID: String) -> Bool {
        guard root.count == 32, self.environment == environment, anchor.windowID == windowID,
              personID == Self.identifier(root), rootSignature.count == 64,
              let message = try? transcript(), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: root)
        else { return false }
        return key.isValidSignature(rootSignature, for: message)
    }
    enum Resolution: Equatable {
        case trusted(GroupTrustAnchor)
        case needsOriginalDeviceOrInvitation
        case conflictingAnchors
        case revoked
    }
    static func resolve(_ receipts: [Self], root: Data, environment: String, windowID: String,
                        rootIsCurrent: Bool) -> Resolution {
        guard rootIsCurrent else { return .revoked }
        let valid = receipts.filter { $0.verifies(root: root, environment: environment, windowID: windowID) }
        guard let first = valid.first else { return .needsOriginalDeviceOrInvitation }
        guard valid.allSatisfy({ $0.anchor == first.anchor }) else { return .conflictingAnchors }
        return .trusted(first.anchor)
    }
}

struct SignedGroupRoster: Codable, Equatable, Sendable {
    let roster: GroupRoster
    let signerDeviceID: String
    let signature: Data
}

/// Construction is restricted to signature/chain validation. Crypto methods
/// accept this type, not an arbitrary server-provided GroupRoster.
struct VerifiedGroupRoster: Sendable {
    let roster: GroupRoster
    let hash: Data
    let signerDeviceID: String
    let signerPublicKey: Data
    fileprivate init(roster: GroupRoster, hash: Data, signerDeviceID: String, signerPublicKey: Data) {
        self.roster = roster; self.hash = hash
        self.signerDeviceID = signerDeviceID; self.signerPublicKey = signerPublicKey
    }
    func device(id: String) -> (member: GroupRosterMember, device: GroupRosterDevice)? {
        for member in roster.members {
            if let device = member.devices.first(where: { $0.id == id }) { return (member, device) }
        }
        return nil
    }
}

enum GroupRosterVerifier {
    /// P3's explicit solo exception. It cannot authorize recovery into a
    /// multi-person roster and does not relax the normal transition verifier.
    static func verifySoloRecovery(_ packet: SignedGroupRoster, previous: VerifiedGroupRoster,
                                   proof: GroupRecoveryProof, ledger: GroupRecoveryLedger, now: Int) throws -> VerifiedGroupRoster {
        guard previous.roster.members.count == 1, let owner = previous.roster.members.first,
              owner.role == .owner, owner.personID == ledger.personID,
              packet.roster.members.count == 1, packet.roster.members[0].devices.count == 1,
              packet.signerDeviceID == proof.claim.newDevice.id else { throw GroupRecoveryProofError.invalidProof }
        try GroupRecoveryProofVerifier.validate(proof, previous: previous, next: packet.roster, ledger: ledger, now: now)
        return try verifyPacket(packet, anchor: .init(windowID: ledger.windowID, ownerPersonID: owner.personID,
            ownerIdentityPublicKey: owner.identityPublicKey), previous: nil, restoredPin: proof.claim.nextHash)
    }
    /// Recovery-only entry: server authority is limited to current head/closure.
    /// The owner anchor still comes exclusively from the personal root signature.
    /// Returning a verified roster grants neither membership nor any photo key.
    static func verifyRecoveryHead(_ packet: SignedGroupRoster, receipts: [GroupAnchorReceipt],
                                   root: Data, environment: String, windowID: String,
                                   currentRevision: Int, currentHash: Data,
                                   rootIsCurrent: Bool) throws -> VerifiedGroupRoster? {
        guard rootIsCurrent else { throw GroupRecoveryProofError.staleState }
        switch GroupAnchorReceipt.resolve(receipts, root: root, environment: environment,
                                          windowID: windowID, rootIsCurrent: rootIsCurrent) {
        case .needsOriginalDeviceOrInvitation: return nil
        case .revoked, .conflictingAnchors: throw GroupRecoveryProofError.invalidProof
        case .trusted(let anchor):
            guard currentRevision > 0, currentHash.count == 32,
                  packet.roster.revision == currentRevision,
                  GroupCanonical.hash(try packet.roster.canonicalBytes()) == currentHash,
                  packet.roster.members.contains(where: { $0.identityPublicKey == root })
            else { throw GroupRecoveryProofError.staleState }
            return try verifyPacket(packet, anchor: anchor, previous: nil, restoredPin: currentHash)
        }
    }

    /// Verifies historical signatures only. P5 must additionally check current
    /// participation; this does not establish current membership or old-key access.
    static func verifyHistoricalRecoveryRoster(_ packet: SignedGroupRoster, anchor: GroupTrustAnchor) throws -> VerifiedGroupRoster {
        try verifyPacket(packet, anchor: anchor, previous: nil, restoredPin: GroupCanonical.hash(packet.roster.canonicalBytes()))
    }

    static func verify(_ packet: SignedGroupRoster, anchor: GroupTrustAnchor,
                       previous: VerifiedGroupRoster? = nil) throws -> VerifiedGroupRoster {
        try verifyPacket(packet, anchor: anchor, previous: previous, restoredPin: nil)
    }

    /// These pins MUST come from this iPhone's Keychain record written after
    /// verification, never from relay JSON. Restoring the saved head avoids
    /// retaining/replaying an ever-growing roster chain on every app launch.
    static func restoreLocalCheckpoint(_ packet: SignedGroupRoster, anchor: GroupTrustAnchor,
                                       pinnedRevision: Int, pinnedHash: Data) throws -> VerifiedGroupRoster {
        guard pinnedRevision > 0, pinnedHash.count == 32,
              packet.roster.revision == pinnedRevision,
              GroupCanonical.hash(try packet.roster.canonicalBytes()) == pinnedHash
        else { throw GroupProtocolError.staleRevision }
        return try verifyPacket(packet, anchor: anchor, previous: nil, restoredPin: pinnedHash)
    }

    private static func verifyPacket(_ packet: SignedGroupRoster, anchor: GroupTrustAnchor,
                                     previous: VerifiedGroupRoster?, restoredPin: Data?) throws -> VerifiedGroupRoster {
        let roster = packet.roster
        let bytes = try roster.canonicalBytes()
        guard roster.windowID == anchor.windowID, roster.ownerPersonID == anchor.ownerPersonID,
              let owner = roster.members.first(where: { $0.role == .owner }),
              owner.identityPublicKey == anchor.ownerIdentityPublicKey,
              let signingDevice = owner.devices.first(where: { $0.id == packet.signerDeviceID }),
              packet.signature.count == 64 else { throw GroupProtocolError.invalidSignature }
        if let previous {
            let old = previous.roster
            guard old.windowID == roster.windowID, roster.revision > old.revision,
                  roster.revision - old.revision == 1, roster.previousHash == previous.hash,
                  roster.keyEpoch >= old.keyEpoch, roster.keyEpoch - old.keyEpoch <= 1
            else { throw GroupProtocolError.staleRevision }
            // Previously authorized owner devices are the only transition signers.
            guard let oldSigner = previous.device(id: packet.signerDeviceID),
                  oldSigner.member.role == .owner,
                  oldSigner.device.id == signingDevice.id,
                  oldSigner.device.signingPublicKey == signingDevice.signingPublicKey,
                  oldSigner.device.hpkePublicKey == signingDevice.hpkePublicKey else { throw GroupProtocolError.invalidSignature }
            let oldKeys = try old.membershipKeyBytes()
            let newKeys = try roster.membershipKeyBytes()
            if oldKeys != newKeys && roster.keyEpoch == old.keyEpoch { throw GroupProtocolError.invalidRoster }
        } else if restoredPin == nil {
            guard roster.revision == 1, roster.keyEpoch == 1,
                  roster.previousHash == Data(repeating: 0, count: 32) else { throw GroupProtocolError.staleRevision }
        }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: signingDevice.signingPublicKey)
        let signed = try GroupCanonical.fields([GroupCanonical.text("NW3.ROSTER.SIGN"), bytes,
                                               GroupCanonical.text(packet.signerDeviceID)])
        guard publicKey.isValidSignature(packet.signature, for: signed) else { throw GroupProtocolError.invalidSignature }
        return .init(roster: roster, hash: GroupCanonical.hash(bytes), signerDeviceID: packet.signerDeviceID,
                     signerPublicKey: signingDevice.signingPublicKey)
    }

    static func sign(_ roster: GroupRoster, deviceID: String,
                     privateKey: Curve25519.Signing.PrivateKey) throws -> SignedGroupRoster {
        let bytes = try roster.canonicalBytes()
        let message = try GroupCanonical.fields([GroupCanonical.text("NW3.ROSTER.SIGN"), bytes, GroupCanonical.text(deviceID)])
        return .init(roster: roster, signerDeviceID: deviceID, signature: try privateKey.signature(for: message))
    }
}

struct GroupKeyEnvelope: Codable, Equatable, Sendable {
    let windowID: String
    let keyEpoch: Int
    let rosterHash: Data
    let deviceID: String
    let encapsulatedKey: Data
    let ciphertext: Data
    let signerDeviceID: String
    let signature: Data
}

@available(iOS 17.0, macOS 14.0, *)
enum GroupHPKE {
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private static func context(_ roster: VerifiedGroupRoster, deviceID: String) throws -> Data {
        try GroupCanonical.fields(["NW3.KEY", roster.roster.windowID, String(roster.roster.keyEpoch)].map(GroupCanonical.text)
            + [roster.hash, GroupCanonical.text(deviceID)])
    }
    private static func signatureBytes(info: Data, encapsulatedKey: Data, ciphertext: Data, signer: String) throws -> Data {
        try GroupCanonical.fields([GroupCanonical.text("NW3.KEY.SIGN"), info, encapsulatedKey, ciphertext, GroupCanonical.text(signer)])
    }
    static func wrap(roomKey: SymmetricKey, for deviceID: String, roster: VerifiedGroupRoster,
                     signerID: String, signingKey: Curve25519.Signing.PrivateKey) throws -> GroupKeyEnvelope {
        guard roomKey.bitCount == 256, let target = roster.device(id: deviceID),
              let signer = roster.device(id: signerID), signer.member.role == .owner,
              signer.device.signingPublicKey == signingKey.publicKey.rawRepresentation else { throw GroupProtocolError.invalidEnvelope }
        let info = try context(roster, deviceID: deviceID)
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: target.device.hpkePublicKey)
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: suite, info: info)
        let cipher = try sender.seal(roomKey.withUnsafeBytes { Data($0) }, authenticating: info)
        let signature = try signingKey.signature(for: signatureBytes(info: info, encapsulatedKey: sender.encapsulatedKey, ciphertext: cipher, signer: signerID))
        return .init(windowID: roster.roster.windowID, keyEpoch: roster.roster.keyEpoch, rosterHash: roster.hash,
            deviceID: deviceID, encapsulatedKey: sender.encapsulatedKey, ciphertext: cipher, signerDeviceID: signerID, signature: signature)
    }
    static func unwrap(_ envelope: GroupKeyEnvelope, deviceID: String,
                       agreementKey: Curve25519.KeyAgreement.PrivateKey, roster: VerifiedGroupRoster) throws -> SymmetricKey {
        guard envelope.windowID == roster.roster.windowID, envelope.keyEpoch == roster.roster.keyEpoch,
              envelope.rosterHash == roster.hash, envelope.deviceID == deviceID,
              let target = roster.device(id: deviceID), target.device.hpkePublicKey == agreementKey.publicKey.rawRepresentation,
              let signer = roster.device(id: envelope.signerDeviceID), signer.member.role == .owner,
              envelope.encapsulatedKey.count == 32, envelope.ciphertext.count == 48, envelope.signature.count == 64 else { throw GroupProtocolError.invalidEnvelope }
        let info = try context(roster, deviceID: deviceID)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: signer.device.signingPublicKey)
        guard key.isValidSignature(envelope.signature,
            for: try signatureBytes(info: info, encapsulatedKey: envelope.encapsulatedKey, ciphertext: envelope.ciphertext, signer: envelope.signerDeviceID))
        else { throw GroupProtocolError.invalidSignature }
        var recipient = try HPKE.Recipient(privateKey: agreementKey, ciphersuite: suite, info: info, encapsulatedKey: envelope.encapsulatedKey)
        let bytes = try recipient.open(envelope.ciphertext, authenticating: info)
        guard bytes.count == 32 else { throw GroupProtocolError.invalidEnvelope }
        return SymmetricKey(data: bytes)
    }
}

/// The owner's signature covers the admission boundary AND the current head.
/// It is deliberately separate from legacy roster encoding. Missing proof is
/// not repaired by copying a joined_revision from the relay.
struct GroupParticipationBoundary: Codable, Equatable, Sendable {
    let environment: String
    let windowID: String
    let personID: String
    let participantID: String
    let admissionRevision: Int
    let rosterHash: Data
    let signerDeviceID: String
    let signature: Data

    /// Call only for the locally prepared create/admit command, never when
    /// merely discovering a membership through the recovery catalog.
    static func forNewAdmission(head: VerifiedGroupRoster, environment: String, personID: String,
                                signerID: String, key: Curve25519.Signing.PrivateKey) throws -> Self {
        try sign(head: head, environment: environment, personID: personID,
                 admissionRevision: head.roster.revision, signerID: signerID, key: key)
    }
    static func carry(_ prior: VerifiedGroupParticipation, previous: VerifiedGroupRoster,
                      next: VerifiedGroupRoster, signerID: String, key: Curve25519.Signing.PrivateKey) throws -> Self {
        guard prior.proof.rosterHash == previous.hash, next.roster.previousHash == previous.hash,
              next.roster.revision == previous.roster.revision + 1,
              next.roster.members.contains(where: { $0.personID == prior.proof.personID && $0.participantID == prior.proof.participantID })
        else { throw GroupProtocolError.invalidSignature }
        return try sign(head: next, environment: prior.proof.environment, personID: prior.proof.personID,
                        admissionRevision: prior.proof.admissionRevision, signerID: signerID, key: key)
    }
    private static func sign(head: VerifiedGroupRoster, environment: String, personID: String,
                             admissionRevision: Int, signerID: String, key: Curve25519.Signing.PrivateKey) throws -> Self {
        guard let member = head.roster.members.first(where: { $0.personID == personID }),
              let signer = head.device(id: signerID), signer.member.role == .owner,
              signer.device.signingPublicKey == key.publicKey.rawRepresentation else { throw GroupProtocolError.invalidSignature }
        let value = Self(environment: environment, windowID: head.roster.windowID, personID: personID,
            participantID: member.participantID, admissionRevision: admissionRevision,
            rosterHash: head.hash, signerDeviceID: signerID, signature: Data())
        return try Self(environment: environment, windowID: value.windowID, personID: personID,
            participantID: member.participantID, admissionRevision: admissionRevision,
            rosterHash: head.hash, signerDeviceID: signerID, signature: key.signature(for: value.transcript()))
    }

    func transcript() throws -> Data {
        guard ["production", "staging"].contains(environment),
              [windowID, personID, participantID, signerDeviceID].allSatisfy(GroupCanonical.validID),
              (1...9_007_199_254_740_991).contains(admissionRevision), rosterHash.count == 32
        else { throw GroupProtocolError.invalidSignature }
        return try GroupCanonical.fields(["NW3.RECOVERY.PARTICIPATION.V1", environment,
            windowID, personID, participantID, String(admissionRevision)].map(GroupCanonical.text)
            + [rosterHash, GroupCanonical.text(signerDeviceID)])
    }

    func verified(head: VerifiedGroupRoster, environment: String, personID: String) -> VerifiedGroupParticipation? {
        guard self.environment == environment, self.personID == personID,
              windowID == head.roster.windowID, rosterHash == head.hash,
              admissionRevision <= head.roster.revision, signature.count == 64,
              head.roster.members.contains(where: { $0.personID == personID && $0.participantID == participantID }),
              let signer = head.device(id: signerDeviceID), signer.member.role == .owner,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: signer.device.signingPublicKey),
              let bytes = try? transcript(), key.isValidSignature(signature, for: bytes) else { return nil }
        return VerifiedGroupParticipation(proof: self)
    }
}

struct VerifiedGroupParticipation: Sendable {
    let proof: GroupParticipationBoundary
    fileprivate init(proof: GroupParticipationBoundary) { self.proof = proof }
    func permits(epoch: VerifiedGroupRoster, current: VerifiedGroupRoster) -> Bool {
        proof.rosterHash == current.hash && proof.windowID == current.roster.windowID
            && epoch.roster.windowID == proof.windowID
            && epoch.roster.revision >= proof.admissionRevision
            && epoch.roster.revision <= current.roster.revision
            && epoch.roster.members.contains { $0.personID == proof.personID && $0.participantID == proof.participantID }
    }
}

struct GroupRecoveryRecipientProof: Codable, Sendable {
    struct Challenge: Codable, Sendable {
        let id: String; let person_id: String; let identity_public_key: String
        let operation_id: String; let purpose: String; let environment: String
        let nonce: String; let issued_at: Int; let expires_at: Int; let consumed_at: Int?
    }
    struct Intent: Codable, Sendable {
        let windowID: String; let signingPublicKey: Data; let hpkePublicKey: Data; let model: String
    }
    let challenge: Challenge
    let intent: Intent
    let rootSignature: Data
    let deviceSignature: Data
    private func decode(_ value: String) throws -> Data {
        let s = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let d = Data(base64Encoded: s + String(repeating: "=", count: (4 - s.count % 4) % 4)), d.count == 32
        else { throw GroupProtocolError.invalidSignature }; return d
    }
    func transcript(signer: String) throws -> Data {
        let c = challenge, i = intent
        let challengeBytes = try GroupCanonical.fields(["NW3.RECOVERY.CATALOG.V1", c.environment, c.purpose, c.id, c.person_id].map(GroupCanonical.text)
            + [decode(c.identity_public_key), GroupCanonical.text(c.operation_id), decode(c.nonce),
               GroupCanonical.text(String(c.issued_at)), GroupCanonical.text(String(c.expires_at))])
        let intentBytes = try GroupCanonical.fields([GroupCanonical.text("NW3.RECOVERY.PENDING.INTENT.V1"), GroupCanonical.text(i.windowID),
            i.signingPublicKey, i.hpkePublicKey, GroupCanonical.text(i.model)])
        return try GroupCanonical.fields([GroupCanonical.text("NW3.RECOVERY.PENDING.REGISTER.V1"), GroupCanonical.text(signer),
            challengeBytes, GroupCanonical.text(i.windowID), intentBytes])
    }
    func verified(head: VerifiedGroupRoster, environment: String) -> VerifiedGroupRecoveryRecipient? {
        let c = challenge, i = intent
        guard ["staging", "production"].contains(environment), c.environment == environment, c.purpose == "register",
              i.windowID == head.roster.windowID, i.signingPublicKey.count == 32, i.hpkePublicKey.count == 32,
              !i.model.isEmpty, i.model.utf16.count <= 80, !i.model.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              c.issued_at >= 0, c.expires_at >= 300, c.expires_at - 300 == c.issued_at,
              UUID(uuidString: c.id)?.uuidString.lowercased() == c.id,
              UUID(uuidString: c.operation_id)?.uuidString.lowercased() == c.operation_id,
              let member = head.roster.members.first(where: { $0.personID == c.person_id }),
              let rootBytes = try? decode(c.identity_public_key), rootBytes == member.identityPublicKey,
              let root = try? Curve25519.Signing.PublicKey(rawRepresentation: rootBytes),
              let device = try? Curve25519.Signing.PublicKey(rawRepresentation: i.signingPublicKey),
              let rootMessage = try? transcript(signer: "root"), let deviceMessage = try? transcript(signer: "device"),
              root.isValidSignature(rootSignature, for: rootMessage), device.isValidSignature(deviceSignature, for: deviceMessage),
              let deviceBytes = try? GroupCanonical.fields([i.signingPublicKey, i.hpkePublicKey]) else { return nil }
        func identifier(_ bytes: Data) -> String { GroupCanonical.hash(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
        guard c.person_id == identifier(rootBytes) else { return nil }
        return VerifiedGroupRecoveryRecipient(environment: environment, windowID: i.windowID, operationID: c.operation_id,
            personID: c.person_id, deviceID: identifier(deviceBytes), signingPublicKey: i.signingPublicKey, hpkePublicKey: i.hpkePublicKey)
    }
}
struct VerifiedGroupRecoveryRecipient: Sendable {
    let environment: String; let windowID: String; let operationID: String; let personID: String
    let deviceID: String; let signingPublicKey: Data; let hpkePublicKey: Data
    fileprivate init(environment: String, windowID: String, operationID: String, personID: String,
                     deviceID: String, signingPublicKey: Data, hpkePublicKey: Data) {
        self.environment = environment; self.windowID = windowID; self.operationID = operationID; self.personID = personID
        self.deviceID = deviceID; self.signingPublicKey = signingPublicKey; self.hpkePublicKey = hpkePublicKey
    }
}
struct GroupRecoveryKeyOffer: Codable, Equatable, Sendable {
    let environment: String; let windowID: String; let operationID: String; let offerID: String; let keyEpoch: Int
    let epochRosterHash: Data; let currentRosterHash: Data; let recipientDeviceID: String; let senderDeviceID: String
    let encapsulatedKey: Data; let ciphertext: Data; let expiresAt: Int; let signature: Data
    func context() throws -> Data {
        try GroupCanonical.fields(["NW3.RECOVERY.KEY.V1", environment, windowID, operationID, offerID, String(keyEpoch)].map(GroupCanonical.text)
            + [epochRosterHash, currentRosterHash] + [recipientDeviceID, senderDeviceID, String(expiresAt)].map(GroupCanonical.text))
    }
    func signatureBytes() throws -> Data {
        try GroupCanonical.fields([GroupCanonical.text("NW3.RECOVERY.KEY.SIGN.V1"), context(), encapsulatedKey, GroupCanonical.hash(ciphertext)])
    }
    func receiptBytes() throws -> Data {
        try GroupCanonical.fields([GroupCanonical.text("NW3.RECOVERY.KEY.RECEIPT.V1"), context(), GroupCanonical.hash(signatureBytes()), signature])
    }
}
enum GroupRecoveryKeyCrypto {
    private static func allowed(recipient: VerifiedGroupRecoveryRecipient, participation: VerifiedGroupParticipation,
                                current: VerifiedGroupRoster, epoch: VerifiedGroupRoster, signerID: String) -> GroupRosterDevice? {
        guard participation.proof.personID == recipient.personID, participation.proof.environment == recipient.environment,
              participation.permits(epoch: epoch, current: current), recipient.windowID == current.roster.windowID,
              let sender = current.device(id: signerID)?.device, let old = epoch.device(id: signerID)?.device,
              sender.signingPublicKey == old.signingPublicKey else { return nil }; return sender
    }
    static func wrap(_ key: SymmetricKey, recipient: VerifiedGroupRecoveryRecipient, participation: VerifiedGroupParticipation,
                     current: VerifiedGroupRoster, epoch: VerifiedGroupRoster, signerID: String, signingKey: Curve25519.Signing.PrivateKey,
                     offerID: UUID, expiresAt: Int, now: Int) throws -> GroupRecoveryKeyOffer {
        guard key.bitCount == 256, now >= 0, expiresAt > now, expiresAt - now <= 86_400,
              let signer = allowed(recipient: recipient, participation: participation, current: current, epoch: epoch, signerID: signerID),
              signer.signingPublicKey == signingKey.publicKey.rawRepresentation else { throw GroupProtocolError.invalidEnvelope }
        func value(_ enc: Data, _ cipher: Data, _ sig: Data) -> GroupRecoveryKeyOffer {
            .init(environment: recipient.environment, windowID: recipient.windowID, operationID: recipient.operationID,
                offerID: offerID.uuidString.lowercased(), keyEpoch: epoch.roster.keyEpoch, epochRosterHash: epoch.hash,
                currentRosterHash: current.hash, recipientDeviceID: recipient.deviceID, senderDeviceID: signerID,
                encapsulatedKey: enc, ciphertext: cipher, expiresAt: expiresAt, signature: sig)
        }
        let info = try value(Data(), Data(), Data()).context()
        var sender = try HPKE.Sender(recipientKey: Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipient.hpkePublicKey),
            ciphersuite: .Curve25519_SHA256_ChachaPoly, info: info)
        let cipher = try sender.seal(key.withUnsafeBytes { Data($0) }, authenticating: info)
        let unsigned = value(sender.encapsulatedKey, cipher, Data())
        return try value(sender.encapsulatedKey, cipher, signingKey.signature(for: unsigned.signatureBytes()))
    }
    static func validateOffer(_ offer: GroupRecoveryKeyOffer, recipient: VerifiedGroupRecoveryRecipient,
                              participation: VerifiedGroupParticipation, current: VerifiedGroupRoster, epoch: VerifiedGroupRoster,
                              recipientPublicKey: Data, now: Int) throws {
        guard offer.environment == recipient.environment, offer.windowID == recipient.windowID, offer.operationID == recipient.operationID,
              UUID(uuidString: offer.offerID)?.uuidString.lowercased() == offer.offerID,
              offer.keyEpoch == epoch.roster.keyEpoch, offer.epochRosterHash == epoch.hash, offer.currentRosterHash == current.hash,
              offer.recipientDeviceID == recipient.deviceID, recipientPublicKey == recipient.hpkePublicKey,
              now >= 0, offer.expiresAt > now, offer.expiresAt - now <= 86_400,
              offer.encapsulatedKey.count == 32, offer.ciphertext.count == 48, offer.signature.count == 64,
              let signer = allowed(recipient: recipient, participation: participation, current: current, epoch: epoch, signerID: offer.senderDeviceID)
        else { throw GroupProtocolError.invalidEnvelope }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: signer.signingPublicKey)
        guard publicKey.isValidSignature(offer.signature, for: try offer.signatureBytes()) else { throw GroupProtocolError.invalidSignature }
    }

    static func unwrap(_ offer: GroupRecoveryKeyOffer, recipient: VerifiedGroupRecoveryRecipient, participation: VerifiedGroupParticipation,
                       current: VerifiedGroupRoster, epoch: VerifiedGroupRoster, key: Curve25519.KeyAgreement.PrivateKey, now: Int) throws -> SymmetricKey {
        try validateOffer(offer, recipient: recipient, participation: participation, current: current, epoch: epoch,
                          recipientPublicKey: key.publicKey.rawRepresentation, now: now)
        let info = try offer.context()
        var receiver = try HPKE.Recipient(privateKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: info, encapsulatedKey: offer.encapsulatedKey)
        let bytes = try receiver.open(offer.ciphertext, authenticating: info)
        guard bytes.count == 32 else { throw GroupProtocolError.invalidEnvelope }; return SymmetricKey(data: bytes)
    }
}

struct GroupEncryptedPhoto: Codable, Equatable, Sendable {
    let clientMomentID: String
    let senderDeviceID: String
    let ciphertext: Data
    let signature: Data
}

enum GroupPhotoCrypto {
    private static let maximumCiphertextBytes = 1_048_576
    private static func aad(clientMomentID: String, senderDeviceID: String,
                            size: Int, roster: VerifiedGroupRoster) throws -> Data {
        guard GroupCanonical.validID(clientMomentID), let sender = roster.device(id: senderDeviceID),
              (29...maximumCiphertextBytes).contains(size) else { throw GroupProtocolError.invalidPhoto }
        return try GroupCanonical.fields(["NW3.PHOTO", roster.roster.windowID, clientMomentID,
            String(roster.roster.keyEpoch)].map(GroupCanonical.text) + [roster.hash]
            + [sender.member.participantID, senderDeviceID, String(size)].map(GroupCanonical.text))
    }
    private static func signed(aad: Data, ciphertext: Data) throws -> Data {
        try GroupCanonical.fields([GroupCanonical.text("NW3.PHOTO.SIGN"), aad, GroupCanonical.hash(ciphertext)])
    }
    static func seal(_ jpeg: Data, clientMomentID: String, senderDeviceID: String,
                     roomKey: SymmetricKey, signingKey: Curve25519.Signing.PrivateKey,
                     roster: VerifiedGroupRoster) throws -> GroupEncryptedPhoto {
        guard roomKey.bitCount == 256, !jpeg.isEmpty, jpeg.count <= maximumCiphertextBytes - 28,
              roster.device(id: senderDeviceID)?.device.signingPublicKey == signingKey.publicKey.rawRepresentation
        else { throw GroupProtocolError.invalidPhoto }
        let bytes = try aad(clientMomentID: clientMomentID, senderDeviceID: senderDeviceID,
                            size: jpeg.count + 28, roster: roster)
        let box = try AES.GCM.seal(jpeg, using: roomKey, authenticating: bytes)
        guard let cipher = box.combined else { throw GroupProtocolError.invalidPhoto }
        return .init(clientMomentID: clientMomentID, senderDeviceID: senderDeviceID,
            ciphertext: cipher, signature: try signingKey.signature(for: signed(aad: bytes, ciphertext: cipher)))
    }
    static func open(_ photo: GroupEncryptedPhoto, roomKey: SymmetricKey,
                     roster: VerifiedGroupRoster) throws -> Data {
        guard roomKey.bitCount == 256, photo.signature.count == 64,
              let sender = roster.device(id: photo.senderDeviceID) else { throw GroupProtocolError.invalidPhoto }
        let bytes = try aad(clientMomentID: photo.clientMomentID, senderDeviceID: photo.senderDeviceID,
                            size: photo.ciphertext.count, roster: roster)
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: sender.device.signingPublicKey)
        guard publicKey.isValidSignature(photo.signature, for: try signed(aad: bytes, ciphertext: photo.ciphertext))
        else { throw GroupProtocolError.invalidSignature }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: photo.ciphertext), using: roomKey, authenticating: bytes)
    }
}


/// Same user-facing rules as the legacy two-person MomentCaption.
enum GroupPhotoCaptionError: Error, Equatable, Sendable { case tooLong, tooManyLineBreaks, tooManyBytes }
enum GroupPhotoCaption {
    static let maximumCharacters = 100
    static let maximumLineBreaks = 2
    static let maximumUTF8Bytes = 4_096
    /// Said right at every ひとこと field: who sees it (11/9). The photo's own
    /// memo is separate and never sent.
    static let visibilityFooter = String(format: NSLocalizedString("まどのみんなに見えます（%@文字まで）", comment: ""), "\(maximumCharacters)")
    /// 「まどに届ける」 from a memo page: the memo cut where the ひとこと limits
    /// end, so the field starts valid. Only a starting text: the person edits
    /// it before sending, and the memo itself never changes (11/9).
    static func draft(fromMemo memo: String) -> String {
        let unified = memo.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var lineBreaks = 0
        for character in unified {
            if result.count == maximumCharacters { break }
            if character == "\n" {
                if lineBreaks == maximumLineBreaks { break }
                lineBreaks += 1
            }
            result.append(character)
        }
        var draft = result.trimmingCharacters(in: .whitespacesAndNewlines)
        while !draft.isEmpty, validationMessage(for: draft) != nil {
            draft = String(draft.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return draft
    }
    static func normalized(_ text: String?) throws -> String? {
        guard let text else { return nil }
        let value = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.utf8.count > maximumUTF8Bytes { throw GroupPhotoCaptionError.tooManyBytes }
        if value.count > maximumCharacters { throw GroupPhotoCaptionError.tooLong }
        if value.filter({ $0 == "\n" }).count > maximumLineBreaks { throw GroupPhotoCaptionError.tooManyLineBreaks }
        return value
    }
    static func validationMessage(for text: String) -> String? {
        do { _ = try normalized(text); return nil }
        catch GroupPhotoCaptionError.tooLong { return NSLocalizedString("ひとことは100文字までです。", comment: "") }
        catch GroupPhotoCaptionError.tooManyLineBreaks { return NSLocalizedString("改行は2個までです。", comment: "") }
        catch { return NSLocalizedString("ひとことを短くしてください。", comment: "") }
    }
}
struct GroupEncryptedCaption: Codable, Equatable, Sendable {
    let ciphertext: Data
    let signature: Data
}
enum GroupCaptionCrypto {
    private static func aad(photo: GroupEncryptedPhoto, size: Int, roster: VerifiedGroupRoster) throws -> Data {
        guard (29...4_124).contains(size), let sender = roster.device(id: photo.senderDeviceID),
              GroupCanonical.validID(photo.clientMomentID) else { throw GroupProtocolError.invalidPhoto }
        return try GroupCanonical.fields(["NW3.CAPTION", roster.roster.windowID, photo.clientMomentID,
            String(roster.roster.keyEpoch)].map(GroupCanonical.text) + [roster.hash]
            + [sender.member.participantID, photo.senderDeviceID].map(GroupCanonical.text)
            + [GroupCanonical.hash(photo.ciphertext), GroupCanonical.text(String(size))])
    }
    private static func signed(_ aad: Data, _ cipher: Data) throws -> Data {
        try GroupCanonical.fields([GroupCanonical.text("NW3.CAPTION.SIGN"), aad, GroupCanonical.hash(cipher)])
    }
    static func seal(_ caption: String?, photo: GroupEncryptedPhoto, roomKey: SymmetricKey,
                     signingKey: Curve25519.Signing.PrivateKey, roster: VerifiedGroupRoster) throws -> GroupEncryptedCaption? {
        guard let caption = try GroupPhotoCaption.normalized(caption) else { return nil }
        guard roomKey.bitCount == 256,
              roster.device(id: photo.senderDeviceID)?.device.signingPublicKey == signingKey.publicKey.rawRepresentation
        else { throw GroupProtocolError.invalidPhoto }
        let data = Data(caption.utf8), aad = try aad(photo: photo, size: data.count + 28, roster: roster)
        guard let cipher = try AES.GCM.seal(data, using: roomKey, authenticating: aad).combined else { throw GroupProtocolError.invalidPhoto }
        return .init(ciphertext: cipher, signature: try signingKey.signature(for: signed(aad, cipher)))
    }
    static func open(_ caption: GroupEncryptedCaption, photo: GroupEncryptedPhoto,
                     roomKey: SymmetricKey, roster: VerifiedGroupRoster) throws -> String {
        guard let value = try openForDisplay(caption, photo: photo, roomKey: roomKey, roster: roster) else {
            throw GroupProtocolError.invalidPhoto
        }
        return value
    }
    /// 11/20: the same signature and decryption checks as `open`; a failure
    /// there still fails the photo. Text that passes them but not this
    /// iPhone's display check (another iOS counts a new emoji differently)
    /// is nil: the photo shows without its ひとこと. Never shown unchecked,
    /// never cut (a cut could change the sender's words).
    static func openForDisplay(_ caption: GroupEncryptedCaption, photo: GroupEncryptedPhoto,
                               roomKey: SymmetricKey, roster: VerifiedGroupRoster) throws -> String? {
        guard roomKey.bitCount == 256, caption.signature.count == 64,
              let sender = roster.device(id: photo.senderDeviceID) else { throw GroupProtocolError.invalidPhoto }
        let aad = try aad(photo: photo, size: caption.ciphertext.count, roster: roster)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: sender.device.signingPublicKey)
        guard key.isValidSignature(caption.signature, for: try signed(aad, caption.ciphertext)) else { throw GroupProtocolError.invalidSignature }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: caption.ciphertext), using: roomKey, authenticating: aad)
        guard let value = String(data: data, encoding: .utf8), !value.isEmpty,
              (try? GroupPhotoCaption.normalized(value)) == value else { return nil }
        return value
    }
}

// P1 recovery proof verification only. Issuance and all existing roster paths
// remain unchanged; successful validation creates no business capability.
enum GroupRecoveryProofError: Error, LocalizedError {
    case invalidProof, staleState, invalidSignature, updateRequired
    var errorDescription: String? {
        switch self {
        case .updateRequired: NSLocalizedString("App Storeでアプリを最新にしてください。", comment: "")
        default: NSLocalizedString("復旧の証明を確認できませんでした。", comment: "")
        }
    }
}
struct GroupRecoveryClaim: Codable, Equatable, Sendable {
    enum CodingKeys: String, CodingKey {
        case version, environment, windowID, personID, participantID, recoveryGeneration, previousRevision
        case previousHash, nextHash, newDevice, operationID, challenge, issuedAt, expiresAt
        case replacedDeviceIDs = "replacedDeviceIds"
    }
    var version: Int
    var environment: String
    var windowID: String
    var personID: String
    var participantID: String
    var recoveryGeneration: Int
    var previousRevision: Int
    var previousHash: Data
    var nextHash: Data
    var newDevice: GroupRosterDevice
    var replacedDeviceIDs: [String]
    var operationID: String
    var challenge: Data
    var issuedAt: Int
    var expiresAt: Int

    func canonicalBytes() throws -> Data {
        func positive(_ n: Int) -> Bool { (1...9_007_199_254_740_991).contains(n) }
        guard positive(version) else { throw GroupRecoveryProofError.invalidProof }
        guard version == 1 else { throw GroupRecoveryProofError.updateRequired }
        guard ["production", "staging"].contains(environment),
              [windowID, personID, participantID, operationID, newDevice.id].allSatisfy(GroupCanonical.validID),
              positive(recoveryGeneration), positive(previousRevision), positive(issuedAt), positive(expiresAt),
              expiresAt > issuedAt, expiresAt - issuedAt <= 300,
              previousHash.count == 32, nextHash.count == 32, challenge.count == 32,
              newDevice.signingPublicKey.count == 32, newDevice.hpkePublicKey.count == 32,
              newDevice.personAuthorization.count == 64, replacedDeviceIDs.count <= 3,
              replacedDeviceIDs.allSatisfy(GroupCanonical.validID),
              Set(replacedDeviceIDs).count == replacedDeviceIDs.count,
              !replacedDeviceIDs.contains(newDevice.id) else { throw GroupRecoveryProofError.invalidProof }
        var fields = ["NW3.RECOVER_DEVICE.V1", environment, windowID, personID, participantID,
                      String(recoveryGeneration), String(previousRevision)].map(GroupCanonical.text)
        fields += [previousHash, nextHash, GroupCanonical.text(newDevice.id), newDevice.signingPublicKey,
                   newDevice.hpkePublicKey, newDevice.personAuthorization, GroupCanonical.text(String(replacedDeviceIDs.count))]
        fields += replacedDeviceIDs.sorted().map(GroupCanonical.text)
        fields += [GroupCanonical.text(operationID), challenge, GroupCanonical.text(String(issuedAt)), GroupCanonical.text(String(expiresAt))]
        return try GroupCanonical.fields(fields)
    }
    func signatureBytes(root: Bool) throws -> Data {
        try GroupCanonical.fields([GroupCanonical.text(root ? "NW3.RECOVER_DEVICE.ROOT.V1" : "NW3.RECOVER_DEVICE.DEVICE.V1"), canonicalBytes()])
    }
}
struct GroupRecoveryProof: Codable, Sendable {
    var claim: GroupRecoveryClaim
    var rootSignature: Data
    var deviceSignature: Data
}
/// This is an authenticated atomic-ledger input, not a Decodable request type.
/// P3 must recheck it and consume the challenge atomically before issuance.
struct GroupRecoveryLedger: Sendable {
    enum State: Sendable { case active, closed, deleted, left, removed, rootRevoked }
    struct Challenge: Sendable {
        var value: Data
        var operationID: String
        var issuedAt: Int
        var expiresAt: Int
        var consumed: Bool
    }
    var environment: String
    var windowID: String
    var personID: String
    var participantID: String
    var identityPublicKey: Data
    var revision: Int
    var hash: Data
    var recoveryGeneration: Int
    var state: State
    var newDeviceWasRevoked: Bool
    var challenge: Challenge
}
enum GroupRecoveryProofVerifier {
    static let issuanceEnabled = false
    static func validate(_ proof: GroupRecoveryProof, previous: VerifiedGroupRoster,
                         next: GroupRoster, ledger: GroupRecoveryLedger, now: Int) throws {
        let c = proof.claim
        _ = try c.canonicalBytes()
        let old = previous.roster
        let oldHash = GroupCanonical.hash(try old.canonicalBytes())
        let nextHash = GroupCanonical.hash(try next.canonicalBytes())
        guard (1...9_007_199_254_740_991).contains(now), now >= c.issuedAt, now < c.expiresAt,
              ledger.state == .active, !ledger.newDeviceWasRevoked, !ledger.challenge.consumed,
              ledger.environment == c.environment, ledger.windowID == c.windowID,
              ledger.personID == c.personID, ledger.participantID == c.participantID,
              ledger.recoveryGeneration == c.recoveryGeneration, ledger.revision == c.previousRevision,
              ledger.hash == c.previousHash, ledger.challenge.value == c.challenge,
              ledger.challenge.operationID == c.operationID, ledger.challenge.issuedAt == c.issuedAt,
              ledger.challenge.expiresAt == c.expiresAt else { throw GroupRecoveryProofError.staleState }
        guard old.windowID == c.windowID, old.revision == c.previousRevision, previous.hash == oldHash,
              oldHash == c.previousHash, nextHash == c.nextHash, next.previousHash == oldHash,
              next.windowID == old.windowID, next.ownerPersonID == old.ownerPersonID,
              next.revision - old.revision == 1, next.keyEpoch - old.keyEpoch == 1,
              next.members.count == old.members.count,
              let owner = old.members.first(where: { $0.personID == c.personID && $0.participantID == c.participantID }),
              let recovered = next.members.first(where: { $0.personID == c.personID && $0.participantID == c.participantID }),
              owner.identityPublicKey == ledger.identityPublicKey, recovered.identityPublicKey == owner.identityPublicKey,
              recovered.role == owner.role else { throw GroupRecoveryProofError.invalidProof }
        guard !old.members.flatMap(\.devices).contains(where: {
            $0.id == c.newDevice.id || $0.signingPublicKey == c.newDevice.signingPublicKey || $0.hpkePublicKey == c.newDevice.hpkePublicKey
        }), c.replacedDeviceIDs.allSatisfy({ id in owner.devices.contains(where: { $0.id == id }) })
        else { throw GroupRecoveryProofError.invalidProof }
        let expected = (owner.devices.filter { !c.replacedDeviceIDs.contains($0.id) } + [c.newDevice]).sorted { $0.id < $1.id }
        guard recovered.devices.sorted(by: { $0.id < $1.id }) == expected else { throw GroupRecoveryProofError.invalidProof }
        for member in old.members where member.personID != c.personID {
            guard let other = next.members.first(where: { $0.personID == member.personID }),
                  member.participantID == other.participantID, member.identityPublicKey == other.identityPublicKey,
                  member.role == other.role, member.devices.sorted(by: { $0.id < $1.id }) == other.devices.sorted(by: { $0.id < $1.id })
            else { throw GroupRecoveryProofError.invalidProof }
        }
        let root = try Curve25519.Signing.PublicKey(rawRepresentation: owner.identityPublicKey)
        let device = try Curve25519.Signing.PublicKey(rawRepresentation: c.newDevice.signingPublicKey)
        guard proof.rootSignature.count == 64, proof.deviceSignature.count == 64,
              root.isValidSignature(proof.rootSignature, for: try c.signatureBytes(root: true)),
              device.isValidSignature(proof.deviceSignature, for: try c.signatureBytes(root: false))
        else { throw GroupRecoveryProofError.invalidSignature }
    }
}

/// 11/19: the one APPn/COM sanitizer, shared by the まど photo builder
/// (MomentCanonicalPreviewBuilder) and the family photo report, whose
/// pre-encryption check (GroupReportCrypto) rejects any APP0-APP15 or COM.
enum JPEGPrivateMetadata {
    /// Rewrites the bounded JPEG marker stream, including markers between
    /// progressive scans. Entropy-coded bytes, byte stuffing, and restart
    /// markers remain unchanged; APPn and COM metadata containers do not.
    static func strippingAll(from jpeg: Data) -> Data? {
        guard jpeg.count >= 4,
              jpeg[0] == 0xFF,
              jpeg[1] == 0xD8
        else { return nil }

        var output = Data([0xFF, 0xD8])
        var cursor = 2
        var isReadingEntropyData = false
        var sawStartOfScan = false
        while cursor < jpeg.count {
            if isReadingEntropyData {
                guard jpeg[cursor] == 0xFF else {
                    output.append(jpeg[cursor])
                    cursor += 1
                    continue
                }

                let markerStart = cursor
                while cursor < jpeg.count, jpeg[cursor] == 0xFF {
                    cursor += 1
                }
                guard cursor < jpeg.count else { return nil }
                let marker = jpeg[cursor]

                // A stuffed zero and restart markers are part of the scan,
                // not the start of a marker segment.
                if marker == 0x00 || (0xD0...0xD7).contains(marker) {
                    output.append(contentsOf: jpeg[markerStart...cursor])
                    cursor += 1
                    continue
                }

                // Re-process the marker outside entropy mode so its declared
                // length is bounds checked and private segments can be removed.
                cursor = markerStart
                isReadingEntropyData = false
                continue
            }

            let markerStart = cursor
            guard jpeg[cursor] == 0xFF else { return nil }
            while cursor < jpeg.count, jpeg[cursor] == 0xFF {
                cursor += 1
            }
            guard cursor < jpeg.count else { return nil }
            let marker = jpeg[cursor]
            cursor += 1

            if marker == 0xD9 {
                guard sawStartOfScan else { return nil }
                output.append(contentsOf: jpeg[markerStart..<cursor])
                guard cursor == jpeg.count else { return nil }
                return output
            }
            guard marker != 0x00,
                  marker != 0xD8,
                  !(0xD0...0xD7).contains(marker)
            else { return nil }

            if marker == 0x01 {
                output.append(contentsOf: jpeg[markerStart..<cursor])
                continue
            }

            guard cursor <= jpeg.count - 2 else { return nil }

            let segmentLength = (Int(jpeg[cursor]) << 8) | Int(jpeg[cursor + 1])
            guard segmentLength >= 2,
                  segmentLength <= jpeg.count - cursor
            else { return nil }
            let segmentEnd = cursor + segmentLength

            if !(0xE0...0xEF).contains(marker), marker != 0xFE {
                output.append(contentsOf: jpeg[markerStart..<segmentEnd])
            }
            cursor = segmentEnd
            if marker == 0xDA {
                sawStartOfScan = true
                isReadingEntropyData = true
            }
        }
        return nil
    }
}
