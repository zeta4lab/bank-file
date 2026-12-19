import Foundation
import zlib

/// Safe, zero-dependency ZIP archive reader built on system `zlib` with strict entry count
/// and expansion ratio/size guards against ZIP bombs.
public struct ZipReader: Sendable {
    private static let localHeaderSig: UInt32 = 0x0403_4B50
    private static let centralHeaderSig: UInt32 = 0x0201_4B50
    private static let eocdSig: UInt32 = 0x0605_4B50

    public struct EntryInfo: Sendable {
        public let name: String
        public let compressionMethod: UInt16
        public let compressedSize: UInt32
        public let uncompressedSize: UInt32
        public let localHeaderOffset: UInt32
        public let crc32: UInt32
    }

    private let data: Data
    private let entriesByName: [String: EntryInfo]
    public let entryNames: [String]

    public init(
        data: Data,
        maxEntries: Int = AppMetadata.maxZipEntries,
        maxTotalUncompressed: Int = AppMetadata.maxZipUncompressedBytes
    ) throws {
        guard data.count >= 22 else {
            throw BankFileError.unsafeArchive("ZIP 파일이 너무 짧습니다.")
        }
        self.data = data

        // Find EOCD scanning backward from end (up to 65535 + 22 bytes)
        let searchMin = max(0, data.count - 65_557)
        var eocdOffset: Int?
        var pos = data.count - 22
        while pos >= searchMin {
            if Self.readUInt32LE(data, at: pos) == Self.eocdSig {
                let commentLen = Int(Self.readUInt16LE(data, at: pos + 20))
                if pos + 22 + commentLen == data.count {
                    eocdOffset = pos
                    break
                }
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else {
            throw BankFileError.unsafeArchive("ZIP End of Central Directory를 찾을 수 없습니다.")
        }

        let entryCount = Int(Self.readUInt16LE(data, at: eocd + 10))
        let cdSize = Int(Self.readUInt32LE(data, at: eocd + 12))
        let cdOffset = Int(Self.readUInt32LE(data, at: eocd + 16))

        guard entryCount <= maxEntries else {
            throw BankFileError.unsafeArchive("ZIP 엔트리 수가 제한(\(maxEntries))을 초과합니다.")
        }
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= eocd else {
            throw BankFileError.unsafeArchive("ZIP Central Directory 범위 오류")
        }

        var map: [String: EntryInfo] = [:]
        var names: [String] = []
        names.reserveCapacity(entryCount)
        var declaredTotal: Int64 = 0

        var cursor = cdOffset
        for _ in 0..<entryCount {
            guard cursor + 46 <= cdOffset + cdSize,
                  Self.readUInt32LE(data, at: cursor) == Self.centralHeaderSig
            else {
                throw BankFileError.unsafeArchive("ZIP Central Directory 헤더 손상")
            }

            let method = Self.readUInt16LE(data, at: cursor + 10)
            let crc = Self.readUInt32LE(data, at: cursor + 16)
            let compSize = Self.readUInt32LE(data, at: cursor + 20)
            let uncompSize = Self.readUInt32LE(data, at: cursor + 24)
            let nameLen = Int(Self.readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(Self.readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(Self.readUInt16LE(data, at: cursor + 32))
            let localOffset = Self.readUInt32LE(data, at: cursor + 42)

            guard cursor + 46 + nameLen + extraLen + commentLen <= cdOffset + cdSize else {
                throw BankFileError.unsafeArchive("ZIP 엔트리 메타데이터 범위 초과")
            }

            let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            guard let rawName = String(data: nameData, encoding: .utf8) else {
                throw BankFileError.unsafeArchive("ZIP 엔트리 이름 UTF-8 디코딩 실패")
            }

            // Normalize and reject path traversal
            let normalized = rawName.replacingOccurrences(of: "\\", with: "/")
            let parts = normalized.split(separator: "/")
            if normalized.hasPrefix("/") || parts.contains("..") {
                throw BankFileError.unsafeArchive("허용되지 않는 ZIP 경로: \(rawName)")
            }

            guard Int64(uncompSize) <= Int64(maxTotalUncompressed) else {
                throw BankFileError.unsafeArchive("단일 ZIP 엔트리 크기가 제한을 초과합니다.")
            }
            declaredTotal += Int64(uncompSize)
            guard declaredTotal <= Int64(maxTotalUncompressed) else {
                throw BankFileError.unsafeArchive("전체 ZIP 비압축 크기가 제한을 초과합니다.")
            }

            let info = EntryInfo(
                name: normalized,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset,
                crc32: crc
            )
            map[normalized] = info
            names.append(normalized)
            cursor += 46 + nameLen + extraLen + commentLen
        }

        self.entriesByName = map
        self.entryNames = names
    }

    public func readEntry(named name: String, maxBytes: Int = AppMetadata.maxZipUncompressedBytes) throws -> Data? {
        let lookup = name.hasPrefix("/") ? String(name.dropFirst()) : name
        guard let entry = entriesByName[lookup] ?? entriesByName.first(where: { $0.key.caseInsensitiveCompare(lookup) == .orderedSame })?.value else {
            return nil
        }

        let lh = Int(entry.localHeaderOffset)
        guard lh + 30 <= data.count, Self.readUInt32LE(data, at: lh) == Self.localHeaderSig else {
            throw BankFileError.unsafeArchive("ZIP Local File Header 손상: \(entry.name)")
        }
        let localNameLen = Int(Self.readUInt16LE(data, at: lh + 26))
        let localExtraLen = Int(Self.readUInt16LE(data, at: lh + 28))
        let dataStart = lh + 30 + localNameLen + localExtraLen
        let dataEnd = dataStart + Int(entry.compressedSize)
        guard dataStart >= 0, dataEnd <= data.count else {
            throw BankFileError.unsafeArchive("ZIP 엔트리 데이터 범위 초과: \(entry.name)")
        }

        let compressed = data.subdata(in: dataStart..<dataEnd)
        let expected = Int(entry.uncompressedSize)
        guard expected <= maxBytes else {
            throw BankFileError.unsafeArchive("엔트리 비압축 크기 제한 초과: \(entry.name)")
        }

        let output: Data
        switch entry.compressionMethod {
        case 0: // Stored
            guard compressed.count == expected else {
                throw BankFileError.unsafeArchive("ZIP Stored 크기 불일치: \(entry.name)")
            }
            output = compressed
        case 8: // Deflate
            output = try Self.inflateRaw(compressed, expectedSize: expected, maxBytes: maxBytes)
        default:
            throw BankFileError.unsafeArchive("지원하지 않는 ZIP 압축 방식(\(entry.compressionMethod)): \(entry.name)")
        }

        guard output.count == expected else {
            throw BankFileError.unsafeArchive("ZIP 비압축 크기 선언값 불일치: \(entry.name)")
        }

        // Verify CRC32
        let actualCRC = output.withUnsafeBytes { ptr -> UInt32 in
            guard let base = ptr.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(output.count)))
        }
        guard actualCRC == entry.crc32 else {
            throw BankFileError.unsafeArchive("ZIP CRC32 검증 실패: \(entry.name)")
        }
        return output
    }

    private static func inflateRaw(_ input: Data, expectedSize: Int, maxBytes: Int) throws -> Data {
        if expectedSize == 0 && input.isEmpty { return Data() }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw BankFileError.unsafeArchive("zlib 초기화 실패")
        }
        defer { inflateEnd(&stream) }

        var out = Data()
        out.reserveCapacity(min(expectedSize, maxBytes))
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let result: Int32 = input.withUnsafeBytes { rawIn -> Int32 in
            guard let baseIn = rawIn.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: baseIn)
            stream.avail_in = uInt(input.count)

            while true {
                let status: Int32 = buffer.withUnsafeMutableBytes { rawOut in
                    guard let baseOut = rawOut.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = baseOut
                    stream.avail_out = uInt(chunkSize)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if out.count + produced > maxBytes {
                        return Z_BUF_ERROR
                    }
                    out.append(buffer, count: produced)
                }

                if status == Z_STREAM_END {
                    return Z_STREAM_END
                }
                if status != Z_OK {
                    return status
                }
                if stream.avail_in == 0 && produced == 0 {
                    return Z_DATA_ERROR
                }
            }
        }

        guard result == Z_STREAM_END else {
            throw BankFileError.unsafeArchive("ZIP Deflate 압축 해제 실패 (code=\(result))")
        }
        return out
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
}
