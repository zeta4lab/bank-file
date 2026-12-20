import AppKit
import BankFileCore
import Foundation
import Observation
import UniformTypeIdentifiers

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case transactions = "거래내역 표"
    case rawSheet = "원본 시트"
    case exportPreview = "변환 미리보기"

    var id: String { rawValue }
}

enum DirectionFilter: String, CaseIterable, Identifiable {
    case all = "전체"
    case income = "입금"
    case expense = "출금"

    var id: String { rawValue }
}

@MainActor
@Observable
final class BankFileViewModel {
    var document: BankDocument?
    var pendingURL: URL?
    var pendingInspection: FileInspection?
    var showPasswordSheet = false
    var passwordError: String?
    private(set) var savedPasswordIDs: [String] = []
    var errorMessage: String?
    var statusMessage: String?

    private let keychain = MacOSKeychainStore()

    var selectedTab: WorkspaceTab = .transactions
    var searchText = ""
    var directionFilter: DirectionFilter = .all
    var selectedSheetIndex = 0
    var previewFormat: ExportFormat = .json
    var previewMode: ParseMode = .normalized
    var csvIncludeBOM = false
    var previewShowAllRows = false
    var previewWrapLines = false

    static let previewRowLimit = 100

    private struct PreviewCacheKey: Equatable {
        let fileName: String
        let txCount: Int
        let format: ExportFormat
        let mode: ParseMode
        let sheetIndex: Int
        let showAll: Bool
        let csvBOM: Bool
    }

    private var cachedPreviewKey: PreviewCacheKey?
    private var cachedPreviewText = ""
    private var cachedPreviewLineCount = 0
    private var cachedPreviewByteCount = 0

    var sortOrder: [KeyPathComparator<BankTransaction>] = [
        KeyPathComparator(\.id, order: .forward),
    ]

    var filteredTransactions: [BankTransaction] {
        guard let doc = document else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = doc.transactions.filter { tx in
            switch directionFilter {
            case .all: break
            case .income: if tx.direction != .income { return false }
            case .expense: if tx.direction != .expense { return false }
            }
            guard !query.isEmpty else { return true }
            if tx.date.lowercased().contains(query) { return true }
            if tx.merchant.lowercased().contains(query) { return true }
            if (tx.transactionType ?? "").lowercased().contains(query) { return true }
            if (tx.memo ?? "").lowercased().contains(query) { return true }
            if (tx.account ?? "").lowercased().contains(query) { return true }
            if (tx.counterparty ?? "").lowercased().contains(query) { return true }
            if String(tx.amount).contains(query) { return true }
            return false
        }
        return filtered.sorted(using: sortOrder)
    }

    var filteredSummary: BankSummary {
        BankSummary.compute(from: filteredTransactions)
    }

    var previewTotalRowCount: Int {
        guard let doc = document else { return 0 }
        let effectiveMode: ParseMode = (previewMode == .normalized && doc.transactions.isEmpty && !doc.rawSheets.isEmpty)
            ? .raw
            : previewMode
        switch effectiveMode {
        case .normalized:
            return doc.transactions.count
        case .raw:
            let idx = max(0, min(selectedSheetIndex, max(0, doc.rawSheets.count - 1)))
            return doc.rawSheets.indices.contains(idx) ? doc.rawSheets[idx].rows.count : 0
        }
    }

    var isPreviewTruncated: Bool {
        !previewShowAllRows && previewTotalRowCount > Self.previewRowLimit
    }

    var previewStatsText: String {
        _ = previewText
        let kb = Double(cachedPreviewByteCount) / 1024.0
        let sizeStr = kb >= 1024
            ? String(format: "%.2f MB", kb / 1024.0)
            : String(format: "%.1f KB", kb)
        return "\(cachedPreviewLineCount)줄 · \(sizeStr)"
    }

    var previewText: String {
        guard let doc = document else { return "" }
        let key = PreviewCacheKey(
            fileName: doc.fileName,
            txCount: doc.transactions.count,
            format: previewFormat,
            mode: previewMode,
            sheetIndex: selectedSheetIndex,
            showAll: previewShowAllRows,
            csvBOM: false
        )
        if cachedPreviewKey == key {
            return cachedPreviewText
        }

        let targetDoc: BankDocument
        if !previewShowAllRows && previewTotalRowCount > Self.previewRowLimit {
            let limitedTxs = Array(doc.transactions.prefix(Self.previewRowLimit))
            let limitedSheets = doc.rawSheets.map { sheet in
                RawSheet(name: sheet.name, rows: Array(sheet.rows.prefix(Self.previewRowLimit)))
            }
            targetDoc = BankDocument(
                bank: doc.bank,
                fileName: doc.fileName,
                sheetName: doc.sheetName,
                encryption: doc.encryption,
                account: doc.account,
                headers: doc.headers,
                summary: doc.summary,
                transactions: limitedTxs,
                rawSheets: limitedSheets,
                unresolvedRows: doc.unresolvedRows
            )
        } else {
            targetDoc = doc
        }

        let rendered: String
        do {
            rendered = try BankExporter.export(
                document: targetDoc,
                format: previewFormat,
                options: BankExporter.Options(
                    mode: previewMode,
                    sheetIndex: selectedSheetIndex,
                    includeUTF8BOM: false
                )
            )
        } catch {
            rendered = "변환 미리보기 오류: \(error.localizedDescription)"
        }

        cachedPreviewKey = key
        cachedPreviewText = rendered
        cachedPreviewByteCount = rendered.utf8.count
        cachedPreviewLineCount = rendered.reduce(into: 0) { count, ch in
            if ch == "\n" { count += 1 }
        }
        return rendered
    }

    func openFile(url: URL) {
        errorMessage = nil
        statusMessage = nil
        passwordError = nil

        do {
            let inspection = try BankFileLoader.inspect(url: url)
            if inspection.encryption.isEncrypted {
                pendingURL = url
                pendingInspection = inspection
                savedPasswordIDs = (try? keychain.listProfiles()) ?? []
                showPasswordSheet = true
            } else {
                try loadUnlocked(url: url, password: nil)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func submitPassword(_ password: String, saveToKeychain: Bool = false) {
        guard let url = pendingURL else { return }
        passwordError = nil
        do {
            try loadUnlocked(url: url, password: password)
            if saveToKeychain {
                do {
                    try keychain.set(password: password, profile: SavedPassword.id)
                } catch {
                    errorMessage = "파일은 열었지만 비밀번호를 저장하지 못했습니다. \(error.localizedDescription)"
                }
            }
            showPasswordSheet = false
            pendingURL = nil
            pendingInspection = nil
        } catch let err as BankFileError where err == .wrongPassword {
            passwordError = err.localizedDescription
        } catch {
            passwordError = error.localizedDescription
        }
    }

    func unlockWithKeychain() {
        guard let url = pendingURL else { return }
        passwordError = nil
        do {
            guard let id = SavedPassword.current(in: savedPasswordIDs),
                  let stored = try keychain.get(profile: id), !stored.isEmpty
            else {
                passwordError = "저장된 비밀번호가 없습니다."
                savedPasswordIDs = (try? keychain.listProfiles()) ?? []
                return
            }
            try loadUnlocked(url: url, password: stored)
            showPasswordSheet = false
            pendingURL = nil
            pendingInspection = nil
        } catch let err as BankFileError where err == .wrongPassword {
            passwordError = "Keychain에 저장된 비밀번호가 이 파일과 맞지 않습니다. 직접 입력해 주세요."
        } catch {
            passwordError = error.localizedDescription
        }
    }

    func cancelPasswordPrompt() {
        showPasswordSheet = false
        pendingURL = nil
        pendingInspection = nil
        passwordError = nil
    }

    func closeDocument() {
        document = nil
        pendingURL = nil
        pendingInspection = nil
        searchText = ""
        directionFilter = .all
        selectedSheetIndex = 0
        previewShowAllRows = false
        cachedPreviewKey = nil
        cachedPreviewText = ""
        cachedPreviewLineCount = 0
        cachedPreviewByteCount = 0
        errorMessage = nil
        statusMessage = "열린 문서를 메모리에서 비웠습니다."
    }

    func pickAndOpenFile() {
        let panel = NSOpenPanel()
        panel.title = "은행 거래내역 XLSX 파일 선택"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = []
        if let xlsx = UTType(filenameExtension: "xlsx") {
            types.append(xlsx)
        }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        if panel.runModal() == .OK, let url = panel.url {
            openFile(url: url)
        }
    }

    func exportToFile(format: ExportFormat, mode: ParseMode? = nil) {
        guard let doc = document else { return }
        let effectiveMode = mode ?? (selectedTab == .rawSheet ? .raw : previewMode)
        let rendered: String
        do {
            rendered = try BankExporter.export(
                document: doc,
                format: format,
                options: BankExporter.Options(
                    mode: effectiveMode,
                    sheetIndex: selectedSheetIndex,
                    includeUTF8BOM: format == .csv ? csvIncludeBOM : false
                )
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let baseName = URL(fileURLWithPath: doc.fileName).deletingPathExtension().lastPathComponent
        let panel = NSSavePanel()
        panel.title = "\(format.displayName) 내보내기"
        panel.nameFieldStringValue = "\(baseName).\(format.fileExtension)"
        if let ut = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [ut]
        }
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            guard let data = rendered.data(using: .utf8) else {
                throw BankFileError.corruptFile("UTF-8 인코딩 실패")
            }
            let fm = FileManager.default
            let tmp = dest.deletingLastPathComponent()
                .appendingPathComponent(".\(dest.lastPathComponent).tmp.\(UUID().uuidString)")
            guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw BankFileError.corruptFile("파일을 저장할 수 없습니다.")
            }
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: dest)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
            statusMessage = "\(format.displayName) 저장 완료: \(dest.lastPathComponent) (권한 0600)"
        } catch {
            errorMessage = "저장 실패: \(error.localizedDescription)"
        }
    }

    func copyToClipboard(format: ExportFormat) {
        guard let doc = document else { return }
        do {
            let text = try BankExporter.export(
                document: doc,
                format: format,
                options: BankExporter.Options(
                    mode: previewMode,
                    sheetIndex: selectedSheetIndex,
                    includeUTF8BOM: false
                )
            )
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            statusMessage = "\(format.displayName) 내용을 클립보드에 복사했습니다."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadUnlocked(url: URL, password: String?) throws {
        let doc = try BankFileLoader.load(url: url, password: password)
        self.document = doc
        self.searchText = ""
        self.directionFilter = .all
        self.selectedSheetIndex = 0
        self.previewShowAllRows = false
        self.cachedPreviewKey = nil
        self.cachedPreviewText = ""
        self.selectedTab = doc.transactions.isEmpty ? .rawSheet : .transactions
        self.previewMode = doc.transactions.isEmpty ? .raw : .normalized
        self.statusMessage = "\(doc.bank.displayName) · \(doc.transactions.isEmpty ? "\(doc.rawSheets.first?.rows.count ?? 0)행" : "\(doc.summary.totalCount)건") 로드 완료"
    }
}
