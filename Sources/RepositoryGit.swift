import Foundation

struct RepositoryBranch: Identifiable, Hashable, Sendable {
  let id: String
  let tip: String

  var isRemote: Bool { id.hasPrefix("refs/remotes/") }
  var name: String { String(id.dropFirst(isRemote ? "refs/remotes/".count : "refs/heads/".count)) }
}

enum RemoteComparison: Equatable, Sendable {
  case noRemote
  case noRemoteRefs
  case localOnly(Int)
}

struct RepositorySummary: Sendable {
  let status: RepoStatus
  let branches: [RepositoryBranch]
  let comparison: RemoteComparison

  var changedFileCount: Int { Set(status.changes.map(\.path)).count }
}

struct RepositoryGitError: LocalizedError, Sendable {
  let command: String
  let status: Int32?
}

struct RepositoryGit: Sendable {
  let path: String

  func summary() throws -> RepositorySummary {
    let statusOutput = try run(
      ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--no-ahead-behind",
       "--ignore-submodules=dirty"],
      config: filterOverrides(), limit: 4 * 1024 * 1024
    )
    let status = PorcelainParser.parse(statusOutput.data, truncated: statusOutput.truncated)
    let branches = try run(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(symref)", "refs/heads", "refs/remotes"])
      .text.split(separator: "\n").compactMap { line -> RepositoryBranch? in
        let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[2].isEmpty else { return nil }
        return RepositoryBranch(id: String(fields[0]), tip: String(fields[1]))
      }
    let comparison: RemoteComparison
    if try run(["remote"]).text.isEmpty {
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
    _ arguments: [String], config: [String] = [], limit: Int? = nil, exitCodes: Set<Int32> = [0]
  ) throws -> Output {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = [
      "--no-pager", "-C", path, "--git-dir=.git", "--work-tree=.", "--literal-pathspecs",
      "-c", "core.fsmonitor=false", "-c", "color.ui=false"
    ] + config + arguments
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    environment["GIT_OPTIONAL_LOCKS"] = "0"
    environment["GIT_NO_LAZY_FETCH"] = "1"
    environment["GIT_ALLOW_PROTOCOL"] = ""
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["LC_ALL"] = "C"
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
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
    process.waitUntilExit()
    guard exitCodes.contains(process.terminationStatus) else {
      throw RepositoryGitError(command: arguments[0], status: process.terminationStatus)
    }
    return Output(data: data, truncated: truncated)
  }
}

struct RepositoryHistory: Sendable {
  let commits: [GraphCommit]
  let lanes: [GraphLaneRow]
  let hasMore: Bool
}

enum RepositoryDiff: Hashable, Sendable {
  case commit(String)
  case worktree(FileChange)
  case branches(base: String, tip: String)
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

  func patch(for diff: RepositoryDiff) throws -> GitPatch {
    let options = ["--no-ext-diff", "--no-textconv", "--no-color", "--ignore-submodules=dirty", "--submodule=short"]
    let limit = 512 * 1024
    let output: Output
    switch diff {
    case .commit(let hash):
      output = try run(["show", "--no-show-signature", "--format=", "--root", "--diff-merges=first-parent"] + options + [hash, "--"],
                       limit: limit)
    case .branches(let base, let tip):
      output = try run(["diff"] + options + ["\(base)...\(tip)", "--"], limit: limit)
    case .worktree(let change):
      let config = try filterOverrides()
      if change.area == .untracked {
        // An untracked embedded repository is reported as a folder, without listing its contents.
        guard !change.path.hasSuffix("/") else { return GitPatch(text: "", truncated: false) }
        output = try run(["diff", "--no-index"] + options + ["--", "/dev/null", "./" + change.path],
                         config: config, limit: limit, exitCodes: [0, 1])
      } else {
        let areaOptions = change.area == .staged ? ["--cached"] : []
        let paths = [change.path] + (change.originalPath.map { [$0] } ?? [])
        output = try run(["diff"] + options + areaOptions + ["--"] + paths, config: config, limit: limit)
      }
    }
    return GitPatch(text: output.text, truncated: output.truncated)
  }
}
