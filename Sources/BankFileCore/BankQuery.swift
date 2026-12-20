import Foundation

/// Filtering, sorting, pagination, redaction, and analytics helpers over `BankDocument`
/// designed for low-context, privacy-safe agent queries and targeted exports.
public struct TransactionQuery: Equatable, Sendable {
    public enum SortField: String, Codable, Sendable, CaseIterable {
        case row
        case date
        case amount
        case signedAmount = "signed_amount"
        case balance
    }

    public var fromDate: String?
    public var toDate: String?
    public var direction: TransactionDirection?
    public var transactionType: String?
    public var search: String?
    public var minAmount: Int64?
    public var maxAmount: Int64?
    public var sortBy: SortField
    public var descending: Bool
    public var offset: Int
    public var limit: Int?
    public var redact: Bool

    public init(
        fromDate: String? = nil,
        toDate: String? = nil,
        direction: TransactionDirection? = nil,
        transactionType: String? = nil,
        search: String? = nil,
        minAmount: Int64? = nil,
        maxAmount: Int64? = nil,
        sortBy: SortField = .row,
        descending: Bool = false,
        offset: Int = 0,
        limit: Int? = nil,
        redact: Bool = false
    ) {
        self.fromDate = fromDate
        self.toDate = toDate
        self.direction = direction
        self.transactionType = transactionType
        self.search = search
        self.minAmount = minAmount
        self.maxAmount = maxAmount
        self.sortBy = sortBy
        self.descending = descending
        self.offset = max(0, offset)
        self.limit = limit
        self.redact = redact
    }

    public var isFilteringActive: Bool {
        fromDate != nil || toDate != nil || direction != nil
            || transactionType != nil || search != nil
            || minAmount != nil || maxAmount != nil
            || sortBy != .row || descending || offset > 0 || limit != nil || redact
    }
}

public struct QueryResult: Codable, Sendable, Equatable {
    public let totalMatched: Int
    public let offset: Int
    public let limit: Int?
    public let hasMore: Bool
    public let summary: BankSummary
    public let transactions: [BankTransaction]
}

public struct MonthlyBucket: Codable, Sendable, Equatable {
    public let month: String
    public let count: Int
    public let incomeCount: Int
    public let expenseCount: Int
    public let totalIncome: Int64
    public let totalExpense: Int64
    public let netAmount: Int64
}

public struct TypeBucket: Codable, Sendable, Equatable {
    public let type: String
    public let count: Int
    public let totalAmount: Int64
}

public struct BankAnalytics: Codable, Sendable, Equatable {
    public let bank: BankKind
    public let bankDisplayName: String
    public let fileName: String
    public let sheetName: String
    public let sheetCount: Int
    public let rawRowCount: Int
    public let encryption: EncryptionMetadata
    public let account: AccountMetadata
    public let summary: BankSummary
    public let unresolvedRowCount: Int
    public let monthly: [MonthlyBucket]
    public let byType: [TypeBucket]
}

public enum BankQueryEngine {
    public static func execute(
        document: BankDocument,
        query: TransactionQuery
    ) -> QueryResult {
        let fromKey = query.fromDate.map(normalizeDateKey)
        let toKey = query.toDate.map(normalizeDateKey)
        let searchLower = query.search?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let typeLower = query.transactionType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var matched = document.transactions.filter { tx in
            if let dir = query.direction, tx.direction != dir {
                return false
            }
            if let fromKey {
                let dKey = normalizeDateKey(tx.date)
                if dKey.prefix(fromKey.count) < fromKey { return false }
            }
            if let toKey {
                let dKey = normalizeDateKey(tx.date)
                if dKey.prefix(toKey.count) > toKey { return false }
            }
            if let minA = query.minAmount, tx.amount < minA {
                return false
            }
            if let maxA = query.maxAmount, tx.amount > maxA {
                return false
            }
            if let typeLower, !typeLower.isEmpty {
                let actual = (tx.transactionType ?? "").lowercased()
                if !actual.contains(typeLower) { return false }
            }
            if let searchLower, !searchLower.isEmpty {
                let haystacks = [
                    tx.date,
                    tx.merchant,
                    tx.transactionType ?? "",
                    tx.memo ?? "",
                    tx.counterparty ?? "",
                    tx.account ?? "",
                    String(tx.amount),
                ]
                if !haystacks.contains(where: { $0.lowercased().contains(searchLower) }) {
                    return false
                }
            }
            return true
        }

        // Sort
        matched.sort { a, b in
            let cmp: Bool
            switch query.sortBy {
            case .row:
                cmp = a.id < b.id
            case .date:
                cmp = a.date == b.date ? a.id < b.id : a.date < b.date
            case .amount:
                cmp = a.amount == b.amount ? a.id < b.id : a.amount < b.amount
            case .signedAmount:
                cmp = a.signedAmount == b.signedAmount ? a.id < b.id : a.signedAmount < b.signedAmount
            case .balance:
                let ba = a.balance ?? Int64.min
                let bb = b.balance ?? Int64.min
                cmp = ba == bb ? a.id < b.id : ba < bb
            }
            return query.descending ? !cmp : cmp
        }

        let totalMatched = matched.count
        let matchedSummary = BankSummary.compute(from: matched)

        // Paginate
        let start = min(query.offset, totalMatched)
        let end: Int
        if let limit = query.limit, limit >= 0 {
            end = min(start + limit, totalMatched)
        } else {
            end = totalMatched
        }
        var slice = Array(matched[start..<end])
        if query.redact {
            slice = slice.map(redactTransaction)
        }

        return QueryResult(
            totalMatched: totalMatched,
            offset: start,
            limit: query.limit,
            hasMore: end < totalMatched,
            summary: matchedSummary,
            transactions: slice
        )
    }

    /// Returns a new `BankDocument` filtered/sorted/paginated/redacted according to `query`.
    public static func apply(
        query: TransactionQuery,
        to document: BankDocument
    ) -> BankDocument {
        let res = execute(document: document, query: query)
        let summary = BankSummary.compute(from: res.transactions)
        let account = query.redact ? redactAccount(document.account) : document.account
        // Exporters fall back to raw sheets when there are no transactions. Keep that
        // fallback for unrecognized sheets only, so a filter that matches nothing
        // exports an empty result instead of the whole original sheet.
        let rawSheets = document.transactions.isEmpty ? document.rawSheets : []
        return BankDocument(
            bank: document.bank,
            fileName: document.fileName,
            sheetName: document.sheetName,
            encryption: document.encryption,
            account: account,
            headers: document.headers,
            summary: summary,
            transactions: res.transactions,
            rawSheets: rawSheets,
            unresolvedRows: document.unresolvedRows
        )
    }

    /// Computes aggregate analytics safe for compact agent consumption without emitting raw rows.
    public static func analytics(
        for document: BankDocument,
        query: TransactionQuery = TransactionQuery()
    ) -> BankAnalytics {
        var noPageQuery = query
        noPageQuery.offset = 0
        noPageQuery.limit = nil
        noPageQuery.redact = false
        let res = execute(document: document, query: noPageQuery)

        var monthMap: [String: (count: Int, incC: Int, expC: Int, inc: Int64, exp: Int64)] = [:]
        var typeMap: [String: (count: Int, total: Int64)] = [:]

        for tx in res.transactions {
            let ym = extractYearMonth(tx.date) ?? "unknown"
            var m = monthMap[ym] ?? (0, 0, 0, 0, 0)
            m.count += 1
            if tx.direction == .income {
                m.incC += 1
                m.inc &+= tx.amount
            } else if tx.direction == .expense {
                m.expC += 1
                m.exp &+= tx.amount
            }
            monthMap[ym] = m

            let tKey = (tx.transactionType?.isEmpty == false) ? tx.transactionType! : tx.direction.displayName
            var t = typeMap[tKey] ?? (0, 0)
            t.count += 1
            t.total &+= tx.amount
            typeMap[tKey] = t
        }

        let monthly = monthMap.keys.sorted().map { ym -> MonthlyBucket in
            let m = monthMap[ym]!
            return MonthlyBucket(
                month: ym,
                count: m.count,
                incomeCount: m.incC,
                expenseCount: m.expC,
                totalIncome: m.inc,
                totalExpense: m.exp,
                netAmount: m.inc &- m.exp
            )
        }

        var byType: [TypeBucket] = []
        byType.reserveCapacity(typeMap.count)
        for (key, val) in typeMap {
            byType.append(TypeBucket(type: key, count: val.count, totalAmount: val.total))
        }
        byType.sort { lhs, rhs in
            lhs.totalAmount == rhs.totalAmount ? lhs.type < rhs.type : lhs.totalAmount > rhs.totalAmount
        }

        let account = query.redact ? redactAccount(document.account) : document.account
        return BankAnalytics(
            bank: document.bank,
            bankDisplayName: document.bank.displayName,
            fileName: document.fileName,
            sheetName: document.sheetName,
            sheetCount: document.rawSheets.count,
            rawRowCount: document.rawSheets.first?.rows.count ?? 0,
            encryption: document.encryption,
            account: account,
            summary: res.summary,
            unresolvedRowCount: document.unresolvedRows.count,
            monthly: monthly,
            byType: byType
        )
    }

    public static func redactAccount(_ account: AccountMetadata) -> AccountMetadata {
        let maskedHolder = account.holderName.map(maskName)
        let maskedNumber = account.accountNumber.map(maskDigits)
        let redactedFields = account.fields.map { f -> MetadataField in
            if let h = account.holderName, f.value == h {
                return MetadataField(key: f.key, value: maskName(f.value))
            }
            if let n = account.accountNumber, f.value == n {
                return MetadataField(key: f.key, value: maskDigits(f.value))
            }
            return f
        }
        return AccountMetadata(
            statementTitle: account.statementTitle,
            bankName: account.bankName,
            holderName: maskedHolder,
            accountNumber: maskedNumber,
            accountName: account.accountName,
            queryPeriod: account.queryPeriod,
            issuedAt: account.issuedAt,
            currentBalance: account.currentBalance,
            currency: account.currency,
            fields: redactedFields
        )
    }

    private static func maskName(_ name: String) -> String {
        let chars = Array(name)
        guard chars.count > 1 else { return "*" }
        if chars.count == 2 {
            return "\(chars[0])*"
        }
        return "\(chars.first!)\(String(repeating: "*", count: chars.count - 2))\(chars.last!)"
    }

    public static func redactTransaction(_ tx: BankTransaction) -> BankTransaction {
        BankTransaction(
            id: tx.id,
            date: tx.date,
            direction: tx.direction,
            amount: tx.amount,
            signedAmount: tx.signedAmount,
            balance: tx.balance,
            transactionType: tx.transactionType,
            merchant: isMerchantPayment(tx) ? tx.merchant : maskName(tx.merchant),
            counterparty: tx.counterparty.map { isBankName($0) ? $0 : maskName($0) },
            account: tx.account.map(maskDigits),
            memo: tx.memo != nil ? "[REDACTED]" : nil,
            sourceRow: tx.sourceRow,
            extra: tx.extra.mapValues { _ in "[REDACTED]" }
        )
    }

    /// Transfers put a person's name in the description column. Only transaction types
    /// known to carry a business or interest label stay readable; anything else is masked.
    private static func isMerchantPayment(_ tx: BankTransaction) -> Bool {
        guard let type = tx.transactionType else { return false }
        return type.contains("카드") || type.contains("이자")
    }

    /// The counterparty column holds a bank name in some layouts and a person's name in others.
    /// Only an exact match stays readable, so "홍길동 국민은행" and unlisted names are masked.
    /// Short forms that also work as personal names ("신한", "하나") are left out on purpose.
    private static func isBankName(_ name: String) -> Bool {
        knownBankNames.contains(name.filter { !$0.isWhitespace }.uppercased())
    }

    private static let knownBankNames: Set<String> = [
        "카카오뱅크", "한국카카오은행", "토스뱅크", "케이뱅크",
        "국민은행", "KB국민은행", "신한은행", "우리은행", "하나은행", "KEB하나은행",
        "농협", "농협은행", "NH농협", "NH농협은행", "지역농협", "농협중앙회", "농축협",
        "기업은행", "IBK기업은행", "산업은행", "KDB산업은행", "한국산업은행", "수출입은행", "한국은행",
        "SC은행", "SC제일은행", "제일은행", "씨티은행", "한국씨티은행",
        "수협은행", "SH수협은행", "수협중앙회",
        "아이엠뱅크", "IM뱅크", "대구은행", "DGB대구은행", "부산은행", "BNK부산은행",
        "경남은행", "BNK경남은행", "광주은행", "전북은행", "제주은행",
        "우체국", "우체국은행", "새마을금고", "MG새마을금고", "신협중앙회", "저축은행", "산림조합", "산림조합중앙회",
    ]

    private static func maskDigits(_ s: String) -> String {
        let digits = s.filter(\.isNumber)
        guard digits.count > 4 else { return String(repeating: "*", count: s.count) }
        var remainingToMask = digits.count - 4
        var out = ""
        for ch in s {
            if ch.isNumber && remainingToMask > 0 {
                out.append("*")
                remainingToMask -= 1
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func normalizeDateKey(_ raw: String) -> String {
        raw.replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: "/", with: "-")
    }

    private static func extractYearMonth(_ dateStr: String) -> String? {
        let norm = normalizeDateKey(dateStr)
        guard norm.count >= 7 else { return nil }
        return String(norm.prefix(7))
    }
}
