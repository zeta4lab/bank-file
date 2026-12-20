import BankFileCore
import Foundation

public struct GlobalOptions: Sendable, Equatable {
    public var json: Bool
    public var nonInteractive: Bool

    public init(json: Bool = false, nonInteractive: Bool = false) {
        self.json = json
        self.nonInteractive = nonInteractive
    }
}

public enum PasswordSource: Equatable, Sendable {
    case interactiveTTY
    case guiPrompt(saveProfile: String)
    case keychain(profile: String)
    case stdin
    case fileDescriptor(Int32)
    case envVar(String)
    case file(String)
}

public enum KeychainSubcommand: Equatable, Sendable {
    case set(profile: String, passwordSource: PasswordSource)
    case status(profile: String?)
    case delete(profile: String)
}

public struct QueryCommandOptions: Equatable, Sendable {
    public let inputPath: String
    public let bankHint: BankKind?
    public let query: TransactionQuery
    public let passwordSource: PasswordSource

    public init(
        inputPath: String,
        bankHint: BankKind?,
        query: TransactionQuery,
        passwordSource: PasswordSource
    ) {
        self.inputPath = inputPath
        self.bankHint = bankHint
        self.query = query
        self.passwordSource = passwordSource
    }
}

public struct ConvertOptions: Equatable, Sendable {
    public let inputPath: String
    public let formats: [ExportFormat]
    public let mode: ParseMode
    public let bankHint: BankKind?
    public let sheetIndex: Int
    public let outputPath: String?
    public let outDir: String?
    public let includeUTF8BOM: Bool
    public let force: Bool
    public let dryRun: Bool
    public let query: TransactionQuery
    public let passwordSource: PasswordSource

    public init(
        inputPath: String,
        formats: [ExportFormat],
        mode: ParseMode,
        bankHint: BankKind?,
        sheetIndex: Int,
        outputPath: String?,
        outDir: String?,
        includeUTF8BOM: Bool,
        force: Bool,
        dryRun: Bool,
        query: TransactionQuery,
        passwordSource: PasswordSource
    ) {
        self.inputPath = inputPath
        self.formats = formats
        self.mode = mode
        self.bankHint = bankHint
        self.sheetIndex = sheetIndex
        self.outputPath = outputPath
        self.outDir = outDir
        self.includeUTF8BOM = includeUTF8BOM
        self.force = force
        self.dryRun = dryRun
        self.query = query
        self.passwordSource = passwordSource
    }
}

public enum CLICommand: Equatable, Sendable {
    case help(topic: String?)
    case version
    case about
    case describe
    case doctor
    case inspect(inputPath: String)
    case summary(QueryCommandOptions)
    case query(QueryCommandOptions)
    case convert(ConvertOptions)
    case keychain(KeychainSubcommand)
    case openGUI(inputPath: String?)

    public var name: String {
        switch self {
        case .help: return "help"
        case .version: return "version"
        case .about: return "about"
        case .describe: return "describe"
        case .doctor: return "doctor"
        case .inspect: return "inspect"
        case .summary: return "summary"
        case .query: return "query"
        case .convert: return "convert"
        case .keychain(let sub):
            switch sub {
            case .set: return "keychain.set"
            case .status: return "keychain.status"
            case .delete: return "keychain.delete"
            }
        case .openGUI: return "open"
        }
    }
}

public struct ParsedInvocation: Sendable, Equatable {
    public let options: GlobalOptions
    public let command: CLICommand

    public init(options: GlobalOptions, command: CLICommand) {
        self.options = options
        self.command = command
    }
}

public enum CLIParser {
    public static let defaultQueryLimit = 50

    public static func parse(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> ParsedInvocation {
        let nonIntEnv = environment["BANK_FILE_NON_INTERACTIVE"]?.lowercased()
        var options = GlobalOptions(
            json: environment["BANK_FILE_OUTPUT"]?.lowercased() == "json",
            nonInteractive: nonIntEnv == "1" || nonIntEnv == "true"
        )

        var remaining: [String] = []
        for arg in arguments {
            switch arg {
            case "--json":
                options.json = true
            case "--non-interactive":
                options.nonInteractive = true
            default:
                remaining.append(arg)
            }
        }

        guard let first = remaining.first else {
            return ParsedInvocation(options: options, command: .help(topic: nil))
        }

        if first == "-h" || first == "--help" || first == "help" {
            let topic = remaining.dropFirst().first
            return ParsedInvocation(options: options, command: .help(topic: topic))
        }
        if first == "-v" || first == "--version" || first == "version" {
            return ParsedInvocation(options: options, command: .version)
        }

        let subArgs = Array(remaining.dropFirst())
        if subArgs.contains("-h") || subArgs.contains("--help") {
            return ParsedInvocation(options: options, command: .help(topic: first))
        }

        switch first {
        case "about", "info":
            try ensureNoExtra(subArgs, command: "about")
            return ParsedInvocation(options: options, command: .about)

        case "describe":
            try ensureNoExtra(subArgs, command: "describe")
            return ParsedInvocation(options: options, command: .describe)

        case "doctor":
            try ensureNoExtra(subArgs, command: "doctor")
            return ParsedInvocation(options: options, command: .doctor)

        case "inspect":
            return ParsedInvocation(options: options, command: try parseInspect(subArgs))

        case "summary", "stats":
            return ParsedInvocation(options: options, command: try parseQueryLike(subArgs, isSummary: true))

        case "query", "filter":
            return ParsedInvocation(options: options, command: try parseQueryLike(subArgs, isSummary: false))

        case "convert":
            return ParsedInvocation(options: options, command: try parseConvert(subArgs))

        case "keychain":
            return ParsedInvocation(options: options, command: try parseKeychain(subArgs))

        case "open", "gui":
            return ParsedInvocation(options: options, command: try parseOpen(subArgs))

        default:
            if !first.hasPrefix("-") {
                return ParsedInvocation(options: options, command: try parseConvert(remaining))
            }
            throw CLIAppError(
                exitCode: .usageError,
                code: "UNKNOWN_COMMAND",
                message: "알 수 없는 명령 또는 옵션입니다: \(first)",
                hint: "Run 'bank-file describe --json' or 'bank-file help' for available commands."
            )
        }
    }

    // MARK: - Subcommand Parsers

    private static func parseInspect(_ args: [String]) throws -> CLICommand {
        var inputPath: String?
        for arg in args {
            if arg.hasPrefix("-") {
                throw usageError("inspect에서 지원하지 않는 옵션입니다: \(arg)")
            }
            if inputPath != nil {
                throw usageError("inspect 대상 파일은 하나만 지정할 수 있습니다.")
            }
            inputPath = arg
        }
        guard let path = inputPath else {
            throw usageError("inspect할 .xlsx 파일 경로를 지정하세요.")
        }
        return .inspect(inputPath: path)
    }

    private static func parseOpen(_ args: [String]) throws -> CLICommand {
        var inputPath: String?
        for arg in args {
            if arg.hasPrefix("-") {
                throw usageError("open에서 지원하지 않는 옵션입니다: \(arg)")
            }
            if inputPath != nil {
                throw usageError("open 대상 파일은 하나만 지정할 수 있습니다.")
            }
            inputPath = arg
        }
        return .openGUI(inputPath: inputPath)
    }

    private static func parseQueryLike(_ args: [String], isSummary: Bool) throws -> CLICommand {
        var inputPath: String?
        var bankHint: BankKind?
        var query = TransactionQuery(limit: isSummary ? nil : defaultQueryLimit)
        var passwordSource: PasswordSource = .interactiveTTY
        var passwordFlags = 0
        var keychainProfile = MacOSKeychainStore.defaultProfile
        var unlimited = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if let consumed = try parseSharedFilterOrPasswordFlag(
                args: args,
                index: i,
                bankHint: &bankHint,
                query: &query,
                passwordSource: &passwordSource,
                passwordFlags: &passwordFlags,
                keychainProfile: &keychainProfile,
                unlimited: &unlimited
            ) {
                i += consumed
                continue
            }
            if arg.hasPrefix("-") {
                throw usageError("\(isSummary ? "summary" : "query")에서 지원하지 않는 옵션입니다: \(arg)")
            }
            if inputPath != nil {
                throw usageError("입력 파일은 하나만 지정할 수 있습니다.")
            }
            inputPath = arg
            i += 1
        }

        if passwordFlags > 1 {
            throw usageError("비밀번호 입력 옵션은 하나만 지정할 수 있습니다.")
        }
        passwordSource = applyKeychainProfile(keychainProfile, to: passwordSource)
        if unlimited {
            query.limit = nil
        }
        guard let path = inputPath else {
            throw usageError("\(isSummary ? "summary" : "query") 대상 .xlsx 파일 경로를 지정하세요.")
        }

        let opts = QueryCommandOptions(
            inputPath: path,
            bankHint: bankHint,
            query: query,
            passwordSource: passwordSource
        )
        return isSummary ? .summary(opts) : .query(opts)
    }

    private static func parseConvert(_ args: [String]) throws -> CLICommand {
        var inputPath: String?
        var explicitFormats: [ExportFormat] = []
        var mode: ParseMode = .normalized
        var bankHint: BankKind?
        var sheetIndex = 0
        var outputPath: String?
        var outDir: String?
        var includeBOM = false
        var force = false
        var dryRun = false
        var query = TransactionQuery(limit: nil)
        var passwordSource: PasswordSource = .interactiveTTY
        var passwordFlags = 0
        var keychainProfile = MacOSKeychainStore.defaultProfile
        var unlimited = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if let consumed = try parseSharedFilterOrPasswordFlag(
                args: args,
                index: i,
                bankHint: &bankHint,
                query: &query,
                passwordSource: &passwordSource,
                passwordFlags: &passwordFlags,
                keychainProfile: &keychainProfile,
                unlimited: &unlimited
            ) {
                i += consumed
                continue
            }

            switch arg {
            case "-f", "--format":
                let val = try requireValue(for: arg, at: i + 1, in: args)
                guard let fmt = ExportFormat.parse(val) else {
                    throw usageError("지원하지 않는 형식입니다: \(val) (지원: json, csv, yaml, md)")
                }
                if !explicitFormats.contains(fmt) { explicitFormats.append(fmt) }
                i += 2

            case "--formats":
                let val = try requireValue(for: arg, at: i + 1, in: args)
                let parts = val.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard !parts.isEmpty else {
                    throw usageError("--formats 뒤에 쉼표로 구분된 형식을 지정하세요 (예: json,csv,yaml,md)")
                }
                for p in parts {
                    guard let fmt = ExportFormat.parse(p) else {
                        throw usageError("지원하지 않는 형식입니다: \(p) (지원: json, csv, yaml, md)")
                    }
                    if !explicitFormats.contains(fmt) { explicitFormats.append(fmt) }
                }
                i += 2

            case "--all-formats":
                explicitFormats = ExportFormat.allCases
                i += 1

            case "-o", "--output":
                outputPath = try requireValue(for: arg, at: i + 1, in: args)
                i += 2

            case "--out-dir":
                outDir = try requireValue(for: arg, at: i + 1, in: args)
                i += 2

            case "--mode":
                let val = try requireValue(for: arg, at: i + 1, in: args)
                guard let m = ParseMode(rawValue: val.lowercased()) else {
                    throw usageError("지원하지 않는 모드입니다: \(val) (지원: normalized, raw)")
                }
                mode = m
                i += 2

            case "--raw":
                mode = .raw
                i += 1

            case "--sheet":
                let val = try requireValue(for: arg, at: i + 1, in: args)
                guard let idx = Int(val), idx >= 0 else {
                    throw usageError("--sheet 뒤에 0 이상의 시트 인덱스를 지정하세요.")
                }
                sheetIndex = idx
                i += 2

            case "--bom":
                includeBOM = true
                i += 1

            case "--force":
                force = true
                i += 1

            case "--dry-run":
                dryRun = true
                i += 1

            default:
                if arg.hasPrefix("-") {
                    throw usageError("convert에서 지원하지 않는 옵션입니다: \(arg)")
                }
                if inputPath != nil {
                    throw usageError("입력 파일은 하나만 지정할 수 있습니다.")
                }
                inputPath = arg
                i += 1
            }
        }

        if passwordFlags > 1 {
            throw usageError("비밀번호 입력 옵션은 하나만 지정할 수 있습니다.")
        }
        passwordSource = applyKeychainProfile(keychainProfile, to: passwordSource)
        if outputPath != nil && outDir != nil {
            throw usageError("-o/--output과 --out-dir는 함께 지정할 수 없습니다.")
        }
        guard let path = inputPath else {
            throw usageError("변환할 .xlsx 파일 경로를 지정하세요.")
        }
        if unlimited {
            query.limit = nil
        }

        let resolvedFormats: [ExportFormat]
        if !explicitFormats.isEmpty {
            resolvedFormats = explicitFormats
        } else if let outputPath,
                  let inferred = ExportFormat.parse(URL(fileURLWithPath: outputPath).pathExtension)
        {
            resolvedFormats = [inferred]
        } else {
            resolvedFormats = [.json]
        }

        if resolvedFormats.count > 1 && outDir == nil {
            throw usageError("여러 형식을 동시에 변환할 때는 --out-dir <디렉터리>를 지정하세요.")
        }

        return .convert(
            ConvertOptions(
                inputPath: path,
                formats: resolvedFormats,
                mode: mode,
                bankHint: bankHint,
                sheetIndex: sheetIndex,
                outputPath: outputPath,
                outDir: outDir,
                includeUTF8BOM: includeBOM,
                force: force,
                dryRun: dryRun,
                query: query,
                passwordSource: passwordSource
            )
        )
    }

    private static func parseKeychain(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            throw usageError("keychain 하위 명령(set | status | delete)을 지정하세요.")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "status", "list":
            var profile: String?
            var i = 0
            while i < rest.count {
                switch rest[i] {
                case "--profile", "--keychain-profile":
                    profile = try requireValue(for: rest[i], at: i + 1, in: rest)
                    i += 2
                default:
                    throw usageError("keychain status에서 지원하지 않는 옵션입니다: \(rest[i])")
                }
            }
            return .keychain(.status(profile: profile))

        case "delete", "remove", "rm":
            var profile = MacOSKeychainStore.defaultProfile
            var i = 0
            while i < rest.count {
                switch rest[i] {
                case "--profile", "--keychain-profile":
                    profile = try requireValue(for: rest[i], at: i + 1, in: rest)
                    i += 2
                default:
                    throw usageError("keychain delete에서 지원하지 않는 옵션입니다: \(rest[i])")
                }
            }
            return .keychain(.delete(profile: profile))

        case "set":
            var profile = MacOSKeychainStore.defaultProfile
            var passwordSource: PasswordSource = .interactiveTTY
            var passwordFlags = 0
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--profile", "--keychain-profile":
                    profile = try requireValue(for: arg, at: i + 1, in: rest)
                    i += 2
                case "--password-gui":
                    passwordSource = .guiPrompt(saveProfile: profile)
                    passwordFlags += 1
                    i += 1
                case "--password-stdin":
                    passwordSource = .stdin
                    passwordFlags += 1
                    i += 1
                case "--password-fd":
                    let val = try requireValue(for: arg, at: i + 1, in: rest)
                    guard let fd = Int32(val), fd >= 0 else {
                        throw usageError("--password-fd 뒤에 유효한 파일 디스크립터 번호를 지정하세요.")
                    }
                    passwordSource = .fileDescriptor(fd)
                    passwordFlags += 1
                    i += 2
                case "--password-env":
                    passwordSource = .envVar(try requireValue(for: arg, at: i + 1, in: rest))
                    passwordFlags += 1
                    i += 2
                case "--password-file":
                    passwordSource = .file(try requireValue(for: arg, at: i + 1, in: rest))
                    passwordFlags += 1
                    i += 2
                case "-p", "--password":
                    throw CLIAppError(
                        exitCode: .usageError,
                        code: "INSECURE_PASSWORD_ARG",
                        message: "보안상 커맨드라인 평문 비밀번호 인자(\(arg))는 지원하지 않습니다.",
                        retryable: false,
                        hint: "Use --password-gui, --password-stdin, --password-fd, --password-env, --password-file, or interactive TTY."
                    )
                default:
                    throw usageError("keychain set에서 지원하지 않는 옵션입니다: \(arg)")
                }
            }
            if passwordFlags > 1 {
                throw usageError("비밀번호 입력 옵션은 하나만 지정할 수 있습니다.")
            }
            passwordSource = applyKeychainProfile(profile, to: passwordSource)
            return .keychain(.set(profile: profile, passwordSource: passwordSource))

        case "get", "print", "show":
            throw CLIAppError(
                exitCode: .usageError,
                code: "SECRET_EXPORT_FORBIDDEN",
                message: "보안상 Keychain에 저장된 비밀번호를 CLI로 출력하는 명령은 제공하지 않습니다.",
                retryable: false,
                hint: "Use '--password-keychain' directly with summary, query, or convert."
            )

        default:
            throw usageError("알 수 없는 keychain 하위 명령입니다: \(sub) (지원: set, status, delete)")
        }
    }

    private static func applyKeychainProfile(_ profile: String, to source: PasswordSource) -> PasswordSource {
        switch source {
        case .guiPrompt:
            return .guiPrompt(saveProfile: profile)
        case .keychain(let existing):
            return existing == MacOSKeychainStore.defaultProfile ? .keychain(profile: profile) : source
        default:
            return source
        }
    }

    // MARK: - Shared Flag Parser (Filters, Pagination, Redaction, Password)

    private static func parseSharedFilterOrPasswordFlag(
        args: [String],
        index i: Int,
        bankHint: inout BankKind?,
        query: inout TransactionQuery,
        passwordSource: inout PasswordSource,
        passwordFlags: inout Int,
        keychainProfile: inout String,
        unlimited: inout Bool
    ) throws -> Int? {
        let arg = args[i]
        switch arg {
        case "--bank":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            switch val.lowercased() {
            case "auto": bankHint = nil
            case "kakaobank", "kakao": bankHint = .kakaobank
            case "tossbank", "toss": bankHint = .tossbank
            case "unknown", "generic": bankHint = .unknown
            default:
                throw usageError("지원하지 않는 은행 값입니다: \(val) (지원: auto, kakaobank, tossbank)")
            }
            return 2

        case "--from":
            query.fromDate = try requireValue(for: arg, at: i + 1, in: args)
            return 2

        case "--to":
            query.toDate = try requireValue(for: arg, at: i + 1, in: args)
            return 2

        case "--direction":
            let val = try requireValue(for: arg, at: i + 1, in: args).lowercased()
            switch val {
            case "income", "in", "입금": query.direction = .income
            case "expense", "out", "출금": query.direction = .expense
            case "unknown": query.direction = .unknown
            default:
                throw usageError("지원하지 않는 방향 값입니다: \(val) (지원: income, expense)")
            }
            return 2

        case "--type":
            query.transactionType = try requireValue(for: arg, at: i + 1, in: args)
            return 2

        case "--search":
            query.search = try requireValue(for: arg, at: i + 1, in: args)
            return 2

        case "--min-amount":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            guard let n = Int64(val), n >= 0 else {
                throw usageError("--min-amount 뒤에 0 이상의 정수를 지정하세요.")
            }
            query.minAmount = n
            return 2

        case "--max-amount":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            guard let n = Int64(val), n >= 0 else {
                throw usageError("--max-amount 뒤에 0 이상의 정수를 지정하세요.")
            }
            query.maxAmount = n
            return 2

        case "--sort":
            let val = try requireValue(for: arg, at: i + 1, in: args).lowercased()
            guard let field = TransactionQuery.SortField(rawValue: val) else {
                throw usageError("지원하지 않는 정렬 기준입니다: \(val) (지원: row, date, amount, signed_amount, balance)")
            }
            query.sortBy = field
            return 2

        case "--desc":
            query.descending = true
            return 1

        case "--asc":
            query.descending = false
            return 1

        case "--limit":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            guard let n = Int(val), n >= 0 else {
                throw usageError("--limit 뒤에 0 이상의 정수를 지정하세요 (0 = 전체).")
            }
            if n == 0 {
                unlimited = true
                query.limit = nil
            } else {
                unlimited = false
                query.limit = n
            }
            return 2

        case "--all":
            unlimited = true
            query.limit = nil
            return 1

        case "--offset":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            guard let n = Int(val), n >= 0 else {
                throw usageError("--offset 뒤에 0 이상의 정수를 지정하세요.")
            }
            query.offset = n
            return 2

        case "--redact", "--mask":
            query.redact = true
            return 1

        case "--password-gui":
            passwordSource = .guiPrompt(saveProfile: keychainProfile)
            passwordFlags += 1
            return 1

        case "--password-keychain":
            passwordSource = .keychain(profile: keychainProfile)
            passwordFlags += 1
            return 1

        case _ where arg.hasPrefix("--password-keychain="):
            let prof = String(arg.dropFirst("--password-keychain=".count))
            guard !prof.isEmpty else {
                throw usageError("--password-keychain=<profile> 뒤에 프로필 이름을 지정하세요.")
            }
            passwordSource = .keychain(profile: prof)
            passwordFlags += 1
            return 1

        case "--keychain-profile":
            keychainProfile = try requireValue(for: arg, at: i + 1, in: args)
            return 2

        case "--password-stdin":
            passwordSource = .stdin
            passwordFlags += 1
            return 1

        case "--password-fd":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            guard let fd = Int32(val), fd >= 0 else {
                throw usageError("--password-fd 뒤에 유효한 파일 디스크립터 번호를 지정하세요.")
            }
            passwordSource = .fileDescriptor(fd)
            passwordFlags += 1
            return 2

        case "--password-env":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            passwordSource = .envVar(val)
            passwordFlags += 1
            return 2

        case "--password-file":
            let val = try requireValue(for: arg, at: i + 1, in: args)
            passwordSource = .file(val)
            passwordFlags += 1
            return 2

        case "-p", "--password":
            throw CLIAppError(
                exitCode: .usageError,
                code: "INSECURE_PASSWORD_ARG",
                message: "보안상 커맨드라인 평문 비밀번호 인자(\(arg))는 지원하지 않습니다.",
                retryable: false,
                hint: "Use --password-gui, --password-keychain, --password-stdin, --password-fd <n>, --password-env <VAR>, --password-file <path>, or 'bank-file open <file>'."
            )

        default:
            return nil
        }
    }

    private static func requireValue(for flag: String, at index: Int, in args: [String]) throws -> String {
        guard index < args.count else {
            throw usageError("\(flag) 뒤에 값을 지정하세요.")
        }
        return args[index]
    }

    private static func ensureNoExtra(_ args: [String], command: String) throws {
        if let first = args.first {
            throw usageError("\(command) 명령은 추가 인자(\(first))를 받지 않습니다.")
        }
    }

    private static func usageError(_ message: String) -> CLIAppError {
        CLIAppError(
            exitCode: .usageError,
            code: "INVALID_ARGUMENTS",
            message: message,
            retryable: false,
            hint: "Run 'bank-file help' or 'bank-file describe --json' for usage."
        )
    }
}

public enum HelpText {
    public static func text(for topic: String?) -> String {
        switch topic?.lowercased() {
        case "convert":
            return """
            USAGE:
              \(AppMetadata.cliName) convert <file.xlsx> [OPTIONS]

            OUTPUT OPTIONS:
              -f, --format <fmt>       json | csv | yaml | md (기본: 출력 확장자 추론 또는 json)
              --formats <list>         복수 형식 일괄 변환 (예: json,csv,yaml,md — --out-dir 필수)
              --all-formats            4종(json,csv,yaml,md) 일괄 변환 (--out-dir 필수)
              -o, --output <path>      단일 파일 저장 (권한 0600, 기존 파일 덮어쓰기 시 --force 필요)
              --out-dir <dir>          출력 디렉터리 지정 (권한 0600)
              --force                  기존 출력 파일 덮어쓰기 허용
              --dry-run                파일을 쓰지 않고 복호화·파싱·경로 검증만 수행
              --mode <mode>            normalized (기본) | raw (또는 --raw)
              --sheet <index>          raw 모드 시트 인덱스 (기본: 0)
              --bom                    CSV 출력 시 UTF-8 BOM 포함
              --redact                 예금주·계좌번호·이체 상대 이름 마스킹, 메모/부가열 비노출 (raw 모드 불가)

            FILTER & PASSWORD OPTIONS:
              --bank <auto|kakaobank|tossbank>
              --from <YYYY-MM-DD>      --to <YYYY-MM-DD>
              --direction <income|expense>  --type <keyword>  --search <keyword>
              --min-amount <int>       --max-amount <int>
              --sort <row|date|amount|signed_amount|balance>  --desc  --limit <N>  --offset <N>
              --password-stdin | --password-fd <n> | --password-env <VAR> | --password-file <path>
              --json                   파일 저장/dry-run 시 메타데이터 전용 JSON 봉투 출력
            """
        case "query":
            return """
            USAGE:
              \(AppMetadata.cliName) query <file.xlsx> [OPTIONS]

            에이전트 컨텍스트 절약을 위해 기본 최대 50건(--limit 50)만 반환하며 totalMatched/hasMore를 함께 제공합니다.

            OPTIONS:
              --from <YYYY-MM-DD>      --to <YYYY-MM-DD>
              --direction <income|expense>  --type <keyword>  --search <keyword>
              --min-amount <int>       --max-amount <int>
              --sort <row|date|amount|signed_amount|balance>  --desc | --asc
              --limit <N>              최대 반환 건수 (기본: 50, 0 또는 --all 시 전체)
              --offset <N>             건너뛸 건수 (페이지네이션)
              --redact                 계좌번호·이체 상대 이름 마스킹, 메모 비노출
              --password-stdin | --password-fd <n> | --password-env <VAR> | --password-file <path>
              --json                   구조화 JSON 봉투 출력
            """
        case "summary":
            return """
            USAGE:
              \(AppMetadata.cliName) summary <file.xlsx> [OPTIONS]

            원본 거래 행을 출력하지 않고 은행·기간·건수·입출금 합계·월별 집계·유형별 집계만 반환합니다.

            OPTIONS:
              --bank <auto|kakaobank|tossbank>
              --from <YYYY-MM-DD>      --to <YYYY-MM-DD>
              --direction <income|expense>  --type <keyword>  --search <keyword>
              --min-amount <int>       --max-amount <int>
              --password-stdin | --password-fd <n> | --password-env <VAR> | --password-file <path>
              --json                   구조화 JSON 봉투 출력
            """
        case "keychain":
            return """
            USAGE:
              \(AppMetadata.cliName) keychain set [--profile <name>] [--password-gui | --password-stdin | ...] [--json]
              \(AppMetadata.cliName) keychain status [--profile <name>] [--json]
              \(AppMetadata.cliName) keychain delete [--profile <name>] [--json]

            macOS Keychain(서비스: \(MacOSKeychainStore.defaultService))에 비밀번호를 안전하게 저장·확인·삭제합니다.
            보안상 저장된 비밀번호를 CLI로 출력하는 get 명령은 제공하지 않으며, summary/query/convert에서
            `--password-keychain` (또는 `--password-keychain=<profile>`)으로 내부 복호화에만 사용합니다.
            """
        default:
            return """
            \(AppMetadata.cliName) \(CLIVersion.current) — 카카오뱅크·토스뱅크 암호화 XLSX 복호화·조회·변환 CLI

            USAGE:
              \(AppMetadata.cliName) <command> [args] [--json] [--non-interactive]

            COMMANDS:
              describe                 기계 판독용 CLI 기능·스키마·종료코드 매니페스트 출력
              doctor                   macOS 앱·CLI·환경 상태 점검
              about                    버전·라이선스·저장소 정보
              inspect <file.xlsx>      비밀번호 없이 암호화 방식·파일 크기 메타데이터 확인
              summary <file.xlsx>      원본 행 비노출 집계 요약 (월별·유형별·총 입출금)
              query <file.xlsx>        필터·정렬·페이지네이션 거래 조회 (기본 50건, --redact 지원)
              convert <file.xlsx>      json | csv | yaml | md 변환 (단일/일괄, --dry-run, --force)
              keychain <set|status|delete>  macOS Keychain 비밀번호 관리 (비밀번호 출력 불가)
              open [file.xlsx]         BankFile.app macOS 표 뷰어 창 실행
              help [command]           명령별 도움말

            PASSWORD OPTIONS (summary / query / convert):
              --password-gui           macOS 네이티브 보안 입력창(NSSecureTextField) 팝업 (에이전트 비노출)
              --password-keychain      macOS Keychain 저장 비밀번호 사용 (--keychain-profile <name>)
              --password-stdin | --password-fd <n> | --password-env <VAR> | --password-file <path>

            GLOBAL OPTIONS:
              --json                   모든 응답·오류를 schemaVersion=1 JSON 봉투로 출력 (BANK_FILE_OUTPUT=json)
              --non-interactive        TTY/GUI 대화형 프롬프트 차단 (암호화 파일이면 즉시 exit 4 반환)
            """
        }
    }
}
