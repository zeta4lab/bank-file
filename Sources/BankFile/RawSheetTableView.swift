import BankFileCore
import SwiftUI

struct RawSheetTableView: View {
    @Bindable var vm: BankFileViewModel

    var body: some View {
        guard let doc = vm.document, !doc.rawSheets.isEmpty else {
            return AnyView(ContentUnavailableView("시트 없음", systemImage: "doc.text"))
        }

        let safeIndex = max(0, min(vm.selectedSheetIndex, doc.rawSheets.count - 1))
        let sheet = doc.rawSheets[safeIndex]
        let maxCols = sheet.rows.map(\.count).max() ?? 0

        return AnyView(
            VStack(spacing: 0) {
                HStack {
                    if doc.rawSheets.count > 1 {
                        Picker("시트", selection: $vm.selectedSheetIndex) {
                            ForEach(Array(doc.rawSheets.enumerated()), id: \.offset) { idx, s in
                                Text(s.name).tag(idx)
                            }
                        }
                        .frame(maxWidth: 260)
                    } else {
                        Label(sheet.name, systemImage: "tablecells")
                            .font(.subheadline.weight(.medium))
                    }
                    Spacer()
                    Text("\(sheet.rows.count)행 × \(maxCols)열")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)

                Divider()

                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Column letter header row
                        HStack(spacing: 0) {
                            Text("#")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .trailing)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                            ForEach(0..<maxCols, id: \.self) { col in
                                Text(columnLetter(col))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 140, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .overlay(alignment: .leading) { Divider() }
                            }
                        }
                        .background(.quaternary.opacity(0.4))
                        Divider()

                        ForEach(Array(sheet.rows.enumerated()), id: \.offset) { rowIdx, row in
                            HStack(spacing: 0) {
                                Text("\(rowIdx + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 48, alignment: .trailing)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 5)
                                ForEach(0..<maxCols, id: \.self) { col in
                                    let val = col < row.count ? row[col] : ""
                                    Text(val)
                                        .font(.system(.callout, design: .default))
                                        .lineLimit(1)
                                        .help(val)
                                        .frame(width: 140, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .overlay(alignment: .leading) { Divider() }
                                }
                            }
                            .background(rowIdx % 2 == 1 ? Color.primary.opacity(0.025) : Color.clear)
                            Divider()
                        }
                    }
                }
            }
        )
    }

    private func columnLetter(_ index: Int) -> String {
        var n = index + 1
        var result = ""
        while n > 0 {
            let rem = (n - 1) % 26
            result = String(UnicodeScalar(65 + rem)!) + result
            n = (n - 1) / 26
        }
        return result
    }
}
