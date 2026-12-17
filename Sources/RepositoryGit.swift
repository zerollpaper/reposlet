import Darwin
import Foundation

struct RepositoryBranch: Identifiable, Hashable, Sendable {
  let refName: Data
  let tip: String
  let upstream: Upstream?

  struct Upstream: Hashable, Sendable {
    let trackingRef: String
    let remoteName: Data
    let remoteRef: String
  }

  func webBranch(remotes: [RepositoryRemoteLink], branches: [RepositoryBranch]) -> RepositoryWebBranch? {
    guard let ref = String(data: refName, encoding: .utf8) else { return nil }
    if isRemote { return RepositoryWebBranch.forTrackingRef(ref, remotes: remotes) }
    guard let upstream,
          branches.contains(where: { $0.isRemote && $0.refName == Data(upstream.trackingRef.utf8) }),
          let target = RepositoryWebBranch.forTrackingRef(upstream.trackingRef, remotes: remotes),
          target.remote.id == upstream.remoteName,
          target.ref.utf8.elementsEqual(upstream.remoteRef.utf8) else { return nil }
    return target
  }

  var id: String { String(decoding: refName, as: UTF8.self) }
  var isRemote: Bool { id.hasPrefix("refs/remotes/") }
  var name: String { String(id.dropFirst(isRemote ? "refs/remotes/".count : "refs/heads/".count)) }
}

enum RemoteComparison: Equatable, Sendable {
  case noRemote
  case noRemoteRefs
  case localOnly(Int)
}

enum RepositoryStatusFilter: CaseIterable, Hashable {
  case uncommittedChanges, localOnlyCommits, noRemote

  static func includes(_ summary: RepositorySummary?, matchingAny filters: Set<Self>) -> Bool {
    if filters.isEmpty { return true }
    guard let summary else { return false }
    return filters.contains { filter in
      switch filter {
      case .uncommittedChanges:
        return summary.hasUncommittedChanges
      case .localOnlyCommits:
        if case .localOnly(let count) = summary.comparison { return count > 0 }
        return false
      case .noRemote:
        return summary.comparison == .noRemote
      }
    }
  }
}

struct RepositorySummary: Sendable {
  let status: RepoStatus
  let branches: [RepositoryBranch]
  let comparison: RemoteComparison

  var changedFileCount: Int { Set(status.changes.map(\.path)).count }
  var hasUncommittedChanges: Bool { !status.changes.isEmpty || status.didHitLimit }
}

struct RepositoryGitError: LocalizedError, Sendable {
  let command: String
  let status: Int32?
}

struct RepositoryGit: Sendable {
  let path: String

  func changeMonitorDirectories() -> [String] {
    let worktree = resolvedMonitorPath(path)
    let metadata = worktree + "/.git"
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: metadata, isDirectory: &isDirectory), isDirectory.boolValue,
       resolvedMonitorPath(metadata) == metadata,
       !FileManager.default.fileExists(atPath: metadata + "/commondir") {
      return [worktree]
    }
    var directories: Set<String> = [worktree]
    for option in ["--git-dir", "--git-common-dir"] {
      guard let output = try? run(["rev-parse", "--path-format=absolute", option]),
            output.data.last == 10,
            let directory = String(data: output.data.dropLast(), encoding: .utf8),
            directory.hasPrefix("/") else { continue }
      directories.insert(resolvedMonitorPath(directory))
    }
    return directories.filter { path in
      !directories.contains { other in other != path && isInside(path, other) }
    }.sorted()
  }

  private func resolvedMonitorPath(_ path: String) -> String {
    // FSEvents reports system paths such as /private/tmp in their resolved form.
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  func summary() throws -> RepositorySummary {
    let statusOutput = try run(
      ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--no-ahead-behind",
       "--ignore-submodules=dirty"],
      config: filterOverrides(), limit: 4 * 1024 * 1024
    )
    let status = PorcelainParser.parse(statusOutput.data, truncated: statusOutput.truncated)
    let branchFormat = "%(refname)%00%(objectname)%00%(symref)%00%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)"
    let branches = try run(["for-each-ref", "--format=\(branchFormat)", "refs/heads", "refs/remotes"])
      .data.split(separator: 10).compactMap { line -> RepositoryBranch? in
        let fields = line.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count == 6, fields[2].isEmpty else { return nil }
        let upstream: RepositoryBranch.Upstream?
        if let trackingRef = String(data: fields[3], encoding: .utf8), !trackingRef.isEmpty,
           let remoteRef = String(data: fields[5], encoding: .utf8), !remoteRef.isEmpty, !fields[4].isEmpty {
          upstream = .init(trackingRef: trackingRef, remoteName: Data(fields[4]), remoteRef: remoteRef)
        } else {
          upstream = nil
        }
        return RepositoryBranch(refName: Data(fields[0]), tip: String(decoding: fields[1], as: UTF8.self),
                                upstream: upstream)
      }
    let comparison: RemoteComparison
    if try remoteNames().isEmpty {
      comparison = .noRemote
    } else if !branches.contains(where: \.isRemote) {
      comparison = .noRemoteRefs
    } else {
      // Count each commit once across all local branches, including branches without an upstream.
      let output = try run(["rev-list", "--count", "--branches", "--not", "--remotes", "--"])
      guard let count = Int(output.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        throw RepositoryGitError(command: "rev-list", status: nil)
      }
      comparison = .localOnly(count)
    }
    return RepositorySummary(status: status, branches: branches, comparison: comparison)
  }

  func remoteLinks() throws -> [RepositoryRemoteLink] {
    try remoteNames().compactMap { name in
      // get-url applies Git's configured insteadOf rewrites without connecting.
      guard let output = try? run(["remote", "get-url", "--"], rawArguments: [name]),
            output.data.last == 10,
            let url = String(data: output.data.dropLast(), encoding: .utf8) else { return nil }
      let key = Data("remote.".utf8) + name + Data(".fetch".utf8)
      let specs = try? run(["config", "--null", "--get-all", "--"], exitCodes: [0, 1], rawArguments: [key])
      let fetchRefspecs = specs?.data.split(separator: 0).compactMap { String(data: $0, encoding: .utf8) } ?? []
      return RepositoryRemoteLink(name: name, remoteURL: url, fetchRefspecs: fetchRefspecs)
    }
  }

  func webRevision(_ hash: String, remotes: [RepositoryRemoteLink], preferredRemote: Data?) throws -> RepositoryWebRevision? {
    guard RepositoryRemoteLink.isObjectID(hash), remotes.contains(where: \.supportsRevisionLinks) else { return nil }
    let output = try run(["for-each-ref", "--contains", hash, "--format=%(refname)%00%(symref)", "refs/remotes"])
    let containingRemotes = Set(output.data.split(separator: 10).compactMap { line -> Data? in
      let fields = line.split(separator: 0, omittingEmptySubsequences: false)
      guard fields.count == 2, fields[1].isEmpty, let ref = String(data: fields[0], encoding: .utf8) else { return nil }
      return RepositoryWebBranch.forTrackingRef(ref, remotes: remotes)?.remote.id
    })
    let available = remotes.filter { $0.supportsRevisionLinks && containingRemotes.contains($0.id) }
    let remote = available.first { $0.id == preferredRemote }
      ?? available.first { $0.id == Data("origin".utf8) }
      ?? available.first
    return remote.map { RepositoryWebRevision(remote: $0, hash: hash) }
  }

  private func remoteNames() throws -> [Data] {
    try run(["remote"]).data.split(separator: 10)
  }

  // Status and worktree diffs can invoke configured clean/process filters (for example Git LFS).
  private func filterOverrides() throws -> [String] {
    let keys = try run(
      ["config", "-z", "--name-only", "--get-regexp", #"^filter\..*\.(clean|process|required)$"#],
      exitCodes: [0, 1]
    ).text.split(separator: "\0")
    return Set(keys).sorted().flatMap { key in
      ["-c", key + (key.hasSuffix(".required") ? "=false" : "=")]
    }
  }

  private struct Output {
    let data: Data
    let truncated: Bool

    var text: String { String(decoding: data, as: UTF8.self) }
  }

  private func run(
    _ arguments: [String], config: [String] = [], limit: Int? = nil,
    exitCodes: Set<Int32> = [0], rawArguments: [Data] = []
  ) throws -> Output {
    let pathOptions = rawArguments.isEmpty ? ["--literal-pathspecs"] : ["-c", "core.precomposeUnicode=false"]
    let argv = [
      "git", "--no-pager", "-C", path, "--git-dir=.git", "--work-tree=.",
      "-c", "core.fsmonitor=false", "-c", "color.ui=false"
    ] + pathOptions + config + arguments
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    environment["GIT_OPTIONAL_LOCKS"] = "0"
    environment["GIT_NO_LAZY_FETCH"] = "1"
    environment["GIT_ALLOW_PROTOCOL"] = ""
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["LC_ALL"] = "C"
    let pipe = Pipe()
    let pid = try spawnGit(argv.map { Data($0.utf8) } + rawArguments, environment: environment, stdout: pipe)
    var reaped = false
    defer {
      if !reaped {
        try? pipe.fileHandleForReading.close()
        _ = waitForGit(pid)
      }
    }
    try pipe.fileHandleForWriting.close()
    var data = Data()
    var truncated = false
    // Always drain the pipe so Git can exit, even after reaching the display limit.
    while let chunk = try pipe.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
      if let limit, chunk.count > limit - data.count {
        data.append(contentsOf: chunk.prefix(limit - data.count))
        truncated = true
      } else {
        data.append(chunk)
      }
    }
    let status = waitForGit(pid)
    reaped = true
    guard exitCodes.contains(status) else {
      throw RepositoryGitError(command: arguments[0], status: status)
    }
    return Output(data: data, truncated: truncated)
  }

  private func spawnGit(_ argv: [Data], environment: [String: String], stdout: Pipe) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    try checkSpawn(posix_spawn_file_actions_init(&actions))
    defer { posix_spawn_file_actions_destroy(&actions) }
    var attributes: posix_spawnattr_t?
    try checkSpawn(posix_spawnattr_init(&attributes))
    defer { posix_spawnattr_destroy(&attributes) }
    // A concurrent Git command must not inherit another command's pipe.
    try checkSpawn(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))

    let reader = stdout.fileHandleForReading.fileDescriptor
    let writer = stdout.fileHandleForWriting.fileDescriptor
    try checkSpawn(posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO))
    for descriptor in [reader, writer] where descriptor != STDOUT_FILENO {
      try checkSpawn(posix_spawn_file_actions_addclose(&actions, descriptor))
    }
    try checkSpawn(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
    try checkSpawn(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0))

    // Git tree paths are byte strings. Passing them directly to exec preserves
    // distinct normalization forms and paths that are not valid UTF-8.
    var arguments = cStrings(argv)
    var variables = cStrings(environment.map { name, value in Data("\(name)=\(value)".utf8) })
    defer {
      arguments.forEach { $0?.deallocate() }
      variables.forEach { $0?.deallocate() }
    }
    var pid: pid_t = 0
    try checkSpawn(posix_spawn(&pid, "/usr/bin/git", &actions, &attributes, &arguments, &variables))
    return pid
  }

  private func cStrings(_ words: [Data]) -> [UnsafeMutablePointer<CChar>?] {
    words.map { word in
      let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: word.count + 1)
      _ = word.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: word.count))
      buffer[word.count] = 0
      return buffer
    } + [nil]
  }

  private func checkSpawn(_ code: Int32) throws {
    if code != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
  }

  private func waitForGit(_ pid: pid_t) -> Int32 {
    var info = siginfo_t()
    var result: Int32
    repeat { result = waitid(P_PID, id_t(pid), &info, WEXITED) } while result == -1 && errno == EINTR
    guard result == 0 else { return -1 }
    return info.si_code == CLD_EXITED ? info.si_status : 128 + info.si_status
  }
}

struct RepositoryHistory: Sendable {
  let commits: [GraphCommit]
  let lanes: [GraphLaneRow]
  let hasMore: Bool
}

enum RevisionComparison: Hashable, Sendable {
  case commit(String)
  case branches(base: String, tip: String)

  func arguments(options: [String]) -> [String] {
    switch self {
    case .commit(let hash):
      return ["show", "--no-show-signature", "--format=", "--root", "--diff-merges=first-parent"] + options + [hash, "--"]
    case .branches(let base, let tip):
      return ["diff"] + options + ["\(base)...\(tip)", "--"]
    }
  }
}

struct RevisionFile: Hashable, Sendable {
  let pathBytes: Data
  let originalPathBytes: Data?
  let statusLetter: String

  var path: String { displayGitPath(pathBytes) }
  var originalPath: String? { originalPathBytes.map(displayGitPath) }
}

func displayGitPath(_ bytes: Data) -> String {
  if let path = String(data: bytes, encoding: .utf8) { return path }
  return bytes.map { (32..<127).contains($0) ? String(UnicodeScalar($0)) : String(format: "\\x%02X", $0) }.joined()
}

enum RepositoryDiff: Hashable, Sendable {
  case revision(RevisionComparison, RevisionFile)
  case worktree(FileChange)
}

struct GitPatch: Sendable {
  let text: String
  let truncated: Bool
}

extension RepositoryGit {
  func history(branch: RepositoryBranch?, limit: Int) throws -> RepositoryHistory {
    let revisions: [String]
    if let branch {
      revisions = [branch.tip]
    } else {
      let head = try run(["rev-parse", "--verify", "--quiet", "HEAD"], exitCodes: [0, 1]).text
        .trimmingCharacters(in: .whitespacesAndNewlines)
      revisions = ["--branches", "--remotes"] + (head.isEmpty ? [] : [head])
    }
    let format = "%H%x00%h%x00%P%x00%s%x00%an%x00%aI%x00%D"
    let output = try run(["log", "-z", "--no-show-signature", "--topo-order", "--max-count=\(limit + 1)",
                          "--decorate=short", "--format=\(format)"] + revisions + ["--"],
                         limit: 8 * 1024 * 1024)
    guard !output.truncated else { throw RepositoryGitError(command: "log", status: nil) }
    let fields = output.data.split(separator: 0, omittingEmptySubsequences: false)
    let fieldCount = 7
    guard fields.count % fieldCount == 1 else { throw RepositoryGitError(command: "log", status: nil) }
    let dates = ISO8601DateFormatter()
    let commits = try stride(from: 0, to: fields.count - 1, by: fieldCount).prefix(limit).map { index in
      let values = fields[index..<(index + fieldCount)].map { String(decoding: $0, as: UTF8.self) }
      guard let date = dates.date(from: values[5]) else { throw RepositoryGitError(command: "log", status: nil) }
      return GraphCommit(
        commit: Commit(hash: values[0], shortHash: values[1], subject: values[3], author: values[4],
                       date: date, refs: values[6].components(separatedBy: ", ").filter { !$0.isEmpty }),
        parents: values[2].split(separator: " ").map(String.init)
      )
    }
    return RepositoryHistory(commits: commits, lanes: GraphLaneRow.layout(commits),
                             hasMore: (fields.count - 1) / fieldCount > limit)
  }

  private var diffOptions: [String] {
    ["--no-ext-diff", "--no-textconv", "--no-color", "--ignore-submodules=dirty", "--submodule=short"]
  }

  func changedFiles(in comparison: RevisionComparison) throws -> [RevisionFile] {
    let output = try run(comparison.arguments(options: diffOptions + ["--name-status", "-z"]),
                         limit: 8 * 1024 * 1024)
    let error = RepositoryGitError(command: comparison.arguments(options: [])[0], status: nil)
    guard !output.truncated, output.data.isEmpty || output.data.last == 0 else { throw error }

    var fields = output.data.split(separator: 0).makeIterator()
    var files: [RevisionFile] = []
    while let status = fields.next() {
      guard let first = status.first, let firstPath = fields.next() else { throw error }
      let letter = String(decoding: [first], as: UTF8.self)
      if letter == "R" || letter == "C" {
        guard let destination = fields.next() else { throw error }
        files.append(RevisionFile(pathBytes: Data(destination), originalPathBytes: Data(firstPath), statusLetter: letter))
      } else {
        files.append(RevisionFile(pathBytes: Data(firstPath), originalPathBytes: nil, statusLetter: letter))
      }
    }
    return files
  }

  func patch(for diff: RepositoryDiff) throws -> GitPatch {
    let limit = 512 * 1024
    let output: Output
    switch diff {
    case .revision(let comparison, let file):
      let paths = [file.pathBytes] + (file.originalPathBytes.map { [$0] } ?? [])
      output = try run(comparison.arguments(options: diffOptions + ["--diff-filter=\(file.statusLetter)", "--patch"]),
                       limit: limit, rawArguments: paths.map(exactPathspec))
    case .worktree(let change):
      let config = try filterOverrides()
      if change.area == .untracked {
        // An untracked embedded repository is reported as a folder, without listing its contents.
        guard !change.path.hasSuffix("/") else { return GitPatch(text: "", truncated: false) }
        output = try run(["diff", "--no-index"] + diffOptions + ["--", "/dev/null", "./" + change.path],
                         config: config, limit: limit, exitCodes: [0, 1])
      } else {
        let areaOptions = change.area == .staged ? ["--cached"] : []
        let paths = [change.path] + (change.originalPath.map { [$0] } ?? [])
        output = try run(["diff"] + diffOptions + areaOptions + ["--"], config: config, limit: limit,
                         rawArguments: paths.map { exactPathspec(Data($0.utf8)) })
      }
    }
    return GitPatch(text: output.text, truncated: output.truncated)
  }

  private func exactPathspec(_ path: Data) -> Data {
    // An initial escape forces Git to use glob matching instead of treating a
    // literal name as a directory prefix (e.g. a file replaced by a directory).
    let escaped = "*?[]\\".utf8
    var pattern = Data(":(top,glob)".utf8)
    for (index, byte) in path.enumerated() {
      if index == 0 || escaped.contains(byte) { pattern.append(92) }
      pattern.append(byte)
    }
    return pattern
  }
}
