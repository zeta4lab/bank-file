import Foundation

/// Pure Swift OLE2 / Compound File Binary (MS-CFB) reader supporting v3 (512B sectors)
/// and v4 (4096B sectors), DIFAT chains, MiniFAT, and directory streams.
public struct CFBReader: Sendable {
    public static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    private static let endOfChain: UInt32 = 0xFFFF_FFFE
    private static let freeSect: UInt32 = 0xFFFF_FFFF
    private static let maxRegSect: UInt32 = 0xFFFF_FFFA

    private struct DirectoryEntry: Sendable {
        let name: String
        let objectType: UInt8 // 1=storage, 2=stream, 5=root
        let startSector: UInt32
        let streamSize: UInt64
    }

    private let data: Data
    private let sectorSize: Int
    private let miniSectorSize: Int
    private let miniStreamCutoffSize: UInt32
    private let fat: [UInt32]
    private let miniFat: [UInt32]
    private let rootMiniStream: Data
    private let entries: [DirectoryEntry]

    public static func isCFB(_ data: Data) -> Bool {
        guard data.count >= signature.count else { return false }
        for i in 0..<signature.count {
            if data[data.startIndex + i] != signature[i] { return false }
        }
        return true
    }

    public init(data: Data) throws {
        guard data.count >= 512, Self.isCFB(data) else {
            throw BankFileError.corruptFile("유효한 OLE2/CFB 헤더가 아닙니다.")
        }
        self.data = data

        let majorVersion = Self.readUInt16LE(data, at: 26)
        let sectorShift = Self.readUInt16LE(data, at: 30)
        let miniSectorShift = Self.readUInt16LE(data, at: 32)
        guard (majorVersion == 3 && sectorShift == 9) || (majorVersion == 4 && sectorShift == 12) else {
            throw BankFileError.corruptFile("지원하지 않는 CFB 섹터 크기입니다 (v\(majorVersion), shift=\(sectorShift)).")
        }
        guard miniSectorShift == 6 else {
            throw BankFileError.corruptFile("유효하지 않은 MiniFAT 섹터 크기입니다.")
        }

        let sectorSize = 1 << Int(sectorShift)
        let miniSectorSize = 1 << Int(miniSectorShift)
        self.sectorSize = sectorSize
        self.miniSectorSize = miniSectorSize

        let numFatSectors = Int(Self.readUInt32LE(data, at: 44))
        let firstDirSector = Self.readUInt32LE(data, at: 48)
        let miniCutoff = Self.readUInt32LE(data, at: 56)
        self.miniStreamCutoffSize = miniCutoff == 0 ? 4096 : miniCutoff
        let firstMiniFatSector = Self.readUInt32LE(data, at: 60)
        let numMiniFatSectors = Int(Self.readUInt32LE(data, at: 64))
        let firstDifatSector = Self.readUInt32LE(data, at: 68)
        let numDifatSectors = Int(Self.readUInt32LE(data, at: 72))

        // 1. Collect FAT sector indices from header DIFAT (109 entries) + DIFAT chain
        var fatSectorIndices: [UInt32] = []
        fatSectorIndices.reserveCapacity(max(109, numFatSectors))
        for i in 0..<109 {
            let s = Self.readUInt32LE(data, at: 76 + i * 4)
            if s <= Self.maxRegSect {
                fatSectorIndices.append(s)
            }
        }

        var difatCursor = firstDifatSector
        var difatVisited = Set<UInt32>()
        let difatEntriesPerSector = (sectorSize / 4) - 1
        while difatCursor <= Self.maxRegSect && difatVisited.count < max(numDifatSectors, 0) + 1 {
            guard difatVisited.insert(difatCursor).inserted else {
                throw BankFileError.corruptFile("DIFAT 체인 순환 오류")
            }
            let offset = Self.sectorOffset(difatCursor, sectorSize: sectorSize)
            guard offset >= 0, offset + sectorSize <= data.count else {
                throw BankFileError.corruptFile("DIFAT 섹터 범위 초과")
            }
            for i in 0..<difatEntriesPerSector {
                let s = Self.readUInt32LE(data, at: offset + i * 4)
                if s <= Self.maxRegSect {
                    fatSectorIndices.append(s)
                }
            }
            difatCursor = Self.readUInt32LE(data, at: offset + difatEntriesPerSector * 4)
        }

        // 2. Build full FAT table
        let entriesPerFatSector = sectorSize / 4
        var fat: [UInt32] = []
        fat.reserveCapacity(fatSectorIndices.count * entriesPerFatSector)
        for fatSect in fatSectorIndices {
            let offset = Self.sectorOffset(fatSect, sectorSize: sectorSize)
            guard offset >= 0, offset + sectorSize <= data.count else {
                throw BankFileError.corruptFile("FAT 섹터 범위 초과")
            }
            for i in 0..<entriesPerFatSector {
                fat.append(Self.readUInt32LE(data, at: offset + i * 4))
            }
        }
        self.fat = fat

        // 3. Read Directory stream
        let dirBytes = try Self.readChain(
            startSector: firstDirSector,
            data: data,
            fat: fat,
            sectorSize: sectorSize,
            maxBytes: AppMetadata.maxFileBytes
        )
        var parsedEntries: [DirectoryEntry] = []
        var rootEntry: DirectoryEntry?
        var pos = 0
        while pos + 128 <= dirBytes.count {
            let nameByteLen = Int(Self.readUInt16LE(dirBytes, at: pos + 64))
            let objType = dirBytes[pos + 66]
            if objType != 0, nameByteLen >= 2, nameByteLen <= 64 {
                let utf16Data = dirBytes.subdata(in: pos..<(pos + nameByteLen - 2))
                let name = String(data: utf16Data, encoding: .utf16LittleEndian) ?? ""
                let startSector = Self.readUInt32LE(dirBytes, at: pos + 116)
                let lowSize = UInt64(Self.readUInt32LE(dirBytes, at: pos + 120))
                let highSize = majorVersion >= 4 ? UInt64(Self.readUInt32LE(dirBytes, at: pos + 124)) : 0
                let streamSize = (highSize << 32) | lowSize
                let entry = DirectoryEntry(
                    name: name,
                    objectType: objType,
                    startSector: startSector,
                    streamSize: streamSize
                )
                if objType == 5 && rootEntry == nil {
                    rootEntry = entry
                }
                parsedEntries.append(entry)
            }
            pos += 128
        }
        self.entries = parsedEntries

        // 4. Read MiniFAT and Root mini-stream if present
        if firstMiniFatSector <= Self.maxRegSect && numMiniFatSectors > 0 {
            let miniFatBytes = try Self.readChain(
                startSector: firstMiniFatSector,
                data: data,
                fat: fat,
                sectorSize: sectorSize,
                maxBytes: AppMetadata.maxFileBytes
            )
            var mf: [UInt32] = []
            mf.reserveCapacity(miniFatBytes.count / 4)
            var idx = 0
            while idx + 4 <= miniFatBytes.count {
                mf.append(Self.readUInt32LE(miniFatBytes, at: idx))
                idx += 4
            }
            self.miniFat = mf
        } else {
            self.miniFat = []
        }

        if let root = rootEntry, root.streamSize > 0, root.startSector <= Self.maxRegSect {
            let rawMini = try Self.readChain(
                startSector: root.startSector,
                data: data,
                fat: fat,
                sectorSize: sectorSize,
                maxBytes: Int(min(root.streamSize, UInt64(AppMetadata.maxFileBytes))) + sectorSize
            )
            let clamped = Int(min(root.streamSize, UInt64(rawMini.count)))
            self.rootMiniStream = rawMini.prefix(clamped)
        } else {
            self.rootMiniStream = Data()
        }
    }

    public var streamNames: [String] {
        entries.filter { $0.objectType == 2 }.map(\.name)
    }

    public func hasStream(named name: String) -> Bool {
        entries.contains { $0.objectType == 2 && $0.name == name }
    }

    public func hasStreamCaseInsensitive(named name: String) -> Bool {
        let target = name.lowercased()
        return entries.contains { $0.objectType == 2 && $0.name.lowercased() == target }
    }

    public func readStream(named name: String) throws -> Data? {
        guard let entry = entries.first(where: { $0.objectType == 2 && $0.name == name }) else {
            return nil
        }
        guard entry.streamSize <= UInt64(AppMetadata.maxFileBytes) else {
            throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
        }
        let targetSize = Int(entry.streamSize)
        if targetSize == 0 {
            return Data()
        }

        if entry.streamSize < UInt64(miniStreamCutoffSize) {
            return try readMiniChain(startSector: entry.startSector, targetSize: targetSize)
        } else {
            let chain = try Self.readChain(
                startSector: entry.startSector,
                data: data,
                fat: fat,
                sectorSize: sectorSize,
                maxBytes: targetSize + sectorSize
            )
            guard chain.count >= targetSize else {
                throw BankFileError.corruptFile("스트림 '\(name)' 크기가 부족합니다.")
            }
            return chain.prefix(targetSize)
        }
    }

    private func readMiniChain(startSector: UInt32, targetSize: Int) throws -> Data {
        var out = Data()
        out.reserveCapacity(targetSize)
        var cursor = startSector
        var visited = Set<UInt32>()

        while cursor <= Self.maxRegSect && out.count < targetSize {
            guard visited.insert(cursor).inserted else {
                throw BankFileError.corruptFile("MiniFAT 체인 순환 오류")
            }
            let offset = Int(cursor) * miniSectorSize
            guard offset >= 0, offset + miniSectorSize <= rootMiniStream.count else {
                throw BankFileError.corruptFile("MiniFAT 섹터 범위 초과")
            }
            let remaining = targetSize - out.count
            let chunkLen = min(miniSectorSize, remaining)
            out.append(rootMiniStream.subdata(in: offset..<(offset + chunkLen)))

            guard Int(cursor) < miniFat.count else {
                break
            }
            cursor = miniFat[Int(cursor)]
        }

        guard out.count == targetSize else {
            throw BankFileError.corruptFile("MiniFAT 스트림 읽기 크기가 일치하지 않습니다.")
        }
        return out
    }

    private static func readChain(
        startSector: UInt32,
        data: Data,
        fat: [UInt32],
        sectorSize: Int,
        maxBytes: Int
    ) throws -> Data {
        var out = Data()
        var cursor = startSector
        var visited = Set<UInt32>()

        while cursor <= maxRegSect {
            guard visited.insert(cursor).inserted else {
                throw BankFileError.corruptFile("FAT 체인 순환 오류")
            }
            guard out.count + sectorSize <= maxBytes + sectorSize else {
                throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
            }
            let offset = sectorOffset(cursor, sectorSize: sectorSize)
            guard offset >= 0, offset + sectorSize <= data.count else {
                throw BankFileError.corruptFile("CFB 섹터 오프셋 범위 초과")
            }
            out.append(data.subdata(in: offset..<(offset + sectorSize)))
            guard Int(cursor) < fat.count else {
                break
            }
            cursor = fat[Int(cursor)]
        }
        return out
    }

    private static func sectorOffset(_ sector: UInt32, sectorSize: Int) -> Int {
        (Int(sector) + 1) * sectorSize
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
