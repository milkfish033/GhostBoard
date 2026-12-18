import Foundation
import Testing
@testable import BoardCore

struct WorkspaceTests {
    private let hash = "0123456789abcdef0123456789abcdef01234567"

    private func fixture(_ body: (URL) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base)
    }

    private func write(_ base: URL, _ path: String, _ content: String) throws {
        let file = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file, atomically: true, encoding: .utf8)
    }

    @Test func sharedRootDeduplicatesPortsButExcludesNestedRepos() throws {
        try fixture { base in
            try write(base, "store/.git/HEAD", "ref: refs/heads/feature/cart\n")
            try write(base, "store/.git/refs/heads/feature/cart", hash)
            try write(base, "store/ui/.env", "export APP_ENV = 'TEST1' # local config\nNODE_ENV=production")
            try write(base, "store/lib/.git/HEAD", hash)
            let root = base.appendingPathComponent("store").path
            let ui = root + "/ui"
            var passes = 0
            let views = WorkspaceReader.read(paths: [root, ui, ui]) { candidates in
                passes += 1
                #expect(candidates == [root])
                return [root: [8532], ui: [8532, 4111], root + "/lib": [9876]]
            }
            #expect(passes == 1)
            #expect(views.count == 2)
            let app = try #require(views[ui])
            #expect(app.root == root)
            #expect(app.repo == "store")
            #expect(app.branch == "feature/cart")
            #expect(app.head == "01234567")
            #expect(app.environment == "TEST1")
            #expect(app.envSource == ".env · APP_ENV")
            #expect(views[root]?.environment == nil)
            #expect(app.ports == [4111, 8532])
            #expect(views[root]?.ports == app.ports)
        }
    }

    @Test func childRepoIsOnlyACandidateAndAmbiguityIsNeverResolvedByGuessing() throws {
        try fixture { base in
            try write(base, "folder/app/.git/HEAD", "ref: refs/heads/trunk")
            let folder = base.appendingPathComponent("folder").path
            let candidate = try #require(WorkspaceReader.read(paths: [folder]) { _ in [:] }[folder])
            #expect(candidate.childCandidate)
            #expect(candidate.branch == "trunk")
            try write(base, "folder/server/.git/HEAD", hash)
            let ambiguous = try #require(WorkspaceReader.read(paths: [folder]) { _ in [:] }[folder])
            #expect(!ambiguous.childCandidate)
            #expect(ambiguous.repo == nil)
        }
    }

    @Test func linkedWorktreeUsesOwnHeadAndCommonPackedRefs() throws {
        try fixture { base in
            try write(base, "store/.git/HEAD", "ref: refs/heads/main")
            try write(base, "store/.git/packed-refs", "\(hash) refs/heads/next\n")
            try write(base, "store/.git/worktrees/patch/HEAD", "ref: refs/heads/next")
            try write(base, "store/.git/worktrees/patch/commondir", "../..\n")
            try write(base, "patch/.git", "gitdir: ../store/.git/worktrees/patch\n")
            let root = base.appendingPathComponent("store").path
            let patch = base.appendingPathComponent("patch").path
            let views = WorkspaceReader.read(paths: [root, patch]) { _ in [root: [8000], patch: [8080]] }
            let linked = try #require(views[patch])
            #expect(linked.repo == "store")
            #expect(linked.isWorktree)
            #expect(linked.branch == "next")
            #expect(linked.head == "01234567")
            #expect(linked.ports == [8080])
            #expect(views[root]?.branch == "main")
            #expect(views[root]?.repositoryID == linked.repositoryID)
            #expect(views[root]?.head == nil)
            #expect(views[root]?.ports == [8000])
        }
    }

    @Test func deletedDirectoriesResolveToGitAndPatchPathsPreserveServiceEnvironment() throws {
        try fixture { base in
            try write(base, "store/.git/HEAD", "ref: refs/heads/main")
            try write(base, "store/.env", "APP_ENV=prod")
            try write(base, "store/web/.env.local", "APP_ENV=test")
            try write(base, "api/.git/HEAD", "ref: refs/heads/release")
            let now = Date()
            let cwd = base.appendingPathComponent("store/web").path
            let missing = base.appendingPathComponent("api/gone").path
            let session = Session(id: "1", tool: "Codex", title: "test", cwd: cwd, updated: now, status: .done,
                                  locations: [.init(path: missing, source: .change),
                                              .init(path: cwd + "/src", source: .change)])
            let row = try #require(Board(sessions: [session], timestamp: now).entries.first)
            #expect(row.locations.map(\.name) == ["api", "store"])
            #expect(row.locations.map(\.branch) == ["release", "main"])
            #expect(row.locations.last?.workspace.environment == "test")
        }
    }

    @Test func detachedAndNonGitDirectoriesDoNotGuessEnvironments() throws {
        try fixture { base in
            try write(base, "prod/.git/HEAD", hash + "\n")
            try write(base, "prod/.env", "APP_ENV=unknown-private-string\nNODE_ENV=dev")
            try write(base, "dev/sub/docs", "")
            try write(base, "label", "NODE_ENV=prod")
            try FileManager.default.createSymbolicLink(atPath: base.appendingPathComponent("dev/.env").path,
                                                       withDestinationPath: "../label")
            let repo = base.appendingPathComponent("prod").path
            let plain = base.appendingPathComponent("dev").path
            let missing = base.appendingPathComponent("missing").path
            let views = WorkspaceReader.read(paths: [repo, plain, missing, ""]) { _ in
                [plain: [8010], plain + "/sub": [8020]]
            }
            #expect(views[repo]?.branch == "detached")
            #expect(views[repo]?.head == "01234567")
            #expect(views[repo]?.environment == nil)
            #expect(views[plain]?.environment == nil)
            #expect(views[plain]?.repo == nil)
            #expect(views[plain]?.ports == [8010])
            #expect(views[missing] == Workspace(root: missing))
            #expect(views[""] == Workspace(root: ""))
        }
    }

    @Test func environmentRespectsLocalOverridesAndReportsProvenance() throws {
        try fixture { base in
            try write(base, ".git/HEAD", hash)
            try write(base, ".env", "APP_ENV=production")
            try write(base, ".env.local", "APP_ENV=stage")
            try write(base, "web/.env", "APP_ENV=${TARGET}")
            try write(base, "api/.env", "UNRELATED=ignored")
            let web = base.appendingPathComponent("web").path
            let api = base.appendingPathComponent("api").path
            let views = WorkspaceReader.read(paths: [web, api]) { _ in [:] }
            #expect(views[web]?.environment == nil)
            #expect(views[api]?.environment == "stage")
            #expect(views[api]?.envSource == "仓库根目录/.env.local · APP_ENV")
        }
    }
}
