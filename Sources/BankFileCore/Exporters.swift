import Foundation

/// Serializes a `BankDocument` into JSON, CSV, YAML, or Markdown (GFM),
/// supporting both normalized transaction output and raw sheet output.
public enum BankExporter {
    public struct Options: Sendable {
        public var mode: ParseMode
        public var sheetIndex: Int
        public var includeUTF8BOM: Bool

        public init(
            mode: ParseMode = .normalized,
            sheetIndex: Int = 0,
            includeUTF8BOM: Bool = false
        ) {
            self.mode = mode
            self.sheetIndex = sheetIndex
            self.includeUTF8BOM = includeUTF8BOM
        }
    }

    public static func export(
        document: BankDocument,
        format: ExportFormat,
        options: Options = Options()
    ) throws -> String {
        let effectiveMode: ParseMode = (options.mode == .normalized && document.transactions.isEmpty && !document.rawSheets.isEmpty)
            ? .raw
            : options.mode

        switch format {
        case .json:
            return try exportJSON(document: document, mode: effectiveMode)
        case .csv:
            return exportCSV(document: document, mode: effectiveMode, sheetIndex: options.sheetIndex, includeBOM: options.includeUTF8BOM)
        case .yaml:
            return exportYAML(document: document, mode: effectiveMode)
        case .md:
            return exportMarkdown(document: document, mode: effectiveMode, sheetIndex: options.sheetIndex)
        }
    }

    // MARK: - JSON

    private struct NormalizedJSONPayload: Encodable {
        let bank: String
        let bankDisplayName: String
        let fileName: String
        let sheetName: String
        let encryption: EncryptionMetadata
        let account: AccountMetadata
        let summary: BankSummary
        let transactions: [BankTransaction]
        let unresolvedRows: [Int]
    }

    private struct RawJSONPayload: Encodable {
        let bank: String
        let fileName: String
        let encryption: EncryptionMetadata
        let account: AccountMetadata
        let sheets: [RawSheet]
    }

    private static func exportJSON(document: BankDocument, mode: ParseMode) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        switch mode {
        case .normalized:
            let payload = NormalizedJSONPayload(
                bank: document.bank.rawValue,
                bankDisplayName: document.bank.displayName,
                fileName: document.fileName,
                sheetName: document.sheetName,
                encryption: document.encryption,
                account: document.account,
                summary: document.summary,
                transactions: document.transactions,
                unresolvedRows: document.unresolvedRows
            )
            data = try encoder.encode(payload)
        case .raw:
            let payload = RawJSONPayload(
                bank: document.bank.rawValue,
                fileName: document.fileName,
                encryption: document.encryption,
                account: document.account,
                sheets: document.rawSheets
            )
            data = try encoder.encode(payload)
        }
        return (String(data: data, encoding: .utf8) ?? "{}") + "\n"
    }

    // MARK: - CSV (RFC 4180)

    private static func exportCSV(
        document: BankDocument,
        mode: ParseMode,
        sheetIndex: Int,
        includeBOM: Bool
    ) -> String {
        var lines: [String] = []
        switch mode {
        case .normalized:
            let extraKeys = collectExtraKeys(document.transactions)
            var headers = [
                "id", "date", "direction", "transaction_type",
                "amount", "signed_amount", "balance",
                "merchant", "counterparty", "account", "memo", "source_row",
            ]
            headers.append(contentsOf: extraKeys)
            lines.append(headers.map(csvEscape).joined(separator: ","))

            for tx in document.transactions {
                var cols: [String] = [
                    String(tx.id),
                    tx.date,
                    tx.direction.rawValue,
                    tx.transactionType ?? "",
                    String(tx.amount),
                    String(tx.signedAmount),
                    tx.balance.map(String.init) ?? "",
                    tx.merchant,
                    tx.counterparty ?? "",
                    tx.account ?? "",
                    tx.memo ?? "",
                    String(tx.sourceRow),
                ]
                for key in extraKeys {
                    cols.append(tx.extra[key] ?? "")
                }
                lines.append(cols.map(csvEscape).joined(separator: ","))
            }
        case .raw:
            let sheet = selectSheet(document.rawSheets, index: sheetIndex)
            let maxCols = sheet?.rows.map(\.count).max() ?? 0
            for row in sheet?.rows ?? [] {
                var padded = row
                if padded.count < maxCols {
                    padded.append(contentsOf: repeatElement("", count: maxCols - padded.count))
                }
                lines.append(padded.map(csvEscape).joined(separator: ","))
            }
        }
        let body = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        return includeBOM ? "\u{FEFF}" + body : body
    }

    private static func csvEscape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            let doubled = field.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(doubled)\""
        }
        return field
    }

    // MARK: - YAML (YAML 1.2)

    private static func exportYAML(document: BankDocument, mode: ParseMode) -> String {
        var lines: [String] = []
        lines.append("bank: \(yamlScalar(document.bank.rawValue))")
        lines.append("bankDisplayName: \(yamlScalar(document.bank.displayName))")
        lines.append("fileName: \(yamlScalar(document.fileName))")
        lines.append("sheetName: \(yamlScalar(document.sheetName))")
        lines.append("encryption:")
        lines.append("  isEncrypted: \(document.encryption.isEncrypted ? "true" : "false")")
        lines.append("  scheme: \(yamlScalar(document.encryption.scheme.rawValue))")
        if let cipher = document.encryption.cipherAlgorithm {
            lines.append("  cipherAlgorithm: \(yamlScalar(cipher))")
        }
        if let hash = document.encryption.hashAlgorithm {
            lines.append("  hashAlgorithm: \(yamlScalar(hash))")
        }
        if let bits = document.encryption.keyBits {
            lines.append("  keyBits: \(bits)")
        }

        let acc = document.account
        lines.append("account:")
        lines.append("  bankName: \(yamlScalar(acc.bankName))")
        if let title = acc.statementTitle { lines.append("  statementTitle: \(yamlScalar(title))") }
        if let holder = acc.holderName { lines.append("  holderName: \(yamlScalar(holder))") }
        if let num = acc.accountNumber { lines.append("  accountNumber: \(yamlScalar(num))") }
        if let name = acc.accountName { lines.append("  accountName: \(yamlScalar(name))") }
        if let period = acc.queryPeriod { lines.append("  queryPeriod: \(yamlScalar(period))") }
        if let issued = acc.issuedAt { lines.append("  issuedAt: \(yamlScalar(issued))") }
        if let bal = acc.currentBalance { lines.append("  currentBalance: \(yamlScalar(bal))") }
        if let cur = acc.currency { lines.append("  currency: \(yamlScalar(cur))") }
        if !acc.fields.isEmpty {
            lines.append("  fields:")
            for f in acc.fields {
                lines.append("    - key: \(yamlScalar(f.key))")
                lines.append("      value: \(yamlScalar(f.value))")
            }
        }

        switch mode {
        case .normalized:
            let s = document.summary
            lines.append("summary:")
            lines.append("  totalCount: \(s.totalCount)")
            lines.append("  incomeCount: \(s.incomeCount)")
            lines.append("  expenseCount: \(s.expenseCount)")
            lines.append("  unknownCount: \(s.unknownCount)")
            lines.append("  totalIncome: \(s.totalIncome)")
            lines.append("  totalExpense: \(s.totalExpense)")
            lines.append("  netAmount: \(s.netAmount)")
            lines.append("  startDate: \(s.startDate.map(yamlScalar) ?? "null")")
            lines.append("  endDate: \(s.endDate.map(yamlScalar) ?? "null")")

            if document.transactions.isEmpty {
                lines.append("transactions: []")
            } else {
                lines.append("transactions:")
                for tx in document.transactions {
                    lines.append("  - id: \(tx.id)")
                    lines.append("    date: \(yamlScalar(tx.date))")
                    lines.append("    direction: \(yamlScalar(tx.direction.rawValue))")
                    if let txType = tx.transactionType {
                        lines.append("    transactionType: \(yamlScalar(txType))")
                    }
                    lines.append("    amount: \(tx.amount)")
                    lines.append("    signedAmount: \(tx.signedAmount)")
                    if let bal = tx.balance {
                        lines.append("    balance: \(bal)")
                    }
                    lines.append("    merchant: \(yamlScalar(tx.merchant))")
                    if let cp = tx.counterparty {
                        lines.append("    counterparty: \(yamlScalar(cp))")
                    }
                    if let acc = tx.account {
                        lines.append("    account: \(yamlScalar(acc))")
                    }
                    if let memo = tx.memo {
                        lines.append("    memo: \(yamlScalar(memo))")
                    }
                    lines.append("    sourceRow: \(tx.sourceRow)")
                    if !tx.extra.isEmpty {
                        lines.append("    extra:")
                        for key in tx.extra.keys.sorted() {
                            if let val = tx.extra[key] {
                                lines.append("      \(yamlKey(key)): \(yamlScalar(val))")
                            }
                        }
                    }
                }
            }
        case .raw:
            if document.rawSheets.isEmpty {
                lines.append("sheets: []")
            } else {
                lines.append("sheets:")
                for sheet in document.rawSheets {
                    lines.append("  - name: \(yamlScalar(sheet.name))")
                    if sheet.rows.isEmpty {
                        lines.append("    rows: []")
                    } else {
                        lines.append("    rows:")
                        for row in sheet.rows {
                            let rendered = row.map(yamlScalar).joined(separator: ", ")
                            lines.append("      - [\(rendered)]")
                        }
                    }
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func yamlKey(_ key: String) -> String {
        let safe = !key.isEmpty && key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return safe ? key : yamlQuoted(key)
    }

    private static func yamlScalar(_ value: String) -> String {
        if value.isEmpty { return "\"\"" }
        let lower = value.lowercased()
        let reserved: Set<String> = ["true", "false", "null", "~", "yes", "no", "on", "off", ".nan", ".inf", "-.inf"]
        let needsQuoting = reserved.contains(lower)
            || value.first == " " || value.last == " "
            || value.first == "-" || value.first == "?" || value.first == ":"
            || value.first == "@" || value.first == "`" || value.first == "&"
            || value.first == "*" || value.first == "!" || value.first == "|"
            || value.first == ">" || value.first == "'" || value.first == "\""
            || value.first == "%" || value.first == "#" || value.first == "["
            || value.first == "{" || value.first == ","
            || value.contains(": ") || value.contains(" #")
            || value.contains("\n") || value.contains("\r") || value.contains("\t")
            || value.contains("\"") || value.contains("\\")
            || value.contains("[") || value.contains("]")
            || value.contains("{") || value.contains("}")
            || value.contains(",")
            || Double(value) != nil
        return needsQuoting ? yamlQuoted(value) : value
    }

    private static func yamlQuoted(_ value: String) -> String {
        var out = "\""
        for ch in value {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        out += "\""
        return out
    }

    // MARK: - Markdown (GFM)

    private static func exportMarkdown(
        document: BankDocument,
        mode: ParseMode,
        sheetIndex: Int
    ) -> String {
        var lines: [String] = []
        lines.append("# \(mdEscape(document.bank.displayName)) — \(mdEscape(document.fileName))")
        lines.append("")

        switch mode {
        case .normalized:
            let acc = document.account
            if let holder = acc.holderName { lines.append("- **예금주**: \(mdEscape(holder))") }
            if let num = acc.accountNumber { lines.append("- **계좌번호**: `\(mdEscape(num))`") }
            if let name = acc.accountName { lines.append("- **계좌명/상품명**: \(mdEscape(name))") }
            if let period = acc.queryPeriod { lines.append("- **조회기간**: \(mdEscape(period))") }
            if let issued = acc.issuedAt { lines.append("- **조회/발급일시**: \(mdEscape(issued))") }
            if let bal = acc.currentBalance { lines.append("- **현재잔액**: \(mdEscape(bal))") }

            let s = document.summary
            lines.append("- **시트**: \(mdEscape(document.sheetName))")
            lines.append("- **건수**: \(s.totalCount)건 (입금 \(s.incomeCount)건 / 출금 \(s.expenseCount)건)")
            if let start = s.startDate, let end = s.endDate {
                lines.append("- **기간**: \(start) ~ \(end)")
            }
            lines.append("- **총 입금**: \(formatKRW(s.totalIncome))")
            lines.append("- **총 출금**: \(formatKRW(s.totalExpense))")
            lines.append("- **순액**: \(formatKRW(s.netAmount))")
            lines.append("")

            let hasBalance = document.transactions.contains { $0.balance != nil }
            let hasType = document.transactions.contains { !($0.transactionType ?? "").isEmpty }
            let hasAccount = document.transactions.contains { !($0.account ?? "").isEmpty }
            let hasMemo = document.transactions.contains { !($0.memo ?? "").isEmpty }

            var headers = ["거래일시", "구분"]
            var aligns = ["---", "---"]
            if hasType { headers.append("유형"); aligns.append("---") }
            headers.append("거래금액"); aligns.append("---:")
            if hasBalance { headers.append("거래후잔액"); aligns.append("---:") }
            headers.append("내용/적요"); aligns.append("---")
            if hasAccount { headers.append("계좌번호"); aligns.append("---") }
            if hasMemo { headers.append("메모"); aligns.append("---") }

            lines.append("| " + headers.map(mdEscape).joined(separator: " | ") + " |")
            lines.append("| " + aligns.joined(separator: " | ") + " |")

            for tx in document.transactions {
                var cols = [tx.date, tx.direction.displayName]
                if hasType { cols.append(tx.transactionType ?? "") }
                cols.append(formatSignedAmount(tx.signedAmount))
                if hasBalance { cols.append(tx.balance.map(formatNumber) ?? "") }
                cols.append(tx.merchant)
                if hasAccount { cols.append(tx.account ?? "") }
                if hasMemo { cols.append(tx.memo ?? "") }
                lines.append("| " + cols.map(mdEscape).joined(separator: " | ") + " |")
            }

        case .raw:
            let sheet = selectSheet(document.rawSheets, index: sheetIndex)
            let nonEmptyRows = (sheet?.rows ?? []).filter { !$0.allSatisfy(\.isEmpty) }
            if let sheet {
                lines.append("- **시트**: \(mdEscape(sheet.name)) (\(nonEmptyRows.count)행)")
                lines.append("")
            }
            let maxCols = nonEmptyRows.map(\.count).max() ?? 0
            if maxCols > 0, let first = nonEmptyRows.first {
                let headerRow = pad(first, to: maxCols)
                lines.append("| " + headerRow.map(mdEscape).joined(separator: " | ") + " |")
                lines.append("| " + Array(repeating: "---", count: maxCols).joined(separator: " | ") + " |")
                for row in nonEmptyRows.dropFirst() {
                    lines.append("| " + pad(row, to: maxCols).map(mdEscape).joined(separator: " | ") + " |")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func mdEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    private static func pad(_ row: [String], to count: Int) -> [String] {
        if row.count >= count { return row }
        return row + Array(repeating: "", count: count - row.count)
    }

    private static func selectSheet(_ sheets: [RawSheet], index: Int) -> RawSheet? {
        guard !sheets.isEmpty else { return nil }
        let safeIndex = max(0, min(index, sheets.count - 1))
        return sheets[safeIndex]
    }

    private static func collectExtraKeys(_ transactions: [BankTransaction]) -> [String] {
        var set = Set<String>()
        for tx in transactions {
            for k in tx.extra.keys { set.insert(k) }
        }
        return set.sorted()
    }

    public static func formatNumber(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    public static func formatSignedAmount(_ value: Int64) -> String {
        if value > 0 { return "+\(formatNumber(value))" }
        return formatNumber(value)
    }

    public static func formatKRW(_ value: Int64) -> String {
        "\(formatNumber(value))원"
    }
}
