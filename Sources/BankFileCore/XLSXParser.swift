import Foundation

/// Pure Swift OOXML (.xlsx) workbook parser using `ZipReader` + `Foundation.XMLParser`.
/// Resolves workbook sheets, shared strings (including rich text), date number formats,
/// and sparse column coordinates (`A1`, `B9`, `AA12`, ...).
public enum XLSXParser {
    public static func parseWorkbook(zipData: Data) throws -> [RawSheet] {
        let zip = try ZipReader(data: zipData)

        let sharedStrings: [String]
        if let sstData = try zip.readEntry(named: "xl/sharedStrings.xml") {
            sharedStrings = try SharedStringsParser.parse(data: sstData)
        } else {
            sharedStrings = []
        }

        let dateStyleIndices: Set<Int>
        if let stylesData = try zip.readEntry(named: "xl/styles.xml") {
            dateStyleIndices = StylesParser.parseDateStyleIndices(data: stylesData)
        } else {
            dateStyleIndices = []
        }

        let sheetDescriptors = try resolveSheets(zip: zip)
        guard !sheetDescriptors.isEmpty else {
            throw BankFileError.corruptFile("워크북에 시트가 없습니다.")
        }

        var result: [RawSheet] = []
        for desc in sheetDescriptors {
            guard let sheetData = try zip.readEntry(named: desc.path) else {
                continue
            }
            let rows = try WorksheetParser.parse(
                data: sheetData,
                sharedStrings: sharedStrings,
                dateStyleIndices: dateStyleIndices
            )
            result.append(RawSheet(name: desc.name, rows: rows))
        }

        guard !result.isEmpty else {
            throw BankFileError.corruptFile("읽을 수 있는 워크시트가 없습니다.")
        }
        return result
    }

    // MARK: - Sheet Resolution

    private struct SheetDescriptor {
        let name: String
        let path: String
    }

    private static func resolveSheets(zip: ZipReader) throws -> [SheetDescriptor] {
        guard let wbData = try zip.readEntry(named: "xl/workbook.xml") else {
            // Fallback to xl/worksheets/sheet1.xml if workbook.xml is absent
            if zip.entryNames.contains("xl/worksheets/sheet1.xml") {
                return [SheetDescriptor(name: "Sheet1", path: "xl/worksheets/sheet1.xml")]
            }
            throw BankFileError.corruptFile("xl/workbook.xml을 찾을 수 없습니다.")
        }

        let wbSheets = WorkbookXMLParser.parse(data: wbData)
        let rels: [String: String]
        if let relsData = try zip.readEntry(named: "xl/_rels/workbook.xml.rels") {
            rels = RelsXMLParser.parse(data: relsData)
        } else {
            rels = [:]
        }

        var resolved: [SheetDescriptor] = []
        for (idx, sheet) in wbSheets.enumerated() {
            let target: String
            if let relId = sheet.relId, let rawTarget = rels[relId] {
                if rawTarget.hasPrefix("/") {
                    target = String(rawTarget.dropFirst())
                } else if rawTarget.hasPrefix("xl/") {
                    target = rawTarget
                } else {
                    target = "xl/" + rawTarget
                }
            } else {
                target = "xl/worksheets/sheet\(idx + 1).xml"
            }
            resolved.append(SheetDescriptor(name: sheet.name, path: target))
        }
        return resolved
    }

    // MARK: - XML Parsers

    private final class WorkbookXMLParser: NSObject, XMLParserDelegate {
        struct Entry {
            let name: String
            let relId: String?
        }

        private var sheets: [Entry] = []

        static func parse(data: Data) -> [Entry] {
            let parser = XMLParser(data: data)
            let delegate = WorkbookXMLParser()
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            _ = parser.parse()
            return delegate.sheets
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "sheet", let name = attributeDict["name"] {
                let relId = attributeDict["r:id"] ?? attributeDict["id"]
                sheets.append(Entry(name: name, relId: relId))
            }
        }
    }

    private final class RelsXMLParser: NSObject, XMLParserDelegate {
        private var map: [String: String] = [:]

        static func parse(data: Data) -> [String: String] {
            let parser = XMLParser(data: data)
            let delegate = RelsXMLParser()
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            _ = parser.parse()
            return delegate.map
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "Relationship",
               let id = attributeDict["Id"],
               let target = attributeDict["Target"]
            {
                map[id] = target
            }
        }
    }

    private final class SharedStringsParser: NSObject, XMLParserDelegate {
        private var strings: [String] = []
        private var inSI = false
        private var inT = false
        private var currentSI = ""

        static func parse(data: Data) throws -> [String] {
            let parser = XMLParser(data: data)
            let delegate = SharedStringsParser()
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            guard parser.parse() else {
                throw BankFileError.corruptFile("sharedStrings.xml 파싱 실패")
            }
            return delegate.strings
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "si" {
                inSI = true
                currentSI = ""
            } else if local == "t", inSI {
                inT = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inSI && inT {
                currentSI.append(string)
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "t" {
                inT = false
            } else if local == "si" {
                strings.append(currentSI)
                inSI = false
                currentSI = ""
            }
        }
    }

    private final class StylesParser: NSObject, XMLParserDelegate {
        private var customDateFormatIds = Set<Int>()
        private var inCellXfs = false
        private var xfIndex = 0
        private var dateStyleIndices = Set<Int>()

        // Standard Excel built-in date/time numFmtIds
        private static let builtInDateIds: Set<Int> = [14, 15, 16, 17, 18, 19, 20, 21, 22, 45, 46, 47]

        static func parseDateStyleIndices(data: Data) -> Set<Int> {
            let parser = XMLParser(data: data)
            let delegate = StylesParser()
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            _ = parser.parse()
            return delegate.dateStyleIndices
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "numFmt",
               let idStr = attributeDict["numFmtId"], let id = Int(idStr),
               let code = attributeDict["formatCode"]
            {
                if Self.looksLikeDateFormat(code) {
                    customDateFormatIds.insert(id)
                }
            } else if local == "cellXfs" {
                inCellXfs = true
                xfIndex = 0
            } else if local == "xf", inCellXfs {
                if let numFmtStr = attributeDict["numFmtId"], let numFmtId = Int(numFmtStr) {
                    if Self.builtInDateIds.contains(numFmtId) || customDateFormatIds.contains(numFmtId) {
                        dateStyleIndices.insert(xfIndex)
                    }
                }
                xfIndex += 1
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "cellXfs" {
                inCellXfs = false
            }
        }

        private static func looksLikeDateFormat(_ code: String) -> Bool {
            // Strip quoted literals and [color/locale] brackets
            var cleaned = ""
            var inQuotes = false
            var inBracket = false
            for ch in code.lowercased() {
                if ch == "\"" { inQuotes.toggle(); continue }
                if inQuotes { continue }
                if ch == "[" { inBracket = true; continue }
                if ch == "]" { inBracket = false; continue }
                if inBracket { continue }
                cleaned.append(ch)
            }
            return cleaned.contains("yy") || cleaned.contains("mm") || cleaned.contains("dd")
                || (cleaned.contains("hh") && cleaned.contains("ss"))
        }
    }

    private final class WorksheetParser: NSObject, XMLParserDelegate {
        private let sharedStrings: [String]
        private let dateStyleIndices: Set<Int>

        private var rows: [[String]] = []
        private var currentRowNumber: Int = 0
        private var currentRowCells: [Int: String] = [:]
        private var maxColInCurrentRow: Int = -1

        private var inRow = false
        private var inCell = false
        private var inValue = false
        private var inInlineString = false
        private var inInlineText = false

        private var currentCellCol: Int = 0
        private var nextAutoCol: Int = 0
        private var currentCellType: String = ""
        private var currentCellStyle: Int?
        private var currentText = ""

        init(sharedStrings: [String], dateStyleIndices: Set<Int>) {
            self.sharedStrings = sharedStrings
            self.dateStyleIndices = dateStyleIndices
        }

        static func parse(
            data: Data,
            sharedStrings: [String],
            dateStyleIndices: Set<Int>
        ) throws -> [[String]] {
            let parser = XMLParser(data: data)
            let delegate = WorksheetParser(sharedStrings: sharedStrings, dateStyleIndices: dateStyleIndices)
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            guard parser.parse() else {
                throw BankFileError.corruptFile("워크시트 XML 파싱 실패")
            }
            return delegate.rows
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            switch local {
            case "row":
                inRow = true
                currentRowCells.removeAll(keepingCapacity: true)
                maxColInCurrentRow = -1
                nextAutoCol = 0
                if let rStr = attributeDict["r"], let r = Int(rStr), r > 0 {
                    // Pad skipped empty rows so 1-based row indices remain accurate
                    while rows.count < r - 1 {
                        rows.append([])
                    }
                    currentRowNumber = r
                } else {
                    currentRowNumber = rows.count + 1
                }
            case "c" where inRow:
                inCell = true
                currentCellType = attributeDict["t"] ?? ""
                currentCellStyle = attributeDict["s"].flatMap(Int.init)
                currentText = ""
                if let ref = attributeDict["r"], let col = Self.columnIndex(fromCellRef: ref) {
                    currentCellCol = col
                    nextAutoCol = col + 1
                } else {
                    currentCellCol = nextAutoCol
                    nextAutoCol += 1
                }
            case "v" where inCell:
                inValue = true
                currentText = ""
            case "is" where inCell:
                inInlineString = true
                currentText = ""
            case "t" where inInlineString:
                inInlineText = true
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inValue || inInlineText {
                currentText.append(string)
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            switch local {
            case "t" where inInlineString:
                inInlineText = false
            case "is" where inCell:
                inInlineString = false
            case "v" where inCell:
                inValue = false
            case "c" where inCell:
                let resolved = resolveCellValue()
                if !resolved.isEmpty {
                    currentRowCells[currentCellCol] = resolved
                    if currentCellCol > maxColInCurrentRow {
                        maxColInCurrentRow = currentCellCol
                    }
                }
                inCell = false
            case "row" where inRow:
                if maxColInCurrentRow >= 0 {
                    var rowArr = [String](repeating: "", count: maxColInCurrentRow + 1)
                    for (col, val) in currentRowCells {
                        rowArr[col] = val
                    }
                    rows.append(rowArr)
                } else {
                    rows.append([])
                }
                inRow = false
            default:
                break
            }
        }

        private func resolveCellValue() -> String {
            switch currentCellType {
            case "s":
                if let idx = Int(currentText.trimmingCharacters(in: .whitespacesAndNewlines)),
                   idx >= 0 && idx < sharedStrings.count
                {
                    return sharedStrings[idx]
                }
                return ""
            case "inlineStr", "str", "e":
                return currentText
            case "b":
                return currentText.trimmingCharacters(in: .whitespacesAndNewlines) == "1" ? "TRUE" : "FALSE"
            default:
                let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return "" }
                if let style = currentCellStyle,
                   dateStyleIndices.contains(style),
                   let serial = Double(trimmed)
                {
                    return Self.formatExcelSerialDate(serial)
                }
                if let d = Double(trimmed), d.isFinite, floor(d) == d, abs(d) < 9_007_199_254_740_992 {
                    return String(Int64(d))
                }
                return trimmed
            }
        }

        private static func columnIndex(fromCellRef ref: String) -> Int? {
            var value = 0
            var foundLetter = false
            for scalar in ref.unicodeScalars {
                if scalar.value >= 65 && scalar.value <= 90 { // 'A'..'Z'
                    foundLetter = true
                    value = value * 26 + Int(scalar.value - 64)
                } else if scalar.value >= 97 && scalar.value <= 122 { // 'a'..'z'
                    foundLetter = true
                    value = value * 26 + Int(scalar.value - 96)
                } else {
                    break
                }
            }
            return foundLetter ? (value - 1) : nil
        }

        private static func formatExcelSerialDate(_ serial: Double) -> String {
            // Excel 1900 date system (with Lotus 1-2-3 leap year bug offset -> 1899-12-30)
            let seconds = serial * 86_400.0
            let epoch = Date(timeIntervalSince1970: -2_209_161_600) // 1899-12-30T00:00:00Z
            let date = epoch.addingTimeInterval(seconds)
            let cal = Calendar(identifier: .gregorian)
            var utc = cal
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let comps = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            return String(
                format: "%04d.%02d.%02d %02d:%02d:%02d",
                comps.year ?? 0,
                comps.month ?? 0,
                comps.day ?? 0,
                comps.hour ?? 0,
                comps.minute ?? 0,
                comps.second ?? 0
            )
        }
    }
}
