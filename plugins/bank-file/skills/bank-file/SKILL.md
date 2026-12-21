---
name: bank-file
description: >-
  Use this skill when the user wants to inspect, decrypt, summarize, query, view
  in BankFile.app, or convert encrypted KakaoBank or TossBank Excel (.xlsx) statements
  into JSON, CSV, YAML, or Markdown. Works only on a Mac running macOS 26 or later.
---

# BankFile — Agent-First Bank XLSX Decryptor, Query & Converter

Use `bank-file` to safely decrypt, summarize, query, view, and convert KakaoBank (Agile v4.4) and TossBank (Standard v4.2) `.xlsx` statements locally on macOS.

## Before You Start: Mac Only

Run `uname -s` first. If it is not `Darwin`, stop and tell the user that this plugin works only in a session running on their own Mac (macOS 26+). Do not upload the statement elsewhere or write a replacement decryptor.

Decryption is local, but anything a command prints enters this conversation and is sent to the AI provider. Say so before the first command that prints statement data.

## Agent Protocol & Zero-Secret Rules

1. **Always pass `--json`** (or set `BANK_FILE_OUTPUT=json`).
   - Every command and error returns a `schemaVersion=1` JSON envelope (`ok`, `command`, `data` or `error.{code,message,retryable,hint}`).
   - `--json` disables accidental TTY hangs so unhandled encrypted files fail fast with `PASSWORD_REQUIRED` (exit `4`).
2. **Preferred password flow (Agent NEVER sees the password)**:
   - First check whether a password is saved (never returns the password):
     ```zsh
     bank-file keychain list --json
     ```
   - If `data.configured` is true → pass `--password-keychain`. One saved password, named `생년월일(6자리)`, covers both KakaoBank and TossBank. There is nothing to choose.
   - On `WRONG_PASSWORD`, use `--password-gui`.
   - If not configured (or password differs) → pass `--password-gui`:
     - Pops up a native macOS `NSSecureTextField` dialog directly on the user's screen (with an optional "Save to Keychain" checkbox).
     - The user types the password directly into macOS; the agent never sees it.
   - To set up Keychain directly without chat exposure:
     ```zsh
     bank-file keychain set --password-gui --json
     ```
   - The user can also add, view, change, and delete the saved password in the BankFile app: File menu → "저장된 비밀번호..." (⇧⌘K). Viewing needs Touch ID or the Mac password.
   - Delete it only when the user asks: `bank-file keychain delete --json`. It cannot be undone.
   - The dialog appears on the Mac's own screen. If the user is remote, ask them to save the password to Keychain at the Mac first.
   - Never ask for the password, a birth date, or any hint about it in chat, and never guess it.
3. **Password file or environment variable** (when the user chooses one):
   - `--password-file <path>`, `--password-env <VAR>`. Use it as asked; do not refuse or insist on another method.
   - For a file, mention once that plaintext can be read by agents and kept in backups, and suggest `chmod 600` and deleting it afterwards. Then continue.
   - Pass only the path. Never open, print, copy, or create the password file yourself.
   - A permission notice on stderr is a warning, not a failure. Relay it and continue.
   - Plaintext `--password` / `-p` is intentionally rejected (`INSECURE_PASSWORD_ARG`).
   - There is intentionally no `keychain get` command (`SECRET_EXPORT_FORBIDDEN`). Do not read the entry with `security` or other tools either.
4. **Never dump full raw statements into context unnecessarily**:
   - Prefer `inspect --json` → `summary --redact --json` (zero raw rows) → `query --json --limit 50 --redact` or `convert -o <path> --json` (writes `0600` files, returns metadata only on stdout).
   - Pass `--redact` to every `summary` and `query`. Omit it only when the user asks for the unmasked values.
   - `--redact` still leaves amounts, dates, and card merchants readable.
   - Use `convert` with `-o` or `--out-dir`. Without them the whole statement is printed into the conversation.
5. **Never log, echo, commit, or store passwords or raw transaction data** in agent memory, artifacts, or repositories.

## Step 1: Discover & Check Environment

```zsh
bank-file doctor --json
bank-file describe --json
```

If `bank-file` is missing, stop. The plugin does not include it. Ask the user to install the signed and notarized release (Apple Silicon, macOS 26+) by following the install steps in the plugin README, then continue when they say it is done:

- Steps: https://github.com/zeta4lab/bank-file/blob/main/plugins/bank-file/README.md#install
- Release: https://github.com/zeta4lab/bank-file/releases/latest

Do not download, build, or install it yourself.

Check `data.version` in the `describe --json` output. If it is below `0.3.1`, stop and ask the user to update first with the same steps: `--redact` in older versions can leave personal names unmasked.

## Step 2: Inspect Without Password

```zsh
bank-file inspect "<input.xlsx>" --json
```

## Step 3: Choose the Operation

### A. Compact Summary (Zero Raw Rows)

```zsh
# Using Keychain
bank-file summary "<input.xlsx>" --password-keychain --redact --json

# Or native macOS secure password dialog
bank-file summary "<input.xlsx>" --password-gui --redact --json
```

### B. Filtered, Paginated Query (Low-Context Inspection)

Defaults to `--limit 50` with `totalMatched` and `hasMore`. `--redact` masks account digits and transfer names and hides memos:

```zsh
bank-file query "<input.xlsx>" --password-keychain \
  --from 2026-08-01 --to 2026-08-31 \
  --direction expense --min-amount 10000 \
  --sort amount --desc --limit 20 --redact \
  --json
```

### C. Convert to JSON / CSV / YAML / Markdown

Single file (format inferred from extension, `0600` permissions, no-clobber unless `--force`):

```zsh
bank-file convert "<input.xlsx>" --password-gui -o "<output.json>" --json
```

All 4 formats (`json`, `csv`, `yaml`, `md`) in one decryption pass:

```zsh
bank-file convert "<input.xlsx>" --password-keychain \
  --all-formats --out-dir "<out_dir>" \
  --json
```

Validate without writing files (`--dry-run`), or inspect arbitrary sheets (`--raw`):

```zsh
bank-file convert "<input.xlsx>" --password-keychain --all-formats --out-dir "<out_dir>" --dry-run --json
```

### D. Open Full macOS Table Viewer (`BankFile.app`)

```zsh
bank-file open "<input.xlsx>" --json
```

## Step 4: Exit Codes & Recovery

| Exit | Error Code | Retryable | Agent Action |
|---|---|---|---|
| `0` | — | — | Success (`ok: true`) |
| `1` | `KEYCHAIN_ERROR` | No | macOS Keychain refused the operation; the statement file is fine. Ask the user to manage the entry in BankFile.app (저장된 비밀번호) |
| `2` | `INVALID_ARGUMENTS` / `INSECURE_PASSWORD_ARG` / `NON_INTERACTIVE_CONFLICT` / `SECRET_EXPORT_FORBIDDEN` | No | Fix flags (check `describe --json`) |
| `2` | `REDACTION_UNAVAILABLE` | No | Raw sheets cannot be masked. Ask the user before exporting without `--redact` |
| `3` | `WRONG_PASSWORD` | Yes | Retry with `--password-gui` so the user can re-enter it |
| `4` | `PASSWORD_REQUIRED` / `KEYCHAIN_ITEM_NOT_FOUND` / `PASSWORD_CANCELLED` | Yes | Use `--password-gui` or `keychain set --password-gui` |
| `5` | `LEGACY_XLS` / `UNSUPPORTED_ENCRYPTION` | No | Ask user for `.xlsx` export |
| `6` | `HEADER_NOT_FOUND` | Yes | Retry with `--raw` |
| `7` | `FILE_EXISTS` | Yes | Confirm overwrite and pass `--force`, or pick new path |
| `8` | `FILE_NOT_FOUND` | No | Verify input file path |
