import Foundation

/// Where backups are written.
///
/// Defaults to a folder beside the store, but the point of allowing a choice is to get copies *off*
/// that one directory — a backup living next to the thing it protects is only half a backup. The app
/// is not sandboxed, so a plain path is enough and no security-scoped bookmark is needed.
enum BackupLocation {
    static let userDefaultsKey = "backupFolderPath"

    /// The folder currently in use, chosen or default.
    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: userDefaultsKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultFolder
    }

    static var defaultFolder: URL {
        AppConstants.storeDirectory.appending(path: "snapshots")
    }

    static var isCustom: Bool {
        guard let path = UserDefaults.standard.string(forKey: userDefaultsKey) else { return false }
        return !path.isEmpty
    }

    /// Points backups at `url`, or back at the default when passed `nil`.
    static func set(_ url: URL?) {
        guard let url else {
            UserDefaults.standard.removeObject(forKey: userDefaultsKey)
            return
        }
        UserDefaults.standard.set(url.path, forKey: userDefaultsKey)
    }

    /// A short description for the UI: the full path, abbreviated with a tilde where it applies.
    static var displayPath: String {
        (folder.path as NSString).abbreviatingWithTildeInPath
    }
}
