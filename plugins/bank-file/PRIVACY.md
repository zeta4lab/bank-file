# Privacy

Last updated: 2026-12-20

This notice covers the BankFile app, the `bank-file` CLI, and the BankFile agent plugin, made by Zeta4Lab.

## What Zeta4Lab collects

Nothing. The app, CLI, and plugin have no accounts, analytics, or telemetry, and they make no network requests.

## What stays on your Mac

- **Statements** are opened and decrypted on your Mac.
- **The password** is used only to open the file. It is saved only if you choose to, in your macOS Keychain under `net.zeta4.bank-file`, on that Mac only. You can delete it in the app or with `bank-file keychain delete`.
- **Converted files** are saved only where you choose, readable only by your macOS account. They are not encrypted, so delete them when you no longer need them.
- **Copied data** goes to the macOS clipboard when you use Copy in the app.

## What your AI provider receives

When you use the plugin, the agent runs the CLI and reads what it prints. That output, which can include transactions, becomes part of your conversation and is sent to the AI provider you use, such as Anthropic or OpenAI. Their privacy terms apply to it.

The skill asks for masked output by default. Masking is partial:

- **Masked:** account numbers except the last four digits, the middle of the account holder's, transfer, and counterparty names, and memos.
- **Still readable:** amounts, balances, dates, transaction types, card merchants, known bank names in the counterparty column, and the file name.

Versions 0.3.0 and earlier do not mask the counterparty column.

Output is not masked if you ask for the original values. The password is not printed. If you choose to keep it in a plain text file or an environment variable, an agent could read it there.

The app on its own sends nothing to an AI provider.

## Contact

Ask questions in [GitHub Issues](https://github.com/zeta4lab/bank-file/issues). Issues are public, so do not include personal or bank data.

---

## 개인정보 안내 (요약)

- Zeta4Lab은 어떤 정보도 수집하지 않습니다. 앱, CLI, 플러그인은 네트워크에 접속하지 않습니다.
- 거래내역은 Mac에서만 복호화합니다. 비밀번호는 직접 선택한 경우에만 그 Mac의 Keychain에 저장합니다.
- 플러그인을 쓰면 명령 출력이 대화에 포함되어 사용 중인 AI 서비스로 전송됩니다. 기본으로 예금주·이체 상대·거래 상대방(거래기관·상대방 열) 이름의 가운데 글자, 계좌번호(끝 4자리 제외), 메모를 가리지만 금액, 잔액, 날짜, 거래 유형, 카드 가맹점, 거래 상대방 열의 알려진 은행 이름, 파일 이름은 남습니다. 0.3.0 이하 버전은 거래 상대방 열을 가리지 않습니다.
- 변환한 파일은 암호화되지 않으니 다 쓰면 지우세요.
