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

/// A day's sessions, grouped by repository: a worktree's sessions count with its repository,
/// and each session keeps its own row. A session's subagents carry its id, so they are in it.
struct SessionBreakdownView: View {
    let sessions: [SessionDisplayData]
    let reference: String
    /// Every directory sessions ran in, any day (see `ProjectRepository`).
    var known: Set<String> = []

    private struct ProjectGroup: Identifiable {
        let id: String
        let title: String
        let sessions: [SessionDisplayData]
        var tokens: Int { sessions.reduce(0) { $0 + $1.totalTokens } }
    }

    /// Keyed and titled by the repository's path; a session that recorded no directory falls
    /// back to the folder Claude Code files it under.
    private var groups: [ProjectGroup] {
        Dictionary(grouping: sessions) { s in
            s.projectPath.map { ProjectRepository.root(of: $0, among: known) } ?? s.projectFolder ?? ""
        }
            .map { key, members in
                ProjectGroup(id: key, title: key.isEmpty ? "Unknown project" : key,
                             sessions: members.sorted { $0.totalTokens > $1.totalTokens })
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
                if local.hasWork {
                    Text("local \(session.split.asIfLabel) as if \(UsageSplit.referenceName(reference))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(Formatters.formatCost(session.totalCost))
                    .font(.callout.monospacedDigit())
            }

            // A side with tokens and no turns was stored before turns were counted: shown, as "–".
            if claude.hasWork {
                sideLine("Claude", claude.turnsLabel, [
                    ("out", claude.output),
                    ("all but cache reads", claude.withoutCacheReads), ("cache reads", claude.cacheReads),
                ])
            }
            if local.hasWork {
                sideLine("Local", local.turnsLabel, [
                    ("in", session.localInput), ("cache write", session.localCacheWrite),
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

    private func sideLine(_ side: String, _ turns: String, _ items: [(String, Int)]) -> some View {
        HStack(spacing: 12) {
            Text(side).foregroundStyle(.tertiary).frame(width: 44, alignment: .leading)
            HStack(spacing: 2) {
                Text("turns").foregroundStyle(.tertiary)
                Text(turns)
            }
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
