import Foundation

enum AppConstants {
    static let defaultPollingIntervalMinutes = 5
    static let detailWindowID = "detail-window"

    /// The hosted model local work is priced "as if" on (CW-1): a model id in hosted.json. Sonnet
    /// by default, since the local coder's quality sits just under it.
    static let asIfModelKey = "asIfModel"
    static let defaultAsIfModel = "claude-sonnet-5-5"

    /// Settings window geometry. Named rather than inline so `SettingsLayoutTests` can check the
    /// form's measured content against the very height the window actually gets — `Form` scrolls
    /// rather than growing the window, so that height is the whole budget.
    static let settingsWindowWidth: CGFloat = 640
    static let settingsWindowMinHeight: CGFloat = 860

    /// Single source of truth for where usage history lives, so the store, its recovery archives
    /// and the plain-text snapshots beside it can never drift to different directories.
    static var storeDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "ClaudeWatch")
    }

    static var storeURL: URL {
        storeDirectory.appending(path: "ClaudeWatch.store")
    }

    /// Days of daily-usage history to retain; `nil` keeps all history forever. ClaudeWatch's
    /// store is the only long-term record — Claude Code deletes old session logs after ~6 weeks —
    /// so we never age-prune by default and let history accumulate beyond the logs' lifetime.
    static let maxHistoryDays: Int? = nil
    /// Days back each poll ingests; `nil` ingests all available history (no lower-bound filter).
    static let rollingFetchDays: Int? = nil
    /// How long message dedup keys are kept. Bounded (unlike history) because Claude Code cleans
    /// up source logs within ~6 weeks, so an older message can never reappear in a new file.
    static let seenKeyRetentionDays = 60
}
