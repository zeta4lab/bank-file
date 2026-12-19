import AppKit
import BankFileCore
import SwiftUI

struct AccountMetadataBar: View {
    let document: BankDocument
    @State private var showAllFields = false
    @State private var copiedAccount = false

    var body: some View {
        let acc = document.account

        HStack(spacing: 12) {
            Label(acc.bankName, systemImage: "building.columns.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.tint.opacity(0.14), in: Capsule())

            if let holder = acc.holderName {
                metaPill(icon: "person.fill", label: "예금주", value: holder)
            }

            if let num = acc.accountNumber {
                HStack(spacing: 5) {
                    metaPill(icon: "number.square.fill", label: "계좌번호", value: num, monospaced: true)
                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(num, forType: .string)
                        copiedAccount = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedAccount = false
                        }
                    } label: {
                        Image(systemName: copiedAccount ? "checkmark" : "doc.on.doc")
                            .font(.caption2)
                            .foregroundStyle(copiedAccount ? .green : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("계좌번호 복사")
                }
            }

            if let name = acc.accountName {
                metaPill(icon: "tray.full.fill", label: "계좌명", value: name)
            }

            if let period = acc.queryPeriod {
                metaPill(icon: "calendar", label: "조회기간", value: period, monospaced: true)
            }

            if let bal = acc.currentBalance {
                metaPill(icon: "wonsign.circle.fill", label: "잔액", value: bal, monospaced: true)
            }

            Spacer(minLength: 8)

            if !acc.fields.isEmpty {
                Button {
                    showAllFields.toggle()
                } label: {
                    Label("계좌 메타 (\(acc.fields.count))", systemImage: "info.circle")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showAllFields, arrowEdge: .bottom) {
                    allFieldsPopover(account: acc)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.windowBackground)
    }

    private func metaPill(
        icon: String,
        label: String,
        value: String,
        monospaced: Bool = false
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(monospaced ? .caption.monospacedDigit().weight(.medium) : .caption.weight(.medium))
                .lineLimit(1)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
    }

    private func allFieldsPopover(account: AccountMetadata) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(account.statementTitle ?? "\(account.bankName) 계좌 정보")
                    .font(.headline)
                Spacer()
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(account.fields) { field in
                    GridRow {
                        Text(field.key)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(field.value)
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 320, maxWidth: 480)
    }
}
