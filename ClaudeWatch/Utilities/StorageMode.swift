import Foundation

/// How the app's store opened at launch.
///
/// Worth surfacing rather than only logging: in every non-`persistent` case the app keeps polling
/// and the dashboard keeps looking healthy, so nothing about the UI reveals that history has been
/// set aside or is no longer being written to disk. That silence is what lets a store problem go
/// unnoticed until the source logs have aged out and the data really is gone.
enum StorageMode: Sendable, Equatable {
    /// The store opened normally and is being written to disk.
    case persistent

    /// The previous store could not be opened and was moved aside under this name; the app is
    /// running on a fresh store containing only what the surviving logs can re-derive.
    case recovered(archivedName: String)

    /// Neither the store nor a replacement could be opened. Usage is held in memory only and is
    /// discarded on quit.
    case ephemeral

    /// A short warning to show in the UI, or `nil` when storage is healthy.
    var warning: String? {
        switch self {
        case .persistent:
            return nil
        case .recovered(let archivedName):
            return "Previous database could not be opened. It was kept as \(archivedName); showing only history re-read from Claude logs."
        case .ephemeral:
            return "Database unavailable — usage is not being saved and will be lost on quit."
        }
    }
}
