import SwiftUI

struct DailySummaryCard: View {
    let usage: DailyUsage
    @AppStorage(AppConstants.asIfModelKey) private var reference = AppConstants.defaultAsIfModel

    private var split: UsageSplit { UsageSplit(days: [usage], reference: reference) }

    /// Where the as-if price comes from and how old it is: a pricing page may have changed since.
    private var pricesRead: String {
        guard let row = HostedPrices.bundled.row(reference, day: usage.date) else { return "" }
        return "\(row.provider) price, read \(row.readOn), from tokenbank's table"
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(Formatters.formatDateString(usage.date))
                    .font(.title2.weight(.medium))
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Formatters.formatCost(usage.totalCost))
                        .font(.system(size: 32, weight: .semibold, design: .rounded))
                    // Side by side with spend, never added to it.
                    if split.local.hasWork {
                        Text("Local as if \(UsageSplit.referenceName(reference)): \(split.asIfLabel)"
                             + (split.asIfMissing ? "" : ", an estimate"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(pricesRead)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 24) {
                metricItem(title: "Total Tokens", value: Formatters.formatTokenCount(usage.totalTokens))
                metricItem(title: "Input", value: Formatters.formatTokenCount(usage.inputTokens))
                metricItem(title: "Output", value: Formatters.formatTokenCount(usage.outputTokens))
                metricItem(title: "Cache Create", value: Formatters.formatTokenCount(usage.cacheCreationTokens))
                metricItem(title: "Cache Read", value: Formatters.formatTokenCount(usage.cacheReadTokens))
            }

            SplitGridView(columns: [("This day", split)], reference: reference)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func metricItem(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title3.weight(.medium).monospacedDigit())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
