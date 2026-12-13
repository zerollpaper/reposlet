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
    let rootFiles = try main.changedFiles(in: .commit(root))
    try expect(rootFiles.map(\.path) == ["tracked file"], "List the files in a root commit")
    try expect(main.patch(for: .revision(.commit(root), rootFiles[0])).text.contains("+initial"),
               "A file selected in a root commit has a patch")
    let mergeFiles = try main.changedFiles(in: .commit(merge))
    try expect(mergeFiles.map(\.path) == ["experiment file"], "List merge changes against the first parent")
    let mergePatch = try main.patch(for: .revision(.commit(merge), mergeFiles[0])).text
    try expect(mergePatch.contains("+experiment") && !mergePatch.contains("+main"), "Merge diff uses the first parent")
    let comparison = RevisionComparison.branches(base: mainChange, tip: experiment)
    let comparisonFiles = try main.changedFiles(in: comparison)
    try expect(comparisonFiles == mergeFiles, "Branch comparison lists changes from the common ancestor")
    try expect(main.patch(for: .revision(comparison, comparisonFiles[0])).text == mergePatch,
               "Branch comparison opens the selected file at the common ancestor")
    try checkRevisionFiles(in: noRemote)
    try checkDiffFileTree()
    try checkRemoteLinks(in: noRemote)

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

  private static func checkRevisionFiles(in folder: URL) throws {
    let repository = RepositoryGit(path: folder.path)
    try write("source contents\n", "edge", in: folder)
    try write("removed contents\n", "delete-me", in: folder)
    try git(folder, "add", "--all")
    try git(folder, "commit", "-m", "before")
    let start = try git(folder, "rev-parse", "HEAD")

    let renamed = "移動 [new]*\nfile"
    try git(folder, "mv", "--", "edge", renamed)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("edge"), withIntermediateDirectories: false)
    try write("descendant contents\n", "edge/new file", in: folder)
    try FileManager.default.removeItem(at: folder.appendingPathComponent("delete-me"))
    try Data([0, 1, 2, 3]).write(to: folder.appendingPathComponent("binary"))
    try git(folder, "add", "--all")
    try git(folder, "commit", "-m", "changes")
    let tip = try git(folder, "rev-parse", "HEAD")

    for revision in [RevisionComparison.commit(tip), .branches(base: start, tip: tip)] {
      let files = try repository.changedFiles(in: revision)
      let expected = Set([
        RevisionFile(pathBytes: Data(renamed.utf8), originalPathBytes: Data("edge".utf8), statusLetter: "R"),
        RevisionFile(pathBytes: Data("edge/new file".utf8), originalPathBytes: nil, statusLetter: "A"),
        RevisionFile(pathBytes: Data("delete-me".utf8), originalPathBytes: nil, statusLetter: "D"),
        RevisionFile(pathBytes: Data("binary".utf8), originalPathBytes: nil, statusLetter: "A")
      ])
      try expect(Set(files) == expected, "List filenames and status codes, including a rename with a newline")
      let renamePatch = try repository.patch(for: .revision(revision, files.first { $0.statusLetter == "R" }!)).text
      try expect(renamePatch.contains("rename from edge") && !renamePatch.contains("descendant contents"),
                 "Selecting a rename excludes changes below its old path")
      let additionPatch = try repository.patch(for: .revision(revision, files.first { $0.path == "edge/new file" }!)).text
      try expect(additionPatch.contains("+descendant contents") && !additionPatch.contains("rename from"),
                 "Selecting an addition shows only that file")
      let deletionPatch = try repository.patch(for: .revision(revision, files.first { $0.statusLetter == "D" }!)).text
      try expect(deletionPatch.contains("-removed contents") && !deletionPatch.contains("descendant contents"),
                 "Selecting a deletion shows its removed contents")
      let binaryPatch = try repository.patch(for: .revision(revision, files.first { $0.path == "binary" }!)).text
      try expect(binaryPatch.contains("Binary files") && !binaryPatch.contains("removed contents"),
                 "Selecting a binary file shows the binary change")
    }

    try git(folder, "commit", "--allow-empty", "-m", "empty")
    let empty = try git(folder, "rev-parse", "HEAD")
    try expect(repository.changedFiles(in: .commit(empty)).isEmpty, "An empty commit has no changed files")

    try git(folder, "config", "diff.renames", "copies")
    try write("source contents\n", "copy.txt", in: folder)
    try write("source contents\nsource changed after copy\n", renamed, in: folder)
    try git(folder, "add", "--all")
    try git(folder, "commit", "-m", "copy and modify")
    let copyComparison = RevisionComparison.commit(try git(folder, "rev-parse", "HEAD"))
    let copyFiles = try repository.changedFiles(in: copyComparison)
    let copy = copyFiles.first { $0.path == "copy.txt" }!
    try expect(copy.statusLetter == "C" && copy.originalPath == renamed, "Honor the configured copy detection")
    let copyPatch = try repository.patch(for: .revision(copyComparison, copy)).text
    try expect(copyPatch.contains("copy to copy.txt") && !copyPatch.contains("source changed after copy"),
               "Selecting a copy excludes the source file's own changes")

    try checkRawPaths(in: folder)
  }

  private static func checkRawPaths(in folder: URL) throws {
    try git(folder, "config", "core.precomposeUnicode", "true")
    let paths = [Data("é.txt".utf8), Data("e\u{301}.txt".utf8), Data("invalid-".utf8) + Data([0xFF])]
    var indexInfo = Data()
    for (index, path) in paths.enumerated() {
      let blob = try git(folder, "hash-object", "-w", "--stdin", input: Data("raw marker \(index)\n".utf8))
      indexInfo.append(Data("100644 \(blob)\t".utf8))
      indexInfo.append(path)
      indexInfo.append(0)
    }
    try git(folder, "update-index", "-z", "--index-info", input: indexInfo)
    try git(folder, "commit", "-m", "raw names")
    let comparison = RevisionComparison.commit(try git(folder, "rev-parse", "HEAD"))
    let repository = RepositoryGit(path: folder.path)
    let files = try repository.changedFiles(in: comparison)
    try expect(Set(files.map(\.pathBytes)) == Set(paths), "Preserve distinct Git paths byte for byte")
    try expect(Set(files).count == paths.count, "Give distinct path bytes distinct selection IDs")
    for (index, path) in paths.enumerated() {
      let file = files.first { $0.pathBytes == path }!
      let patch = try repository.patch(for: .revision(comparison, file))
      try expect(patch.text.contains("+raw marker \(index)"), "Select the exact file by its original path bytes")
    }
  }

  private static func checkDiffFileTree() throws {
    struct File: Identifiable {
      let id: Int
      let path: Data
    }
    let paths = [
      "README.md", "docs/README.md", "docs/guides/README.md", "docs/guides",
      "src/README.md", "é/file.txt", "e\u{301}/file.txt"
    ]
    let files = paths.enumerated().map { File(id: $0.offset, path: Data($0.element.utf8)) }
    let open = DiffFileTreeRow.rows(for: files, path: \.path) { _ in false }
    let docs = Data("docs".utf8)
    let guides = Data("docs/guides".utf8)
    try expect(open.first?.id == .file(0), "Root files appear at the root of the diff tree")
    try expect(open.contains { row in
      if case .folder(let path, _, let count) = row.item { return path == docs && count == 3 && row.depth == 0 }
      return false
    }, "Folder counts include changes inside nested folders")
    try expect(open.contains { $0.id == .file(2) && $0.depth == 2 }, "Nested files retain their depth")
    try expect(open.contains { $0.id == .file(3) } && open.contains { $0.id == .folder(guides) },
               "A file replaced by a folder keeps both changes in the tree")
    let distinctFolders = [Data("é".utf8), Data("e\u{301}".utf8)]
    try expect(distinctFolders.allSatisfy { path in open.contains { $0.id == .folder(path) } },
               "Folder identities preserve distinct Git path bytes")

    let folded = DiffFileTreeRow.rows(for: files, path: \.path) { $0 == guides }
    try expect(folded.contains { $0.id == .folder(guides) } && !folded.contains { $0.id == .file(2) },
               "Collapsing keeps the folder row and hides its descendants")
    try expect(folded.contains { $0.id == .file(1) } && folded.contains { $0.id == .file(4) },
               "Collapsing one folder leaves sibling changes visible")
  }

  private static func checkRemoteLinks(in folder: URL) throws {
    let repository = RepositoryGit(path: folder.path)
    try expect(repository.remoteLinks().isEmpty, "Do not invent remote links for a local repository")
    let cases: [(String, String, String?)] = [
      ("github", "git@github.com:team/project.git", "https://github.com/team/project"),
      ("ssh443", "ssh://git@ssh.github.com:443/team/project.git", "https://github.com/team/project"),
      ("gitlab", "git@gitlab.com:team/subgroup/project.git", "https://gitlab.com/team/subgroup/project"),
      ("bitbucket", "git@ssh.bitbucket.org:team/project.git", "https://bitbucket.org/team/project"),
      ("overleaf", "https://git:placeholder@git.overleaf.com/1234567", "https://www.overleaf.com/project/1234567"),
      ("self-hosted", "https://alice:placeholder@forge.example.invalid:8443/team/a%20b.git/?auth=fixture#clone",
       "https://forge.example.invalid:8443/team/a%20b"),
      ("local", "/tmp/another repository", nil),
      ("file", "file:///tmp/another%20repository", nil),
      ("ssh-only", "ssh://git@example.invalid:2222/team/project.git", nil)
    ]
    for (name, remoteURL, _) in cases {
      try git(folder, "remote", "add", name, remoteURL)
    }
    try git(folder, "config", "url.https://github.com/team/.insteadOf", "shortcut:")
    try git(folder, "remote", "add", "rewritten", "shortcut:project.git")
    let links = Dictionary(uniqueKeysWithValues: try repository.remoteLinks().map { ($0.name, $0.url.absoluteString) })
    for (name, _, expected) in cases {
      try expect(links[name] == expected, "Map the \(name) remote to the expected browser URL")
    }
    try expect(links["rewritten"] == "https://github.com/team/project", "Honor Git's effective fetch URL")
    try expect(RepositoryRemoteLink(name: Data("malformed".utf8), remoteURL: "git@github.com:team/\nproject.git") == nil,
               "Reject an address containing control characters")
    try expect(RepositoryRemoteLink(name: Data("malformed".utf8), remoteURL: "git@github.com:team/project.git?auth=fixture#clone") == nil,
               "Do not carry query or fragment text into an SCP-style browser link")

    try git(folder, "config", "core.precomposeUnicode", "true")
    let rawNames = [Data("é".utf8), Data("e\u{301}".utf8), Data([0xFF])]
    let config = try FileHandle(forWritingTo: folder.appendingPathComponent(".git/config"))
    _ = try config.seekToEnd()
    for (index, name) in rawNames.enumerated() {
      try config.write(contentsOf: Data("\n[remote \"".utf8) + name
                       + Data("\"]\n  url = https://example.invalid/team/repo-\(index).git\n".utf8))
    }
    try config.write(contentsOf: Data("\n[remote \"newline\"]\n  url = \"https://example.invalid/team/project.git\\n\"\n".utf8))
    try config.close()
    let rawLinks = try repository.remoteLinks()
    for (index, name) in rawNames.enumerated() {
      let link = rawLinks.first { $0.id == name }
      try expect(link?.url.path == "/team/repo-\(index)", "Preserve the exact Git name for each remote")
    }
    try expect(!rawLinks.contains { $0.name == "newline" }, "Reject a trailing newline in a configured URL")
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

  @discardableResult private static func git(_ repository: URL, _ args: String..., input: Data? = nil) throws -> String {
    let pipe = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", repository.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + args
    process.environment = [
      "PATH": "/usr/bin:/bin", "TMPDIR": FileManager.default.temporaryDirectory.path,
      "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"
    ]
    process.standardOutput = pipe
    let stdin = input.map { _ in Pipe() }
    if let stdin { process.standardInput = stdin }
    try process.run()
    if let stdin, let input {
      try stdin.fileHandleForWriting.write(contentsOf: input)
      try stdin.fileHandleForWriting.close()
    }
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(message: output) }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
