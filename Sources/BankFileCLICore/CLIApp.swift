import BankFileCore
import Darwin
import Foundation

public protocol CLIHostServices: Sendable {
    var keychain: any PasswordKeychainStore { get }
    func readPassword(source: PasswordSource, allowInteractive: Bool) throws -> String?
    func promptPasswordGUI(_ request: GUIPasswordPromptRequest) -> GUIPasswordPromptResult?
    func resolveGUIAppURL() -> URL?
    func openGUIApp(filePath: String?) throws -> String
    func executablePath() -> String
}

public struct LiveCLIHostServices: CLIHostServices {
    public let keychain: any PasswordKeychainStore

    public init(keychain: any PasswordKeychainStore = MacOSKeychainStore()) {
        self.keychain = keychain
    }

    public func promptPasswordGUI(_ request: GUIPasswordPromptRequest) -> GUIPasswordPromptResult? {
        GUIPasswordPrompt.prompt(request)
    }

    public func executablePath() -> String {
        Self.resolveExecutablePath(
            kernelPath: Self.kernelExecutablePath(),
            argv0: CommandLine.arguments[0],
            currentDirectory: FileManager.default.currentDirectoryPath
        )
    }

    /// Prefers the path the kernel reports for this process. `argv[0]` is only a
    /// fallback: when a shell finds the CLI on PATH it is a bare name such as
    /// `bank-file`, which must not be joined to the current directory.
    public static func resolveExecutablePath(kernelPath: String?, argv0: String, currentDirectory: String) -> String {
        if let kernelPath, kernelPath.hasPrefix("/") {
            return URL(fileURLWithPath: kernelPath).resolvingSymlinksInPath().path
        }
        guard argv0.contains("/") else { return argv0 }
        let base = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        return URL(fileURLWithPath: argv0, relativeTo: base).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func kernelExecutablePath() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(getpid(), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public func resolveGUIAppURL() -> URL? {
        let fm = FileManager.default
        let exe = URL(fileURLWithPath: executablePath())
        let siblingApp = exe
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let candidates: [URL] = [
            siblingApp,
            URL(fileURLWithPath: "/Applications/BankFile.app"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/BankFile.app"),
        ]
        return candidates.first { $0.pathExtension == "app" && fm.fileExists(atPath: $0.path) }
    }

    public func readPassword(source: PasswordSource, allowInteractive: Bool) throws -> String? {
        switch source {
        case .stdin:
            let data = FileHandle.standardInput.readDataToEndOfFile()
            return try decodeTrimmedPassword(data, origin: "stdin")

        case .fileDescriptor(let fd):
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let data = handle.readDataToEndOfFile()
            return try decodeTrimmedPassword(data, origin: "fd \(fd)")

        case .envVar(let name):
            guard let val = ProcessInfo.processInfo.environment[name], !val.isEmpty else {
                return nil
            }
            return val

        case .file(let rawPath):
            let path = (rawPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CLIAppError(
                    exitCode: .fileNotFound,
                    code: "PASSWORD_FILE_NOT_FOUND",
                    message: "비밀번호 파일을 찾을 수 없습니다: \(path)",
                    retryable: false,
                    hint: "Check the path passed to --password-file."
                )
            }
            let data = try Data(contentsOf: url)
            return try decodeTrimmedPassword(data, origin: "file")

        case .keychain:
            return try SavedPassword.current(in: keychain.listProfiles()).flatMap { try keychain.get(profile: $0) }

        case .guiPrompt:
            return nil

        case .interactiveTTY:
            guard allowInteractive, (isatty(STDIN_FILENO) != 0 || isatty(STDERR_FILENO) != 0) else {
                return nil
            }
            var buffer = [CChar](repeating: 0, count: 1024)
            defer {
                buffer.withUnsafeMutableBytes { ptr in
                    if let base = ptr.baseAddress {
                        _ = memset_s(base, ptr.count, 0, ptr.count)
                    }
                }
            }
            guard let res = readpassphrase("Password: ", &buffer, buffer.count, RPP_ECHO_OFF) else {
                return nil
            }
            let pw = String(cString: res)
            return pw.isEmpty ? nil : pw
        }
    }

    public func openGUIApp(filePath: String?) throws -> String {
        let appURL = resolveGUIAppURL()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var args: [String] = []
        if let appURL {
            args += ["-a", appURL.path]
        } else {
            args += ["-a", AppMetadata.appName]
        }
        if let filePath {
            let expanded = (filePath as NSString).expandingTildeInPath
            args.append(URL(fileURLWithPath: expanded).path)
        }
        process.arguments = args
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw CLIAppError(
                exitCode: .runtimeError,
                code: "GUI_LAUNCH_FAILED",
                message: "BankFile.app을 실행하지 못했습니다.",
                retryable: false,
                hint: "Run './build.sh --install' to install /Applications/BankFile.app."
            )
        }
        return appURL?.path ?? AppMetadata.appName
    }

    private func decodeTrimmedPassword(_ data: Data, origin: String) throws -> String? {
        guard var s = String(data: data, encoding: .utf8) else {
            throw CLIAppError(
                exitCode: .usageError,
                code: "INVALID_PASSWORD_ENCODING",
                message: "\(origin) 비밀번호를 UTF-8로 읽을 수 없습니다.",
                retryable: false
            )
        }
        while s.last == "\n" || s.last == "\r" {
            s.removeLast()
        }
        return s.isEmpty ? nil : s
    }
}

// MARK: - Structured Command Payloads

private struct VersionOutput: Encodable, Sendable {
    let name: String
    let version: String
    let schemaVersion: Int
}

private struct AboutOutput: Encodable, Sendable {
    let name: String
    let appName: String
    let version: String
    let schemaVersion: Int
    let summary: String
    let author: String
    let repository: String
    let license: String
    let cliPath: String
    let guiAppPath: String?
    let summaryKo: String
    let privacy: AboutPrivacy
    let requirements: AboutRequirements
}

private struct AboutPrivacy: Encodable, Sendable {
    let networkRequests: Bool
    let telemetry: Bool
    let keychainService: String
    let policyURL: String
}

private struct AboutRequirements: Encodable, Sendable {
    let minimumMacOS: String
    let architecture: String
    let supportedBanks: [String]
    let inputFormat: String
}

private struct DoctorCheck: Encodable, Sendable {
    let name: String
    let status: String
    let detail: String
}

private struct DoctorOutput: Encodable, Sendable {
    let healthy: Bool
    let cliPath: String
    let guiAppPath: String?
    let osVersion: String
    let checks: [DoctorCheck]
}

private struct OpenOutput: Encodable, Sendable {
    let launched: Bool
    let app: String
    let filePath: String?
}

private struct KeychainSetOutput: Encodable, Sendable {
    let service: String
    let profile: String
    let saved: Bool
}

private struct KeychainStatusOutput: Encodable, Sendable {
    let service: String
    let profile: String?
    let configured: Bool
    let profiles: [String]
}

private struct KeychainDeleteOutput: Encodable, Sendable {
    let service: String
    let profile: String
    let deleted: Bool
}

private struct WrittenOutputArtifact: Encodable, Sendable {
    let format: String
    let path: String
    let bytes: Int
    let rows: Int
    let permissions: String
    let wouldOverwrite: Bool
}

private struct ConvertFileOutput: Encodable, Sendable {
    let bank: String
    let bankDisplayName: String
    let mode: String
    let dryRun: Bool
    let redacted: Bool
    let account: AccountMetadata
    let summary: BankSummary
    let unresolvedRowCount: Int
    let outputs: [WrittenOutputArtifact]
}

private struct ConvertInlineOutput: Encodable, Sendable {
    let bank: String
    let bankDisplayName: String
    let format: String
    let mode: String
    let redacted: Bool
    let rows: Int
    let summary: BankSummary
    let content: String
}

// MARK: - CLIApp

public struct CLIApp: Sendable {
    public let io: any CLIIO
    public let host: any CLIHostServices

    public init(
        io: any CLIIO = StandardCLIIO(),
        host: any CLIHostServices = LiveCLIHostServices()
    ) {
        self.io = io
        self.host = host
    }

    public func run(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> CLIExitCode {
        let wantsJSONFallback = arguments.contains("--json")
            || environment["BANK_FILE_OUTPUT"]?.lowercased() == "json"

        let parsed: ParsedInvocation
        do {
            parsed = try CLIParser.parse(arguments: arguments, environment: environment)
        } catch let err as CLIAppError {
            emitError(err, command: arguments.first ?? AppMetadata.cliName, json: wantsJSONFallback)
            return err.exitCode
        } catch {
            let wrapped = CLIAppError(
                exitCode: .usageError,
                code: "INVALID_ARGUMENTS",
                message: error.localizedDescription
            )
            emitError(wrapped, command: arguments.first ?? AppMetadata.cliName, json: wantsJSONFallback)
            return wrapped.exitCode
        }

        let json = parsed.options.json
        do {
            return try dispatch(parsed)
        } catch let err as CLIAppError {
            emitError(err, command: parsed.command.name, json: json)
            return err.exitCode
        } catch let err as BankFileError {
            let mapped = CLIAppError.from(err)
            emitError(mapped, command: parsed.command.name, json: json)
            return mapped.exitCode
        } catch {
            let wrapped = CLIAppError(
                exitCode: .runtimeError,
                code: "RUNTIME_ERROR",
                message: error.localizedDescription,
                retryable: false
            )
            emitError(wrapped, command: parsed.command.name, json: json)
            return wrapped.exitCode
        }
    }

    // MARK: - Dispatch

    private func dispatch(_ parsed: ParsedInvocation) throws -> CLIExitCode {
        let opts = parsed.options

        switch parsed.command {
        case .help(let topic):
            io.writeStdout(HelpText.text(for: topic) + "\n")
            return .ok

        case .version:
            if opts.json {
                emitSuccess(
                    command: "version",
                    data: VersionOutput(
                        name: AppMetadata.cliName,
                        version: CLIVersion.current,
                        schemaVersion: CLIVersion.schemaVersion
                    )
                )
            } else {
                io.writeStdout("\(AppMetadata.cliName) \(CLIVersion.current)\n")
            }
            return .ok

        case .about:
            let out = AboutOutput(
                name: AppMetadata.cliName,
                appName: AppMetadata.appName,
                version: AppMetadata.version,
                schemaVersion: CLIVersion.schemaVersion,
                summary: AppMetadata.summary,
                author: AppMetadata.author,
                repository: AppMetadata.repositoryURL,
                license: AppMetadata.license,
                cliPath: host.executablePath(),
                guiAppPath: host.resolveGUIAppURL()?.path,
                summaryKo: AppMetadata.summaryKo,
                privacy: AboutPrivacy(
                    networkRequests: false,
                    telemetry: false,
                    keychainService: MacOSKeychainStore.defaultService,
                    policyURL: AppMetadata.privacyURL
                ),
                requirements: AboutRequirements(
                    minimumMacOS: AppMetadata.minimumMacOS,
                    architecture: AppMetadata.architecture,
                    supportedBanks: AppMetadata.supportedBanks.map(\.rawValue),
                    inputFormat: "xlsx"
                )
            )
            if opts.json {
                emitSuccess(command: "about", data: out)
            } else {
                let macOSMajor = AppMetadata.minimumMacOS.split(separator: ".").first.map(String.init) ?? AppMetadata.minimumMacOS
                let banks = AppMetadata.supportedBanks.map(\.displayName).joined(separator: ", ")
                io.writeStdout("""
                \(out.name) \(out.version)
                \(out.summaryKo)
                \(out.summary)

                요구사항
                  - macOS \(macOSMajor) 이상, \(out.requirements.architecture)
                  - 지원 은행: \(banks) (암호화된 .xlsx 거래내역)

                개인정보
                  - 네트워크 요청, 분석, 원격 수집이 없습니다. 거래내역은 이 맥 안에서만 열고 복호화합니다.
                  - 비밀번호는 저장을 선택했을 때만 이 맥의 Keychain(\(out.privacy.keychainService))에 저장합니다.
                  - AI 에이전트가 이 CLI의 출력을 읽으면, 그 내용은 사용 중인 AI 제공업체로 전송됩니다. --redact로 일부를 가릴 수 있습니다.
                  - 자세히: \(out.privacy.policyURL)

                Author     : \(out.author)
                Repository : \(out.repository)
                License    : \(out.license)
                CLI        : \(out.cliPath)
                GUI App    : \(out.guiAppPath ?? "not found")
                """ + "\n")
            }
            return .ok

        case .describe:
            let manifest = DescribeOutput.current()
            if opts.json {
                emitSuccess(command: "describe", data: manifest)
            } else {
                io.writeStdout(HelpText.text(for: nil) + "\n")
            }
            return .ok

        case .doctor:
            return runDoctor(json: opts.json)

        case .inspect(let inputPath):
            return try runInspect(inputPath: inputPath, json: opts.json)

        case .summary(let qOpts):
            return try runSummary(qOpts, global: opts)

        case .query(let qOpts):
            return try runQuery(qOpts, global: opts)

        case .convert(let cOpts):
            return try runConvert(cOpts, global: opts)

        case .keychain(let sub):
            return try runKeychain(sub, global: opts)

        case .openGUI(let inputPath):
            let app = try host.openGUIApp(filePath: inputPath)
            let resolvedPath = inputPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).path }
            if opts.json {
                emitSuccess(
                    command: "open",
                    data: OpenOutput(launched: true, app: app, filePath: resolvedPath)
                )
            } else {
                io.writeStdout("Opened \(app)\(resolvedPath.map { " with \($0)" } ?? "")\n")
            }
            return .ok
        }
    }

    // MARK: - Command Handlers

    private func runDoctor(json: Bool) -> CLIExitCode {
        let cliPath = host.executablePath()
        let appURL = host.resolveGUIAppURL()
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let profiles = (try? host.keychain.listProfiles()) ?? []
        let checks: [DoctorCheck] = [
            DoctorCheck(name: "cli_binary", status: "ok", detail: cliPath),
            DoctorCheck(
                name: "gui_app_bundle",
                status: appURL != nil ? "ok" : "warn",
                detail: appURL?.path ?? "BankFile.app not found (run ./build.sh --install)"
            ),
            DoctorCheck(
                name: "macos_keychain",
                status: "ok",
                detail: profiles.isEmpty
                    ? "no saved profiles (service: \(MacOSKeychainStore.defaultService))"
                    : "profiles: \(profiles.joined(separator: ", "))"
            ),
            DoctorCheck(name: "crypto_backend", status: "ok", detail: "CommonCrypto (Agile AES-CBC + Standard AES-ECB)"),
            DoctorCheck(name: "zip_backend", status: "ok", detail: "system zlib (max 2048 entries / 64 MiB)"),
        ]
        let out = DoctorOutput(
            healthy: true,
            cliPath: cliPath,
            guiAppPath: appURL?.path,
            osVersion: osVersion,
            checks: checks
        )
        if json {
            emitSuccess(command: "doctor", data: out)
        } else {
            io.writeStdout("doctor: healthy (\(osVersion))\n")
            for c in checks {
                io.writeStdout("  [\(c.status.uppercased())] \(c.name): \(c.detail)\n")
            }
        }
        return .ok
    }

    private func runInspect(inputPath: String, json: Bool) throws -> CLIExitCode {
        let url = expandURL(inputPath)
        let inspection = try BankFileLoader.inspect(url: url)
        if json {
            emitSuccess(command: "inspect", data: inspection)
        } else {
            let enc = inspection.encryption
            var lines = [
                "file: \(inspection.fileName)",
                "size_bytes: \(inspection.fileSizeBytes)",
                "encrypted: \(enc.isEncrypted)",
                "scheme: \(enc.scheme.rawValue)",
            ]
            if let maj = enc.majorVersion, let min = enc.minorVersion {
                lines.append("version: \(maj).\(min)")
            }
            if let cipher = enc.cipherAlgorithm {
                lines.append("cipher: \(cipher)\(enc.keyBits.map { "-\($0)" } ?? "")")
            }
            if let chaining = enc.cipherChaining {
                lines.append("chaining: \(chaining)")
            }
            if let hash = enc.hashAlgorithm {
                lines.append("hash: \(hash)")
            }
            if let spin = enc.spinCount {
                lines.append("spin_count: \(spin)")
            }
            io.writeStdout(lines.joined(separator: "\n") + "\n")
        }
        return .ok
    }

    private func runSummary(_ opts: QueryCommandOptions, global: GlobalOptions) throws -> CLIExitCode {
        let doc = try loadWithPassword(
            inputPath: opts.inputPath,
            bankHint: opts.bankHint,
            passwordSource: opts.passwordSource,
            global: global
        )
        let analytics = BankQueryEngine.analytics(for: doc, query: opts.query)
        if global.json {
            emitSuccess(command: "summary", data: analytics)
        } else {
            let s = analytics.summary
            var lines = [
                "bank: \(analytics.bank.rawValue) (\(analytics.bankDisplayName))",
                "file: \(analytics.fileName)",
                "sheet: \(analytics.sheetName) (sheets=\(analytics.sheetCount), raw_rows=\(analytics.rawRowCount))",
                "count: \(s.totalCount) (income=\(s.incomeCount), expense=\(s.expenseCount), unknown=\(s.unknownCount))",
                "income: \(BankExporter.formatKRW(s.totalIncome))",
                "expense: \(BankExporter.formatKRW(s.totalExpense))",
                "net: \(BankExporter.formatKRW(s.netAmount))",
            ]
            let acc = analytics.account
            if let holder = acc.holderName { lines.insert("holder: \(holder)", at: 1) }
            if let num = acc.accountNumber { lines.insert("account: \(num)", at: 1) }
            if let name = acc.accountName { lines.insert("account_name: \(name)", at: 1) }
            if let period = acc.queryPeriod { lines.insert("query_period: \(period)", at: 1) }
            if let start = s.startDate, let end = s.endDate {
                lines.append("period: \(start) ~ \(end)")
            }
            if !analytics.monthly.isEmpty {
                lines.append("monthly:")
                for m in analytics.monthly {
                    lines.append("  \(m.month)\tcount=\(m.count)\tincome=\(m.totalIncome)\texpense=\(m.totalExpense)\tnet=\(m.netAmount)")
                }
            }
            io.writeStdout(lines.joined(separator: "\n") + "\n")
        }
        return .ok
    }

    private func runQuery(_ opts: QueryCommandOptions, global: GlobalOptions) throws -> CLIExitCode {
        let doc = try loadWithPassword(
            inputPath: opts.inputPath,
            bankHint: opts.bankHint,
            passwordSource: opts.passwordSource,
            global: global
        )
        let result = BankQueryEngine.execute(document: doc, query: opts.query)
        if global.json {
            emitSuccess(command: "query", data: result)
        } else {
            io.writeStdout("matched=\(result.totalMatched) offset=\(result.offset) returned=\(result.transactions.count) has_more=\(result.hasMore)\n")
            for tx in result.transactions {
                let typePart = tx.transactionType ?? "-"
                let balPart = tx.balance.map(String.init) ?? "-"
                io.writeStdout("\(tx.id)\t\(tx.date)\t\(tx.direction.rawValue)\t\(typePart)\t\(tx.signedAmount)\t\(balPart)\t\(tx.merchant)\n")
            }
        }
        return .ok
    }

    private static let redactionUnavailable = CLIAppError(
        exitCode: .usageError,
        code: "REDACTION_UNAVAILABLE",
        message: "원본 시트는 마스킹할 수 없어 --redact와 함께 내보낼 수 없습니다.",
        retryable: false,
        hint: "Do not retry without --redact unless the user agrees to export unmasked raw cells."
    )

    private func runConvert(_ opts: ConvertOptions, global: GlobalOptions) throws -> CLIExitCode {
        if opts.query.redact && opts.mode == .raw {
            throw Self.redactionUnavailable
        }
        let rawDoc = try loadWithPassword(
            inputPath: opts.inputPath,
            bankHint: opts.bankHint,
            passwordSource: opts.passwordSource,
            global: global
        )

        let doc: BankDocument
        if opts.mode == .normalized && opts.query.isFilteringActive {
            doc = BankQueryEngine.apply(query: opts.query, to: rawDoc)
        } else {
            doc = rawDoc
        }

        let effectiveMode: ParseMode = (opts.mode == .normalized && doc.transactions.isEmpty && !doc.rawSheets.isEmpty)
            ? .raw
            : opts.mode
        if opts.query.redact && effectiveMode == .raw {
            throw Self.redactionUnavailable
        }
        // Command metadata reaches the agent even when the rows go to a file.
        let maskedAccount = BankQueryEngine.redactAccount(rawDoc.account)
        let rowCount = effectiveMode == .normalized
            ? doc.transactions.count
            : (doc.rawSheets.indices.contains(opts.sheetIndex) ? doc.rawSheets[opts.sheetIndex].rows.count : 0)

        // File output mode (-o or --out-dir)
        if opts.outputPath != nil || opts.outDir != nil {
            let inputURL = expandURL(opts.inputPath)
            let stem = inputURL.deletingPathExtension().lastPathComponent
            let targets: [(ExportFormat, URL)] = opts.formats.map { fmt in
                if let outPath = opts.outputPath {
                    return (fmt, expandURL(outPath))
                } else {
                    let dirURL = expandURL(opts.outDir!)
                    return (fmt, dirURL.appendingPathComponent("\(stem).\(fmt.fileExtension)"))
                }
            }

            // Pre-check overwrite safety before writing any file
            let fm = FileManager.default
            for (_, destURL) in targets {
                if fm.fileExists(atPath: destURL.path) && !opts.force {
                    throw CLIAppError(
                        exitCode: .fileExists,
                        code: "FILE_EXISTS",
                        message: "출력 파일이 이미 존재합니다: \(destURL.path)",
                        retryable: true,
                        hint: "Pass --force to overwrite existing output files, or choose a different path."
                    )
                }
            }

            var artifacts: [WrittenOutputArtifact] = []
            for (fmt, destURL) in targets {
                let rendered = try BankExporter.export(
                    document: doc,
                    format: fmt,
                    options: BankExporter.Options(
                        mode: effectiveMode,
                        sheetIndex: opts.sheetIndex,
                        includeUTF8BOM: fmt == .csv ? opts.includeUTF8BOM : false
                    )
                )
                let byteCount = rendered.utf8.count
                let exists = fm.fileExists(atPath: destURL.path)
                if !opts.dryRun {
                    try writePrivateFile(content: rendered, to: destURL)
                }
                artifacts.append(
                    WrittenOutputArtifact(
                        format: fmt.rawValue,
                        path: destURL.path,
                        bytes: byteCount,
                        rows: rowCount,
                        permissions: "0600",
                        wouldOverwrite: exists
                    )
                )
            }

            let out = ConvertFileOutput(
                bank: doc.bank.rawValue,
                bankDisplayName: doc.bank.displayName,
                mode: effectiveMode.rawValue,
                dryRun: opts.dryRun,
                redacted: opts.query.redact,
                account: maskedAccount,
                summary: doc.summary,
                unresolvedRowCount: doc.unresolvedRows.count,
                outputs: artifacts
            )
            if global.json {
                emitSuccess(command: "convert", data: out)
            } else {
                let tag = opts.dryRun ? "dry-run" : "ok"
                for a in artifacts {
                    io.writeStderr("\(tag): bank=\(doc.bank.rawValue) format=\(a.format) rows=\(a.rows) bytes=\(a.bytes) output=\(a.path)\n")
                }
            }
            return .ok
        }

        // Stdout mode (single format)
        let fmt = opts.formats[0]
        let rendered = try BankExporter.export(
            document: doc,
            format: fmt,
            options: BankExporter.Options(
                mode: effectiveMode,
                sheetIndex: opts.sheetIndex,
                includeUTF8BOM: fmt == .csv ? opts.includeUTF8BOM : false
            )
        )

        if opts.dryRun {
            let out = ConvertFileOutput(
                bank: doc.bank.rawValue,
                bankDisplayName: doc.bank.displayName,
                mode: effectiveMode.rawValue,
                dryRun: true,
                redacted: opts.query.redact,
                account: maskedAccount,
                summary: doc.summary,
                unresolvedRowCount: doc.unresolvedRows.count,
                outputs: [
                    WrittenOutputArtifact(
                        format: fmt.rawValue,
                        path: "<stdout>",
                        bytes: rendered.utf8.count,
                        rows: rowCount,
                        permissions: "-",
                        wouldOverwrite: false
                    ),
                ]
            )
            if global.json {
                emitSuccess(command: "convert", data: out)
            } else {
                io.writeStderr("dry-run: bank=\(doc.bank.rawValue) format=\(fmt.rawValue) rows=\(rowCount) bytes=\(rendered.utf8.count)\n")
            }
            return .ok
        }

        if global.json {
            emitSuccess(
                command: "convert",
                data: ConvertInlineOutput(
                    bank: doc.bank.rawValue,
                    bankDisplayName: doc.bank.displayName,
                    format: fmt.rawValue,
                    mode: effectiveMode.rawValue,
                    redacted: opts.query.redact,
                    rows: rowCount,
                    summary: doc.summary,
                    content: rendered
                )
            )
        } else {
            io.writeStdout(rendered)
        }
        return .ok
    }

    private func runKeychain(_ sub: KeychainSubcommand, global: GlobalOptions) throws -> CLIExitCode {
        let service = MacOSKeychainStore.defaultService
        switch sub {
        case .status:
            let profiles = try host.keychain.listProfiles()
            let current = SavedPassword.current(in: profiles)
            let out = KeychainStatusOutput(
                service: service,
                profile: current,
                configured: current != nil,
                profiles: profiles
            )
            if global.json {
                emitSuccess(command: "keychain.status", data: out)
            } else if profiles.isEmpty {
                io.writeStdout("저장된 비밀번호가 없습니다. 'bank-file keychain set --password-gui'로 저장하세요.\n")
            } else {
                io.writeStdout(profiles.map { $0 == SavedPassword.id ? "\($0)\n" : "\($0) (이전 버전에서 저장)\n" }.joined())
            }
            return .ok

        case .delete(let name):
            let profile = name ?? SavedPassword.id
            let deleted = try host.keychain.delete(profile: profile)
            let out = KeychainDeleteOutput(service: service, profile: profile, deleted: deleted)
            if global.json {
                emitSuccess(command: "keychain.delete", data: out)
            } else {
                io.writeStdout("keychain[\(profile)]: \(deleted ? "deleted" : "not found")\n")
            }
            return .ok

        case .set(let source):
            let profile = SavedPassword.id
            let secret: String
            switch source {
            case .guiPrompt:
                if global.nonInteractive {
                    throw CLIAppError(
                        exitCode: .usageError,
                        code: "NON_INTERACTIVE_CONFLICT",
                        message: "--non-interactive 모드에서는 --password-gui를 사용할 수 없습니다.",
                        retryable: false,
                        hint: "Remove --non-interactive or provide password via --password-stdin / --password-env / --password-file."
                    )
                }
                let replaces = (try? host.keychain.exists(profile: profile)) ?? false
                let req = GUIPasswordPromptRequest(
                    title: "BankFile — Keychain 비밀번호 저장",
                    subtitle: "거래내역 파일을 여는 비밀번호(생년월일 6자리)를 입력하세요.\n에이전트·채팅·로그에는 전달되지 않습니다."
                        + (replaces ? "\n\n이미 저장된 비밀번호가 새 값으로 바뀝니다." : ""),
                    confirmButtonTitle: "Keychain에 저장",
                    allowSaveToKeychain: false,
                    replacesSavedPassword: replaces
                )
                guard let result = host.promptPasswordGUI(req) else {
                    throw CLIAppError(
                        exitCode: .passwordRequired,
                        code: "PASSWORD_CANCELLED",
                        message: "사용자가 Keychain 비밀번호 입력을 취소했습니다.",
                        retryable: true,
                        hint: "Re-run 'bank-file keychain set --password-gui' when ready."
                    )
                }
                secret = result.password

            default:
                let allowInteractive = !global.json && !global.nonInteractive
                warnIfPasswordFileIsShared(source)
                guard let read = try host.readPassword(source: source, allowInteractive: allowInteractive),
                      !read.isEmpty
                else {
                    throw CLIAppError(
                        exitCode: .passwordRequired,
                        code: "PASSWORD_REQUIRED",
                        message: "Keychain에 저장할 비밀번호가 필요합니다.",
                        retryable: true,
                        hint: "Run 'bank-file keychain set --password-gui' or pipe via --password-stdin."
                    )
                }
                secret = read
            }

            try host.keychain.set(password: secret, profile: profile)
            let out = KeychainSetOutput(service: service, profile: profile, saved: true)
            if global.json {
                emitSuccess(command: "keychain.set", data: out)
            } else {
                io.writeStdout("keychain[\(profile)]: saved (service: \(service))\n")
            }
            return .ok
        }
    }

    // MARK: - Helpers

    /// A notice only: the file is still used. It goes to stderr so `--json` stdout stays valid.
    private func warnIfPasswordFileIsShared(_ source: PasswordSource) {
        guard case .file(let rawPath) = source else { return }
        let path = (rawPath as NSString).expandingTildeInPath
        guard let mode = (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber,
              mode.intValue & 0o077 != 0
        else { return }
        io.writeStderr("주의: 이 Mac의 다른 사용자가 비밀번호 파일에 접근할 수 있습니다. 권장: chmod 600 <비밀번호 파일>\n")
    }

    private func loadWithPassword(
        inputPath: String,
        bankHint: BankKind?,
        passwordSource: PasswordSource,
        global: GlobalOptions
    ) throws -> BankDocument {
        let url = expandURL(inputPath)
        let inspection = try BankFileLoader.inspect(url: url)

        if !inspection.encryption.isEncrypted {
            return try BankFileLoader.load(url: url, password: nil, bankHint: bankHint)
        }

        switch passwordSource {
        case .guiPrompt:
            if global.nonInteractive {
                throw CLIAppError(
                    exitCode: .usageError,
                    code: "NON_INTERACTIVE_CONFLICT",
                    message: "--non-interactive 모드에서는 --password-gui를 사용할 수 없습니다.",
                    retryable: false,
                    hint: "Remove --non-interactive to allow the macOS secure dialog, or use --password-keychain / --password-stdin."
                )
            }

            let enc = inspection.encryption
            let encDesc = [
                enc.scheme.rawValue.uppercased(),
                enc.cipherAlgorithm.map { "\($0)\(enc.keyBits.map { "-\($0)" } ?? "")" },
                enc.hashAlgorithm,
            ].compactMap { $0 }.joined(separator: " · ")

            let replaces = (try? host.keychain.exists(profile: SavedPassword.id)) ?? false
            let maxAttempts = 3
            var lastNotice: String? = nil
            for attempt in 1...maxAttempts {
                let req = GUIPasswordPromptRequest(
                    title: "BankFile — 암호화된 엑셀 비밀번호 입력",
                    subtitle: "\(inspection.fileName) (\(encDesc))\n비밀번호는 이 Mac 메모리에서만 복호화에 사용되며 에이전트·로그에 전달되지 않습니다.",
                    confirmButtonTitle: "복호화",
                    errorNotice: lastNotice,
                    allowSaveToKeychain: true,
                    replacesSavedPassword: replaces
                )
                guard let result = host.promptPasswordGUI(req) else {
                    throw CLIAppError(
                        exitCode: .passwordRequired,
                        code: "PASSWORD_CANCELLED",
                        message: "사용자가 비밀번호 입력을 취소했습니다.",
                        retryable: true,
                        hint: "Re-run with --password-gui when ready, or use --password-keychain."
                    )
                }
                do {
                    let doc = try BankFileLoader.load(url: url, password: result.password, bankHint: bankHint)
                    if result.saveToKeychain {
                        do {
                            try host.keychain.set(password: result.password, profile: SavedPassword.id)
                        } catch {
                            io.writeStderr("주의: 파일은 열었지만 비밀번호를 Keychain에 저장하지 못했습니다. \(error.localizedDescription)\n")
                        }
                    }
                    return doc
                } catch let err as BankFileError where err == .wrongPassword {
                    if attempt == maxAttempts {
                        throw err
                    }
                    lastNotice = "비밀번호가 맞지 않습니다. 다시 입력해 주세요. (\(attempt)/\(maxAttempts))"
                }
            }
            throw BankFileError.wrongPassword

        case .keychain:
            guard let id = SavedPassword.current(in: try host.keychain.listProfiles()),
                  let stored = try host.keychain.get(profile: id), !stored.isEmpty
            else {
                throw CLIAppError(
                    exitCode: .passwordRequired,
                    code: "KEYCHAIN_ITEM_NOT_FOUND",
                    message: "macOS Keychain에 저장된 비밀번호가 없습니다.",
                    retryable: true,
                    hint: "Run 'bank-file keychain set --password-gui' or run this command with '--password-gui' and check 'Save to Keychain'."
                )
            }
            return try BankFileLoader.load(url: url, password: stored, bankHint: bankHint)

        default:
            let allowInteractive = !global.json && !global.nonInteractive
            warnIfPasswordFileIsShared(passwordSource)
            guard let password = try host.readPassword(source: passwordSource, allowInteractive: allowInteractive),
                  !password.isEmpty
            else {
                throw BankFileError.passwordRequired
            }
            return try BankFileLoader.load(url: url, password: password, bankHint: bankHint)
        }
    }

    private func expandURL(_ raw: String) -> URL {
        URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
    }

    private func writePrivateFile(content: String, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        guard let data = content.data(using: .utf8) else {
            throw BankFileError.corruptFile("UTF-8 인코딩 실패")
        }
        let tmpURL = dir.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        let created = fm.createFile(
            atPath: tmpURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            throw BankFileError.corruptFile("출력 파일을 생성할 수 없습니다: \(url.path)")
        }
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: url)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    private func emitSuccess<T: Encodable & Sendable>(command: String, data: T) {
        let envelope = CLISuccessEnvelope(command: command, data: data)
        io.writeStdout(encodeJSON(envelope) + "\n")
    }

    private func emitError(_ error: CLIAppError, command: String, json: Bool) {
        if json {
            let envelope = CLIErrorEnvelope(command: command, error: error.body)
            io.writeStdout(encodeJSON(envelope) + "\n")
        } else {
            io.writeStderr("error[\(error.body.code)]: \(error.body.message)\n")
            if let hint = error.body.hint {
                io.writeStderr("hint: \(hint)\n")
            }
        }
    }

    private func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value),
              let str = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return str
    }
}
