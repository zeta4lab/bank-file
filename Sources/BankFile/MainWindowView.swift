import BankFileCore
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @Bindable var vm: BankFileViewModel
    @State private var isDropTargeted = false

    var body: some View {
        Group {
            if vm.document != nil {
                workspaceContent
            } else {
                emptyDropZone
            }
        }
        .frame(minWidth: 920, minHeight: 580)
        .navigationTitle(vm.document?.fileName ?? AppMetadata.appName)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    vm.pickAndOpenFile()
                } label: {
                    Label("파일 열기", systemImage: "folder")
                }
                .help("암호화 또는 일반 .xlsx 파일 열기 (⌘O)")
            }

            ToolbarItem(placement: .navigation) {
                OpenSavedPasswordsButton()
            }

            if vm.document != nil {
                ToolbarItem(placement: .principal) {
                    Picker("보기", selection: $vm.selectedTab) {
                        ForEach(WorkspaceTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 300)
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        ForEach(ExportFormat.allCases, id: \.self) { fmt in
                            Button {
                                vm.exportToFile(format: fmt)
                            } label: {
                                Label("\(fmt.displayName) (.\(fmt.fileExtension))", systemImage: "square.and.arrow.down")
                            }
                        }
                    } label: {
                        Label("내보내기", systemImage: "square.and.arrow.up")
                    }
                    .help("JSON, CSV, YAML, Markdown으로 내보내기")

                    Button {
                        vm.closeDocument()
                    } label: {
                        Label("닫기", systemImage: "lock.fill")
                    }
                    .help("열린 문서를 닫고 메모리에서 비우기")
                }
            }
        }
        .searchable(
            text: $vm.searchText,
            placement: .toolbar,
            prompt: "내용, 메모, 계좌번호, 금액 검색"
        )
        .safeAreaInset(edge: .bottom) {
            statusBar
        }
        .sheet(isPresented: $vm.showPasswordSheet) {
            PasswordSheet(
                inspection: vm.pendingInspection,
                errorMessage: vm.passwordError,
                hasSavedPassword: SavedPassword.current(in: vm.savedPasswordIDs) != nil,
                savingReplaces: vm.savedPasswordIDs.contains(SavedPassword.id),
                onSubmit: { pw, save in vm.submitPassword(pw, saveToKeychain: save) },
                onUseKeychain: { vm.unlockWithKeychain() },
                onCancel: { vm.cancelPasswordPrompt() }
            )
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 4]))
                    .background(Color.accentColor.opacity(0.06))
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var workspaceContent: some View {
        VStack(spacing: 0) {
            if let doc = vm.document {
                AccountMetadataBar(document: doc)
                Divider()
            }
            switch vm.selectedTab {
            case .transactions:
                TransactionTableView(vm: vm)
            case .rawSheet:
                RawSheetTableView(vm: vm)
            case .exportPreview:
                ExportPreviewView(vm: vm)
            }
        }
    }

    private var emptyDropZone: some View {
        VStack(spacing: 18) {
            Image(systemName: "tablecells.badge.ellipsis")
                .font(.system(size: 56))
                .foregroundStyle(.tint)

            Text("카카오뱅크 · 토스뱅크 거래내역 뷰어 & 변환기")
                .font(.title2.weight(.semibold))

            Text("암호화된 .xlsx 파일을 여기에 끌어다 놓거나 [파일 열기]를 누르세요.\n복호화는 이 Mac 메모리에서만 수행되며 JSON · CSV · YAML · Markdown으로 저장할 수 있습니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)

            HStack(spacing: 12) {
                Button {
                    vm.pickAndOpenFile()
                } label: {
                    Label("XLSX 파일 열기...", systemImage: "doc.badge.plus")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                OpenSavedPasswordsButton()
                    .controlSize(.large)
            }

            HStack(spacing: 8) {
                ForEach(ExportFormat.allCases, id: \.self) { fmt in
                    Text(fmt.displayName)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.quaternary, in: Capsule())
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    @ViewBuilder
    private var statusBar: some View {
        if let err = vm.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                Spacer()
                Button("닫기") { vm.errorMessage = nil }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        } else if let msg = vm.statusMessage {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let doc = vm.document, doc.encryption.isEncrypted {
                    Label("메모리 복호화 (\(doc.encryption.scheme.rawValue.uppercased()))", systemImage: "lock.open")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let resolvedURL: URL?
            if let data = item as? Data {
                resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                resolvedURL = url
            } else {
                resolvedURL = nil
            }
            if let url = resolvedURL {
                Task { @MainActor in
                    vm.openFile(url: url)
                }
            }
        }
        return true
    }
}
