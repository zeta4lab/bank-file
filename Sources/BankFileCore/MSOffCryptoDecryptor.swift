import CommonCrypto
import Foundation

/// Decrypts MS-OFFCRYPTO encrypted OOXML (.xlsx) files in pure Swift using CommonCrypto.
/// Supports both Agile Encryption (v4.4, e.g. KakaoBank) and Standard Encryption (v2.2/3.2/4.2, e.g. TossBank),
/// as well as pass-through for unencrypted ZIP/OOXML files.
public enum MSOffCryptoDecryptor {
    private static let zipSignature: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let agileSegmentLength = 4096

    private static let agileVerifierHashInputBlockKey: [UInt8] = [0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79]
    private static let agileVerifierHashValueBlockKey: [UInt8] = [0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E]
    private static let agileEncryptedKeyValueBlockKey: [UInt8] = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6]

    public struct DecryptResult: Sendable {
        public var plaintextZip: Data
        public let encryption: EncryptionMetadata

        public init(plaintextZip: Data, encryption: EncryptionMetadata) {
            self.plaintextZip = plaintextZip
            self.encryption = encryption
        }
    }

    public static func isZip(_ data: Data) -> Bool {
        guard data.count >= zipSignature.count else { return false }
        for i in 0..<zipSignature.count {
            if data[data.startIndex + i] != zipSignature[i] { return false }
        }
        return true
    }

    /// Inspects encryption metadata without requiring a password.
    public static func inspect(_ data: Data) throws -> EncryptionMetadata {
        if isZip(data) {
            return .unencrypted
        }
        guard CFBReader.isCFB(data) else {
            throw BankFileError.corruptFile("XLSX(ZIP) 또는 OLE2 암호화 형식이 아닙니다.")
        }
        let cfb = try CFBReader(data: data)
        guard let encInfo = try cfb.readStream(named: "EncryptionInfo") else {
            if cfb.hasStreamCaseInsensitive(named: "Workbook") || cfb.hasStreamCaseInsensitive(named: "Book") {
                throw BankFileError.legacyXlsUnsupported
            }
            throw BankFileError.corruptFile("EncryptionInfo 스트림이 없습니다.")
        }
        return try parseMetadata(from: encInfo)
    }

    /// Decrypts `data` if encrypted, or passes through if already a plaintext ZIP/XLSX.
    public static func decrypt(_ data: Data, password: String?) throws -> DecryptResult {
        if isZip(data) {
            return DecryptResult(plaintextZip: data, encryption: .unencrypted)
        }
        guard CFBReader.isCFB(data) else {
            throw BankFileError.corruptFile("XLSX(ZIP) 또는 OLE2 암호화 형식이 아닙니다.")
        }

        let cfb = try CFBReader(data: data)
        guard let encInfo = try cfb.readStream(named: "EncryptionInfo") else {
            if cfb.hasStreamCaseInsensitive(named: "Workbook") || cfb.hasStreamCaseInsensitive(named: "Book") {
                throw BankFileError.legacyXlsUnsupported
            }
            throw BankFileError.corruptFile("EncryptionInfo 스트림이 없습니다.")
        }
        guard let encPackage = try cfb.readStream(named: "EncryptedPackage") else {
            throw BankFileError.corruptFile("EncryptedPackage 스트림이 없습니다.")
        }

        let metadata = try parseMetadata(from: encInfo)
        guard let password, !password.isEmpty else {
            throw BankFileError.passwordRequired
        }

        let plaintext: Data
        switch metadata.scheme {
        case .agile:
            plaintext = try decryptAgile(encInfo: encInfo, encPackage: encPackage, password: password)
        case .standard:
            plaintext = try decryptStandard(encInfo: encInfo, encPackage: encPackage, password: password)
        case .none:
            throw BankFileError.unsupportedEncryption("알 수 없는 암호화 스키마")
        }

        guard plaintext.count <= AppMetadata.maxFileBytes else {
            throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
        }
        guard isZip(plaintext) else {
            throw BankFileError.corruptFile("복호화된 결과가 유효한 XLSX(ZIP) 파일이 아닙니다.")
        }
        return DecryptResult(plaintextZip: plaintext, encryption: metadata)
    }

    // MARK: - Metadata Parsing

    private static func parseMetadata(from encInfo: Data) throws -> EncryptionMetadata {
        guard encInfo.count >= 8 else {
            throw BankFileError.corruptFile("EncryptionInfo 헤더가 너무 짧습니다.")
        }
        let major = readUInt16LE(encInfo, at: 0)
        let minor = readUInt16LE(encInfo, at: 2)

        if major == 4 && minor == 4 {
            let xmlData = encInfo.subdata(in: 8..<encInfo.count)
            let info = try AgileInfoParser.parse(xmlData: xmlData)
            return EncryptionMetadata(
                isEncrypted: true,
                scheme: .agile,
                majorVersion: major,
                minorVersion: minor,
                cipherAlgorithm: info.keyDataCipherAlgorithm,
                cipherChaining: info.keyDataCipherChaining,
                hashAlgorithm: info.keyDataHashAlgorithm,
                keyBits: info.keyDataKeyBits,
                spinCount: info.spinCount
            )
        } else if (major == 2 || major == 3 || major == 4) && minor == 2 {
            let std = try parseStandardHeader(encInfo: encInfo)
            return EncryptionMetadata(
                isEncrypted: true,
                scheme: .standard,
                majorVersion: major,
                minorVersion: minor,
                cipherAlgorithm: std.cipherName,
                cipherChaining: "ChainingModeECB",
                hashAlgorithm: std.hashName,
                keyBits: Int(std.keyBits),
                spinCount: 50_000
            )
        } else {
            throw BankFileError.unsupportedEncryption("EncryptionInfo v\(major).\(minor)")
        }
    }

    // MARK: - Standard Encryption (v2.2 / v3.2 / v4.2)

    private struct StandardHeader {
        let algID: UInt32
        let algIDHash: UInt32
        let keyBits: UInt32
        let salt: Data
        let encryptedVerifier: Data
        let verifierHashSize: Int
        let encryptedVerifierHash: Data

        var cipherName: String {
            switch algID {
            case 0x660E, 0x660F, 0x6610: return "AES"
            default: return String(format: "0x%04X", algID)
            }
        }

        var hashName: String {
            switch algIDHash {
            case 0x8004, 0x0000: return "SHA1"
            default: return String(format: "0x%04X", algIDHash)
            }
        }
    }

    private static func parseStandardHeader(encInfo: Data) throws -> StandardHeader {
        guard encInfo.count >= 12 else {
            throw BankFileError.corruptFile("Standard EncryptionInfo 헤더가 손상되었습니다.")
        }
        let headerSize = Int(readUInt32LE(encInfo, at: 8))
        guard headerSize >= 32, 12 + headerSize <= encInfo.count else {
            throw BankFileError.corruptFile("Standard EncryptionHeader 크기 오류")
        }

        // EncryptionHeader layout starting at byte 12:
        // +0 flags (4), +4 sizeExtra (4), +8 algID (4), +12 algIDHash (4), +16 keySize (4), +20 providerType (4), +24 reserved1 (4), +28 reserved2 (4), +32 cspName (UTF-16LE NUL)
        let algID = readUInt32LE(encInfo, at: 12 + 8)
        let algIDHash = readUInt32LE(encInfo, at: 12 + 12)
        var keySize = readUInt32LE(encInfo, at: 12 + 16)
        if keySize == 0 {
            switch algID {
            case 0x660E: keySize = 128
            case 0x660F: keySize = 192
            case 0x6610: keySize = 256
            default: keySize = 128
            }
        }

        let verifierOffset = 12 + headerSize
        guard verifierOffset + 4 <= encInfo.count else {
            throw BankFileError.corruptFile("Standard EncryptionVerifier 누락")
        }
        let saltSize = Int(readUInt32LE(encInfo, at: verifierOffset))
        guard saltSize == 16, verifierOffset + 4 + saltSize + 16 + 4 + 32 <= encInfo.count else {
            throw BankFileError.corruptFile("Standard EncryptionVerifier 형식 오류")
        }

        let saltStart = verifierOffset + 4
        let salt = encInfo.subdata(in: saltStart..<(saltStart + saltSize))
        let evStart = saltStart + saltSize
        let encryptedVerifier = encInfo.subdata(in: evStart..<(evStart + 16))
        let vhsStart = evStart + 16
        let verifierHashSize = Int(readUInt32LE(encInfo, at: vhsStart))
        let evhStart = vhsStart + 4
        let encryptedVerifierHash = encInfo.subdata(in: evhStart..<(evhStart + 32))

        return StandardHeader(
            algID: algID,
            algIDHash: algIDHash,
            keyBits: keySize,
            salt: salt,
            encryptedVerifier: encryptedVerifier,
            verifierHashSize: verifierHashSize,
            encryptedVerifierHash: encryptedVerifierHash
        )
    }

    private static func decryptStandard(encInfo: Data, encPackage: Data, password: String) throws -> Data {
        let std = try parseStandardHeader(encInfo: encInfo)
        guard std.algID == 0x660E || std.algID == 0x660F || std.algID == 0x6610 else {
            throw BankFileError.unsupportedEncryption("Standard algID=\(std.cipherName)")
        }
        guard std.algIDHash == 0x8004 || std.algIDHash == 0x0000 else {
            throw BankFileError.unsupportedEncryption("Standard algIDHash=\(std.hashName)")
        }
        let keyLen = Int(std.keyBits) / 8
        guard keyLen == 16 || keyLen == 24 || keyLen == 32 else {
            throw BankFileError.unsupportedEncryption("Standard keyBits=\(std.keyBits)")
        }

        var passwordBytes = utf16LEBytes(password)
        defer { SecureBytes.zero(&passwordBytes) }

        // H_0 = SHA1(salt + passwordUTF16LE)
        var h = sha1(std.salt + Data(passwordBytes))
        // 50,000 iterations: H_n = SHA1(uint32LE(i) + H_{n-1})
        var iterBuf = Data(count: 4 + h.count)
        for i: UInt32 in 0..<50_000 {
            var le = i.littleEndian
            withUnsafeBytes(of: &le) { iterBuf.replaceSubrange(0..<4, with: $0) }
            iterBuf.replaceSubrange(4..<(4 + h.count), with: h)
            h = sha1(iterBuf)
        }
        // H_final = SHA1(H_49999 + uint32LE(0))
        var zeroBlock: UInt32 = 0
        var finalInput = h
        withUnsafeBytes(of: &zeroBlock) { finalInput.append(contentsOf: $0) }
        let hFinal = sha1(finalInput)

        // Derive AES key using X1/X2 (MS-OFFCRYPTO 2.3.4.7)
        var buf1 = Data(repeating: 0x36, count: 64)
        var buf2 = Data(repeating: 0x5C, count: 64)
        for i in 0..<min(hFinal.count, 64) {
            buf1[i] ^= hFinal[i]
            buf2[i] ^= hFinal[i]
        }
        let x1 = sha1(buf1)
        let x2 = sha1(buf2)
        var x3 = Data()
        x3.append(x1)
        x3.append(x2)
        var key = Data(x3.prefix(keyLen))
        defer { SecureBytes.zero(&key) }

        // Verify password
        let decryptedVerifier = try aesECBDecrypt(std.encryptedVerifier, key: key)
        let decryptedVerifierHash = try aesECBDecrypt(std.encryptedVerifierHash, key: key)
        let expectedHash = sha1(decryptedVerifier)
        guard std.verifierHashSize <= expectedHash.count,
              std.verifierHashSize <= decryptedVerifierHash.count,
              constantTimeEqual(
                  expectedHash.prefix(std.verifierHashSize),
                  decryptedVerifierHash.prefix(std.verifierHashSize)
              )
        else {
            throw BankFileError.wrongPassword
        }

        // Decrypt EncryptedPackage
        guard encPackage.count >= 8 else {
            throw BankFileError.corruptFile("EncryptedPackage가 너무 짧습니다.")
        }
        let unencryptedSize = readUInt64LE(encPackage, at: 0)
        guard unencryptedSize <= UInt64(AppMetadata.maxFileBytes) else {
            throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
        }
        let cipherPayload = encPackage.subdata(in: 8..<encPackage.count)
        guard cipherPayload.count >= Int(unencryptedSize), cipherPayload.count % 16 == 0 else {
            throw BankFileError.corruptFile("Standard EncryptedPackage 블록 정렬 오류")
        }
        let decrypted = try aesECBDecrypt(cipherPayload, key: key)
        return decrypted.prefix(Int(unencryptedSize))
    }

    // MARK: - Agile Encryption (v4.4)

    private struct AgileInfo {
        let keyDataSalt: Data
        let keyDataBlockSize: Int
        let keyDataKeyBits: Int
        let keyDataHashSize: Int
        let keyDataCipherAlgorithm: String
        let keyDataCipherChaining: String
        let keyDataHashAlgorithm: String

        let spinCount: Int
        let encKeySalt: Data
        let encKeyBlockSize: Int
        let encKeyKeyBits: Int
        let encKeyHashSize: Int
        let encKeyCipherAlgorithm: String
        let encKeyCipherChaining: String
        let encKeyHashAlgorithm: String
        let encryptedVerifierHashInput: Data
        let encryptedVerifierHashValue: Data
        let encryptedKeyValue: Data
    }

    private final class AgileInfoParser: NSObject, XMLParserDelegate {
        private var keyDataAttrs: [String: String]?
        private var encryptedKeyAttrs: [String: String]?

        static func parse(xmlData: Data) throws -> AgileInfo {
            let parser = XMLParser(data: xmlData)
            let delegate = AgileInfoParser()
            parser.delegate = delegate
            parser.shouldProcessNamespaces = false
            parser.shouldResolveExternalEntities = false
            guard parser.parse() else {
                throw BankFileError.corruptFile("Agile EncryptionInfo XML 파싱 실패")
            }
            guard let kd = delegate.keyDataAttrs, let ek = delegate.encryptedKeyAttrs else {
                throw BankFileError.corruptFile("Agile EncryptionInfo 필수 요소(keyData/encryptedKey) 누락")
            }

            func req(_ dict: [String: String], _ key: String) throws -> String {
                guard let v = dict[key], !v.isEmpty else {
                    throw BankFileError.corruptFile("Agile XML 속성 누락: \(key)")
                }
                return v
            }
            func reqInt(_ dict: [String: String], _ key: String) throws -> Int {
                guard let v = Int(try req(dict, key)) else {
                    throw BankFileError.corruptFile("Agile XML 정수 속성 오류: \(key)")
                }
                return v
            }
            func reqBase64(_ dict: [String: String], _ key: String) throws -> Data {
                guard let d = Data(base64Encoded: try req(dict, key)) else {
                    throw BankFileError.corruptFile("Agile XML Base64 속성 오류: \(key)")
                }
                return d
            }

            return AgileInfo(
                keyDataSalt: try reqBase64(kd, "saltValue"),
                keyDataBlockSize: try reqInt(kd, "blockSize"),
                keyDataKeyBits: try reqInt(kd, "keyBits"),
                keyDataHashSize: try reqInt(kd, "hashSize"),
                keyDataCipherAlgorithm: try req(kd, "cipherAlgorithm"),
                keyDataCipherChaining: try req(kd, "cipherChaining"),
                keyDataHashAlgorithm: try req(kd, "hashAlgorithm"),
                spinCount: try reqInt(ek, "spinCount"),
                encKeySalt: try reqBase64(ek, "saltValue"),
                encKeyBlockSize: try reqInt(ek, "blockSize"),
                encKeyKeyBits: try reqInt(ek, "keyBits"),
                encKeyHashSize: try reqInt(ek, "hashSize"),
                encKeyCipherAlgorithm: try req(ek, "cipherAlgorithm"),
                encKeyCipherChaining: try req(ek, "cipherChaining"),
                encKeyHashAlgorithm: try req(ek, "hashAlgorithm"),
                encryptedVerifierHashInput: try reqBase64(ek, "encryptedVerifierHashInput"),
                encryptedVerifierHashValue: try reqBase64(ek, "encryptedVerifierHashValue"),
                encryptedKeyValue: try reqBase64(ek, "encryptedKeyValue")
            )
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "keyData" && keyDataAttrs == nil {
                keyDataAttrs = attributeDict
            } else if local == "encryptedKey" && encryptedKeyAttrs == nil {
                encryptedKeyAttrs = attributeDict
            }
        }
    }

    private enum HashAlg {
        case sha1, sha256, sha384, sha512

        init(agileName: String) throws {
            switch agileName.uppercased() {
            case "SHA1", "SHA-1": self = .sha1
            case "SHA256", "SHA-256": self = .sha256
            case "SHA384", "SHA-384": self = .sha384
            case "SHA512", "SHA-512": self = .sha512
            default:
                throw BankFileError.unsupportedEncryption("Hash 알고리즘: \(agileName)")
            }
        }

        func digest(_ data: Data) -> Data {
            switch self {
            case .sha1:
                var out = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
                data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &out) }
                return Data(out)
            case .sha256:
                var out = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
                data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &out) }
                return Data(out)
            case .sha384:
                var out = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
                data.withUnsafeBytes { _ = CC_SHA384($0.baseAddress, CC_LONG(data.count), &out) }
                return Data(out)
            case .sha512:
                var out = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
                data.withUnsafeBytes { _ = CC_SHA512($0.baseAddress, CC_LONG(data.count), &out) }
                return Data(out)
            }
        }
    }

    private static func decryptAgile(encInfo: Data, encPackage: Data, password: String) throws -> Data {
        let xmlData = encInfo.subdata(in: 8..<encInfo.count)
        let info = try AgileInfoParser.parse(xmlData: xmlData)

        guard info.encKeyCipherAlgorithm.uppercased() == "AES",
              info.keyDataCipherAlgorithm.uppercased() == "AES"
        else {
            throw BankFileError.unsupportedEncryption("Agile 암호 알고리즘: \(info.keyDataCipherAlgorithm)")
        }
        guard info.encKeyCipherChaining == "ChainingModeCBC",
              info.keyDataCipherChaining == "ChainingModeCBC"
        else {
            throw BankFileError.unsupportedEncryption("Agile 체이닝 모드: \(info.keyDataCipherChaining)")
        }
        guard info.spinCount >= 0 && info.spinCount <= 10_000_000 else {
            throw BankFileError.unsupportedEncryption("비정상 spinCount: \(info.spinCount)")
        }

        let ekHash = try HashAlg(agileName: info.encKeyHashAlgorithm)
        let kdHash = try HashAlg(agileName: info.keyDataHashAlgorithm)

        var passwordBytes = utf16LEBytes(password)
        defer { SecureBytes.zero(&passwordBytes) }

        // Iterate password hash: H_0 = Hash(salt + passwordUTF16LE), H_n = Hash(uint32LE(i) + H_{n-1})
        var h = ekHash.digest(info.encKeySalt + Data(passwordBytes))
        var iterBuf = Data(count: 4 + h.count)
        for i in 0..<info.spinCount {
            var le = UInt32(i).littleEndian
            withUnsafeBytes(of: &le) { iterBuf.replaceSubrange(0..<4, with: $0) }
            iterBuf.replaceSubrange(4..<(4 + h.count), with: h)
            h = ekHash.digest(iterBuf)
        }
        defer { SecureBytes.zero(&h) }

        let ekKeyLen = info.encKeyKeyBits / 8
        let ekIV = fitLength(info.encKeySalt, length: info.encKeyBlockSize, padByte: 0x36)

        func deriveAgileKey(blockKey: [UInt8]) -> Data {
            var combined = Data()
            combined.reserveCapacity(h.count + blockKey.count)
            combined.append(h)
            combined.append(contentsOf: blockKey)
            return fitLength(ekHash.digest(combined), length: ekKeyLen, padByte: 0x36)
        }

        // Verify password
        var verifierInputKey = deriveAgileKey(blockKey: agileVerifierHashInputBlockKey)
        var verifierValueKey = deriveAgileKey(blockKey: agileVerifierHashValueBlockKey)
        defer {
            SecureBytes.zero(&verifierInputKey)
            SecureBytes.zero(&verifierValueKey)
        }

        let decryptedVerifierInput = try aesCBCDecrypt(
            info.encryptedVerifierHashInput,
            key: verifierInputKey,
            iv: ekIV
        )
        let decryptedVerifierHash = try aesCBCDecrypt(
            info.encryptedVerifierHashValue,
            key: verifierValueKey,
            iv: ekIV
        )
        let computedHash = ekHash.digest(decryptedVerifierInput)
        guard info.encKeyHashSize <= computedHash.count,
              info.encKeyHashSize <= decryptedVerifierHash.count,
              constantTimeEqual(
                  computedHash.prefix(info.encKeyHashSize),
                  decryptedVerifierHash.prefix(info.encKeyHashSize)
              )
        else {
            throw BankFileError.wrongPassword
        }

        // Decrypt document secret key
        var keyEncryptKey = deriveAgileKey(blockKey: agileEncryptedKeyValueBlockKey)
        defer { SecureBytes.zero(&keyEncryptKey) }
        var decryptedKeyFull = try aesCBCDecrypt(
            info.encryptedKeyValue,
            key: keyEncryptKey,
            iv: ekIV
        )
        defer { SecureBytes.zero(&decryptedKeyFull) }
        let kdKeyLen = info.keyDataKeyBits / 8
        guard decryptedKeyFull.count >= kdKeyLen else {
            throw BankFileError.corruptFile("Agile 비밀키 길이 오류")
        }
        var secretKey = Data(decryptedKeyFull.prefix(kdKeyLen))
        defer { SecureBytes.zero(&secretKey) }

        // Decrypt EncryptedPackage in 4096-byte segments
        guard encPackage.count >= 8 else {
            throw BankFileError.corruptFile("EncryptedPackage가 너무 짧습니다.")
        }
        let unencryptedSize = readUInt64LE(encPackage, at: 0)
        guard unencryptedSize <= UInt64(AppMetadata.maxFileBytes) else {
            throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
        }

        let totalSize = Int(unencryptedSize)
        var out = Data()
        out.reserveCapacity(totalSize)

        var offset = 8
        var segIndex: UInt32 = 0
        while offset < encPackage.count && out.count < totalSize {
            let chunkEnd = min(offset + agileSegmentLength, encPackage.count)
            let chunk = encPackage.subdata(in: offset..<chunkEnd)
            guard chunk.count % info.keyDataBlockSize == 0 else {
                throw BankFileError.corruptFile("Agile 세그먼트 블록 정렬 오류")
            }

            var ivInput = Data()
            ivInput.reserveCapacity(info.keyDataSalt.count + 4)
            ivInput.append(info.keyDataSalt)
            var leSeg = segIndex.littleEndian
            withUnsafeBytes(of: &leSeg) { ivInput.append(contentsOf: $0) }
            let segIV = fitLength(kdHash.digest(ivInput), length: info.keyDataBlockSize, padByte: 0x36)

            let decChunk = try aesCBCDecrypt(chunk, key: secretKey, iv: segIV)
            let needed = min(decChunk.count, totalSize - out.count)
            out.append(decChunk.prefix(needed))

            offset = chunkEnd
            segIndex &+= 1
        }

        guard out.count == totalSize else {
            throw BankFileError.corruptFile("Agile 복호화 크기가 일치하지 않습니다.")
        }
        return out
    }

    // MARK: - Crypto & Byte Helpers

    private static func fitLength(_ input: Data, length: Int, padByte: UInt8) -> Data {
        if input.count == length { return input }
        if input.count > length { return Data(input.prefix(length)) }
        var out = Data(input)
        out.append(contentsOf: repeatElement(padByte, count: length - input.count))
        return out
    }

    private static func utf16LEBytes(_ s: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(s.utf16.count * 2)
        for u in s.utf16 {
            bytes.append(UInt8(u & 0xFF))
            bytes.append(UInt8((u >> 8) & 0xFF))
        }
        return bytes
    }

    private static func sha1(_ data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &out) }
        return Data(out)
    }

    private static func aesECBDecrypt(_ ciphertext: Data, key: Data) throws -> Data {
        try aesCrypt(ciphertext, key: key, iv: nil, options: CCOptions(kCCOptionECBMode))
    }

    private static func aesCBCDecrypt(_ ciphertext: Data, key: Data, iv: Data) throws -> Data {
        try aesCrypt(ciphertext, key: key, iv: iv, options: 0)
    }

    private static func aesCrypt(
        _ input: Data,
        key: Data,
        iv: Data?,
        options: CCOptions
    ) throws -> Data {
        if input.isEmpty { return Data() }
        let outCapacity = input.count + kCCBlockSizeAES128
        var output = Data(count: outCapacity)
        var outLength: size_t = 0

        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    if let iv {
                        return iv.withUnsafeBytes { ivPtr in
                            CCCrypt(
                                CCOperation(kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                options,
                                keyPtr.baseAddress, key.count,
                                ivPtr.baseAddress,
                                inPtr.baseAddress, input.count,
                                outPtr.baseAddress, outCapacity,
                                &outLength
                            )
                        }
                    } else {
                        return CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            options,
                            keyPtr.baseAddress, key.count,
                            nil,
                            inPtr.baseAddress, input.count,
                            outPtr.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw BankFileError.corruptFile("AES 복호화 실패 (status=\(status))")
        }
        output.count = outLength
        return output
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) {
            diff |= (x ^ y)
        }
        return diff == 0
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }
}
