# BankFile

BankFile lets an agent read password-protected KakaoBank and TossBank transaction statements (`.xlsx`) on your Mac. It can summarize a statement, search its transactions, and convert it to JSON, CSV, YAML, or Markdown. Your password is typed into a macOS window or read from the macOS Keychain, so the agent never sees it.

카카오뱅크와 토스뱅크의 암호화된 거래내역을 Mac에서 열어 요약, 검색, 변환하는 플러그인입니다. 비밀번호는 macOS 입력창이나 Keychain으로만 받으며 에이전트에게 보이지 않습니다.

## Requirements

- An Apple Silicon Mac with macOS 26 or later
- An agent session that runs on that Mac. Cloud and remote Linux sessions are not supported.
- The BankFile app and `bank-file` CLI. The plugin does not include them.

## Install

1. Download the zip and `SHA256SUMS.txt` from the [latest release](https://github.com/zeta4lab/bank-file/releases/latest) into an empty folder. Releases from v0.3.0 are signed with an Apple Developer ID and notarized.
2. If an older version is installed, delete `/Applications/BankFile.app`.
3. Run these commands in that folder:

   ```zsh
   shasum -a 256 -c SHA256SUMS.txt
   ditto -x -k bank-file-v*-macos-arm64.zip .
   mv BankFile.app /Applications/
   mkdir -p ~/.local/bin
   ln -sf /Applications/BankFile.app/Contents/MacOS/bank-file-cli ~/.local/bin/bank-file
   ```

4. Add the plugin. In Claude Code:

   ```zsh
   claude plugin marketplace add zeta4lab/bank-file
   claude plugin install bank-file@bank-file
   ```

Check the setup with `bank-file doctor`. If the command is not found, add `~/.local/bin` to your `PATH`.

## Examples

- "Summarize my spending by month from `~/Downloads/kakaobank.xlsx`."
- "Show the 20 largest expenses in August 2026 from this TossBank statement, with names masked."
- "Convert this KakaoBank statement to CSV and Markdown in `~/Documents/bank`."

On the first use, macOS asks for the statement password in its own window. You can save it to the Keychain there.

## What it runs and where data goes

- The plugin is a single skill. It has no hooks, MCP servers, or background processes.
- The skill runs the `bank-file` command on your Mac. The command decrypts files locally and makes no network requests.
- Anything the command prints becomes part of your conversation and is sent to your AI provider. The skill asks for masked output by default, but masking is partial: amounts, balances, dates, and card merchants stay readable.
- Converted files are written only where you choose, readable only by your macOS account.

The plugin only reads statements. It cannot connect to a bank or move money. Check important figures against the original statement.

See [PRIVACY.md](./PRIVACY.md) for details.

## Troubleshooting

| Problem | What to do |
|---|---|
| `bank-file` is not found | Finish the install steps above and check your `PATH` |
| Wrong password | Enter it again in the macOS window. The bank sets the password format |
| macOS asks to allow Keychain access | Choose "Always Allow" to keep using the saved password |
| `.xls` file is rejected | Export the statement again as `.xlsx` |

## Support

Report problems and security concerns in [GitHub Issues](https://github.com/zeta4lab/bank-file/issues). Issues are public, so never attach a real statement, password, or account number.

Made by [Zeta4Lab](https://zeta4.net). Licensed under Apache-2.0.
