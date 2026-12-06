import SwiftUI

/// Claude against local models, one column per period: each cell reads "Claude : local".
struct SplitGridView: View {
    let columns: [(title: String, split: UsageSplit)]
    let reference: String

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow {
                Text("Claude : local").gridColumnAlignment(.leading)
                ForEach(columns.indices, id: \.self) { Text(columns[$0].title) }
            }
            .foregroundStyle(.secondary)
            row("Turns", \.turns)
            row("Output", \.output)
            row("All but cache reads", \.withoutCacheReads)
            row("Cache reads", \.cacheReads)
            GridRow {
                Text("Local as if \(UsageSplit.referenceName(reference))")
                ForEach(columns.indices, id: \.self) {
                    Text("~" + Formatters.formatCost(columns[$0].split.asIfCost))
                }
            }
            .foregroundStyle(.secondary)
            .help("An estimate from tokenbank's dated price table, never added to spend")
        }
        .font(.caption.monospacedDigit())
    }

    private func row(_ label: String, _ field: KeyPath<UsageSplit.Side, Int>) -> some View {
        GridRow {
            Text(label)
            ForEach(columns.indices, id: \.self) {
                let split = columns[$0].split
                Text(Formatters.formatTokenCount(split.claude[keyPath: field])
                     + " : " + Formatters.formatTokenCount(split.local[keyPath: field]))
            }
        }
    }
}
