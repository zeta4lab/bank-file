# bank-file

카카오뱅크·토스뱅크의 암호화된 거래내역 `.xlsx` 파일을 macOS 로컬 메모리에서 복호화해 **표 형식 창 GUI(`BankFile.app`)** 로 보고, **에이전트 친화형 Swift CLI(`bank-file`)** 로 조회·요약·변환(`json`, `csv`, `yaml`, `md`)하는 도구 및 플러그인입니다.

외부 Swift 패키지 의존성 없이 macOS 내장 프레임워크(`CommonCrypto`, `Security`, `zlib`, `Foundation`, `AppKit`, `SwiftUI`)만으로 동작합니다.

## 주요 기능

- **MS-OFFCRYPTO 암호화 해제 (순수 Swift)**
  - **카카오뱅크**: Agile Encryption (v4.4, AES-CBC + SHA-1/256/384/512)
  - **토스뱅크**: Standard Encryption (v2.2/3.2/4.2, AES-ECB + SHA-1)
  - 평문 `.xlsx` 자동 통과, 구형 BIFF `.xls` 명확한 오류 코드(`LEGACY_XLS`) 반환
- **에이전트 비노출 비밀번호 입력 (macOS 네이티브)**
  - **`--password-gui`**: CLI가 macOS 네이티브 보안 비밀번호 창(`NSSecureTextField`)을 띄워 사용자가 직접 입력 → 채팅·에이전트·로그에 비밀번호가 전혀 남지 않음 (오입력 시 최대 3회 재시도, "Keychain에 저장" 체크박스 제공)
  - **`--password-keychain` & `bank-file keychain <list|set|delete>`**: macOS Keychain에 한 번 저장해 두고 재사용. 카카오뱅크와 토스뱅크가 같은 비밀번호를 쓰므로 항목은 하나이며, 키체인 접근 앱에는 `BankFile 생년월일(6자리)`로 보임 (보안상 `keychain get` 출력 명령은 의도적으로 차단)
  - 그 외 `--password-stdin`, `--password-fd <n>`, `--password-env <VAR>`, `--password-file <path>`, 대화형 TTY 숨김 입력 지원 (평문 `--password` 인자는 차단)
  - **평문 파일 주의**: `--password-file`은 편하지만 에이전트가 파일을 열면 비밀번호가 보이고, 백업에도 남을 수 있습니다. `chmod 600`으로 제한하고 다 쓰면 지우세요. 다른 사용자가 접근할 수 있는 파일이면 경고만 표시하고 계속 진행합니다.
- **에이전트 친화형 CLI 계약 (`ec2bar` 패턴 계승)**
  - 전역 `--json` (또는 `BANK_FILE_OUTPUT=json`): 모든 성공·오류를 `schemaVersion=1` JSON 봉투(`ok`, `command`, `data` / `error.{code,message,retryable,hint}`)로 통일
  - 자기 기술(`describe --json`), 환경 점검(`doctor --json`), 암호화 메타데이터 확인(`inspect --json`)
  - 컨텍스트 절약 명령: 원본 행 비노출 집계(`summary`), 필터·정렬·페이지네이션·마스킹 조회(`query --limit 50 --redact`)
  - 안전한 변환(`convert`): 단일/4종 일괄 변환(`--all-formats --out-dir`), `--dry-run`, 덮어쓰기 방지(`--force`), `0600` 원자적 저장, 파일 저장 + `--json` 시 메타데이터만 stdout 출력
- **macOS 데스크톱 창 GUI (`BankFile.app`)**
  - 메뉴바 상주형이 아닌 일반 데스크톱 창 앱 (드래그&드롭, `⌘O`, Finder "다음으로 열기")
  - **저장된 비밀번호 창** (`⇧⌘K`): 추가·변경·삭제, Touch ID나 Mac 암호로 확인한 뒤 20초 동안 보기
  - 네이티브 거래내역 `Table` (정렬·검색·입출금 필터·요약 바), 원본 시트 뷰어, `JSON / CSV / YAML / Markdown` 미리보기·복사·저장

## 설치

Apple Silicon Mac과 macOS 26 이상이 필요합니다. [최신 릴리스](https://github.com/zeta4lab/bank-file/releases/latest)에서 zip과 `SHA256SUMS.txt`를 빈 폴더에 받은 뒤, 그 폴더에서 실행하세요. v0.3.0부터 Apple Developer ID로 서명하고 공증했습니다.

```zsh
shasum -a 256 -c SHA256SUMS.txt
ditto -x -k bank-file-v*-macos-arm64.zip .
mv BankFile.app /Applications/
mkdir -p ~/.local/bin
ln -sf /Applications/BankFile.app/Contents/MacOS/bank-file-cli ~/.local/bin/bank-file
```

기존 버전이 있으면 `/Applications/BankFile.app`을 먼저 지우세요. `bank-file`을 찾지 못하면 `~/.local/bin`을 `PATH`에 추가하세요.

## 소스에서 빌드

macOS 26+ / Swift 6.2 이상이 필요합니다.

```zsh
# 앱(BankFile.app) + CLI(bank-file) 빌드 및 설치
# -> /Applications/BankFile.app
# -> ~/.local/bin/bank-file
./build.sh --install

# CLI만 단독 빌드/설치
./build.sh --cli-only --install
```

배포용은 Developer ID로 서명하고 공증합니다. 개인 키를 써야 하므로 SSH가 아닌 Mac의 터미널에서 실행하세요.

```zsh
# 처음 한 번: 공증용 로그인 정보를 Keychain에 저장
xcrun notarytool store-credentials zeta4lab-notary --team-id <팀 ID>

SIGN_IDENTITY="Developer ID Application" ./build.sh --notarize
```

## CLI 사용 예시

```zsh
# 0. 에이전트용 기능/스키마/종료코드 탐색 및 진단
bank-file describe --json
bank-file doctor --json

# 1. 비밀번호 없이 파일 암호화 메타데이터 확인
bank-file inspect statement.xlsx --json

# 2. (권장) macOS 네이티브 보안 입력창으로 비밀번호 입력 — 에이전트·채팅 비노출
bank-file convert statement.xlsx --password-gui -o statement.json --json

# 3. (권장) macOS Keychain에 한 번만 저장해 두고 재사용
bank-file keychain set --password-gui --json
bank-file keychain list      # 저장되어 있는지 조회 (비밀번호는 나오지 않음)
bank-file keychain delete    # 삭제 (되돌릴 수 없음)
bank-file summary statement.xlsx --password-keychain --json
bank-file convert statement.xlsx --password-keychain --all-formats --out-dir ./out --json

# 4. 필터·정렬·페이지네이션·마스킹 조회 (기본 50건 제한)
bank-file query statement.xlsx --password-keychain \
  --from 2026-08-01 --to 2026-08-31 --direction expense \
  --sort amount --desc --limit 20 --redact --json

# 5. macOS GUI 표 뷰어로 열기
bank-file open statement.xlsx --json
```

## 에이전트 플러그인 번들

macOS 26 이상의 Mac에서 실행하는 에이전트 세션에서만 동작합니다. 플러그인에는 CLI가 들어 있지 않으므로 먼저 [앱과 CLI를 설치](#설치)하세요.

```zsh
# Claude Code
claude plugin marketplace add zeta4lab/bank-file
claude plugin install bank-file@bank-file

# Codex
codex plugin marketplace add zeta4lab/bank-file
codex plugin add bank-file@bank-file

# Antigravity (저장소를 내려받은 폴더에서)
agy plugin install ./plugins/bank-file
```

복호화는 Mac에서 하지만, 에이전트가 읽은 명령 출력은 사용 중인 AI 서비스로 전송됩니다. `--redact`를 써도 금액, 날짜, 카드 가맹점은 남습니다. 자세한 내용은 [개인정보 안내](./plugins/bank-file/PRIVACY.md)를 보세요.

| 파일 | 용도 |
|---|---|
| `plugins/bank-file/skills/bank-file/SKILL.md` | 세 에이전트가 함께 쓰는 스킬 |
| `plugins/bank-file/README.md`, `plugins/bank-file/PRIVACY.md` | 플러그인 소개와 개인정보 안내 |
| `plugins/bank-file/plugin.json`, `.agents/plugins/marketplace.json` | Codex와 Antigravity용 매니페스트, Codex 마켓 |
| `plugins/bank-file/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` | Claude Code용 매니페스트와 마켓 |

## 테스트

실제 은행 파일이나 개인정보는 저장소에 포함하지 않으며, 테스트 시 메모리에서 합성 Agile/Standard 암호화 워크북을 생성해 검증합니다.

```zsh
swift test
```

PR과 `main` 푸시마다 GitHub Actions가 macOS 26 러너에서 테스트, 앱·CLI 릴리스 빌드, 번들 서명 확인을 실행합니다([ci.yml](./.github/workflows/ci.yml)).

## 만든 사람

**Kangyou Choi · [Zeta4Lab](https://zeta4.net)**

Zeta4Lab은 그래프 데이터베이스, 데이터 자동화, AI 에이전트를 만드는 독립 AI·데이터 제품 연구소입니다.

- [Zeta4G](https://zeta4.net): 그래프 데이터베이스
- [ec2bar](https://github.com/zeta4lab/ec2bar): AWS EC2 인스턴스를 관리하는 macOS 메뉴 막대 앱
- [Zeta4 Now](https://now.zeta4.net): 소식과 분석

## 라이선스

Apache License 2.0 ([LICENSE](./LICENSE))
