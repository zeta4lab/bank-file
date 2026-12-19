import BankFileCore
import SwiftUI

struct ExportPreviewView: View {
    @Bindable var vm: BankFileViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("형식", selection: $vm.previewFormat) {
                    ForEach(ExportFormat.allCases, id: \.self) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)

                Picker("모드", selection: $vm.previewMode) {
                    ForEach(ParseMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 165)

                Toggle("줄바꿈", isOn: $vm.previewWrapLines)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                if vm.previewFormat == .csv {
                    Toggle("UTF-8 BOM", isOn: $vm.csvIncludeBOM)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }

                Spacer()

                Text(vm.previewStatsText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button {
                    vm.copyToClipboard(format: vm.previewFormat)
                } label: {
                    Label("전체 복사", systemImage: "doc.on.doc")
                }

                Button {
                    vm.exportToFile(format: vm.previewFormat, mode: vm.previewMode)
                } label: {
                    Label("\(vm.previewFormat.displayName) 저장...", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)

            if vm.isPreviewTruncated {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("빠른 미리보기를 위해 상위 \(BankFileViewModel.previewRowLimit)건만 표시 중입니다 (전체 \(vm.previewTotalRowCount)건). 복사·저장은 항상 전체 데이터를 내보냅니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("전체 \(vm.previewTotalRowCount)건 미리보기") {
                        vm.previewShowAllRows = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(.orange.opacity(0.08))
            } else if vm.previewShowAllRows && vm.previewTotalRowCount > BankFileViewModel.previewRowLimit {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("전체 \(vm.previewTotalRowCount)건 표시 중 (⌘F로 미리보기 내 검색 가능)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("상위 \(BankFileViewModel.previewRowLimit)건만 보기") {
                        vm.previewShowAllRows = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.35))
            }

            Divider()

            CodePreviewTextView(
                text: vm.previewText,
                wrapLines: vm.previewWrapLines
            )
        }
    }
}
