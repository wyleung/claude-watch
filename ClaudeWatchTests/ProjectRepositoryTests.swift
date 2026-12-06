import XCTest
@testable import Claude_Watch

/// CW-1: a worktree counts with its repository, whether it still exists or was removed.
final class ProjectRepositoryTests: XCTestCase {
    private var code: URL!

    override func setUpWithError() throws {
        code = FileManager.default.temporaryDirectory.appending(path: "cw1-repos-\(UUID().uuidString)/code")
        let fm = FileManager.default
        for repo in ["shop", "shopkeeper"] {
            try fm.createDirectory(at: code.appending(path: "\(repo)/.git"), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: code.appending(path: "shop/web/src"), withIntermediateDirectories: true)
        try fm.createDirectory(at: code.appending(path: "plain"), withIntermediateDirectories: true)
        // Worktrees whose .git file names the repository, absolutely and relatively.
        try fm.createDirectory(at: code.appending(path: "shop-worktrees/w1"), withIntermediateDirectories: true)
        try "gitdir: \(code.appending(path: "shop/.git/worktrees/w1").path)\n"
            .write(to: code.appending(path: "shop-worktrees/w1/.git"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: code.appending(path: "shop-w2"), withIntermediateDirectories: true)
        try "gitdir: ../shop/.git/worktrees/w2\n"
            .write(to: code.appending(path: "shop-w2/.git"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: code.deletingLastPathComponent())
    }

    private func root(_ path: String) -> String { ProjectRepository.root(of: code.appending(path: path).path) }
    private func path(_ path: String) -> String { code.appending(path: path).standardizedFileURL.path }

    func testAWorktreeCountsWithItsRepository() {
        XCTAssertEqual(root("shop"), path("shop"))
        XCTAssertEqual(root("shop/web/src"), path("shop"), "a folder inside the repository")
        XCTAssertEqual(root("shop-worktrees/w1"), path("shop"), "the .git file names the repository")
        XCTAssertEqual(root("shop-w2"), path("shop"), "and may name it relatively")
    }

    func testARemovedWorktreeIsMatchedByNameToTheRepositoryBesideIt() {
        XCTAssertEqual(root("shop-ult16"), path("shop"))
        XCTAssertEqual(root("shop-ult16/web"), path("shop"))
        XCTAssertEqual(root("shop-worktrees/gone"), path("shop"))
        XCTAssertEqual(root("shop/.claude/worktrees/fix-1"), path("shop"))
        XCTAssertEqual(root("shopkeeper-wt-1"), path("shopkeeper"), "the longest name that is a repository")
    }

    /// Sessions restored from another Mac's backup ran in directories this disk never had.
    func testADirectoryFromAnotherMacFoldsIntoASiblingOtherSessionsRanIn() {
        let known: Set = ["/Users/someone/code", "/Users/someone/code/shop", "/Users/someone/code/tool-wt-1",
                          "/Users/someone/code/tool"]
        XCTAssertEqual(ProjectRepository.root(of: "/Users/someone/code/shop-ult16", among: known), "/Users/someone/code/shop")
        XCTAssertEqual(ProjectRepository.root(of: "/Users/someone/code/shop-worktrees/w1/web", among: known),
                       "/Users/someone/code/shop")
        XCTAssertEqual(ProjectRepository.root(of: "/Users/someone/code/tool-wt-1-fix", among: known), "/Users/someone/code/tool",
                       "a worktree of a worktree")
        XCTAssertEqual(ProjectRepository.root(of: "/Users/someone/code/other", among: known), "/Users/someone/code/other",
                       "a parent never takes a directory in")
        XCTAssertEqual(ProjectRepository.root(of: "/Users/someone/code/shop-ult16"), "/Users/someone/code/shop-ult16",
                       "and without the others' directories nothing tells")
    }

    func testAFolderOutsideAnyRepositoryIsItsOwn() {
        XCTAssertEqual(root("plain"), path("plain"))
        XCTAssertEqual(root("plain-ish"), path("plain-ish"), "plain is no repository, so nothing folds into it")
        XCTAssertEqual(ProjectRepository.root(of: code.path), code.path, "a parent of repositories is not one")
    }
}
