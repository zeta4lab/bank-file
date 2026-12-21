import Darwin
import Foundation

public enum BankKind: String, Codable, Sendable, CaseIterable {
    case kakaobank
    case tossbank
    case unknown

    public var displayName: String {
        switch self {
        case .kakaobank: return "카카오뱅크"
        case .tossbank: return "토스뱅크"
        case .unknown: return "일반 엑셀"
        }
    }
}

public enum ExportFormat: String, Codable, Sendable, CaseIterable {
    case json
    case csv
    case yaml
    case md

    public var fileExtension: String {
        switch self {
        case .json: return "json"
        case .csv: return "csv"
        case .yaml: return "yaml"
        case .md: return "md"
        }
    }

    public var displayName: String {
        switch self {
        case .json: return "JSON"
        case .csv: return "CSV"
        case .yaml: return "YAML"
        case .md: return "Markdown"
        }
    }

    public static func parse(_ raw: String) -> ExportFormat? {
        switch raw.lowercased() {
        case "json": return .json
        case "csv": return .csv
        case "yaml", "yml": return .yaml
        case "md", "markdown": return .md
        default: return nil
        }
    }
}

public enum ParseMode: String, Codable, Sendable, CaseIterable {
    case normalized
    case raw

    public var displayName: String {
        switch self {
        case .normalized: return "거래내역"
        case .raw: return "원본 시트"
        }
    }
}

public enum TransactionDirection: String, Codable, Sendable, CaseIterable {
    case income
    case expense
    case unknown

    public var displayName: String {
        switch self {
        case .income: return "입금"
        case .expense: return "출금"
        case .unknown: return "미분류"
        }
    }
}

public enum EncryptionScheme: String, Codable, Sendable {
    case none
    case agile
    case standard
}

public struct EncryptionMetadata: Codable, Sendable, Equatable {
    public let isEncrypted: Bool
    public let scheme: EncryptionScheme
    public let majorVersion: UInt16?
    public let minorVersion: UInt16?
    public let cipherAlgorithm: String?
    public let cipherChaining: String?
    public let hashAlgorithm: String?
    public let keyBits: Int?
    public let spinCount: Int?

    public init(
        isEncrypted: Bool,
        scheme: EncryptionScheme,
        majorVersion: UInt16? = nil,
        minorVersion: UInt16? = nil,
        cipherAlgorithm: String? = nil,
        cipherChaining: String? = nil,
        hashAlgorithm: String? = nil,
        keyBits: Int? = nil,
        spinCount: Int? = nil
    ) {
        self.isEncrypted = isEncrypted
        self.scheme = scheme
        self.majorVersion = majorVersion
        self.minorVersion = minorVersion
        self.cipherAlgorithm = cipherAlgorithm
        self.cipherChaining = cipherChaining
        self.hashAlgorithm = hashAlgorithm
        self.keyBits = keyBits
        self.spinCount = spinCount
    }

    public static let unencrypted = EncryptionMetadata(
        isEncrypted: false,
        scheme: .none
    )
}

public struct RawSheet: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let rows: [[String]]

    public init(name: String, rows: [[String]]) {
        self.name = name
        self.rows = rows
    }
}

public struct BankTransaction: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: Int
    public let date: String
    public let direction: TransactionDirection
    public let amount: Int64
    public let signedAmount: Int64
    public let balance: Int64?
    public let transactionType: String?
    public let merchant: String
    public let counterparty: String?
    public let account: String?
    public let memo: String?
    public let sourceRow: Int
    public let extra: [String: String]

    public init(
        id: Int,
        date: String,
        direction: TransactionDirection,
        amount: Int64,
        signedAmount: Int64,
        balance: Int64? = nil,
        transactionType: String? = nil,
        merchant: String,
        counterparty: String? = nil,
        account: String? = nil,
        memo: String? = nil,
        sourceRow: Int,
        extra: [String: String] = [:]
    ) {
        self.id = id
        self.date = date
        self.direction = direction
        self.amount = amount
        self.signedAmount = signedAmount
        self.balance = balance
        self.transactionType = transactionType
        self.merchant = merchant
        self.counterparty = counterparty
        self.account = account
        self.memo = memo
        self.sourceRow = sourceRow
        self.extra = extra
    }
}

public struct BankSummary: Codable, Sendable, Equatable {
    public let totalCount: Int
    public let incomeCount: Int
    public let expenseCount: Int
    public let unknownCount: Int
    public let totalIncome: Int64
    public let totalExpense: Int64
    public let netAmount: Int64
    public let startDate: String?
    public let endDate: String?

    public init(
        totalCount: Int,
        incomeCount: Int,
        expenseCount: Int,
        unknownCount: Int,
        totalIncome: Int64,
        totalExpense: Int64,
        netAmount: Int64,
        startDate: String?,
        endDate: String?
    ) {
        self.totalCount = totalCount
        self.incomeCount = incomeCount
        self.expenseCount = expenseCount
        self.unknownCount = unknownCount
        self.totalIncome = totalIncome
        self.totalExpense = totalExpense
        self.netAmount = netAmount
        self.startDate = startDate
        self.endDate = endDate
    }

    public static func compute(from transactions: [BankTransaction]) -> BankSummary {
        var incomeCount = 0
        var expenseCount = 0
        var unknownCount = 0
        var totalIncome: Int64 = 0
        var totalExpense: Int64 = 0
        var dates: [String] = []
        dates.reserveCapacity(transactions.count)

        for tx in transactions {
            switch tx.direction {
            case .income:
                incomeCount += 1
                totalIncome &+= tx.amount
            case .expense:
                expenseCount += 1
                totalExpense &+= tx.amount
            case .unknown:
                unknownCount += 1
            }
            if !tx.date.isEmpty {
                dates.append(tx.date)
            }
        }
        dates.sort()
        return BankSummary(
            totalCount: transactions.count,
            incomeCount: incomeCount,
            expenseCount: expenseCount,
            unknownCount: unknownCount,
            totalIncome: totalIncome,
            totalExpense: totalExpense,
            netAmount: totalIncome &- totalExpense,
            startDate: dates.first,
            endDate: dates.last
        )
    }
}

public struct MetadataField: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(key)=\(value)" }
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct AccountMetadata: Codable, Sendable, Equatable {
    public let statementTitle: String?
    public let bankName: String
    public let holderName: String?
    public let accountNumber: String?
    public let accountName: String?
    public let queryPeriod: String?
    public let issuedAt: String?
    public let currentBalance: String?
    public let currency: String?
    public let fields: [MetadataField]

    public init(
        statementTitle: String? = nil,
        bankName: String,
        holderName: String? = nil,
        accountNumber: String? = nil,
        accountName: String? = nil,
        queryPeriod: String? = nil,
        issuedAt: String? = nil,
        currentBalance: String? = nil,
        currency: String? = nil,
        fields: [MetadataField] = []
    ) {
        self.statementTitle = statementTitle
        self.bankName = bankName
        self.holderName = holderName
        self.accountNumber = accountNumber
        self.accountName = accountName
        self.queryPeriod = queryPeriod
        self.issuedAt = issuedAt
        self.currentBalance = currentBalance
        self.currency = currency
        self.fields = fields
    }

    public var isEmpty: Bool {
        statementTitle == nil && holderName == nil && accountNumber == nil
            && accountName == nil && queryPeriod == nil && issuedAt == nil
            && currentBalance == nil && currency == nil && fields.isEmpty
    }
}

public struct BankDocument: Codable, Sendable, Equatable {
    public let bank: BankKind
    public let fileName: String
    public let sheetName: String
    public let encryption: EncryptionMetadata
    public let account: AccountMetadata
    public let headers: [String]
    public let summary: BankSummary
    public let transactions: [BankTransaction]
    public let rawSheets: [RawSheet]
    public let unresolvedRows: [Int]

    public init(
        bank: BankKind,
        fileName: String,
        sheetName: String,
        encryption: EncryptionMetadata,
        account: AccountMetadata? = nil,
        headers: [String],
        summary: BankSummary,
        transactions: [BankTransaction],
        rawSheets: [RawSheet],
        unresolvedRows: [Int] = []
    ) {
        self.bank = bank
        self.fileName = fileName
        self.sheetName = sheetName
        self.encryption = encryption
        self.account = account ?? AccountMetadata(bankName: bank.displayName)
        self.headers = headers
        self.summary = summary
        self.transactions = transactions
        self.rawSheets = rawSheets
        self.unresolvedRows = unresolvedRows
    }
}

public struct FileInspection: Codable, Sendable, Equatable {
    public let fileName: String
    public let fileSizeBytes: Int
    public let encryption: EncryptionMetadata

    public init(fileName: String, fileSizeBytes: Int, encryption: EncryptionMetadata) {
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.encryption = encryption
    }
}

public enum BankFileError: Error, LocalizedError, Equatable, Sendable {
    case fileNotFound(String)
    case fileTooLarge(limitBytes: Int)
    case passwordRequired
    case wrongPassword
    case legacyXlsUnsupported
    case unsupportedEncryption(String)
    case corruptFile(String)
    case unsafeArchive(String)
    case headerNotFound
    case invalidArgument(String)
    case keychain(String)

    public var code: String {
        switch self {
        case .fileNotFound: return "file_not_found"
        case .fileTooLarge: return "file_too_large"
        case .passwordRequired: return "password_required"
        case .wrongPassword: return "wrong_password"
        case .legacyXlsUnsupported: return "legacy_xls"
        case .unsupportedEncryption: return "unsupported_encryption"
        case .corruptFile: return "corrupt_file"
        case .unsafeArchive: return "unsafe_archive"
        case .headerNotFound: return "header_not_found"
        case .invalidArgument: return "invalid_argument"
        case .keychain: return "keychain_error"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "파일을 찾을 수 없습니다: \(path)"
        case .fileTooLarge(let limit):
            return "파일 크기가 제한(\(limit / (1024 * 1024)) MiB)을 초과합니다."
        case .passwordRequired:
            return "암호화된 파일입니다. 비밀번호가 필요합니다."
        case .wrongPassword:
            return "비밀번호가 맞지 않습니다."
        case .legacyXlsUnsupported:
            return "구형 .xls(BIFF) 파일은 지원하지 않습니다. .xlsx 형식으로 내려받아 주세요."
        case .unsupportedEncryption(let detail):
            return "지원하지 않는 암호화 형식입니다: \(detail)"
        case .corruptFile(let detail):
            return "파일을 읽을 수 없습니다: \(detail)"
        case .unsafeArchive(let detail):
            return "안전하게 읽을 수 없는 XLSX 아카이브입니다: \(detail)"
        case .headerNotFound:
            return "지원하는 은행 거래내역 헤더를 찾을 수 없습니다."
        case .invalidArgument(let detail):
            return detail
        case .keychain(let detail):
            return "macOS Keychain 작업에 실패했습니다: \(detail)"
        }
    }
}

public enum SecureBytes {
    /// Overwrites a `Data` buffer's backing bytes with zeros using `memset_s`.
    public static func zero(_ data: inout Data) {
        guard !data.isEmpty else { return }
        let count = data.count
        data.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                _ = memset_s(base, count, 0, count)
            }
        }
    }

    /// Overwrites a `[UInt8]` buffer's bytes with zeros using `memset_s`.
    public static func zero(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else { return }
        let count = bytes.count
        bytes.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                _ = memset_s(base, count, 0, count)
            }
        }
    }
}

public enum AppMetadata {
    public static let appName = "BankFile"
    public static let cliName = "bank-file"
    public static let version = "0.3.1"
    public static let summary = "Decrypt KakaoBank & TossBank encrypted XLSX statements locally on macOS and export to JSON, CSV, YAML, or Markdown."
    public static let author = "zeta4lab"
    public static let organization = "zeta4lab"
    public static let repositoryURL = "https://github.com/zeta4lab/bank-file"
    public static let license = "Apache-2.0"
    public static let summaryKo = "카카오뱅크·토스뱅크의 암호화된 엑셀(.xlsx) 거래내역을 이 맥 안에서만 복호화하고, JSON·CSV·YAML·Markdown으로 변환합니다."
    public static let privacyURL = "https://github.com/zeta4lab/bank-file/blob/main/plugins/bank-file/PRIVACY.md"
    /// Keep in step with `platforms` in Package.swift.
    public static let minimumMacOS = "26.0"
    /// The CPU architecture this binary was built for.
    public static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
    public static var supportedBanks: [BankKind] { BankKind.allCases.filter { $0 != .unknown } }
    public static let maxFileBytes = 32 * 1024 * 1024 // 32 MiB
    public static let maxZipEntries = 2048
    public static let maxZipUncompressedBytes = 64 * 1024 * 1024 // 64 MiB
}
