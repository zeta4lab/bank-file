import BankFileCore
import SwiftUI

struct PasswordSheet: View {
    let inspection: FileInspection?
    let errorMessage: String?
    let hasSavedPassword: Bool
    let savingReplaces: Bool
    let onSubmit: (String, Bool) -> Void
    let onUseKeychain: () -> Void
    let onCancel: () -> Void

    @State private var password = ""
    @State private var saveToKeychain = false
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "lock.doc.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("암호화된 엑셀 파일 열기")
                        .font(.headline)
                    if let info = inspection {
                        Text(info.fileName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if let enc = inspection?.encryption {
                HStack(spacing: 8) {
                    Label(enc.scheme.rawValue.uppercased(), systemImage: "shield.lefthalf.filled")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                    if let cipher = enc.cipherAlgorithm, let bits = enc.keyBits {
                        Text("\(cipher)-\(bits)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let hash = enc.hashAlgorithm {
                        Text(hash)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("파일 비밀번호")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SecureField("비밀번호 입력 (메모리에서만 복호화)", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFieldFocused)
                    .onSubmit(submit)

                Toggle("macOS Keychain에 저장 (CLI에서도 사용)", isOn: $saveToKeychain)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                if saveToKeychain, savingReplaces {
                    Label("저장하면 기존에 저장된 비밀번호가 바뀝니다.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if let errorMessage, !errorMessage.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                if hasSavedPassword {
                    Button {
                        password = ""
                        onUseKeychain()
                    } label: {
                        Label("저장된 비밀번호로 열기", systemImage: "key.fill")
                    }
                }
                Spacer()
                Button("취소") {
                    password = ""
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("복호화하여 열기") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            isFieldFocused = true
        }
        .onDisappear {
            password = ""
        }
    }

    private func submit() {
        let value = password
        guard !value.isEmpty else { return }
        let save = saveToKeychain
        password = ""
        onSubmit(value, save)
    }
}
