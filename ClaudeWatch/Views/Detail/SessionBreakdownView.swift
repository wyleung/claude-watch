import SwiftUI

/// Display data for one session row, projected from the stored `SessionUsage`.
struct SessionDisplayData: Identifiable {
    let id: String
    let displayName: String
    /// The folder under ~/.claude/projects, and the directory it stands for.
    let projectFolder: String?
    let projectPath: String?
    let totalTokens: Int
    let totalCost: Double
    let modelsUsed: [String]
    let split: UsageSplit
    /// The local part's tokens, by kind: sessions on a model without a price show these.
    let localInput: Int
    let localCacheWrite: Int
    let localCacheRead: Int
    let localOutput: Int

    init(from usage: SessionUsage, reference: String) {
        self.id = usage.sessionId
        self.displayName = usage.displayName
        self.projectFolder = usage.projectFolder
        self.projectPath = usage.projectPath
        self.totalTokens = usage.totalTokens
        self.totalCost = usage.totalCost
        self.modelsUsed = usage.modelsUsed
        self.split = UsageSplit(sessions: [usage], reference: reference)
        self.localInput = usage.localInputTokens
        self.localCacheWrite = usage.localCacheCreationTokens
        self.localCacheRead = usage.localCacheReadTokens
        self.localOutput = usage.localOutputTokens
    }
}

/// A day's sessions, grouped by the project folder Claude Code files them under. A session's
/// subagents carry its id, so they are counted in it.
struct SessionBreakdownView: View {
    let sessions: [SessionDisplayData]
    let reference: String

    private struct ProjectGroup: Identifiable {
        let id: String
        let title: String
        let sessions: [SessionDisplayData]
        var tokens: Int { sessions.reduce(0) { $0 + $1.totalTokens } }
    }

    /// Titled by the directory its biggest session ran in, which reads better than the folder name.
    private var groups: [ProjectGroup] {
        Dictionary(grouping: sessions) { $0.projectFolder ?? "" }
            .map { key, members in
                let sorted = members.sorted { $0.totalTokens > $1.totalTokens }
                let title = sorted.first?.projectPath ?? (key.isEmpty ? "Unknown project" : key)
                return ProjectGroup(id: key, title: title, sessions: sorted)
            }
            .sorted { $0.tokens > $1.tokens }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("By Project and Session")
                .font(.headline)

            if sessions.isEmpty {
                Text("No session data available.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(group.id)
                        ForEach(group.sessions) { session in
                            sessionRow(session)
                        }
                    }
                    Divider()
                }
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func sessionRow(_ session: SessionDisplayData) -> some View {
        let claude = session.split.claude, local = session.split.local
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(session.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer()
                // Real spend and the local estimate side by side, never summed.
                if local.turns > 0 {
                    Text("local ~\(Formatters.formatCost(session.split.asIfCost)) as if \(UsageSplit.referenceName(reference))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(Formatters.formatCost(session.totalCost))
                    .font(.callout.monospacedDigit())
            }

            if claude.turns > 0 {
                sideLine("Claude", [
                    ("turns", claude.turns), ("out", claude.output),
                    ("all but cache reads", claude.withoutCacheReads), ("cache reads", claude.cacheReads),
                ])
            }
            if local.turns > 0 {
                sideLine("Local", [
                    ("turns", local.turns), ("in", session.localInput), ("cache write", session.localCacheWrite),
                    ("cache read", session.localCacheRead), ("out", session.localOutput),
                ])
            }

            if !session.modelsUsed.isEmpty {
                HStack(spacing: 4) {
                    ForEach(session.modelsUsed, id: \.self) { model in
                        Text(Formatters.formatModelName(model))
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func sideLine(_ side: String, _ items: [(String, Int)]) -> some View {
        HStack(spacing: 12) {
            Text(side).foregroundStyle(.tertiary).frame(width: 44, alignment: .leading)
            ForEach(items.indices, id: \.self) { i in
                HStack(spacing: 2) {
                    Text(items[i].0).foregroundStyle(.tertiary)
                    Text(Formatters.formatTokenCount(items[i].1))
                }
            }
            Spacer()
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}
