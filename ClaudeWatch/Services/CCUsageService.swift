import Foundation

enum CCUsageError: Error, LocalizedError {
    case logDirectoryUnreadable
    case noLogFilesFound

    var errorDescription: String? {
        switch self {
        case .logDirectoryUnreadable: return "Could not read ~/.claude/projects — usage history kept, not updated."
        case .noLogFilesFound: return "No Claude logs found — usage history kept, not updated."
        }
    }
}

/// Entry point for reading Claude usage, backed by native JSONL parsing.
///
/// Named for the `npx ccusage` subprocess it originally shelled out to; the parsing is now local.
actor CCUsageService {
    private let conversationService: ConversationService

    /// - Parameters:
    ///   - claudeDirectory: root to read logs from; overridable for tests.
    ///   - pricingService: overridable so tests can supply a fixed pricing table.
    init(claudeDirectory: URL? = nil, pricingService: PricingService? = nil) {
        self.conversationService = ConversationService(
            claudeDirectory: claudeDirectory,
            pricingService: pricingService ?? PricingService()
        )
    }

    /// Incrementally ingests new log entries, returning per-day deltas to persist.
    /// See `ConversationService.ingest(...)` for semantics.
    func ingestIncremental(state: IngestState, sinceDay: String) async -> IngestResult {
        await conversationService.ingest(state: state, sinceDay: sinceDay)
    }
}
