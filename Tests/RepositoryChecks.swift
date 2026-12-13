import Foundation

@main struct RepositoryChecks {
  static func main() {
    do {
      try check(fixtures: URL(fileURLWithPath: CommandLine.arguments[1]))
    } catch {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(1)
    }
  }

  private static func check(fixtures: URL) throws {
    let repo = fixtures.appendingPathComponent("Projects/Repo")
    let worktree = fixtures.appendingPathComponent("Projects/Linked worktree")
    let noRemote = fixtures.appendingPathComponent("Standalone")
    let exclude = fixtures.appendingPathComponent("Excluded")
    let ignored = exclude.appendingPathComponent("Hidden repo")
    let hidden = fixtures.appendingPathComponent(".Hidden repo")
    for directory in [repo, noRemote, ignored, hidden] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try git(directory, "init", "--initial-branch=main")
    }

    let main = RepositoryGit(path: repo.path)
    let standalone = RepositoryGit(path: noRemote.path)
    try expect(standalone.summary().comparison == .noRemote, "A repository without remotes has its own state")
    try expect(standalone.history(branch: nil, limit: 20).commits.isEmpty, "Unborn branches have an empty history")

    try write("initial\n", "tracked file", in: repo)
    try git(repo, "add", "--", "tracked file")
    try git(repo, "commit", "-m", "root")
    let root = try git(repo, "rev-parse", "HEAD")
    try git(repo, "remote", "add", "origin", "https://example.invalid/git-tag-sync")
    try expect(main.summary().comparison == .noRemoteRefs, "A remote with no fetched refs has its own state")
    try git(repo, "update-ref", "refs/remotes/origin/main", root)
    try git(repo, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")

    try git(repo, "switch", "-c", "experiment")
    try write("experiment\n", "experiment file", in: repo)
    try git(repo, "add", "experiment file")
    try git(repo, "commit", "-m", "local experiment")
    let experiment = try git(repo, "rev-parse", "HEAD")
    try git(repo, "branch", "experiment-copy")
    try git(repo, "switch", "main")
    try git(repo, "branch", "--set-upstream-to=origin/main")
    try git(repo, "worktree", "add", "--detach", worktree.path, root)
    let scan = findRepositories(excludes: [exclude.path], root: fixtures.path)
    try expect(Set(scan.repos) == Set([repo.path, worktree.path, noRemote.path]),
               "Discovery includes worktrees and respects explicit and hidden-folder exclusions")
    try expect(RepositoryGit(path: worktree.path).summary().status.branch == "(detached)",
               "Read the linked worktree's HEAD, not the primary checkout's HEAD")

    var summary = try main.summary()
    try expect(summary.status.branch == "main" && summary.comparison == .localOnly(1),
               "Inactive branches without an upstream count once across all local refs")
    try git(repo, "update-ref", "refs/remotes/origin/experiment", experiment)
    try expect(main.summary().comparison == .localOnly(0),
               "A commit available on a remote branch need not be merged into main")

    try write("main\n", "main file", in: repo)
    try git(repo, "add", "main file")
    try git(repo, "commit", "-m", "main change")
    let mainChange = try git(repo, "rev-parse", "HEAD")
    try git(repo, "merge", "--no-ff", "-m", "merge experiment", "experiment")
    let merge = try git(repo, "rev-parse", "HEAD")
    summary = try main.summary()
    let branch = summary.branches.first { $0.id == "refs/heads/experiment" }!
    let all = try main.history(branch: nil, limit: 20)
    try expect(all.commits.count == 4 && all.lanes.count == 4 && !all.hasMore, "Read all commits and graph rows")
    try expect(all.commits.first?.id == merge && all.commits.first?.parents.count == 2,
               "The merge precedes both parents in topological order")
    try expect(all.lanes.first?.edges.filter(\.fromNode).count == 2, "The merge graph has both parent edges")
    let shortHistory = try main.history(branch: branch, limit: 1)
    try expect(shortHistory.commits.first?.id == experiment && shortHistory.hasMore, "Filter and page a branch")
    try expect(main.patch(for: .commit(root)).text.contains("+initial"), "Root commits have a patch")
    let mergePatch = try main.patch(for: .commit(merge)).text
    try expect(mergePatch.contains("+experiment") && !mergePatch.contains("+main"), "Merge diff uses the first parent")
    try expect(main.patch(for: .branches(base: mainChange, tip: experiment)).text == mergePatch,
               "Branch comparison uses the common ancestor")

    try write("staged\n", "tracked file", in: repo)
    try git(repo, "add", "--", "tracked file")
    try write("unstaged\n", "tracked file", in: repo)
    try write("untracked\n", ":(glob)*\nfilename", in: repo)
    try git(repo, "config", "filter.fixture.clean", "touch filter-was-run; cat")
    try git(repo, "config", "filter.fixture.required", "true")
    try write("tracked* filter=fixture\n", ".gitattributes", in: repo)
    let gitDir = repo.appendingPathComponent(".git")
    let index = gitDir.appendingPathComponent("index")
    let beforeIndex = try Data(contentsOf: index)
    let beforeTime = try index.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

    summary = try main.summary()
    try expect(summary.changedFileCount == 3, "Count unique changed files across staged and unstaged states")
    for (area, content) in [(ChangeArea.staged, "+staged"), (.unstaged, "+unstaged"), (.untracked, "+untracked")] {
      let change = summary.status.changes.first { $0.area == area && $0.path != ".gitattributes" }!
      try expect(main.patch(for: .worktree(change)).text.contains(content), "Read \(area) diff")
    }
    try expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent("filter-was-run").path),
               "Repository-configured filters are not executed")
    try expect(Data(contentsOf: index) == beforeIndex
      && index.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == beforeTime,
               "Viewing Git status and diffs does not update the index")
    try expect(git(repo, "rev-parse", "HEAD") == merge, "Viewing status and diffs does not move HEAD")

    let leadingMark = "\u{301}"
    try write("combining scalar\n", leadingMark, in: repo)
    let untracked = try main.summary().status.changes.first { $0.path == leadingMark }
    try expect(untracked?.area == .untracked, "Preserve the leading combining scalar in untracked paths")
    try expect(main.patch(for: .worktree(untracked!)).text.contains("+combining scalar"), "Open its untracked patch")
    try git(repo, "add", "--", leadingMark)
    let staged = try main.summary().status.changes.first { $0.path == leadingMark }
    try expect(staged?.area == .staged, "Preserve the leading combining scalar in tracked paths")
    try expect(main.patch(for: .worktree(staged!)).text.contains("+combining scalar"), "Open its staged patch")

    try write(String(repeating: "diff limit\n", count: 80_000), "large file", in: repo)
    let large = try main.summary().status.changes.first { $0.path == "large file" }!
    let patch = try main.patch(for: .worktree(large))
    try expect(patch.truncated && patch.text.utf8.count == 512 * 1024, "Large diffs are capped and flagged")
    print("Repository discovery, status, graph and diff checks passed.")
  }

  private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw Failure(message: message) }
  }

  private struct Failure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
  }

  private static func write(_ text: String, _ path: String, in folder: URL) throws {
    try text.write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8)
  }

  @discardableResult private static func git(_ repository: URL, _ args: String...) throws -> String {
    let pipe = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", repository.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + args
    process.environment = [
      "PATH": "/usr/bin:/bin", "TMPDIR": FileManager.default.temporaryDirectory.path,
      "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"
    ]
    process.standardOutput = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(message: output) }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
