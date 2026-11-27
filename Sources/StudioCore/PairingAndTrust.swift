import Foundation
import CryptoKit
import Security

public enum PairingError: Error, LocalizedError, Equatable, Sendable {
    case untrustedPeer
    case invalidPINOrAuthenticationFailed
    case serverRejected(String)
    case malformedHandshakeFrame
    case connectionClosedDuringHandshake

    public var errorDescription: String? {
        switch self {
        case .untrustedPeer:
            return "Peer is not paired or trust was revoked."
        case .invalidPINOrAuthenticationFailed:
            return "Invalid 6-digit pairing PIN or cryptographic verification failed."
        case .serverRejected(let reason):
            return reason
        case .malformedHandshakeFrame:
            return "Malformed pairing handshake packet."
        case .connectionClosedDuringHandshake:
            return "Connection closed during pairing handshake."
        }
    }
}

public struct TrustedPeerRecord: Codable, Equatable, Sendable {
    public var peerDeviceID: String
    public var peerDisplayName: String
    public var sharedSecretData: Data
    public var pairedAt: Date

    public init(
        peerDeviceID: String,
        peerDisplayName: String,
        sharedSecretData: Data,
        pairedAt: Date = Date()
    ) {
        self.peerDeviceID = peerDeviceID
        self.peerDisplayName = peerDisplayName
        self.sharedSecretData = sharedSecretData
        self.pairedAt = pairedAt
    }
}

// MARK: - Pairing Trust Store (Keychain + Encrypted Local Vault Fallback)

public final class PairingTrustStore: @unchecked Sendable {
    private let lock = NSLock()
    private let vaultFileURL: URL
    private let vaultKeyFileURL: URL
    private let keychainServiceName: String
    private let enableSystemKeychain: Bool
    private var recordsByDeviceID: [String: TrustedPeerRecord] = [:]

    public init(
        directoryURL: URL? = nil,
        keychainServiceName: String = "com.pashamac.iphonestudio.trust",
        enableSystemKeychain: Bool = false
    ) {
        let dir = directoryURL ?? SetupStore.defaultApplicationSupportDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.vaultFileURL = dir.appendingPathComponent("pairing_trust_vault.bin", isDirectory: false)
        self.vaultKeyFileURL = dir.appendingPathComponent("pairing_vault_key.bin", isDirectory: false)
        self.keychainServiceName = keychainServiceName
        self.enableSystemKeychain = enableSystemKeychain
        self.recordsByDeviceID = loadVaultFromDisk()
    }

    public func isTrusted(deviceID: String) -> Bool {
        trustedPeer(forDeviceID: deviceID) != nil
    }

    public func trustedPeer(forDeviceID deviceID: String) -> TrustedPeerRecord? {
        lock.lock()
        defer { lock.unlock() }
        if let mem = recordsByDeviceID[deviceID] {
            return mem
        }
        if enableSystemKeychain, let kc = readFromKeychain(deviceID: deviceID) {
            recordsByDeviceID[deviceID] = kc
            return kc
        }
        return nil
    }

    public var allTrustedPeers: [TrustedPeerRecord] {
        lock.lock()
        defer { lock.unlock() }
        return recordsByDeviceID.values.sorted(by: { $0.pairedAt > $1.pairedAt })
    }

    public func saveTrustedPeer(_ record: TrustedPeerRecord) {
        lock.lock()
        recordsByDeviceID[record.peerDeviceID] = record
        persistVaultLocked()
        if enableSystemKeychain {
            saveToKeychain(record)
        }
        lock.unlock()
    }

    public func removeTrustedPeer(deviceID: String) {
        lock.lock()
        recordsByDeviceID.removeValue(forKey: deviceID)
        persistVaultLocked()
        if enableSystemKeychain {
            deleteFromKeychain(deviceID: deviceID)
        }
        lock.unlock()
    }

    public func resetAllPairings() {
        lock.lock()
        let allIDs = Array(recordsByDeviceID.keys)
        recordsByDeviceID.removeAll()
        persistVaultLocked()
        if enableSystemKeychain {
            for id in allIDs {
                deleteFromKeychain(deviceID: id)
            }
        }
        lock.unlock()
    }

    // MARK: Encrypted Vault Persistence

    private func loadOrCreateVaultSymmetricKey() -> SymmetricKey {
        if let keyData = try? Data(contentsOf: vaultKeyFileURL), keyData.count == 32 {
            return SymmetricKey(data: keyData)
        }
        let freshKey = SymmetricKey(size: .bits256)
        let raw = freshKey.withUnsafeBytes { Data($0) }
        try? raw.write(to: vaultKeyFileURL, options: [.atomic])
        return freshKey
    }

    private func loadVaultFromDisk() -> [String: TrustedPeerRecord] {
        guard let sealedBytes = try? Data(contentsOf: vaultFileURL) else {
            return [:]
        }
        let key = loadOrCreateVaultSymmetricKey()
        guard let box = try? AES.GCM.SealedBox(combined: sealedBytes),
              let plaintext = try? AES.GCM.open(box, using: key) else {
            return [:]
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let list = try? dec.decode([TrustedPeerRecord].self, from: plaintext) else {
            return [:]
        }
        var map: [String: TrustedPeerRecord] = [:]
        for item in list {
            map[item.peerDeviceID] = item
        }
        return map
    }

    private func persistVaultLocked() {
        let list = Array(recordsByDeviceID.values)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let plaintext = try? enc.encode(list) else { return }
        let key = loadOrCreateVaultSymmetricKey()
        if let sealed = try? AES.GCM.seal(plaintext, using: key),
           let combined = sealed.combined {
            try? combined.write(to: vaultFileURL, options: .atomic)
        }
    }

    // MARK: Optional Keychain Mirror

    private func saveToKeychain(_ record: TrustedPeerRecord) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let encoded = try? enc.encode(record) else { return }
        deleteFromKeychain(deviceID: record.peerDeviceID)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainServiceName,
            kSecAttrAccount as String: record.peerDeviceID,
            kSecValueData as String: encoded
        ]
        _ = SecItemAdd(query as CFDictionary, nil)
    }

    private func readFromKeychain(deviceID: String) -> TrustedPeerRecord? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainServiceName,
            kSecAttrAccount as String: deviceID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(TrustedPeerRecord.self, from: data)
    }

    private func deleteFromKeychain(deviceID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainServiceName,
            kSecAttrAccount as String: deviceID
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Pairing Handshake Messages & Session Key Derivation

public enum PairingHandshakeMode: String, Codable, Equatable, Sendable {
    case firstTimePIN
    case trustedReconnect
}

public struct PairingClientHello: Codable, Equatable, Sendable {
    public var clientDeviceID: String
    public var clientDisplayName: String
    public var mode: PairingHandshakeMode
    public var clientEphemeralPublicKey: Data
    public var clientNonce: Data

    public init(
        clientDeviceID: String,
        clientDisplayName: String,
        mode: PairingHandshakeMode,
        clientEphemeralPublicKey: Data,
        clientNonce: Data
    ) {
        self.clientDeviceID = clientDeviceID
        self.clientDisplayName = clientDisplayName
        self.mode = mode
        self.clientEphemeralPublicKey = clientEphemeralPublicKey
        self.clientNonce = clientNonce
    }
}

public struct PairingServerHello: Codable, Equatable, Sendable {
    public var serverDeviceID: String
    public var serverDisplayName: String
    public var canProceed: Bool
    public var rejectionReason: String?
    public var serverEphemeralPublicKey: Data
    public var serverNonce: Data

    public init(
        serverDeviceID: String,
        serverDisplayName: String,
        canProceed: Bool,
        rejectionReason: String? = nil,
        serverEphemeralPublicKey: Data,
        serverNonce: Data
    ) {
        self.serverDeviceID = serverDeviceID
        self.serverDisplayName = serverDisplayName
        self.canProceed = canProceed
        self.rejectionReason = rejectionReason
        self.serverEphemeralPublicKey = serverEphemeralPublicKey
        self.serverNonce = serverNonce
    }
}

public struct PairingClientConfirm: Codable, Equatable, Sendable {
    public var clientConfirmationTag: Data

    public init(clientConfirmationTag: Data) {
        self.clientConfirmationTag = clientConfirmationTag
    }
}

public struct PairingServerResult: Codable, Equatable, Sendable {
    public var accepted: Bool
    public var serverConfirmationTag: Data?
    public var errorReason: String?

    public init(
        accepted: Bool,
        serverConfirmationTag: Data? = nil,
        errorReason: String? = nil
    ) {
        self.accepted = accepted
        self.serverConfirmationTag = serverConfirmationTag
        self.errorReason = errorReason
    }
}

public struct DerivedPeerSessionKeys: Sendable {
    public let peerDeviceID: String
    public let peerDisplayName: String
    public let persistentPairingSecret: Data
    public let controlSessionKey: SymmetricKey
    public let lanvidSessionKey: SymmetricKey
    public let lanvidSaltBytes: Data

    public init(
        peerDeviceID: String,
        peerDisplayName: String,
        persistentPairingSecret: Data,
        controlSessionKey: SymmetricKey,
        lanvidSessionKey: SymmetricKey,
        lanvidSaltBytes: Data
    ) {
        self.peerDeviceID = peerDeviceID
        self.peerDisplayName = peerDisplayName
        self.persistentPairingSecret = persistentPairingSecret
        self.controlSessionKey = controlSessionKey
        self.lanvidSessionKey = lanvidSessionKey
        self.lanvidSaltBytes = lanvidSaltBytes
    }
}

public enum PairingCryptoHandshake {
    public static func generateSixDigitPIN() -> String {
        var randomUInt: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &randomUInt) { ptr in
            SecRandomCopyBytes(kSecRandomDefault, 4, ptr.baseAddress!)
        }
        let code = randomUInt % 1_000_000
        return String(format: "%06u", code)
    }

    public static func randomNonce(byteCount: Int = 16) -> Data {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes)
    }

    private struct InternalKeySchedule {
        let clientConfirmKey: SymmetricKey
        let serverConfirmKey: SymmetricKey
        let persistentPairingSecret: Data
        let controlSessionKey: SymmetricKey
        let lanvidSessionKey: SymmetricKey
        let lanvidSaltBytes: Data
        let transcriptHash: Data
    }

    private static func deriveSchedule(
        mode: PairingHandshakeMode,
        localPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        remotePublicKeyBytes: Data,
        clientDeviceID: String,
        serverDeviceID: String,
        clientPublicKeyBytes: Data,
        serverPublicKeyBytes: Data,
        clientNonce: Data,
        serverNonce: Data,
        authenticationSecret: Data
    ) throws -> InternalKeySchedule {
        let remotePubKey: Curve25519.KeyAgreement.PublicKey
        do {
            remotePubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remotePublicKeyBytes)
        } catch {
            throw PairingError.malformedHandshakeFrame
        }

        let sharedSecret = try localPrivateKey.sharedSecretFromKeyAgreement(with: remotePubKey)
        let dhBytes = sharedSecret.withUnsafeBytes { Data($0) }

        var transcript = Data("iPhoneStudio-Handshake-v1|".utf8)
        transcript.append(Data(mode.rawValue.utf8))
        transcript.append(0x7C)
        transcript.append(Data(clientDeviceID.utf8))
        transcript.append(0x7C)
        transcript.append(Data(serverDeviceID.utf8))
        transcript.append(clientPublicKeyBytes)
        transcript.append(serverPublicKeyBytes)
        transcript.append(clientNonce)
        transcript.append(serverNonce)

        let transcriptDigest = Data(SHA256.hash(data: transcript))

        var ikmBytes = Data()
        ikmBytes.append(dhBytes)
        ikmBytes.append(authenticationSecret)
        let ikm = SymmetricKey(data: ikmBytes)

        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: transcriptDigest,
            info: Data("iPhoneStudio-KeySchedule".utf8),
            outputByteCount: 176
        )
        let rawSchedule = derived.withUnsafeBytes { Data($0) }

        let clientConfirm = SymmetricKey(data: rawSchedule.subdata(in: 0..<32))
        let serverConfirm = SymmetricKey(data: rawSchedule.subdata(in: 32..<64))
        let newPersistentSecret: Data
        if mode == .trustedReconnect {
            // Preserve existing persistent pairing secret on reconnect
            newPersistentSecret = authenticationSecret
        } else {
            newPersistentSecret = rawSchedule.subdata(in: 64..<96)
        }
        let controlKey = SymmetricKey(data: rawSchedule.subdata(in: 96..<128))
        let lanvidKey = SymmetricKey(data: rawSchedule.subdata(in: 128..<160))
        let lanvidSalt = rawSchedule.subdata(in: 160..<176)

        return InternalKeySchedule(
            clientConfirmKey: clientConfirm,
            serverConfirmKey: serverConfirm,
            persistentPairingSecret: newPersistentSecret,
            controlSessionKey: controlKey,
            lanvidSessionKey: lanvidKey,
            lanvidSaltBytes: lanvidSalt,
            transcriptHash: transcriptDigest
        )
    }

    public static func computeClientHandshake(
        clientHello: PairingClientHello,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        serverHello: PairingServerHello,
        pinOrSharedSecret: Data
    ) throws -> (confirm: PairingClientConfirm, expectedServerTag: Data, sessionKeys: DerivedPeerSessionKeys) {
        guard serverHello.canProceed else {
            throw PairingError.serverRejected(serverHello.rejectionReason ?? "Server rejected handshake")
        }

        let schedule = try deriveSchedule(
            mode: clientHello.mode,
            localPrivateKey: clientPrivateKey,
            remotePublicKeyBytes: serverHello.serverEphemeralPublicKey,
            clientDeviceID: clientHello.clientDeviceID,
            serverDeviceID: serverHello.serverDeviceID,
            clientPublicKeyBytes: clientHello.clientEphemeralPublicKey,
            serverPublicKeyBytes: serverHello.serverEphemeralPublicKey,
            clientNonce: clientHello.clientNonce,
            serverNonce: serverHello.serverNonce,
            authenticationSecret: pinOrSharedSecret
        )

        let clientTag = Data(HMAC<SHA256>.authenticationCode(
            for: Data("CLIENT-CONFIRM|".utf8) + schedule.transcriptHash,
            using: schedule.clientConfirmKey
        ))
        let expectedServerTag = Data(HMAC<SHA256>.authenticationCode(
            for: Data("SERVER-CONFIRM|".utf8) + schedule.transcriptHash,
            using: schedule.serverConfirmKey
        ))

        let keys = DerivedPeerSessionKeys(
            peerDeviceID: serverHello.serverDeviceID,
            peerDisplayName: serverHello.serverDisplayName,
            persistentPairingSecret: schedule.persistentPairingSecret,
            controlSessionKey: schedule.controlSessionKey,
            lanvidSessionKey: schedule.lanvidSessionKey,
            lanvidSaltBytes: schedule.lanvidSaltBytes
        )
        return (PairingClientConfirm(clientConfirmationTag: clientTag), expectedServerTag, keys)
    }

    public static func verifyClientAndProduceServerResult(
        clientHello: PairingClientHello,
        serverHello: PairingServerHello,
        serverPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        clientConfirm: PairingClientConfirm,
        pinOrSharedSecret: Data
    ) throws -> (serverResult: PairingServerResult, sessionKeys: DerivedPeerSessionKeys) {
        let schedule = try deriveSchedule(
            mode: clientHello.mode,
            localPrivateKey: serverPrivateKey,
            remotePublicKeyBytes: clientHello.clientEphemeralPublicKey,
            clientDeviceID: clientHello.clientDeviceID,
            serverDeviceID: serverHello.serverDeviceID,
            clientPublicKeyBytes: clientHello.clientEphemeralPublicKey,
            serverPublicKeyBytes: serverHello.serverEphemeralPublicKey,
            clientNonce: clientHello.clientNonce,
            serverNonce: serverHello.serverNonce,
            authenticationSecret: pinOrSharedSecret
        )

        let expectedClientTag = Data(HMAC<SHA256>.authenticationCode(
            for: Data("CLIENT-CONFIRM|".utf8) + schedule.transcriptHash,
            using: schedule.clientConfirmKey
        ))

        guard Self.constantTimeEquals(clientConfirm.clientConfirmationTag, expectedClientTag) else {
            return (
                PairingServerResult(
                    accepted: false,
                    serverConfirmationTag: nil,
                    errorReason: PairingError.invalidPINOrAuthenticationFailed.localizedDescription
                ),
                DerivedPeerSessionKeys(
                    peerDeviceID: clientHello.clientDeviceID,
                    peerDisplayName: clientHello.clientDisplayName,
                    persistentPairingSecret: Data(),
                    controlSessionKey: SymmetricKey(size: .bits256),
                    lanvidSessionKey: SymmetricKey(size: .bits256),
                    lanvidSaltBytes: Data()
                )
            )
        }

        let serverTag = Data(HMAC<SHA256>.authenticationCode(
            for: Data("SERVER-CONFIRM|".utf8) + schedule.transcriptHash,
            using: schedule.serverConfirmKey
        ))

        let keys = DerivedPeerSessionKeys(
            peerDeviceID: clientHello.clientDeviceID,
            peerDisplayName: clientHello.clientDisplayName,
            persistentPairingSecret: schedule.persistentPairingSecret,
            controlSessionKey: schedule.controlSessionKey,
            lanvidSessionKey: schedule.lanvidSessionKey,
            lanvidSaltBytes: schedule.lanvidSaltBytes
        )
        return (PairingServerResult(accepted: true, serverConfirmationTag: serverTag, errorReason: nil), keys)
    }

    public static func pinAuthenticationMaterial(fromSixDigitPIN pin: String) -> Data {
        let normalized = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        return Data(("PIN-AUTH:" + normalized).utf8)
    }

    public static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= (a[i] ^ b[i])
        }
        return diff == 0
    }
}
