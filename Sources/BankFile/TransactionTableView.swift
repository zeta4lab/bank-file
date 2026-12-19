import BankFileCore
import SwiftUI

struct TransactionTableView: View {
    @Bindable var vm: BankFileViewModel
    @State private var selectedID: BankTransaction.ID?

    var body: some View {
        let rows = vm.filteredTransactions
        let summary = vm.filteredSummary

        VStack(spacing: 0) {
            summaryStrip(summary: summary)
            Divider()

            if rows.isEmpty {
                ContentUnavailableView(
                    "표시할 거래내역이 없습니다",
                    systemImage: "tablecells",
                    description: Text(vm.searchText.isEmpty ? "원본 시트 탭에서 전체 셀을 확인할 수 있습니다." : "검색어 또는 입출금 필터를 조정해 보세요.")
                )
            } else {
                Table(rows, selection: $selectedID, sortOrder: $vm.sortOrder) {
                    TableColumn("#", value: \.id) { tx in
                        Text("\(tx.id)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 36, ideal: 44, max: 60)

                    TableColumn("거래일시", value: \.date) { tx in
                        Text(tx.date)
                            .monospacedDigit()
                    }
                    .width(min: 135, ideal: 155, max: 180)

                    TableColumn("구분") { tx in
                        directionBadge(tx.direction)
                    }
                    .width(min: 52, ideal: 60, max: 72)

                    TableColumn("유형") { tx in
                        Text(tx.transactionType ?? "")
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 70, ideal: 95, max: 140)

                    TableColumn("거래금액", value: \.signedAmount) { tx in
                        Text(BankExporter.formatSignedAmount(tx.signedAmount))
                            .monospacedDigit()
                            .fontWeight(.medium)
                            .foregroundStyle(amountColor(tx.direction))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 95, ideal: 115, max: 145)

                    TableColumn("거래후잔액") { tx in
                        Text(tx.balance.map(BankExporter.formatNumber) ?? "")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 95, ideal: 115, max: 145)

                    TableColumn("내용 / 적요", value: \.merchant) { tx in
                        Text(tx.merchant)
                            .lineLimit(1)
                            .help(tx.merchant)
                    }
                    .width(min: 140, ideal: 220)

                    TableColumn("계좌번호") { tx in
                        Text(tx.account ?? "")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 90, ideal: 125, max: 170)

                    TableColumn("메모") { tx in
                        Text(tx.memo ?? "")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(tx.memo ?? "")
                    }
                    .width(min: 80, ideal: 140)
                }
            }
        }
    }

    @ViewBuilder
    private func summaryStrip(summary: BankSummary) -> some View {
        HStack(spacing: 16) {
            Picker("구분", selection: $vm.directionFilter) {
                ForEach(DirectionFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)

            Spacer()

            metricItem(title: "건수", value: "\(summary.totalCount)건", color: .primary)
            metricItem(title: "입금", value: "+\(BankExporter.formatNumber(summary.totalIncome))", color: .blue)
            metricItem(title: "출금", value: "-\(BankExporter.formatNumber(summary.totalExpense))", color: .red)
            metricItem(
                title: "순액",
                value: BankExporter.formatSignedAmount(summary.netAmount),
                color: summary.netAmount >= 0 ? .green : .orange
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func metricItem(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }

    private func directionBadge(_ dir: TransactionDirection) -> some View {
        Text(dir.displayName)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(amountColor(dir))
            .background(amountColor(dir).opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }

    private func amountColor(_ dir: TransactionDirection) -> Color {
        switch dir {
        case .income: return .blue
        case .expense: return .red
        case .unknown: return .secondary
        }
    }
}
