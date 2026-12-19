import BankFileCore
import CommonCrypto
import Foundation
import zlib

/// Test-only helper that constructs minimal valid `.xlsx` ZIP archives and wraps them in
/// MS-OFFCRYPTO Agile (v4.4) or Standard (v4.2) OLE2/CFB encrypted containers entirely in memory.
enum SyntheticWorkbookFactory {
    // MARK: - Minimal XLSX ZIP Builder

    static func makePlainXLSX(sheetName: String = "거래내역", rows: [[String]]) -> Data {
        var sharedStrings: [String] = []
        var ssIndex: [String: Int] = [:]

        func intern(_ s: String) -> Int {
            if let existing = ssIndex[s] { return existing }
            let idx = sharedStrings.count
            sharedStrings.append(s)
            ssIndex[s] = idx
            return idx
        }

        var sheetXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetData>
        """

        for (rIdx, row) in rows.enumerated() {
            let rowNum = rIdx + 1
            sheetXML += "<row r=\"\(rowNum)\">"
            for (cIdx, val) in row.enumerated() where !val.isEmpty {
                let ref = "\(colLetter(cIdx))\(rowNum)"
                if let intVal = Int64(val), !val.hasPrefix("0") || val == "0" {
                    sheetXML += "<c r=\"\(ref)\"><v>\(intVal)</v></c>"
                } else {
                    let sIdx = intern(val)
                    sheetXML += "<c r=\"\(ref)\" t=\"s\"><v>\(sIdx)</v></c>"
                }
            }
            sheetXML += "</row>"
        }
        sheetXML += "</sheetData></worksheet>"

        var sstXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(sharedStrings.count)" uniqueCount="\(sharedStrings.count)">
        """
        for s in sharedStrings {
            sstXML += "<si><t>\(xmlEscape(s))</t></si>"
        }
        sstXML += "</sst>"

        let workbookXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets>
            <sheet name="\(xmlEscape(sheetName))" sheetId="1" r:id="rId1"/>
          </sheets>
        </workbook>
        """

        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        </Relationships>
        """

        return makeZip(entries: [
            ("xl/workbook.xml", Data(workbookXML.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(relsXML.utf8)),
            ("xl/sharedStrings.xml", Data(sstXML.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheetXML.utf8)),
        ])
    }

    // MARK: - MS-OFFCRYPTO Standard (v4.2, AES-128-ECB + SHA-1)

    static func encryptStandard(zipData: Data, password: String) -> Data {
        let salt = Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
                         0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x01])
        let pwBytes = utf16LE(password)
        var h = sha1(salt + pwBytes)
        var iterBuf = Data(count: 4 + h.count)
        for i: UInt32 in 0..<50_000 {
            var le = i.littleEndian
            withUnsafeBytes(of: &le) { iterBuf.replaceSubrange(0..<4, with: $0) }
            iterBuf.replaceSubrange(4..<(4 + h.count), with: h)
            h = sha1(iterBuf)
        }
        var zero: UInt32 = 0
        var finalIn = h
        withUnsafeBytes(of: &zero) { finalIn.append(contentsOf: $0) }
        let hFinal = sha1(finalIn)

        var buf1 = Data(repeating: 0x36, count: 64)
        var buf2 = Data(repeating: 0x5C, count: 64)
        for i in 0..<hFinal.count {
            buf1[i] ^= hFinal[i]
            buf2[i] ^= hFinal[i]
        }
        let x3 = sha1(buf1) + sha1(buf2)
        let key = Data(x3.prefix(16))

        let verifier = Data([0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6, 0x07, 0x18,
                             0x29, 0x3A, 0x4B, 0x5C, 0x6D, 0x7E, 0x8F, 0x90])
        let verifierHash = sha1(verifier)
        var verifierHashPadded = verifierHash
        verifierHashPadded.append(Data(repeating: 0, count: 32 - verifierHash.count))

        let encVerifier = aesECBEncrypt(verifier, key: key)
        let encVerifierHash = aesECBEncrypt(verifierHashPadded, key: key)

        // Build EncryptionInfo stream (v4.2)
        var encInfo = Data()
        appendUInt16LE(&encInfo, 4) // major
        appendUInt16LE(&encInfo, 2) // minor
        appendUInt32LE(&encInfo, 0x24) // flags (fCryptoAPI | fAES)

        var header = Data()
        appendUInt32LE(&header, 0x24) // flags
        appendUInt32LE(&header, 0)    // sizeExtra
        appendUInt32LE(&header, 0x660E) // AES-128
        appendUInt32LE(&header, 0x8004) // SHA-1
        appendUInt32LE(&header, 128)  // keyBits
        appendUInt32LE(&header, 0x18) // providerType
        appendUInt32LE(&header, 0)    // reserved1
        appendUInt32LE(&header, 0)    // reserved2
        header.append(utf16LE("Microsoft Enhanced RSA and AES Cryptographic Provider\0"))

        appendUInt32LE(&encInfo, UInt32(header.count))
        encInfo.append(header)
        appendUInt32LE(&encInfo, 16) // saltSize
        encInfo.append(salt)
        encInfo.append(encVerifier)
        appendUInt32LE(&encInfo, 20) // verifierHashSize (SHA-1)
        encInfo.append(encVerifierHash)

        // Build EncryptedPackage
        var paddedZip = zipData
        let rem = paddedZip.count % 16
        if rem != 0 {
            paddedZip.append(Data(repeating: 0, count: 16 - rem))
        }
        var encPkg = Data()
        appendUInt64LE(&encPkg, UInt64(zipData.count))
        encPkg.append(aesECBEncrypt(paddedZip, key: key))

        return makeCFB(streams: [
            ("EncryptionInfo", encInfo),
            ("EncryptedPackage", encPkg),
        ])
    }

    // MARK: - MS-OFFCRYPTO Agile (v4.4, AES-128-CBC + SHA-1, spinCount=1000 for fast tests)

    static func encryptAgile(zipData: Data, password: String, spinCount: Int = 1_000) -> Data {
        let kdSalt = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80,
                           0x90, 0xA0, 0xB0, 0xC0, 0xD0, 0xE0, 0xF0, 0x05])
        let ekSalt = Data([0x05, 0x15, 0x25, 0x35, 0x45, 0x55, 0x65, 0x75,
                           0x85, 0x95, 0xA5, 0xB5, 0xC5, 0xD5, 0xE5, 0xF5])
        let secretKey = Data([0x2A, 0x3B, 0x4C, 0x5D, 0x6E, 0x7F, 0x80, 0x91,
                              0xA2, 0xB3, 0xC4, 0xD5, 0xE6, 0xF7, 0x08, 0x19])

        var h = sha1(ekSalt + utf16LE(password))
        var iterBuf = Data(count: 4 + h.count)
        for i in 0..<spinCount {
            var le = UInt32(i).littleEndian
            withUnsafeBytes(of: &le) { iterBuf.replaceSubrange(0..<4, with: $0) }
            iterBuf.replaceSubrange(4..<(4 + h.count), with: h)
            h = sha1(iterBuf)
        }

        func deriveKey(_ blockKey: [UInt8]) -> Data {
            var combined = h
            combined.append(contentsOf: blockKey)
            return Data(sha1(combined).prefix(16))
        }

        let kVerIn = deriveKey([0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79])
        let kVerVal = deriveKey([0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E])
        let kEncKey = deriveKey([0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6])

        let verInput = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
                             0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10])
        var verHash = sha1(verInput)
        verHash.append(Data(repeating: 0, count: 32 - verHash.count))

        let encVerIn = aesCBCEncrypt(verInput, key: kVerIn, iv: ekSalt)
        let encVerVal = aesCBCEncrypt(verHash, key: kVerVal, iv: ekSalt)
        let encKeyVal = aesCBCEncrypt(secretKey, key: kEncKey, iv: ekSalt)

        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <encryption xmlns="http://schemas.microsoft.com/office/2006/encryption" xmlns:p="http://schemas.microsoft.com/office/2006/keyEncryptor/password">
          <keyData saltSize="16" blockSize="16" keyBits="128" hashSize="20" cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" hashAlgorithm="SHA1" saltValue="\(kdSalt.base64EncodedString())"/>
          <keyEncryptors>
            <keyEncryptor uri="http://schemas.microsoft.com/office/2006/keyEncryptor/password">
              <p:encryptedKey spinCount="\(spinCount)" saltSize="16" blockSize="16" keyBits="128" hashSize="20" cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" hashAlgorithm="SHA1" saltValue="\(ekSalt.base64EncodedString())" encryptedVerifierHashInput="\(encVerIn.base64EncodedString())" encryptedVerifierHashValue="\(encVerVal.base64EncodedString())" encryptedKeyValue="\(encKeyVal.base64EncodedString())"/>
            </keyEncryptor>
          </keyEncryptors>
        </encryption>
        """

        var encInfo = Data()
        appendUInt16LE(&encInfo, 4)
        appendUInt16LE(&encInfo, 4)
        appendUInt32LE(&encInfo, 0x40)
        encInfo.append(Data(xml.utf8))

        // Encrypt package in 4096-byte segments
        var encPkg = Data()
        appendUInt64LE(&encPkg, UInt64(zipData.count))
        var offset = 0
        var segIdx: UInt32 = 0
        while offset < zipData.count {
            let end = min(offset + 4096, zipData.count)
            var chunk = zipData.subdata(in: offset..<end)
            let rem = chunk.count % 16
            if rem != 0 {
                chunk.append(Data(repeating: 0, count: 16 - rem))
            }
            var ivIn = kdSalt
            var leSeg = segIdx.littleEndian
            withUnsafeBytes(of: &leSeg) { ivIn.append(contentsOf: $0) }
            let segIV = Data(sha1(ivIn).prefix(16))
            encPkg.append(aesCBCEncrypt(chunk, key: secretKey, iv: segIV))
            offset = end
            segIdx += 1
        }

        return makeCFB(streams: [
            ("EncryptionInfo", encInfo),
            ("EncryptedPackage", encPkg),
        ])
    }

    static func makeLegacyBIFFCFB() -> Data {
        makeCFB(streams: [("Workbook", Data(repeating: 0x09, count: 64))])
    }

    // MARK: - Minimal CFB v3 (512B sector) Writer

    private static func makeCFB(streams: [(String, Data)]) -> Data {
        let sectorSize = 512
        let miniSectorSize = 64
        let cutoff = 4096

        // Separate mini-streams (< 4096) and regular streams (>= 4096)
        var miniStreamData = Data()
        var miniFat: [UInt32] = []
        var fat: [UInt32] = []
        var regularSectors: [Data] = []

        func allocRegular(_ data: Data) -> UInt32 {
            if data.isEmpty { return 0xFFFF_FFFE }
            let start = UInt32(regularSectors.count)
            let numSects = (data.count + sectorSize - 1) / sectorSize
            for i in 0..<numSects {
                let s = i * sectorSize
                let e = min(s + sectorSize, data.count)
                var sector = data.subdata(in: s..<e)
                if sector.count < sectorSize {
                    sector.append(Data(repeating: 0, count: sectorSize - sector.count))
                }
                regularSectors.append(sector)
                let curIdx = Int(start) + i
                while fat.count <= curIdx { fat.append(0xFFFF_FFFF) }
                fat[curIdx] = (i == numSects - 1) ? 0xFFFF_FFFE : UInt32(curIdx + 1)
            }
            return start
        }

        func allocMini(_ data: Data) -> UInt32 {
            if data.isEmpty { return 0xFFFF_FFFE }
            let start = UInt32(miniFat.count)
            let numMini = (data.count + miniSectorSize - 1) / miniSectorSize
            for i in 0..<numMini {
                let s = i * miniSectorSize
                let e = min(s + miniSectorSize, data.count)
                var chunk = data.subdata(in: s..<e)
                if chunk.count < miniSectorSize {
                    chunk.append(Data(repeating: 0, count: miniSectorSize - chunk.count))
                }
                miniStreamData.append(chunk)
                let curIdx = Int(start) + i
                while miniFat.count <= curIdx { miniFat.append(0xFFFF_FFFF) }
                miniFat[curIdx] = (i == numMini - 1) ? 0xFFFF_FFFE : UInt32(curIdx + 1)
            }
            return start
        }

        struct DirMeta {
            let name: String
            let type: UInt8
            let start: UInt32
            let size: UInt32
        }

        var streamMetas: [DirMeta] = []
        for (name, bytes) in streams {
            if bytes.count < cutoff {
                let st = allocMini(bytes)
                streamMetas.append(DirMeta(name: name, type: 2, start: st, size: UInt32(bytes.count)))
            } else {
                let st = allocRegular(bytes)
                streamMetas.append(DirMeta(name: name, type: 2, start: st, size: UInt32(bytes.count)))
            }
        }

        let rootMiniStart = miniStreamData.isEmpty ? 0xFFFF_FFFE : allocRegular(miniStreamData)

        var miniFatBytes = Data()
        for entry in miniFat { appendUInt32LE(&miniFatBytes, entry) }
        let miniFatStart = miniFatBytes.isEmpty ? 0xFFFF_FFFE : allocRegular(miniFatBytes)
        let numMiniFatSectors = miniFatBytes.isEmpty ? 0 : (miniFatBytes.count + sectorSize - 1) / sectorSize

        // Build Directory sector
        var dirData = Data()
        let rootEntry = DirMeta(name: "Root Entry", type: 5, start: rootMiniStart, size: UInt32(miniStreamData.count))
        for meta in [rootEntry] + streamMetas {
            var entry = Data(repeating: 0, count: 128)
            let nameBytes = utf16LE(meta.name + "\0")
            entry.replaceSubrange(0..<min(nameBytes.count, 64), with: nameBytes.prefix(64))
            writeUInt16LE(&entry, UInt16(nameBytes.count), at: 64)
            entry[66] = meta.type
            entry[67] = 1 // black
            writeUInt32LE(&entry, 0xFFFF_FFFF, at: 68)
            writeUInt32LE(&entry, 0xFFFF_FFFF, at: 72)
            writeUInt32LE(&entry, meta.type == 5 ? 1 : 0xFFFF_FFFF, at: 76)
            writeUInt32LE(&entry, meta.start, at: 116)
            writeUInt32LE(&entry, meta.size, at: 120)
            dirData.append(entry)
        }
        let dirStart = allocRegular(dirData)

        // Now allocate FAT sectors themselves
        let entriesPerFat = sectorSize / 4
        var numFatSectors = 1
        while (regularSectors.count + numFatSectors) > numFatSectors * entriesPerFat {
            numFatSectors += 1
        }
        var fatSectorIndices: [UInt32] = []
        for _ in 0..<numFatSectors {
            let idx = UInt32(regularSectors.count)
            fatSectorIndices.append(idx)
            regularSectors.append(Data(repeating: 0, count: sectorSize))
            while fat.count <= Int(idx) { fat.append(0xFFFF_FFFF) }
            fat[Int(idx)] = 0xFFFF_FFFD // FATSECT
        }
        while fat.count < numFatSectors * entriesPerFat {
            fat.append(0xFFFF_FFFF)
        }
        for (i, sectIdx) in fatSectorIndices.enumerated() {
            var sData = Data()
            sData.reserveCapacity(sectorSize)
            for j in 0..<entriesPerFat {
                appendUInt32LE(&sData, fat[i * entriesPerFat + j])
            }
            regularSectors[Int(sectIdx)] = sData
        }

        // Build 512-byte CFB header
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<8, with: CFBReader.signature)
        writeUInt16LE(&header, 0x003E, at: 24) // minor
        writeUInt16LE(&header, 0x0003, at: 26) // major v3
        writeUInt16LE(&header, 0xFFFE, at: 28) // byte order
        writeUInt16LE(&header, 9, at: 30)      // 512B sector
        writeUInt16LE(&header, 6, at: 32)      // 64B mini sector
        writeUInt32LE(&header, UInt32(numFatSectors), at: 44)
        writeUInt32LE(&header, dirStart, at: 48)
        writeUInt32LE(&header, UInt32(cutoff), at: 56)
        writeUInt32LE(&header, miniFatStart, at: 60)
        writeUInt32LE(&header, UInt32(numMiniFatSectors), at: 64)
        writeUInt32LE(&header, 0xFFFF_FFFE, at: 68) // no DIFAT chain
        writeUInt32LE(&header, 0, at: 72)
        for i in 0..<109 {
            let val: UInt32 = i < fatSectorIndices.count ? fatSectorIndices[i] : 0xFFFF_FFFF
            writeUInt32LE(&header, val, at: 76 + i * 4)
        }

        var out = header
        for sect in regularSectors {
            out.append(sect)
        }
        return out
    }

    // MARK: - Minimal Stored/Deflate ZIP Writer

    private static func makeZip(entries: [(String, Data)]) -> Data {
        var out = Data()
        var centralDir = Data()

        for (name, content) in entries {
            let nameBytes = Data(name.utf8)
            let crc = content.withUnsafeBytes { ptr -> UInt32 in
                guard let base = ptr.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                return UInt32(zlib.crc32(0, base, uInt(content.count)))
            }
            let compressed = deflateRaw(content)
            let localOffset = UInt32(out.count)

            // Local file header
            appendUInt32LE(&out, 0x0403_4B50)
            appendUInt16LE(&out, 20)
            appendUInt16LE(&out, 0)
            appendUInt16LE(&out, 8) // Deflate
            appendUInt16LE(&out, 0)
            appendUInt16LE(&out, 0)
            appendUInt32LE(&out, crc)
            appendUInt32LE(&out, UInt32(compressed.count))
            appendUInt32LE(&out, UInt32(content.count))
            appendUInt16LE(&out, UInt16(nameBytes.count))
            appendUInt16LE(&out, 0)
            out.append(nameBytes)
            out.append(compressed)

            // Central directory header
            appendUInt32LE(&centralDir, 0x0201_4B50)
            appendUInt16LE(&centralDir, 20)
            appendUInt16LE(&centralDir, 20)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 8)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt32LE(&centralDir, crc)
            appendUInt32LE(&centralDir, UInt32(compressed.count))
            appendUInt32LE(&centralDir, UInt32(content.count))
            appendUInt16LE(&centralDir, UInt16(nameBytes.count))
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt32LE(&centralDir, 0)
            appendUInt32LE(&centralDir, localOffset)
            centralDir.append(nameBytes)
        }

        let cdOffset = UInt32(out.count)
        out.append(centralDir)

        // EOCD
        appendUInt32LE(&out, 0x0605_4B50)
        appendUInt16LE(&out, 0)
        appendUInt16LE(&out, 0)
        appendUInt16LE(&out, UInt16(entries.count))
        appendUInt16LE(&out, UInt16(entries.count))
        appendUInt32LE(&out, UInt32(centralDir.count))
        appendUInt32LE(&out, cdOffset)
        appendUInt16LE(&out, 0)
        return out
    }

    private static func deflateRaw(_ input: Data) -> Data {
        var stream = z_stream()
        _ = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        defer { deflateEnd(&stream) }

        var out = Data()
        var buf = [UInt8](repeating: 0, count: 16_384)
        input.withUnsafeBytes { rawIn in
            if let base = rawIn.bindMemory(to: Bytef.self).baseAddress {
                stream.next_in = UnsafeMutablePointer(mutating: base)
            }
            stream.avail_in = uInt(input.count)
            repeat {
                buf.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(16_384)
                    _ = zlib.deflate(&stream, Z_FINISH)
                }
                let produced = 16_384 - Int(stream.avail_out)
                if produced > 0 { out.append(buf, count: produced) }
            } while stream.avail_out == 0
        }
        return out
    }

    // MARK: - Crypto & Encoding Helpers

    private static func sha1(_ data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &out) }
        return Data(out)
    }

    private static func aesECBEncrypt(_ input: Data, key: Data) -> Data {
        aesEncrypt(input, key: key, iv: nil, options: CCOptions(kCCOptionECBMode))
    }

    private static func aesCBCEncrypt(_ input: Data, key: Data, iv: Data) -> Data {
        aesEncrypt(input, key: key, iv: iv, options: 0)
    }

    private static func aesEncrypt(_ input: Data, key: Data, iv: Data?, options: CCOptions) -> Data {
        let outCap = input.count + kCCBlockSizeAES128
        var out = Data(count: outCap)
        var outLen: size_t = 0
        _ = out.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    if let iv {
                        return iv.withUnsafeBytes { ivPtr in
                            CCCrypt(
                                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), options,
                                keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                inPtr.baseAddress, input.count, outPtr.baseAddress, outCap, &outLen
                            )
                        }
                    } else {
                        return CCCrypt(
                            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), options,
                            keyPtr.baseAddress, key.count, nil,
                            inPtr.baseAddress, input.count, outPtr.baseAddress, outCap, &outLen
                        )
                    }
                }
            }
        }
        out.count = outLen
        return out
    }

    private static func utf16LE(_ s: String) -> Data {
        var d = Data()
        for u in s.utf16 {
            d.append(UInt8(u & 0xFF))
            d.append(UInt8((u >> 8) & 0xFF))
        }
        return d
    }

    private static func colLetter(_ index: Int) -> String {
        var n = index + 1
        var s = ""
        while n > 0 {
            let rem = (n - 1) % 26
            s = String(UnicodeScalar(65 + rem)!) + s
            n = (n - 1) / 26
        }
        return s
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func appendUInt16LE(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ d: inout Data, _ v: UInt32) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF))
        d.append(UInt8((v >> 24) & 0xFF))
    }

    private static func appendUInt64LE(_ d: inout Data, _ v: UInt64) {
        appendUInt32LE(&d, UInt32(v & 0xFFFF_FFFF))
        appendUInt32LE(&d, UInt32((v >> 32) & 0xFFFF_FFFF))
    }

    private static func writeUInt16LE(_ d: inout Data, _ v: UInt16, at off: Int) {
        d[off] = UInt8(v & 0xFF)
        d[off + 1] = UInt8((v >> 8) & 0xFF)
    }

    private static func writeUInt32LE(_ d: inout Data, _ v: UInt32, at off: Int) {
        d[off] = UInt8(v & 0xFF)
        d[off + 1] = UInt8((v >> 8) & 0xFF)
        d[off + 2] = UInt8((v >> 16) & 0xFF)
        d[off + 3] = UInt8((v >> 24) & 0xFF)
    }
}
