import SwiftUI
import SwiftData

struct DayDetailView: View {
    let usage: DailyUsage

    /// Session and hourly breakdowns are aggregated during ingest and read straight off the day
    /// row. The previous version re-parsed every `.jsonl` under `~/.claude` on each day selection —
    /// two full-corpus scans per click — and still rendered nothing for days whose transcripts had
    /// since been cleaned up, contradicting the totals shown directly above them.
    private var sessions: [SessionDisplayData] {
        usage.sessions.map { SessionDisplayData(from: $0) }
    }

    private var hourlyData: [HourlyUsage] {
        usage.hourlyBreakdowns.sorted { $0.hour < $1.hour }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                DailySummaryCard(usage: usage)
                ModelBreakdownChart(breakdowns: usage.modelBreakdowns)
                TokenCategoryChart(usage: usage)
                SessionBreakdownView(sessions: sessions)
                HourlyBreakdownChart(hourlyData: hourlyData)
            }
            .padding()
        }
    }
}
