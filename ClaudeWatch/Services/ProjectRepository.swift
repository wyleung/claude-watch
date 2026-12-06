import Foundation

/// The repository a session's directory belongs to, so the sessions of a git worktree are
/// counted with its repository (CW-1). Read from the disk, at each level from the directory up:
/// a `.git` folder is a repository, a `.git` file is a worktree that names its repository.
///
/// A worktree removed since, or one recorded on another Mac (a restored backup), is matched by
/// the way worktrees are named: `shop/.claude/worktrees/w1`, `shop-worktrees/w1`, `shop-ult16`,
/// into a `shop` beside it that is a repository on disk or a directory other sessions ran in
/// (`known`). Only a sibling counts, never a parent: a name can't tell ~/code from a repository.
enum ProjectRepository {
    static func root(of path: String, among known: Set<String> = [], fileManager: FileManager = .default) -> String {
        if let cut = path.range(of: "/.claude/worktrees/") {
            return root(of: String(path[..<cut.lowerBound]), among: known, fileManager: fileManager)
        }
        var dir = URL(fileURLWithPath: path).standardizedFileURL
        while dir.pathComponents.count > 1 {
            if let repo = repository(at: dir, fileManager) { return repo }
            let parent = dir.deletingLastPathComponent()
            // A removed worktree: the longest "<name>-" prefix that is a repository beside it.
            var name = Substring(dir.lastPathComponent)
            while let dash = name.lastIndex(of: "-") {
                name = name[..<dash]
                let sibling = parent.appending(path: String(name))
                if let repo = repository(at: sibling, fileManager) { return repo }
                if known.contains(sibling.path) { return root(of: sibling.path, among: known, fileManager: fileManager) }
            }
            dir = parent
        }
        return path
    }

    /// The repository whose `.git` is in `dir`, if there is one.
    private static func repository(at dir: URL, _ fileManager: FileManager) -> String? {
        let git = dir.appending(path: ".git")
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: git.path, isDirectory: &isFolder) else { return nil }
        // A worktree's .git file reads "gitdir: <repository>/.git/worktrees/<name>".
        if !isFolder.boolValue, let text = try? String(contentsOf: git, encoding: .utf8),
           let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir: ") {
            let value = String(line.dropFirst(8))
            let gitdir = (value.hasPrefix("/") ? URL(fileURLWithPath: value) : dir.appending(path: value))
                .standardizedFileURL.path
            if let cut = gitdir.range(of: "/.git/worktrees/") { return String(gitdir[..<cut.lowerBound]) }
        }
        return dir.path
    }
}
