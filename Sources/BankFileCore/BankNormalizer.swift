import Foundation

/// Detects KakaoBank and TossBank worksheet layouts and normalizes rows into `BankTransaction` records,
/// reusing the verified header aliases and direction rules for both Korean bank apps.
public enum BankNormalizer {
    private struct BankProfile {
        let bank: BankKind
        let ignoreHeaderWhitespace: Bool
        let requiredAliases: [String: [String]]
        let optionalAliases: [String: [String]]
        let directionFromAmountSign: Bool
        let expenseMarkers: Set<String>
        let incomeMarkers: Set<String>
    }

    private static let kakaoProfile = BankProfile(
        bank: .kakaobank,
        ignoreHeaderWhitespace: true,
        requiredAliases: [
            "date": ["거래일시"],
            "direction": ["구분"],
            "amount": ["거래금액"],
            "merchant": ["내용"],
        ],
        optionalAliases: [
            "balance": ["거래후잔액", "거래 후 잔액", "잔액"],
            "transactionType": ["거래구분"],
            "memo": ["메모"],
            "account": ["계좌번호"],
            "counterparty": ["거래기관", "상대방"],
        ],
        directionFromAmountSign: false,
        expenseMarkers: ["출금", "카드", "이체출금"],
        incomeMarkers: ["입금"]
    )

    private static let tossProfile = BankProfile(
        bank: .tossbank,
        ignoreHeaderWhitespace: true,
        requiredAliases: [
            "date": ["거래일시"],
            "direction": ["거래유형"],
            "amount": ["거래금액"],
            "merchant": ["적요"],
        ],
        optionalAliases: [
            "balance": ["거래후잔액", "거래 후 잔액", "잔액"],
            "account": ["계좌번호"],
            "counterparty": ["거래기관", "은행", "상대기관"],
            "memo": ["메모"],
        ],
        directionFromAmountSign: true,
        expenseMarkers: [],
        incomeMarkers: []
    )

    public struct NormalizationOutput: Sendable {
        public let bank: BankKind
        public let account: AccountMetadata
        public let headers: [String]
        public let transactions: [BankTransaction]
        public let unresolvedRows: [Int]
    }

    public static func normalize(
        sheet: RawSheet,
        bankHint: BankKind? = nil
    ) -> NormalizationOutput {
        let candidates: [BankProfile]
        switch bankHint {
        case .kakaobank:
            candidates = [kakaoProfile]
        case .tossbank:
            candidates = [tossProfile]
        case .unknown:
            return NormalizationOutput(
                bank: .unknown,
                account: AccountMetadata(bankName: BankKind.unknown.displayName),
                headers: firstNonEmptyRow(in: sheet.rows),
                transactions: [],
                unresolvedRows: []
            )
        case nil:
            candidates = [kakaoProfile, tossProfile]
        }

        for profile in candidates {
            if let headerMatch = detectHeader(in: sheet.rows, profile: profile, maxScanRows: 40) {
                let account = extractAccountMetadata(
                    from: Array(sheet.rows.prefix(headerMatch.rowIndex)),
                    bank: profile.bank
                )
                return extractTransactions(
                    from: sheet.rows,
                    headerMatch: headerMatch,
                    profile: profile,
                    account: account
                )
            }
        }

        let detectedBank = bankHint ?? .unknown
        return NormalizationOutput(
            bank: detectedBank,
            account: AccountMetadata(bankName: detectedBank.displayName),
            headers: firstNonEmptyRow(in: sheet.rows),
            transactions: [],
            unresolvedRows: []
        )
    }

    private struct HeaderMatch {
        let rowIndex: Int
        let rawHeaders: [String]
        let columns: [String: Int]
    }

    private static func detectHeader(
        in rows: [[String]],
        profile: BankProfile,
        maxScanRows: Int
    ) -> HeaderMatch? {
        let limit = min(rows.count, maxScanRows)
        for rowIdx in 0..<limit {
            let row = rows[rowIdx]
            if row.isEmpty { continue }

            var matched: [String: Int] = [:]
            var allRequiredFound = true

            for (field, aliases) in profile.requiredAliases {
                if let col = findColumn(in: row, aliases: aliases, ignoreWhitespace: profile.ignoreHeaderWhitespace) {
                    matched[field] = col
                } else {
                    allRequiredFound = false
                    break
                }
            }
            guard allRequiredFound else { continue }

            for (field, aliases) in profile.optionalAliases {
                if let col = findColumn(in: row, aliases: aliases, ignoreWhitespace: profile.ignoreHeaderWhitespace) {
                    matched[field] = col
                }
            }

            return HeaderMatch(
                rowIndex: rowIdx,
                rawHeaders: row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
                columns: matched
            )
        }
        return nil
    }

    private static func findColumn(
        in row: [String],
        aliases: [String],
        ignoreWhitespace: Bool
    ) -> Int? {
        let normalizedAliases = Set(aliases.map { normalizeHeader($0, ignoreWhitespace: ignoreWhitespace) })
        for (idx, cell) in row.enumerated() {
            let key = normalizeHeader(cell, ignoreWhitespace: ignoreWhitespace)
            if !key.isEmpty && normalizedAliases.contains(key) {
                return idx
            }
        }
        return nil
    }

    private static func normalizeHeader(_ s: String, ignoreWhitespace: Bool) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ignoreWhitespace { return trimmed }
        return trimmed.unicodeScalars
            .filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
            .map(String.init)
            .joined()
    }

    private static func extractTransactions(
        from rows: [[String]],
        headerMatch: HeaderMatch,
        profile: BankProfile,
        account: AccountMetadata
    ) -> NormalizationOutput {
        guard let dateCol = headerMatch.columns["date"],
              let dirCol = headerMatch.columns["direction"],
              let amountCol = headerMatch.columns["amount"],
              let merchantCol = headerMatch.columns["merchant"]
        else {
            return NormalizationOutput(bank: profile.bank, account: account, headers: headerMatch.rawHeaders, transactions: [], unresolvedRows: [])
        }

        let balanceCol = headerMatch.columns["balance"]
        let typeCol = headerMatch.columns["transactionType"]
        let memoCol = headerMatch.columns["memo"]
        let accountCol = headerMatch.columns["account"]
        let counterpartyCol = headerMatch.columns["counterparty"]

        let mappedIndices = Set(headerMatch.columns.values)

        var transactions: [BankTransaction] = []
        var unresolvedRows: [Int] = []

        for rowIdx in (headerMatch.rowIndex + 1)..<rows.count {
            let row = rows[rowIdx]
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                continue
            }

            let dateVal = cell(row, dateCol)
            let dirVal = cell(row, dirCol)
            let amountVal = cell(row, amountCol)
            let merchantVal = cell(row, merchantCol)

            // Skip repeated header rows
            if normalizeHeader(dateVal, ignoreWhitespace: true) == "거래일시"
                && normalizeHeader(amountVal, ignoreWhitespace: true) == "거래금액"
            {
                continue
            }

            // Skip non-candidate footer/summary rows that have neither a date-like token nor an amount
            guard looksLikeDateTime(dateVal) || parseAmount(amountVal) != nil else {
                continue
            }

            guard looksLikeDateTime(dateVal), let parsedRawAmount = parseAmount(amountVal) else {
                unresolvedRows.append(rowIdx + 1)
                continue
            }

            let direction: TransactionDirection
            if profile.directionFromAmountSign {
                if parsedRawAmount < 0 {
                    direction = .expense
                } else if parsedRawAmount > 0 {
                    direction = .income
                } else {
                    direction = .unknown
                }
            } else {
                let marker = dirVal.trimmingCharacters(in: .whitespacesAndNewlines)
                if profile.expenseMarkers.contains(marker) {
                    direction = .expense
                } else if profile.incomeMarkers.contains(marker) {
                    direction = .income
                } else if parsedRawAmount < 0 {
                    direction = .expense
                } else {
                    direction = .unknown
                }
            }

            let absAmount = parsedRawAmount == Int64.min ? Int64.max : abs(parsedRawAmount)
            let signedAmount: Int64
            switch direction {
            case .income: signedAmount = absAmount
            case .expense: signedAmount = -absAmount
            case .unknown: signedAmount = parsedRawAmount
            }

            let balance = balanceCol.flatMap { parseAmount(cell(row, $0)) }
            let txType: String?
            if let tCol = typeCol {
                let v = cell(row, tCol)
                txType = v.isEmpty ? (dirVal.isEmpty ? nil : dirVal) : v
            } else {
                txType = dirVal.isEmpty ? nil : dirVal
            }

            let memo = memoCol.flatMap { nonEmpty(cell(row, $0)) }
            let account = accountCol.flatMap { nonEmpty(cell(row, $0)) }
            let counterparty = counterpartyCol.flatMap { nonEmpty(cell(row, $0)) }

            // Preserve any extra non-mapped columns (e.g. TossBank's extra column 5 if named)
            var extra: [String: String] = [:]
            for colIdx in 0..<row.count where !mappedIndices.contains(colIdx) {
                let val = row[colIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if val.isEmpty { continue }
                let headerName: String
                if colIdx < headerMatch.rawHeaders.count && !headerMatch.rawHeaders[colIdx].isEmpty {
                    headerName = headerMatch.rawHeaders[colIdx]
                } else {
                    headerName = "column_\(colIdx + 1)"
                }
                extra[headerName] = val
            }

            if direction == .unknown {
                unresolvedRows.append(rowIdx + 1)
            }

            transactions.append(
                BankTransaction(
                    id: transactions.count + 1,
                    date: dateVal,
                    direction: direction,
                    amount: absAmount,
                    signedAmount: signedAmount,
                    balance: balance,
                    transactionType: txType,
                    merchant: merchantVal,
                    counterparty: counterparty,
                    account: account,
                    memo: memo,
                    sourceRow: rowIdx + 1,
                    extra: extra
                )
            )
        }

        return NormalizationOutput(
            bank: profile.bank,
            account: account,
            headers: headerMatch.rawHeaders,
            transactions: transactions,
            unresolvedRows: unresolvedRows
        )
    }

    // MARK: - Preamble Account Metadata Extraction

    private static let holderLabels: Set<String> = [
        "성명", "예금주", "예금주명", "고객명", "계좌주", "계좌주명", "이름", "성함", "명의자", "명의인",
    ]
    private static let accountNumberLabels: Set<String> = [
        "계좌번호", "출금계좌", "출금계좌번호", "입출금계좌", "계좌",
    ]
    private static let accountNameLabels: Set<String> = [
        "계좌명", "상품명", "예금종류", "계좌종류", "과목명", "상품종류", "통장명", "통장이름", "계좌별명",
    ]
    private static let queryPeriodLabels: Set<String> = [
        "조회기간", "거래기간", "조회대상기간", "기간", "거래조회기간",
    ]
    private static let issuedAtLabels: Set<String> = [
        "조회일시", "조회일자", "발급일시", "발급일자", "출력일시", "출력일자", "작성일시", "작성일자", "기준일시", "기준일자",
    ]
    private static let balanceLabels: Set<String> = [
        "현재잔액", "잔액", "최종잔액", "계좌잔액", "출금가능금액", "출금가능잔액",
    ]
    private static let currencyLabels: Set<String> = [
        "통화", "통화단위", "화폐단위", "통화코드", "단위",
    ]
    private static let bankNameLabels: Set<String> = [
        "은행명", "은행", "금융기관", "금융기관명", "기관명",
    ]

    private static var allKnownMetadataLabels: Set<String> {
        holderLabels
            .union(accountNumberLabels)
            .union(accountNameLabels)
            .union(queryPeriodLabels)
            .union(issuedAtLabels)
            .union(balanceLabels)
            .union(currencyLabels)
            .union(bankNameLabels)
            .union(["조회조건", "조회기준", "거래구분", "정렬순서", "정렬기준", "발급번호", "문서번호", "개설일", "계좌개설일", "신규일", "적용금리", "금리", "계좌상태", "상태"])
    }

    static func extractAccountMetadata(from preambleRows: [[String]], bank: BankKind) -> AccountMetadata {
        var statementTitle: String?
        var fields: [MetadataField] = []
        var seenPairs = Set<String>()

        func recordField(key rawKey: String, value rawValue: String) {
            let key = cleanLabel(rawKey)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { return }
            let dedup = "\(normalizeMetaKey(key))=\(value)"
            if seenPairs.insert(dedup).inserted {
                fields.append(MetadataField(key: key, value: value))
            }
        }

        var rowIdx = 0
        while rowIdx < preambleRows.count {
            let row = preambleRows[rowIdx]
            let indexed: [(col: Int, text: String)] = row.enumerated().compactMap { idx, val in
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : (idx, trimmed)
            }
            if indexed.isEmpty {
                rowIdx += 1
                continue
            }

            // Pattern B: Single-cell or multi-cell "Label : Value" pairs
            var remaining: [(col: Int, text: String)] = []
            for item in indexed {
                if let (k, v) = splitColonPair(item.text) {
                    recordField(key: k, value: v)
                } else {
                    remaining.append(item)
                }
            }

            // Pattern D: Single-cell statement title (e.g. "카카오뱅크 거래내역", "토스뱅크 거래내역서")
            if remaining.count == 1 && indexed.count == 1 {
                let candidate = remaining[0].text
                if statementTitle == nil && !allKnownMetadataLabels.contains(normalizeMetaKey(candidate)) {
                    statementTitle = candidate
                    rowIdx += 1
                    continue
                }
            }

            // Pattern C: Vertical header-row of >= 2 known labels with values in the next row at same columns
            if remaining.count >= 2 && remaining.allSatisfy({ isKnownMetadataLabel($0.text) }) {
                if rowIdx + 1 < preambleRows.count {
                    let nextRow = preambleRows[rowIdx + 1]
                    var matchedAny = false
                    for item in remaining {
                        if item.col < nextRow.count {
                            let val = nextRow[item.col].trimmingCharacters(in: .whitespacesAndNewlines)
                            if !val.isEmpty && !isKnownMetadataLabel(val) {
                                recordField(key: item.text, value: val)
                                matchedAny = true
                            }
                        }
                    }
                    if matchedAny {
                        rowIdx += 2
                        continue
                    }
                }
            }

            // Pattern A: Horizontal adjacent label -> value pairs (bridges merged empty cells)
            var cursor = 0
            while cursor < remaining.count {
                let current = remaining[cursor]
                if cursor + 1 < remaining.count {
                    let next = remaining[cursor + 1]
                    if isKnownMetadataLabel(current.text) && !isKnownMetadataLabel(next.text) {
                        recordField(key: current.text, value: next.text)
                        cursor += 2
                        continue
                    }
                    if remaining.count % 2 == 0
                        && looksLikeGenericLabel(current.text)
                        && !isKnownMetadataLabel(next.text)
                    {
                        recordField(key: current.text, value: next.text)
                        cursor += 2
                        continue
                    }
                }
                cursor += 1
            }

            rowIdx += 1
        }

        // Map fields to canonical AccountMetadata properties
        var bankName = bank.displayName
        var holderName: String?
        var accountNumber: String?
        var accountName: String?
        var queryPeriod: String?
        var issuedAt: String?
        var currentBalance: String?
        var currency: String?

        for f in fields {
            let norm = normalizeMetaKey(f.key)
            if holderName == nil && holderLabels.contains(norm) {
                holderName = f.value
            } else if accountNumber == nil && accountNumberLabels.contains(norm) {
                accountNumber = f.value
            } else if accountName == nil && accountNameLabels.contains(norm) {
                accountName = f.value
            } else if queryPeriod == nil && queryPeriodLabels.contains(norm) {
                queryPeriod = f.value
            } else if issuedAt == nil && issuedAtLabels.contains(norm) {
                issuedAt = f.value
            } else if currentBalance == nil && balanceLabels.contains(norm) {
                currentBalance = f.value
            } else if currency == nil && currencyLabels.contains(norm) {
                currency = f.value
            } else if bankNameLabels.contains(norm) && !f.value.isEmpty {
                bankName = f.value
            }
        }

        return AccountMetadata(
            statementTitle: statementTitle,
            bankName: bankName,
            holderName: holderName,
            accountNumber: accountNumber,
            accountName: accountName,
            queryPeriod: queryPeriod,
            issuedAt: issuedAt,
            currentBalance: currentBalance,
            currency: currency,
            fields: fields
        )
    }

    private static func cleanLabel(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasSuffix(":") || out.hasSuffix("：") {
            out.removeLast()
            out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    private static func normalizeMetaKey(_ s: String) -> String {
        let cleaned = cleanLabel(s)
        return cleaned.unicodeScalars
            .filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "[" && $0 != "]" && $0 != "·" && $0 != "-" }
            .map(String.init)
            .joined()
            .lowercased()
    }

    private static func isKnownMetadataLabel(_ s: String) -> Bool {
        let norm = normalizeMetaKey(s)
        guard !norm.isEmpty else { return false }
        return allKnownMetadataLabels.contains(norm)
    }

    private static func looksLikeGenericLabel(_ s: String) -> Bool {
        let cleaned = cleanLabel(s)
        guard !cleaned.isEmpty, cleaned.count <= 16 else { return false }
        // Reject pure numbers, dates, or long sentences
        if looksLikeDateTime(cleaned) || parseAmount(cleaned) != nil { return false }
        return cleaned.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    private static func splitColonPair(_ s: String) -> (String, String)? {
        // Avoid splitting timestamps like "2026.09.01 12:30:00"
        guard !looksLikeDateTime(s) else { return nil }
        guard let colonIdx = s.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let left = cleanLabel(String(s[..<colonIdx]))
        let right = String(s[s.index(after: colonIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty, left.count <= 20 else { return nil }
        guard left.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return nil }
        // Don't split URLs
        if right.hasPrefix("//") { return nil }
        return (left, right)
    }

    private static func cell(_ row: [String], _ idx: Int) -> String {
        guard idx >= 0 && idx < row.count else { return "" }
        return row[idx].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonEmpty(_ s: String) -> String? {
        s.isEmpty ? nil : s
    }

    private static func looksLikeDateTime(_ s: String) -> Bool {
        // Matches yyyy.MM.dd or yyyy-MM-dd or yyyy/MM/dd (with optional time)
        guard s.count >= 10 else { return false }
        let chars = Array(s)
        guard chars[0].isNumber, chars[1].isNumber, chars[2].isNumber, chars[3].isNumber else { return false }
        let sep = chars[4]
        guard sep == "." || sep == "-" || sep == "/" else { return false }
        return chars[5].isNumber && chars[6].isNumber && chars[7] == sep && chars[8].isNumber && chars[9].isNumber
    }

    private static func parseAmount(_ raw: String) -> Int64? {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "원", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if let v = Int64(cleaned) {
            return v
        }
        if let d = Double(cleaned), d.isFinite, floor(d) == d {
            return Int64(d)
        }
        return nil
    }

    private static func firstNonEmptyRow(in rows: [[String]]) -> [String] {
        rows.first { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } } ?? []
    }
}
