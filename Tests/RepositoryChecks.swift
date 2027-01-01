import Darwin
import Dispatch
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
    try checkStatusFilters(standalone.summary(), matches: [.noRemote])
    try checkStatusFilters(nil, matches: [])

    try write("initial\n", "tracked file", in: repo)
    try git(repo, "add", "--", "tracked file")
    try git(repo, "commit", "-m", "root")
    let root = try git(repo, "rev-parse", "HEAD")
    try git(repo, "remote", "add", "origin", "https://example.invalid/reposlet")
    try expect(main.summary().comparison == .noRemoteRefs, "A remote with no fetched refs has its own state")
    try checkStatusFilters(main.summary(), matches: [])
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
    let scope = RepositorySearchScope(roots: [fixtures.path, repo.path], excludes: [exclude.path], home: fixtures.path)
    let scan = findRepositories(in: scope)
    try expect(Set(scan.repos) == Set([repo.path, worktree.path, noRemote.path]),
               "Discovery includes worktrees and respects explicit and hidden-folder exclusions")
    try expect(scope.roots == [fixtures.path] && scan.unreadable.isEmpty,
               "Overlapping search folders are scanned once")
    let includingHidden = RepositorySearchScope(roots: [fixtures.path], excludes: [exclude.path],
                                                home: fixtures.path, excludesHiddenFolders: false)
    try expect(Set(findRepositories(in: includingHidden).repos) == Set([repo.path, worktree.path, noRemote.path, hidden.path]),
               "Disabling hidden-folder exclusion includes dot folders but respects explicit exclusions")
    try expect(includingHidden.includes(hidden.path) && !scope.includes(hidden.path),
               "Tag sync uses the same hidden-folder policy as discovery")
    let metadata = repo.appendingPathComponent(".git").path
    let hiddenRoots = RepositorySearchScope(roots: [hidden.path, metadata], excludes: [],
                                            home: fixtures.path, excludesHiddenFolders: false)
    try expect(findRepositories(in: hiddenRoots).repos == [hidden.path] && !includingHidden.includes(metadata),
               "An explicit dot-folder root is allowed while Git metadata is still excluded")
    let custom = RepositorySearchScope(roots: [repo.path, noRemote.path, hidden.path, ignored.path],
                                       excludes: [exclude.path], home: fixtures.path)
    try expect(Set(findRepositories(in: custom).repos) == Set([repo.path, noRemote.path]),
               "Separate search folders include each root repository and preserve exclusions")
    try expect(!custom.includes(worktree.path) && !custom.includes(ignored.path),
               "The sync scope excludes folders outside the roots and under exclusions")
    let alias = fixtures.appendingPathComponent("Alias of Repo")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: repo)
    let linkedRoot = RepositorySearchScope(roots: [alias.path], excludes: [], home: fixtures.path)
    try expect(findRepositories(in: linkedRoot).unreadable.map(\.path) == [alias.path],
               "A saved root that becomes a symlink is not followed")
    let aliasExclusion = RepositorySearchScope(roots: [repo.path], excludes: [alias.path], home: fixtures.path)
    try expect(findRepositories(in: aliasExclusion).repos.isEmpty,
               "An exclusion applies to the same directory reached through another path")
    let missing = fixtures.appendingPathComponent("Missing").path
    let unavailable = RepositorySearchScope(roots: [repo.path, missing], excludes: [], home: fixtures.path)
    let partialScan = findRepositories(in: unavailable)
    try expect(partialScan.repos == [repo.path] && partialScan.unreadable.map(\.path) == [missing],
               "An unavailable search folder is reported while other roots are scanned")
    try expect(findRepositories(in: RepositorySearchScope(roots: [], excludes: [], home: fixtures.path)).repos.isEmpty,
               "Removing every search folder stops discovery")
    try checkSearchFolderSettings(home: fixtures, customFolders: [repo.path, noRemote.path])
    let linkedGit = RepositoryGit(path: worktree.path)
    try expect(linkedGit.summary().status.branch == "(detached)",
               "Read the linked worktree's HEAD, not the primary checkout's HEAD")
    let primaryWatchPath = try fileSystemPath(repo)
    let linkedWatchPath = try fileSystemPath(worktree)
    try expect(main.changeMonitorDirectories() == [primaryWatchPath], "A regular checkout needs one recursive watch")
    try expect(Set(linkedGit.changeMonitorDirectories()) == Set([linkedWatchPath, primaryWatchPath + "/.git"]),
               "Watch the common Git directory as well as the linked worktree")

    var summary = try main.summary()
    try expect(summary.status.branch == "main" && summary.comparison == .localOnly(1),
               "Inactive branches without an upstream count once across all local refs")
    try checkStatusFilters(summary, matches: [.localOnlyCommits])
    try git(repo, "update-ref", "refs/remotes/origin/experiment", experiment)
    try expect(main.summary().comparison == .localOnly(0),
               "A commit available on a remote branch need not be merged into main")
    try checkStatusFilters(main.summary(), matches: [])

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
    try checkGraphColorsAndHover(all, main: merge, experiment: experiment, branches: summary.branches)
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
    try checkWebRevisionLinks(in: repo, root: root, experiment: experiment, localOnly: merge)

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
    try checkStatusFilters(summary, matches: [.uncommittedChanges, .localOnlyCommits])
    let withoutRemote = RepositorySummary(status: summary.status, branches: summary.branches, comparison: .noRemote)
    try checkStatusFilters(withoutRemote, matches: [.uncommittedChanges, .noRemote])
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

  private static func checkStatusFilters(
    _ summary: RepositorySummary?, matches: Set<RepositoryStatusFilter>
  ) throws {
    try expect(RepositoryStatusFilter.includes(summary, matchingAny: []), "An empty filter shows every repository")
    for filter in RepositoryStatusFilter.allCases {
      try expect(RepositoryStatusFilter.includes(summary, matchingAny: [filter]) == matches.contains(filter),
                 "Each repository filter matches the corresponding status")
    }
    try expect(RepositoryStatusFilter.includes(summary, matchingAny: Set(RepositoryStatusFilter.allCases)) == !matches.isEmpty,
               "Selecting all status filters includes repositories that match any status")
  }

  private static func checkSearchFolderSettings(home: URL, customFolders: [String]) throws {
    let settings = SearchFolderSettings(url: home.appendingPathComponent("config/search-folders.json"), home: home.path)
    try expect(settings.load() == RepositorySearchPreferences(folders: [home.path]),
               "Missing settings default to home and exclude hidden folders")
    let custom = RepositorySearchPreferences(folders: customFolders, excludesHiddenFolders: false)
    try settings.save(custom)
    try expect(settings.load() == custom, "Custom folders and the hidden-folder setting are restored")
    try JSONEncoder().encode(customFolders).write(to: settings.url, options: .atomic)
    try expect(settings.load() == RepositorySearchPreferences(folders: customFolders),
               "Legacy folder lists preserve the default hidden-folder exclusion")
    let empty = RepositorySearchPreferences(folders: [], excludesHiddenFolders: false)
    try settings.save(empty)
    try expect(settings.load() == empty, "An explicitly empty search list stays empty")

    try Data("invalid".utf8).write(to: settings.url, options: .atomic)
    let invalid = Result { try settings.load() }
    if case .success = invalid { throw Failure(message: "Unreadable settings must not fall back to the home folder") }
    try expect(settings.loadForAddingFolders().folders.isEmpty, "Explicitly adding folders can recover from corrupt settings")
    let files = try FileManager.default.contentsOfDirectory(at: settings.url.deletingLastPathComponent(),
                                                           includingPropertiesForKeys: nil)
    let backups = files.filter { $0.lastPathComponent.hasPrefix("search-folders.json.invalid-") }
    try expect(backups.count == 1 && Data(contentsOf: backups[0]) == Data("invalid".utf8),
               "Recovery preserves the original settings")
  }

  private static func checkGraphColorsAndHover(
    _ history: RepositoryHistory, main: String, experiment: String, branches: [RepositoryBranch]
  ) throws {
    let rows = CommitGraphRowColors.assign(commits: history.commits, lanes: history.lanes)
    let mainIndex = history.commits.firstIndex { $0.id == main }!
    let experimentIndex = history.commits.firstIndex { $0.id == experiment }!
    let side = rows[experimentIndex].node
    try expect(rows[mainIndex].node == 0 && side != 0, "Use distinct lane colors for the first parent and merged branch")
    let labels = CommitGraphRowColors.branchLabels(commits: history.commits, rows: rows, branches: branches)
    let mainNames = CommitGraphRowColors.visibleBranchNames(in: labels[0] ?? [], at: mainIndex)
    let sideNames = CommitGraphRowColors.visibleBranchNames(in: labels[side] ?? [], at: experimentIndex)
    try expect(mainNames == ["main"] && sideNames.contains("experiment") && sideNames.contains("origin/experiment"),
               "Name each lane from branch tips without attaching an older remote to a newer commit")
    let oldestNames = CommitGraphRowColors.visibleBranchNames(in: labels[0] ?? [], at: history.commits.count - 1)
    try expect(oldestNames.contains("origin/main"), "Show the upstream name once the graph reaches its tip")

    let row = history.lanes[mainIndex]
    let drawing = CommitGraphDrawing(row: row, colors: rows[mainIndex], joinsPreviousRow: false, spacing: 13, height: 34)
    try expect(drawing.lane(at: drawing.node, preferred: side) == 0, "A pointer on the merge node favors that node")
    let sideEdge = zip(row.edges, rows[mainIndex].edges).first { $0.0.fromNode && $0.1 == side }!.0
    let nearSide = CGPoint(x: 8 + CGFloat(sideEdge.to) * 13, y: 33)
    try expect(drawing.lane(at: nearSide, preferred: 0) == side, "Hit the merge curve near its second parent")
    try expect(drawing.lane(at: CGPoint(x: 110, y: 17), preferred: side) == nil, "Ignore blank graph space")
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

  private static func checkWebRevisionLinks(in folder: URL, root: String, experiment: String, localOnly: String) throws {
    let gitRepo = RepositoryGit(path: folder.path)
    try git(folder, "remote", "set-url", "origin", "git@github.com:team/project.git")
    try git(folder, "remote", "add", "review", "https://user:secret@gitlab.com/team/review.git?token=secret")
    try git(folder, "config", "--replace-all", "remote.review.fetch", "+refs/heads/releases/*:refs/remotes/review/saved/*")
    try git(folder, "config", "--add", "remote.review.fetch", "^refs/heads/releases/private/*")
    try git(folder, "update-ref", "refs/remotes/review/saved/v1/topic", experiment)
    try git(folder, "update-ref", "refs/remotes/review/saved/private/hidden", experiment)
    try git(folder, "config", "branch.experiment.remote", "review")
    try git(folder, "config", "branch.experiment.merge", "refs/heads/releases/v1/topic")
    try git(folder, "config", "branch.experiment-copy.remote", "review")
    try git(folder, "config", "branch.experiment-copy.merge", "refs/heads/releases/deleted")
    try git(folder, "branch", "excluded-upstream", experiment)
    try git(folder, "config", "branch.excluded-upstream.remote", "review")
    try git(folder, "config", "branch.excluded-upstream.merge", "refs/heads/releases/private/hidden")

    let invalidRef = Data("refs/remotes/origin/invalid-".utf8) + Data([0xFF])
    let packed = Data((root + " ").utf8) + invalidRef + Data([10])
    try packed.write(to: folder.appendingPathComponent(".git/packed-refs"))
    let remotes = try gitRepo.remoteLinks()
    let branches = try gitRepo.summary().branches
    let invalid = branches.first { $0.refName == invalidRef }
    try expect(invalid != nil && invalid?.webBranch(remotes: remotes, branches: branches) == nil,
               "Do not send a lossy non-UTF-8 branch name to the browser")
    func branchLink(_ id: String) -> URL? {
      guard let branch = branches.first(where: { $0.id == id }),
            let target = branch.webBranch(remotes: remotes, branches: branches) else { return nil }
      return target.remote.branchURL(target.ref)
    }
    let releaseURL = "https://gitlab.com/team/review/-/tree/releases/v1/topic?ref_type=heads"
    try expect(branchLink("refs/heads/experiment")?.absoluteString == releaseURL,
               "Use the configured remote and original upstream name")
    try expect(branchLink("refs/remotes/review/saved/v1/topic")?.absoluteString == releaseURL,
               "Reverse a custom fetch refspec for a fetched branch")
    try expect(branchLink("refs/heads/experiment-copy") == nil,
               "Do not link a local branch whose upstream ref is missing")
    try expect(branchLink("refs/remotes/review/saved/private/hidden") == nil &&
               branchLink("refs/heads/excluded-upstream") == nil, "Respect a negative fetch refspec in both branch lists")
    try expect(branchLink("refs/heads/main")?.absoluteString == "https://github.com/team/project/tree/main",
               "A branch that is ahead still links to its upstream branch page")

    let preferred = try gitRepo.webRevision(root, remotes: remotes, preferredRemote: Data("review".utf8))
    try expect(preferred?.commitURL?.absoluteString == "https://gitlab.com/team/review/-/commit/" + root,
               "Prefer the selected branch's remote when the commit is present on multiple remotes")
    let fallback = try gitRepo.webRevision(root, remotes: remotes, preferredRemote: nil)
    try expect(fallback?.commitURL?.absoluteString == "https://github.com/team/project/commit/" + root,
               "Prefer origin when no remote is selected")
    try expect(gitRepo.webRevision(localOnly, remotes: remotes, preferredRemote: nil) == nil,
               "Do not link a local-only commit")
    try expect(gitRepo.webRevision("--all", remotes: remotes, preferredRemote: nil) == nil,
               "Accept only full object IDs")

    let path = Data("nested/新 #?%.md".utf8)
    let renamed = RevisionFile(pathBytes: path, originalPathBytes: Data("old.md".utf8), statusLetter: "R")
    try expect(fallback?.fileURL(renamed)?.absoluteString ==
               "https://github.com/team/project/blob/" + root + "/nested/%E6%96%B0%20%23%3F%25.md",
               "Encode path characters and use the destination of a rename")
    let deleted = RevisionFile(pathBytes: path, originalPathBytes: nil, statusLetter: "D")
    try expect(fallback?.fileURL(deleted) == nil, "Do not link a file deleted in the displayed revision")

    let overleaf = RepositoryRemoteLink(name: Data("overleaf".utf8), remoteURL: "https://git.overleaf.com/12345")!
    try expect(overleaf.branchURL("refs/heads/main") == nil && overleaf.commitURL(root) == nil,
               "Keep the project link for Overleaf without inventing revision routes")
    let bitbucket = RepositoryRemoteLink(name: Data("bitbucket".utf8), remoteURL: "git@bitbucket.org:team/project.git")!
    try expect(bitbucket.branchURL("refs/heads/main")?.absoluteString == "https://bitbucket.org/team/project/src/main",
               "Use Bitbucket's source view for supported branch names")
    try expect(bitbucket.branchURL("refs/heads/feature/slash") == nil && bitbucket.fileURL(path, at: root) != nil,
               "Do not offer an unsupported Bitbucket branch URL")
    let codeberg = RepositoryRemoteLink(name: Data("codeberg".utf8), remoteURL: "git@codeberg.org:team/project.git")!
    try expect(codeberg.branchURL("refs/heads/review/次")?.absoluteString == "https://codeberg.org/team/project/src/branch/review/%E6%AC%A1",
               "Encode non-ASCII branch names while preserving slashes")
  }

  private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw Failure(message: message) }
  }

  private struct Failure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
  }

  private static func fileSystemPath(_ url: URL) throws -> String {
    guard let path = realpath(url.path, nil) else { throw Failure(message: "Could not resolve \(url.path)") }
    defer { free(path) }
    return String(cString: path)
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
    let completed = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in completed.signal() }
    try process.run()
    if let stdin, let input {
      try stdin.fileHandleForWriting.write(contentsOf: input)
      try stdin.fileHandleForWriting.close()
    }
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    completed.wait()
    guard process.terminationStatus == 0 else { throw Failure(message: output) }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
