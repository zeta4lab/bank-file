import BankFileCore
import Foundation

public enum CLIVersion {
    public static let current = AppMetadata.version
    public static let schemaVersion = 1
}

/// Deterministic exit codes for agents and scripts.
public enum CLIExitCode: Int32, Sendable, Codable, Equatable {
    case ok = 0
    case runtimeError = 1
    case usageError = 2
    case wrongPassword = 3
    case passwordRequired = 4
    case unsupportedFormat = 5
    case headerNotFound = 6
    case fileExists = 7
    case fileNotFound = 8
}

public struct CLIErrorBody: Sendable, Codable, Equatable {
    public let code: String
    public let message: String
    public let retryable: Bool
    public let hint: String?

    public init(code: String, message: String, retryable: Bool = false, hint: String? = nil) {
        self.code = code
        self.message = message
        self.retryable = retryable
        self.hint = hint
    }
}

public struct CLIAppError: Error, Sendable, Equatable {
    public let exitCode: CLIExitCode
    public let body: CLIErrorBody

    public init(
        exitCode: CLIExitCode,
        code: String,
        message: String,
        retryable: Bool = false,
        hint: String? = nil
    ) {
        self.exitCode = exitCode
        self.body = CLIErrorBody(code: code, message: message, retryable: retryable, hint: hint)
    }

    public static func from(_ error: BankFileError) -> CLIAppError {
        switch error {
        case .fileNotFound(let path):
            return CLIAppError(
                exitCode: .fileNotFound,
                code: "FILE_NOT_FOUND",
                message: "파일을 찾을 수 없습니다: \(path)",
                retryable: false,
                hint: "Check the file path and ensure the .xlsx file exists."
            )
        case .fileTooLarge(let limit):
            return CLIAppError(
                exitCode: .runtimeError,
                code: "FILE_TOO_LARGE",
                message: error.localizedDescription,
                retryable: false,
                hint: "Maximum supported file size is \(limit / (1024 * 1024)) MiB."
            )
        case .passwordRequired:
            return CLIAppError(
                exitCode: .passwordRequired,
                code: "PASSWORD_REQUIRED",
                message: error.localizedDescription,
                retryable: true,
                hint: "Use --password-gui (macOS secure dialog, agent never sees password), --password-keychain (macOS Keychain), --password-stdin, --password-env <VAR>, --password-file <path>, or 'bank-file open <file>'."
            )
        case .wrongPassword:
            return CLIAppError(
                exitCode: .wrongPassword,
                code: "WRONG_PASSWORD",
                message: error.localizedDescription,
                retryable: true,
                hint: "Ask the user to re-enter it with --password-gui. Never ask for the password or a birth date in chat."
            )
        case .legacyXlsUnsupported:
            return CLIAppError(
                exitCode: .unsupportedFormat,
                code: "LEGACY_XLS",
                message: error.localizedDescription,
                retryable: false,
                hint: "Legacy BIFF .xls files are unsupported. Ask the user to re-export as .xlsx."
            )
        case .unsupportedEncryption(let detail):
            return CLIAppError(
                exitCode: .unsupportedFormat,
                code: "UNSUPPORTED_ENCRYPTION",
                message: "지원하지 않는 암호화 형식입니다: \(detail)",
                retryable: false,
                hint: "Run 'bank-file inspect <file> --json' to inspect the encryption metadata."
            )
        case .corruptFile(let detail):
            return CLIAppError(
                exitCode: .runtimeError,
                code: "CORRUPT_FILE",
                message: "파일을 읽을 수 없습니다: \(detail)",
                retryable: false,
                hint: "Confirm the file is a valid .xlsx export and was not truncated during download."
            )
        case .unsafeArchive(let detail):
            return CLIAppError(
                exitCode: .runtimeError,
                code: "UNSAFE_ARCHIVE",
                message: "안전하게 읽을 수 없는 XLSX 아카이브입니다: \(detail)",
                retryable: false,
                hint: "Archive failed ZIP safety limits or CRC32 verification."
            )
        case .headerNotFound:
            return CLIAppError(
                exitCode: .headerNotFound,
                code: "HEADER_NOT_FOUND",
                message: error.localizedDescription,
                retryable: true,
                hint: "Re-run with '--mode raw' (or '--raw') to inspect raw worksheet cells."
            )
        case .invalidArgument(let detail):
            return CLIAppError(
                exitCode: .usageError,
                code: "INVALID_ARGUMENTS",
                message: detail,
                retryable: false,
                hint: "Run 'bank-file describe --json' or 'bank-file help' for valid options."
            )
        case .keychain:
            return CLIAppError(
                exitCode: .runtimeError,
                code: "KEYCHAIN_ERROR",
                message: error.localizedDescription,
                retryable: false,
                hint: "macOS Keychain refused the operation. The statement file is not the cause. Run 'bank-file doctor', or manage the entry in BankFile.app (저장된 비밀번호)."
            )
        }
    }
}

public struct CLISuccessEnvelope<T: Encodable & Sendable>: Encodable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let command: String
    public let data: T

    public init(command: String, data: T) {
        self.schemaVersion = CLIVersion.schemaVersion
        self.ok = true
        self.command = command
        self.data = data
    }
}

public struct CLIErrorEnvelope: Encodable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let command: String
    public let error: CLIErrorBody

    public init(command: String, error: CLIErrorBody) {
        self.schemaVersion = CLIVersion.schemaVersion
        self.ok = false
        self.command = command
        self.error = error
    }
}

public protocol CLIIO: Sendable {
    func writeStdout(_ text: String)
    func writeStderr(_ text: String)
}

public struct StandardCLIIO: CLIIO, Sendable {
    public init() {}

    public func writeStdout(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    public func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}

public final class BufferCLIIO: CLIIO, @unchecked Sendable {
    private let lock = NSLock()
    private var outBuffer = ""
    private var errBuffer = ""

    public init() {}

    public var stdout: String {
        lock.lock()
        defer { lock.unlock() }
        return outBuffer
    }

    public var stderr: String {
        lock.lock()
        defer { lock.unlock() }
        return errBuffer
    }

    public func writeStdout(_ text: String) {
        lock.lock()
        outBuffer += text
        lock.unlock()
    }

    public func writeStderr(_ text: String) {
        lock.lock()
        errBuffer += text
        lock.unlock()
    }
}

// MARK: - Self-Describing Capability Manifest (`describe --json`)

public struct CLICommandSpec: Codable, Sendable, Equatable {
    public let name: String
    public let summary: String
    public let mutating: Bool
    public let requiresPasswordIfEncrypted: Bool
    public let usage: String
    public let flags: [String]
}

public struct DescribeOutput: Codable, Sendable, Equatable {
    public let name: String
    public let version: String
    public let schemaVersion: Int
    public let globalOptions: [String]
    public let envVars: [String: String]
    public let supportedBanks: [String]
    public let supportedFormats: [String]
    public let passwordSources: [String]
    public let securityContract: [String]
    public let exitCodes: [String: Int32]
    public let commands: [CLICommandSpec]

    public static func current() -> DescribeOutput {
        DescribeOutput(
            name: AppMetadata.cliName,
            version: CLIVersion.current,
            schemaVersion: CLIVersion.schemaVersion,
            globalOptions: [
                "--json (emit structured JSON envelope; also enabled by BANK_FILE_OUTPUT=json)",
                "--non-interactive (never block on TTY password prompt; fail fast with PASSWORD_REQUIRED)",
            ],
            envVars: [
                "BANK_FILE_OUTPUT": "Set to 'json' to enable --json envelope globally.",
                "BANK_FILE_NON_INTERACTIVE": "Set to '1' or 'true' to disable interactive TTY prompts.",
            ],
            supportedBanks: BankKind.allCases.map(\.rawValue),
            supportedFormats: ExportFormat.allCases.map(\.rawValue),
            passwordSources: [
                "--password-gui (native macOS NSSecureTextField dialog; agent never sees password)",
                "--password-keychain (macOS Keychain under net.zeta4.bank-file)",
                "--password-stdin",
                "--password-fd <n>",
                "--password-env <VAR>",
                "--password-file <path>",
                "interactive TTY hidden prompt (only when not --json and not --non-interactive)",
            ],
            securityContract: [
                "Plaintext CLI argument (--password/-p) is intentionally rejected to prevent argv/ps/history leaks.",
                "With --password-gui or --password-keychain, the AI agent never sees or logs the user's password.",
                "There is intentionally no 'keychain get' subcommand so agents cannot exfiltrate stored passwords.",
                "Decrypted plaintext buffers are zeroed in memory via memset_s immediately after parsing.",
                "Output files written via -o or --out-dir use atomic replacement and 0600 (owner-only) permissions.",
                "Existing output files are never overwritten unless --force is explicitly passed.",
                "When --json is combined with -o or --out-dir, stdout emits metadata only (no raw transactions).",
            ],
            exitCodes: [
                "ok": CLIExitCode.ok.rawValue,
                "runtime_error": CLIExitCode.runtimeError.rawValue,
                "usage_error": CLIExitCode.usageError.rawValue,
                "wrong_password": CLIExitCode.wrongPassword.rawValue,
                "password_required": CLIExitCode.passwordRequired.rawValue,
                "unsupported_format": CLIExitCode.unsupportedFormat.rawValue,
                "header_not_found": CLIExitCode.headerNotFound.rawValue,
                "file_exists": CLIExitCode.fileExists.rawValue,
                "file_not_found": CLIExitCode.fileNotFound.rawValue,
            ],
            commands: [
                CLICommandSpec(
                    name: "describe",
                    summary: "Print machine-readable CLI capability manifest, schemas, and exit codes.",
                    mutating: false,
                    requiresPasswordIfEncrypted: false,
                    usage: "bank-file describe [--json]",
                    flags: ["--json"]
                ),
                CLICommandSpec(
                    name: "doctor",
                    summary: "Verify BankFile.app presence, CLI path, and macOS environment readiness.",
                    mutating: false,
                    requiresPasswordIfEncrypted: false,
                    usage: "bank-file doctor [--json]",
                    flags: ["--json"]
                ),
                CLICommandSpec(
                    name: "about",
                    summary: "Show version, requirements, privacy, license, repository, and runtime metadata.",
                    mutating: false,
                    requiresPasswordIfEncrypted: false,
                    usage: "bank-file about [--json]",
                    flags: ["--json"]
                ),
                CLICommandSpec(
                    name: "inspect",
                    summary: "Inspect file size and MS-OFFCRYPTO encryption metadata without decrypting.",
                    mutating: false,
                    requiresPasswordIfEncrypted: false,
                    usage: "bank-file inspect <file.xlsx> [--json]",
                    flags: ["--json"]
                ),
                CLICommandSpec(
                    name: "summary",
                    summary: "Compute compact aggregate statistics (bank, period, totals, monthly & type breakdown) without dumping raw rows.",
                    mutating: false,
                    requiresPasswordIfEncrypted: true,
                    usage: "bank-file summary <file.xlsx> [FILTER & PASSWORD FLAGS] [--json]",
                    flags: ["--bank", "--from", "--to", "--direction", "--type", "--search", "--min-amount", "--max-amount", "--password-gui", "--password-keychain", "--password-stdin", "--password-fd", "--password-env", "--password-file", "--json"]
                ),
                CLICommandSpec(
                    name: "query",
                    summary: "Filter, sort, paginate, and optionally redact transactions for low-context agent inspection.",
                    mutating: false,
                    requiresPasswordIfEncrypted: true,
                    usage: "bank-file query <file.xlsx> [FILTER, SORT, PAGE & PASSWORD FLAGS] [--json]",
                    flags: ["--bank", "--from", "--to", "--direction", "--type", "--search", "--min-amount", "--max-amount", "--sort", "--desc", "--limit", "--offset", "--redact", "--password-gui", "--password-keychain", "--password-stdin", "--password-fd", "--password-env", "--password-file", "--json"]
                ),
                CLICommandSpec(
                    name: "convert",
                    summary: "Decrypt and convert to json, csv, yaml, or md (single file, stdout, or multi-format batch into --out-dir).",
                    mutating: true,
                    requiresPasswordIfEncrypted: true,
                    usage: "bank-file convert <file.xlsx> [-f json|csv|yaml|md] [--formats a,b] [-o path | --out-dir dir] [--dry-run] [--force] [OPTIONS]",
                    flags: ["-f/--format", "--formats", "--all-formats", "-o/--output", "--out-dir", "--mode", "--raw", "--bank", "--sheet", "--bom", "--force", "--dry-run", "--redact", "--from", "--to", "--direction", "--type", "--search", "--min-amount", "--max-amount", "--sort", "--desc", "--limit", "--offset", "--password-gui", "--password-keychain", "--password-stdin", "--password-fd", "--password-env", "--password-file", "--json"]
                ),
                CLICommandSpec(
                    name: "keychain",
                    summary: "Manage macOS Keychain password entries (list, set, delete — never prints stored secrets).",
                    mutating: true,
                    requiresPasswordIfEncrypted: false,
                    usage: "bank-file keychain <list|set|delete> [--password-gui|--password-stdin|...] [--json]",
                    flags: ["--password-gui", "--password-stdin", "--password-fd", "--password-env", "--password-file", "--json"]
                ),
                CLICommandSpec(
                    name: "open",
                    summary: "Launch BankFile.app desktop table viewer (optionally opening the given .xlsx file).",
                    mutating: false,
                    requiresPasswordIfEncrypted: false,
                    usage: "bank-file open [file.xlsx] [--json]",
                    flags: ["--json"]
                ),
            ]
        )
    }
}
