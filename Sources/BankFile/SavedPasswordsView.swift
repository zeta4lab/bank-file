import AppKit
import BankFileCore
import SwiftUI

/// Opens the "저장된 비밀번호" window from a menu, toolbar, or any other view.
struct OpenSavedPasswordsButton: View {
    static let windowID = "saved-passwords"

    var title = "저장된 비밀번호"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: Self.windowID)
        } label: {
            Label(title, systemImage: "key")
        }
        .help("Keychain에 저장한 파일 비밀번호 보기·추가·변경·삭제")
    }
}

struct SavedPasswordsView: View {
    typealias Entry = SavedPasswordsModel.Entry

    let model: SavedPasswordsModel

    @State private var editing: Entry?
    @State private var pendingDelete: Entry?

    var body: some View {
        VStack(spacing: 0) {
            List(model.entries) { entry in
                row(entry)
            }

            if let error = model.errorMessage {
                HStack(alignment: .firstTextBaseline) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Spacer()
                    Button("닫기") { model.errorMessage = nil }
                        .buttonStyle(.borderless)
                }
                .font(.caption)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }

            Divider()
            Text("이 Mac의 Keychain에 저장되며 앱과 CLI가 함께 씁니다. 비밀번호를 보려면 본인 확인이 필요하고, CLI로는 출력되지 않습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .frame(minWidth: 480, minHeight: 280)
        .onAppear { model.reload() }
        .onDisappear { model.hide() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .sheet(item: $editing) { entry in
            SavedPasswordEditor(model: model, entry: entry)
        }
        .confirmationDialog(
            "‘\(pendingDelete?.id ?? "")’ 비밀번호를 삭제할까요?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { entry in
            Button("삭제", role: .destructive) { model.delete(profile: entry.id) }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("Keychain에서 지워지며 되돌릴 수 없습니다. 거래내역 파일은 그대로 있습니다.")
        }
    }

    private func row(_ entry: Entry) -> some View {
        let shown = model.revealed?.profile == entry.id ? model.revealed?.password : nil
        return HStack(spacing: 10) {
            Image(systemName: entry.isSaved ? "key.fill" : "key")
                .foregroundStyle(entry.isSaved ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.id).font(.body.weight(.medium))
                    if entry.isLegacy {
                        Text("이전 버전에서 저장").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if entry.isSaved {
                    Text(shown ?? "••••••••")
                        .font(.callout.monospaced())
                        .foregroundStyle(shown == nil ? .secondary : .primary)
                        .accessibilityLabel(shown ?? "비밀번호 숨김")
                } else {
                    Text("저장 안 됨").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if entry.isSaved {
                Button(shown == nil ? "보기" : "숨기기") {
                    if shown == nil {
                        Task { await model.reveal(profile: entry.id) }
                    } else {
                        model.hide()
                    }
                }
                .help(shown == nil ? "Touch ID 또는 Mac 암호로 확인한 뒤 20초 동안 보여 줍니다" : "비밀번호 숨기기")
                if !entry.isLegacy {
                    Button("변경...") { editing = entry }
                }
                Button("삭제...", role: .destructive) { pendingDelete = entry }
            } else {
                Button("추가...") { editing = entry }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct SavedPasswordEditor: View {
    let model: SavedPasswordsModel
    let entry: SavedPasswordsModel.Entry

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmReplace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(entry.isSaved ? "파일 비밀번호 변경" : "파일 비밀번호 추가")
                .font(.headline)

            SecureField("거래내역 파일을 여는 비밀번호 (생년월일 6자리)", text: $password)
                .textFieldStyle(.roundedBorder)

            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("저장") { save(replacing: entry.isSaved) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { model.errorMessage = nil }
        .onDisappear { password = "" }
        .alert("기존 비밀번호를 바꿀까요?", isPresented: $confirmReplace) {
            Button("바꾸기", role: .destructive) { save(replacing: true) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("그사이 저장된 비밀번호가 있습니다.")
        }
    }

    private func save(replacing: Bool) {
        switch model.save(password: password, replacing: replacing) {
        case .saved: dismiss()
        case .alreadyExists: confirmReplace = true
        case .failed: break
        }
    }
}
