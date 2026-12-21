import BankFileCLICore
import BankFileCore
import Foundation
import Security
import XCTest

final class BankFileTests: XCTestCase {
    // MARK: - KakaoBank Agile Encryption End-to-End

    func testKakaoBankAgileDecryptParseAndExportAllFourFormats() throws {
        let rows: [[String]] = [
            ["카카오뱅크 거래내역"],
            [],
            ["거래일시", "구분", "거래금액", "거래 후 잔액", "거래구분", "내용", "메모"],
            ["2026.08.29 09:15:00", "출금", "-12,500", "987,500", "체크카드", "합성커피숍", "아메리카노, 샷추가"],
            ["2026.08.29 12:30:45", "입금", "50,000", "1,037,500", "이체", "홍길동", "점심 정산 | 분담"],
        ]
        let zip = SyntheticWorkbookFactory.makePlainXLSX(sheetName: "카카오뱅크 거래내역", rows: rows)
        let encrypted = SyntheticWorkbookFactory.encryptAgile(zipData: zip, password: "sample-pw-123")

        let meta = try MSOffCryptoDecryptor.inspect(encrypted)
        XCTAssertTrue(meta.isEncrypted)
        XCTAssertEqual(meta.scheme, .agile)
        XCTAssertEqual(meta.keyBits, 128)
        XCTAssertEqual(meta.hashAlgorithm, "SHA1")

        XCTAssertThrowsError(try BankFileLoader.load(data: encrypted, fileName: "kakao.xlsx", password: "wrong")) { err in
            XCTAssertEqual(err as? BankFileError, .wrongPassword)
        }
        XCTAssertThrowsError(try BankFileLoader.load(data: encrypted, fileName: "kakao.xlsx", password: nil)) { err in
            XCTAssertEqual(err as? BankFileError, .passwordRequired)
        }

        let doc = try BankFileLoader.load(data: encrypted, fileName: "kakao.xlsx", password: "sample-pw-123")
        XCTAssertEqual(doc.bank, .kakaobank)
        XCTAssertEqual(doc.transactions.count, 2)
        XCTAssertEqual(doc.summary.totalIncome, 50_000)
        XCTAssertEqual(doc.summary.totalExpense, 12_500)
        XCTAssertEqual(doc.summary.netAmount, 37_500)

        let jsonStr = try BankExporter.export(document: doc, format: .json)
        let decoded = try JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any]
        XCTAssertEqual(decoded?["bank"] as? String, "kakaobank")

        let csvStr = try BankExporter.export(document: doc, format: .csv)
        XCTAssertTrue(csvStr.contains("\"아메리카노, 샷추가\""))

        let yamlStr = try BankExporter.export(document: doc, format: .yaml)
        XCTAssertTrue(yamlStr.contains("bank: kakaobank"))
        XCTAssertTrue(yamlStr.contains("totalIncome: 50000"))

        let mdStr = try BankExporter.export(document: doc, format: .md)
        XCTAssertTrue(mdStr.contains("점심 정산 \\| 분담"))
    }

    // MARK: - TossBank Standard Encryption End-to-End

    func testTossBankStandardDecryptAndAmountSignDirection() throws {
        let rows: [[String]] = [
            [],
            ["", "거래 일시", "적요", "거래 유형", "거래기관", "계좌번호", "거래 금액", "거래후 잔액", "메모"],
            ["", "2026.08.15 18:20:11", "편의점결제", "체크카드", "토스뱅크", "100012345678", "-4500", "245500", "간식"],
            ["", "2026.09.06 08:00:00", "이자입금", "이자", "토스뱅크", "100012345678", "1200", "246700", "월이자"],
            ["", "2026.09.07 14:10:00", "서점결제", "체크카드", "토스뱅크", "100012345678", "-28000", "218700", "개발서적"],
        ]
        let zip = SyntheticWorkbookFactory.makePlainXLSX(sheetName: "토스뱅크 거래내역", rows: rows)
        let encrypted = SyntheticWorkbookFactory.encryptStandard(zipData: zip, password: "toss-secret")

        let doc = try BankFileLoader.load(data: encrypted, fileName: "toss.xlsx", password: "toss-secret")
        XCTAssertEqual(doc.bank, .tossbank)
        XCTAssertEqual(doc.transactions.count, 3)
        XCTAssertEqual(doc.transactions[0].direction, .expense)
        XCTAssertEqual(doc.transactions[1].direction, .income)
        XCTAssertEqual(doc.transactions[2].signedAmount, -28_000)
    }

    // MARK: - Legacy .xls & Raw Mode

    func testLegacyBIFFXlsRejectedCleanly() {
        let legacy = SyntheticWorkbookFactory.makeLegacyBIFFCFB()
        XCTAssertThrowsError(try MSOffCryptoDecryptor.inspect(legacy)) { err in
            XCTAssertEqual(err as? BankFileError, .legacyXlsUnsupported)
        }
    }

    func testPlaintextGenericSpreadsheetRawExport() throws {
        let rows = [["ColA", "ColB"], ["hello", "123"], ["world", "456"]]
        let zip = SyntheticWorkbookFactory.makePlainXLSX(sheetName: "Data", rows: rows)
        let doc = try BankFileLoader.load(data: zip, fileName: "generic.xlsx")
        XCTAssertEqual(doc.bank, .unknown)
        XCTAssertEqual(
            try BankExporter.export(document: doc, format: .csv, options: .init(mode: .raw)),
            "ColA,ColB\nhello,123\nworld,456\n"
        )
    }

    // MARK: - Agent-First CLI Protocol & Commands

    func testDescribeAndDoctorReturnSchemaV1Envelopes() throws {
        let io = BufferCLIIO()
        let app = CLIApp(io: io, host: MockCLIHost(password: nil))

        let code = app.run(arguments: ["describe", "--json"])
        XCTAssertEqual(code, .ok)
        let desc = try parseJSONObject(io.stdout)
        XCTAssertEqual(desc["schemaVersion"] as? Int, 1)
        XCTAssertEqual(desc["ok"] as? Bool, true)
        XCTAssertEqual(desc["command"] as? String, "describe")
        let data = try XCTUnwrap(desc["data"] as? [String: Any])
        XCTAssertEqual((data["supportedFormats"] as? [String])?.count, 4)

        let io2 = BufferCLIIO()
        let app2 = CLIApp(io: io2, host: MockCLIHost(password: nil))
        XCTAssertEqual(app2.run(arguments: ["doctor"], environment: ["BANK_FILE_OUTPUT": "json"]), .ok)
        let docObj = try parseJSONObject(io2.stdout)
        XCTAssertEqual(docObj["ok"] as? Bool, true)
        XCTAssertEqual(docObj["command"] as? String, "doctor")
    }

    func testCLIRejectsPlaintextPasswordWithStructuredJSONError() throws {
        let io = BufferCLIIO()
        let app = CLIApp(io: io, host: MockCLIHost(password: nil))
        let code = app.run(arguments: ["convert", "a.xlsx", "--password", "secret", "--json"])
        XCTAssertEqual(code, .usageError)
        let obj = try parseJSONObject(io.stdout)
        XCTAssertEqual(obj["ok"] as? Bool, false)
        let err = try XCTUnwrap(obj["error"] as? [String: Any])
        XCTAssertEqual(err["code"] as? String, "INSECURE_PASSWORD_ARG")
        XCTAssertEqual(err["retryable"] as? Bool, false)
        XCTAssertNotNil(err["hint"] as? String)
    }

    func testJSONModeNeverPromptsInteractivelyAndReturnsPasswordRequired() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "pw")

        let host = MockCLIHost(password: "pw")
        let io = BufferCLIIO()
        let app = CLIApp(io: io, host: host)

        // No --password-* flag passed, and --json implies non-interactive
        let code = app.run(arguments: ["summary", fileURL.path, "--json"])
        XCTAssertEqual(code, .passwordRequired)
        XCTAssertEqual(host.lastAllowInteractive, false)

        let obj = try parseJSONObject(io.stdout)
        XCTAssertEqual(obj["ok"] as? Bool, false)
        let err = try XCTUnwrap(obj["error"] as? [String: Any])
        XCTAssertEqual(err["code"] as? String, "PASSWORD_REQUIRED")
        XCTAssertEqual(err["retryable"] as? Bool, true)
    }

    func testSummaryAndQueryWithFilterSortPaginateAndRedact() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "pw")

        // 1. Summary (aggregates only, zero raw rows)
        let sumIO = BufferCLIIO()
        let app1 = CLIApp(io: sumIO, host: MockCLIHost(password: "pw"))
        XCTAssertEqual(app1.run(arguments: ["summary", fileURL.path, "--password-stdin", "--json"]), .ok)
        let sumObj = try parseJSONObject(sumIO.stdout)
        let sumData = try XCTUnwrap(sumObj["data"] as? [String: Any])
        XCTAssertEqual(sumData["bank"] as? String, "tossbank")
        XCTAssertNil(sumData["transactions"])
        let monthly = try XCTUnwrap(sumData["monthly"] as? [[String: Any]])
        XCTAssertEqual(monthly.count, 2) // 2026-08 and 2026-09

        // 2. Query: expenses sorted desc by amount, limit 1, redacted
        let qIO = BufferCLIIO()
        let app2 = CLIApp(io: qIO, host: MockCLIHost(password: "pw"))
        XCTAssertEqual(
            app2.run(arguments: [
                "query", fileURL.path, "--password-stdin",
                "--direction", "expense",
                "--sort", "amount", "--desc",
                "--limit", "1", "--redact", "--json",
            ]),
            .ok
        )
        let qObj = try parseJSONObject(qIO.stdout)
        let qData = try XCTUnwrap(qObj["data"] as? [String: Any])
        XCTAssertEqual(qData["totalMatched"] as? Int, 2)
        XCTAssertEqual(qData["hasMore"] as? Bool, true)
        let txs = try XCTUnwrap(qData["transactions"] as? [[String: Any]])
        XCTAssertEqual(txs.count, 1)
        XCTAssertEqual(txs[0]["merchant"] as? String, "서점결제")
        XCTAssertEqual(txs[0]["amount"] as? Int, 28_000)
        XCTAssertEqual(txs[0]["account"] as? String, "********5678")
        XCTAssertEqual(txs[0]["memo"] as? String, "[REDACTED]")
    }

    func testConvertAllFormatsBatchDryRunNoClobberAndForce() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "pw")
        let outDir = tmp.appendingPathComponent("exports")

        // Dry run creates nothing
        let dryIO = BufferCLIIO()
        let appDry = CLIApp(io: dryIO, host: MockCLIHost(password: "pw"))
        XCTAssertEqual(
            appDry.run(arguments: [
                "convert", fileURL.path, "--password-stdin",
                "--all-formats", "--out-dir", outDir.path,
                "--dry-run", "--json",
            ]),
            .ok
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: outDir.path))
        let dryData = try XCTUnwrap(try parseJSONObject(dryIO.stdout)["data"] as? [String: Any])
        XCTAssertEqual(dryData["dryRun"] as? Bool, true)
        XCTAssertEqual((dryData["outputs"] as? [[String: Any]])?.count, 4)

        // Real batch export writes all 4 formats with 0600 permissions, zero raw rows on stdout
        let runIO = BufferCLIIO()
        let appRun = CLIApp(io: runIO, host: MockCLIHost(password: "pw"))
        XCTAssertEqual(
            appRun.run(arguments: [
                "convert", fileURL.path, "--password-stdin",
                "--all-formats", "--out-dir", outDir.path,
                "--json",
            ]),
            .ok
        )
        XCTAssertFalse(runIO.stdout.contains("서점결제"))
        for ext in ["json", "csv", "yaml", "md"] {
            let p = outDir.appendingPathComponent("toss.\(ext)").path
            XCTAssertTrue(FileManager.default.fileExists(atPath: p))
            let perms = (try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? NSNumber)?.intValue
            XCTAssertEqual(perms, 0o600)
        }

        // Re-running without --force fails with FILE_EXISTS (exit 7)
        let clashIO = BufferCLIIO()
        let appClash = CLIApp(io: clashIO, host: MockCLIHost(password: "pw"))
        XCTAssertEqual(
            appClash.run(arguments: [
                "convert", fileURL.path, "--password-stdin",
                "--all-formats", "--out-dir", outDir.path,
                "--json",
            ]),
            .fileExists
        )
        let clashErr = try XCTUnwrap(try parseJSONObject(clashIO.stdout)["error"] as? [String: Any])
        XCTAssertEqual(clashErr["code"] as? String, "FILE_EXISTS")

        // Re-running with --force succeeds
        let forceIO = BufferCLIIO()
        let appForce = CLIApp(io: forceIO, host: MockCLIHost(password: "pw"))
        XCTAssertEqual(
            appForce.run(arguments: [
                "convert", fileURL.path, "--password-stdin",
                "--all-formats", "--out-dir", outDir.path,
                "--force", "--json",
            ]),
            .ok
        )
    }

    func testGUIPasswordPromptRetriesOnWrongPasswordAndSavesToKeychain() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "correct-pw")

        let kc = InMemoryKeychainStore()
        // First GUI entry wrong, second entry right + saveToKeychain = true
        let host = MockCLIHost(
            password: nil,
            keychain: kc,
            guiResponses: [
                GUIPasswordPromptResult(password: "wrong-1", saveToKeychain: false),
                GUIPasswordPromptResult(password: "correct-pw", saveToKeychain: true),
            ]
        )
        let io = BufferCLIIO()
        let app = CLIApp(io: io, host: host)

        let code = app.run(arguments: ["summary", fileURL.path, "--password-gui", "--json"])
        XCTAssertEqual(code, .ok)
        XCTAssertEqual(host.guiRequests.count, 2)
        XCTAssertNil(host.guiRequests[0].errorNotice)
        XCTAssertNotNil(host.guiRequests[1].errorNotice)
        XCTAssertEqual(try kc.get(profile: SavedPassword.id), "correct-pw")

        // Next invocation can use --password-keychain with zero prompt
        let io2 = BufferCLIIO()
        let app2 = CLIApp(io: io2, host: host)
        XCTAssertEqual(app2.run(arguments: ["summary", fileURL.path, "--password-keychain", "--json"]), .ok)
        XCTAssertEqual(host.guiRequests.count, 2) // still 2, no new popup
    }

    func testGUIPasswordPromptCancelledAndNonInteractiveConflict() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "pw")

        // Cancelled popup -> exit 4 PASSWORD_CANCELLED
        let cancelIO = BufferCLIIO()
        let appCancel = CLIApp(io: cancelIO, host: MockCLIHost(password: nil, guiResponses: [nil]))
        XCTAssertEqual(appCancel.run(arguments: ["summary", fileURL.path, "--password-gui", "--json"]), .passwordRequired)
        let err1 = try XCTUnwrap(try parseJSONObject(cancelIO.stdout)["error"] as? [String: Any])
        XCTAssertEqual(err1["code"] as? String, "PASSWORD_CANCELLED")

        // --non-interactive + --password-gui -> exit 2 NON_INTERACTIVE_CONFLICT
        let conflictIO = BufferCLIIO()
        let appConflict = CLIApp(io: conflictIO, host: MockCLIHost(password: nil))
        XCTAssertEqual(
            appConflict.run(arguments: ["summary", fileURL.path, "--password-gui", "--non-interactive", "--json"]),
            .usageError
        )
        let err2 = try XCTUnwrap(try parseJSONObject(conflictIO.stdout)["error"] as? [String: Any])
        XCTAssertEqual(err2["code"] as? String, "NON_INTERACTIVE_CONFLICT")
    }

    func testKeychainSubcommandsNeverLeakSecretsAndForbidGet() throws {
        let kc = InMemoryKeychainStore()
        let host = MockCLIHost(
            password: nil,
            keychain: kc,
            guiResponses: [GUIPasswordPromptResult(password: "super-secret-99", saveToKeychain: false)]
        )

        // keychain set --password-gui --json
        let setIO = BufferCLIIO()
        let app = CLIApp(io: setIO, host: host)
        XCTAssertEqual(app.run(arguments: ["keychain", "set", "--password-gui", "--json"]), .ok)
        XCTAssertFalse(setIO.stdout.contains("super-secret-99"))
        XCTAssertEqual(try kc.get(profile: SavedPassword.id), "super-secret-99")

        // keychain status --json
        let stIO = BufferCLIIO()
        let app2 = CLIApp(io: stIO, host: host)
        XCTAssertEqual(app2.run(arguments: ["keychain", "status", "--json"]), .ok)
        XCTAssertFalse(stIO.stdout.contains("super-secret-99"))
        let stData = try XCTUnwrap(try parseJSONObject(stIO.stdout)["data"] as? [String: Any])
        XCTAssertEqual(stData["profiles"] as? [String], [SavedPassword.id])

        // keychain get is strictly forbidden
        let getIO = BufferCLIIO()
        let app3 = CLIApp(io: getIO, host: host)
        XCTAssertEqual(app3.run(arguments: ["keychain", "get", "--json"]), .usageError)
        let getErr = try XCTUnwrap(try parseJSONObject(getIO.stdout)["error"] as? [String: Any])
        XCTAssertEqual(getErr["code"] as? String, "SECRET_EXPORT_FORBIDDEN")

        // keychain delete --json
        let delIO = BufferCLIIO()
        let app4 = CLIApp(io: delIO, host: host)
        XCTAssertEqual(app4.run(arguments: ["keychain", "delete", "--json"]), .ok)
        XCTAssertNil(try kc.get(profile: SavedPassword.id))
    }

    func testKeychainStatusErrorsAreKeychainErrorsNotCorruptFile() {
        let error = MacOSKeychainStore.error(for: errSecInvalidOwnerEdit, action: "delete")
        XCTAssertEqual(error.code, "keychain_error")
        XCTAssertTrue(error.localizedDescription.contains("Keychain delete"))
    }

    func testKeychainDeleteFailureIsReportedAsKeychainError() throws {
        let kc = InMemoryKeychainStore()
        try kc.set(password: "test-pw", profile: SavedPassword.id)
        kc.failsOnDelete = true
        let io = BufferCLIIO()
        let app = CLIApp(io: io, host: MockCLIHost(password: nil, keychain: kc))
        XCTAssertEqual(app.run(arguments: ["keychain", "delete", "--json"]), .runtimeError)
        let err = try XCTUnwrap(try parseJSONObject(io.stdout)["error"] as? [String: Any])
        XCTAssertEqual(err["code"] as? String, "KEYCHAIN_ERROR")
        let hint = try XCTUnwrap(err["hint"] as? String)
        XCTAssertFalse(hint.contains(".xlsx"), "Keychain failures must not point at the statement file")
    }

    func testExecutablePathIgnoresCurrentDirectoryForBareCommandName() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bank-file-exe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("bank-file-cli")
        FileManager.default.createFile(atPath: real.path, contents: Data())
        let link = dir.appendingPathComponent("bank-file")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let realPath = real.resolvingSymlinksInPath().path

        // Run from PATH: argv[0] is a bare name; the kernel path wins and the link is resolved.
        XCTAssertEqual(
            LiveCLIHostServices.resolveExecutablePath(kernelPath: link.path, argv0: "bank-file", currentDirectory: "/Users/someone"),
            realPath
        )
        // Without a kernel path a bare name stays as it is, not "<cwd>/bank-file".
        XCTAssertEqual(
            LiveCLIHostServices.resolveExecutablePath(kernelPath: nil, argv0: "bank-file", currentDirectory: "/Users/someone"),
            "bank-file"
        )
        // A relative path with a slash is still resolved against the current directory.
        XCTAssertEqual(
            LiveCLIHostServices.resolveExecutablePath(kernelPath: nil, argv0: "./bank-file", currentDirectory: dir.path),
            realPath
        )
    }

    func testLiveExecutablePathIsTheRunningBinary() {
        let path = LiveCLIHostServices().executablePath()
        XCTAssertTrue(path.hasPrefix("/"), path)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path), path)
    }

    func testAboutJSONAddsKoreanSummaryPrivacyAndRequirements() throws {
        let io = BufferCLIIO()
        let app = CLIApp(io: io, host: MockCLIHost(password: nil))
        XCTAssertEqual(app.run(arguments: ["about", "--json"]), .ok)
        let data = try XCTUnwrap(try parseJSONObject(io.stdout)["data"] as? [String: Any])

        // Existing fields stay as they were.
        XCTAssertEqual(data["name"] as? String, "bank-file")
        XCTAssertEqual(data["summary"] as? String, AppMetadata.summary)

        XCTAssertEqual(data["summaryKo"] as? String, AppMetadata.summaryKo)

        let privacy = try XCTUnwrap(data["privacy"] as? [String: Any])
        XCTAssertEqual(privacy["networkRequests"] as? Bool, false)
        XCTAssertEqual(privacy["telemetry"] as? Bool, false)
        XCTAssertEqual(privacy["keychainService"] as? String, MacOSKeychainStore.defaultService)
        XCTAssertEqual(privacy["policyURL"] as? String, AppMetadata.privacyURL)

        let requirements = try XCTUnwrap(data["requirements"] as? [String: Any])
        XCTAssertEqual(requirements["minimumMacOS"] as? String, "26.0")
        XCTAssertEqual(requirements["supportedBanks"] as? [String], ["kakaobank", "tossbank"])
        XCTAssertEqual(requirements["inputFormat"] as? String, "xlsx")
        XCTAssertNotNil(requirements["architecture"] as? String)
    }

    func testAboutTextShowsKoreanSummaryPrivacyAndRequirements() {
        let io = BufferCLIIO()
        let app = CLIApp(io: io, host: MockCLIHost(password: nil))
        XCTAssertEqual(app.run(arguments: ["about"]), .ok)
        let text = io.stdout
        XCTAssertTrue(text.contains(AppMetadata.summaryKo))
        XCTAssertTrue(text.contains("macOS 26 이상"))
        XCTAssertTrue(text.contains("카카오뱅크, 토스뱅크"))
        XCTAssertTrue(text.contains("네트워크"))
        XCTAssertTrue(text.contains(MacOSKeychainStore.defaultService))
        XCTAssertTrue(text.contains(AppMetadata.privacyURL))
    }

    func testAccountMetadataExtractionFromPreambleAndRedaction() throws {
        // Test KakaoBank-style preamble (adjacent + merged gap + colon pair)
        let kakaoRows: [[String]] = [
            ["카카오뱅크 거래내역"],
            ["성명", "", "홍길동", "계좌번호", "3333-01-1234567"],
            ["상품명 : 입출금통장", "", "조회기간", "2026.08.01 ~ 2026.08.31"],
            ["조회일시", "2026.09.01 10:20:30", "현재잔액", "1,037,500원"],
            [],
            ["거래일시", "구분", "거래금액", "거래 후 잔액", "거래구분", "내용", "메모"],
            ["2026.08.29 09:15:00", "출금", "-12,500", "987,500", "체크카드", "합성커피", ""],
        ]
        let zip = SyntheticWorkbookFactory.makePlainXLSX(sheetName: "거래내역", rows: kakaoRows)
        let doc = try BankFileLoader.load(data: zip, fileName: "kakao-meta.xlsx")

        XCTAssertEqual(doc.bank, .kakaobank)
        XCTAssertEqual(doc.account.statementTitle, "카카오뱅크 거래내역")
        XCTAssertEqual(doc.account.holderName, "홍길동")
        XCTAssertEqual(doc.account.accountNumber, "3333-01-1234567")
        XCTAssertEqual(doc.account.accountName, "입출금통장")
        XCTAssertEqual(doc.account.queryPeriod, "2026.08.01 ~ 2026.08.31")
        XCTAssertEqual(doc.account.issuedAt, "2026.09.01 10:20:30")
        XCTAssertEqual(doc.account.currentBalance, "1,037,500원")
        XCTAssertGreaterThanOrEqual(doc.account.fields.count, 6)

        // Verify exported JSON, YAML, Markdown include account metadata
        let jsonStr = try BankExporter.export(document: doc, format: .json)
        let jsonObj = try parseJSONObject(jsonStr)
        let accObj = try XCTUnwrap(jsonObj["account"] as? [String: Any])
        XCTAssertEqual(accObj["holderName"] as? String, "홍길동")
        XCTAssertEqual(accObj["accountNumber"] as? String, "3333-01-1234567")

        let yamlStr = try BankExporter.export(document: doc, format: .yaml)
        XCTAssertTrue(yamlStr.contains("holderName: 홍길동"))
        XCTAssertTrue(yamlStr.contains("accountNumber: 3333-01-1234567"))

        let mdStr = try BankExporter.export(document: doc, format: .md)
        XCTAssertTrue(mdStr.contains("- **예금주**: 홍길동"))
        XCTAssertTrue(mdStr.contains("- **계좌번호**: `3333-01-1234567`"))

        // Verify redaction masks holderName and accountNumber
        let redacted = BankQueryEngine.redactAccount(doc.account)
        XCTAssertEqual(redacted.holderName, "홍*동")
        XCTAssertEqual(redacted.accountNumber, "****-**-***4567")
    }

    // MARK: - Redaction Must Never Leak Original Cells

    func testRedactRefusesRawModeInsteadOfExportingUnmaskedCells() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let toss = try writeSampleTossEncrypted(to: tmp, password: "pw")
        let generic = tmp.appendingPathComponent("generic.xlsx")
        try SyntheticWorkbookFactory.makePlainXLSX(
            sheetName: "Data", rows: [["ColA", "ColB"], ["비밀값", "123"]]
        ).write(to: generic)

        // Explicit raw mode, and the implicit raw fallback for unrecognized sheets
        for args in [
            ["convert", toss.path, "--password-stdin", "--raw", "--redact", "--json"],
            ["convert", generic.path, "--redact", "--json"],
        ] {
            let io = BufferCLIIO()
            let app = CLIApp(io: io, host: MockCLIHost(password: "pw"))
            XCTAssertEqual(app.run(arguments: args), .usageError)
            let err = try XCTUnwrap(try parseJSONObject(io.stdout)["error"] as? [String: Any])
            XCTAssertEqual(err["code"] as? String, "REDACTION_UNAVAILABLE")
            for secret in ["100012345678", "서점결제", "비밀값"] {
                XCTAssertFalse(io.stdout.contains(secret))
            }
        }
    }

    func testFilterMatchingNothingExportsNoRowsInEveryFormat() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "pw")

        for format in ["json", "csv", "yaml", "md"] {
            for extra in [[], ["--redact"]] {
                let io = BufferCLIIO()
                let app = CLIApp(io: io, host: MockCLIHost(password: "pw"))
                let args = ["convert", fileURL.path, "--password-stdin", "-f", format, "--from", "2030-01-01", "--json"]
                XCTAssertEqual(app.run(arguments: args + extra), .ok)
                let data = try XCTUnwrap(try parseJSONObject(io.stdout)["data"] as? [String: Any])
                XCTAssertEqual(data["mode"] as? String, "normalized")
                XCTAssertEqual(data["rows"] as? Int, 0)
                XCTAssertFalse(io.stdout.contains("서점결제"))
                XCTAssertFalse(io.stdout.contains("100012345678"))
            }
        }
    }

    func testRedactMasksCounterpartyNamesButKeepsBankNamesInEveryOutput() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = tmp.appendingPathComponent("kakao.xlsx")
        try SyntheticWorkbookFactory.makePlainXLSX(sheetName: "거래내역", rows: [
            ["거래일시", "구분", "거래금액", "거래 후 잔액", "거래구분", "내용", "상대방"],
            ["2026.08.29 12:30:45", "입금", "50,000", "1,037,500", "이체", "정산", "김영희"],
            ["2026.08.29 13:00:00", "출금", "-10,000", "1,027,500", "이체", "회비", "박철수 국민은행"],
            ["2026.08.29 14:00:00", "출금", "-12,500", "1,015,000", "체크카드", "합성커피", "이민호"],
            ["2026.08.29 15:00:00", "입금", "20,000", "1,035,000", "이체", "환급", "KB 국민은행"],
            ["2026.08.29 16:00:00", "입금", "30,000", "1,065,000", "이체", "이동", "토스뱅크"],
        ]).write(to: fileURL)

        let commands = [["query", fileURL.path, "--json"]]
            + ["json", "csv", "yaml", "md"].map { ["convert", fileURL.path, "-f", $0] }
        for command in commands {
            let io = BufferCLIIO()
            let app = CLIApp(io: io, host: MockCLIHost(password: nil))
            XCTAssertEqual(app.run(arguments: command + ["--redact"]), .ok)
            for name in ["김영희", "박철수", "이민호"] {
                XCTAssertFalse(io.stdout.contains(name), "\(command) leaked \(name)")
            }
            // Markdown has no counterparty column, so there is nothing to keep there
            for kept in command.last == "md" ? [] : ["김*희", "KB 국민은행", "토스뱅크"] {
                XCTAssertTrue(io.stdout.contains(kept), "\(command) is missing \(kept)")
            }
        }
    }

    func testRedactMasksTransferNamesAndConvertMetadataMasksAccount() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = tmp.appendingPathComponent("kakao.xlsx")
        try SyntheticWorkbookFactory.makePlainXLSX(sheetName: "거래내역", rows: [
            ["성명", "", "홍길동", "계좌번호", "3333-01-1234567"],
            [],
            ["거래일시", "구분", "거래금액", "거래 후 잔액", "거래구분", "내용", "메모"],
            ["2026.08.29 12:30:45", "입금", "50,000", "1,037,500", "이체", "김영희", "정산"],
            ["2026.08.29 09:15:00", "출금", "-12,500", "987,500", "체크카드", "합성커피", ""],
        ]).write(to: fileURL)

        let queryIO = BufferCLIIO()
        XCTAssertEqual(
            CLIApp(io: queryIO, host: MockCLIHost(password: nil))
                .run(arguments: ["query", fileURL.path, "--redact", "--json"]),
            .ok
        )
        XCTAssertFalse(queryIO.stdout.contains("김영희"))
        XCTAssertTrue(queryIO.stdout.contains("김*희"))
        XCTAssertTrue(queryIO.stdout.contains("합성커피"))

        // The saved file keeps full data, but the metadata on stdout does not
        let out = tmp.appendingPathComponent("out.json")
        let convertIO = BufferCLIIO()
        XCTAssertEqual(
            CLIApp(io: convertIO, host: MockCLIHost(password: nil))
                .run(arguments: ["convert", fileURL.path, "-o", out.path, "--json"]),
            .ok
        )
        for secret in ["홍길동", "3333-01-1234567"] {
            XCTAssertFalse(convertIO.stdout.contains(secret))
            XCTAssertTrue(try String(contentsOf: out, encoding: .utf8).contains(secret))
        }
    }

    func testWrongPasswordHintNeverSuggestsBirthDateFormat() {
        let hint = CLIAppError.from(.wrongPassword).body.hint ?? ""
        XCTAssertFalse(hint.contains("YYMMDD"))
        XCTAssertTrue(hint.contains("--password-gui"))
    }

    func testSharedPasswordFileWarnsButStillWorks() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "file-secret")
        let pwFile = tmp.appendingPathComponent("pw")
        try Data("file-secret\n".utf8).write(to: pwFile)

        for (mode, expectsNotice) in [(0o644, true), (0o600, false)] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: pwFile.path)
            let io = BufferCLIIO()
            let app = CLIApp(io: io, host: LiveCLIHostServices())
            XCTAssertEqual(
                app.run(arguments: ["summary", fileURL.path, "--password-file", pwFile.path, "--redact", "--json"]),
                .ok
            )
            XCTAssertEqual(try parseJSONObject(io.stdout)["ok"] as? Bool, true)
            XCTAssertEqual(io.stderr.contains("chmod 600"), expectsNotice)
            XCTAssertFalse((io.stdout + io.stderr).contains("file-secret"))
        }
    }

    func testOneSavedPasswordForBothBanksAndOldEntriesStillWork() throws {
        // Passwords already saved in people's Keychains depend on these exact strings
        XCTAssertEqual(SavedPassword.id, "생년월일(6자리)")
        XCTAssertEqual(SavedPassword.keychainLabel(for: SavedPassword.id), "BankFile 생년월일(6자리)")

        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = try writeSampleTossEncrypted(to: tmp, password: "pw").path
        let kc = InMemoryKeychainStore()
        let host = MockCLIHost(password: nil, keychain: kc)
        func run(_ args: [String]) -> (CLIExitCode, String) {
            let io = BufferCLIIO()
            return (CLIApp(io: io, host: host).run(arguments: args), io.stdout)
        }
        let open = ["summary", file, "--password-keychain", "--json"]

        XCTAssertEqual(run(open).0, .passwordRequired)
        try kc.set(password: "pw", profile: "default") // saved by 0.2.x
        XCTAssertEqual(run(open).0, .ok)
        try kc.set(password: "stale", profile: "default")
        try kc.set(password: "pw", profile: SavedPassword.id)
        XCTAssertEqual(run(open).0, .ok)

        XCTAssertEqual(run(["keychain", "list"]).1, "default (이전 버전에서 저장)\n생년월일(6자리)\n")
        XCTAssertEqual(run(["keychain", "delete"]).0, .ok)
        XCTAssertEqual(try kc.listProfiles(), ["default"])
        XCTAssertEqual(run(["keychain", "delete", "default"]).0, .ok)
        XCTAssertEqual(try kc.listProfiles(), [])

        // Profiles are gone from the command line
        for args in [
            ["summary", file, "--password-keychain=kakaobank"],
            ["summary", file, "--password-keychain", "--keychain-profile", "kakaobank"],
            ["keychain", "set", "--profile", "kakaobank", "--password-stdin"],
            ["keychain", "delete", "--profile", "kakaobank"],
        ] {
            XCTAssertEqual(run(args).0, .usageError, args.joined(separator: " "))
        }
    }

    func testGUIPromptSaysWhenSavingReplacesAndReportsSaveFailure() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fileURL = try writeSampleTossEncrypted(to: tmp, password: "pw-new")

        for replaces in [true, false] {
            let kc = InMemoryKeychainStore()
            if replaces { try kc.set(password: "pw-old", profile: SavedPassword.id) }
            kc.failsOnSet = true
            let host = MockCLIHost(
                password: nil,
                keychain: kc,
                guiResponses: [GUIPasswordPromptResult(password: "pw-new", saveToKeychain: true)]
            )
            let io = BufferCLIIO()
            XCTAssertEqual(
                CLIApp(io: io, host: host).run(arguments: ["summary", fileURL.path, "--password-gui", "--json"]),
                .ok
            )
            XCTAssertEqual(host.guiRequests.first?.replacesSavedPassword, replaces)
            XCTAssertEqual(try parseJSONObject(io.stdout)["ok"] as? Bool, true)
            XCTAssertTrue(io.stderr.contains("저장하지 못했습니다"))
            XCTAssertFalse(io.stderr.contains("pw-new"))
        }
    }

    @MainActor
    func testSavedPasswordsSaveNeedsConfirmationToReplace() throws {
        let kc = InMemoryKeychainStore()
        let model = SavedPasswordsModel(store: kc) { _ in true }
        model.reload()
        XCTAssertEqual(model.entries, [.init(id: SavedPassword.id, isSaved: false)])

        // Added by the CLI after the last reload: still not overwritten
        try kc.set(password: "cli", profile: SavedPassword.id)
        XCTAssertEqual(model.save(password: "two", replacing: false), .alreadyExists)
        XCTAssertEqual(try kc.get(profile: SavedPassword.id), "cli")
        XCTAssertEqual(model.save(password: "two", replacing: true), .saved)
        XCTAssertEqual(try kc.get(profile: SavedPassword.id), "two")

        kc.failsOnSet = true
        XCTAssertEqual(model.save(password: "three", replacing: true), .failed)
        XCTAssertNotNil(model.errorMessage)

        kc.failsOnSet = false
        try kc.set(password: "x", profile: "default")
        model.delete(profile: SavedPassword.id)
        XCTAssertEqual(model.entries, [
            .init(id: SavedPassword.id, isSaved: false),
            .init(id: "default", isSaved: true),
        ])
        XCTAssertEqual(model.entries.map(\.isLegacy), [false, true])
    }

    @MainActor
    func testSavedPasswordsRevealNeedsAuthenticationAndHidesAgain() async throws {
        struct AuthFailed: Error {}
        let kc = InMemoryKeychainStore()
        try kc.set(password: "secret", profile: "kakao")

        let cancelled = SavedPasswordsModel(store: kc) { _ in false }
        await cancelled.reveal(profile: "kakao")
        XCTAssertNil(cancelled.revealed)
        XCTAssertNil(cancelled.errorMessage)

        let failed = SavedPasswordsModel(store: kc) { _ in throw AuthFailed() }
        await failed.reveal(profile: "kakao")
        XCTAssertNil(failed.revealed)
        XCTAssertNotNil(failed.errorMessage)

        let model = SavedPasswordsModel(store: kc, revealDuration: .milliseconds(50)) { _ in true }
        await model.reveal(profile: "kakao")
        XCTAssertEqual(model.revealed?.password, "secret")
        for _ in 0..<100 where model.revealed != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(model.revealed)
    }

    @MainActor
    func testSavedPasswordsStayHiddenWhenWindowClosesDuringAuthentication() async throws {
        let kc = InMemoryKeychainStore()
        try kc.set(password: "secret", profile: "kakao")
        @MainActor final class WindowRef { weak var model: SavedPasswordsModel? }
        let window = WindowRef()
        let model = SavedPasswordsModel(store: kc) { _ in
            window.model?.hide() // what closing the window does
            return true
        }
        window.model = model
        await model.reveal(profile: "kakao")
        XCTAssertNil(model.revealed)
    }

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bankfile-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSampleTossEncrypted(to dir: URL, password: String) throws -> URL {
        let rows: [[String]] = [
            [],
            ["", "거래 일시", "적요", "거래 유형", "거래기관", "계좌번호", "거래 금액", "거래후 잔액", "메모"],
            ["", "2026.08.15 18:20:11", "편의점결제", "체크카드", "토스뱅크", "100012345678", "-4500", "245500", "간식"],
            ["", "2026.09.06 08:00:00", "이자입금", "이자", "토스뱅크", "100012345678", "1200", "246700", "월이자"],
            ["", "2026.09.07 14:10:00", "서점결제", "체크카드", "토스뱅크", "100012345678", "-28000", "218700", "개발서적"],
        ]
        let zip = SyntheticWorkbookFactory.makePlainXLSX(sheetName: "토스뱅크 거래내역", rows: rows)
        let encrypted = SyntheticWorkbookFactory.encryptStandard(zipData: zip, password: password)
        let url = dir.appendingPathComponent("toss.xlsx")
        try encrypted.write(to: url)
        return url
    }

    private func parseJSONObject(_ text: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(obj as? [String: Any])
    }
}

private final class InMemoryKeychainStore: PasswordKeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var failsOnSet = false
    var failsOnDelete = false

    func set(password: String, profile: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if failsOnSet { throw BankFileError.keychain("Keychain add 실패") }
        storage[profile] = password
    }

    func get(profile: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[profile]
    }

    func exists(profile: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage[profile] != nil
    }

    func listProfiles() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage.keys.sorted()
    }

    func delete(profile: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if failsOnDelete { throw BankFileError.keychain("Keychain delete 실패") }
        return storage.removeValue(forKey: profile) != nil
    }
}

private final class MockCLIHost: CLIHostServices, @unchecked Sendable {
    let password: String?
    let keychain: any PasswordKeychainStore
    private var guiResponses: [GUIPasswordPromptResult?]
    var guiRequests: [GUIPasswordPromptRequest] = []
    var lastAllowInteractive: Bool?

    init(
        password: String?,
        keychain: any PasswordKeychainStore = InMemoryKeychainStore(),
        guiResponses: [GUIPasswordPromptResult?] = []
    ) {
        self.password = password
        self.keychain = keychain
        self.guiResponses = guiResponses
    }

    func promptPasswordGUI(_ request: GUIPasswordPromptRequest) -> GUIPasswordPromptResult? {
        guiRequests.append(request)
        guard !guiResponses.isEmpty else { return nil }
        return guiResponses.removeFirst()
    }

    func readPassword(source: PasswordSource, allowInteractive: Bool) throws -> String? {
        lastAllowInteractive = allowInteractive
        switch source {
        case .interactiveTTY:
            return allowInteractive ? password : nil
        case .keychain:
            return try keychain.get(profile: SavedPassword.id)
        default:
            return password
        }
    }

    func resolveGUIAppURL() -> URL? { URL(fileURLWithPath: "/Applications/BankFile.app") }
    func openGUIApp(filePath: String?) throws -> String { "/Applications/BankFile.app" }
    func executablePath() -> String { "/usr/local/bin/bank-file" }
}
